import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/app.dart';
import 'package:maprisma_radio/services.dart';
import 'package:maprisma_radio/settings_store.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late FakeRadioPlayer fakePlayer;
  late RadioServices services;

  setUp(() {
    configureLanguage('en');
    tmp = Directory.systemTemp.createTempSync('maprisma-radio-widget-');
    final paths = RadioPaths(
      configDir: p.join(tmp.path, 'config'),
      cacheDir: p.join(tmp.path, 'cache'),
      runtimeDir: p.join(tmp.path, 'run'),
    );
    fakePlayer = FakeRadioPlayer();
    services = RadioServices(
      paths: paths,
      settings: SettingsStore(paths.settingsFile),
      favorites: FavoritesStore(paths.favoritesFile),
      client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
      player: fakePlayer,
      readLook: () async => const {},
      autoLoadCatalog: false,
    );
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpRadioApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(RadioApp(
      services: services,
      relook: null,
    ));
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('renders globe, category filters, favorites rail, and now playing bar', (tester) async {
    await pumpRadioApp(tester);

    expect(find.byKey(const ValueKey('global-search')), findsOneWidget);
    expect(find.byKey(const ValueKey('cat-all')), findsOneWidget);
    expect(find.byKey(const ValueKey('cat-news')), findsOneWidget);
    expect(find.byKey(const ValueKey('cat-jazz')), findsOneWidget);
    expect(find.byKey(const ValueKey('cat-rock')), findsOneWidget);
    expect(find.text('No favorites yet'), findsOneWidget);
    expect(find.byKey(const ValueKey('play-stop-button')), findsOneWidget);
  });

  testWidgets('category filtering, search, play, and searchable favorites work end-to-end', (tester) async {
    await pumpRadioApp(tester);

    // Filter by Jazz and open stations drawer
    await tester.tap(find.byKey(const ValueKey('cat-jazz')));
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.byKey(const ValueKey('toggle-drawer')));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Radio Swiss Jazz'), findsOneWidget);

    // Tap Radio Swiss Jazz -> starts playback via FakeRadioPlayer
    await tester.tap(find.text('Radio Swiss Jazz'));
    await tester.pump(const Duration(milliseconds: 50));

    expect(fakePlayer.playedStations.length, 1);
    expect(fakePlayer.playedStations.first.uuid, 'seed-swissjazz-ch');
    expect(find.text('Live Broadcast · Radio Swiss Jazz'), findsOneWidget);

    // Favorite the currently playing station from the Now Playing bar
    await tester.tap(find.byKey(const ValueKey('now-playing-favorite')));
    await tester.pump(const Duration(milliseconds: 50));

    expect(services.favorites.contains('seed-swissjazz-ch'), isTrue);
    expect(find.byKey(const ValueKey('favorites-search')), findsOneWidget);

    // Search inside favorites list
    await tester.enterText(find.byKey(const ValueKey('favorites-search')), 'nomatchxyz');
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('No matching favorites'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('favorites-search')), 'swiss');
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('No matching favorites'), findsNothing);
  });

  testWidgets('opens settings page and returns to globe', (tester) async {
    await pumpRadioApp(tester);

    await tester.tap(find.byKey(const ValueKey('open-settings')));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Globe & Radio Directory'), findsOneWidget);

    await tester.tap(find.text('Back to globe'));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const ValueKey('global-search')), findsOneWidget);
  });
}
