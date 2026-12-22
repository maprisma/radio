import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'settings_store.dart';
import 'streaming/apple_music_client.dart';
import 'streaming/media_bridge.dart';
import 'streaming/spotify_client.dart';

/// Dependency container for Maprisma Radio (enables clean headless widget tests).
class RadioServices {
  RadioServices({
    required this.paths,
    required this.settings,
    required this.favorites,
    required this.lastStation,
    required this.playbackPublisher,
    required this.client,
    required this.player,
    required this.readLook,
    HistoryStore? history,
    SongLogStore? songLog,
    MapTileCache? tileCache,
    TopicSearchAggregator? topicSearch,
    TopicQueueStore? topicQueue,
    AudioPlaylistStore? playlists,
    PodcastClient? podcasts,
    PodcastStore? podcastStore,
    YouTubeClient? youtube,
    YouTubeChannelStore? youtubeStore,
    KnowledgePoolStore? knowledgePools,
    LiveTranslator? liveTranslator,
    RadioAskRunner? askAi,
    ScheduleStore? schedules,
    ProgrammeService? programmes,
    GuideStore? guides,
    StreamingFavoritesStore? streamingFavorites,
    StreamingAuthStore? streamingAuth,
    SpotifyClient? spotify,
    AppleMusicClient? appleMusic,
    UniversalMediaBridge? mediaBridge,
    Future<List<RadioStation>> Function(String countryCode, int limit)? fetchCountryStations,
    this.scheduleTimer,
    this.notifier = const SilentNotifier(),
    this.scheduleRetryDelay = const Duration(seconds: 5),
    this.scheduleStartTimeout = const Duration(seconds: 25),
    this.autoLoadCatalog = true,
  }) : schedules = schedules ?? ScheduleStore(paths.schedulesFile),
       // ignore: prefer_initializing_formals (a named parameter cannot be private)
       _programmes = programmes,
       guides =
           guides ??
           GuideStore(
             paths.guidesDir,
             clientFor: autoLoadCatalog
                 ? null
                 : (_) => const OfflineProgrammeHttpClient(),
           ),
       fetchCountryStations =
           fetchCountryStations ??
           (autoLoadCatalog
               ? ((cc, limit) => client.fetchCountryStations(cc, limit: limit))
               : ((cc, limit) async =>
                     throw const SocketException('offline (tests)'))),
       history = history ?? HistoryStore(paths.historyFile),
       songLog = songLog ?? SongLogStore(paths.songsFile),
       topicSearch =
           topicSearch ??
           TopicSearchAggregator(cacheFilePath: paths.topicCacheFile),
       topicQueue = topicQueue ?? TopicQueueStore(paths.topicQueueFile),
       playlists = playlists ?? AudioPlaylistStore(paths.playlistsFile),
       podcasts = podcasts ?? PodcastClient(),
       podcastStore = podcastStore ?? PodcastStore(paths.podcastsFile),
       youtube = youtube ?? YouTubeClient(),
       youtubeStore =
           youtubeStore ?? YouTubeChannelStore(paths.youtubeChannelsFile),
       knowledgePools =
           knowledgePools ?? KnowledgePoolStore(paths.knowledgePoolsFile),
       liveTranslator = liveTranslator ?? LiveTranslator(),
       askAi =
           askAi ??
           (autoLoadCatalog
               ? SystemRadioAskRunner()
               : FakeRadioAskRunner(helpers: const [])),
       tileCache =
           tileCache ??
           MapTileCache(
             cacheDir: paths.tilesCacheDir,
             allowNetwork: autoLoadCatalog,
           ),
       streamingFavorites =
           streamingFavorites ??
           StreamingFavoritesStore(paths.streamingFavoritesFile),
       streamingAuth =
           streamingAuth ?? StreamingAuthStore(paths.streamingAuthFile) {
    this.spotify =
        spotify ??
        SpotifyClient(
          authStore: this.streamingAuth,
          offline: !autoLoadCatalog,
        );
    this.appleMusic =
        appleMusic ??
        AppleMusicClient(
          authStore: this.streamingAuth,
          offline: !autoLoadCatalog,
        );
    this.mediaBridge =
        mediaBridge ?? UniversalMediaBridge(disabled: !autoLoadCatalog);
  }

  final RadioPaths paths;
  final SettingsStore settings;
  final FavoritesStore favorites;
  final HistoryStore history;
  final SongLogStore songLog;
  final LastStationStore lastStation;
  final PlaybackStatePublisher playbackPublisher;
  final RadioBrowserClient client;
  final RadioPlayer player;
  final MapTileCache tileCache;
  final TopicSearchAggregator topicSearch;
  final TopicQueueStore topicQueue;
  final AudioPlaylistStore playlists;
  final PodcastClient podcasts;
  final PodcastStore podcastStore;
  final YouTubeClient youtube;
  final YouTubeChannelStore youtubeStore;
  final KnowledgePoolStore knowledgePools;
  final LiveTranslator liveTranslator;
  final RadioAskRunner askAi;
  final StreamingFavoritesStore streamingFavorites;
  final StreamingAuthStore streamingAuth;
  late final SpotifyClient spotify;
  late final AppleMusicClient appleMusic;
  late final UniversalMediaBridge mediaBridge;

  /// Scheduled starts (`schedules.json`).
  final ScheduleStore schedules;

  ProgrammeService? _programmes;

  /// Programme guides (registry, providers, `programme_cache.json`), in the schedule's
  /// zone and clock. Headless tests ([autoLoadCatalog] false) never reach the network.
  ProgrammeService get programmes => _programmes ??= ProgrammeService(
    cache: ProgrammeCache(paths.programmeCacheFile, clock: schedules.clock),
    http: autoLoadCatalog
        ? const DefaultProgrammeHttpClient()
        : const OfflineProgrammeHttpClient(),
    zone: schedules.zone,
    clock: schedules.clock,
  );

  /// Signed per-continent guide lists in `guides/` (Settings › Programme guides & stations).
  final GuideStore guides;

  /// One country's stations from the station directory (continent refresh).
  final Future<List<RadioStation>> Function(String countryCode, int limit) fetchCountryStations;

  /// The systemd user timer that fires starts while the app is closed; null in tests and
  /// when this is not an installed `maprisma-radio` binary (never points into a dev tree).
  final ScheduleTimerSync? scheduleTimer;

  /// Desktop notifications for scheduled starts while the window is hidden.
  final DesktopNotifier notifier;

  /// Pause between stream start attempts of a scheduled start (3 attempts).
  final Duration scheduleRetryDelay;

  /// How long one scheduled stream start may take before it counts as started.
  final Duration scheduleStartTimeout;
  final Future<Map<String, dynamic>> Function() readLook;
  final bool autoLoadCatalog;

  factory RadioServices.start() {
    final paths = RadioPaths();
    final settings = SettingsStore(paths.settingsFile);
    final saved = settings.read();
    final initialVol = (saved['volume'] as num?)?.toDouble() ?? 80.0;
    final initialMuted = saved['muted'] == true;
    final player = MpvRadioPlayer(
      socketPath: paths.mpvSocketPath,
      initialVolume: initialVol,
    );
    if (initialMuted) {
      player.setMuted(true);
    }
    final exe = installedRadioExecutable();
    return RadioServices(
      paths: paths,
      scheduleTimer: exe == null
          ? null
          : ScheduleTimerSync(
              unitDir: ScheduleTimerSync.defaultUnitDir(),
              executable: exe,
            ),
      notifier: const NotifySendNotifier(),
      settings: settings,
      favorites: FavoritesStore(paths.favoritesFile),
      history: HistoryStore(paths.historyFile),
      lastStation: LastStationStore(paths.lastStationFile),
      playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
      client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
      player: player,
      readLook: () => readDesktopLook(
        desktop: detectDesktop(Platform.environment, 'MAPRISMA_RADIO_DESKTOP'),
      ),
    );
  }
}
