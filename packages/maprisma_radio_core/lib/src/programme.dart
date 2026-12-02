import 'dart:convert';

import 'programme_registry.dart';
import 'safe_xml.dart';
import 'schedule.dart';

/// Longest description kept (SPEC §6), before caching.
const int maxProgrammeDescription = 600;

/// Longest title / subtitle kept.
const int maxProgrammeTitle = 200;

/// Longest programme accepted (24 h).
const int maxProgrammeSeconds = 24 * 3600;

/// Most programmes kept from one file.
const int maxProgrammesPerFile = 400;

/// The genre enum of the AI intent (`intent_schema.json`).
const List<String> programmeGenres = [
  'news', 'science', 'jazz', 'classical', 'pop', 'rock', 'electronic', 'talk', 'sport', //
  'culture', 'comedy', 'children', 'documentary', 'religion', 'music', 'drama', //
  'literature', 'politics', 'economy', 'history',
];

/// One programme of a station's guide (SPEC §6). Times are UTC epoch seconds; the
/// texts are sanitized plain text (never markup).
class ProgrammeItem {
  const ProgrammeItem({
    required this.id,
    required this.stationUuid,
    required this.startUtc,
    required this.endUtc,
    required this.title,
    this.subtitle,
    this.description,
    this.genres = const [],
    required this.provider,
  });

  final String id;
  final String stationUuid;
  final int startUtc;
  final int endUtc;
  final String title;
  final String? subtitle;
  final String? description;
  final List<String> genres;
  final String provider;

  int get durationSeconds => endUtc - startUtc;

  bool isOnAirAt(int now) => startUtc <= now && now < endUtc;

  ProgrammeItem withStation(String uuid) => uuid == stationUuid
      ? this
      : ProgrammeItem(
          id: id,
          stationUuid: uuid,
          startUtc: startUtc,
          endUtc: endUtc,
          title: title,
          subtitle: subtitle,
          description: description,
          genres: genres,
          provider: provider,
        );

  Map<String, Object?> toJson() => {
    'id': id,
    'start_utc': formatUtcIso(startUtc),
    'end_utc': formatUtcIso(endUtc),
    'title': title,
    if (subtitle != null) 'subtitle': subtitle,
    if (description != null) 'description': description,
    if (genres.isNotEmpty) 'genres': genres,
    'provider': provider,
  };

  /// A cached item, re-validated and re-sanitized (null when anything is off).
  static ProgrammeItem? fromJson(Object? raw, {String stationUuid = ''}) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final start = parseUtcIso(raw['start_utc']);
    final end = parseUtcIso(raw['end_utc']);
    final title = raw['title'];
    final provider = raw['provider'];
    if (id is! String || id.isEmpty || id.length > 300 || start == null || end == null) return null;
    if (title is! String || provider is! String || provider.length > 40) return null;
    if (end <= start || end - start > maxProgrammeSeconds) return null;
    final cleanTitle = cleanProgrammeText(title, maxProgrammeTitle, multiline: false);
    if (cleanTitle.isEmpty) return null;
    final sub = raw['subtitle'];
    final desc = raw['description'];
    final genres = raw['genres'];
    return ProgrammeItem(
      id: id,
      stationUuid: stationUuid,
      startUtc: start,
      endUtc: end,
      title: cleanTitle,
      subtitle: sub is String ? _nonEmpty(cleanProgrammeText(sub, maxProgrammeTitle, multiline: false)) : null,
      description: desc is String ? _nonEmpty(cleanProgrammeText(desc, maxProgrammeDescription)) : null,
      genres: genres is List
          ? [for (final g in genres.take(8)) if (g is String && programmeGenres.contains(g)) g]
          : const [],
      provider: provider,
    );
  }
}

String? _nonEmpty(String s) => s.isEmpty ? null : s;

// ---------------------------------------------------------------- text sanitizing

final RegExp _breakTags = RegExp(r'<\s*(br\s*/?|/p|/li|/div|/h[1-6])\s*>', caseSensitive: false);
final RegExp _anyTag = RegExp(r'<[^<>]*>');
final RegExp _entity = RegExp(r'&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]{2,8});');
final RegExp _badChars = RegExp(r'[\u0000-\u0008\u000b-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]');
final RegExp _inlineSpace = RegExp(r'[ \t ]+');
final RegExp _manyBreaks = RegExp(r'\n+');

const Map<String, String> _namedEntities = {
  'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'", 'nbsp': ' ', 'ndash': '–',
  'mdash': '—', 'hellip': '…', 'laquo': '«', 'raquo': '»', 'bdquo': '„', 'ldquo': '“',
  'rdquo': '”', 'lsquo': '‘', 'rsquo': '’', 'auml': 'ä', 'ouml': 'ö', 'uuml': 'ü',
  'Auml': 'Ä', 'Ouml': 'Ö', 'Uuml': 'Ü', 'szlig': 'ß', 'eacute': 'é', 'egrave': 'è', 'euro': '€',
};

/// Remote text as plain text: tags stripped, entities decoded once, control and bidi
/// characters dropped, white space collapsed (single line breaks kept when [multiline]),
/// capped at [maxLength] UTF-16 units (never half a surrogate pair).
String cleanProgrammeText(String raw, int maxLength, {bool multiline = true}) {
  var t = raw.length > 64 * 1024 ? raw.substring(0, 64 * 1024) : raw;
  t = t.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  t = t.replaceAll(_breakTags, '\n').replaceAll(_anyTag, ' ');
  t = t.replaceAllMapped(_entity, (m) {
    final e = m.group(1)!;
    if (e.startsWith('#')) {
      final code = e.startsWith('#x') || e.startsWith('#X')
          ? int.tryParse(e.substring(2), radix: 16)
          : int.tryParse(e.substring(1));
      if (code == null || code <= 0 || code > 0x10ffff || (code >= 0xd800 && code <= 0xdfff)) return ' ';
      return String.fromCharCode(code);
    }
    return _namedEntities[e] ?? m.group(0)!;
  });
  t = t.replaceAll(_badChars, multiline ? '' : ' ');
  if (!multiline) t = t.replaceAll('\n', ' ');
  t = t.split('\n').map((l) => l.replaceAll(_inlineSpace, ' ').trim()).join('\n');
  t = t.replaceAll(_manyBreaks, '\n').trim();
  if (t.length > maxLength) {
    var end = maxLength - 1;
    final last = t.codeUnitAt(end - 1);
    if (last >= 0xd800 && last <= 0xdbff) end--;
    t = '${t.substring(0, end).trimRight()}…';
  }
  return t;
}

// ---------------------------------------------------------------- genres

/// Genres from TVA codes, ORF ressort and label keywords (genre text and title), in
/// registry order, unique, at most 5 (`genre_map`).
List<String> programmeGenresFor(
  ProgrammeRegistry registry, {
  Iterable<String> tvaHrefs = const [],
  Iterable<String> labels = const [],
  String title = '',
  String? orfRessort,
}) {
  final out = <String>[];
  void add(String? g) {
    if (g != null && programmeGenres.contains(g) && !out.contains(g) && out.length < 5) out.add(g);
  }

  for (final href in tvaHrefs) {
    final m = RegExp(r'^urn:tva:metadata:cs:ContentCS:\d{4}:([0-9.]{1,24})$').firstMatch(href.trim());
    if (m == null) continue;
    var code = m.group(1)!;
    while (code.isNotEmpty) {
      final g = registry.tvaGenres[code];
      if (g != null) {
        add(g);
        break;
      }
      final dot = code.lastIndexOf('.');
      if (dot < 0) break;
      code = code.substring(0, dot);
    }
  }
  if (orfRessort != null) add(registry.orfRessorts[orfRessort.trim().toLowerCase()]);
  final texts = [
    ...labels.map(foldForMatch),
    foldForMatch(title),
    if (orfRessort != null) foldForMatch(orfRessort),
  ];
  for (final e in registry.labelKeywords.entries) {
    if (texts.any((t) => e.value.any((k) => k.isNotEmpty && t.contains(k)))) add(e.key);
  }
  return out;
}

// ---------------------------------------------------------------- parsing

/// Outcome of one provider file.
enum ProgrammeFileStatus {
  /// Parsed; [ProgrammeFile.items] may still be empty.
  ok,

  /// No data for that day (404/410/400, wrong root, `{"code":404}`).
  none,

  /// Refused or unparsable (hostile markup, truncation, bad JSON) or HTTP error.
  error,
}

class ProgrammeFile {
  const ProgrammeFile(this.status, [this.items = const [], this.error]);

  final ProgrammeFileStatus status;
  final List<ProgrammeItem> items;
  final String? error;
}

final RegExp _isoDateTime = RegExp(
  r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.\d{1,9})?)?(Z|[+-]\d{2}:?\d{2})?$',
);

/// An ISO 8601 date-time with offset (`Z`, `+01:00`, `+0100`) as UTC epoch seconds. A
/// value without an offset is read in [fallbackZone] (UTC when null).
int? parseIsoInstant(String? raw, {LocalZone? fallbackZone}) {
  if (raw == null || raw.length > 40) return null;
  final m = _isoDateTime.firstMatch(raw.trim());
  if (m == null) return null;
  final y = int.parse(m.group(1)!), mo = int.parse(m.group(2)!), d = int.parse(m.group(3)!);
  final h = int.parse(m.group(4)!), mi = int.parse(m.group(5)!);
  final s = m.group(6) == null ? 0 : int.parse(m.group(6)!);
  if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || s > 60) return null;
  final naive = DateTime.utc(y, mo, d, h, mi, s).millisecondsSinceEpoch ~/ 1000;
  final off = m.group(7);
  if (off == null) {
    if (fallbackZone == null) return naive;
    return localWallToEpoch(y, mo, d, h, mi, fallbackZone) + s;
  }
  if (off == 'Z') return naive;
  final sign = off.startsWith('-') ? -1 : 1;
  final digits = off.substring(1).replaceAll(':', '');
  final oh = int.parse(digits.substring(0, 2)), om = int.parse(digits.substring(2, 4));
  if (oh > 14 || om > 59) return null;
  return naive - sign * (oh * 3600 + om * 60);
}

final RegExp _isoDuration = RegExp(r'^P(?:(\d{1,3})D)?(?:T(?:(\d{1,4})H)?(?:(\d{1,5})M)?(?:(\d{1,6})(?:\.\d+)?S)?)?$');

/// `PT5M`, `PT3H45M`, `PT1H0M0S`, `P1D` as seconds; null for negative or broken values.
int? parseIsoDuration(String? raw) {
  if (raw == null || raw.length > 32) return null;
  final m = _isoDuration.firstMatch(raw.trim());
  if (m == null || raw.trim() == 'P' || raw.trim() == 'PT') return null;
  int g(int i) => m.group(i) == null ? 0 : int.parse(m.group(i)!);
  return g(1) * 86400 + g(2) * 3600 + g(3) * 60 + g(4);
}

/// Sorts by start, drops invalid items (end ≤ start, > 24 h) and duplicate ids; keeps at
/// most [maxItems].
List<ProgrammeItem> finalizeProgrammes(Iterable<ProgrammeItem> items, {int maxItems = maxProgrammesPerFile}) {
  final seen = <String>{};
  final out = <ProgrammeItem>[];
  final sorted = items.toList()..sort((a, b) => a.startUtc.compareTo(b.startUtc));
  for (final it in sorted) {
    if (it.endUtc <= it.startUtc || it.endUtc - it.startUtc > maxProgrammeSeconds) continue;
    if (!seen.add(it.id)) continue;
    out.add(it);
    if (out.length >= maxItems) break;
  }
  return out;
}

/// RadioDNS SPI programme information (ETSI TS 102 818): root `epg` (by local name, any
/// namespace), `schedule/programme` items. A different root (Bauer's SI-as-PI) is "none".
ProgrammeFile parseSpiProgrammes(
  String body, {
  required ProgrammeRegistry registry,
  required String provider,
  String language = 'en',
}) {
  final XmlElement root;
  try {
    root = parseSafeXml(body);
  } on XmlRefusedException catch (e) {
    return ProgrammeFile(ProgrammeFileStatus.error, const [], 'refused: ${e.message}');
  } on FormatException catch (e) {
    return ProgrammeFile(ProgrammeFileStatus.error, const [], e.message);
  }
  if (root.localName != 'epg') return const ProgrammeFile(ProgrammeFileStatus.none);

  String? pickName(XmlElement p, String local) {
    final all = p.childrenNamed(local).toList();
    if (all.isEmpty) return null;
    final lang = all.where((e) => (e.attributes['xml:lang'] ?? '').toLowerCase().startsWith(language));
    final chosen = lang.isNotEmpty ? lang.first : all.first;
    final t = cleanProgrammeText(chosen.text, maxProgrammeTitle, multiline: false);
    return t.isEmpty ? null : t;
  }

  final raw = <({ProgrammeItem item, bool openEnd})>[];
  for (final schedule in root.childrenNamed('schedule')) {
    final scopeStop = parseIsoInstant(schedule.child('scope')?.attr('stopTime'));
    final pending = <({String id, int start, int? dur, String title, String? sub, String? desc, List<String> genres})>[];
    for (final p in schedule.childrenNamed('programme')) {
      if (pending.length >= maxProgrammesPerFile) break;
      XmlElement? time;
      for (final loc in p.childrenNamed('location')) {
        for (final t in loc.childrenNamed('time')) {
          if (t.attr('time') != null) {
            time = t;
            break;
          }
        }
        if (time != null) break;
      }
      final start = parseIsoInstant(time?.attr('time'));
      if (start == null) continue;
      final rawDur = time?.attr('duration');
      final dur = rawDur == null ? null : parseIsoDuration(rawDur);
      if (rawDur != null && dur == null) continue; // negative or broken
      final long = pickName(p, 'longName');
      final medium = pickName(p, 'mediumName');
      final short = pickName(p, 'shortName');
      final title = long ?? medium ?? short;
      if (title == null) continue;
      final sub = (medium != null && medium != title && !title.startsWith(medium)) ? medium : null;
      String? desc;
      for (final md in p.childrenNamed('mediaDescription')) {
        final ld = md.child('longDescription');
        if (ld != null && ld.text.trim().isNotEmpty) {
          desc = ld.text;
          break;
        }
      }
      if (desc == null) {
        for (final md in p.childrenNamed('mediaDescription')) {
          final sd = md.child('shortDescription');
          if (sd != null && sd.text.trim().isNotEmpty) {
            desc = sd.text;
            break;
          }
        }
      }
      final genreEls = p.childrenNamed('genre').toList();
      final crid = p.attr('id');
      final shortId = p.attr('shortId');
      final baseId = (crid != null && crid.trim().isNotEmpty) ? crid.trim() : (shortId ?? '').trim();
      if (baseId.isEmpty) continue;
      pending.add((
        // ids stay within the 200 characters a ProgrammeRef keeps
        id: '${cleanProgrammeText(baseId, 170, multiline: false)}@${formatUtcIso(start)}',
        start: start,
        dur: dur,
        title: title,
        sub: sub,
        desc: desc == null ? null : _nonEmpty(cleanProgrammeText(desc, maxProgrammeDescription)),
        genres: programmeGenresFor(
          registry,
          tvaHrefs: [for (final g in genreEls) g.attr('href') ?? ''],
          labels: [for (final g in genreEls) g.text],
          title: title,
        ),
      ));
    }
    pending.sort((a, b) => a.start.compareTo(b.start));
    for (var i = 0; i < pending.length; i++) {
      final p = pending[i];
      int? end = p.dur == null ? null : p.start + p.dur!;
      if (end == null) {
        for (var j = i + 1; j < pending.length; j++) {
          if (pending[j].start > p.start) {
            end = pending[j].start;
            break;
          }
        }
        end ??= scopeStop;
      }
      if (end == null) continue;
      raw.add((
        item: ProgrammeItem(
          id: p.id,
          stationUuid: '',
          startUtc: p.start,
          endUtc: end,
          title: p.title,
          subtitle: p.sub,
          description: p.desc,
          genres: p.genres,
          provider: provider,
        ),
        openEnd: p.dur == null,
      ));
    }
  }
  return ProgrammeFile(ProgrammeFileStatus.ok, finalizeProgrammes(raw.map((r) => r.item)));
}

Object? _decodeJson(String body) {
  try {
    return jsonDecode(body);
  } on FormatException {
    return const _BadJson();
  }
}

class _BadJson {
  const _BadJson();
}

String? _jStr(Object? v) => v is String ? v : null;

final RegExp _bbcDateOnly = RegExp(r'^\d{2}/\d{2}/\d{4}( \d{2}:\d{2} \w+)?$');

/// BBC RMS `/v2/broadcasts/schedules/{service}/{date}` (`data[]`).
ProgrammeFile parseBbcRms(String body, {required ProgrammeRegistry registry, String provider = 'bbc_rms'}) {
  final root = _decodeJson(body);
  if (root is _BadJson) return const ProgrammeFile(ProgrammeFileStatus.error, [], 'bad JSON');
  if (root is! Map || root['data'] is! List) return const ProgrammeFile(ProgrammeFileStatus.none);
  final items = <ProgrammeItem>[];
  for (final d in (root['data'] as List).take(maxProgrammesPerFile * 2)) {
    if (d is! Map) continue;
    final id = _jStr(d['id']);
    final start = parseIsoInstant(_jStr(d['start']));
    var end = parseIsoInstant(_jStr(d['end']));
    if (end == null && start != null && d['duration'] is int) end = start + (d['duration'] as int);
    final titles = d['titles'];
    if (id == null || start == null || end == null || titles is! Map) continue;
    final title = cleanProgrammeText(_jStr(titles['primary']) ?? '', maxProgrammeTitle, multiline: false);
    if (title.isEmpty) continue;
    String? sub = cleanProgrammeText(_jStr(titles['secondary']) ?? '', maxProgrammeTitle, multiline: false);
    if (sub.isEmpty || _bbcDateOnly.hasMatch(sub)) {
      sub = _nonEmpty(cleanProgrammeText(_jStr(titles['tertiary']) ?? '', maxProgrammeTitle, multiline: false));
    }
    final syn = d['synopses'];
    String? desc;
    if (syn is Map) desc = _jStr(syn['medium']) ?? _jStr(syn['short']) ?? _jStr(syn['long']);
    items.add(ProgrammeItem(
      id: 'bbc:${cleanProgrammeText(id, 64, multiline: false)}',
      stationUuid: '',
      startUtc: start,
      endUtc: end,
      title: title,
      subtitle: sub,
      description: desc == null ? null : _nonEmpty(cleanProgrammeText(desc, maxProgrammeDescription)),
      genres: programmeGenresFor(registry, title: title),
      provider: provider,
    ));
  }
  return ProgrammeFile(ProgrammeFileStatus.ok, finalizeProgrammes(items));
}

/// ORF audioapi `…/broadcasts/{date}` (flat array).
ProgrammeFile parseOrfBroadcasts(String body, {required ProgrammeRegistry registry, String provider = 'orf_audioapi'}) {
  final root = _decodeJson(body);
  if (root is _BadJson) return const ProgrammeFile(ProgrammeFileStatus.error, [], 'bad JSON');
  if (root is! List) return const ProgrammeFile(ProgrammeFileStatus.none);
  final items = <ProgrammeItem>[];
  for (final d in root.take(maxProgrammesPerFile * 2)) {
    if (d is! Map) continue;
    final id = d['id'];
    int? start = d['start'] is int ? (d['start'] as int) ~/ 1000 : parseIsoInstant(_jStr(d['startISO']));
    int? end = d['end'] is int ? (d['end'] as int) ~/ 1000 : parseIsoInstant(_jStr(d['endISO']));
    if ((id is! int && id is! String) || start == null || end == null) continue;
    final programTitle = _nonEmpty(cleanProgrammeText(_jStr(d['programTitle']) ?? '', maxProgrammeTitle, multiline: false));
    final plainTitle = _nonEmpty(cleanProgrammeText(_jStr(d['title']) ?? '', maxProgrammeTitle, multiline: false));
    final title = programTitle ?? plainTitle;
    if (title == null) continue;
    final sub = programTitle != null && plainTitle != null && plainTitle != programTitle ? plainTitle : null;
    final desc = _jStr(d['subtitle']);
    final ressort = _jStr(d['ressort']);
    items.add(ProgrammeItem(
      id: 'orf:${cleanProgrammeText('$id', 32, multiline: false)}',
      stationUuid: '',
      startUtc: start,
      endUtc: end,
      title: title,
      subtitle: sub,
      description: desc == null ? null : _nonEmpty(cleanProgrammeText(desc, maxProgrammeDescription)),
      genres: programmeGenresFor(registry, title: title, orfRessort: ressort),
      provider: provider,
    ));
  }
  return ProgrammeFile(ProgrammeFileStatus.ok, finalizeProgrammes(items));
}

/// AzuraCast `/api/station/{shortcode}/schedule` (array; `{"code":404}` = none).
ProgrammeFile parseAzuraCastSchedule(String body, {required String host, required ProgrammeRegistry registry}) {
  final root = _decodeJson(body);
  if (root is _BadJson) return const ProgrammeFile(ProgrammeFileStatus.error, [], 'bad JSON');
  if (root is! List) return const ProgrammeFile(ProgrammeFileStatus.none);
  final items = <ProgrammeItem>[];
  for (final d in root.take(maxProgrammesPerFile)) {
    if (d is! Map) continue;
    final id = d['id'];
    final start = d['start_timestamp'] is int ? d['start_timestamp'] as int : parseIsoInstant(_jStr(d['start']));
    final end = d['end_timestamp'] is int ? d['end_timestamp'] as int : parseIsoInstant(_jStr(d['end']));
    if ((id is! int && id is! String) || start == null || end == null || end <= start) continue;
    final rawTitle = _jStr(d['title']) ?? _jStr(d['name']) ?? '';
    final title = cleanProgrammeText(rawTitle, maxProgrammeTitle, multiline: false);
    if (title.isEmpty) continue;
    final name = _jStr(d['name']) ?? rawTitle;
    final rawDesc = _jStr(d['description']);
    final desc = rawDesc == null || rawDesc == 'Playlist: $name' ? null : rawDesc;
    items.add(ProgrammeItem(
      id: 'azuracast:$host:${cleanProgrammeText('$id', 32, multiline: false)}:$start',
      stationUuid: '',
      startUtc: start,
      endUtc: end,
      title: title,
      description: desc == null ? null : _nonEmpty(cleanProgrammeText(desc, maxProgrammeDescription)),
      genres: programmeGenresFor(registry, title: title),
      provider: 'azuracast',
    ));
  }
  return ProgrammeFile(ProgrammeFileStatus.ok, finalizeProgrammes(items));
}

/// ABC Australia `programitems/search.json` (`items[]`, each with every airing in
/// `live[]`): one programme per airing of [serviceId] that starts in [fromUtc, toUtc),
/// deduplicated by start and title (fixtures README §7).
ProgrammeFile parseAbcAu(
  String body, {
  required ProgrammeRegistry registry,
  required String serviceId,
  required int fromUtc,
  required int toUtc,
  String provider = 'abc_au',
}) {
  final root = _decodeJson(body);
  if (root is _BadJson) return const ProgrammeFile(ProgrammeFileStatus.error, [], 'bad JSON');
  if (root is! Map || root['items'] is! List) return const ProgrammeFile(ProgrammeFileStatus.none);
  final items = <ProgrammeItem>[];
  final seen = <String>{};
  for (final d in (root['items'] as List).take(maxProgrammesPerFile * 2)) {
    if (d is! Map) continue;
    final arid = _jStr(d['arid']);
    final program = d['program'] is Map ? d['program'] as Map : const {};
    final title = cleanProgrammeText(_jStr(d['title']) ?? _jStr(program['title']) ?? '', maxProgrammeTitle, multiline: false);
    if (arid == null || title.isEmpty || d['live'] is! List) continue;
    final programTitle = cleanProgrammeText(_jStr(program['title']) ?? '', maxProgrammeTitle, multiline: false);
    final desc = _jStr(d['short_synopsis']) ?? _jStr(d['mini_synopsis']) ?? _jStr(program['short_synopsis']);
    final labels = <String>[
      if (d['categories'] is List)
        for (final c in (d['categories'] as List).take(10))
          if (c is Map) ...[
            ?_jStr(c['label']),
            if (c['parent_category'] is Map) ?_jStr((c['parent_category'] as Map)['label']),
          ],
    ];
    for (final live in (d['live'] as List).take(50)) {
      if (live is! Map || live['outlets'] is! List) continue;
      final ours = (live['outlets'] as List).any((o) =>
          o is Map && o['partof_service'] is Map && (o['partof_service'] as Map)['service_id'] == serviceId);
      if (!ours) continue;
      final start = parseIsoInstant(_jStr(live['start']));
      var end = parseIsoInstant(_jStr(live['end']));
      if (end == null && start != null && live['duration_seconds'] is int) end = start + (live['duration_seconds'] as int);
      if (start == null || end == null || start < fromUtc || start >= toUtc) continue;
      if (!seen.add('$start|$title')) continue;
      items.add(ProgrammeItem(
        id: 'abc:${cleanProgrammeText(arid, 32, multiline: false)}@$start',
        stationUuid: '',
        startUtc: start,
        endUtc: end,
        title: title,
        subtitle: programTitle.isNotEmpty && programTitle != title ? programTitle : null,
        description: desc == null ? null : _nonEmpty(cleanProgrammeText(desc, maxProgrammeDescription)),
        genres: programmeGenresFor(registry, labels: labels, title: title),
        provider: provider,
      ));
    }
  }
  return ProgrammeFile(ProgrammeFileStatus.ok, finalizeProgrammes(items));
}

final RegExp _hhmm = RegExp(r'^(\d{2}):(\d{2})$');
final RegExp _ymd = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

/// NPR Composer widget `…/day?date=D` (`onToday[]`): `date` + `start_time`/`end_time` are
/// the wall clock in the station's [zone]; `start_utc`/`end_utc` are ignored (their label
/// is the server's zone). Only entries of [date] (`YYYY-MM-DD`) are kept (README §8).
ProgrammeFile parseNprComposer(
  String body, {
  required ProgrammeRegistry registry,
  required String ucs,
  required String date,
  required LocalZone zone,
  String provider = 'npr_composer',
}) {
  final root = _decodeJson(body);
  if (root is _BadJson) return const ProgrammeFile(ProgrammeFileStatus.error, [], 'bad JSON');
  if (root is! Map || root['onToday'] is! List) return const ProgrammeFile(ProgrammeFileStatus.none);
  final dm = _ymd.firstMatch(date);
  if (dm == null) return const ProgrammeFile(ProgrammeFileStatus.none);
  final y = int.parse(dm.group(1)!), mo = int.parse(dm.group(2)!), da = int.parse(dm.group(3)!);
  final items = <ProgrammeItem>[];
  for (final d in (root['onToday'] as List).take(maxProgrammesPerFile * 2)) {
    if (d is! Map || d['date'] != date) continue;
    final id = _jStr(d['_id']);
    final s = _hhmm.firstMatch(_jStr(d['start_time']) ?? '');
    final e = _hhmm.firstMatch(_jStr(d['end_time']) ?? '');
    final program = d['program'];
    if (id == null || s == null || e == null || program is! Map) continue;
    final sh = int.parse(s.group(1)!), sm = int.parse(s.group(2)!);
    final eh = int.parse(e.group(1)!), em = int.parse(e.group(2)!);
    if (sh > 23 || sm > 59 || eh > 24 || em > 59 || (eh == 24 && em > 0)) continue;
    final start = localWallToEpoch(y, mo, da, sh, sm, zone);
    // 24:00, or an end at or before the start, is on the next day (21:00 → 00:00); the
    // next midnight in the zone (23 or 25 hours on DST days)
    final nextDay = eh == 24 || eh * 60 + em <= sh * 60 + sm;
    final endDay = DateTime.utc(y, mo, da + (nextDay ? 1 : 0));
    final end = localWallToEpoch(endDay.year, endDay.month, endDay.day, eh % 24, em, zone);
    final title = cleanProgrammeText(_jStr(program['name']) ?? '', maxProgrammeTitle, multiline: false);
    if (title.isEmpty) continue;
    final hosts = [
      if (program['hosts'] is List)
        for (final h in (program['hosts'] as List).take(10))
          if (h is Map) cleanProgrammeText(_jStr(h['name']) ?? '', 60, multiline: false),
    ].where((n) => n.isNotEmpty).toList();
    final format = _jStr(program['program_format']);
    final desc = _jStr(program['program_desc']);
    items.add(ProgrammeItem(
      id: 'composer:${cleanProgrammeText(ucs, 32, multiline: false)}:${cleanProgrammeText(id, 32, multiline: false)}',
      stationUuid: '',
      startUtc: start,
      endUtc: end,
      title: title,
      subtitle: hosts.isEmpty ? null : cleanProgrammeText(hosts.join(', '), maxProgrammeTitle, multiline: false),
      description: desc == null ? null : _nonEmpty(cleanProgrammeText(desc, maxProgrammeDescription)),
      genres: programmeGenresFor(registry, labels: [?format], title: title),
      provider: provider,
    ));
  }
  return ProgrammeFile(ProgrammeFileStatus.ok, finalizeProgrammes(items));
}
