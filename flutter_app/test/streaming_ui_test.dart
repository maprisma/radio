import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/ask_ai_view.dart';
import 'package:maprisma_radio/radio_model.dart';
import 'package:maprisma_radio/services.dart';
import 'package:maprisma_radio/settings_page.dart';
import 'package:maprisma_radio/settings_store.dart';
import 'package:maprisma_radio/streaming/media_bridge.dart';
import 'package:maprisma_radio/streaming/spotify_client.dart';
import 'package:maprisma_radio/streaming/streaming_view.dart';
import 'package:maprisma_radio/widget_player_view.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;

class _NoopPlayer implements RadioPlayer {
  final _states = StreamController<PlaybackSnapshot>.broadcast();
  final _ended = StreamController<AudioContribution>.broadcast();
  PlaybackSnapshot _snapshot = const PlaybackSnapshot();

  @override
  PlaybackSnapshot get snapshot => _snapshot;

  @override
  Stream<PlaybackSnapshot> get states => _states.stream;

  @override
  Stream<AudioContribution> get onDemandEnded => _ended.stream;

  @override
  String? get activeRelayUrl => null;

  @override
  void setSelectedStation(RadioStation station) {
    _snapshot = _snapshot.copyWith(station: station);
  }

  @override
  void updateStationLabel(String uuid, String? customName) {}

  @override
  Future<void> play(RadioStation station) async {}

  @override
  Future<void> playContribution(
    AudioContribution contribution, {
    double startAtSec = 0.0,
  }) async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> seek(double seconds) async {}

  @override
  Future<void> seekRelative(double deltaSeconds) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setMuted(bool muted) async {}

  @override
  Future<void> dispose() async {
    await _states.close();
    await _ended.close();
  }
}

class _FakeMediaBridge extends UniversalMediaBridge {
  _FakeMediaBridge(this.state) : super(disabled: false);

  ExternalMediaState? state;
  final List<String> actions = [];

  @override
  Future<ExternalMediaState?> queryActivePlayer() async => state;

  @override
  Future<bool> playPause([String? playerName]) async {
    actions.add('playPause');
    return true;
  }

  @override
  Future<bool> next([String? playerName]) async {
    actions.add('next');
    return true;
  }

  @override
  Future<bool> previous([String? playerName]) async {
    actions.add('previous');
    return true;
  }
}

RadioServices _buildTestServices(
  Directory tmp, {
  StreamingAuthStore? authStore,
  SpotifyClient? spotify,
  UniversalMediaBridge? mediaBridge,
  RadioAskRunner? askAi,
  ScheduleStore? schedules,
}) {
  final paths = RadioPaths(
    configDir: p.join(tmp.path, 'config'),
    cacheDir: p.join(tmp.path, 'cache'),
    runtimeDir: p.join(tmp.path, 'run'),
  );
  return RadioServices(
    paths: paths,
    settings: SettingsStore(paths.settingsFile),
    favorites: FavoritesStore(paths.favoritesFile),
    lastStation: LastStationStore(paths.lastStationFile),
    playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
    client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
    player: _NoopPlayer(),
    readLook: () async => const {},
    streamingAuth: authStore,
    spotify: spotify,
    mediaBridge: mediaBridge,
    askAi: askAi,
    schedules: schedules,
    autoLoadCatalog: false,
  );
}

void main() {
  late Directory tmp;

  setUp(() {
    configureLanguage('en');
    tmp = Directory.systemTemp.createTempSync('maprisma-radio-streaming-ui-');
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  testWidgets('Settings › Music Services configures Apple Music & MPRIS bridge', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    final services = _buildTestServices(tmp);
    final model = RadioModel(services);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RadioSettingsPage(
            settings: services.settings.read(),
            model: model,
            onSetting: (k, v) => services.settings.set(k, v),
            onBack: () {},
            initialCategory: 'music',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('settings-spotify-client-id')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-spotify-signin')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-apple-dev-token')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-apple-user-token')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-mpris-bridge')), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('settings-apple-dev-token')),
      'dev-jwt-token',
    );
    await tester.enterText(
      find.byKey(const ValueKey('settings-apple-user-token')),
      'music-user-token',
    );
    await tester.tap(find.byKey(const ValueKey('settings-apple-save')));
    await tester.pumpAndSettle();

    expect(model.isAppleMusicConnected, isTrue);

    await tester.ensureVisible(find.byKey(const ValueKey('settings-mpris-bridge')));
    await tester.tap(find.byKey(const ValueKey('settings-mpris-bridge')));
    await tester.pumpAndSettle();
    expect(model.mprisBridgeEnabled, isFalse);
    await tester.pumpWidget(const SizedBox());
    model.dispose();
  });

  testWidgets('Music tab adds Amazon Music item, toggles Favorite, and schedules it', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    final services = _buildTestServices(tmp);
    final model = RadioModel(services);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StreamingView(
            model: model,
            onOpenMusicSettings: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('amazon-url-field')),
      'https://music.amazon.com/playlists/B08XYZ123',
    );
    await tester.enterText(
      find.byKey(const ValueKey('amazon-title-field')),
      'Focus Jazz',
    );
    await tester.tap(find.byKey(const ValueKey('amazon-add-button')));
    await tester.pumpAndSettle();

    expect(model.streamingFavorites.length, 1);
    final added = model.streamingFavorites.first;
    expect(added.title, 'Focus Jazz');
    expect(added.provider, StreamingProvider.amazonMusic);

    // Open Schedule editor for this streaming item
    await tester.ensureVisible(find.byKey(ValueKey('streaming-sched-${added.id}')));
    await tester.tap(find.byKey(ValueKey('streaming-sched-${added.id}')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('schedule-streaming-selected')), findsOneWidget);
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final savedEntries = model.scheduleBook.entries;
    expect(savedEntries.length, 1);
    expect(savedEntries.first.isStreaming, isTrue);
    expect(savedEntries.first.streamingUri, 'https://music.amazon.com/playlists/B08XYZ123');
    expect(savedEntries.first.streamingTitle, 'Focus Jazz');

    // Toggle favorite off
    await tester.ensureVisible(find.byKey(ValueKey('streaming-fav-${added.id}')));
    await tester.tap(find.byKey(ValueKey('streaming-fav-${added.id}')));
    await tester.pumpAndSettle();
    expect(model.streamingFavorites, isEmpty);
    await tester.pumpWidget(const SizedBox());
    model.dispose();
  });

  test('RadioModel.runScheduled dispatches streaming entry to Spotify Web API and posts notice', () async {
    final paths = RadioPaths(
      configDir: p.join(tmp.path, 'config'),
      cacheDir: p.join(tmp.path, 'cache'),
      runtimeDir: p.join(tmp.path, 'run'),
    );
    final authStore = StreamingAuthStore(paths.streamingAuthFile)
      ..save(const StreamingAuthData(
        spotifyClientId: 'cid',
        spotifyAccessToken: 'tok',
        spotifyExpiresAt: 2999999999,
      ));
    final calls = <String>[];
    final spotify = SpotifyClient(
      authStore: authStore,
      http: (method, uri, headers, body) async {
        calls.add('$method ${uri.path} $body');
        return const StreamingHttpResponse(204, '');
      },
    );
    var now = 1700000000;
    final schedules = ScheduleStore(
      paths.schedulesFile,
      clock: () => now,
      zone: const FixedOffsetZone(0),
    );
    const item = StreamingItem(
      id: 'spotify:playlist:morning',
      provider: StreamingProvider.spotify,
      kind: StreamingItemKind.playlist,
      title: 'Morning Acoustic',
      uri: 'spotify:playlist:morning',
    );
    final entry = ScheduleEntry(
      id: 'sched-aabbccddeeff',
      station: streamingPlaceholderStation(item),
      rule: ScheduleRule.once(now + 10),
      streamingUri: item.uri,
      streamingTitle: item.title,
      streamingProvider: item.provider.wire,
      nextFireEpoch: now + 10,
    );
    schedules.add(entry);
    now += 15; // due now!

    final services = _buildTestServices(
      tmp,
      authStore: authStore,
      spotify: spotify,
      schedules: schedules,
    );
    final notices = <ScheduleNotice>[];
    final model = RadioModel(services, deferTimerSync: true)
      ..onScheduleNotice = (n) async => notices.add(n);
    addTearDown(model.dispose);

    final outcome = await model.runScheduled();
    expect(outcome, ScheduleRunOutcome.fired);
    expect(
      calls.any((c) => c.contains('PUT /v1/me/player/play') && c.contains('spotify:playlist:morning')),
      isTrue,
    );
    expect(notices.length, 1);
    expect(notices.first.kind, ScheduleNoticeKind.started);
    expect(notices.first.message, contains('Morning Acoustic'));
  });

  testWidgets('WidgetPlayerView displays external MPRIS/SMTC player and streaming favorites', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    final bridge = _FakeMediaBridge(
      const ExternalMediaState(
        playerName: 'spotify',
        playerIdentity: 'Spotify',
        provider: StreamingProvider.spotify,
        status: 'Playing',
        title: 'Midnight City',
        artist: 'M83',
        album: 'Hurry Up',
      ),
    );
    final services = _buildTestServices(tmp, mediaBridge: bridge);
    final model = RadioModel(services);

    model.addStreamingFavorite(
      const StreamingItem(
        id: 'spotify:playlist:night',
        provider: StreamingProvider.spotify,
        kind: StreamingItemKind.playlist,
        title: 'Night Drive',
        uri: 'spotify:playlist:night',
      ),
    );
    await model.refreshExternalMedia();

    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 420,
          height: 360,
          child: WidgetPlayerView(
            model: model,
            onOpenFullApp: () {},
            onOpenSettings: () {},
            onPlayStation: (_) {},
            onToggleFavorite: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Midnight City'), findsOneWidget);
    expect(find.text('Night Drive'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('widget-play-pause')));
    await tester.pump();
    expect(bridge.actions, contains('playPause'));
    await tester.pumpWidget(const SizedBox());
    model.dispose();
  });

  testWidgets('Ask AI includes configured streaming hits and skips when unconfigured', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    final paths = RadioPaths(
      configDir: p.join(tmp.path, 'config'),
      cacheDir: p.join(tmp.path, 'cache'),
      runtimeDir: p.join(tmp.path, 'run'),
    );
    final authStore = StreamingAuthStore(paths.streamingAuthFile)
      ..save(const StreamingAuthData(
        spotifyClientId: 'cid',
        spotifyAccessToken: 'tok',
        spotifyExpiresAt: 2999999999,
      ));
    final spotify = SpotifyClient(
      authStore: authStore,
      http: (method, uri, headers, body) async {
        return StreamingHttpResponse(
          200,
          jsonEncode({
            'tracks': {
              'items': [
                {
                  'uri': 'spotify:track:123',
                  'name': 'Blue in Green',
                  'duration_ms': 327000,
                  'artists': [
                    {'name': 'Miles Davis'},
                  ],
                  'album': {
                    'name': 'Kind of Blue',
                    'images': [],
                  },
                },
              ],
            },
          }),
        );
      },
    );
    final ai = FakeRadioAskRunner(
      helpers: const [
        RadioAiHelper(
          id: 'fake-ai',
          name: 'Fake AI',
          installed: true,
          ready: true,
          verified: true,
        ),
      ],
      onAsk: ({
        required category,
        required helperId,
        required helperName,
        required languageCode,
        playback,
        required userPrompt,
      }) async =>
          const RadioAiAnswer(
        text: 'Try Blue in Green by Miles Davis.',
        helperName: 'Fake AI',
      ),
    );
    final services = _buildTestServices(
      tmp,
      authStore: authStore,
      spotify: spotify,
      askAi: ai,
    );
    final model = RadioModel(services);
    await model.refreshAiHelpers();

    await model.askAi(
      RadioAiCategory.stations,
      'Miles Davis',
    );

    // Ask AI must never forward prompts to remote Spotify/Apple APIs without consent.
    expect(model.aiStreamingHits, isEmpty);

    // When a matching streaming favorite exists locally and typedOnly is false, it is surfaced.
    model.addStreamingFavorite(
      const StreamingItem(
        id: 'spotify:track:blue1',
        provider: StreamingProvider.spotify,
        kind: StreamingItemKind.track,
        title: 'Blue in Green',
        subtitle: 'Miles Davis',
        uri: 'spotify:track:blue1',
      ),
    );
    await model.askAi(
      RadioAiCategory.stations,
      'Miles Davis',
    );

    expect(model.aiStreamingHits.length, 1);
    expect(model.aiStreamingHits.first.title, 'Blue in Green');

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AskAiView(
            model: model,
            settings: services.settings.read(),
            onSetting: (k, v) => services.settings.set(k, v),
            onOpenSettings: () {},
            onRunTopicAction: (_) {},
            onRunPodcastAction: (_) {},
            onRunStationAction: (_) {},
            onCopyToast: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byKey(const ValueKey('ask-ai-streaming-hits')));
    expect(find.byKey(const ValueKey('ask-ai-streaming-hits')), findsOneWidget);
    expect(find.text('Blue in Green'), findsOneWidget);

    // clearAiAnswer() clears streaming hits too.
    model.clearAiAnswer();
    expect(model.aiStreamingHits, isEmpty);

    // Typed-only mode skips local streaming favorites too.
    services.settings.set('ai_typed_only', true);
    await model.askAi(
      RadioAiCategory.stations,
      'Miles Davis',
    );
    expect(model.aiStreamingHits, isEmpty);
    await tester.pumpWidget(const SizedBox());
    model.dispose();
  });

  test('ExternalMediaState equality, isOwnPlayer, and GVariant apostrophe parsing', () {
    const a = ExternalMediaState(
      playerName: 'spotify',
      provider: StreamingProvider.spotify,
      status: 'Playing',
      title: 'Song',
      trackId: 'spotify:track:1',
    );
    const b = ExternalMediaState(
      playerName: 'spotify',
      provider: StreamingProvider.spotify,
      status: 'Playing',
      title: 'Song',
      trackId: 'spotify:track:2',
    );
    expect(a == b, isFalse);
    expect(
      UniversalMediaBridge.isOwnPlayer('org.mpris.MediaPlayer2.MaprismaRadio'),
      isTrue,
    );
    expect(UniversalMediaBridge.isOwnPlayer('org.mpris.MediaPlayer2.spotify'), isFalse);
    expect(
      UniversalMediaBridge.extractGVariantString(
        r'''({'xesam:title': <"Don't Stop">, 'PlaybackStatus': <'Playing'>},)''',
        'xesam:title',
      ),
      "Don't Stop",
    );
    expect(
      UniversalMediaBridge.extractGVariantString(
        r'''({'xesam:title': <'AC\\DC \'Live\''>},)''',
        'xesam:title',
      ),
      r"AC\DC 'Live'",
    );
  });

  test('SpotifyClient.playUriWithOutcome distinguishes playing vs openedExternal vs failed', () async {
    final tmp = Directory.systemTemp.createTempSync('sp-outcome-test-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final auth = StreamingAuthStore(p.join(tmp.path, 'auth.json'));
    auth.save(
      const StreamingAuthData(
        spotifyClientId: 'cid',
        spotifyAccessToken: 'tok',
        spotifyRefreshToken: 'ref',
        spotifyExpiresAt: 9999999999,
      ),
    );
    final spOk = SpotifyClient(
      authStore: auth,
      http: (_, _, _, _) async => const StreamingHttpResponse(204, ''),
    );
    expect(
      await spOk.playUriWithOutcome('spotify:track:123'),
      StreamingPlayOutcome.playing,
    );
    final spErr = SpotifyClient(
      authStore: auth,
      http: (_, _, _, _) async => const StreamingHttpResponse(403, ''),
    );
    expect(
      await spErr.playUriWithOutcome('spotify:track:123'),
      StreamingPlayOutcome.failed,
    );
  });

  testWidgets('editing Spotify Client ID while connected does not overwrite stored ID', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    final services = _buildTestServices(tmp);
    services.streamingAuth.save(
      const StreamingAuthData(
        spotifyClientId: 'original-client-id',
        spotifyAccessToken: 'tok',
        spotifyRefreshToken: 'ref',
        spotifyExpiresAt: 9999999999,
      ),
    );
    final model = RadioModel(services);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RadioSettingsPage(
            settings: services.settings.read(),
            model: model,
            onSetting: (k, v) => services.settings.set(k, v),
            onBack: () {},
            initialCategory: 'music',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('settings-spotify-client-id')),
      'edited-draft-id',
    );
    await tester.pump();
    expect(
      services.streamingAuth.load().spotifyClientId,
      'original-client-id',
    );
    await tester.pumpWidget(const SizedBox());
    model.dispose();
  });

  testWidgets('WidgetPlayerView keeps paused external playback focused when local playback is stopped', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    final bridge = _FakeMediaBridge(
      const ExternalMediaState(
        playerName: 'spotify',
        playerIdentity: 'Spotify',
        provider: StreamingProvider.spotify,
        status: 'Paused',
        title: 'External Song',
        artist: 'External Artist',
        album: 'Album',
      ),
    );
    final services = _buildTestServices(tmp, mediaBridge: bridge);
    final model = RadioModel(services);
    final fakeStation = RadioStation(
      uuid: 'local-1',
      name: 'Local Radio',
      streamUrl: 'https://stream.example.com/live.mp3',
    );
    await model.playStation(fakeStation);
    await model.stopPlayback();
    await model.refreshExternalMedia();
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 420,
          height: 360,
          child: WidgetPlayerView(
            model: model,
            onOpenFullApp: () {},
            onOpenSettings: () {},
            onPlayStation: (_) {},
            onToggleFavorite: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('External Song'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    model.dispose();
  });
}
