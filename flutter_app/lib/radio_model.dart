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
    _songLog = services.songLog..load();
    _topicQueue = services.topicQueue..load();
    _allStations = buildSeedStations();
    _applyFilter();

    final last = services.lastStation.load();
    if (last != null) {
      services.player.setSelectedStation(last);
    }
    _playback = services.player.snapshot;
    services.playbackPublisher.publish(_playback);

    _playerSub = services.player.states.listen((snap) {
      final prev = _playback;
      final prevUuid = prev.station?.uuid;
      _playback = snap;
      final st = snap.station;
      if (st != null) {
        if (!snap.isOnDemand && st.uuid != prevUuid) {
          services.lastStation.save(st);
        }
        if (snap.status == PlaybackStatus.error) {
          if (!snap.isOnDemand) {
            _failedUuids.add(st.uuid);
            if (_scanTimer != null) _scanSecondsLeft = 1;
          }
        } else if (snap.status == PlaybackStatus.playing && !snap.isOnDemand) {
          _failedUuids.remove(st.uuid);
          if (snap.streamTitle.isNotEmpty) {
            _history.updateTrack(st.uuid, snap.streamTitle);
            _songLog.record(st, snap.streamTitle);
          }
        }
      }
      final metaChanged =
          prev.status != snap.status ||
          prevUuid != st?.uuid ||
          prev.station?.displayName != st?.displayName ||
          prev.streamTitle != snap.streamTitle ||
          prev.isOnDemand != snap.isOnDemand ||
          prev.volume != snap.volume ||
          prev.muted != snap.muted ||
          prev.errorMessage != snap.errorMessage ||
          prev.liveCodec != snap.liveCodec ||
          prev.liveBitrate != snap.liveBitrate ||
          prev.durationSec != snap.durationSec ||
          prev.contribution?.id != snap.contribution?.id;
      if (metaChanged) {
        services.playbackPublisher.publish(snap);
      }
      notifyListeners();
    });

    _eofSub = services.player.onDemandEnded.listen((ended) {
      if (_disposed) return;
      final next = _topicQueue.nextAfter(ended.id);
      if (next != null) {
        unawaited(playContribution(next));
      }
    });

    if (services.autoLoadCatalog) {
      unawaited(initializeCatalog());
    }
    unawaited(refreshAiHelpers());
  }

  final RadioServices services;
  late final FavoritesStore _favorites;
  late final HistoryStore _history;
  late final SongLogStore _songLog;
  late final TopicQueueStore _topicQueue;
  final Set<String> _failedUuids = {};
  StreamSubscription<PlaybackSnapshot>? _playerSub;
  StreamSubscription<AudioContribution>? _eofSub;
  Timer? _remoteSearchDebounce;
  Timer? _topicSearchDebounce;
  Timer? _volumeSaveDebounce;
  Timer? _sleepTimer;
  int _sleepSecondsLeft = 0;
  double? _sleepPreFadeVolume;
  Timer? _scanTimer;
  int _scanSecondsLeft = 0;
  void Function(RadioStation station)? onAutoStepStation;

  // --- Topic Search state ---
  String _topicQuery = '';
  String _topicLanguage = '';
  String _topicBroadcaster = '';
  TopicSortMode _topicSortMode = TopicSortMode.relevance;
  List<AudioContribution> _topicResults = const [];
  List<TopicProviderError> _topicErrors = const [];
  bool _topicLoading = false;
  bool _topicFromCache = false;
  bool _topicSearched = false;
  int _topicSearchSeq = 0;

  // --- Ask AI state ---
  List<RadioAiHelper> _aiHelpers = const [];
  bool _aiHelpersLoaded = false;
  bool _aiHelpersLoading = false;
  String _sharedAiHelper = '';
  RadioAiCategory _aiCategory = RadioAiCategory.topics;
  String _aiDraft = '';
  bool _aiBusy = false;
  RadioAiAnswer? _aiAnswer;
  String? _aiQuestion;
  String? _aiError;
  bool _tokenHintDismissed = false;
  int _aiAskSeq = 0;

  List<RadioStation> _allStations = const [];
  List<RadioStation> _remoteExtra = const [];
  List<RadioStation> _filteredStations = const [];

  StationFilterState _filter = const StationFilterState();
  StationSortMode _sortMode = StationSortMode.popular;
  double? _sortCenterLat;
  double? _sortCenterLon;
  String _activeViewId = 'atlas';
  bool _continentOnly = true;
  String _favoritesQuery = '';
  String _favoritesGroup = '';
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
  StationSortMode get sortMode => _sortMode;
  String get activeViewId => _activeViewId;
  ContinentView get activeView => viewTabFromId(_activeViewId);
  bool get continentOnly => _continentOnly;
  String get favoritesQuery => _favoritesQuery;
  String get favoritesGroup => _favoritesGroup;
  GlobeCluster? get selectedCluster => _selectedCluster;
  CatalogSource get catalogSource => _catalogSource;
  bool get loadingCatalog => _loadingCatalog;
  bool get remoteSearching => _remoteSearching;
  String? get catalogError => _catalogError;
  int get sleepSecondsLeft => _sleepSecondsLeft;
  bool get scanActive => _scanTimer != null;
  int get scanSecondsLeft => _scanSecondsLeft;

  List<RadioStation> get favorites => _favorites.items;
  List<String> get favoriteGroups => _favorites.groups;
  List<RadioStation> get filteredFavorites {
    final base = _favorites.search(_favoritesQuery);
    if (_favoritesGroup.isEmpty) return base;
    return [for (final s in base) if (s.group == _favoritesGroup) s];
  }

  List<HistoryEntry> get history => _history.items;
  List<SongLogEntry> get songLog => _songLog.items;
  bool isFavorite(String uuid) => _favorites.contains(uuid);

  // --- Topic Search & Queue getters ---
  String get topicQuery => _topicQuery;
  String get topicLanguage => _topicLanguage;
  String get topicBroadcaster => _topicBroadcaster;
  TopicSortMode get topicSortMode => _topicSortMode;
  List<AudioContribution> get topicResults => _topicResults;
  List<TopicProviderError> get topicErrors => _topicErrors;
  bool get topicLoading => _topicLoading;
  bool get topicFromCache => _topicFromCache;
  bool get topicSearched => _topicSearched;
  List<AudioContribution> get topicQueue => _topicQueue.items;
  bool isInTopicQueue(String id) => _topicQueue.contains(id);

  // --- Ask AI getters ---
  List<RadioAiHelper> get aiHelpers => _aiHelpers;
  List<RadioAiHelper> get readyAiHelpers => readyRadioHelpers(_aiHelpers);
  bool get aiHelpersLoaded => _aiHelpersLoaded;
  bool get aiHelpersLoading => _aiHelpersLoading;
  String get sharedAiHelper => _sharedAiHelper;
  RadioAiCategory get aiCategory => _aiCategory;
  String get aiDraft => _aiDraft;
  bool get aiBusy => _aiBusy;
  RadioAiAnswer? get aiAnswer => _aiAnswer;
  String? get aiQuestion => _aiQuestion;
  String? get aiError => _aiError;
  bool get tokenHintDismissed => _tokenHintDismissed;

  void setAiCategory(RadioAiCategory category) {
    if (_aiCategory == category) return;
    _aiCategory = category;
    notifyListeners();
  }

  void setAiDraft(String draft) {
    if (_aiDraft == draft) return;
    _aiDraft = draft;
  }

  bool effectiveAiEnabled(Map<String, dynamic> settings) =>
      aiEffective(settings['ai_enabled'], readyAiHelpers);

  ContinentView effectiveActiveView(Map<String, dynamic> settings) {
    final view = activeView;
    if (view.isAskAi && !effectiveAiEnabled(settings)) {
      return viewTabFromId('atlas');
    }
    return view;
  }

  RadioAiHelper? activeAiHelper(Map<String, dynamic> settings) =>
      resolveRadioAiHelper(
        appHelper: settings['ai_helper'],
        sharedHelper: _sharedAiHelper,
        helpers: _aiHelpers,
      );

  bool showAiTokenHint(Map<String, dynamic> settings) {
    if (_tokenHintDismissed || settings['ai_token_hint'] == false) return false;
    if (!effectiveAiEnabled(settings)) return false;
    final helper = activeAiHelper(settings);
    return helper != null && !helper.local;
  }

  void dismissTokenHint() {
    if (_tokenHintDismissed) return;
    _tokenHintDismissed = true;
    notifyListeners();
  }

  void resetTokenHintDismissed() {
    if (!_tokenHintDismissed) return;
    _tokenHintDismissed = false;
    notifyListeners();
  }

  Future<void> refreshAiHelpers() async {
    if (_disposed || _aiHelpersLoading) return;
    _aiHelpersLoading = true;
    notifyListeners();
    try {
      final shared = services.askAi.readSharedHelperChoice();
      final discovered = await services.askAi.discoverHelpers();
      if (_disposed) return;
      _sharedAiHelper = shared;
      _aiHelpers = discovered;
      _aiHelpersLoaded = true;
    } on Object {
      if (!_disposed) {
        _aiHelpersLoaded = true;
      }
    } finally {
      if (!_disposed) {
        _aiHelpersLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> askAi(
    RadioAiCategory category,
    String prompt, {
    String? language,
    Map<String, dynamic>? settings,
  }) async {
    if (_disposed || _aiBusy) return;
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return;

    final cfg = settings ?? services.settings.read();
    if (!effectiveAiEnabled(cfg)) {
      _aiError = tr('Ask AI is off. Turn it on in Settings › AI.');
      notifyListeners();
      return;
    }

    if (!_aiHelpersLoaded) {
      await refreshAiHelpers();
      if (_disposed) return;
    }

    final helper = activeAiHelper(cfg);
    if (helper == null) {
      _aiError = tr(
        'No AI helper is ready. Sign in to an AI agent or start a local LLM, then refresh in Settings › AI.',
      );
      notifyListeners();
      return;
    }

    final seq = ++_aiAskSeq;
    _aiBusy = true;
    _aiAnswer = null;
    _aiError = null;
    _aiQuestion = trimmed;
    notifyListeners();

    try {
      final answer = await services.askAi.ask(
        helperId: helper.id,
        helperName: helper.name,
        category: category,
        userPrompt: trimmed,
        languageCode: language ?? currentLanguage,
        playback: _playback,
        favorites: _favorites.items,
        recentHistory: _history.items,
        recentSongs: _songLog.items,
        topicQueue: _topicQueue.items,
      );
      if (_disposed || seq != _aiAskSeq) return;
      _aiAnswer = answer;
      _aiError = null;
    } on RadioAiError catch (e) {
      if (_disposed || seq != _aiAskSeq) return;
      _aiError = e.message;
    } on Object catch (e) {
      if (_disposed || seq != _aiAskSeq) return;
      _aiError = '$e';
    } finally {
      if (!_disposed && seq == _aiAskSeq) {
        _aiBusy = false;
        notifyListeners();
      }
    }
  }

  void cancelAskAi() {
    _aiAskSeq++;
    services.askAi.cancel();
    _aiBusy = false;
    _aiError = null;
    notifyListeners();
  }

  Future<void> cancelAndCleanupAskAi() async {
    _aiAskSeq++;
    _aiBusy = false;
    await services.askAi.cancelAndWait();
    if (!_disposed) notifyListeners();
  }

  void clearAiAnswer() {
    if (_aiAnswer == null && _aiError == null && _aiQuestion == null) return;
    _aiAnswer = null;
    _aiQuestion = null;
    _aiError = null;
    notifyListeners();
  }

  void applyAiTopicAction(RadioAiTopicAction action) {
    _topicSearchDebounce?.cancel();
    _topicLanguage = normalizeRadioAiTopicLanguage(action.language);
    _topicBroadcaster = normalizeRadioAiBroadcaster(action.broadcaster);
    _activeViewId = 'topics';
    _selectedCluster = null;
    _syncContinentFilter();
    _applyFilter();
    setTopicQuery(action.query, immediate: true);
  }

  void applyAiStationAction(RadioAiStationAction action) {
    _remoteSearchDebounce?.cancel();
    _activeViewId = 'atlas';
    _selectedCluster = null;
    _remoteExtra = const [];
    _filter = StationFilterState(
      category: action.category,
      query: action.query,
      hdOnly: action.hdOnly,
    );
    _applyFilter();
    notifyListeners();
    final trimmed = action.query.trim();
    if (trimmed.length >= 2 && services.autoLoadCatalog) {
      unawaited(_runRemoteSearch(trimmed));
    }
  }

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

  void setSortMode(
    StationSortMode mode, {
    double? centerLat,
    double? centerLon,
  }) {
    _sortMode = mode;
    _sortCenterLat = centerLat;
    _sortCenterLon = centerLon;
    _applyFilter();
    notifyListeners();
  }

  void setHdOnly(bool hdOnly) {
    if (_filter.hdOnly == hdOnly) return;
    _filter = _filter.copyWith(hdOnly: hdOnly);
    _selectedCluster = null;
    _applyFilter();
    notifyListeners();
  }

  void setExactGeoOnly(bool exactGeoOnly) {
    if (_filter.exactGeoOnly == exactGeoOnly) return;
    _filter = _filter.copyWith(exactGeoOnly: exactGeoOnly);
    _selectedCluster = null;
    _applyFilter();
    notifyListeners();
  }

  void _applyFilter() {
    final local = filterStations(_allStations, _filter);
    List<RadioStation> combined;
    if (_remoteExtra.isEmpty) {
      combined = local;
    } else {
      final seen = <String>{for (final s in local) s.uuid};
      combined = List<RadioStation>.from(local);
      for (final s in filterStations(_remoteExtra, _filter)) {
        if (seen.add(s.uuid)) combined.add(s);
      }
    }
    _filteredStations = sortStations(
      combined,
      _sortMode,
      centerLat: _sortCenterLat,
      centerLon: _sortCenterLon,
    );
  }

  // --- Favorites, Mood Groups, History & Song Log ---
  void setFavoritesQuery(String query) {
    if (_favoritesQuery == query) return;
    _favoritesQuery = query;
    notifyListeners();
  }

  void setFavoritesGroup(String group) {
    if (_favoritesGroup == group) return;
    _favoritesGroup = group;
    notifyListeners();
  }

  void setFavoriteGroup(String uuid, String? group) {
    if (_favorites.setGroup(uuid, group)) {
      if (_favoritesGroup.isNotEmpty &&
          !_favorites.groups.contains(_favoritesGroup)) {
        _favoritesGroup = '';
      }
      notifyListeners();
    }
  }

  int importFavorites(Iterable<RadioStation> stations) {
    final added = _favorites.importStations(stations);
    if (added > 0) notifyListeners();
    return added;
  }

  void clearSongs() {
    _songLog.clear();
    notifyListeners();
  }

  bool toggleFavorite(RadioStation station) {
    if (station.uuid.startsWith('topic-')) return false;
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

  // --- Topic Search & On-Demand Queue ---
  void setTopicQuery(String query, {bool immediate = false}) {
    _topicSearchDebounce?.cancel();
    _topicSearchSeq++;
    _topicQuery = query;
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      _topicResults = const [];
      _topicErrors = const [];
      _topicLoading = false;
      _topicFromCache = false;
      _topicSearched = false;
      notifyListeners();
      return;
    }
    notifyListeners();
    if (immediate) {
      unawaited(searchTopics());
    } else {
      _topicSearchDebounce = Timer(
        const Duration(milliseconds: 400),
        () => unawaited(searchTopics()),
      );
    }
  }

  void setTopicLanguage(String language) {
    final norm = language.trim().toLowerCase();
    if (_topicLanguage == norm) return;
    _topicLanguage = norm;
    notifyListeners();
    if (_topicQuery.trim().isNotEmpty) {
      unawaited(searchTopics());
    }
  }

  void setTopicBroadcaster(String broadcaster) {
    final norm = broadcaster.trim();
    if (_topicBroadcaster == norm) return;
    _topicBroadcaster = norm;
    notifyListeners();
    if (_topicQuery.trim().isNotEmpty) {
      unawaited(searchTopics());
    }
  }

  void setTopicSortMode(TopicSortMode mode) {
    if (_topicSortMode == mode) return;
    _topicSortMode = mode;
    notifyListeners();
    if (_topicQuery.trim().isNotEmpty) {
      unawaited(searchTopics());
    }
  }

  void dismissTopicErrors() {
    if (_topicErrors.isEmpty) return;
    _topicErrors = const [];
    notifyListeners();
  }

  Future<void> searchTopics({bool forceRefresh = false}) async {
    _topicSearchDebounce?.cancel();
    final trimmed = _topicQuery.trim();
    if (_disposed || trimmed.isEmpty) return;

    final seq = ++_topicSearchSeq;
    _topicLoading = true;
    _topicErrors = const [];
    notifyListeners();

    try {
      final result = await services.topicSearch.search(
        TopicSearchQuery(
          query: trimmed,
          language: _topicLanguage,
          broadcaster: _topicBroadcaster,
          sortMode: _topicSortMode,
        ),
        forceRefresh: forceRefresh,
      );
      if (_disposed || seq != _topicSearchSeq) return;
      _topicResults = result.items;
      _topicErrors = result.errors;
      _topicFromCache = result.fromCache;
      _topicSearched = true;
    } on Object catch (e) {
      if (_disposed || seq != _topicSearchSeq) return;
      _topicErrors = [
        TopicProviderError(
          providerId: 'aggregator',
          providerLabel: 'Topics',
          kind: TopicErrorKind.network,
          message: '$e',
        ),
      ];
      _topicSearched = true;
    } finally {
      if (!_disposed && seq == _topicSearchSeq) {
        _topicLoading = false;
        notifyListeners();
      }
    }
  }

  bool toggleTopicQueue(AudioContribution contribution) {
    final added = _topicQueue.toggle(contribution);
    notifyListeners();
    return added;
  }

  bool removeFromTopicQueue(String id) {
    final removed = _topicQueue.remove(id);
    if (removed) notifyListeners();
    return removed;
  }

  void clearTopicQueue() {
    if (_topicQueue.isEmpty) return;
    _topicQueue.clear();
    notifyListeners();
  }

  Future<void> playContribution(AudioContribution contribution) async {
    stopScanMode();
    await services.player.playContribution(contribution);
  }

  Future<void> seek(double seconds) => services.player.seek(seconds);

  Future<void> seekRelative(double deltaSeconds) =>
      services.player.seekRelative(deltaSeconds);

  // --- Playback controls ---
  Future<void> playStation(RadioStation station) async {
    services.lastStation.save(station);
    _history.record(station);
    notifyListeners();
    unawaited(services.client.reportClick(station.uuid));
    await services.player.play(station);
  }

  Future<void> retryActiveStation() async {
    if (_playback.isOnDemand && _playback.contribution != null) {
      await playContribution(_playback.contribution!);
      return;
    }
    final st = _playback.station;
    if (st == null) return;
    _failedUuids.remove(st.uuid);
    await playStation(st);
  }

  /// Context-aware Previous (-1) / Next (+1) station surfing.
  Future<RadioStation?> stepStation(int delta, {bool skipFailed = false}) async {
    final active = _playback.station;
    final favs = _favorites.items;
    final List<RadioStation> pool;
    if (_selectedCluster != null && _selectedCluster!.stations.length > 1) {
      pool = _selectedCluster!.stations;
    } else if (active != null &&
        favs.length > 1 &&
        favs.any((f) => f.uuid == active.uuid)) {
      pool = favs;
    } else {
      pool = _filteredStations.isNotEmpty ? _filteredStations : _allStations;
    }
    if (pool.isEmpty) return null;
    RadioStation pick;
    if (active == null) {
      pick = pool.first;
    } else {
      final idx = pool.indexWhere((s) => s.uuid == active.uuid);
      pick = idx < 0
          ? pool.first
          : pool[(idx + delta % pool.length + pool.length) % pool.length];
      if (skipFailed && pool.length > 1) {
        final base = idx < 0 ? 0 : idx;
        for (var step = 1; step <= pool.length; step++) {
          final cand =
              pool[(base + delta * step % pool.length + pool.length) % pool.length];
          if (!_failedUuids.contains(cand.uuid)) {
            pick = cand;
            break;
          }
        }
      }
    }
    await playStation(pick);
    return pick;
  }

  // --- Sleep timer (with 10-second gentle fade-out) ---
  void setSleepTimer(int minutes) {
    cancelSleepTimer(restoreVolume: true);
    if (minutes <= 0) {
      notifyListeners();
      return;
    }
    _sleepSecondsLeft = minutes * 60;
    notifyListeners();
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed) return;
      _sleepSecondsLeft -= 1;
      if (_sleepSecondsLeft <= 0) {
        final preVol = _sleepPreFadeVolume;
        _sleepTimer?.cancel();
        _sleepTimer = null;
        _sleepSecondsLeft = 0;
        _sleepPreFadeVolume = null;
        unawaited(
          stopPlayback().then((_) {
            if (!_disposed && preVol != null) {
              unawaited(services.player.setVolume(preVol));
            }
          }),
        );
        notifyListeners();
        return;
      }
      if (_sleepSecondsLeft <= 10) {
        _sleepPreFadeVolume ??= _playback.volume;
        final faded = (_sleepPreFadeVolume! * (_sleepSecondsLeft / 10.0)).clamp(
          0.0,
          100.0,
        );
        unawaited(services.player.setVolume(faded));
      }
      notifyListeners();
    });
  }

  void cancelSleepTimer({bool restoreVolume = true}) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepSecondsLeft = 0;
    final preVol = _sleepPreFadeVolume;
    _sleepPreFadeVolume = null;
    if (restoreVolume && preVol != null && !_disposed) {
      unawaited(services.player.setVolume(preVol));
    }
  }

  // --- Car-radio Scan mode ---
  void toggleScanMode() {
    if (_scanTimer != null) {
      stopScanMode();
      return;
    }
    _scanSecondsLeft = 12;
    notifyListeners();
    unawaited(
      stepStation(1, skipFailed: true).then((st) {
        if (st != null && !_disposed) onAutoStepStation?.call(st);
      }),
    );
    _scanTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed) return;
      _scanSecondsLeft -= 1;
      if (_scanSecondsLeft <= 0) {
        _scanSecondsLeft = 12;
        unawaited(
          stepStation(1, skipFailed: true).then((st) {
            if (st != null && !_disposed) onAutoStepStation?.call(st);
          }),
        );
      }
      notifyListeners();
    });
  }

  void stopScanMode() {
    if (_scanTimer == null) return;
    _scanTimer?.cancel();
    _scanTimer = null;
    _scanSecondsLeft = 0;
    notifyListeners();
  }

  Future<void> pausePlayback() {
    stopScanMode();
    return services.player.pause();
  }

  Future<void> resumePlayback() async {
    if (_playback.isOnDemand && _playback.contribution != null) {
      await services.player.resume();
      return;
    }
    final st = _playback.station ?? services.lastStation.load();
    if (st == null) return;
    await playStation(st);
  }

  Future<void> stopPlayback() {
    stopScanMode();
    return services.player.stop();
  }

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
    _topicSearchDebounce?.cancel();
    _volumeSaveDebounce?.cancel();
    _sleepTimer?.cancel();
    _scanTimer?.cancel();
    services.askAi.cancel();
    services.playbackPublisher.clear();
    services.tileCache.dispose();
    unawaited(_playerSub?.cancel());
    unawaited(_eofSub?.cancel());
    unawaited(services.player.dispose());
    super.dispose();
  }
}
