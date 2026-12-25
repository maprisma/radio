import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/app.dart';
import 'package:maprisma_radio/radio_model.dart';
import 'package:maprisma_radio/services.dart';
import 'package:maprisma_radio/settings_page.dart';
import 'package:maprisma_radio/settings_store.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/skin.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late RadioServices services;

  setUp(() {
    configureLanguage('en');
    tmp = Directory.systemTemp.createTempSync('maprisma-radio-skin-');
    final paths = RadioPaths(
      configDir: p.join(tmp.path, 'config'),
      cacheDir: p.join(tmp.path, 'cache'),
      runtimeDir: p.join(tmp.path, 'run'),
    );
    services = RadioServices(
      paths: paths,
      settings: SettingsStore(paths.settingsFile),
      favorites: FavoritesStore(paths.favoritesFile),
      lastStation: LastStationStore(paths.lastStationFile),
      playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
      client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
      player: FakeRadioPlayer(),
      readLook: () async => const {},
      autoLoadCatalog: false,
    );
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('normalizeAppSkin and resolveAppSkin handle follow, native, and skins', () {
    expect(normalizeAppSkin(null), followSkin);
    expect(normalizeAppSkin(''), followSkin);
    expect(normalizeAppSkin('follow'), followSkin);
    expect(normalizeAppSkin('unknown'), 'native');
    for (final s in appSkins) {
      expect(normalizeAppSkin(' ${s.toUpperCase()} '), s);
    }

    expect(resolveAppSkin('follow', globalSkin: 'cozy'), 'cozy');
    expect(resolveAppSkin('follow', globalSkin: 'unknown'), 'native');
    expect(resolveAppSkin('terminal', globalSkin: 'cozy'), 'terminal');
    expect(resolveAppSkin('native', globalSkin: 'cozy'), 'native');

    final xdg = p.join(tmp.path, 'xdg');
    final env = Platform.isWindows
        ? {'USERPROFILE': tmp.path, 'APPDATA': xdg}
        : {'HOME': tmp.path, 'XDG_CONFIG_HOME': xdg};
    expect(resolveAppSkin('follow', env: env), 'native');
    final winFile = File(p.join(xdg, 'maprisma', 'windows.json'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({skinKey: 'synthwave'}));
    expect(winFile.existsSync(), isTrue);
    expect(resolveAppSkin('follow', env: env), 'synthwave');
  });

  test('SettingsStore sanitizes non-string skin values', () {
    final file = File(services.paths.settingsFile)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('{"skin": 123}');
    expect(SettingsStore(file.path).read().containsKey(skinKey), isFalse);
    services.settings.set(skinKey, 'zen');
    expect(services.settings.read()[skinKey], 'zen');
  });

  testWidgets('Settings › App skin row lists perAppSkins and updates setting', (tester) async {
    final model = RadioModel(services, deferTimerSync: true);
    String? changedKey;
    Object? changedValue;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RadioSettingsPage(
            settings: const {skinKey: 'follow'},
            model: model,
            onSetting: (k, v) {
              changedKey = k;
              changedValue = v;
            },
            onBack: () {},
          ),
        ),
      ),
    );

    final row = find.byKey(const ValueKey('settings-skin'));
    expect(row, findsOneWidget);
    final dropdown = find.descendant(
      of: row,
      matching: find.byType(DropdownButton<String>),
    );
    await tester.ensureVisible(dropdown);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();

    for (final s in perAppSkins) {
      expect(find.text(skinLabel(s, tr)), findsWidgets);
    }

    await tester.tap(find.text(skinLabel('synthwave', tr)).last);
    await tester.pumpAndSettle();
    expect(changedKey, skinKey);
    expect(changedValue, 'synthwave');
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
  });

  testWidgets('RadioApp resolves follow skin from global windows.json', (tester) async {
    final xdg = p.join(tmp.path, 'xdg');
    final env = Platform.isWindows
        ? {'USERPROFILE': tmp.path, 'APPDATA': xdg}
        : {'HOME': tmp.path, 'XDG_CONFIG_HOME': xdg};
    File(p.join(xdg, 'maprisma', 'windows.json'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({skinKey: 'cozy'}));

    await tester.pumpWidget(
      RadioApp(
        services: services,
        relook: null,
        windowEnvironment: env,
      ),
    );
    await tester.pump();

    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(AppSkin.of(tester.element(find.byType(Scaffold).first))?.skin ?? app.theme?.extension<AppSkin>()?.skin, 'cozy');
  });
}
