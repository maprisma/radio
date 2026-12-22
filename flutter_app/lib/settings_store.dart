import 'dart:convert';
import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';

/// Keys read with a fixed type; a value of another type is dropped so the default applies.
const Set<String> _stringSettings = {
  'language',
  'appearance',
  'corners',
  'skin',
  'map_skin',
  'last_view',
  'default_view',
  'widget_background',
  'widget_background_color',
  'widget_skin',
  'widget_corners',
  'ai_share_favorites_helper',
  'translation_source_lang',
  'translation_target_lang',
  'translation_helper_id',
};
const Set<String> _boolSettings = {
  'show_borders',
  'auto_rotate',
  'day_night',
  'map_show_podcasts',
  'youtube_enabled',
  'screenshot_key',
  'favorites_open',
  'drawer_open',
  'ai_token_hint',
  'ai_share_favorites',
  'ai_typed_only',
  'muted',
  'programme_stop_at_end',
  'start_small_view',
  'hide_map',
  'widget_always_on_top',
  'widget_animations',
  'mpris_bridge_enabled',
};
const Set<String> _numberSettings = {'volume', 'left_width', 'right_width'};

/// Type-tolerant settings: string keys only, known fields of the wrong type (or non-finite
/// numbers) removed, so a hand-edited or damaged `settings.json` falls back to defaults
/// instead of throwing at start-up or while a widget is built.
Map<String, dynamic> sanitizeSettings(Map<dynamic, dynamic> raw) {
  final out = <String, dynamic>{};
  raw.forEach((key, value) {
    if (key is! String) return;
    if (_stringSettings.contains(key) && value is! String) return;
    if (_boolSettings.contains(key) && value is! bool) return;
    if (_numberSettings.contains(key) && !(value is num && value.isFinite)) {
      return;
    }
    out[key] = value;
  });
  return out;
}

/// Persistent settings store at `~/.config/maprisma-radio/settings.json`.
class SettingsStore {
  SettingsStore(this.filePath);

  final String filePath;

  Map<String, dynamic> read() {
    try {
      final raw = readRegularNoFollow(filePath);
      if (raw.trim().isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is Map) return sanitizeSettings(decoded);
    } on Object {
      // Missing or invalid settings default to empty map.
    }
    return {};
  }

  void set(String key, Object? value) => setMany({key: value});

  void setMany(Map<String, Object?> updates) {
    final parent = File(filePath).parent.path;
    makePrivateFolder(parent);
    withFileLock('$filePath.lock', () {
      final current = read();
      updates.forEach((key, value) {
        if (value == null) {
          current.remove(key);
        } else {
          current[key] = value;
        }
      });
      atomicPrivateWrite(filePath, jsonEncode(current));
    });
  }
}
