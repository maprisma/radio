import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:maprisma_core_kit/ai.dart' show LocalServerModels;
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'guide_updates.dart';
import 'programme_ask.dart';
import 'services.dart';

enum CatalogSource { seed, cache, live }

/// Central reactive controller for Maprisma Radio.
///
/// Coordinates the station catalog, unified category/search filtering (globe + drawer),
/// remote search augmentation, manageable searchable favorites, last-station persistence,
/// live runtime playback publishing (for the bar icon), and mpv playback.
class RadioModel extends ChangeNotifier {
  /// [deferTimerSync]: a cold `--control run-scheduled` start syncs the systemd timer only
  /// after the dispatcher ran (a forced sync first would arm it for the stale due entry).
  RadioModel(this.services, {bool deferTimerSync = false}) {
    _favorites = services.favorites..load();
    _history = services.history..load();
    _songLog = services.songLog..load();
    _topicQueue = services.topicQueue..load();
    _allStations = buildSeedStations();
    _applyFilter();
    guides = GuideUpdates(this)..load();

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
      // a scheduled "stop after" ends when the user stops, pauses or switches stations
      final autoStop = _autoStopUuid;
      if (autoStop != null &&
          (st?.uuid != autoStop ||
              snap.isOnDemand ||
              snap.status == PlaybackStatus.stopped ||
              snap.status == PlaybackStatus.paused ||
              snap.status == PlaybackStatus.error)) {
        _autoStopUuid = null;
        cancelSleepTimer();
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
    _startScheduleChecks(syncTimer: !deferTimerSync);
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
  ProgrammeAsk? _programmeAsk;
  ProgrammeAskResult? _programmeAnswer;
  (int, int)? _programmeProgress;
  List<RadioStation>? _byNameOf;
  Map<String, List<RadioStation>> _byName = const {};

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

  /// llama-server runs but lists only models.ini presets without a model file: none of them
  /// is a helper (Automatic skips llama.cpp), and Settings › AI says so with this text; null
  /// otherwise.
  String? get llamaNoModelsText => _llamaNoModelsText;
  String? _llamaNoModelsText;
  bool get aiHelpersLoaded => _aiHelpersLoaded;
  bool get aiHelpersLoading => _aiHelpersLoading;
  String get sharedAiHelper => _sharedAiHelper;
  RadioAiCategory get aiCategory => _aiCategory;
  String get aiDraft => _aiDraft;
  bool get aiBusy => _aiBusy;
  RadioAiAnswer? get aiAnswer => _aiAnswer;
  String? get aiQuestion => _aiQuestion;
  String? get aiError => _aiError;

  /// The "Programme & schedule" answer (search rows, a proposal to confirm, …).
  ProgrammeAskResult? get programmeAnswer => _programmeAnswer;

  @visibleForTesting
  ProgrammeAsk? get programmeAsk => _programmeAsk;

  /// Guides loaded / to load while a programme search runs.
  (int, int)? get programmeProgress => _programmeProgress;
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

  /// The helper chosen in Settings › AI (or Maprisma Settings) when it is not ready, else
  /// null: Ask AI then stops with "… is not available" (never another helper instead).
  String? missingAiHelper(Map<String, dynamic> settings) {
    final chosen = chosenRadioAiHelperId(
      appHelper: settings['ai_helper'],
      sharedHelper: _sharedAiHelper,
    );
    if (chosen.isEmpty || activeAiHelper(settings) != null) return null;
    return chosen;
  }

  /// Why the chosen helper [missing] ([missingAiHelper]) is not used: an agent that keeps
  /// tools never is (every prompt carries station and programme data from the web), any
  /// other one is not running or not signed in.
  String missingAiHelperText(String missing) {
    final tools = _aiHelpers.where((h) => h.id == missing && h.hasTools).firstOrNull;
    if (tools != null) {
      return trf(
        '{0} keeps tools (file reads, MCP servers) that Maprisma Radio cannot switch off, and every question carries station and programme data from the web: it is not used. Choose another AI helper in Settings › AI.',
        [tools.name],
      );
    }
    return trf(
      '{0} is not available. Start it or choose another AI helper in Settings › AI, then refresh.',
      [missing],
    );
  }

  bool effectiveShareFavorites(Map<String, dynamic> settings) =>
      effectiveAiShareFavorites(settings, activeAiHelper(settings));

  bool showAiTokenHint(Map<String, dynamic> settings) {
    if (_tokenHintDismissed || settings['ai_token_hint'] == false) return false;
    if (!effectiveAiEnabled(settings)) return false;
    final helper = activeAiHelper(settings);
    // an AI agent's plan limits / API tokens (the destination note is shown regardless)
    return helper != null && !helper.modelServer;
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
      _llamaNoModelsText =
          services.askAi.llamaModels == LocalServerModels.notLoadable
          ? trf('llama.cpp is running — no models in {0} yet.', [
              services.askAi.llamaModelsFolder() ?? tr('its model folder'),
            ])
          : null;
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
    final missing = missingAiHelper(cfg);
    if (helper == null && missing != null) {
      // a chosen helper that is not ready is an error, never replaced by another one
      _aiError = missingAiHelperText(missing);
      notifyListeners();
      return;
    }
    if (helper == null) {
      final noModels = _llamaNoModelsText;
      _aiError = tr(
        'No AI helper is ready. Sign in to an AI agent or start llama-server, LM Studio or Ollama, then refresh in Settings › AI.',
      );
      if (noModels != null) _aiError = '$noModels\n$_aiError';
      notifyListeners();
      return;
    }

    final seq = ++_aiAskSeq;
    _aiBusy = true;
    _aiAnswer = null;
    _aiError = null;
    _aiQuestion = trimmed;
    _programmeAnswer = null;
    _programmeProgress = null;
    notifyListeners();

    final typedOnly = cfg['ai_typed_only'] == true;
    final shareFavorites = !typedOnly && effectiveShareFavorites(cfg);

    if (category == RadioAiCategory.programme) {
      final ask = _programmeAsk = ProgrammeAsk(
        this,
        helper: helper,
        prompt: trimmed,
        language: language ?? currentLanguage,
        current: () => !_disposed && seq == _aiAskSeq,
        typedOnly: typedOnly,
        includeFavorites: shareFavorites,
        // only an approval of this helper at this endpoint counts (defense in depth)
        favoritesApprovedFor: shareFavorites ? approvedFavoritesHelperId(cfg) : '',
      );
      await _runProgrammeStep(seq, ask.run);
      return;
    }

    final verifiedPublic = <String, RadioStation>{
      for (final st in [..._allStations, ..._remoteExtra])
        if (st.uuid.isNotEmpty && !st.uuid.startsWith('custom-')) st.uuid: st,
    };

    try {
      final answer = await services.askAi.ask(
        helperId: helper.id,
        helperName: helper.name,
        category: category,
        userPrompt: trimmed,
        languageCode: language ?? currentLanguage,
        playback: typedOnly ? null : _playback,
        favorites: const [],
        recentHistory: typedOnly ? const [] : _history.items,
        recentSongs: typedOnly ? const [] : _songLog.items,
        topicQueue: typedOnly ? const [] : _topicQueue.items,
        typedOnly: typedOnly,
        includeFavorites: false,
        includePrivateNames: false,
        verifiedStations: verifiedPublic,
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
    _programmeProgress = null;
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
    if (_aiAnswer == null &&
        _aiError == null &&
        _aiQuestion == null &&
        _programmeAnswer == null &&
        _programmeAsk == null) {
      return;
    }
    _aiAnswer = null;
    _aiQuestion = null;
    _aiError = null;
    _programmeAnswer = null;
    _programmeAsk = null;
    _programmeProgress = null;
    notifyListeners();
  }

  /// Clears any pending programme ask/answer (e.g. when AI helper, favorites sharing,
  /// or typed-only settings change, so follow-up chips never run with stale settings).
  void clearProgrammeAnswer() {
    if (_programmeAsk == null &&
        _programmeAnswer == null &&
        _programmeProgress == null) {
      return;
    }
    if (_aiBusy && _programmeAsk != null) {
      _aiAskSeq++;
      services.askAi.cancel();
      _aiBusy = false;
    }
    _programmeAsk = null;
    _programmeAnswer = null;
    _programmeProgress = null;
    notifyListeners();
  }

  Future<void> _runProgrammeStep(int seq, Future<ProgrammeAskResult> Function() step) async {
    try {
      final result = await step();
      if (_disposed || seq != _aiAskSeq) return;
      _programmeAnswer = result;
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
        _programmeProgress = null;
        notifyListeners();
      }
    }
  }

  /// Programme search progress (guides loaded / to load).
  void setProgrammeProgress(int done, int total) {
    if (_disposed) return;
    _programmeProgress = (done, total);
    notifyListeners();
  }

  /// Pick chip: goes on with [station] for the ambiguous name (no new AI call).
  Future<void> chooseProgrammeStation(KnownStation station) async {
    final ask = _programmeAsk;
    final a = _programmeAnswer;
    if (ask == null || a is! ProgrammeChooseStationAnswer || _aiBusy) return;
    final seq = ++_aiAskSeq;
    ask.current = () => !_disposed && seq == _aiAskSeq;
    _aiBusy = true;
    notifyListeners();
    await _runProgrammeStep(seq, () => ask.chooseStation(a, station));
  }

  /// Pick chip: the start to delete / change (no new AI call).
  Future<void> chooseProgrammeSchedule(ScheduleEntry entry) async {
    final ask = _programmeAsk;
    final a = _programmeAnswer;
    if (ask == null || a is! ProgrammeChooseScheduleAnswer || _aiBusy) return;
    final seq = ++_aiAskSeq;
    ask.current = () => !_disposed && seq == _aiAskSeq;
    _aiBusy = true;
    notifyListeners();
    await _runProgrammeStep(seq, () => ask.chooseSchedule(a, entry));
  }

  /// "Delete all" on the pick list of a delete request: a proposal to confirm, nothing
  /// is deleted yet.
  void deleteAllProgrammeCandidates() {
    final ask = _programmeAsk;
    final a = _programmeAnswer;
    if (ask == null || a is! ProgrammeChooseScheduleAnswer || _aiBusy) return;
    _programmeAnswer = ask.proposeDelete(a.candidates, ruleParser: a.ruleParser);
    notifyListeners();
  }

  /// The Confirm click on a shown proposal: the ONLY place a programme Ask writes the
  /// schedule (once per proposal; a stale or failed one is reported, never retried).
  void confirmProgrammeAnswer() {
    final ask = _programmeAsk;
    final a = _programmeAnswer;
    if (ask == null || a is! ProgrammeConfirmAnswer || a.applied || _aiBusy) return;
    _programmeAnswer = ask.confirm(a);
    notifyListeners();
  }

  /// Cancel on a shown proposal: nothing is written.
  void cancelProgrammeAnswer() {
    final a = _programmeAnswer;
    if (a is! ProgrammeConfirmAnswer || a.applied) return;
    a.applied = true;
    _programmeAnswer = ProgrammeCancelledAnswer(ruleParser: a.ruleParser);
    notifyListeners();
  }

  /// Undo of a start created, deleted or changed by Ask AI (compare-and-undo: a start
  /// changed in the meantime is left alone and the card says so).
  ProgrammeUndo undoProgrammeAnswer() {
    final ask = _programmeAsk;
    final a = _programmeAnswer;
    if (ask == null || a == null) return ProgrammeUndo.failed;
    final result = ask.undo(a);
    switch (result) {
      case ProgrammeUndo.undone:
        _programmeAnswer = null;
        notifyListeners();
      case ProgrammeUndo.stale:
        _programmeAnswer = ProgrammeUndoStaleAnswer(ruleParser: a.ruleParser);
        notifyListeners();
      case ProgrammeUndo.failed:
        break;
    }
    return result;
  }

  /// A playable station for a known station: the favorite itself, else the list station
  /// the registry matches (registry entries have no stream of their own).
  RadioStation? playableForKnown(KnownStation k) {
    final st = k.station;
    if (st != null && st.streamUrl.isNotEmpty) return st;
    final reg = k.registry;
    return reg == null ? null : catalogStationForRegistry(reg);
  }

  /// A playable list station for a registry station (favorites first, then the catalog
  /// station with one of its names that the registry matches back to it).
  RadioStation? catalogStationForRegistry(RegistryStation reg) {
    final registry = programmes.registry;
    for (final f in _favorites.items) {
      if (f.streamUrl.isNotEmpty && registry.match(f)?.key == reg.key) return f;
    }
    if (!identical(_byNameOf, _allStations)) {
      final m = <String, List<RadioStation>>{};
      for (final st in _allStations) {
        if (st.streamUrl.isEmpty) continue;
        m.putIfAbsent(normalizeStationName(st.name), () => []).add(st);
      }
      _byName = m;
      _byNameOf = _allStations;
    }
    RadioStation? best;
    final seen = <String>{};
    for (final n in reg.names) {
      for (final st in _byName[normalizeStationName(n)] ?? const <RadioStation>[]) {
        if (!seen.add(st.uuid) || registry.match(st)?.key != reg.key) continue;
        if (best == null || (!best.streamUrl.startsWith('https:') && st.streamUrl.startsWith('https:'))) {
          best = st;
        }
      }
    }
    return best;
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

  /// Settings › Programme guides & stations (signed lists, continent station refresh).
  late final GuideUpdates guides;

  /// Re-reads the station cache after a continent refresh (keeps the catalog source).
  void reloadStationCache() {
    if (_disposed) return;
    final (cached, _) = services.client.loadCache();
    if (cached.isNotEmpty) {
      _mergeCatalog(
        cached,
        _catalogSource == CatalogSource.seed
            ? CatalogSource.cache
            : _catalogSource,
      );
    }
    notifyListeners();
  }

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
    _autoStopUuid = null;
    _armSleepTimer(minutes * 60);
  }

  void _armSleepTimer(int seconds) {
    cancelSleepTimer(restoreVolume: true, keepAutoStop: true);
    if (seconds <= 0) {
      notifyListeners();
      return;
    }
    _sleepSecondsLeft = seconds;
    notifyListeners();
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed) return;
      _sleepSecondsLeft -= 1;
      if (_sleepSecondsLeft <= 0) {
        final preVol = _sleepPreFadeVolume;
        final scheduledStop = _autoStopUuid != null;
        _autoStopUuid = null;
        _sleepTimer?.cancel();
        _sleepTimer = null;
        _sleepSecondsLeft = 0;
        _sleepPreFadeVolume = null;
        unawaited(
          stopPlayback().then((_) {
            if (!_disposed && preVol != null) {
              unawaited(services.player.setVolume(preVol));
            }
            if (scheduledStop && !_disposed) onScheduledStopDone?.call();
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

  void cancelSleepTimer({bool restoreVolume = true, bool keepAutoStop = false}) {
    if (!keepAutoStop) _autoStopUuid = null;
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

  // --- Scheduled starts ---
  ScheduleBook _schedules = ScheduleBook.empty;
  DateTime? _schedulesModified;
  Timer? _scheduleCheck;
  Timer? _scheduleTimerRetry;
  bool _scheduleTimerFailed = false;
  String? _autoStopUuid;
  bool _scheduleRunning = false;
  String? _scheduleError;
  int _lastPendingCount = 0;

  /// Shows a scheduled-start notice (toast when the window is shown, desktop
  /// notification when hidden); set by the app shell.
  Future<void> Function(ScheduleNotice notice)? onScheduleNotice;

  /// Called after a scheduled "stop after" stopped playback.
  VoidCallback? onScheduledStopDone;

  ScheduleStore get scheduleStore => services.schedules;
  ScheduleBook get scheduleBook => _schedules;
  List<ScheduleEntry> get scheduleEntries => _schedules.entries;
  bool get schedulesPaused => _schedules.paused;
  LocalZone get scheduleZone => services.schedules.zone;
  int get scheduleNow => services.schedules.clock();

  /// Entries waiting to start (the header badge / bar icon), soonest first.
  List<ScheduleEntry> get pendingSchedules => _schedules.pendingAt(scheduleNow);
  ScheduleEntry? get nextPendingSchedule => _schedules.nextPending(scheduleNow);

  /// Whether a scheduled "stop after" is armed.
  bool get scheduledStopArmed => _autoStopUuid != null;

  /// Why the last schedule change failed (translated), or null.
  String? get scheduleError => _scheduleError;

  /// The systemd timer could not be armed (its last sync was `failed` or `conflict`): starts
  /// happen only while the app runs. The Schedule page says so; it is tried again every
  /// [scheduleTimerRetry] until a sync arms it.
  bool get scheduleTimerFailed => _scheduleTimerFailed;

  /// One timer sync whose outcome is shown: never taken for armed when it failed or threw.
  /// [quitting]: the last sync before the app quits; a pending retry is dropped and none is
  /// armed (the caller notifies instead).
  Future<ScheduleTimerSyncOutcome?> _runTimerSync({
    bool force = false,
    Duration? limit,
    bool quitting = false,
  }) async {
    final timer = services.scheduleTimer;
    if (timer == null) return null;
    if (quitting) {
      _scheduleTimerRetry?.cancel();
      _scheduleTimerRetry = null;
    }
    ScheduleTimerSyncOutcome outcome;
    try {
      final sync = timer.sync(_schedules, force: force);
      outcome = await (limit == null ? sync : sync.timeout(limit));
    } on Object {
      outcome = ScheduleTimerSyncOutcome.failed; // systemctl hanging never keeps the app alive
    }
    _setTimerOutcome(outcome, retry: !quitting);
    return outcome;
  }

  void _setTimerOutcome(ScheduleTimerSyncOutcome outcome, {bool retry = true}) {
    if (_disposed) return;
    final failed = scheduleTimerNotArmed(outcome);
    if (failed && retry && _scheduleTimerRetry == null) {
      _scheduleTimerRetry = Timer(scheduleTimerRetry, () {
        _scheduleTimerRetry = null;
        unawaited(_runTimerSync());
      });
    }
    if (failed != _scheduleTimerFailed) {
      _scheduleTimerFailed = failed;
      notifyListeners();
    }
  }

  void _startScheduleChecks({required bool syncTimer}) {
    _reloadSchedules(notify: false);
    _scheduleCheck = Timer.periodic(
      const Duration(seconds: 15),
      (_) => unawaited(checkSchedules()),
    );
    if (syncTimer) unawaited(_runTimerSync(force: true));
  }

  /// Syncs the timer with the current schedule and waits for every queued sync (bounded):
  /// before the app quits, and after a cold scheduled run. It always runs one more sync, so
  /// a failed timer or a pending retry gets its final try here (the [ScheduleTimerSync] only
  /// trusts unit files it armed itself, so that try re-activates). [atQuit]: no new retry,
  /// and when the timer still is not armed while starts are waiting, one desktop
  /// notification says that they will not happen while the app is closed. Only this quit
  /// path notifies; every other sync just shows its result and retries.
  Future<void> settleScheduleTimer({bool force = false, bool atQuit = false}) async {
    final outcome = await _runTimerSync(
      force: force,
      limit: const Duration(seconds: 10),
      quitting: atQuit,
    );
    if (atQuit && scheduleTimerNotArmed(outcome) && _schedules.earliestFire > 0) {
      try {
        await services.notifier.notify(
          tr(
            'Scheduled starts will not happen while Maprisma Radio is closed: the system timer could not be set up.',
          ),
          tr('Maprisma Radio'),
        );
      } on Object {
        // a missing notification daemon never keeps the app alive
      }
    }
  }

  void _reloadSchedules({bool notify = true}) {
    _schedulesModified = services.schedules.modified();
    _schedules = services.schedules.read();
    if (notify && !_disposed) notifyListeners();
  }

  Future<void> _syncScheduleTimer() async {
    await _runTimerSync();
  }

  /// The in-app check (every 15 s): reload a changed file, fire due starts.
  Future<void> checkSchedules() async {
    if (_disposed) return;
    if (services.schedules.modified() != _schedulesModified) {
      _reloadSchedules();
    } else if (pendingSchedules.length != _lastPendingCount) {
      notifyListeners(); // a start passed: badge and "in …" texts
    }
    _lastPendingCount = pendingSchedules.length;
    await runScheduled();
  }

  T? _changeSchedules<T>(T Function(ScheduleStore store) change) {
    _scheduleError = null;
    try {
      final result = change(services.schedules);
      _reloadSchedules();
      unawaited(_syncScheduleTimer());
      return result;
    } on ScheduleStaleException {
      // nothing written: show the current file, the caller tells the user
      _reloadSchedules();
      rethrow;
    } on ScheduleLimitException {
      _scheduleError = trf('At most {0} scheduled starts.', [maxScheduleEntries]);
    } on Object {
      _scheduleError = tr('Could not save the schedule.');
    }
    notifyListeners();
    return null;
  }

  /// A new unsaved entry for [station] (id, creation time and next start filled in).
  ScheduleEntry draftSchedule({
    required RadioStation station,
    required ScheduleRule rule,
    ScheduleSource source = ScheduleSource.manual,
    String label = '',
    int durationMin = 0,
    ProgrammeRef? programme,
  }) => services.schedules.draft(
    station: station,
    rule: rule,
    source: source,
    label: label,
    durationMin: durationMin,
    programme: programme,
  );

  /// Saves a new entry; null on failure ([scheduleError] says why).
  ScheduleEntry? addSchedule(ScheduleEntry draft) =>
      _changeSchedules((store) => store.add(draft));

  /// Saves an edited entry; null on failure or when it is gone.
  ScheduleEntry? updateSchedule(ScheduleEntry edited) =>
      _changeSchedules<ScheduleEntry?>((store) => store.replace(edited));

  /// Deletes an entry; returns `(index, entry)` for Undo.
  (int, ScheduleEntry)? removeSchedule(String id) =>
      _changeSchedules<(int, ScheduleEntry)?>((store) => store.remove(id));

  /// Saves [edited] only when the start is still exactly [shown] (a confirmed Ask AI
  /// change); null on failure, throws [ScheduleStaleException] when it changed.
  ScheduleEntry? updateScheduleIfUnchanged(ScheduleEntry shown, ScheduleEntry edited) =>
      _changeSchedules<ScheduleEntry>((store) => store.replaceIfUnchanged(shown, edited));

  /// Deletes all of [shown] only when each is still exactly as shown (a confirmed Ask AI
  /// deletion); `(index, entry)` per removal for Undo, null on failure, throws
  /// [ScheduleStaleException] when one changed.
  List<(int, ScheduleEntry)>? removeSchedulesIfUnchanged(List<ScheduleEntry> shown) =>
      _changeSchedules<List<(int, ScheduleEntry)>>((store) => store.removeAllIfUnchanged(shown));

  /// Undo of a confirmed change: [before] again only while the start is still exactly
  /// [committed]; null on failure, throws [ScheduleStaleException] when it changed.
  ScheduleEntry? revertScheduleIfUnchanged(ScheduleEntry before, ScheduleEntry committed) =>
      _changeSchedules<ScheduleEntry>((store) => store.revertIfUnchanged(before, committed));

  /// Undo of a confirmed deletion: all of [removed] back, only while none of their ids
  /// exists again; false on failure, throws [ScheduleStaleException] when one does.
  bool restoreSchedulesIfAbsent(List<(int, ScheduleEntry)> removed) =>
      _changeSchedules<bool>((store) {
        store.restoreAllIfAbsent(removed);
        return true;
      }) ??
      false;

  void restoreSchedule(int index, ScheduleEntry entry) =>
      _changeSchedules((store) => store.restore(index, entry));

  void setScheduleEnabled(String id, bool enabled) =>
      _changeSchedules((store) => store.setEnabled(id, enabled));

  void setSchedulesPaused(bool paused) =>
      _changeSchedules((store) => store.setPaused(paused));

  /// Other enabled entries starting in the same minute (editor warning).
  List<ScheduleEntry> scheduleConflicts(ScheduleEntry entry) =>
      services.schedules.conflictsWith(entry, _schedules);

  /// The entry made for programme [id] of [provider] (Programme dialog toggle).
  ScheduleEntry? scheduleForProgramme(String provider, String id) =>
      services.schedules.byProgramme(provider, id, _schedules);

  // ---------------------------------------------------------------- programme guides

  /// Programme guides in the schedule's zone, with titles in the UI language.
  ProgrammeService get programmes => services.programmes..language = currentLanguage;

  /// "Stop when the programme ends" (Programme dialog footer; default off).
  bool get programmeStopAtEnd {
    try {
      return services.settings.read()['programme_stop_at_end'] == true;
    } on Object {
      return false;
    }
  }

  void setProgrammeStopAtEnd(bool value) {
    try {
      services.settings.set('programme_stop_at_end', value);
    } on Object {
      // not remembered; the dialog still uses the value
    }
    notifyListeners();
  }

  /// A once-start at [item]'s start (source "programme"), stopping at its end when
  /// [stopAtEnd]; null on failure ([scheduleError] says why).
  ScheduleEntry? scheduleProgramme(
    RadioStation station,
    ProgrammeItem item, {
    required bool stopAtEnd,
    ScheduleSource source = ScheduleSource.programme,
  }) {
    final minutes = ((item.durationSeconds + 59) ~/ 60).clamp(1, maxScheduleDurationMin);
    return addSchedule(
      draftSchedule(
        station: station,
        rule: ScheduleRule.once(item.startUtc, zone: scheduleZone),
        source: source,
        label: item.title,
        durationMin: stopAtEnd ? minutes : 0,
        programme: ProgrammeRef(
          provider: item.provider,
          id: item.id,
          title: item.title,
          startAt: item.startUtc,
          endAt: item.endUtc,
        ),
      ),
    );
  }

  /// The dispatcher: fires due starts (from the 15 s check or `--control run-scheduled`).
  Future<ScheduleRunOutcome> runScheduled() async {
    if (_disposed) return ScheduleRunOutcome.nothing;
    if (_scheduleRunning) return ScheduleRunOutcome.busy;
    _scheduleRunning = true;
    try {
      final ScheduleDispatch dispatch;
      try {
        dispatch = runScheduleDispatch(services.schedules);
      } on Object {
        return ScheduleRunOutcome.nothing;
      }
      if (dispatch.isEmpty) return ScheduleRunOutcome.nothing;
      _reloadSchedules();
      unawaited(_syncScheduleTimer());
      if (dispatch.missed.isNotEmpty) {
        final first = dispatch.missed.first;
        var text = trf('Missed scheduled start: {0} at {1}', [
          first.station.displayName,
          formatLocalHm(_dueOf(first), scheduleZone),
        ]);
        if (dispatch.missed.length > 1) text = '$text (+${dispatch.missed.length - 1})';
        await _notice(ScheduleNotice(ScheduleNoticeKind.missed, text));
      }
      final fire = dispatch.fire;
      if (fire == null) return ScheduleRunOutcome.missed;
      return await _startScheduled(fire)
          ? ScheduleRunOutcome.fired
          : ScheduleRunOutcome.failed;
    } finally {
      _scheduleRunning = false;
    }
  }

  /// When a missed entry was due (its last occurrence before the advance).
  int _dueOf(ScheduleEntry e) {
    if (!e.rule.kind.repeats) return e.rule.startAt;
    final now = scheduleNow;
    // the occurrence just before now: step back a week and walk forward
    var t = e.rule.nextAfter(now - 8 * 86400, scheduleZone);
    var last = t;
    while (t > 0 && t <= now) {
      last = t;
      t = e.rule.nextAfter(t, scheduleZone);
    }
    return last;
  }

  Future<void> _notice(ScheduleNotice notice) async {
    final handler = onScheduleNotice;
    if (handler == null) return;
    try {
      await handler(notice).timeout(const Duration(seconds: 6));
    } on Object {
      // a stuck notification daemon never blocks playback
    }
  }

  Future<bool> _startScheduled(ScheduledFire fire) async {
    final st = fire.entry.station;
    final pb = _playback;
    if (pb.station?.uuid == st.uuid && pb.isActive && !pb.isOnDemand) {
      return true; // already playing it: nothing to do
    }
    var started = false;
    for (var attempt = 1; attempt <= 3 && !_disposed; attempt++) {
      await playStation(st);
      final result = await _awaitStreamStart(st.uuid);
      if (result != false) {
        started = true;
        break;
      }
      // a stream still connecting or buffering is stopped before the next try (and after
      // the last one), so no late start plays unannounced
      final snap = services.player.snapshot;
      if (snap.station?.uuid == st.uuid && !snap.isOnDemand) await stopPlayback();
      if (attempt < 3) await Future<void>.delayed(services.scheduleRetryDelay);
    }
    if (_disposed) return false;
    if (!started) {
      try {
        markScheduleOutcome(services.schedules, fire.entry.id, ScheduleStatus.error);
      } on Object {
        // status only
      }
      _reloadSchedules();
      await _notice(
        ScheduleNotice(
          ScheduleNoticeKind.failed,
          trf('Scheduled start failed: {0}', [st.displayName]),
        ),
      );
      return false;
    }
    if (fire.stopAfterSeconds > 0) {
      _autoStopUuid = st.uuid;
      _armSleepTimer(fire.stopAfterSeconds);
    }
    await _notice(
      ScheduleNotice(
        ScheduleNoticeKind.started,
        trf('Scheduled start: {0}', [st.displayName]),
      ),
    );
    return true;
  }

  /// true = playing (or the user took over), false = stream error or no start in time.
  Future<bool> _awaitStreamStart(String uuid) async {
    bool? verdict(PlaybackSnapshot s) {
      if (s.station?.uuid != uuid || s.isOnDemand) return true; // user switched
      return switch (s.status) {
        PlaybackStatus.playing || PlaybackStatus.paused || PlaybackStatus.stopped => true,
        PlaybackStatus.error => false,
        PlaybackStatus.connecting || PlaybackStatus.buffering => null,
      };
    }

    final first = verdict(services.player.snapshot);
    if (first != null) return first;
    final done = Completer<bool>();
    final sub = services.player.states.listen((s) {
      final v = verdict(s);
      if (v != null && !done.isCompleted) done.complete(v);
    });
    try {
      return await done.future.timeout(
        services.scheduleStartTimeout,
        // still connecting / buffering after the timeout: a failed attempt
        onTimeout: () => verdict(services.player.snapshot) ?? false,
      );
    } finally {
      // not awaited: a broadcast cancel completes on the root zone's null future, which
      // never runs under a test's fake clock (and there is nothing to wait for)
      unawaited(sub.cancel());
    }
  }

  /// Handles `--control play|pause|stop|run-scheduled` sent silently from the bar icon
  /// menu or the schedule timer.
  Future<void> handleControlCommand(String command) async {
    switch (command.trim().toLowerCase()) {
      case 'run-scheduled':
        await runScheduled();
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
    guides.dispose();
    _remoteSearchDebounce?.cancel();
    _topicSearchDebounce?.cancel();
    _volumeSaveDebounce?.cancel();
    _sleepTimer?.cancel();
    _scanTimer?.cancel();
    _scheduleCheck?.cancel();
    _scheduleTimerRetry?.cancel();
    services.askAi.cancel();
    services.playbackPublisher.clear();
    services.tileCache.dispose();
    unawaited(_playerSub?.cancel());
    unawaited(_eofSub?.cancel());
    unawaited(services.player.dispose());
    super.dispose();
  }
}

/// What a dispatcher run did.
enum ScheduleRunOutcome { nothing, busy, fired, missed, failed }

enum ScheduleNoticeKind { started, missed, failed }

/// A scheduled-start message for a toast or a desktop notification.
class ScheduleNotice {
  const ScheduleNotice(this.kind, this.message);
  final ScheduleNoticeKind kind;
  final String message;
}
