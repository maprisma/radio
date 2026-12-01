import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'settings_store.dart';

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
    RadioAskRunner? askAi,
    this.autoLoadCatalog = true,
  }) : history = history ?? HistoryStore(paths.historyFile),
       songLog = songLog ?? SongLogStore(paths.songsFile),
       topicSearch =
           topicSearch ??
           TopicSearchAggregator(cacheFilePath: paths.topicCacheFile),
       topicQueue = topicQueue ?? TopicQueueStore(paths.topicQueueFile),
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
           );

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
  final RadioAskRunner askAi;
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
    return RadioServices(
      paths: paths,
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
