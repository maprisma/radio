import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/ask_ai_view.dart';
import 'package:maprisma_radio/playlists_panel.dart';
import 'package:maprisma_radio/radio_model.dart';
import 'package:maprisma_radio/services.dart';
import 'package:maprisma_radio/settings_page.dart';
import 'package:maprisma_radio/settings_store.dart';
import 'package:maprisma_radio/streaming/apple_music_client.dart';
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

    expect(find.byKey(const ValueKey('settings-spotify-advanced')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-spotify-client-id')), findsNothing);
    expect(find.byKey(const ValueKey('settings-apple-open-web')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-apple-open-cider')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-spotify-get-app')), findsOneWidget);
    expect(find.text('Search ready · External player'), findsOneWidget);
    expect(find.text('Links only · Not connected'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-apple-dev-token')), findsNothing);
    expect(find.byKey(const ValueKey('settings-mpris-bridge')), findsOneWidget);

    // Expand Spotify advanced setup
    await tester.tap(find.byKey(const ValueKey('settings-spotify-advanced')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-spotify-client-id')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-spotify-signin')), findsOneWidget);

    // Spotify Sign in button is disabled while Client ID is empty, then enabled when filled
    final spBtnEmpty = tester.widget<ButtonStyleButton>(
      find.byKey(const ValueKey('settings-spotify-signin')),
    );
    expect(spBtnEmpty.onPressed, isNull);
    await tester.enterText(
      find.byKey(const ValueKey('settings-spotify-client-id')),
      'my-client-id',
    );
    await tester.pumpAndSettle();
    final spBtnFilled = tester.widget<ButtonStyleButton>(
      find.byKey(const ValueKey('settings-spotify-signin')),
    );
    expect(spBtnFilled.onPressed, isNotNull);

    // Expand Advanced Apple Music tokens
    await tester.tap(find.byKey(const ValueKey('settings-apple-advanced')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-apple-dev-token')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-apple-user-token')), findsOneWidget);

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

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    final mpris = find.byKey(const ValueKey('settings-mpris-bridge'));
    await tester.ensureVisible(mpris);
    await tester.pumpAndSettle();
    await tester.tap(mpris);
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

    await tester.ensureVisible(find.byKey(const ValueKey('amazon-url-field')));
    await tester.enterText(
      find.byKey(const ValueKey('amazon-url-field')),
      'https://music.amazon.com/playlists/B08XYZ123',
    );
    await tester.enterText(
      find.byKey(const ValueKey('amazon-title-field')),
      'Focus Jazz',
    );
    await tester.ensureVisible(find.byKey(const ValueKey('amazon-add-button')));
    await tester.tap(find.byKey(const ValueKey('amazon-add-button')));
    await tester.pumpAndSettle();

    expect(model.streamingFavorites.length, 1);
    final added = model.streamingFavorites.first;
    expect(added.title, 'Focus Jazz');
    expect(added.provider, StreamingProvider.amazonMusic);

    // Open Schedule editor for this streaming item
    final schedBtn = find.byKey(ValueKey('streaming-sched-${added.id}'));
    await tester.scrollUntilVisible(
      schedBtn,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(schedBtn);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('schedule-streaming-selected')), findsOneWidget);
    await tester.ensureVisible(find.text('Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final savedEntries = model.scheduleBook.entries;
    expect(savedEntries.length, 1);
    expect(savedEntries.first.isStreaming, isTrue);
    expect(savedEntries.first.streamingUri, 'https://music.amazon.com/playlists/B08XYZ123');
    expect(savedEntries.first.streamingTitle, 'Focus Jazz');

    // Toggle favorite off
    final favBtn = find.byKey(ValueKey('streaming-fav-${added.id}'));
    await tester.scrollUntilVisible(
      favBtn,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(favBtn);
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
    final openedUrls = <String>[];
    final spFree = SpotifyClient(
      authStore: auth,
      http: (_, _, _, _) async => const StreamingHttpResponse(403, ''),
      openExternal: (u) async {
        openedUrls.add(u);
        return true;
      },
    );
    expect(
      await spFree.playUriWithOutcome('spotify:track:123'),
      StreamingPlayOutcome.openedExternal,
    );
    expect(openedUrls, ['https://open.spotify.com/track/123']);
    final spErr = SpotifyClient(
      authStore: auth,
      http: (_, _, _, _) async => const StreamingHttpResponse(500, ''),
      openExternal: (u) async => true,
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

  test('AppleMusicClient and SpotifyClient parse valid links and reject unsafe ones', () {
    final amSong = AppleMusicClient.parseItemFromUrl(
      'https://music.apple.com/de/album/the-dark-side-of-the-moon/1065973699?i=1065973706',
    );
    expect(amSong, isNotNull);
    expect(amSong!.provider, StreamingProvider.appleMusic);
    expect(amSong.kind, StreamingItemKind.track);
    expect(amSong.id, 'apple:track:1065973706');
    expect(amSong.title, contains('Dark Side'));

    final amPl = AppleMusicClient.parseItemFromUrl(
      'https://music.apple.com/us/playlist/chill-vibes/pl.u-abc123',
    );
    expect(amPl, isNotNull);
    expect(amPl!.kind, StreamingItemKind.playlist);
    expect(amPl.id, 'apple:playlist:pl.u-abc123');

    expect(AppleMusicClient.parseItemFromUrl('http://music.apple.com/us/song/foo/123'), isNull);
    expect(AppleMusicClient.parseItemFromUrl('https://evil.example/us/song/foo/123'), isNull);
    expect(AppleMusicClient.parseItemFromUrl('https://u:p@music.apple.com/us/song/foo/123'), isNull);
    expect(AppleMusicClient.parseItemFromUrl('https://music.apple.com:8443/us/song/foo/123'), isNull);
    expect(AppleMusicClient.parseItemFromUrl('https://music.apple.com/us/song/playlist/123'), isNotNull); // song named playlist with numeric id
    expect(AppleMusicClient.parseItemFromUrl('https://music.apple.com/us/song/foo/not-numeric'), isNull);
    expect(AppleMusicClient.parseItemFromUrl('https://music.apple.com/us/album/%FF/123'), isNull);
    expect(AppleMusicClient.parseItemFromUrl('https://music.apple.com/us/playlist/foo/not-a-pl-id'), isNull);

    final spTrack = SpotifyClient.parseItemFromUrl(
      'https://open.spotify.com/intl-de/track/4uLU6hMCjMI75M1A2tKUQC?si=xyz',
    );
    expect(spTrack, isNotNull);
    expect(spTrack!.provider, StreamingProvider.spotify);
    expect(spTrack.kind, StreamingItemKind.track);
    expect(spTrack.uri, 'spotify:track:4uLU6hMCjMI75M1A2tKUQC');

    final spUri = SpotifyClient.parseItemFromUrl(
      'spotify:playlist:37i9dQZF1DXcBWIGoYBM5M',
      title: 'Today Hits',
    );
    expect(spUri, isNotNull);
    expect(spUri!.title, 'Today Hits');
    expect(spUri.kind, StreamingItemKind.playlist);

    expect(SpotifyClient.parseItemFromUrl('http://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC'), isNull);
    expect(SpotifyClient.parseItemFromUrl('https://evil.example/track/4uLU6hMCjMI75M1A2tKUQC'), isNull);
    expect(SpotifyClient.parseItemFromUrl('https://u:p@open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC'), isNull);
    expect(SpotifyClient.parseItemFromUrl('https://open.spotify.com:8443/track/4uLU6hMCjMI75M1A2tKUQC'), isNull);
    expect(SpotifyClient.parseItemFromUrl('https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC/extra'), isNull);
    expect(SpotifyClient.parseItemFromUrl('spotify:track:short'), isNull);
  });

  test('SpotifyClient coalesces concurrent refresh, clears invalid_grant, and avoids inheriting old refresh token', () async {
    final authStore = StreamingAuthStore(p.join(tmp.path, 'sp_pkce_audit.json'));
    authStore.save(
      const StreamingAuthData(
        spotifyClientId: 'cid1',
        spotifyAccessToken: 'old-acc',
        spotifyRefreshToken: 'old-ref',
        spotifyExpiresAt: 1,
      ),
    );
    var refreshCalls = 0;
    var failInvalidGrant = false;
    final client = SpotifyClient(
      authStore: authStore,
      http: (method, uri, headers, body) async {
        if (body != null && body.contains('grant_type=refresh_token')) {
          refreshCalls++;
          await Future<void>.delayed(const Duration(milliseconds: 25));
          if (failInvalidGrant) {
            return StreamingHttpResponse(
              400,
              jsonEncode({'error': 'invalid_grant', 'error_description': 'Refresh token revoked'}),
            );
          }
          return StreamingHttpResponse(
            200,
            jsonEncode({'access_token': 'new-acc', 'expires_in': 3600}),
          );
        }
        if (body != null && body.contains('grant_type=authorization_code')) {
          // Response intentionally omits refresh_token -> must NOT inherit old-ref!
          return StreamingHttpResponse(
            200,
            jsonEncode({'access_token': 'fresh-acc', 'expires_in': 3600}),
          );
        }
        return const StreamingHttpResponse(403, '');
      },
    );

    // Concurrent refreshToken calls coalesce to 1 HTTP POST
    final results = await Future.wait([client.refreshToken(), client.refreshToken()]);
    expect(refreshCalls, 1);
    expect(results[0].spotifyAccessToken, 'new-acc');
    expect(results[1].spotifyRefreshToken, 'old-ref');

    // invalid_grant clears access/refresh tokens while preserving client_id
    failInvalidGrant = true;
    await expectLater(client.refreshToken(), throwsA(isA<SpotifyApiException>()));
    final afterRevoke = authStore.load();
    expect(afterRevoke.spotifyClientId, 'cid1');
    expect(afterRevoke.spotifyAccessToken, isEmpty);
    expect(afterRevoke.spotifyRefreshToken, isEmpty);

    // Fresh exchangeCode without refresh_token does not inherit previous account's token
    authStore.save(
      const StreamingAuthData(
        spotifyClientId: 'cid1',
        spotifyAccessToken: 'prev-acc',
        spotifyRefreshToken: 'prev-acct-ref',
        spotifyExpiresAt: 4102444800,
      ),
    );
    final exchanged = await client.exchangeCode(
      clientId: 'cid2',
      code: 'abc',
      redirectUri: SpotifyClient.preferredRedirectUri,
      codeVerifier: 'v' * 43,
    );
    expect(exchanged.spotifyAccessToken, 'fresh-acc');
    expect(exchanged.spotifyRefreshToken, isEmpty);

    // Disconnected addToQueue reports actionable message
    client.invalidatePendingAuth();
    authStore.clearSpotify();
    expect(await client.addToQueue('spotify:track:4uLU6hMCjMI75M1A2tKUQC'), isFalse);
    expect(client.lastQueueError, isNotNull);
  });

  testWidgets('Music tab supports zero-login Apple Music search & link paste and Spotify link paste', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    final base = _buildTestServices(tmp);
    final apple = AppleMusicClient(
      authStore: base.streamingAuth,
      http: (method, uri, headers, body) async {
        expect(uri.host, 'itunes.apple.com');
        return StreamingHttpResponse(
          200,
          jsonEncode({
            'results': [
              {
                'trackId': 555,
                'trackName': 'Time',
                'artistName': 'Pink Floyd',
                'trackViewUrl': 'https://music.apple.com/de/album/time/555',
                'trackTimeMillis': 413000,
              },
            ],
          }),
        );
      },
    );
    final services = RadioServices(
      paths: base.paths,
      settings: base.settings,
      favorites: base.favorites,
      lastStation: base.lastStation,
      playbackPublisher: base.playbackPublisher,
      client: base.client,
      player: base.player,
      streamingAuth: base.streamingAuth,
      spotify: base.spotify,
      appleMusic: apple,
      mediaBridge: base.mediaBridge,
      readLook: base.readLook,
      autoLoadCatalog: false,
    );
    final model = RadioModel(services);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StreamingView(model: model, onOpenMusicSettings: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Service Registration Status bar + single Spotify Connect button (no duplicate!)
    expect(find.byKey(const ValueKey('music-registration-status-bar')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-how-it-works-card')), findsOneWidget);
    expect(find.text('Spotify · Not connected'), findsOneWidget);
    expect(find.text('Apple Music · Search ready · External player'), findsOneWidget);
    expect(find.byKey(const ValueKey('spotify-connect-settings-btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('spotify-get-app-btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('apple-music-cider-btn')), findsOneWidget);
    expect(find.text('Connect Spotify'), findsNothing);
    expect(find.byKey(const ValueKey('apple-music-limit-dropdown')), findsOneWidget);

    // Zero-login Apple Music search works right away
    final amField = find.byKey(const ValueKey('apple-music-search-field'));
    await tester.ensureVisible(amField);
    await tester.enterText(amField, 'Pink Floyd Time');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('Time'), findsOneWidget);

    // Pasting an Apple Music link saves directly to Music Favorites
    await tester.enterText(
      amField,
      'https://music.apple.com/us/playlist/morning-coffee/pl.u-coffee123',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(model.streamingFavorites.any((i) => i.id == 'apple:playlist:pl.u-coffee123'), isTrue);

    // Rejected URL must NOT be sent to Apple catalog search
    await tester.enterText(amField, 'https://evil.example/song/foo/123');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid https://music.apple.com/... link.'), findsOneWidget);

    // Pasting a Spotify link works without signing in (with optional title)
    final spField = find.byKey(const ValueKey('spotify-link-field'));
    await tester.ensureVisible(spField);
    await tester.enterText(spField, 'https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC');
    await tester.enterText(
      find.byKey(const ValueKey('spotify-link-title-field')),
      'My Favorite Track',
    );
    await tester.tap(find.byKey(const ValueKey('spotify-link-add')));
    await tester.pumpAndSettle();
    expect(
      model.streamingFavorites.any(
        (i) => i.uri == 'spotify:track:4uLU6hMCjMI75M1A2tKUQC' && i.title == 'My Favorite Track',
      ),
      isTrue,
    );

    await tester.pumpWidget(const SizedBox());
    model.dispose();
  });

  test('detectProviderFromPlayer recognizes browser metadata and rejects spoofed hosts', () {
    expect(
      detectProviderFromPlayer('cider'),
      StreamingProvider.appleMusic,
    );
    expect(
      detectProviderFromPlayer(
        'chromium',
        artworkUrl: 'https://is1-ssl.mzstatic.com/image/thumb/Music/cover.jpg',
      ),
      StreamingProvider.appleMusic,
    );
    expect(
      detectProviderFromPlayer(
        'firefox',
        url: 'https://music.apple.com/de/album/test/12345',
      ),
      StreamingProvider.appleMusic,
    );
    expect(
      detectProviderFromPlayer(
        'chromium',
        artworkUrl: 'https://i.scdn.co/image/ab67616d0000b273',
      ),
      StreamingProvider.spotify,
    );
    expect(
      detectProviderFromPlayer(
        'firefox',
        url: 'https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC',
      ),
      StreamingProvider.spotify,
    );
    expect(
      detectProviderFromPlayer(
        'chromium',
        url: 'https://music.amazon.de/albums/B0012345',
      ),
      StreamingProvider.amazonMusic,
    );
    expect(
      detectProviderFromPlayer(
        'chromium',
        url: 'https://evil.example/music.apple.com/song/1',
        artworkUrl: 'https://evil.example/mzstatic.com/a.jpg',
      ),
      StreamingProvider.mpris,
    );
    expect(
      detectProviderFromPlayer(
        'chromium',
        url: 'javascript:alert(1)//music.apple.com',
      ),
      StreamingProvider.mpris,
    );
  });

  testWidgets('Music tab shows Apple Music active badge for browser MPRIS playback', (tester) async {
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final tmp = Directory.systemTemp.createTempSync('maprisma-browser-am-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final base = _buildTestServices(tmp);
    final bridge = _FakeMediaBridge(
      const ExternalMediaState(
        playerName: 'chromium.instance123',
        playerIdentity: 'chromium',
        provider: StreamingProvider.appleMusic,
        status: 'Playing',
        title: 'Time',
        artist: 'Pink Floyd',
        artworkUrl: 'https://is1-ssl.mzstatic.com/image/thumb/cover.jpg',
      ),
    );
    final services = RadioServices(
      paths: base.paths,
      settings: base.settings,
      favorites: base.favorites,
      lastStation: base.lastStation,
      playbackPublisher: base.playbackPublisher,
      client: base.client,
      player: base.player,
      streamingAuth: base.streamingAuth,
      spotify: base.spotify,
      appleMusic: base.appleMusic,
      mediaBridge: bridge,
      readLook: base.readLook,
      autoLoadCatalog: false,
    );
    final model = RadioModel(services);
    await model.refreshExternalMedia();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StreamingView(model: model, onOpenMusicSettings: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('music-status-apple-browser')), findsOneWidget);
    expect(find.text('Apple Music active'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    model.dispose();
  });

  testWidgets('Remote Playback Guide opens from Music tab, Settings, and Playlists', (tester) async {
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final tmp = Directory.systemTemp.createTempSync('maprisma-guide-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final services = _buildTestServices(tmp);
    final model = RadioModel(services);
    final created = model.createAudioPlaylist('Roadtrip');
    expect(created, isNotNull);
    final added = model.addStreamingItemToPlaylist(
      created!.id,
      const StreamingItem(
        id: 'apple:track:123',
        provider: StreamingProvider.appleMusic,
        kind: StreamingItemKind.track,
        title: 'Time',
        subtitle: 'Pink Floyd',
        uri: 'https://music.apple.com/us/song/123',
      ),
    );
    expect(added, isTrue);

    // 1. Music tab entry point
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StreamingView(model: model, onOpenMusicSettings: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-open-guide-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('remote-playback-guide-dialog')), findsOneWidget);
    expect(find.text('4 Quick Steps to Play Playlist Titles'), findsOneWidget);
    expect(find.text('Using Your Web Browser (Free)'), findsOneWidget);
    expect(find.text('Apple Music Player Apps'), findsOneWidget);
    expect(find.text('Spotify App & Account Integration'), findsOneWidget);
    expect(find.text('Podcasts: Apple vs. Spotify'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('remote-guide-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('remote-playback-guide-dialog')), findsNothing);

    // 2. Settings › Music Services entry point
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
    await tester.tap(find.byKey(const ValueKey('settings-music-guide-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('remote-playback-guide-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('remote-guide-close')));
    await tester.pumpAndSettle();

    // 3. PlaylistsPanel entry point (when playlist has streaming item)
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PlaylistsPanel(model: model)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Roadtrip'));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('playlist-remote-hint-${created.id}')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('playlist-open-guide-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('remote-playback-guide-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('remote-guide-close')));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox());
    model.dispose();
  });
}
