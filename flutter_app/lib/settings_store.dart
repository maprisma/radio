import 'dart:convert';
import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';

/// Persistent settings store at `~/.config/maprisma-radio/settings.json`.
class SettingsStore {
  SettingsStore(this.filePath);

  final String filePath;

  Map<String, dynamic> read() {
    try {
      final raw = readRegularNoFollow(filePath);
      if (raw.trim().isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } on Object {
      // Missing or invalid settings default to empty map.
    }
    return {};
  }

  void set(String key, Object? value) {
    final parent = File(filePath).parent.path;
    makePrivateFolder(parent);
    withFileLock('$filePath.lock', () {
      final current = read();
      if (value == null) {
        current.remove(key);
      } else {
        current[key] = value;
      }
      atomicPrivateWrite(filePath, jsonEncode(current));
    });
  }
}
