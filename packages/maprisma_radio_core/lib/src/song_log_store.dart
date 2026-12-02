import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart';

import 'station.dart';

/// A single heard song entry in the "Songs I Heard" discovery log.
class SongLogEntry {
  const SongLogEntry({
    required this.title,
    required this.stationName,
    required this.stationUuid,
    this.heardAtMs = 0,
  });

  final String title;
  final String stationName;
  final String stationUuid;
  final int heardAtMs;

  Map<String, dynamic> toJson() => {
    'title': title,
    'stationName': stationName,
    'stationUuid': stationUuid,
    'heardAtMs': heardAtMs,
  };

  /// Parses one stored entry; null for anything malformed (never throws).
  static SongLogEntry? fromJson(Map<String, dynamic> map) {
    try {
      final title = cleanLabelText(_str(map['title']) ?? '', maxLength: 180);
      if (title.isEmpty) return null;
      final stName = cleanLabelText(
        _str(map['stationName']) ?? _str(map['station_name']) ?? '',
      );
      final stUuid =
          (_str(map['stationUuid']) ?? _str(map['station_uuid']) ?? '').trim();
      final rawTs = map['heardAtMs'] ?? map['heard_at'];
      var ts = storedTimestampMs(rawTs);
      // a timestamp in seconds becomes milliseconds
      if (ts > 0 && ts < 10000000000) ts = storedTimestampMs(ts * 1000);
      return SongLogEntry(
        title: title,
        stationName: stName,
        stationUuid: stUuid,
        heardAtMs: ts,
      );
    } on Object {
      return null;
    }
  }

  static String? _str(Object? v) => v is String ? v : null;
}

/// Persisted "Songs I Heard" log (newest first, capped at [maxItems]).
class SongLogStore {
  SongLogStore(this.filePath, {this.maxItems = 200});

  final String filePath;
  final int maxItems;
  final List<SongLogEntry> _items = [];

  List<SongLogEntry> get items => List.unmodifiable(_items);
  bool get isEmpty => _items.isEmpty;
  int get length => _items.length;

  List<SongLogEntry> load() {
    _items.clear();
    try {
      final raw = readRegularNoFollow(filePath);
      if (raw.trim().isEmpty) return items;
      final decoded = jsonDecode(raw);
      final list = decoded is Map ? decoded['songs'] : decoded;
      if (list is List) {
        for (final item in list) {
          if (item is! Map) continue;
          final SongLogEntry? entry;
          try {
            entry = SongLogEntry.fromJson(Map<String, dynamic>.from(item));
          } on Object {
            continue; // one bad entry never discards the others
          }
          if (entry != null) {
            _items.add(entry);
            if (_items.length >= maxItems) break;
          }
        }
      }
    } on Object {
      // Keep empty list on corrupt file.
    }
    return items;
  }

  void save() {
    try {
      final parent = File(filePath).parent.path;
      makePrivateFolder(parent);
      final payload = jsonEncode({
        'version': 1,
        'songs': [for (final e in _items) e.toJson()],
      });
      withFileLock('$filePath.lock', () {
        atomicPrivateWrite(filePath, payload);
      });
    } on Object {
      // Write errors must not interrupt playback.
    }
  }

  bool record(RadioStation station, String title) {
    final clipped = cleanLabelText(title, maxLength: 180);
    // the station name is clipped the same way: a long name sent as the ICY title is no song
    if (clipped.isEmpty ||
        clipped.toLowerCase() ==
            cleanLabelText(station.displayName, maxLength: 180).toLowerCase()) {
      return false;
    }
    if (_items.isNotEmpty &&
        _items.first.title == clipped &&
        _items.first.stationUuid == station.uuid) {
      return false;
    }
    _items.removeWhere(
      (e) => e.title == clipped && e.stationUuid == station.uuid,
    );
    _items.insert(
      0,
      SongLogEntry(
        title: clipped,
        stationName: station.displayName,
        stationUuid: station.uuid,
        heardAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    if (_items.length > maxItems) {
      _items.removeRange(maxItems, _items.length);
    }
    save();
    return true;
  }

  void clear() {
    _items.clear();
    save();
  }
}
