import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'services.dart';

enum CatalogSource { seed, cache, live }

/// Central reactive controller for Maprisma Radio.
///
/// Coordinates the station catalog, unified category/search filtering (globe + drawer),
/// remote search augmentation, manageable searchable favorites, last-station persistence,
/// live runtime playback publishing (for the bar icon), and mpv playback.
class RadioModel extends ChangeNotifier {
  RadioModel(this.services) {
    _favorites = services.favorites..load();
    _history = services.history..load();
    _allStations = buildSeedStations();
    _applyFilter();

    final last = services.lastStation.load();
    if (last != null) {
      services.player.setSelectedStation(last);
    }
    _playback = services.player.snapshot;
    services.playbackPublisher.publish(_playback);

    _playerSub = services.player.states.listen((snap) {
      final prevUuid = _playback.station?.uuid;
      _playback = snap;
      final st = snap.station;
      if (st != null) {
        if (st.uuid != prevUuid) {
          services.lastStation.save(st);
        }
        if (snap.status == PlaybackStatus.error) {
          _failedUuids.add(st.uuid);
        } else if (snap.status == PlaybackStatus.playing) {
          _failedUuids.remove(st.uuid);
          if (snap.streamTitle.isNotEmpty) {
            _history.updateTrack(st.uuid, snap.streamTitle);
          }
        }
      }
      services.playbackPublisher.publish(snap);
      notifyListeners();
    });

    if (services.autoLoadCatalog) {
      unawaited(initializeCatalog());
    }
  }

  final RadioServices services;
  late final FavoritesStore _favorites;
  late final HistoryStore _history;
  final Set<String> _failedUuids = {};
  StreamSubscription<PlaybackSnapshot>? _playerSub;
  Timer? _remoteSearchDebounce;
  Timer? _volumeSaveDebounce;

  List<RadioStation> _allStations = const [];
  List<RadioStation> _remoteExtra = const [];
  List<RadioStation> _filteredStations = const [];

  StationFilterState _filter = const StationFilterState();
  String _activeViewId = 'atlas';
  bool _continentOnly = true;
  String _favoritesQuery = '';
  GlobeCluster? _selectedCluster;

  PlaybackSnapshot _playback = const PlaybackSnapshot();
  CatalogSource _catalogSource = CatalogSource.seed;
  bool _loadingCatalog = false;
  bool _remoteSearching = false;
  String? _catalogError;
  bool _disposed = false;

  // --- Read-only getters ---
  RadioPlayer get player => services.player;
  PlaybackSnapshot get playback => _playback;
  List<RadioStation> get allStations => _allStations;
  List<RadioStation> get filteredStations => _filteredStations;
  StationFilterState get filter => _filter;
  String get activeViewId => _activeViewId;
  ContinentView get activeView => viewTabFromId(_activeViewId);
  bool get continentOnly => _continentOnly;
  String get favoritesQuery => _favoritesQuery;
  GlobeCluster? get selectedCluster => _selectedCluster;
  CatalogSource get catalogSource => _catalogSource;
  bool get loadingCatalog => _loadingCatalog;
  bool get remoteSearching => _remoteSearching;
  String? get catalogError => _catalogError;

  List<RadioStation> get favorites => _favorites.items;
  List<RadioStation> get filteredFavorites =>
      _favorites.search(_favoritesQuery);
  List<HistoryEntry> get history => _history.items;
  bool isFavorite(String uuid) => _favorites.contains(uuid);

  /// Stations currently displayed in the right-hand drawer.
  List<RadioStation> get drawerStations =>
      _selectedCluster?.stations ?? _filteredStations;

  Future<void> initializeCatalog() async {
    final (cached, isFresh) = services.client.loadCache();
    if (cached.isNotEmpty) {
      _mergeCatalog(cached, CatalogSource.cache);
    }
    if (!isFresh || cached.isEmpty) {
      await refreshCatalog();
    }
  }

  Future<void> refreshCatalog() async {
    if (_loadingCatalog || _disposed) return;
    _loadingCatalog = true;
    _catalogError = null;
    notifyListeners();
    try {
      final live = await services.client.fetchWorldCatalog();
      if (_disposed) return;
      if (live.isNotEmpty) {
        _mergeCatalog(live, CatalogSource.live);
      }
    } on Object catch (e) {
      if (!_disposed) {
        _catalogError = '$e';
      }
    } finally {
      if (!_disposed) {
        _loadingCatalog = false;
        notifyListeners();
      }
    }
  }

  void _mergeCatalog(List<RadioStation> incoming, CatalogSource source) {
    final byUuid = <String, RadioStation>{};
    for (final s in incoming) {
      byUuid[s.uuid] = s;
    }
    final urls = {for (final s in incoming) s.streamUrl};
    for (final seed in buildSeedStations()) {
      if (!urls.contains(seed.streamUrl)) {
        byUuid.putIfAbsent(seed.uuid, () => seed);
      }
    }
    _allStations = byUuid.values.toList()
      ..sort((a, b) => b.votes.compareTo(a.votes));
    _catalogSource = source;
    _selectedCluster = null;
    _applyFilter();
    notifyListeners();
  }

  void setCategory(RadioCategory category) {
    if (_filter.category == category) return;
    _filter = _filter.copyWith(category: category);
    _selectedCluster = null;
    _applyFilter();
    notifyListeners();
  }

  void setActiveView(String viewId) {
    final view = viewTabFromId(viewId);
    _activeViewId = view.id;
    _selectedCluster = null;
    _syncContinentFilter();
    _applyFilter();
    notifyListeners();
  }

  void setContinentOnly(bool only) {
    if (_continentOnly == only) return;
    _continentOnly = only;
    _selectedCluster = null;
    _syncContinentFilter();
    _applyFilter();
    notifyListeners();
  }

  void _syncContinentFilter() {
    if (_continentOnly && continentViewIds.contains(_activeViewId)) {
      _filter = _filter.copyWith(continentId: _activeViewId);
    } else {
      _filter = _filter.copyWith(clearContinent: true);
    }
  }

  void setSearchQuery(String query, {bool triggerRemote = true}) {
    if (_filter.query == query) return;
    _filter = _filter.copyWith(query: query);
    _selectedCluster = null;
    _remoteExtra = const [];
    _applyFilter();
    notifyListeners();

    _remoteSearchDebounce?.cancel();
    final trimmed = query.trim();
    if (triggerRemote && services.autoLoadCatalog && trimmed.length >= 3) {
      _remoteSearchDebounce = Timer(
        const Duration(milliseconds: 450),
        () => unawaited(_runRemoteSearch(trimmed)),
      );
    }
  }

  Future<void> submitSearch() async {
    _remoteSearchDebounce?.cancel();
    final trimmed = _filter.query.trim();
    if (trimmed.length >= 2 && services.autoLoadCatalog) {
      await _runRemoteSearch(trimmed);
    }
  }

  Future<void> _runRemoteSearch(String query) async {
    if (_disposed) return;
    _remoteSearching = true;
    notifyListeners();
    try {
      final tag = _filter.category == RadioCategory.all
          ? null
          : _filter.category.id;
      final remote = await services.client.searchRemote(query, tag: tag);
      if (_disposed || _filter.query.trim() != query) return;
      _remoteExtra = remote;
      _applyFilter();
    } on Object {
      // Local search results remain visible even if offline.
    } finally {
      if (!_disposed) {
        _remoteSearching = false;
        notifyListeners();
      }
    }
  }

  void clearFilters() {
    _remoteSearchDebounce?.cancel();
    _filter = const StationFilterState();
    _syncContinentFilter();
    _remoteExtra = const [];
    _selectedCluster = null;
    _applyFilter();
    notifyListeners();
  }

  void selectCluster(GlobeCluster? cluster) {
    _selectedCluster = cluster;
    notifyListeners();
  }

  void _applyFilter() {
    final local = filterStations(_allStations, _filter);
    if (_remoteExtra.isEmpty) {
      _filteredStations = local;
      return;
    }
    final seen = <String>{for (final s in local) s.uuid};
    final merged = List<RadioStation>.from(local);
    for (final s in filterStations(_remoteExtra, _filter)) {
      if (seen.add(s.uuid)) merged.add(s);
    }
    _filteredStations = merged;
  }

  // --- Favorites management ---
  void setFavoritesQuery(String query) {
    if (_favoritesQuery == query) return;
    _favoritesQuery = query;
    notifyListeners();
  }

  bool toggleFavorite(RadioStation station) {
    final added = _favorites.toggle(station);
    notifyListeners();
    return added;
  }

  (int index, RadioStation station)? removeFavorite(String uuid) {
    final removed = _favorites.remove(uuid);
    if (removed != null) notifyListeners();
    return removed;
  }

  void restoreFavorite(int index, RadioStation station) {
    _favorites.restoreAt(index, station);
    notifyListeners();
  }

  void reorderFavorites(int oldIndex, int newIndex) {
    _favorites.reorder(oldIndex, newIndex);
    notifyListeners();
  }

  void renameFavorite(String uuid, String? customName) {
    if (_favorites.rename(uuid, customName)) {
      _history.renameStation(uuid, customName);
      final updated = _favorites.byUuid(uuid);
      if (updated != null && _playback.station?.uuid == uuid) {
        services.lastStation.save(updated);
        services.player.updateStationLabel(uuid, customName);
      }
      notifyListeners();
    }
  }

  void clearHistory() {
    _history.clear();
    notifyListeners();
  }

  // --- Playback controls ---
  Future<void> playStation(RadioStation station) async {
    services.lastStation.save(station);
    _history.record(station);
    notifyListeners();
    unawaited(services.client.reportClick(station.uuid));
    await services.player.play(station);
  }

  Future<void> retryActiveStation() async {
    final st = _playback.station;
    if (st == null) return;
    _failedUuids.remove(st.uuid);
    await playStation(st);
  }

  /// Context-aware Previous (-1) / Next (+1) station surfing.
  Future<RadioStation?> stepStation(int delta) async {
    final active = _playback.station;
    final favs = _favorites.items;
    final List<RadioStation> pool;
    if (_selectedCluster != null && _selectedCluster!.stations.isNotEmpty) {
      pool = _selectedCluster!.stations;
    } else if (active != null &&
        favs.length > 1 &&
        favs.any((f) => f.uuid == active.uuid)) {
      pool = favs;
    } else {
      pool = _filteredStations.isNotEmpty ? _filteredStations : _allStations;
    }
    if (pool.isEmpty) return null;
    final RadioStation pick;
    if (active == null) {
      pick = pool.first;
    } else {
      final idx = pool.indexWhere((s) => s.uuid == active.uuid);
      pick = idx < 0
          ? pool.first
          : pool[(idx + delta % pool.length + pool.length) % pool.length];
    }
    await playStation(pick);
    return pick;
  }

  Future<void> pausePlayback() => services.player.pause();

  Future<void> resumePlayback() async {
    final st = _playback.station ?? services.lastStation.load();
    if (st == null) return;
    await playStation(st);
  }

  Future<void> stopPlayback() => services.player.stop();

  /// Space bar / main transport button: toggles Play and Pause cleanly.
  Future<void> togglePlayPause() async {
    if (_playback.isActive) {
      await pausePlayback();
    } else if (_playback.station != null) {
      await resumePlayback();
    } else if (_filteredStations.isNotEmpty) {
      await playStation(_filteredStations.first);
    }
  }

  /// Handles `--control play|pause|stop` sent silently from the bar icon menu.
  Future<void> handleControlCommand(String command) async {
    switch (command.trim().toLowerCase()) {
      case 'play':
        if (!_playback.isActive) {
          await resumePlayback();
        }
      case 'pause':
        if (_playback.isActive) {
          await pausePlayback();
        }
      case 'stop':
        await stopPlayback();
    }
  }

  Future<RadioStation?> playRandom() async {
    final pool = _filteredStations.where((s) => s.hasValidGeo).toList();
    final source = pool.isNotEmpty ? pool : _filteredStations;
    if (source.isEmpty) return null;
    final activeUuid = _playback.station?.uuid;
    var candidates = source
        .where((s) => s.uuid != activeUuid && !_failedUuids.contains(s.uuid))
        .toList();
    if (candidates.isEmpty) {
      candidates = source.where((s) => s.uuid != activeUuid).toList();
    }
    if (candidates.isEmpty) candidates = source;
    final pick = candidates[Random().nextInt(candidates.length)];
    await playStation(pick);
    return pick;
  }

  Future<RadioStation?> playFavoriteBySlot(int zeroBasedIndex) async {
    final items = _favorites.items;
    if (zeroBasedIndex < 0 || zeroBasedIndex >= items.length) return null;
    final st = items[zeroBasedIndex];
    await playStation(st);
    return st;
  }

  Future<void> setVolume(double volume) async {
    await services.player.setVolume(volume);
    _volumeSaveDebounce?.cancel();
    _volumeSaveDebounce = Timer(const Duration(milliseconds: 300), () {
      try {
        services.settings.set('volume', volume.round());
      } on Object {
        // Ignore settings write failure during rapid drag.
      }
    });
  }

  Future<void> toggleMute() async {
    final next = !_playback.muted;
    await services.player.setMuted(next);
    try {
      services.settings.set('muted', next);
    } on Object {
      // Ignore settings write failure.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _remoteSearchDebounce?.cancel();
    _volumeSaveDebounce?.cancel();
    services.playbackPublisher.clear();
    services.tileCache.dispose();
    unawaited(_playerSub?.cancel());
    unawaited(services.player.dispose());
    super.dispose();
  }
}
