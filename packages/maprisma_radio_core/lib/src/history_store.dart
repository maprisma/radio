import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart';

import 'station.dart';

/// A single station entry in the Recently Played history list.
class HistoryEntry {
  const HistoryEntry({
    required this.station,
    this.lastTitle = '',
    this.playedAtMs = 0,
  });

  final RadioStation station;
  final String lastTitle;
  final int playedAtMs;

  HistoryEntry copyWith({
    RadioStation? station,
    String? lastTitle,
    int? playedAtMs,
  }) => HistoryEntry(
    station: station ?? this.station,
    lastTitle: lastTitle ?? this.lastTitle,
    playedAtMs: playedAtMs ?? this.playedAtMs,
  );

  Map<String, dynamic> toJson() => {
    'station': station.toJson(),
    'lastTitle': lastTitle,
    'playedAtMs': playedAtMs,
  };

  /// Parses one stored entry; null for anything malformed (never throws).
  static HistoryEntry? fromJson(Map<String, dynamic> map) {
    try {
      final rawStation = map['station'];
      final st = rawStation is Map
          ? RadioStation.fromJson(Map<String, dynamic>.from(rawStation))
          : RadioStation.fromJson(map);
      if (st == null) return null;
      final rawTitle = map['lastTitle'];
      final title = rawTitle is String
          ? cleanLabelText(rawTitle, maxLength: 180)
          : '';
      return HistoryEntry(
        station: st,
        lastTitle: title,
        playedAtMs: storedTimestampMs(map['playedAtMs']),
      );
    } on Object {
      return null;
    }
  }
}

/// Persistent Recently Played station history (newest first, capped at [maxItems]).
class HistoryStore {
  HistoryStore(this.filePath, {this.maxItems = 25});

  final String filePath;
  final int maxItems;
  final List<HistoryEntry> _items = [];

  List<HistoryEntry> get items => List.unmodifiable(_items);
  bool get isEmpty => _items.isEmpty;
  int get length => _items.length;

  List<HistoryEntry> load() {
    _items.clear();
    try {
      final raw = readRegularNoFollow(filePath);
      if (raw.trim().isEmpty) return items;
      final decoded = jsonDecode(raw);
      final list = decoded is Map ? decoded['history'] : decoded;
      if (list is List) {
        final seen = <String>{};
        for (final rawEntry in list) {
          if (rawEntry is! Map) continue;
          final HistoryEntry? entry;
          try {
            entry = HistoryEntry.fromJson(Map<String, dynamic>.from(rawEntry));
          } on Object {
            continue; // one bad entry never discards the others
          }
          if (entry != null && seen.add(entry.station.uuid)) {
            _items.add(entry);
            if (_items.length >= maxItems) break;
          }
        }
      }
    } on Object {
      // Keep empty list on missing or corrupt history file.
    }
    return items;
  }

  void save() {
    try {
      final parent = File(filePath).parent.path;
      makePrivateFolder(parent);
      final payload = jsonEncode({
        'version': 1,
        'history': [for (final e in _items) e.toJson()],
      });
      withFileLock('$filePath.lock', () {
        atomicPrivateWrite(filePath, payload);
      });
    } on Object {
      // History write failure must not interrupt playback.
    }
  }

  void record(RadioStation station, {String lastTitle = ''}) {
    var prevTitle = '';
    final existingIdx = _items.indexWhere(
      (e) => e.station.uuid == station.uuid,
    );
    if (existingIdx >= 0) {
      prevTitle = _items[existingIdx].lastTitle;
      _items.removeAt(existingIdx);
    }
    final trimmed = lastTitle.trim();
    final clipped = trimmed.length > 180 ? trimmed.substring(0, 180) : trimmed;
    _items.insert(
      0,
      HistoryEntry(
        station: station,
        lastTitle: clipped.isNotEmpty ? clipped : prevTitle,
        playedAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    if (_items.length > maxItems) {
      _items.removeRange(maxItems, _items.length);
    }
    save();
  }

  bool updateTrack(String uuid, String title) {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return false;
    final clipped = trimmed.length > 180 ? trimmed.substring(0, 180) : trimmed;
    final idx = _items.indexWhere((e) => e.station.uuid == uuid);
    if (idx < 0 || _items[idx].lastTitle == clipped) return false;
    _items[idx] = _items[idx].copyWith(lastTitle: clipped);
    save();
    return true;
  }

  bool renameStation(String uuid, String? customName) {
    final idx = _items.indexWhere((e) => e.station.uuid == uuid);
    if (idx < 0) return false;
    final trimmed = customName?.trim() ?? '';
    _items[idx] = _items[idx].copyWith(
      station: _items[idx].station.copyWith(
        customName: trimmed.isEmpty ? null : trimmed,
        clearCustomName: trimmed.isEmpty,
      ),
    );
    save();
    return true;
  }

  void clear() {
    _items.clear();
    save();
  }
}
