import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/app.dart';
import 'package:maprisma_radio/earth_globe.dart';
import 'package:maprisma_radio/now_playing_bar.dart';
import 'package:maprisma_radio/services.dart';
import 'package:maprisma_radio/settings_store.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late RadioPaths paths;
  late RadioServices services;
  final dlf = buildSeedStations().firstWhere((s) => s.uuid == 'seed-dlf-de');
  final jazz = buildSeedStations().firstWhere(
    (s) => s.uuid == 'seed-swissjazz-ch',
  );

  RadioServices buildServices() {
    final s = RadioServices(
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
    s.favorites
      ..add(dlf)
      ..add(jazz);
    return s;
  }

  setUp(() {
    configureLanguage('en');
    tmp = Directory.systemTemp.createTempSync('maprisma-radio-viewopts-');
    paths = RadioPaths(
      configDir: p.join(tmp.path, 'config'),
      cacheDir: p.join(tmp.path, 'cache'),
      runtimeDir: p.join(tmp.path, 'run'),
    );
    services = buildServices();
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpUi(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pumpApp(
    WidgetTester tester, {
    Size size = const Size(1280, 820),
    RadioServices? customServices,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('maprisma-radio/window'),
      (call) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('maprisma-radio/window'),
        null,
      ),
    );
    await tester.pumpWidget(
      RadioApp(services: customServices ?? services, relook: null),
    );
    await pumpUi(tester);
  }

  testWidgets(
    'start_small_view opens compact mini-player and expands to full view',
    (tester) async {
      services.settings.set('start_small_view', true);
      await pumpApp(tester, size: const Size(520, 620));

      expect(find.byKey(const ValueKey('small-view')), findsOneWidget);
      expect(find.byType(NowPlayingBar), findsOneWidget);
      expect(find.byType(EarthGlobe), findsNothing);
      expect(find.byKey(const ValueKey('view-tabs')), findsNothing);
      expect(find.byKey(const ValueKey('category-chips')), findsNothing);
      expect(tester.takeException(), isNull);

      // Switch between Favorites, Stations, and Up Next inside small view
      await tester.tap(find.byKey(const ValueKey('small-tab-stations')));
      await pumpUi(tester);
      expect(find.byKey(const ValueKey('small-search')), findsOneWidget);
      expect(tester.takeException(), isNull);

      final queueTab = find.byKey(const ValueKey('small-tab-queue'));
      await tester.ensureVisible(queueTab);
      await pumpUi(tester);
      await tester.tap(queueTab);
      await pumpUi(tester);
      expect(find.byKey(const ValueKey('up-next-panel')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Expand to full view
      await tester.tap(find.byKey(const ValueKey('expand-full-view')));
      await pumpUi(tester);
      expect(find.byKey(const ValueKey('small-view')), findsNothing);
      expect(find.byType(EarthGlobe), findsOneWidget);
      expect(find.byKey(const ValueKey('explore-mode-toggle')), findsOneWidget);

      // Enter small view again from the rail button
      final smallBtn = find.byKey(const ValueKey('toggle-small-view'));
      expect(smallBtn, findsOneWidget);

      await tester.tap(smallBtn);
      await pumpUi(tester);
      expect(find.byKey(const ValueKey('small-view')), findsOneWidget);
    },
  );

  testWidgets(
    'Explore mode toggle switches between 3D Globe, 2D Map, and List (hide_map)',
    (tester) async {
      await pumpApp(tester);

      expect(find.byType(EarthGlobe), findsOneWidget);
      final listBtn = find.byKey(const ValueKey('view-list'));
      expect(listBtn, findsOneWidget);

      // Switch to List mode (persists hide_map: true)
      await tester.tap(listBtn);
      await pumpUi(tester);
      expect(find.byType(EarthGlobe), findsNothing);
      expect(services.settings.read()['hide_map'], isTrue);
      expect(tester.takeException(), isNull);

      // Switch back to 3D Globe (persists hide_map: false)
      await tester.tap(find.byKey(const ValueKey('view-atlas')));
      await pumpUi(tester);
      expect(find.byType(EarthGlobe), findsOneWidget);
      expect(services.settings.read()['hide_map'], isFalse);
    },
  );

  testWidgets('Settings toggles persist start_small_view and hide_map', (
    tester,
  ) async {
    await pumpApp(tester);

    await tester.tap(find.byKey(const ValueKey('open-settings')));
    await pumpUi(tester);

    final smallToggle = find.byKey(const ValueKey('settings-start-small-view'));
    final hideMapToggle = find.byKey(const ValueKey('settings-hide-map'));
    await tester.ensureVisible(smallToggle);
    await tester.tap(smallToggle);
    await pumpUi(tester);
    expect(services.settings.read()['start_small_view'], isTrue);

    await tester.ensureVisible(hideMapToggle);
    await tester.tap(hideMapToggle);
    await pumpUi(tester);
    expect(services.settings.read()['hide_map'], isTrue);

    // Return to main view: map is hidden
    await tester.tap(find.byKey(const ValueKey('settings-back')));
    await pumpUi(tester);
    expect(find.byType(EarthGlobe), findsNothing);
  });
}
