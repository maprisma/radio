// settings.json with wrong field types falls back to defaults (0.7.3).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/settings_store.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('radio-settings-'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('wrong field types are dropped, good fields kept', () {
    final file = File('${dir.path}/settings.json')
      ..writeAsStringSync(
        '{"language": 7, "appearance": ["dark"], "corners": {"a": 1}, '
        '"map_skin": true, "last_view": 3.5, "volume": "loud", '
        '"left_width": "wide", "right_width": 1e400, "muted": "yes", '
        '"show_borders": 0, "start_small_view": "yes", "hide_map": 1, '
        '"window_size": [800, 600], "ai_helper": "auto", '
        '"favorites_open": true, "theme": "x"}',
      );
    final s = SettingsStore(file.path).read();
    for (final key in [
      'language',
      'appearance',
      'corners',
      'map_skin',
      'last_view',
      'volume',
      'left_width',
      'right_width',
      'muted',
      'show_borders',
      'start_small_view',
      'hide_map',
    ]) {
      expect(s.containsKey(key), isFalse, reason: key);
    }
    expect(s['favorites_open'], isTrue);
    expect(s['ai_helper'], 'auto');
    expect(s['window_size'], [800, 600]);
    expect(s['theme'], 'x');
    // the casts used by the app never throw on what read() returns
    expect(() => s['language'] as String?, returnsNormally);
    expect(() => (s['volume'] as num?)?.toDouble() ?? 80.0, returnsNormally);
  });

  test('a later write keeps going after a damaged field', () {
    final file = File('${dir.path}/settings.json')
      ..writeAsStringSync('{"language": 7, "volume": 42}');
    final store = SettingsStore(file.path);
    store.set('appearance', 'dark');
    final saved = jsonDecode(file.readAsStringSync()) as Map;
    expect(saved['appearance'], 'dark');
    expect(saved['volume'], 42);
    expect(saved.containsKey('language'), isFalse);
  });

  test('a list or garbage file reads as empty', () {
    final file = File('${dir.path}/settings.json')..writeAsStringSync('[1,2]');
    expect(SettingsStore(file.path).read(), isEmpty);
    file.writeAsStringSync('{not json');
    expect(SettingsStore(file.path).read(), isEmpty);
  });
}
