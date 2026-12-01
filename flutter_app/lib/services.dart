import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'settings_store.dart';

/// Dependency container for Maprisma Radio (enables clean headless widget tests).
class RadioServices {
  RadioServices({
    required this.paths,
    required this.settings,
    required this.favorites,
    required this.client,
    required this.player,
    required this.readLook,
    this.autoLoadCatalog = true,
  });

  final RadioPaths paths;
  final SettingsStore settings;
  final FavoritesStore favorites;
  final RadioBrowserClient client;
  final RadioPlayer player;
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
