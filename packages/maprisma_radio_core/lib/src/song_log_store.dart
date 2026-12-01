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

  static SongLogEntry? fromJson(Map<String, dynamic> map) {
    final title = (map['title'] as String? ?? '').trim();
    if (title.isEmpty) return null;
    final clipped = title.length > 180 ? title.substring(0, 180) : title;
    final stName =
        (map['stationName'] as String? ?? map['station_name'] as String? ?? '')
            .trim();
    final stUuid =
        (map['stationUuid'] as String? ?? map['station_uuid'] as String? ?? '')
            .trim();
    final rawTs = map['heardAtMs'] ?? map['heard_at'];
    var ts = 0;
    if (rawTs is num && rawTs.isFinite) {
      ts = rawTs.clamp(0, 253402300799999).toInt(); // up to year 9999 (DateTime-safe)
      if (ts > 0 && ts < 10000000000) ts *= 1000;
    }
    return SongLogEntry(
      title: clipped,
      stationName: stName,
      stationUuid: stUuid,
      heardAtMs: ts,
    );
  }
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
          if (item is Map) {
            final entry = SongLogEntry.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (entry != null) {
              _items.add(entry);
              if (_items.length >= maxItems) break;
            }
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
    final trimmed = title.trim();
    if (trimmed.isEmpty ||
        trimmed.toLowerCase() == station.displayName.toLowerCase()) {
      return false;
    }
    final clipped = trimmed.length > 180 ? trimmed.substring(0, 180) : trimmed;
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
