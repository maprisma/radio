import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/app.dart';
import 'package:maprisma_radio/ask_ai_view.dart';
import 'package:maprisma_radio/earth_globe.dart';
import 'package:maprisma_radio/osm_map.dart';
import 'package:maprisma_radio/services.dart';
import 'package:maprisma_radio/settings_store.dart';
import 'package:maprisma_radio/topic_search_view.dart';
import 'package:maprisma_core_kit/ai.dart' show LocalServerModels;
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;

class _StubTopicProvider implements TopicSearchProvider {
  _StubTopicProvider({
    required this.providerId,
    required this.label,
    required this.supportedLanguages,
    required this.supportedBroadcasters,
    required this.items,
    this.error,
  });

  @override
  final String providerId;
  @override
  final String label;
  @override
  final Set<String> supportedLanguages;
  @override
  final Set<String> supportedBroadcasters;
  final List<AudioContribution> items;
  final TopicSearchException? error;

  @override
  Future<List<AudioContribution>> search(TopicSearchQuery query) async {
    if (error != null) throw error!;
    final q = query.normalizedQuery;
    return [
      for (final item in items)
        if (q.isEmpty ||
            normalizeSearchText(
              '${item.title} ${item.showTitle} ${item.summary} ${item.broadcaster}',
            ).contains(q))
          item,
    ];
  }
}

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

  Future<void> pumpFrames(WidgetTester tester, [int count = 8]) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  testWidgets(
    'renders globe, category filters, nav rail, and now playing bar',
    (tester) async {
      await pumpRadioApp(tester);

      expect(find.byKey(const ValueKey('global-search')), findsOneWidget);
      expect(find.byKey(const ValueKey('nav-rail')), findsOneWidget);
      expect(find.byKey(const ValueKey('view-library')), findsOneWidget);
      expect(find.byKey(const ValueKey('cat-all')), findsOneWidget);
      expect(find.byKey(const ValueKey('cat-news')), findsOneWidget);
      expect(find.byKey(const ValueKey('cat-jazz')), findsOneWidget);
      expect(find.byKey(const ValueKey('cat-rock')), findsOneWidget);
      expect(find.byKey(const ValueKey('play-stop-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('stop-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('now-playing-queue-open')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('view-library')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('No favorites yet'), findsOneWidget);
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

      // Favorite the station from the Now Playing bar, then search in Library
      await tester.tap(find.byKey(const ValueKey('now-playing-favorite')));
      await tester.pump(const Duration(milliseconds: 50));

      expect(services.favorites.contains('seed-swissjazz-ch'), isTrue);
      await tester.tap(find.byKey(const ValueKey('view-library')));
      await tester.pump(const Duration(milliseconds: 50));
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

    expect(find.byKey(const ValueKey('settings-sidebar-nav')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('settings-nav-map')));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Main Map'), findsOneWidget);
    expect(find.text('Radio'), findsOneWidget);
    expect(find.text('Map skin'), findsOneWidget);
    expect(find.text('Country borders overlay'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('settings-back')));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const ValueKey('global-search')), findsOneWidget);
  });

  testWidgets(
    'switches between Atlas 3D globe and Europe, Oceania, and World OSM regions',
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
      expect(find.byKey(const ValueKey('continent-scope')), findsNothing);
      expect(find.text('$allGeoCount stations on globe'), findsOneWidget);

      Future<void> pickRegion(String id) async {
        await tester.tap(find.byKey(const ValueKey('region-selector')));
        await pumpFrames(tester);
        await tester.tap(find.byKey(ValueKey('region-$id')));
        await pumpFrames(tester);
      }

      // Switch to Europe OSM map
      await pickRegion('europe');

      expect(find.byType(OsmMap), findsOneWidget);
      expect(find.byType(EarthGlobe), findsNothing);
      expect(find.byKey(const ValueKey('continent-scope')), findsOneWidget);
      expect(find.text('Europe only'), findsOneWidget);
      expect(find.text('$europeGeoCount stations'), findsOneWidget);
      expect(services.settings.read()['last_view'], 'europe');

      // Switch to Oceania OSM map
      await pickRegion('oceania');

      expect(find.byType(OsmMap), findsOneWidget);
      expect(find.text('Oceania only'), findsOneWidget);
      expect(find.text('$oceaniaGeoCount stations'), findsOneWidget);
      expect(services.settings.read()['last_view'], 'oceania');

      // Switch to World OSM map (continent scope toggle hidden, all stations shown)
      await pickRegion('world');

      expect(find.byType(OsmMap), findsOneWidget);
      expect(find.byKey(const ValueKey('continent-scope')), findsNothing);
      expect(find.text('$allGeoCount stations'), findsOneWidget);
      expect(services.settings.read()['last_view'], 'world');

      // Return to Atlas 3D globe
      await tester.tap(find.byKey(const ValueKey('view-atlas')));
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.byType(EarthGlobe), findsOneWidget);
      expect(find.byType(OsmMap), findsNothing);
      expect(find.text('$allGeoCount stations on globe'), findsOneWidget);
      expect(services.settings.read()['last_view'], 'atlas');
    },
  );

  testWidgets(
    'switches map skins and toggles country borders via Map options menu',
    (tester) async {
      await pumpRadioApp(tester, size: const Size(1440, 900));

      await tester.tap(find.byKey(const ValueKey('view-world')));
      await tester.pump(const Duration(milliseconds: 80));

      await tester.tap(find.byKey(const ValueKey('map-options-menu')));
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('skin-satellite')));
      await pumpFrames(tester);

      expect(services.settings.read()['map_skin'], 'satellite');
      expect(find.text('© Esri, Maxar, Earthstar Geographics'), findsOneWidget);

      // Toggle country borders off and back on
      await tester.tap(find.byKey(const ValueKey('map-options-menu')));
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('toggle-borders')));
      await pumpFrames(tester);
      expect(services.settings.read()['show_borders'], isFalse);

      await tester.tap(find.byKey(const ValueKey('map-options-menu')));
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('toggle-borders')));
      await pumpFrames(tester);
      expect(services.settings.read()['show_borders'], isTrue);

      // Compact window: Map options menu switches skin cleanly
      await pumpRadioApp(tester, size: const Size(720, 600));
      await tester.tap(find.byKey(const ValueKey('map-options-menu')));
      await pumpFrames(tester);
      await tester.tap(find.text('Terrain').last);
      await pumpFrames(tester);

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

    await tester.tap(find.byKey(const ValueKey('region-selector')));
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('region-europe')));
    await pumpFrames(tester);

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
    'supports Prev/Next surfing, Recent tab, Retry on error, and unified Help & shortcuts page',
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

      // Switch to Library -> Recent tab and verify played station is listed
      await tester.tap(find.byKey(const ValueKey('view-library')));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(const ValueKey('rail-tab-recent')));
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

      // Open unified Help & Guide page (includes Keyboard shortcuts)
      await tester.tap(find.byKey(const ValueKey('open-help')));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Help & Guide'), findsOneWidget);
      expect(find.text('Keyboard shortcuts'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('help-back')));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Help & Guide'), findsNothing);
    },
  );

  testWidgets(
    'switches to Songs tab in Library and logs heard live tracks',
    (tester) async {
      await pumpRadioApp(tester, size: const Size(1280, 800));

      await tester.tap(find.byKey(const ValueKey('view-library')));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(const ValueKey('rail-tab-songs')));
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

      // Activate Sleep Timer -> 15 min via More controls menu
      await tester.tap(find.byKey(const ValueKey('now-playing-more')));
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('sleep-timer-15')));
      await pumpFrames(tester);
      expect(find.text('15:00'), findsOneWidget);

      // Turn Sleep Timer off by tapping the active pill
      await tester.tap(find.byKey(const ValueKey('sleep-timer-active-pill')));
      await pumpFrames(tester);
      expect(find.text('15:00'), findsNothing);

      // Activate Scan mode via More controls menu
      await tester.tap(find.byKey(const ValueKey('now-playing-more')));
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('scan-button')));
      await pumpFrames(tester);
      expect(find.textContaining('Scan ·'), findsOneWidget);
      expect(fakePlayer.playedStations, isNotEmpty);

      // Stop Scan mode via active pill
      await tester.tap(find.byKey(const ValueKey('scan-active-pill')));
      await pumpFrames(tester);
      expect(find.textContaining('Scan ·'), findsNothing);
    },
  );

  testWidgets(
    'opens Add custom stream dialog, validates URL, and adds & plays custom station',
    (tester) async {
      await pumpRadioApp(tester, size: const Size(1280, 800));

      await tester.tap(find.byKey(const ValueKey('view-library')));
      await tester.pump(const Duration(milliseconds: 50));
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

  testWidgets(
    'Topics tab searches contributions, applies language/broadcaster/sort filters, and handles error banners',
    (tester) async {
      const ardClip = AudioContribution(
        id: 'ard-klima-1',
        title: 'Klima Wandel in Deutschland',
        broadcaster: 'WDR 5',
        showTitle: 'Quarks',
        summary: 'Hintergrundbericht zur Klimakrise.',
        publishedAt: '2026-11-25T10:00:00Z',
        durationSec: 1200,
        language: 'de',
        audioUrl: 'https://cdn.example.com/ard-klima.mp3',
        webUrl: 'https://www.ardsounds.de/episode/1',
        providerId: 'ard_audiothek',
      );
      const bbcClip = AudioContribution(
        id: 'bbc-klima-2',
        title: 'Klima & Global Science Report',
        broadcaster: 'BBC',
        showTitle: 'Global News',
        summary: 'International climate policy analysis.',
        publishedAt: '2026-12-01T08:00:00Z',
        durationSec: 1800,
        language: 'en',
        audioUrl: 'https://cdn.example.com/bbc-klima.mp3',
        webUrl: 'http://insecure.example.com/blocked',
        providerId: 'public_radio_rss',
      );

      final topicPaths = RadioPaths(
        configDir: p.join(tmp.path, 'tconfig'),
        cacheDir: p.join(tmp.path, 'tcache'),
        runtimeDir: p.join(tmp.path, 'trun'),
      );
      services = RadioServices(
        paths: topicPaths,
        settings: SettingsStore(topicPaths.settingsFile),
        favorites: FavoritesStore(topicPaths.favoritesFile),
        lastStation: LastStationStore(topicPaths.lastStationFile),
        playbackPublisher: PlaybackStatePublisher(topicPaths.playbackStateFile),
        client: RadioBrowserClient(cacheFilePath: topicPaths.stationsCacheFile),
        player: fakePlayer,
        topicSearch: TopicSearchAggregator(
          cacheFilePath: topicPaths.topicCacheFile,
          providers: [
            _StubTopicProvider(
              providerId: 'ard_audiothek',
              label: 'ARD Audiothek',
              supportedLanguages: const {'de'},
              supportedBroadcasters: const {'ARD', 'Dlf'},
              items: const [ardClip],
            ),
            _StubTopicProvider(
              providerId: 'public_radio_rss',
              label: 'Public Radio RSS',
              supportedLanguages: const {'de', 'en', 'fr'},
              supportedBroadcasters: const {'BBC', 'Dlf'},
              items: const [bbcClip],
            ),
            _StubTopicProvider(
              providerId: 'geo_fail',
              label: 'Geo Source',
              supportedLanguages: const {'de', 'en'},
              supportedBroadcasters: const {'ARD', 'BBC'},
              items: const [],
              error: const TopicSearchException(
                TopicErrorKind.geoBlocked,
                'Geo-blocked (HTTP 451)',
                statusCode: 451,
              ),
            ),
          ],
        ),
        readLook: () async => const {},
        autoLoadCatalog: false,
      );

      await pumpRadioApp(tester, size: const Size(1280, 800));

      // Switch to Topics tab
      final topicsTab = find.byKey(const ValueKey('view-topics'));
      await tester.ensureVisible(topicsTab);
      await tester.tap(topicsTab);
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(TopicSearchView), findsOneWidget);
      expect(find.byType(EarthGlobe), findsNothing);
      expect(find.byKey(const ValueKey('cat-jazz')), findsNothing);

      // Tap quick suggestion 'Klima'
      await tester.tap(find.byKey(const ValueKey('topic-suggestion-Klima')));
      await tester.pumpAndSettle();

      expect(find.text('Klima Wandel in Deutschland'), findsOneWidget);
      expect(find.text('Klima & Global Science Report'), findsOneWidget);
      // HTTPS webUrl gets Open website button; HTTP webUrl does not
      expect(find.byKey(const ValueKey('topic-web-ard-klima-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('topic-web-bbc-klima-2')), findsNothing);

      // Geo-block error banner shown and dismissible
      expect(find.byKey(const ValueKey('topic-error-banner')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('topic-dismiss-errors')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('topic-error-banner')), findsNothing);

      // Language filter DE -> only German result shown
      await tester.tap(find.byKey(const ValueKey('topic-lang-de')));
      await tester.pumpAndSettle();
      expect(find.text('Klima Wandel in Deutschland'), findsOneWidget);
      expect(find.text('Klima & Global Science Report'), findsNothing);

      // Reset language to All, filter Broadcaster BBC -> only BBC result shown
      await tester.tap(find.byKey(const ValueKey('topic-lang-all')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('topic-bc-BBC')));
      await tester.pumpAndSettle();
      expect(find.text('Klima & Global Science Report'), findsOneWidget);
      expect(find.text('Klima Wandel in Deutschland'), findsNothing);

      // Sort by Newest works cleanly
      await tester.tap(find.byKey(const ValueKey('topic-bc-all')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('topic-sort-newest')));
      await tester.pumpAndSettle();
      expect(find.text('Klima & Global Science Report'), findsOneWidget);
    },
  );

  testWidgets(
    'Queue tab manages saved topic episodes, auto-advances on EOF, and NowPlayingBar shows On-Demand Seek Bar',
    (tester) async {
      const ep1 = AudioContribution(
        id: 'ep-1',
        title: 'KI und Gesellschaft',
        broadcaster: 'Dlf',
        showTitle: 'Der Tag',
        summary: 'Erster Beitrag.',
        publishedAt: '2026-12-01T10:00:00Z',
        durationSec: 300,
        language: 'de',
        audioUrl: 'https://cdn.example.com/ep1.mp3',
        providerId: 'public_radio_rss',
      );
      const ep2 = AudioContribution(
        id: 'ep-2',
        title: 'KI in der Medizin',
        broadcaster: 'ORF',
        showTitle: 'Ö1 Journale',
        summary: 'Zweiter Beitrag.',
        publishedAt: '2026-11-30T10:00:00Z',
        durationSec: 420,
        language: 'de',
        audioUrl: 'https://cdn.example.com/ep2.mp3',
        providerId: 'public_radio_rss',
      );

      final topicPaths = RadioPaths(
        configDir: p.join(tmp.path, 'qconfig'),
        cacheDir: p.join(tmp.path, 'qcache'),
        runtimeDir: p.join(tmp.path, 'qrun'),
      );
      services = RadioServices(
        paths: topicPaths,
        settings: SettingsStore(topicPaths.settingsFile),
        favorites: FavoritesStore(topicPaths.favoritesFile),
        lastStation: LastStationStore(topicPaths.lastStationFile),
        playbackPublisher: PlaybackStatePublisher(topicPaths.playbackStateFile),
        client: RadioBrowserClient(cacheFilePath: topicPaths.stationsCacheFile),
        player: fakePlayer,
        topicSearch: TopicSearchAggregator(
          cacheFilePath: topicPaths.topicCacheFile,
          providers: [
            _StubTopicProvider(
              providerId: 'public_radio_rss',
              label: 'Public Radio RSS',
              supportedLanguages: const {'de'},
              supportedBroadcasters: const {'Dlf', 'ORF'},
              items: const [ep1, ep2],
            ),
          ],
        ),
        readLook: () async => const {},
        autoLoadCatalog: false,
      );

      await pumpRadioApp(tester, size: const Size(1280, 800));

      // Live radio: On-Demand seek bar & badge are hidden
      expect(find.byKey(const ValueKey('on-demand-seek-bar')), findsNothing);
      expect(find.byKey(const ValueKey('on-demand-badge')), findsNothing);

      // Switch to Topics tab and search 'KI'
      final topicsTab = find.byKey(const ValueKey('view-topics'));
      await tester.ensureVisible(topicsTab);
      await tester.tap(topicsTab);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(const ValueKey('topic-suggestion-KI')));
      await tester.pumpAndSettle();

      // Add both episodes to Queue
      await tester.tap(find.byKey(const ValueKey('topic-queue-ep-1')));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(const ValueKey('topic-queue-ep-2')));
      await tester.pump(const Duration(milliseconds: 50));

      // Open Up Next panel directly from NowPlayingBar
      await tester.tap(find.byKey(const ValueKey('now-playing-queue-open')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('up-next-panel')), findsOneWidget);
      expect(find.textContaining('2 in queue'), findsOneWidget);
      expect(find.byKey(const ValueKey('queue-item-ep-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('queue-item-ep-2')), findsOneWidget);

      // Play first episode from Queue -> On-Demand Seek Bar & badge appear
      await tester.tap(find.byKey(const ValueKey('queue-item-ep-1')));
      await tester.pump(const Duration(milliseconds: 50));

      expect(fakePlayer.playedContributions.map((c) => c.id), ['ep-1']);
      expect(find.byKey(const ValueKey('on-demand-badge')), findsOneWidget);
      expect(find.byKey(const ValueKey('on-demand-seek-bar')), findsOneWidget);
      expect(find.text('ON DEMAND'), findsOneWidget);
      expect(find.text('0:00'), findsOneWidget);
      expect(find.text('5:00'), findsOneWidget);

      // Next button during on-demand playback steps queue instead of live radio!
      await tester.tap(find.byKey(const ValueKey('next-station-button')));
      await tester.pump(const Duration(milliseconds: 80));
      expect(fakePlayer.playedContributions.map((c) => c.id), ['ep-1', 'ep-2']);
      expect(fakePlayer.playedStations, isEmpty);

      // Previous button steps back to ep-1
      await tester.tap(find.byKey(const ValueKey('prev-station-button')));
      await tester.pump(const Duration(milliseconds: 80));
      expect(fakePlayer.playedContributions.last.id, 'ep-1');

      // +15s and -15s seek controls work
      await tester.tap(find.byKey(const ValueKey('seek-forward-15')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(fakePlayer.seekPositions.last, 15.0);
      expect(find.text('0:15'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('seek-back-15')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(fakePlayer.seekPositions.last, 0.0);
      expect(find.text('0:00'), findsOneWidget);

      // EOF on ep-1 auto-advances to ep-2 in Queue!
      fakePlayer.emitOnDemandEofForTest();
      await tester.pump(const Duration(milliseconds: 80));
      expect(fakePlayer.playedContributions.last.id, 'ep-2');
      expect(find.text('7:00'), findsOneWidget);

      // Compact 440x400 window with Topics + On-Demand Seek Bar has zero overflow
      tester.view.physicalSize = const Size(440, 400);
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      tester.view.physicalSize = const Size(1280, 800);
      await tester.pump(const Duration(milliseconds: 50));

      // Clear queue with Undo restores items cleanly
      await tester.tap(find.byKey(const ValueKey('clear-queue-button')));
      await pumpFrames(tester, 10);
      expect(find.text('0 in queue'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await pumpFrames(tester, 8);
      expect(find.textContaining('2 in queue'), findsOneWidget);

      // Clear queue again
      await tester.tap(find.byKey(const ValueKey('clear-queue-button')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('0 in queue'), findsOneWidget);

      // With queue empty, Next button during on-demand playback is disabled (does not tune live radio)
      await tester.tap(find.byKey(const ValueKey('next-station-button')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(fakePlayer.playedStations, isEmpty);
      expect(find.byKey(const ValueKey('on-demand-seek-bar')), findsOneWidget);
    },
  );

  testWidgets(
    'Ask AI: category switch, example fill-only, inline helper selector, destination note, mock answer, and action chip jump to Topics & Stations',
    (tester) async {
      final paths = RadioPaths(
        configDir: p.join(tmp.path, 'config-ai'),
        cacheDir: p.join(tmp.path, 'cache-ai'),
        runtimeDir: p.join(tmp.path, 'run-ai'),
      );
      final fakeAi = FakeRadioAskRunner(
        helpers: const [
          RadioAiHelper(
            id: 'claude',
            name: 'Claude Code',
            installed: true,
            ready: true,
            verified: true,
          ),
          RadioAiHelper(
            id: 'ollama:llama3.2',
            name: 'Ollama · llama3.2',
            installed: true,
            ready: true,
            verified: true,
          ),
          RadioAiHelper(
            id: 'llama:qwen3',
            name: 'llama-server · qwen3',
            installed: true,
            ready: true,
            verified: true,
          ),
        ],
      );
      const klimaEp = AudioContribution(
        id: 'dlf-klima-1',
        title: 'Klimawandel in Europa',
        broadcaster: 'Dlf',
        showTitle: 'Hintergrund',
        summary: 'Ein Bericht über Energie und Klima.',
        durationSec: 420,
        language: 'de',
        audioUrl: 'https://download.deutschlandfunk.de/klima.mp3',
        providerId: 'public_radio_rss',
      );
      services = RadioServices(
        paths: paths,
        settings: SettingsStore(paths.settingsFile),
        favorites: FavoritesStore(paths.favoritesFile),
        lastStation: LastStationStore(paths.lastStationFile),
        playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
        client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
        player: fakePlayer,
        topicSearch: TopicSearchAggregator(
          cacheFilePath: paths.topicCacheFile,
          providers: [
            _StubTopicProvider(
              providerId: 'public_radio_rss',
              label: 'Public Radio RSS',
              supportedLanguages: const {'de'},
              supportedBroadcasters: const {'Dlf'},
              items: const [klimaEp],
            ),
          ],
        ),
        askAi: fakeAi,
        readLook: () async => const {},
        autoLoadCatalog: false,
      );

      await pumpRadioApp(tester, size: const Size(1400, 860));

      // Ask AI tab is visible when ready helpers exist
      final askTab = find.byKey(const ValueKey('view-ask_ai'));
      expect(askTab, findsOneWidget);
      await tester.ensureVisible(askTab);
      await tester.tap(askTab);
      await tester.pumpAndSettle();

      expect(find.byType(AskAiView), findsOneWidget);
      // Automatic takes llama-server first: no token hint, but the destination and the
      // forwarding warning are always shown (no "Local" label anywhere)
      expect(find.text('Automatic (llama-server · qwen3)'), findsOneWidget);
      expect(find.textContaining('· Local'), findsNothing);
      expect(find.byKey(const ValueKey('ask-ai-token-hint')), findsNothing);
      expect(find.text('Your question goes to llama-server · qwen3 at 127.0.0.1:8080.'), findsOneWidget);
      expect(
        find.text('llama-server may pass your question on to other services (for example a cloud model); Maprisma Radio cannot check this.'),
        findsOneWidget,
      );

      // Token hint is visible when an AI agent (Claude Code) is chosen
      await tester.ensureVisible(find.byKey(const ValueKey('ask-ai-helper-selector')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ask-ai-helper-selector')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Claude Code').last);
      await tester.pumpAndSettle();
      expect(services.settings.read()['ai_helper'], 'claude');
      expect(find.byKey(const ValueKey('ask-ai-token-hint')), findsOneWidget);

      // All 4 category chips exist; switch to Station finder and back to Topics scout
      expect(find.byKey(const ValueKey('ask-category-topics')), findsOneWidget);
      expect(find.byKey(const ValueKey('ask-category-stations')), findsOneWidget);
      expect(find.byKey(const ValueKey('ask-category-now_playing')), findsOneWidget);
      expect(find.byKey(const ValueKey('ask-category-briefing')), findsOneWidget);

      // (the page is taller than the window now: let the composer's scroll-into-view settle)
      await tester.tap(find.byKey(const ValueKey('ask-category-stations')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('ask-category-topics')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ask-category-topics')));
      await tester.pumpAndSettle();

      // Clicking an example fills the composer WITHOUT sending
      await tester.ensureVisible(find.byKey(const ValueKey('ask-example-topics-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ask-example-topics-0')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(fakeAi.calls, isEmpty);
      final tf = tester.widget<TextField>(find.byKey(const ValueKey('ask-ai-input')));
      final drafted = tf.controller!.text;
      expect(drafted, isNotEmpty);

      // Opening Settings and returning preserves draft & renders cleanly at 440x400 with zero overflow
      // back to the top of the Ask AI page (the composer scrolled into view)
      await tester.drag(find.byKey(const ValueKey('ask-ai-scroll')), const Offset(0, 2000));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ask-ai-open-settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-back')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('ask-ai-input'))).controller!.text,
        drafted,
      );
      tester.view.physicalSize = const Size(440, 400);
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      tester.view.physicalSize = const Size(1400, 860);
      await tester.pump(const Duration(milliseconds: 50));

      // Ollama: its address and the forwarding warning, also with the token hint off
      services.settings.set('ai_token_hint', false);
      await tester.ensureVisible(find.byKey(const ValueKey('ask-ai-helper-selector')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ask-ai-helper-selector')));
      await tester.pumpAndSettle();
      expect(find.text('Ollama · llama3.2 · Local'), findsNothing);
      await tester.tap(find.text('Ollama · llama3.2').last);
      await tester.pumpAndSettle();
      expect(services.settings.read()['ai_helper'], 'ollama:llama3.2');
      expect(find.byKey(const ValueKey('ask-ai-token-hint')), findsNothing);
      expect(find.text('Your question goes to Ollama · llama3.2 at 127.0.0.1:11434.'), findsOneWidget);
      expect(
        find.text('Ollama may pass your question on to other services (for example a cloud model); Maprisma Radio cannot check this.'),
        findsOneWidget,
      );
      services.settings.set('ai_token_hint', true);

      // Select llama-server directly on AskAiView -> persists ai_helper, no token hint
      await tester.ensureVisible(find.byKey(const ValueKey('ask-ai-helper-selector')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ask-ai-helper-selector')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('llama-server · qwen3').last);
      await tester.pumpAndSettle();

      expect(services.settings.read()['ai_helper'], 'llama:qwen3');
      expect(find.byKey(const ValueKey('ask-ai-token-hint')), findsNothing);
      expect(find.byKey(const ValueKey('ask-ai-destination')), findsOneWidget);

      // Submit via Ask button -> uses llama-server and renders plain text + action chips
      await tester.ensureVisible(find.byKey(const ValueKey('ask-ai-submit')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ask-ai-submit')));
      await tester.pumpAndSettle();

      expect(fakeAi.calls, hasLength(1));
      expect(fakeAi.calls.single.helperId, 'llama:qwen3');
      expect(find.byKey(const ValueKey('ask-ai-answer')), findsOneWidget);
      expect(find.byKey(const ValueKey('ask-topic-action-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('ask-station-action-0')), findsOneWidget);

      // Clicking topic action chip jumps straight to Topics tab with Dlf + DE search results!
      final askScroll = find.byKey(const ValueKey('ask-ai-scroll'));
      await tester.drag(askScroll, const Offset(0, -300));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ask-topic-action-0')));
      await tester.pumpAndSettle();

      expect(find.byType(TopicSearchView), findsOneWidget);
      expect(find.text('Klimawandel in Europa'), findsOneWidget);
      expect(find.byKey(const ValueKey('topic-ask-ai')), findsOneWidget);

      // Return to Ask AI via TopicSearchView's "Ask AI for themes" button & click station action chip
      await tester.tap(find.byKey(const ValueKey('topic-ask-ai')));
      await tester.pumpAndSettle();
      expect(find.byType(AskAiView), findsOneWidget);

      await tester.drag(askScroll, const Offset(0, -300));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ask-station-action-0')));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(EarthGlobe), findsOneWidget);
      expect(find.text('Radio Swiss Jazz'), findsOneWidget);
    },
  );

  testWidgets(
    'Ask AI hides automatically when zero helpers are ready',
    (tester) async {
      await pumpRadioApp(tester, size: const Size(1280, 800));
      expect(find.byKey(const ValueKey('view-ask_ai')), findsNothing);
      expect(find.byKey(const ValueKey('now-playing-ask-ai')), findsNothing);
    },
  );

  testWidgets(
    'Ask AI NowPlaying entry point and Settings › AI controls work end-to-end',
    (tester) async {
      final paths = RadioPaths(
        configDir: p.join(tmp.path, 'config-ai-settings'),
        cacheDir: p.join(tmp.path, 'cache-ai-settings'),
        runtimeDir: p.join(tmp.path, 'run-ai-settings'),
      );
      services = RadioServices(
        paths: paths,
        settings: SettingsStore(paths.settingsFile),
        favorites: FavoritesStore(paths.favoritesFile),
        lastStation: LastStationStore(paths.lastStationFile),
        playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
        client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
        player: fakePlayer,
        askAi: FakeRadioAskRunner(),
        readLook: () async => const {},
        autoLoadCatalog: false,
      );
      await pumpRadioApp(tester, size: const Size(1280, 800));
      expect(find.byKey(const ValueKey('view-ask_ai')), findsOneWidget);

      // Start playback -> Ask AI entry appears in NowPlayingBar More menu and opens Ask AI with context
      await tester.tap(find.byKey(const ValueKey('play-stop-button')));
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('now-playing-more')));
      await pumpFrames(tester);
      expect(find.byKey(const ValueKey('now-playing-ask-ai')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('now-playing-ask-ai')));
      await pumpFrames(tester);
      expect(find.byType(AskAiView), findsOneWidget);
      expect(find.byKey(const ValueKey('ask-ai-context')), findsOneWidget);

      // Open Settings › AI and verify controls
      await tester.tap(find.byKey(const ValueKey('open-settings')));
      await tester.pump(const Duration(milliseconds: 80));

      await tester.tap(find.byKey(const ValueKey('settings-nav-ai')));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byKey(const ValueKey('settings-ai-enabled')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-ai-helper')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-ai-token-hint')), findsOneWidget);

      // Saved favorites go only to a helper the user approved (Claude Code here, an agent:
      // no locality test); the approval names it, warns, and can be withdrawn
      final shareFav = find.byKey(const ValueKey('settings-ai-share-favorites'));
      await tester.ensureVisible(shareFav);
      await tester.pump(const Duration(milliseconds: 80));
      expect(
        find.text(
          'Saved favorites are only sent to an AI helper you approved for them. The approval names the helper; another helper asks again.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.descendant(of: shareFav, matching: find.byType(Switch)));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byKey(const ValueKey('settings-ai-fav-confirm')), findsOneWidget);
      expect(find.text('Send saved favorites to Claude Code?'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-ai-fav-warning')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('settings-ai-fav-accept')));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(find.byKey(const ValueKey('settings-ai-fav-accept')));
      await tester.pump(const Duration(milliseconds: 80));
      expect(services.settings.read()['ai_share_favorites'], isTrue);
      expect(services.settings.read()['ai_share_favorites_helper'], 'claude|agent|approved');
      await tester.ensureVisible(shareFav);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(find.descendant(of: shareFav, matching: find.byType(Switch)));
      await tester.pump(const Duration(milliseconds: 80));
      expect(services.settings.read()['ai_share_favorites'], isFalse);
      expect(services.settings.read()['ai_share_favorites_helper'], '');

      // Toggle token usage hint off (the AI section sits below Programme guides & stations)
      await tester.ensureVisible(find.byKey(const ValueKey('settings-ai-token-hint')));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(find.byKey(const ValueKey('settings-ai-token-hint')));
      await tester.pump(const Duration(milliseconds: 80));
      expect(services.settings.read()['ai_token_hint'], isFalse);

      // Switch Ask AI to Off -> persists ai_enabled: false and hides Ask AI tab
      final aiEnabledDropdown = find.descendant(
        of: find.byKey(const ValueKey('settings-ai-enabled')),
        matching: find.byType(DropdownButton<String>),
      );
      await tester.ensureVisible(aiEnabledDropdown);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(aiEnabledDropdown);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tap(find.text('Off').last);
      await tester.pump(const Duration(milliseconds: 120));
      expect(services.settings.read()['ai_enabled'], isFalse);

      await tester.tap(find.byKey(const ValueKey('settings-back')));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byKey(const ValueKey('view-ask_ai')), findsNothing);
    },
  );

  testWidgets(
    'Unavailable shared and app-chosen helpers are labeled "(not available)" in AskAiView and SettingsPage',
    (tester) async {
      final paths = RadioPaths(
        configDir: p.join(tmp.path, 'config-ai-unavail'),
        cacheDir: p.join(tmp.path, 'cache-ai-unavail'),
        runtimeDir: p.join(tmp.path, 'run-ai-unavail'),
      );
      final fakeAi = FakeRadioAskRunner(
        helpers: const [
          RadioAiHelper(
            id: 'claude',
            name: 'Claude Code',
            installed: true,
            ready: true,
          ),
        ],
        sharedHelper: 'llama:gone',
      );
      services = RadioServices(
        paths: paths,
        settings: SettingsStore(paths.settingsFile),
        favorites: FavoritesStore(paths.favoritesFile),
        lastStation: LastStationStore(paths.lastStationFile),
        playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
        client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
        player: fakePlayer,
        askAi: fakeAi,
        readLook: () async => const {},
        autoLoadCatalog: false,
      );

      // 1. Unavailable shared helper (ai_helper == ''): both AskAiView and SettingsPage label it
      await pumpRadioApp(tester, size: const Size(1400, 900));
      final askTab = find.byKey(const ValueKey('view-ask_ai'));
      await tester.ensureVisible(askTab);
      await tester.tap(askTab);
      await tester.pumpAndSettle();
      expect(find.text('llama:gone (not available)'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('ask-ai-open-settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-nav-ai')));
      await tester.pumpAndSettle();
      final helperSetting = find.byKey(const ValueKey('settings-ai-helper'));
      await tester.ensureVisible(helperSetting);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: helperSetting,
          matching: find.text('llama:gone (not available)'),
        ),
        findsOneWidget,
      );

      // 2. Unavailable explicit app-chosen helper: both SettingsPage and AskAiView label it
      fakeAi.sharedHelper = '';
      final state = tester.state<RadioAppState>(find.byType(RadioApp));
      state.setSetting('ai_helper', 'codex');
      await tester.runAsync(state.model.refreshAiHelpers);
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: helperSetting,
          matching: find.text('codex (not available)'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('settings-back')));
      await tester.pumpAndSettle();
      expect(find.byType(AskAiView), findsOneWidget);
      expect(find.text('codex (not available)'), findsOneWidget);
      expect(find.byKey(const ValueKey('ask-ai-missing-helper')), findsOneWidget);
    },
  );

  testWidgets(
    'llama-server with only presets (no model file): not-ready text in Settings › AI and Ask AI errors, no llama helper',
    (tester) async {
      final paths = RadioPaths(
        configDir: p.join(tmp.path, 'config-ai-nomodels'),
        cacheDir: p.join(tmp.path, 'cache-ai-nomodels'),
        runtimeDir: p.join(tmp.path, 'run-ai-nomodels'),
      );
      final fakeAi = FakeRadioAskRunner(helpers: const [])
        ..llamaModels = LocalServerModels.notLoadable
        ..llamaFolder = '~/models';
      services = RadioServices(
        paths: paths,
        settings: SettingsStore(paths.settingsFile),
        favorites: FavoritesStore(paths.favoritesFile),
        lastStation: LastStationStore(paths.lastStationFile),
        playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
        client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
        player: fakePlayer,
        askAi: fakeAi,
        readLook: () async => const {},
        autoLoadCatalog: false,
      );
      await pumpRadioApp(tester, size: const Size(1400, 900));
      final state = tester.state<RadioAppState>(find.byType(RadioApp));
      await tester.runAsync(state.model.refreshAiHelpers);
      await tester.pump(const Duration(milliseconds: 80));
      const text = 'llama.cpp is running — no models in ~/models yet.';
      expect(state.model.llamaNoModelsText, text);
      expect(state.model.readyAiHelpers, isEmpty);
      final cfg = {...services.settings.read(), 'ai_enabled': true};
      expect(state.model.activeAiHelper(cfg), isNull);
      await tester.runAsync(() => state.model.askAi(RadioAiCategory.topics, 'Jazz', settings: cfg));
      expect(state.model.aiError, startsWith('$text\n'));
      expect(fakeAi.calls, isEmpty);

      // without a known folder: "its model folder"; a loadable model: no text
      fakeAi.llamaFolder = null;
      await tester.runAsync(state.model.refreshAiHelpers);
      expect(state.model.llamaNoModelsText, 'llama.cpp is running — no models in its model folder yet.');
      fakeAi.llamaModels = LocalServerModels.loadable;
      await tester.runAsync(state.model.refreshAiHelpers);
      expect(state.model.llamaNoModelsText, isNull);
    },
  );

  testWidgets('opens Help & Guide page from toolbar and closes via Back', (
    tester,
  ) async {
    await pumpRadioApp(tester, size: const Size(1280, 800));

    await tester.tap(find.byKey(const ValueKey('open-help')));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Help & Guide'), findsOneWidget);
    expect(find.text('World Radio & Podcast Map'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('Live & Podcast Translation'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Optional YouTube Audio (yt-dlp)'), findsOneWidget);
    expect(find.text('Live & Podcast Translation'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('help-back')));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Help & Guide'), findsNothing);
  });

  testWidgets(
    'Settings shows sidebar in wide/max view, compact nav in small view, and switches categories cleanly',
    (tester) async {
      // Wide / max view
      await pumpRadioApp(tester, size: const Size(1280, 900));

      await tester.tap(find.byKey(const ValueKey('open-settings')));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byKey(const ValueKey('settings-sidebar-nav')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-compact-nav')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('settings-nav-podcasts')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Show podcast hubs on the map'), findsOneWidget);
      expect(find.text('Enable YouTube audio channels'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('settings-nav-translation')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Source language'), findsOneWidget);
      expect(find.text('Target language'), findsOneWidget);
      expect(
        find.text('Translation engine (local LLM or agent)'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('settings-trans-model-search')), findsOneWidget);
      expect(find.text('Speech recognition (Whisper)'), findsOneWidget);

      // Small view: switches to compact top category strip
      await tester.binding.setSurfaceSize(const Size(540, 760));
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byKey(const ValueKey('settings-compact-nav')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-sidebar-nav')), findsNothing);
    },
  );
}
