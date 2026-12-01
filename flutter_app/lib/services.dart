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
    MapTileCache? tileCache,
    this.autoLoadCatalog = true,
  }) : tileCache =
           tileCache ??
           MapTileCache(
             cacheDir: paths.tilesCacheDir,
             allowNetwork: autoLoadCatalog,
           );

  final RadioPaths paths;
  final SettingsStore settings;
  final FavoritesStore favorites;
  final LastStationStore lastStation;
  final PlaybackStatePublisher playbackPublisher;
  final RadioBrowserClient client;
  final RadioPlayer player;
  final MapTileCache tileCache;
  final Future<Map<String, dynamic>> Function() readLook;
  final bool autoLoadCatalog;

  factory RadioServices.start() {
    final paths = RadioPaths();
    final settings = SettingsStore(paths.settingsFile);
    final saved = settings.read();
    final initialVol = (saved['volume'] as num?)?.toDouble() ?? 80.0;
    return RadioServices(
      paths: paths,
      settings: settings,
      favorites: FavoritesStore(paths.favoritesFile),
      lastStation: LastStationStore(paths.lastStationFile),
      playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
      client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
      player: MpvRadioPlayer(
        socketPath: paths.mpvSocketPath,
        initialVolume: initialVol,
      ),
      readLook: () => readDesktopLook(
        desktop: detectDesktop(Platform.environment, 'MAPRISMA_RADIO_DESKTOP'),
      ),
    );
  }
}
