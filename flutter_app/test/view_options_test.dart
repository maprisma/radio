import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/app.dart';
import 'package:maprisma_radio/earth_globe.dart';
import 'package:maprisma_radio/now_playing_bar.dart';
import 'package:maprisma_radio/services.dart';
import 'package:maprisma_radio/settings_store.dart';
import 'package:maprisma_radio/streaming/media_bridge.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;

class _FakePodcastClient extends PodcastClient {
  _FakePodcastClient({
    this.episodes = const [],
    this.searchShowResults = const [],
    this.onLoadFeed,
  });

  final List<AudioContribution> episodes;
  final List<PodcastShow> searchShowResults;
  final Future<PodcastFeedResult> Function(
    String feedUrl,
    PodcastShow? fallbackShow,
  )?
  onLoadFeed;
  final List<String> searchCalls = [];

  @override
  Future<List<PodcastShow>> searchShows(
    String query, {
    String language = '',
    int limit = 20,
  }) async {
    searchCalls.add(query);
    return searchShowResults;
  }

  @override
  Future<PodcastFeedResult> loadFeed(
    String feedUrl, {
    PodcastShow? fallbackShow,
    bool forceRefresh = false,
  }) async {
    if (onLoadFeed != null) return onLoadFeed!(feedUrl, fallbackShow);
    return PodcastFeedResult(
      show:
          fallbackShow ??
          PodcastShow(
            id: PodcastShow.idForFeed(feedUrl),
            title: 'Mock Show',
            feedUrl: feedUrl,
          ),
      episodes: episodes,
    );
  }
}

class _FakeRadioBrowserClient extends RadioBrowserClient {
  _FakeRadioBrowserClient({
    required super.cacheFilePath,
    this.remoteHits = const [],
  });

  final List<RadioStation> remoteHits;
  final List<String> searchCalls = [];

  @override
  Future<List<RadioStation>> fetchWorldCatalog({int geoLimit = 4500}) async =>
      buildSeedStations();

  @override
  Future<List<RadioStation>> searchRemote(
    String query, {
    String? tag,
    int limit = 60,
  }) async {
    searchCalls.add(query);
    return remoteHits;
  }
}

void main() {
  late Directory tmp;
  late RadioPaths paths;
  late RadioServices services;
  final dlf = buildSeedStations().firstWhere((s) => s.uuid == 'seed-dlf-de');
  final jazz = buildSeedStations().firstWhere(
    (s) => s.uuid == 'seed-swissjazz-ch',
  );

  RadioServices buildServices({
    PodcastClient? podcasts,
    ScheduleStore? schedules,
    PodcastStore? podcastStore,
    FakeRadioPlayer? player,
    RadioBrowserClient? client,
    bool autoLoadCatalog = false,
  }) {
    final s = RadioServices(
      paths: paths,
      settings: SettingsStore(paths.settingsFile),
      favorites: FavoritesStore(paths.favoritesFile),
      lastStation: LastStationStore(paths.lastStationFile),
      playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
      client: client ?? RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
      player: player ?? FakeRadioPlayer(),
      podcasts: podcasts,
      podcastStore: podcastStore,
      schedules: schedules,
      askAi: FakeRadioAskRunner(),
      mediaBridge: UniversalMediaBridge(disabled: true),
      readLook: () async => const {},
      autoLoadCatalog: autoLoadCatalog,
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

    await tester.tap(find.byKey(const ValueKey('settings-nav-map')));
    await pumpUi(tester);
    await tester.ensureVisible(hideMapToggle);
    await pumpUi(tester);
    await tester.tap(
      find.descendant(of: hideMapToggle, matching: find.byType(Switch)),
    );
    await pumpUi(tester);
    expect(services.settings.read()['hide_map'], isTrue);

    // Return to main view: map is hidden
    await tester.tap(find.byKey(const ValueKey('settings-back')));
    await pumpUi(tester);
    expect(find.byType(EarthGlobe), findsNothing);
  });

  testWidgets(
    'default_view widget opens WidgetPlayerView with favorites and search',
    (tester) async {
      final pod = PodcastShow(
        id: PodcastShow.idForFeed('https://example.org/pod.xml'),
        title: 'Tech Briefing',
        feedUrl: 'https://example.org/pod.xml',
        author: 'Tech Desk',
      );
      services.favorites.addPodcast(pod);
      services.settings.set('default_view', 'widget');

      await pumpApp(tester, size: const Size(440, 620));

      expect(find.byKey(const ValueKey('widget-player-view')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('widget-now-playing-card')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('widget-search')), findsOneWidget);
      expect(find.byKey(ValueKey('widget-station-${dlf.uuid}')), findsOneWidget);
      expect(find.byKey(ValueKey('widget-podcast-${pod.id}')), findsOneWidget);

      // Search filters favorites (including station in directory: no duplicate keys)
      await tester.enterText(
        find.byKey(const ValueKey('widget-search')),
        'Deutschlandfunk',
      );
      await pumpUi(tester);
      expect(find.byKey(ValueKey('widget-station-${dlf.uuid}')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.enterText(
        find.byKey(const ValueKey('widget-search')),
        'Tech',
      );
      await pumpUi(tester);
      expect(find.byKey(ValueKey('widget-podcast-${pod.id}')), findsOneWidget);

      // Switch to Full App
      await tester.tap(find.byKey(const ValueKey('widget-open-full-app')));
      await pumpUi(tester);
      expect(find.byKey(const ValueKey('widget-player-view')), findsNothing);
      expect(find.byType(EarthGlobe), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'WidgetPlayerView indicates defined schedules, toggles inline, and pauses all',
    (tester) async {
      final now = 1766300000;
      const zone = FixedOffsetZone(3600, 'CET');
      final schedStore = ScheduleStore(
        paths.schedulesFile,
        zone: zone,
        clock: () => now,
      );
      final saved = schedStore.add(
        ScheduleEntry(
          id: newScheduleId(),
          station: dlf,
          rule: ScheduleRule.repeating(
            ScheduleRepeat.daily,
            7,
            30,
            zone: zone,
          ),
          label: 'Morning News',
        ),
      );
      final custom = buildServices(schedules: schedStore);
      custom.settings.set('default_view', 'widget');

      await pumpApp(tester, size: const Size(440, 680), customServices: custom);

      // Header pill, next-schedule strip, and per-station schedule badge appear
      expect(find.byKey(const ValueKey('widget-schedules-toggle')), findsOneWidget);
      expect(find.byKey(const ValueKey('widget-schedule-strip')), findsOneWidget);
      expect(
        find.byKey(ValueKey('widget-station-schedule-${dlf.uuid}')),
        findsOneWidget,
      );
      expect(find.textContaining('Morning News'), findsWidgets);

      // Expand inline schedule drawer and toggle entry off
      await tester.tap(find.byKey(const ValueKey('widget-schedule-strip')));
      await pumpUi(tester);
      expect(find.byKey(const ValueKey('widget-schedule-drawer')), findsOneWidget);

      await tester.tap(
        find.byKey(ValueKey('widget-schedule-switch-${saved.id}')),
      );
      await pumpUi(tester);
      expect(schedStore.read().entries.first.enabled, isFalse);

      // Pause all schedules and verify paused label
      await tester.tap(find.byKey(const ValueKey('widget-schedule-pause-all')));
      await pumpUi(tester);
      expect(schedStore.read().paused, isTrue);
      expect(find.text('Schedules paused'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'WidgetPlayerView supports podcasts: continue listening, episodes, seek, stop when paused',
    (tester) async {
      final feedUrl = 'https://example.org/tech.xml';
      final pod = PodcastShow(
        id: PodcastShow.idForFeed(feedUrl),
        title: 'Tech Briefing',
        feedUrl: feedUrl,
        author: 'Tech Desk',
      );
      final ep1 = AudioContribution(
        id: 'ep-1',
        title: 'Episode 1: Audio Widgets',
        broadcaster: 'Tech Desk',
        showTitle: 'Tech Briefing',
        durationSec: 1200,
        audioUrl: 'https://example.org/ep1.mp3',
        providerId: 'podcast_rss',
      );
      final podStore = PodcastStore(paths.podcastsFile);
      podStore.recordProgress(ep1, 300, durationSec: 1200);
      final fakePlayer = FakeRadioPlayer();
      final custom = buildServices(
        podcasts: _FakePodcastClient(episodes: [ep1]),
        podcastStore: podStore,
        player: fakePlayer,
      );
      custom.favorites.addPodcast(pod);
      custom.settings.set('default_view', 'widget');

      await pumpApp(tester, size: const Size(440, 720), customServices: custom);

      // Continue listening section shows resumable episode
      expect(find.text('Continue listening'), findsOneWidget);
      expect(
        find.byKey(ValueKey('widget-continue-${podcastProgressKey(ep1)}')),
        findsOneWidget,
      );

      // Expand inline episodes drawer for favorite podcast
      await tester.tap(find.byKey(ValueKey('widget-podcast-expand-${pod.id}')));
      await pumpUi(tester);
      expect(
        find.byKey(ValueKey('widget-podcast-episodes-${pod.id}')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('widget-episode-ep-1')), findsOneWidget);

      // Simulate paused on-demand playback: Stop button stays enabled & seek slider renders
      fakePlayer.emitForTest(
        PlaybackSnapshot(
          status: PlaybackStatus.paused,
          isOnDemand: true,
          contribution: ep1,
          positionSec: 300,
          durationSec: 1200,
          volume: 60,
          muted: true,
        ),
      );
      await pumpUi(tester);

      final stopBtn = tester.widget<IconButton>(
        find.byKey(const ValueKey('widget-stop')),
      );
      expect(stopBtn.onPressed, isNotNull);
      expect(find.byKey(const ValueKey('widget-seek-slider')), findsOneWidget);

      // Dragging volume slider while muted unmutes and sets volume
      final volSlider = find.byKey(const ValueKey('widget-volume-slider'));
      final volCenter = tester.getCenter(volSlider);
      await tester.dragFrom(volCenter, const Offset(40, 0));
      await pumpUi(tester);
      expect(fakePlayer.snapshot.muted, isFalse);

      // Scroll wheel over hero card steps volume
      final volBefore = fakePlayer.snapshot.volume;
      final heroCenter = tester.getCenter(
        find.byKey(const ValueKey('widget-now-playing-card')),
      );
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: heroCenter,
          scrollDelta: const Offset(0, -100),
        ),
      );
      await pumpUi(tester);
      expect(fakePlayer.snapshot.volume, greaterThanOrEqualTo(volBefore));

      // Verify drag-safe seek slider seeks on drag end
      final seekSlider = find.byKey(const ValueKey('widget-seek-slider'));
      await tester.drag(seekSlider, const Offset(60, 0));
      await pumpUi(tester);
      expect(fakePlayer.snapshot.positionSec, greaterThan(300));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'WidgetPlayerView keyboard focus, Esc search clear, Settings/Schedule return, and short/narrow layouts',
    (tester) async {
      final custom = buildServices();
      custom.settings.set('default_view', 'widget');
      await pumpApp(tester, size: const Size(440, 660), customServices: custom);

      // Ctrl+F focuses widget search
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await pumpUi(tester);

      final tf = tester.widget<TextField>(
        find.byKey(const ValueKey('widget-search')),
      );
      expect(tf.focusNode?.hasFocus, isTrue);

      // Typing & pressing Escape once leaves the text field, second Escape clears search
      await tester.enterText(
        find.byKey(const ValueKey('widget-search')),
        'Jazz',
      );
      await pumpUi(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await pumpUi(tester);
      expect(tf.focusNode?.hasFocus, isFalse);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('widget-search')))
            .controller
            ?.text,
        'Jazz',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await pumpUi(tester);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('widget-search')))
            .controller
            ?.text,
        isEmpty,
      );

      // Open Settings from widget view -> Back returns to WidgetPlayerView
      await tester.tap(find.byKey(const ValueKey('widget-open-settings')));
      await pumpUi(tester);
      expect(find.byKey(const ValueKey('widget-player-view')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('settings-back')));
      await pumpUi(tester);
      expect(find.byKey(const ValueKey('widget-player-view')), findsOneWidget);

      // Narrow, short, and scaled layout sanity + labeled tap targets
      tester.view.physicalSize = const Size(310, 300);
      await pumpUi(tester);
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(380, 640);
      await pumpUi(tester);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      expect(tester.takeException(), isNull);

      // Scaled text + reduced motion check
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await pumpUi(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'WidgetPlayerView keeps typing local until submit, cancels Full-view debounce, and hides raw podcast errors',
    (tester) async {
      final remoteStation = RadioStation(
        uuid: 'remote-1',
        name: 'Remote Unmatched FM',
        streamUrl: 'https://example.org/remote.mp3',
        homepage: '',
        tags: const ['news'],
        country: 'DE',
        countryCode: 'DE',
        state: '',
        language: 'german',
        codec: 'MP3',
        bitrate: 128,
        votes: 10,
      );
      final pod1 = PodcastShow(
        id: PodcastShow.idForFeed('https://example.org/pod1.xml'),
        title: 'Pod One',
        feedUrl: 'https://example.org/pod1.xml',
      );
      final pod2 = PodcastShow(
        id: PodcastShow.idForFeed('https://example.org/pod2.xml'),
        title: 'Pod Two',
        feedUrl: 'https://example.org/pod2.xml',
      );
      final remotePod = PodcastShow(
        id: PodcastShow.idForFeed('https://example.org/unmatched.xml'),
        title: 'Unmatched Podcast',
        feedUrl: 'https://example.org/unmatched.xml',
      );
      final pod1Completer = Completer<PodcastFeedResult>();
      final fakeClient = _FakeRadioBrowserClient(
        cacheFilePath: paths.stationsCacheFile,
        remoteHits: [remoteStation],
      );
      final fakePodcasts = _FakePodcastClient(
        searchShowResults: [remotePod],
        onLoadFeed: (url, fallback) {
          if (url == pod1.feedUrl) return pod1Completer.future;
          return Future<PodcastFeedResult>.error(
            const SocketException('secret internal host'),
          );
        },
      );
      final custom = buildServices(
        client: fakeClient,
        podcasts: fakePodcasts,
        autoLoadCatalog: true,
      );
      custom.favorites
        ..addPodcast(pod1)
        ..addPodcast(pod2);

      // Start in Full view and schedule a debounce timer before switching to Widget view
      await pumpApp(tester, size: const Size(1280, 820), customServices: custom);
      await tester.enterText(
        find.byType(TextField).first,
        'pending_full_query',
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Widget player'));
      await pumpUi(tester);
      // Wait well past the 450 ms debounce window
      await tester.pump(const Duration(milliseconds: 600));
      expect(fakeClient.searchCalls, isEmpty);
      expect(fakePodcasts.searchCalls, isEmpty);

      // Typing in Widget Player stays strictly local even past the 450 ms debounce
      await tester.enterText(
        find.byKey(const ValueKey('widget-search')),
        'Jazz',
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(fakeClient.searchCalls, isEmpty);
      expect(fakePodcasts.searchCalls, isEmpty);

      await tester.enterText(
        find.byKey(const ValueKey('widget-search')),
        'zzzz_unmatched_query',
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(fakeClient.searchCalls, isEmpty);
      expect(fakePodcasts.searchCalls, isEmpty);

      // Explicit submit triggers both online searches
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await pumpUi(tester);
      expect(fakeClient.searchCalls, ['zzzz_unmatched_query']);
      expect(fakePodcasts.searchCalls, ['zzzz_unmatched_query']);
      expect(find.text('Unmatched Podcast'), findsOneWidget);

      // Subsequent typing clears stale podcast results with zero extra online calls
      await tester.enterText(
        find.byKey(const ValueKey('widget-search')),
        'changed_local_only',
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Unmatched Podcast'), findsNothing);
      expect(fakeClient.searchCalls, ['zzzz_unmatched_query']);
      expect(fakePodcasts.searchCalls, ['zzzz_unmatched_query']);

      // Clear search to return to favorites and verify feed supersede + generic error
      await tester.enterText(find.byKey(const ValueKey('widget-search')), '');
      await pumpUi(tester);

      // Start playFavoritePodcast(pod1) (hangs), then supersede with openPodcastShow(pod2) (fails)
      await tester.tap(find.byKey(ValueKey('widget-podcast-${pod1.id}')));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.ensureVisible(
        find.byKey(ValueKey('widget-podcast-expand-${pod2.id}')),
      );
      await tester.tap(find.byKey(ValueKey('widget-podcast-expand-${pod2.id}')));
      await pumpUi(tester);

      expect(find.text('Could not load this podcast feed.'), findsOneWidget);
      expect(find.textContaining('secret internal host'), findsNothing);

      // Completing superseded pod1 call must not crash or leave an error/spinner
      pod1Completer.complete(
        PodcastFeedResult(show: pod1, episodes: const []),
      );
      await pumpUi(tester);
      expect(find.text('Could not load this podcast feed.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
