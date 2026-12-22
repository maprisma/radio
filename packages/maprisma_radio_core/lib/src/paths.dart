import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

/// Standard XDG directories and runtime files for Maprisma Radio.
class RadioPaths {
  RadioPaths({
    String? configDir,
    String? cacheDir,
    String? runtimeDir,
    Map<String, String>? env,
  }) : _env = env ?? Platform.environment,
       _configOverride = configDir,
       _cacheOverride = cacheDir,
       _runtimeOverride = runtimeDir;

  final Map<String, String> _env;
  final String? _configOverride;
  final String? _cacheOverride;
  final String? _runtimeOverride;

  String get configDir =>
      _configOverride ?? p.join(xdgConfigHome(_env), 'maprisma-radio');

  String get cacheDir =>
      _cacheOverride ?? p.join(xdgCacheHome(_env), 'maprisma-radio');

  String get runtimeDir {
    if (_runtimeOverride != null) return _runtimeOverride;
    final xdg = _env['XDG_RUNTIME_DIR'];
    if (xdg != null && xdg.startsWith('/')) {
      return p.join(xdg, 'maprisma-radio');
    }
    // no XDG_RUNTIME_DIR: an unpredictable private 0700 folder made by mkdtemp (never a
    // guessable /tmp name another account could create first)
    return _fallbackRuntime ??= createPrivateTempDirectory(prefix: 'maprisma-radio-').path;
  }

  static String? _fallbackRuntime;

  String get settingsFile => p.join(configDir, 'settings.json');
  String get favoritesFile => p.join(configDir, 'favorites.json');
  String get historyFile => p.join(configDir, 'history.json');
  String get songsFile => p.join(configDir, 'songs.json');
  String get topicQueueFile => p.join(configDir, 'topic_queue.json');
  String get playlistsFile => p.join(configDir, 'playlists.json');
  String get podcastsFile => p.join(configDir, 'podcasts.json');
  String get youtubeChannelsFile => p.join(configDir, 'youtube_channels.json');
  String get knowledgePoolsFile => p.join(configDir, 'knowledge_pools.json');
  String get lastStationFile => p.join(configDir, 'last_station.json');
  String get schedulesFile => p.join(configDir, 'schedules.json');
  String get streamingFavoritesFile => p.join(configDir, 'streaming_favorites.json');
  String get streamingAuthFile => p.join(configDir, 'streaming_auth.json');

  /// Signed per-continent guide lists and their `state.json` (SPEC §10.1).
  String get guidesDir => p.join(configDir, 'guides');
  String get stationsCacheFile => p.join(cacheDir, 'stations_cache.json');
  String get topicCacheFile => p.join(cacheDir, 'topic_cache.json');
  String get programmeCacheFile => p.join(cacheDir, 'programme_cache.json');
  String get tilesCacheDir => p.join(cacheDir, 'tiles');
  String get playbackStateFile => p.join(runtimeDir, 'playback.json');
  String get mpvSocketPath => p.join(runtimeDir, 'mpv-$pid.sock');
}
