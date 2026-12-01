import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart';

import 'mpv_player.dart';
import 'station.dart';

/// Persists the last selected station so the bar icon's "Play" works even after restart
/// or when the window was closed while stopped.
class LastStationStore {
  LastStationStore(this.filePath);

  final String filePath;

  RadioStation? load() {
    try {
      final raw = readRegularNoFollow(filePath);
      if (raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return RadioStation.fromJson(Map<String, dynamic>.from(decoded));
      }
    } on Object {
      // Missing or invalid file.
    }
    return null;
  }

  void save(RadioStation station) {
    try {
      final parent = File(filePath).parent.path;
      makePrivateFolder(parent);
      withFileLock('$filePath.lock', () {
        atomicPrivateWrite(filePath, jsonEncode(station.toJson()));
      });
    } on Object {
      // Never break playback on disk error.
    }
  }
}

/// Atomically publishes live playback state to `$XDG_RUNTIME_DIR/maprisma-radio/playback.json`
/// for the SNI tray icon and COSMIC panel applet (verified by PID + `/proc/self/stat` start time).
class PlaybackStatePublisher {
  PlaybackStatePublisher(this.filePath) : _startTime = _readOwnStartTime();

  final String filePath;
  final int _startTime;

  static int _readOwnStartTime() {
    try {
      final stat = File('/proc/self/stat').readAsStringSync();
      final idx = stat.lastIndexOf(')');
      if (idx < 0) return 0;
      final fields = stat
          .substring(idx + 1)
          .trim()
          .split(RegExp(r'\s+'));
      if (fields.length > 19) {
        return int.tryParse(fields[19]) ?? 0;
      }
    } on Object {
      // Non-Linux / test fallback.
    }
    return 0;
  }

  static String _wireStatus(PlaybackStatus status) => switch (status) {
        PlaybackStatus.connecting ||
        PlaybackStatus.buffering ||
        PlaybackStatus.playing =>
          'playing',
        PlaybackStatus.paused => 'paused',
        PlaybackStatus.stopped || PlaybackStatus.error => 'stopped',
      };

  static String _truncate(String s, int maxChars) {
    if (s.length <= maxChars) return s;
    var end = maxChars - 1;
    final last = s.codeUnitAt(end - 1);
    if (last >= 0xd800 && last <= 0xdbff) end--; // keep surrogate pairs whole
    return '${s.substring(0, end)}…';
  }

  void publish(PlaybackSnapshot snapshot) {
    if (_startTime <= 0) return;
    try {
      final parent = File(filePath).parent.path;
      makePrivateFolder(parent);
      final payload = jsonEncode({
        'pid': pid,
        'start': _startTime,
        'status': _wireStatus(snapshot.status),
        'station': _truncate(snapshot.station?.displayName ?? '', 160),
        'title': snapshot.isActive ? _truncate(snapshot.streamTitle, 240) : '',
        'has_station': snapshot.station != null,
      });
      atomicPrivateWrite(filePath, payload);
    } on Object {
      // Never interrupt playback if runtime dir is unavailable.
    }
  }

  void clear() {
    try {
      if (FileSystemEntity.typeSync(filePath, followLinks: false) !=
          FileSystemEntityType.notFound) {
        File(filePath).deleteSync();
      }
    } on Object {
      // Ignore cleanup errors on exit.
    }
  }
}
