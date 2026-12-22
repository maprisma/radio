import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:maprisma_core_kit/files.dart';

import 'station.dart';
import 'streaming_service.dart';

/// Largest `schedules.json` that is read or written.
const int maxScheduleFileBytes = 256 * 1024;

/// Most scheduled starts kept in `schedules.json`.
const int maxScheduleEntries = 100;

/// Longest optional label of a scheduled start (UTF-16 code units).
const int maxScheduleLabelLength = 120;

/// Longest "stop after" in minutes (12 hours).
const int maxScheduleDurationMin = 720;

/// A start that is this late (seconds) still plays; later ones are "missed".
const int scheduleGraceSeconds = 600;

/// Entries due within this many seconds are taken by a dispatcher run.
const int scheduleLookaheadSeconds = 30;

/// An entry fired within this many seconds is never fired again (idempotency).
const int scheduleRefireGuardSeconds = 90;

/// How the start repeats.
enum ScheduleRepeat {
  once,
  daily,
  weekdays,
  weekends,
  weekly;

  static ScheduleRepeat? fromWire(Object? raw) {
    for (final v in values) {
      if (v.name == raw) return v;
    }
    return null;
  }

  bool get repeats => this != once;
}

/// Who created a scheduled start.
enum ScheduleSource {
  manual,
  programme,
  ai;

  static ScheduleSource fromWire(Object? raw) {
    for (final v in values) {
      if (v.name == raw) return v;
    }
    return manual;
  }
}

/// Result of the last fire attempt.
enum ScheduleStatus {
  none(''),
  played('played'),
  missed('missed'),
  error('error'),
  skipped('skipped');

  const ScheduleStatus(this.wire);
  final String wire;

  static ScheduleStatus fromWire(Object? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return none;
  }
}

// ---------------------------------------------------------------------------
// Time zone handling
// ---------------------------------------------------------------------------

/// The local time zone repeats are computed in.
///
/// Dart has no IANA database built in, so the app uses the *system* zone through
/// [DateTime]'s local conversion ([SystemLocalZone]); every instant is stored as a UTC
/// epoch, and only repeating starts look at the wall clock. Tests inject fixed or
/// rule-based zones.
abstract class LocalZone {
  const LocalZone();

  /// UTC offset in seconds at the UTC instant [epochSeconds].
  int offsetSeconds(int epochSeconds);

  /// IANA name stored with an entry (informational).
  String get name;
}

/// The system zone (`TZ`, else `/etc/localtime`).
class SystemLocalZone extends LocalZone {
  const SystemLocalZone();

  @override
  int offsetSeconds(int epochSeconds) =>
      DateTime.fromMillisecondsSinceEpoch(epochSeconds * 1000).timeZoneOffset.inSeconds;

  @override
  String get name => systemTimeZoneName();
}

/// A zone without daylight saving time (tests, UTC).
class FixedOffsetZone extends LocalZone {
  const FixedOffsetZone(this.offset, [this.name = 'UTC']);

  final int offset;
  @override
  final String name;

  @override
  int offsetSeconds(int epochSeconds) => offset;
}

/// A European zone with the EU summer-time rule (last Sunday of March 01:00 UTC to the last
/// Sunday of October 01:00 UTC, +1 h). Dart has no IANA database; the programme providers'
/// file zones (Berlin, Vienna, Amsterdam, London) all follow this rule.
class EuRuleZone extends LocalZone {
  const EuRuleZone(this.standardOffset, this.name);

  /// Winter offset in seconds (3600 for CET, 0 for GMT).
  final int standardOffset;
  @override
  final String name;

  static int _lastSunday(int year, int month) {
    final last = DateTime.utc(year, month + 1, 0);
    return last.day - (last.weekday % 7);
  }

  @override
  int offsetSeconds(int epochSeconds) {
    final t = DateTime.fromMillisecondsSinceEpoch(epochSeconds * 1000, isUtc: true);
    final start = DateTime.utc(t.year, 3, _lastSunday(t.year, 3), 1);
    final end = DateTime.utc(t.year, 10, _lastSunday(t.year, 10), 1);
    final summer = !t.isBefore(start) && t.isBefore(end);
    return standardOffset + (summer ? 3600 : 0);
  }
}

/// The known European file zones by IANA name (null for any other name).
LocalZone? euZoneByName(String name) => switch (name) {
  'Europe/Berlin' || 'Europe/Vienna' || 'Europe/Amsterdam' || 'Europe/Paris' ||
  'Europe/Brussels' || 'Europe/Zurich' => EuRuleZone(3600, name),
  'Europe/London' || 'Europe/Dublin' || 'Europe/Lisbon' => EuRuleZone(0, name),
  _ => null,
};

final RegExp _ianaName = RegExp(r'^[A-Za-z][A-Za-z0-9_+\-]*(/[A-Za-z0-9_+\-]+){0,2}$');

/// Best-effort IANA name of the system zone ("Europe/Berlin"); "UTC" when unknown.
String systemTimeZoneName([Map<String, String>? env]) {
  final environment = env ?? Platform.environment;
  var tz = (environment['TZ'] ?? '').trim();
  if (tz.startsWith(':')) tz = tz.substring(1);
  if (tz.isNotEmpty && !tz.startsWith('/') && _ianaName.hasMatch(tz) && tz.length <= 64) {
    return tz;
  }
  try {
    final target = Link('/etc/localtime').targetSync();
    final idx = target.indexOf('zoneinfo/');
    if (idx >= 0) {
      final name = target.substring(idx + 'zoneinfo/'.length);
      if (_ianaName.hasMatch(name) && name.length <= 64) return name;
    }
  } on Object {
    // not a link
  }
  try {
    final name = readRegularNoFollow('/etc/timezone', maxBytes: 128).trim();
    if (_ianaName.hasMatch(name)) return name;
  } on Object {
    // missing
  }
  return 'UTC';
}

/// Wall-clock fields of [epochSeconds] in [zone] (a UTC [DateTime] holding local fields).
DateTime localWall(int epochSeconds, LocalZone zone) =>
    DateTime.fromMillisecondsSinceEpoch(
      (epochSeconds + zone.offsetSeconds(epochSeconds)) * 1000,
      isUtc: true,
    );

/// The UTC instant of the local wall time `y-m-d h:mi` in [zone].
///
/// Ambiguous times (autumn fold) give the first occurrence; times that do not exist
/// (spring-forward gap) give the first valid instant after them (02:30 → 03:00).
int localWallToEpoch(int y, int m, int d, int h, int mi, LocalZone zone) {
  final naive = DateTime.utc(y, m, d, h, mi).millisecondsSinceEpoch ~/ 1000;
  final offsets = <int>{
    zone.offsetSeconds(naive - 86400),
    zone.offsetSeconds(naive),
    zone.offsetSeconds(naive + 86400),
  };
  int? best;
  for (final o in offsets) {
    final t = naive - o;
    if (zone.offsetSeconds(t) == o && (best == null || t < best)) best = t;
  }
  if (best != null) return best;
  // gap: the smallest instant whose wall time is at or after the wanted one
  final sorted = offsets.toList()..sort();
  var lo = naive - sorted.last - 1;
  var hi = naive - sorted.first + 1;
  while (lo < hi) {
    final mid = lo + ((hi - lo) >> 1);
    if (mid + zone.offsetSeconds(mid) >= naive) {
      hi = mid;
    } else {
      lo = mid + 1;
    }
  }
  return lo;
}

/// "HH:MM" of [epochSeconds] in [zone].
String formatLocalHm(int epochSeconds, LocalZone zone) {
  final w = localWall(epochSeconds, zone);
  return '${w.hour.toString().padLeft(2, '0')}:${w.minute.toString().padLeft(2, '0')}';
}

/// Strict "YYYY-MM-DDTHH:MM:SSZ" for an epoch in seconds.
String formatUtcIso(int epochSeconds) {
  final t = DateTime.fromMillisecondsSinceEpoch(epochSeconds * 1000, isUtc: true);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year.toString().padLeft(4, '0')}-${two(t.month)}-${two(t.day)}'
      'T${two(t.hour)}:${two(t.minute)}:${two(t.second)}Z';
}

final RegExp _isoUtc = RegExp(r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2}))?Z$');

/// Parses "YYYY-MM-DDTHH:MM[:SS]Z" (UTC only) into epoch seconds; null for anything else.
int? parseUtcIso(Object? raw) {
  if (raw is! String || raw.length > 32) return null;
  final m = _isoUtc.firstMatch(raw.trim());
  if (m == null) return null;
  final parts = [for (var i = 1; i <= 6; i++) int.tryParse(m.group(i) ?? '0') ?? 0];
  if (parts[1] < 1 || parts[1] > 12 || parts[2] < 1 || parts[2] > 31) return null;
  if (parts[3] > 23 || parts[4] > 59 || parts[5] > 59) return null;
  if (parts[0] < 2000 || parts[0] > 9999) return null;
  final dt = DateTime.utc(parts[0], parts[1], parts[2], parts[3], parts[4], parts[5]);
  if (dt.day != parts[2]) return null; // 31 Feb …
  return dt.millisecondsSinceEpoch ~/ 1000;
}

int _epochField(Object? v) =>
    v is num && v.isFinite ? v.clamp(0, 253402300799).toInt() : 0;

// ---------------------------------------------------------------------------
// Data model
// ---------------------------------------------------------------------------

/// When a scheduled start happens.
class ScheduleRule {
  const ScheduleRule({
    required this.kind,
    this.startAt = 0,
    this.hour = 0,
    this.minute = 0,
    this.daysOfWeek = const [],
    this.timezone = '',
  });

  /// A single start at the UTC instant [startAt] (epoch seconds).
  factory ScheduleRule.once(int startAt, {LocalZone zone = const SystemLocalZone()}) {
    final w = localWall(startAt, zone);
    return ScheduleRule(
      kind: ScheduleRepeat.once,
      startAt: startAt,
      hour: w.hour,
      minute: w.minute,
      timezone: zone.name,
    );
  }

  /// A repeating start at the local wall time [hour]:[minute].
  factory ScheduleRule.repeating(
    ScheduleRepeat kind,
    int hour,
    int minute, {
    List<int> daysOfWeek = const [],
    LocalZone zone = const SystemLocalZone(),
  }) => ScheduleRule(
    kind: kind,
    hour: hour.clamp(0, 23),
    minute: minute.clamp(0, 59),
    daysOfWeek: kind == ScheduleRepeat.weekly ? normalizeWeekdays(daysOfWeek) : const [],
    timezone: zone.name,
  );

  final ScheduleRepeat kind;

  /// UTC epoch seconds (once only; authoritative).
  final int startAt;
  final int hour;
  final int minute;

  /// ISO weekdays 1 = Monday … 7 = Sunday (weekly only).
  final List<int> daysOfWeek;
  final String timezone;

  String get localTime =>
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  /// Whether [isoWeekday] (1 = Monday) is a start day of this repeat.
  bool matchesWeekday(int isoWeekday) => switch (kind) {
    ScheduleRepeat.once => false,
    ScheduleRepeat.daily => true,
    ScheduleRepeat.weekdays => isoWeekday <= 5,
    ScheduleRepeat.weekends => isoWeekday >= 6,
    ScheduleRepeat.weekly => daysOfWeek.contains(isoWeekday),
  };

  /// Whether the rule can ever fire (weekly needs a day, once a time).
  bool get isValid => switch (kind) {
    ScheduleRepeat.once => startAt > 0,
    ScheduleRepeat.weekly => daysOfWeek.isNotEmpty,
    _ => true,
  };

  /// The next start strictly after [afterEpoch]: once → its instant (whatever [afterEpoch]),
  /// repeats → the next matching day's wall time in [zone]; 0 when there is none.
  int nextAfter(int afterEpoch, LocalZone zone) {
    if (kind == ScheduleRepeat.once) return startAt > 0 ? startAt : 0;
    if (!isValid) return 0;
    final w = localWall(afterEpoch, zone);
    for (var i = 0; i <= 8; i++) {
      final date = DateTime.utc(w.year, w.month, w.day + i);
      if (!matchesWeekday(date.weekday)) continue;
      final t = localWallToEpoch(date.year, date.month, date.day, hour, minute, zone);
      if (t > afterEpoch) return t;
    }
    return 0;
  }

  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    'start_at': kind == ScheduleRepeat.once && startAt > 0 ? formatUtcIso(startAt) : null,
    'local_time': localTime,
    'days_of_week': kind == ScheduleRepeat.weekly ? daysOfWeek : const <int>[],
    'timezone': timezone,
  };

  static ScheduleRule? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final kind = ScheduleRepeat.fromWire(raw['kind']);
    if (kind == null) return null;
    final tz = raw['timezone'];
    final timezone = tz is String && tz.length <= 64 && (tz.isEmpty || _ianaName.hasMatch(tz)) ? tz : '';
    var hour = 0;
    var minute = 0;
    final lt = raw['local_time'];
    if (lt is String) {
      final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(lt.trim());
      if (m != null) {
        hour = int.parse(m.group(1)!);
        minute = int.parse(m.group(2)!);
        if (hour > 23 || minute > 59) {
          if (kind != ScheduleRepeat.once) return null;
          hour = 0;
          minute = 0;
        }
      } else if (kind != ScheduleRepeat.once) {
        return null;
      }
    } else if (kind != ScheduleRepeat.once) {
      return null;
    }
    if (kind == ScheduleRepeat.once) {
      final start = parseUtcIso(raw['start_at']);
      if (start == null) return null;
      return ScheduleRule(kind: kind, startAt: start, hour: hour, minute: minute, timezone: timezone);
    }
    final days = raw['days_of_week'];
    final list = kind == ScheduleRepeat.weekly && days is List
        ? normalizeWeekdays(days.take(14).whereType<num>().map((n) => n.isFinite ? n.toInt() : 0))
        : const <int>[];
    if (kind == ScheduleRepeat.weekly && list.isEmpty) return null;
    return ScheduleRule(kind: kind, hour: hour, minute: minute, daysOfWeek: list, timezone: timezone);
  }

  @override
  bool operator ==(Object other) =>
      other is ScheduleRule &&
      other.kind == kind &&
      other.startAt == startAt &&
      other.hour == hour &&
      other.minute == minute &&
      other.timezone == timezone &&
      _sameList(other.daysOfWeek, daysOfWeek);

  @override
  int get hashCode => Object.hash(kind, startAt, hour, minute, timezone, Object.hashAll(daysOfWeek));
}

bool _sameList(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Sorted, unique ISO weekdays in 1..7.
List<int> normalizeWeekdays(Iterable<int> days) =>
    (days.where((d) => d >= 1 && d <= 7).toSet().toList()..sort());

/// The programme a start belongs to (Programme guide / Ask AI).
class ProgrammeRef {
  const ProgrammeRef({
    required this.provider,
    required this.id,
    required this.title,
    required this.startAt,
    required this.endAt,
  });

  final String provider;
  final String id;
  final String title;
  final int startAt;
  final int endAt;

  Map<String, dynamic> toJson() => {
    'provider': provider,
    'id': id,
    'title': title,
    'start_at': formatUtcIso(startAt),
    'end_at': formatUtcIso(endAt),
  };

  static ProgrammeRef? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final provider = raw['provider'];
    final id = raw['id'];
    final title = raw['title'];
    final start = parseUtcIso(raw['start_at']);
    final end = parseUtcIso(raw['end_at']);
    if (provider is! String || id is! String || start == null || end == null || end <= start) {
      return null;
    }
    final cleanProvider = cleanLabelText(provider, maxLength: 32);
    final cleanId = cleanLabelText(id, maxLength: 200);
    if (cleanProvider.isEmpty || cleanId.isEmpty) return null;
    return ProgrammeRef(
      provider: cleanProvider,
      id: cleanId,
      title: cleanLabelText(title is String ? title : '', maxLength: 200),
      startAt: start,
      endAt: end,
    );
  }
}

final RegExp _scheduleIdPattern = RegExp(r'^sched-[0-9a-f]{12}$');
final Random _idRandom = Random.secure();

/// A new random entry id ("sched-" + 12 hex digits).
String newScheduleId() {
  final b = StringBuffer('sched-');
  for (var i = 0; i < 12; i++) {
    b.write(_idRandom.nextInt(16).toRadixString(16));
  }
  return b.toString();
}

/// One scheduled start in `schedules.json`.
class ScheduleEntry {
  ScheduleEntry({
    required this.id,
    required this.station,
    required this.rule,
    this.enabled = true,
    this.source = ScheduleSource.manual,
    String label = '',
    int durationMin = 0,
    this.programme,
    this.streamingUri,
    this.streamingTitle,
    this.streamingProvider,
    this.nextFireEpoch = 0,
    this.createdAt = 0,
    this.lastFiredAt = 0,
    this.lastStatus = ScheduleStatus.none,
  }) : label = cleanLabelText(label, maxLength: maxScheduleLabelLength),
       durationMin = durationMin.clamp(0, maxScheduleDurationMin);

  final String id;
  final bool enabled;
  final ScheduleSource source;
  final RadioStation station;
  final String label;
  final ScheduleRule rule;

  /// 0 = keep playing; 1..720 = stop after that many minutes (10 s fade).
  final int durationMin;
  final ProgrammeRef? programme;
  final String? streamingUri;
  final String? streamingTitle;
  final String? streamingProvider;

  /// Precomputed UTC seconds of the next start, 0 = none (disabled or done).
  final int nextFireEpoch;
  final int createdAt;
  final int lastFiredAt;
  final ScheduleStatus lastStatus;

  bool get isStreaming => streamingUri != null && streamingUri!.isNotEmpty;

  /// Label for lists and notifications: the label, else streamingTitle, else the station name.
  String get title => label.isNotEmpty
      ? label
      : (streamingTitle != null && streamingTitle!.isNotEmpty
          ? streamingTitle!
          : station.displayName);

  ScheduleEntry copyWith({
    bool? enabled,
    ScheduleSource? source,
    RadioStation? station,
    String? label,
    ScheduleRule? rule,
    int? durationMin,
    ProgrammeRef? programme,
    bool clearProgramme = false,
    String? streamingUri,
    String? streamingTitle,
    String? streamingProvider,
    bool clearStreaming = false,
    int? nextFireEpoch,
    int? createdAt,
    int? lastFiredAt,
    ScheduleStatus? lastStatus,
  }) => ScheduleEntry(
    id: id,
    enabled: enabled ?? this.enabled,
    source: source ?? this.source,
    station: station ?? this.station,
    label: label ?? this.label,
    rule: rule ?? this.rule,
    durationMin: durationMin ?? this.durationMin,
    programme: clearProgramme ? null : (programme ?? this.programme),
    streamingUri: clearStreaming ? null : (streamingUri ?? this.streamingUri),
    streamingTitle: clearStreaming ? null : (streamingTitle ?? this.streamingTitle),
    streamingProvider: clearStreaming ? null : (streamingProvider ?? this.streamingProvider),
    nextFireEpoch: nextFireEpoch ?? this.nextFireEpoch,
    createdAt: createdAt ?? this.createdAt,
    lastFiredAt: lastFiredAt ?? this.lastFiredAt,
    lastStatus: lastStatus ?? this.lastStatus,
  );

  /// Whether the bar shows this entry as waiting at [now].
  bool isPendingAt(int now) => enabled && nextFireEpoch > now;

  Map<String, dynamic> toJson() => {
    'id': id,
    'enabled': enabled,
    'source': source.name,
    'station': station.toJson(),
    'label': label,
    'schedule': rule.toJson(),
    'duration_min': durationMin,
    'programme': programme?.toJson(),
    if (streamingUri != null && streamingUri!.isNotEmpty) 'streaming_uri': streamingUri,
    if (streamingTitle != null && streamingTitle!.isNotEmpty) 'streaming_title': streamingTitle,
    if (streamingProvider != null && streamingProvider!.isNotEmpty)
      'streaming_provider': streamingProvider,
    'next_fire_epoch': nextFireEpoch,
    'created_at': createdAt,
    'last_fired_at': lastFiredAt,
    'last_status': lastStatus.wire,
  };

  /// Parses one entry; null when anything essential is missing or unsafe (the station is
  /// re-validated: safe stream URL, cleaned labels).
  static ScheduleEntry? fromJson(Object? raw) {
    try {
      if (raw is! Map) return null;
      final id = raw['id'];
      if (id is! String || !_scheduleIdPattern.hasMatch(id)) return null;
      final rawStation = raw['station'];
      if (rawStation is! Map) return null;
      final station = RadioStation.fromJson(Map<String, dynamic>.from(rawStation));
      if (station == null || !isSafeStreamUrl(station.streamUrl)) return null;
      final rule = ScheduleRule.fromJson(raw['schedule']);
      if (rule == null) return null;
      final label = raw['label'];
      final duration = raw['duration_min'];
      final rawStreamUri = raw['streaming_uri'];
      final streamingUri =
          rawStreamUri is String && isSafeStreamingUri(rawStreamUri)
              ? rawStreamUri.trim()
              : null;
      final rawStreamTitle = raw['streaming_title'];
      final streamingTitle =
          rawStreamTitle is String && rawStreamTitle.trim().isNotEmpty
              ? cleanLabelText(rawStreamTitle, maxLength: maxScheduleLabelLength)
              : null;
      final rawStreamProvider = raw['streaming_provider'];
      final streamingProvider =
          rawStreamProvider is String && rawStreamProvider.trim().isNotEmpty
              ? rawStreamProvider.trim()
              : null;
      return ScheduleEntry(
        id: id,
        enabled: raw['enabled'] == true,
        source: ScheduleSource.fromWire(raw['source']),
        station: station,
        label: label is String ? label : '',
        rule: rule,
        durationMin: duration is num && duration.isFinite ? duration.toInt() : 0,
        programme: ProgrammeRef.fromJson(raw['programme']),
        streamingUri: streamingUri,
        streamingTitle: streamingTitle,
        streamingProvider: streamingProvider,
        nextFireEpoch: _epochField(raw['next_fire_epoch']),
        createdAt: _epochField(raw['created_at']),
        lastFiredAt: _epochField(raw['last_fired_at']),
        lastStatus: ScheduleStatus.fromWire(raw['last_status']),
      );
    } on Object {
      return null;
    }
  }
}

/// The whole `schedules.json`.
class ScheduleBook {
  const ScheduleBook({this.paused = false, this.updatedAt = 0, this.entries = const []});

  static const empty = ScheduleBook();

  final bool paused;
  final int updatedAt;
  final List<ScheduleEntry> entries;

  ScheduleBook copyWith({bool? paused, int? updatedAt, List<ScheduleEntry>? entries}) =>
      ScheduleBook(
        paused: paused ?? this.paused,
        updatedAt: updatedAt ?? this.updatedAt,
        entries: entries ?? this.entries,
      );

  ScheduleEntry? byId(String id) {
    for (final e in entries) {
      if (e.id == id) return e;
    }
    return null;
  }

  /// Entries the bar shows as waiting at [now], soonest first (none while paused).
  List<ScheduleEntry> pendingAt(int now) {
    if (paused) return const [];
    return [for (final e in entries) if (e.isPendingAt(now)) e]
      ..sort((a, b) => a.nextFireEpoch.compareTo(b.nextFireEpoch));
  }

  /// The soonest waiting entry at [now].
  ScheduleEntry? nextPending(int now) {
    final list = pendingAt(now);
    return list.isEmpty ? null : list.first;
  }

  /// The earliest enabled start (also an overdue one); 0 when none or paused.
  int get earliestFire {
    if (paused) return 0;
    var best = 0;
    for (final e in entries) {
      if (e.enabled && e.nextFireEpoch > 0 && (best == 0 || e.nextFireEpoch < best)) {
        best = e.nextFireEpoch;
      }
    }
    return best;
  }

  Map<String, dynamic> toJson() => {
    'version': 1,
    'paused': paused,
    'updated_at': updatedAt,
    'entries': [for (final e in entries) e.toJson()],
  };

  static ScheduleBook fromJson(Object? raw) {
    if (raw is! Map) return empty;
    final list = raw['entries'];
    final entries = <ScheduleEntry>[];
    final seen = <String>{};
    if (list is List) {
      for (final item in list.take(maxScheduleEntries * 4)) {
        if (entries.length >= maxScheduleEntries) break;
        final entry = ScheduleEntry.fromJson(item);
        if (entry != null && seen.add(entry.id)) entries.add(entry);
      }
    }
    return ScheduleBook(
      paused: raw['paused'] == true,
      updatedAt: _epochField(raw['updated_at']),
      entries: entries,
    );
  }
}

/// Thrown when a change would exceed [maxScheduleEntries] or [maxScheduleFileBytes].
class ScheduleLimitException implements Exception {
  const ScheduleLimitException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Thrown by the "if unchanged" changes when a start is gone or differs from the one that
/// was shown for confirmation; the file is then left untouched.
class ScheduleStaleException implements Exception {
  const ScheduleStaleException(this.id);
  final String id;
  @override
  String toString() => 'scheduled start $id changed';
}

/// Whether [a] and [b] are the same start as far as the user can see and it plays:
/// id, station (uuid and stream), repeat rule, stop time, on/off, label and programme.
bool sameScheduleSettings(ScheduleEntry a, ScheduleEntry b) {
  final pa = a.programme;
  final pb = b.programme;
  final sameProgramme = (pa == null && pb == null) ||
      (pa != null &&
          pb != null &&
          pa.provider == pb.provider &&
          pa.id == pb.id &&
          pa.startAt == pb.startAt &&
          pa.endAt == pb.endAt);
  return a.id == b.id &&
      a.station.uuid == b.station.uuid &&
      a.station.streamUrl == b.station.streamUrl &&
      a.streamingUri == b.streamingUri &&
      a.streamingTitle == b.streamingTitle &&
      a.streamingProvider == b.streamingProvider &&
      a.rule == b.rule &&
      a.durationMin == b.durationMin &&
      a.enabled == b.enabled &&
      a.label == b.label &&
      sameProgramme;
}

/// Seconds since the epoch, now.
int epochNow() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

/// Private, locked, atomically written `schedules.json` (`0600`, `O_NOFOLLOW`, 256 KiB cap).
///
/// Every change runs under `schedules.json.lock` and re-reads the file first, so the
/// in-app check, the `--control run-scheduled` dispatcher and the UI never overwrite each
/// other. Changes throw on write errors or limits; [read] never throws.
class ScheduleStore {
  ScheduleStore(this.filePath, {LocalZone? zone, int Function()? clock})
    : zone = zone ?? const SystemLocalZone(),
      clock = clock ?? epochNow;

  final String filePath;
  final LocalZone zone;
  final int Function() clock;

  String get lockPath => '$filePath.lock';

  /// The current file (empty on a missing, unsafe, oversized or broken file). Enabled
  /// repeats without a next start (hand-edited file) get one computed in memory.
  ScheduleBook read() {
    try {
      final raw = readRegularNoFollow(filePath, maxBytes: maxScheduleFileBytes);
      if (raw.trim().isEmpty) return ScheduleBook.empty;
      final book = ScheduleBook.fromJson(jsonDecode(raw));
      final now = clock();
      return book.copyWith(
        entries: [
          for (final e in book.entries)
            if (e.enabled && e.rule.kind.repeats && e.nextFireEpoch == 0)
              e.copyWith(nextFireEpoch: e.rule.nextAfter(now, zone))
            else if (!e.enabled && e.nextFireEpoch != 0)
              e.copyWith(nextFireEpoch: 0)
            else
              e,
        ],
      );
    } on Object {
      return ScheduleBook.empty;
    }
  }

  /// Modification time of the file (to notice changes cheaply), null when missing.
  DateTime? modified() {
    try {
      final stat = FileStat.statSync(filePath);
      return stat.type == FileSystemEntityType.notFound ? null : stat.modified;
    } on Object {
      return null;
    }
  }

  /// Read-modify-write under the lock. [change] returns the new book (or the same one to
  /// leave the file untouched).
  ScheduleBook update(ScheduleBook Function(ScheduleBook current) change) {
    makePrivateFolder(File(filePath).parent.path);
    return withFileLock(lockPath, () {
      final current = read();
      final next = change(current);
      if (identical(next, current)) return current;
      if (next.entries.length > maxScheduleEntries) {
        throw const ScheduleLimitException('too many scheduled starts');
      }
      final saved = next.copyWith(updatedAt: clock());
      final payload = const JsonEncoder.withIndent(' ').convert(saved.toJson());
      if (utf8.encode(payload).length > maxScheduleFileBytes) {
        throw const ScheduleLimitException('schedules.json is full');
      }
      atomicPrivateWrite(filePath, payload);
      return saved;
    });
  }

  /// A fresh entry with id, creation time and next start filled in (not saved).
  ScheduleEntry draft({
    required RadioStation station,
    required ScheduleRule rule,
    ScheduleSource source = ScheduleSource.manual,
    String label = '',
    int durationMin = 0,
    ProgrammeRef? programme,
    String? streamingUri,
    String? streamingTitle,
    String? streamingProvider,
  }) {
    final now = clock();
    return ScheduleEntry(
      id: newScheduleId(),
      station: station,
      rule: rule,
      source: source,
      label: label,
      durationMin: durationMin,
      programme: programme,
      streamingUri: streamingUri,
      streamingTitle: streamingTitle,
      streamingProvider: streamingProvider,
      createdAt: now,
      nextFireEpoch: rule.nextAfter(now, zone),
    );
  }

  /// The next start of [entry] from now (0 when disabled or invalid).
  int computeNext(ScheduleEntry entry) =>
      entry.enabled ? entry.rule.nextAfter(clock(), zone) : 0;

  /// Adds [entry] (a [draft]); returns the saved entry.
  ScheduleEntry add(ScheduleEntry entry) {
    final saved = entry.copyWith(
      createdAt: entry.createdAt > 0 ? entry.createdAt : clock(),
      nextFireEpoch: computeNext(entry),
    );
    update((book) {
      if (book.entries.length >= maxScheduleEntries) {
        throw const ScheduleLimitException('too many scheduled starts');
      }
      return book.copyWith(entries: [...book.entries.where((e) => e.id != saved.id), saved]);
    });
    return saved;
  }

  /// Replaces the entry with the same id (an edit): the next start is computed again and
  /// the last status cleared. Returns null when it is gone.
  ScheduleEntry? replace(ScheduleEntry edited) {
    ScheduleEntry? saved;
    update((book) {
      final idx = book.entries.indexWhere((e) => e.id == edited.id);
      if (idx < 0) return book;
      saved = edited.copyWith(nextFireEpoch: computeNext(edited), lastStatus: ScheduleStatus.none);
      final list = [...book.entries]..[idx] = saved!;
      return book.copyWith(entries: list);
    });
    return saved;
  }

  /// Removes an entry; returns `(index, entry)` for Undo.
  (int, ScheduleEntry)? remove(String id) {
    (int, ScheduleEntry)? removed;
    update((book) {
      final idx = book.entries.indexWhere((e) => e.id == id);
      if (idx < 0) return book;
      removed = (idx, book.entries[idx]);
      return book.copyWith(entries: [...book.entries]..removeAt(idx));
    });
    return removed;
  }

  /// Replaces [shown] with [edited] (same id) only when the stored start is still exactly
  /// [shown] ([sameScheduleSettings]), checked under the lock; throws
  /// [ScheduleStaleException] (file untouched) when it is gone or changed.
  ScheduleEntry replaceIfUnchanged(ScheduleEntry shown, ScheduleEntry edited) {
    if (edited.id != shown.id) throw ArgumentError('a start keeps its id');
    late ScheduleEntry saved;
    update((book) {
      final idx = book.entries.indexWhere((e) => e.id == shown.id);
      if (idx < 0 || !sameScheduleSettings(book.entries[idx], shown)) {
        throw ScheduleStaleException(shown.id);
      }
      saved = edited.copyWith(nextFireEpoch: computeNext(edited), lastStatus: ScheduleStatus.none);
      return book.copyWith(entries: [...book.entries]..[idx] = saved);
    });
    return saved;
  }

  /// Removes all of [shown] in one write, only when every one is still stored exactly as
  /// shown; throws [ScheduleStaleException] (file untouched) otherwise. Returns the
  /// `(index, entry)` of each removal in order (Undo restores them in reverse).
  List<(int, ScheduleEntry)> removeAllIfUnchanged(List<ScheduleEntry> shown) {
    if (shown.isEmpty) throw ArgumentError('nothing to remove');
    final removed = <(int, ScheduleEntry)>[];
    update((book) {
      removed.clear();
      final list = [...book.entries];
      for (final s in shown) {
        final idx = list.indexWhere((e) => e.id == s.id);
        if (idx < 0 || !sameScheduleSettings(list[idx], s)) throw ScheduleStaleException(s.id);
        removed.add((idx, list.removeAt(idx)));
      }
      return book.copyWith(entries: list);
    });
    return removed;
  }

  /// Puts a removed entry back (Undo); its next start is computed again.
  void restore(int index, ScheduleEntry entry) {
    update((book) {
      if (book.byId(entry.id) != null || book.entries.length >= maxScheduleEntries) return book;
      final list = [...book.entries]..insert(index.clamp(0, book.entries.length), _restored(entry));
      return book.copyWith(entries: list);
    });
  }

  /// [entry] as it comes back by Undo: next start computed again; a one-time start whose
  /// time went by stays off.
  ScheduleEntry _restored(ScheduleEntry entry) {
    if (!entry.enabled) return entry;
    final next = computeNext(entry);
    return entry.rule.kind.repeats || next > clock() - scheduleGraceSeconds
        ? entry.copyWith(nextFireEpoch: next)
        : entry.copyWith(enabled: false, nextFireEpoch: 0);
  }

  /// Undo of a confirmed change (compare-and-undo): puts [before] back at its place only
  /// while the stored start is still exactly [committed], the start that change saved
  /// ([sameScheduleSettings]), checked under the lock; throws [ScheduleStaleException]
  /// (file untouched) when it was edited or deleted since, so a later edit is never undone.
  ScheduleEntry revertIfUnchanged(ScheduleEntry before, ScheduleEntry committed) {
    if (before.id != committed.id) throw ScheduleStaleException(committed.id);
    late ScheduleEntry saved;
    update((book) {
      final idx = book.entries.indexWhere((e) => e.id == committed.id);
      if (idx < 0 || !sameScheduleSettings(book.entries[idx], committed)) {
        throw ScheduleStaleException(committed.id);
      }
      saved = _restored(before).copyWith(lastStatus: ScheduleStatus.none);
      return book.copyWith(entries: [...book.entries]..[idx] = saved);
    });
    return saved;
  }

  /// Undo of a confirmed deletion (compare-and-undo, all or nothing): puts every one of
  /// [removed] (the `(index, entry)` list of [removeAllIfUnchanged]) back in one write,
  /// only while none of their ids is stored again; throws [ScheduleStaleException] (file
  /// untouched) when one is, so an existing start is never overwritten and a batch is
  /// never half restored. Throws [ScheduleLimitException] when they no longer fit.
  void restoreAllIfAbsent(List<(int, ScheduleEntry)> removed) {
    if (removed.isEmpty) throw ArgumentError('nothing to restore');
    final ids = {for (final r in removed) r.$2.id};
    if (ids.length != removed.length) throw ScheduleStaleException(removed.first.$2.id);
    update((book) {
      for (final e in book.entries) {
        if (ids.contains(e.id)) throw ScheduleStaleException(e.id);
      }
      final list = [...book.entries];
      for (final (index, entry) in removed.reversed) {
        list.insert(index.clamp(0, list.length), _restored(entry));
      }
      return book.copyWith(entries: list);
    });
  }

  /// Switches one entry on or off.
  ScheduleEntry? setEnabled(String id, bool enabled) {
    ScheduleEntry? saved;
    update((book) {
      final idx = book.entries.indexWhere((e) => e.id == id);
      if (idx < 0 || book.entries[idx].enabled == enabled) return book;
      final e = book.entries[idx].copyWith(enabled: enabled);
      saved = e.copyWith(nextFireEpoch: computeNext(e));
      return book.copyWith(entries: [...book.entries]..[idx] = saved!);
    });
    return saved;
  }

  /// "Pause all". Resuming moves overdue repeats to their next start and turns overdue
  /// one-shots off as missed (without a notification).
  void setPaused(bool paused) {
    update((book) {
      if (book.paused == paused) return book;
      if (paused) return book.copyWith(paused: true);
      final now = clock();
      return book.copyWith(
        paused: false,
        entries: [
          for (final e in book.entries)
            if (!e.enabled || e.nextFireEpoch > now)
              e
            else if (e.rule.kind.repeats)
              e.copyWith(nextFireEpoch: e.rule.nextAfter(now, zone))
            else
              e.copyWith(enabled: false, nextFireEpoch: 0, lastStatus: ScheduleStatus.missed),
        ],
      );
    });
  }

  /// The enabled entry created for programme [id] of [provider], if any.
  ScheduleEntry? byProgramme(String provider, String id, [ScheduleBook? book]) {
    for (final e in (book ?? read()).entries) {
      final p = e.programme;
      if (e.enabled && p != null && p.provider == provider && p.id == id) return e;
    }
    return null;
  }

  /// Other enabled entries starting in the same minute as [entry] (editor warning).
  List<ScheduleEntry> conflictsWith(ScheduleEntry entry, [ScheduleBook? book]) {
    final next = entry.enabled ? (entry.nextFireEpoch > 0 ? entry.nextFireEpoch : computeNext(entry)) : 0;
    if (next <= 0) return const [];
    return [
      for (final e in (book ?? read()).entries)
        if (e.id != entry.id && e.enabled && e.nextFireEpoch > 0 && e.nextFireEpoch ~/ 60 == next ~/ 60) e,
    ];
  }
}
