import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/app.dart';
import 'package:maprisma_radio/earth_globe.dart';
import 'package:maprisma_radio/osm_map.dart';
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
      lastStation: LastStationStore(paths.lastStationFile),
      playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
      client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
      player: fakePlayer,
      readLook: () async => const {},
      autoLoadCatalog: false,
    );
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpRadioApp(
    WidgetTester tester, {
    Size size = const Size(1280, 800),
    List<String> words = const [],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      RadioApp(services: services, relook: null, words: words),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets(
    'renders globe, category filters, favorites rail, and now playing bar',
    (tester) async {
      await pumpRadioApp(tester);

      expect(find.byKey(const ValueKey('global-search')), findsOneWidget);
      expect(find.byKey(const ValueKey('cat-all')), findsOneWidget);
      expect(find.byKey(const ValueKey('cat-news')), findsOneWidget);
      expect(find.byKey(const ValueKey('cat-jazz')), findsOneWidget);
      expect(find.byKey(const ValueKey('cat-rock')), findsOneWidget);
      expect(find.text('No favorites yet'), findsOneWidget);
      expect(find.byKey(const ValueKey('play-stop-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('stop-button')), findsOneWidget);
    },
  );

  testWidgets(
    'category filtering, search, play/pause/stop, and searchable favorites work end-to-end',
    (tester) async {
      await pumpRadioApp(tester);

      await tester.tap(find.byKey(const ValueKey('cat-jazz')));
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.byKey(const ValueKey('toggle-drawer')));
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Radio Swiss Jazz'), findsOneWidget);

      // Tap Radio Swiss Jazz -> starts playback and saves last_station.json
      await tester.tap(find.text('Radio Swiss Jazz'));
      await tester.pump(const Duration(milliseconds: 50));

      expect(fakePlayer.playedStations.length, 1);
      expect(fakePlayer.playedStations.first.uuid, 'seed-swissjazz-ch');
      expect(services.lastStation.load()?.uuid, 'seed-swissjazz-ch');
      expect(find.text('Live Broadcast · Radio Swiss Jazz'), findsOneWidget);

      // Pause via NowPlayingBar button
      await tester.tap(find.byKey(const ValueKey('play-stop-button')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(fakePlayer.snapshot.status, PlaybackStatus.paused);

      // Resume via NowPlayingBar button
      await tester.tap(find.byKey(const ValueKey('play-stop-button')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(fakePlayer.snapshot.status, PlaybackStatus.playing);

      // Stop via dedicated Stop button
      await tester.tap(find.byKey(const ValueKey('stop-button')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(fakePlayer.snapshot.status, PlaybackStatus.stopped);

      // Favorite the station from the Now Playing bar
      await tester.tap(find.byKey(const ValueKey('now-playing-favorite')));
      await tester.pump(const Duration(milliseconds: 50));

      expect(services.favorites.contains('seed-swissjazz-ch'), isTrue);
      expect(find.byKey(const ValueKey('favorites-search')), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('favorites-search')),
        'nomatchxyz',
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('No matching favorites'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('favorites-search')),
        'swiss',
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('No matching favorites'), findsNothing);
    },
  );

  testWidgets(
    'cold-start --control play resumes saved last station immediately',
    (tester) async {
      final seed = buildSeedStations().first;
      services.lastStation.save(seed);

      await pumpRadioApp(tester, words: const ['--control', 'play']);
      expect(fakePlayer.playedStations.map((s) => s.uuid), [seed.uuid]);
      expect(fakePlayer.snapshot.status, PlaybackStatus.playing);
    },
  );

  testWidgets(
    'resizes cleanly without overflow across 440x400, 520x400, 960x600, and 4K',
    (tester) async {
      for (final sz in const [
        Size(440, 400),
        Size(520, 400),
        Size(720, 500),
        Size(960, 600),
        Size(1440, 900),
        Size(3840, 2160),
      ]) {
        await pumpRadioApp(tester, size: sz);
        expect(tester.takeException(), isNull, reason: 'overflow at $sz');
      }
    },
  );

  testWidgets('opens settings page and returns to globe', (tester) async {
    await pumpRadioApp(tester);

    await tester.tap(find.byKey(const ValueKey('open-settings')));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Map, Globe & Radio Directory'), findsOneWidget);
    expect(find.text('Map skin'), findsOneWidget);
    expect(find.text('Country borders overlay'), findsOneWidget);

    await tester.tap(find.text('Back to globe'));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const ValueKey('global-search')), findsOneWidget);
  });

  testWidgets(
    'switches between Atlas 3D globe and Europe, Oceania, and World OSM tabs',
    (tester) async {
      await pumpRadioApp(tester, size: const Size(1440, 900));

      final allGeoCount = buildSeedStations()
          .where((s) => s.hasValidGeo)
          .length;
      final europeGeoCount = buildSeedStations()
          .where((s) => s.hasValidGeo && s.continent == 'europe')
          .length;
      final oceaniaGeoCount = buildSeedStations()
          .where((s) => s.hasValidGeo && s.continent == 'oceania')
          .length;

      // Initial state: Atlas 3D globe
      expect(find.byType(EarthGlobe), findsOneWidget);
      expect(find.byType(OsmMap), findsNothing);
      expect(find.byKey(const ValueKey('toggle-borders')), findsNothing);
      expect(find.byKey(const ValueKey('continent-scope')), findsNothing);
      expect(find.text('$allGeoCount stations on globe'), findsOneWidget);

      // Switch to Europe OSM map
      await tester.tap(find.byKey(const ValueKey('view-europe')));
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.byType(OsmMap), findsOneWidget);
      expect(find.byType(EarthGlobe), findsNothing);
      expect(find.byKey(const ValueKey('toggle-borders')), findsOneWidget);
      expect(find.byKey(const ValueKey('continent-scope')), findsOneWidget);
      expect(find.text('Europe only'), findsOneWidget);
      expect(find.text('$europeGeoCount stations'), findsOneWidget);
      expect(services.settings.read()['last_view'], 'europe');

      // Switch to Oceania OSM map
      await tester.tap(find.byKey(const ValueKey('view-oceania')));
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.byType(OsmMap), findsOneWidget);
      expect(find.text('Oceania only'), findsOneWidget);
      expect(find.text('$oceaniaGeoCount stations'), findsOneWidget);
      expect(services.settings.read()['last_view'], 'oceania');

      // Switch to World OSM map (continent scope toggle hidden, all stations shown)
      await tester.tap(find.byKey(const ValueKey('view-world')));
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.byType(OsmMap), findsOneWidget);
      expect(find.byKey(const ValueKey('continent-scope')), findsNothing);
      expect(find.text('$allGeoCount stations'), findsOneWidget);
      expect(services.settings.read()['last_view'], 'world');

      // Return to Atlas 3D globe
      await tester.tap(find.byKey(const ValueKey('view-atlas')));
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.byType(EarthGlobe), findsOneWidget);
      expect(find.byType(OsmMap), findsNothing);
      expect(find.byKey(const ValueKey('toggle-borders')), findsNothing);
      expect(find.text('$allGeoCount stations on globe'), findsOneWidget);
      expect(services.settings.read()['last_view'], 'atlas');
    },
  );

  testWidgets(
    'switches map skins (inline pills and compact menu) and toggles country borders',
    (tester) async {
      // Wide window: inline skin switcher pills
      await pumpRadioApp(tester, size: const Size(1440, 900));

      await tester.tap(find.byKey(const ValueKey('view-world')));
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.byKey(const ValueKey('skin-satellite')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('skin-satellite')));
      await tester.pump(const Duration(milliseconds: 50));

      expect(services.settings.read()['map_skin'], 'satellite');
      expect(find.text('© Esri, Maxar, Earthstar Geographics'), findsOneWidget);

      // Toggle country borders off and back on
      await tester.tap(find.byKey(const ValueKey('toggle-borders')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(services.settings.read()['show_borders'], isFalse);

      await tester.tap(find.byKey(const ValueKey('toggle-borders')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(services.settings.read()['show_borders'], isTrue);

      // Compact window: popup skin menu
      await pumpRadioApp(tester, size: const Size(720, 600));
      expect(find.byKey(const ValueKey('skin-menu')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('skin-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Terrain').last);
      await tester.pumpAndSettle();

      expect(services.settings.read()['map_skin'], 'terrain');
      expect(
        find.text('© OpenTopoMap (CC-BY-SA) · © OpenStreetMap contributors'),
        findsOneWidget,
      );
    },
  );

  testWidgets('toggles continent scope between continent-only and all world', (
    tester,
  ) async {
    await pumpRadioApp(tester, size: const Size(1280, 800));

    final allGeoCount = buildSeedStations().where((s) => s.hasValidGeo).length;
    final europeGeoCount = buildSeedStations()
        .where((s) => s.hasValidGeo && s.continent == 'europe')
        .length;

    await tester.tap(find.byKey(const ValueKey('view-europe')));
    await tester.pump(const Duration(milliseconds: 80));

    expect(find.byKey(const ValueKey('continent-scope')), findsOneWidget);
    expect(find.text('Europe only'), findsOneWidget);
    expect(find.text('$europeGeoCount stations'), findsOneWidget);

    // Toggle to All world
    await tester.tap(find.byKey(const ValueKey('continent-scope')));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('All world'), findsOneWidget);
    expect(find.text('$allGeoCount stations'), findsOneWidget);

    // Toggle back to Europe only
    await tester.tap(find.byKey(const ValueKey('continent-scope')));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Europe only'), findsOneWidget);
    expect(find.text('$europeGeoCount stations'), findsOneWidget);
  });

  testWidgets(
    'supports Prev/Next surfing, Recent tab, Retry on error, and shortcuts dialog',
    (tester) async {
      await pumpRadioApp(tester, size: const Size(1280, 800));

      // Step to next station via button
      await tester.tap(find.byKey(const ValueKey('next-station-button')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(fakePlayer.playedStations, isNotEmpty);
      final firstUuid = fakePlayer.playedStations.last.uuid;

      // Step again -> moves to a different station
      await tester.tap(find.byKey(const ValueKey('next-station-button')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(fakePlayer.playedStations.last.uuid, isNot(equals(firstUuid)));

      // Switch left rail to Recent tab and verify played station is listed
      await tester.tap(find.textContaining('Recent'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.text(fakePlayer.playedStations.last.displayName),
        findsWidgets,
      );

      // Emit stream error and verify Retry button appears and retries playback
      fakePlayer.emitForTest(
        fakePlayer.snapshot.copyWith(
          status: PlaybackStatus.error,
          errorMessage: 'Stream unavailable',
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Retry'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('play-stop-button')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(fakePlayer.snapshot.status, PlaybackStatus.playing);

      // Open Keyboard shortcuts dialog
      await tester.tap(find.byKey(const ValueKey('open-shortcuts')));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Keyboard shortcuts'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Keyboard shortcuts'), findsNothing);
    },
  );

  testWidgets(
    'switches to Songs tab in FavoritesPanel and logs heard live tracks',
    (tester) async {
      await pumpRadioApp(tester, size: const Size(1280, 800));

      // Switch to Songs tab in the left rail (initially empty)
      await tester.tap(find.text('Songs'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('0 songs'), findsOneWidget);
      expect(
        find.text('Song titles heard on live radio will be logged here.'),
        findsOneWidget,
      );

      // Start playback and emit a live ICY song title
      await tester.tap(find.byKey(const ValueKey('next-station-button')));
      await tester.pump(const Duration(milliseconds: 50));
      fakePlayer.emitForTest(
        fakePlayer.snapshot.copyWith(
          status: PlaybackStatus.playing,
          streamTitle: 'Miles Davis - So What',
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('2 songs'), findsOneWidget);
      expect(find.text('Miles Davis - So What'), findsWidgets);
    },
  );

  testWidgets(
    'toggles HD / GPS filters and Sort menu in StationDrawer',
    (tester) async {
      await pumpRadioApp(tester, size: const Size(1280, 800));

      // Open StationDrawer
      await tester.tap(find.byKey(const ValueKey('toggle-drawer')));
      await tester.pump(const Duration(milliseconds: 50));

      final hdChipFinder = find.byKey(const ValueKey('drawer-hd-chip'));
      final gpsChipFinder = find.byKey(const ValueKey('drawer-gps-chip'));
      final sortFinder = find.byKey(const ValueKey('drawer-sort'));
      expect(hdChipFinder, findsOneWidget);
      expect(gpsChipFinder, findsOneWidget);
      expect(sortFinder, findsOneWidget);

      // Toggle HD filter on
      expect(tester.widget<FilterChip>(hdChipFinder).selected, isFalse);
      await tester.tap(hdChipFinder);
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.widget<FilterChip>(hdChipFinder).selected, isTrue);

      // Toggle GPS filter on
      expect(tester.widget<FilterChip>(gpsChipFinder).selected, isFalse);
      await tester.tap(gpsChipFinder);
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.widget<FilterChip>(gpsChipFinder).selected, isTrue);

      // Change sort order from Popular -> A–Z -> Bitrate
      expect(find.text('Popular'), findsOneWidget);
      await tester.tap(sortFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('A–Z').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('A–Z'), findsOneWidget);

      await tester.tap(sortFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Bitrate').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Bitrate'), findsOneWidget);
    },
  );

  testWidgets(
    'activates and deactivates Sleep Timer and Scan mode in NowPlayingBar',
    (tester) async {
      await pumpRadioApp(tester, size: const Size(1280, 800));

      // Activate Sleep Timer -> 15 min
      await tester.tap(find.byKey(const ValueKey('sleep-timer-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('15 min').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('15:00'), findsOneWidget);

      // Turn Sleep Timer off
      await tester.tap(find.byKey(const ValueKey('sleep-timer-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Off').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('15:00'), findsNothing);

      // Activate Scan mode
      await tester.tap(find.byKey(const ValueKey('scan-button')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('Scan ·'), findsOneWidget);
      expect(fakePlayer.playedStations, isNotEmpty);

      // Stop Scan mode
      await tester.tap(find.byKey(const ValueKey('scan-button')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('Scan ·'), findsNothing);
    },
  );

  testWidgets(
    'opens Add custom stream dialog, validates URL, and adds & plays custom station',
    (tester) async {
      await pumpRadioApp(tester, size: const Size(1280, 800));

      await tester.tap(find.byKey(const ValueKey('add-custom-stream')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Add custom stream'), findsOneWidget);

      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(fields, findsNWidgets(5));

      // Invalid stream URL triggers inline validation error
      await tester.enterText(fields.at(0), 'Bad Stream');
      await tester.enterText(fields.at(1), 'file:///etc/passwd');
      await tester.tap(find.text('Add & Play'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.text('Enter a valid http:// or https:// stream URL'),
        findsOneWidget,
      );
      expect(services.favorites.isEmpty, isTrue);

      // Valid https:// stream URL adds to favorites and starts playback
      await tester.enterText(fields.at(0), 'My Custom Jazz');
      await tester.enterText(
        fields.at(1),
        'https://stream.example.com/jazz.mp3',
      );
      await tester.enterText(fields.at(4), 'Focus');
      await tester.tap(find.text('Add & Play'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Add custom stream'), findsNothing);
      expect(services.favorites.length, 1);
      expect(services.favorites.items.first.name, 'My Custom Jazz');
      expect(services.favorites.items.first.group, 'Focus');
      expect(
        fakePlayer.playedStations.last.streamUrl,
        'https://stream.example.com/jazz.mp3',
      );
    },
  );
}
