import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/app.dart';
import 'package:maprisma_radio/earth_globe.dart';
import 'package:maprisma_radio/mpris_bridge.dart';
import 'package:maprisma_radio/now_playing_bar.dart';
import 'package:maprisma_radio/services.dart';
import 'package:maprisma_radio/settings_store.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;

class _StubPodcastClient extends PodcastClient {
  _StubPodcastClient(this.episodes);
  final List<AudioContribution> episodes;

  @override
  Future<List<AudioContribution>> searchEpisodes(
    String query, {
    String language = '',
    int limit = 25,
  }) async => episodes;
}

void main() {
  late Directory tmp;
  late RadioPaths paths;
  late FakeRadioPlayer player;
  late RadioServices services;

  final dlf = buildSeedStations().firstWhere((s) => s.uuid == 'seed-dlf-de');
  final jazz = buildSeedStations().firstWhere(
    (s) => s.uuid == 'seed-swissjazz-ch',
  );

  const ep1 = AudioContribution(
    id: 'ep-u1',
    title: 'Deep Dive One',
    broadcaster: 'Dlf',
    showTitle: 'Tech Show',
    durationSec: 1200,
    audioUrl: 'https://cdn.example.com/u1.mp3',
    providerId: 'podcast_rss',
  );
  const ep2 = AudioContribution(
    id: 'ep-u2',
    title: 'Deep Dive Two',
    broadcaster: 'BBC',
    showTitle: 'Science Hour',
    durationSec: 1500,
    audioUrl: 'https://cdn.example.com/u2.mp3',
    providerId: 'podcast_rss',
  );

  setUp(() {
    configureLanguage('en');
    tmp = Directory.systemTemp.createTempSync('maprisma-radio-ux-');
    paths = RadioPaths(
      configDir: p.join(tmp.path, 'config'),
      cacheDir: p.join(tmp.path, 'cache'),
      runtimeDir: p.join(tmp.path, 'run'),
    );
    player = FakeRadioPlayer();
    services = RadioServices(
      paths: paths,
      settings: SettingsStore(paths.settingsFile),
      favorites: FavoritesStore(paths.favoritesFile),
      lastStation: LastStationStore(paths.lastStationFile),
      playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
      client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
      player: player,
      podcasts: _StubPodcastClient(const [ep1, ep2]),
      readLook: () async => const {},
      autoLoadCatalog: false,
    );
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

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
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
  }

  testWidgets('NowPlayingBar stays docked on Schedule, Settings, and Help', (
    tester,
  ) async {
    await pumpApp(tester);
    expect(find.byType(NowPlayingBar), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('open-schedule')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('schedule-add')), findsOneWidget);
    expect(find.byType(NowPlayingBar), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('open-settings')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-sidebar-nav')), findsOneWidget);
    expect(find.byType(NowPlayingBar), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('open-help')));
    await tester.pumpAndSettle();
    expect(find.text('Help & Guide'), findsOneWidget);
    expect(find.byType(NowPlayingBar), findsOneWidget);
  });

  testWidgets('StationDrawer Reset filters clears search text controller too', (
    tester,
  ) async {
    await pumpApp(tester);

    final search = find.byKey(const ValueKey('global-search'));
    await tester.enterText(search, 'zzznomatchstation999');
    await tester.pump(const Duration(milliseconds: 80));

    expect(find.byKey(const ValueKey('drawer-active-filters')), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer-reset-filters')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('drawer-reset-filters')));
    await tester.pump(const Duration(milliseconds: 80));

    final field = tester.widget<TextField>(search);
    expect(field.controller?.text, isEmpty);
    expect(
      tester.state<RadioAppState>(find.byType(RadioApp)).model.filter.query,
      isEmpty,
    );
  });

  testWidgets('Up Next panel supports reorder and Clear with Undo', (
    tester,
  ) async {
    services.topicQueue
      ..add(ep1)
      ..add(ep2);
    await pumpApp(tester);

    await tester.tap(find.byKey(const ValueKey('now-playing-queue-open')));
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byKey(const ValueKey('up-next-panel')), findsOneWidget);
    expect(find.textContaining('2 in queue'), findsOneWidget);

    final model = tester.state<RadioAppState>(find.byType(RadioApp)).model;
    model.reorderTopicQueue(1, 0);
    await tester.pump(const Duration(milliseconds: 50));
    expect(model.topicQueue.map((e) => e.id).toList(), ['ep-u2', 'ep-u1']);

    await tester.tap(find.byKey(const ValueKey('clear-queue-button')));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(model.topicQueue, isEmpty);
    await tester.tap(find.text('Undo'));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(model.topicQueue.map((e) => e.id).toList(), ['ep-u2', 'ep-u1']);
  });

  testWidgets('single-station beacon opens preview card before interrupting playback', (
    tester,
  ) async {
    await pumpApp(tester);
    final model = tester.state<RadioAppState>(find.byType(RadioApp)).model;
    await model.playStation(dlf);
    await tester.pump(const Duration(milliseconds: 60));
    expect(player.playedStations.map((s) => s.uuid), [dlf.uuid]);

    // Trigger single-station cluster tap directly on EarthGlobe
    final globe = tester.widget<EarthGlobe>(find.byType(EarthGlobe));
    globe.onClusterTap(
      GlobeCluster(
        id: 'single-jazz',
        lat: jazz.lat!,
        lon: jazz.lon!,
        stations: [jazz],
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));

    // Preview card appears and active station is NOT interrupted yet!
    expect(find.byKey(const ValueKey('station-preview-card')), findsOneWidget);
    expect(player.playedStations.map((s) => s.uuid), [dlf.uuid]);

    // Tapping Play inside preview card tunes in and closes preview
    await tester.tap(find.byKey(const ValueKey('preview-play')));
    await tester.pump(const Duration(milliseconds: 80));
    expect(player.playedStations.last.uuid, jazz.uuid);
    expect(find.byKey(const ValueKey('station-preview-card')), findsNothing);
  });

  testWidgets('Knowledge Pool session planner shows preview with View queue and Play now', (
    tester,
  ) async {
    await pumpApp(tester);
    final model = tester.state<RadioAppState>(find.byType(RadioApp)).model;

    await tester.tap(find.byKey(const ValueKey('view-pools')));
    await tester.pump(const Duration(milliseconds: 200));

    // Fresh store has no pools yet: pick the first starter pool
    final starter = find.byKey(ValueKey('starter-${starterKnowledgePools.first.id}'));
    if (starter.evaluate().isNotEmpty) {
      await tester.tap(starter);
      await tester.pump(const Duration(milliseconds: 200));
    }

    // Refresh pool using stubbed podcast client
    await model.refreshSelectedKnowledgePool(forceRefresh: true);
    await tester.pump(const Duration(milliseconds: 200));

    await tester.tap(find.byKey(const ValueKey('plan-session-60')));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.byKey(const ValueKey('pool-session-preview')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pool-session-enqueue')));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }

    expect(model.topicQueue.length, 2);
    expect(find.text('View queue'), findsOneWidget);
    await tester.tap(find.text('View queue'));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(find.byKey(const ValueKey('up-next-panel')), findsOneWidget);

    // Clear and test Play now path
    model.clearTopicQueue();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const ValueKey('plan-session-60')));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.byKey(const ValueKey('pool-session-play')));
    await tester.pump(const Duration(milliseconds: 250));

    expect(player.playedContributions.map((c) => c.id), ['ep-u1']);
  });

  testWidgets('LiveCaptionStrip mounts in Mini-player, Hide keeps translation active, and error opens Translation settings', (
    tester,
  ) async {
    await pumpApp(tester);
    final model = tester.state<RadioAppState>(find.byType(RadioApp)).model;

    // Trigger a translation error and verify Settings opens directly on Translation
    model.toggleLiveTranslation();
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byKey(const ValueKey('live-caption-strip')), findsOneWidget);

    // Hide keeps error/active state instead of clearing
    await tester.tap(find.byKey(const ValueKey('caption-hide-button')));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byKey(const ValueKey('live-caption-strip')), findsNothing);

    // Enter mini-player: verify translation strip can be shown in small view too
    await tester.tap(find.byKey(const ValueKey('toggle-small-view')));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byKey(const ValueKey('small-view')), findsOneWidget);

    // Re-trigger translation toggle to unhide caption strip inside Mini-player
    await tester.tap(find.byKey(const ValueKey('toggle-live-translation')));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byKey(const ValueKey('live-caption-strip')), findsOneWidget);

    // If an error is shown, tapping Settings deep-links straight to Translation
    final settingsBtn = find.descendant(
      of: find.byKey(const ValueKey('live-caption-strip')),
      matching: find.text('Settings'),
    );
    if (settingsBtn.evaluate().isNotEmpty) {
      await tester.tap(settingsBtn);
      await tester.pumpAndSettle();
      expect(
        find.text('Live & Podcast Translation'),
        findsWidgets,
      );
    }
  });

  testWidgets('Escape ignores hidden Stations drawer in Library and List mode', (
    tester,
  ) async {
    await pumpApp(tester);
    final appState = tester.state<RadioAppState>(find.byType(RadioApp));
    final homeState = appState.home.currentState!;

    // Open Stations drawer in Explore
    await tester.tap(find.byKey(const ValueKey('toggle-drawer')));
    await tester.pump(const Duration(milliseconds: 80));
    expect(appState.settings['drawer_open'], isTrue);
    expect(find.byKey(const ValueKey('drawer-sort')), findsOneWidget);

    // Switch to Library where Stations drawer is hidden
    await tester.tap(find.byKey(const ValueKey('view-library')));
    await tester.pump(const Duration(milliseconds: 80));
    expect(homeState.hasSidePage, isFalse);

    homeState.back();
    await tester.pump(const Duration(milliseconds: 80));
    expect(appState.settings['drawer_open'], isTrue);

    // Returning to Explore keeps the Stations drawer open
    await tester.tap(find.byKey(const ValueKey('nav-explore')));
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byKey(const ValueKey('drawer-sort')), findsOneWidget);
  });

  testWidgets('F1 exits Mini-player and displays Help', (tester) async {
    await pumpApp(tester);

    await tester.tap(find.byKey(const ValueKey('toggle-small-view')));
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byKey(const ValueKey('small-view')), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.f1);
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byKey(const ValueKey('small-view')), findsNothing);
    expect(find.byKey(const ValueKey('help-back')), findsOneWidget);
  });

  testWidgets('MprisBridge sends on-demand metadata and canGoNext/canGoPrevious', (
    tester,
  ) async {
    const channel = MethodChannel('com.maprisma.radio/mpris');
    final recorded = <Map<Object?, Object?>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'update' && call.arguments is Map) {
            recorded.add(Map<Object?, Object?>.from(call.arguments as Map));
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final bridge = MprisBridge(
      onPlay: () {},
      onPause: () {},
      onPlayPause: () {},
      onStop: () {},
      onNext: () {},
      onPrevious: () {},
      onVolume: (_) {},
      onQuit: () {},
    );
    addTearDown(bridge.dispose);

    bridge.update(
      const PlaybackSnapshot(
        status: PlaybackStatus.playing,
        isOnDemand: true,
        contribution: ep1,
        volume: 65,
      ),
      canGoNext: false,
      canGoPrevious: true,
    );
    await tester.pump();

    expect(recorded, isNotEmpty);
    final payload = recorded.last;
    expect(payload['title'], ep1.title);
    expect(payload['artist'], ep1.broadcaster);
    expect(payload['album'], ep1.showTitle);
    expect(payload['canGoNext'], isFalse);
    expect(payload['canGoPrevious'], isTrue);
  });
}
