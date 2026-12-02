import 'dart:io';
import 'dart:typed_data';

import 'schedule.dart';

// IANA time zones from the system's tz database (`/usr/share/zoneinfo`, TZif, RFC 8536).
// Dart has no zone database built in; programme files of providers outside the EU (and
// stations with their own `timezone`) need real zone rules. Without the database the
// caller falls back to UTC (documented in the README).

/// A valid IANA zone name ("America/Denver", "Etc/GMT+5"), at most 64 characters.
final RegExp ianaZoneNamePattern = RegExp(r'^[A-Za-z][A-Za-z0-9_+\-]*(/[A-Za-z0-9_+\-]+){0,2}$');

bool isIanaZoneName(String name) => name.length <= 64 && ianaZoneNamePattern.hasMatch(name);

/// Root of the tz database (tests may point elsewhere).
String ianaZoneRoot = '/usr/share/zoneinfo';

final Map<String, LocalZone?> _zoneCache = {};

/// The zone [name] from the system tz database, or null (bad name, missing database or a
/// file that is not TZif).
LocalZone? ianaZoneByName(String name) {
  if (!isIanaZoneName(name)) return null;
  final key = '$ianaZoneRoot|$name';
  if (_zoneCache.containsKey(key)) return _zoneCache[key];
  LocalZone? zone;
  try {
    final f = File('$ianaZoneRoot/$name');
    if (f.statSync().type == FileSystemEntityType.file && f.lengthSync() <= 256 * 1024) {
      zone = TzifZone.parse(name, f.readAsBytesSync());
    }
  } on Object {
    zone = null;
  }
  if (_zoneCache.length > 64) _zoneCache.clear();
  return _zoneCache[key] = zone;
}

/// The zone of a programme file: the EU rule for the known European zones, else the tz
/// database, else UTC.
LocalZone programmeZoneByName(String name) =>
    name == 'UTC' ? const FixedOffsetZone(0) : (euZoneByName(name) ?? ianaZoneByName(name) ?? const FixedOffsetZone(0));

/// A TZif zone: transitions, plus the POSIX TZ footer for instants after the last one.
class TzifZone extends LocalZone {
  TzifZone._(this.name, this._times, this._offsets, this._initial, this._footer);

  @override
  final String name;
  final List<int> _times;
  final List<int> _offsets;
  final int _initial;
  final PosixTzRule? _footer;

  /// Parses TZif bytes (version 1 or the 64-bit block of version 2+). Throws
  /// [FormatException] for anything else.
  static TzifZone parse(String name, Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    var pos = 0;
    ({int isut, int isstd, int leap, int time, int type, int chars, int version}) header() {
      if (bytes.length < pos + 44 || String.fromCharCodes(bytes.sublist(pos, pos + 4)) != 'TZif') {
        throw const FormatException('not TZif');
      }
      final v = bytes[pos + 4];
      int c(int i) => data.getUint32(pos + 20 + i * 4);
      final h = (isut: c(0), isstd: c(1), leap: c(2), time: c(3), type: c(4), chars: c(5), version: v);
      // RFC 8536: isut/isstd are 0 or the type count
      if (h.time > 4000 || h.type == 0 || h.type > 256 || h.chars > 4096 || h.leap > 1000 ||
          (h.isut != 0 && h.isut != h.type) || (h.isstd != 0 && h.isstd != h.type)) {
        throw const FormatException('TZif counts');
      }
      pos += 44;
      return h;
    }

    var h = header();
    var timeSize = 4;
    if (h.version != 0) {
      // skip the 32-bit block, read the 64-bit one
      pos += h.time * 4 + h.time + h.type * 6 + h.chars + h.leap * 8 + h.isstd + h.isut;
      h = header();
      timeSize = 8;
    }
    final need = h.time * timeSize + h.time + h.type * 6 + h.chars + h.leap * (timeSize + 4) + h.isstd + h.isut;
    if (bytes.length < pos + need) throw const FormatException('TZif truncated');
    final times = <int>[];
    for (var i = 0; i < h.time; i++) {
      times.add(timeSize == 8 ? data.getInt64(pos + i * 8) : data.getInt32(pos + i * 4));
    }
    pos += h.time * timeSize;
    final idx = bytes.sublist(pos, pos + h.time);
    pos += h.time;
    final typeOffsets = <int>[];
    for (var i = 0; i < h.type; i++) {
      final off = data.getInt32(pos + i * 6);
      if (off.abs() > 26 * 3600) throw const FormatException('TZif offset');
      typeOffsets.add(off);
    }
    pos += h.type * 6 + h.chars + h.leap * (timeSize + 4) + h.isstd + h.isut;
    final offsets = <int>[];
    for (final i in idx) {
      if (i >= h.type) throw const FormatException('TZif type index');
      offsets.add(typeOffsets[i]);
    }
    PosixTzRule? footer;
    if (h.version != 0 && pos < bytes.length && bytes[pos] == 0x0a) {
      final end = bytes.indexOf(0x0a, pos + 1);
      if (end > pos && end - pos < 128) footer = PosixTzRule.tryParse(String.fromCharCodes(bytes.sublist(pos + 1, end)));
    }
    return TzifZone._(name, times, offsets, typeOffsets.first, footer);
  }

  @override
  int offsetSeconds(int epochSeconds) {
    if (_times.isEmpty || epochSeconds < _times.first) {
      return _times.isEmpty && _footer != null ? _footer.offsetAt(epochSeconds) : _initial;
    }
    if (epochSeconds >= _times.last && _footer != null) return _footer.offsetAt(epochSeconds);
    var lo = 0, hi = _times.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_times[mid] <= epochSeconds) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return _offsets[lo];
  }
}

/// A POSIX TZ string as in a TZif footer: `AEST-10AEDT,M10.1.0,M4.1.0/3`, `MST7MDT,M3.2.0,M11.1.0`,
/// `<+0530>-5:30`. Offsets are stored east-positive.
class PosixTzRule {
  PosixTzRule._(this.std, this.dst, this._start, this._end);

  final int std;
  final int? dst;
  final _RuleDate? _start;
  final _RuleDate? _end;

  static PosixTzRule? tryParse(String s) {
    var i = 0;
    bool name() {
      if (i < s.length && s[i] == '<') {
        final e = s.indexOf('>', i);
        if (e < 0) return false;
        i = e + 1;
        return true;
      }
      final st = i;
      while (i < s.length && RegExp('[A-Za-z]').hasMatch(s[i])) {
        i++;
      }
      return i - st >= 3;
    }

    int? time() {
      var sign = 1;
      if (i < s.length && (s[i] == '+' || s[i] == '-')) {
        if (s[i] == '-') sign = -1;
        i++;
      }
      final parts = <int>[];
      for (var n = 0; n < 3; n++) {
        final st = i;
        while (i < s.length && s.codeUnitAt(i) >= 48 && s.codeUnitAt(i) <= 57) {
          i++;
        }
        if (i == st || i - st > 3) return null;
        parts.add(int.parse(s.substring(st, i)));
        if (i < s.length && s[i] == ':' && n < 2) {
          i++;
        } else {
          break;
        }
      }
      final v = parts[0] * 3600 + (parts.length > 1 ? parts[1] * 60 : 0) + (parts.length > 2 ? parts[2] : 0);
      return sign * v;
    }

    _RuleDate? date() {
      if (i >= s.length || s[i] != ',') return null;
      i++;
      final m = RegExp(r'^M(\d{1,2})\.(\d)\.(\d)|^J(\d{1,3})|^(\d{1,3})').matchAsPrefix(s.substring(i));
      if (m == null) return null;
      i += m.end;
      var at = 7200;
      if (i < s.length && s[i] == '/') {
        i++;
        final t = time();
        if (t == null) return null;
        at = t;
      }
      if (m.group(1) != null) {
        final mo = int.parse(m.group(1)!), w = int.parse(m.group(2)!), d = int.parse(m.group(3)!);
        if (mo < 1 || mo > 12 || w < 1 || w > 5 || d > 6) return null;
        return _RuleDate.m(mo, w, d, at);
      }
      final n = int.parse(m.group(4) ?? m.group(5)!);
      if (m.group(4) != null && (n < 1 || n > 365)) return null;
      if (m.group(5) != null && n > 365) return null;
      return _RuleDate.n(n, julian: m.group(4) != null, at: at);
    }

    if (!name()) return null;
    final stdWest = time();
    if (stdWest == null || stdWest.abs() > 25 * 3600) return null;
    final std = -stdWest;
    if (i >= s.length) return PosixTzRule._(std, null, null, null);
    if (!name()) return null;
    var dst = std + 3600;
    if (i < s.length && s[i] != ',') {
      final dWest = time();
      if (dWest == null || dWest.abs() > 25 * 3600) return null;
      dst = -dWest;
    }
    final start = date(), end = date();
    if (start == null || end == null || i != s.length) return null;
    return PosixTzRule._(std, dst, start, end);
  }

  int offsetAt(int epoch) {
    final d = dst;
    if (d == null || _start == null || _end == null) return std;
    final year = DateTime.fromMillisecondsSinceEpoch(epoch * 1000, isUtc: true).year;
    // transition instants in UTC: start is given in standard time, end in daylight time
    for (final y in [year - 1, year, year + 1]) {
      final s = _start.localSeconds(y) - std;
      final e = _end.localSeconds(y) - d;
      if (s < e) {
        if (epoch >= s && epoch < e) return d;
      } else {
        // southern hemisphere: DST spans the turn of the year
        final eNext = _end.localSeconds(y + 1) - d;
        if (epoch >= s && epoch < eNext) return d;
      }
    }
    return std;
  }
}

class _RuleDate {
  _RuleDate.m(this.month, this.week, this.weekday, this.at) : n = 0, julian = false;
  _RuleDate.n(this.n, {required this.julian, required this.at}) : month = 0, week = 0, weekday = 0;

  final int month, week, weekday, n, at;
  final bool julian;

  /// Local seconds since the epoch of this rule in [year].
  int localSeconds(int year) {
    DateTime day;
    if (month > 0) {
      final first = DateTime.utc(year, month, 1);
      // weekday: 0 = Sunday; Dart: 7 = Sunday
      final firstWd = first.weekday % 7;
      var dom = 1 + (weekday - firstWd + 7) % 7 + (week - 1) * 7;
      final last = DateTime.utc(year, month + 1, 0).day;
      while (dom > last) {
        dom -= 7;
      }
      day = DateTime.utc(year, month, dom);
    } else if (julian) {
      // Jn: 1..365, February 29 never counted
      final leap = DateTime.utc(year, 2, 29).month == 2;
      day = DateTime.utc(year, 1, n + (leap && n >= 60 ? 1 : 0));
    } else {
      day = DateTime.utc(year, 1, 1 + n);
    }
    return day.millisecondsSinceEpoch ~/ 1000 + at;
  }
}
