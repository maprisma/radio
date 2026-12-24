import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:maprisma_core_kit/ai.dart' show LocalServerModels;
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'guide_updates.dart';
import 'programme_ask.dart';
import 'services.dart';
import 'streaming/amazon_music_helper.dart';
import 'streaming/media_bridge.dart';
import 'streaming/spotify_client.dart';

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
    _streamingFavorites = services.streamingFavorites..load();
    _streamingAuth = services.streamingAuth.load();
    _history = services.history..load();
    _songLog = services.songLog..load();
    _topicQueue = services.topicQueue..load();
    _playlists = services.playlists..load();
    _podcasts = services.podcastStore..load();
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
      if (snap.isOnDemand &&
          snap.contribution != null &&
          (snap.status == PlaybackStatus.playing ||
              snap.status == PlaybackStatus.paused) &&
          snap.positionSec > 0) {
        final item = snap.contribution!;
        _lastConfirmedOnDemand = (
          item: item,
          pos: snap.positionSec,
          dur: snap.durationSec,
        );
        final key = podcastProgressKey(item);
        if (_lastSavedProgressKey != key ||
            (snap.positionSec - _lastSavedProgressSec).abs() >= 5.0 ||
            snap.status == PlaybackStatus.paused) {
          _podcasts.recordProgress(
            item,
            snap.positionSec,
            durationSec: snap.durationSec,
          );
          _lastSavedProgressKey = key;
          _lastSavedProgressSec = snap.positionSec;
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
      // a scheduled "stop after" ends when the user stops, pauses or switches stations/episodes
      final autoStop = _autoStopUuid;
      final activeId = snap.isOnDemand
          ? (snap.contribution?.id ?? st?.uuid)
          : st?.uuid;
      if (autoStop != null &&
          (activeId != autoStop ||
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
      if (_lastConfirmedOnDemand?.item.id == ended.id) {
        _lastConfirmedOnDemand = null;
      }
      _podcasts.markCompleted(ended, durationSec: _playback.durationSec);
      _lastSavedProgressKey = null;
      _lastSavedProgressSec = 0;
      notifyListeners();
      // Active mixed playlist takes precedence over Up Next queue.
      if (_activePlaylistId != null && _activePlaylistEntryId != null) {
        final pl = _playlists.byId(_activePlaylistId!);
        final activeEntry = pl?.items
            .where((e) => e.id == _activePlaylistEntryId)
            .firstOrNull;
        final contrib = activeEntry?.contribution;
        if (contrib != null &&
            (contrib.id == ended.id ||
                podcastProgressKey(contrib) == podcastProgressKey(ended))) {
          final nextEntry = _playlists.nextAfter(
            _activePlaylistId!,
            _activePlaylistEntryId!,
          );
          if (nextEntry != null) {
            if (_youtubeResolvingVideoId == null) {
              unawaited(playPlaylistEntry(_activePlaylistId!, nextEntry.id));
            }
            return;
          }
          _activePlaylistId = null;
          _activePlaylistEntryId = null;
          notifyListeners();
          return;
        }
      }
      final next = _topicQueue.nextAfter(
        ended.id,
        progressKey: podcastProgressKey(ended),
      );
      if (next != null && _youtubeResolvingVideoId == null) {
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
  late final StreamingFavoritesStore _streamingFavorites;
  StreamingAuthData _streamingAuth = const StreamingAuthData();
  ExternalMediaState? _externalMedia;
  List<StreamingItem> _aiStreamingHits = const [];
  late final HistoryStore _history;
  late final SongLogStore _songLog;
  late final TopicQueueStore _topicQueue;
  late final AudioPlaylistStore _playlists;
  String? _activePlaylistId;
  String? _activePlaylistEntryId;
  String? _lastApplePodcastFallbackUrl;
  late final PodcastStore _podcasts;
  ({AudioContribution item, double pos, double dur})? _lastConfirmedOnDemand;
  String? _lastSavedProgressKey;
  double _lastSavedProgressSec = 0;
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
  bool _topicPlannedMode = false;
  List<AudioContribution> _topicResults = const [];
  PlannedTopicSearchResult? _plannedTopicResult;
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
  int _remoteSearchSeq = 0;
  bool _widgetViewActive = false;
  Timer? _externalMediaPollTimer;
  int _externalMediaPollSeq = 0;
  bool _externalMediaPollInFlight = false;
  Timer? _streamingStopTimer;
  String? _catalogError;
  bool _disposed = false;

  bool get hasActiveStreamingAutoStop => _streamingStopTimer?.isActive ?? false;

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
  List<PodcastShow> get favoritePodcasts => _favorites.podcasts;
  List<String> get favoriteGroups => _favorites.groups;
  List<RadioStation> get filteredFavorites {
    final base = _favorites.search(_favoritesQuery);
    if (_favoritesGroup.isEmpty) return base;
    return [for (final s in base) if (s.group == _favoritesGroup) s];
  }

  List<PodcastShow> get filteredFavoritePodcasts =>
      _favorites.searchPodcasts(_favoritesQuery);

  List<HistoryEntry> get history => _history.items;
  List<SongLogEntry> get songLog => _songLog.items;
  bool isFavorite(String uuid) => _favorites.contains(uuid);
  bool isPodcastFavorite(String showId) => _favorites.containsPodcast(showId);

  // --- Topic Search & Queue getters ---
  String get topicQuery => _topicQuery;
  String get topicLanguage => _topicLanguage;
  String get topicBroadcaster => _topicBroadcaster;
  TopicSortMode get topicSortMode => _topicSortMode;
  bool get topicPlannedMode => _topicPlannedMode;
  List<AudioContribution> get topicResults => _topicResults;
  PlannedTopicSearchResult? get plannedTopicResult => _plannedTopicResult;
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

  /// Why the chosen helper [missing] ([missingAiHelper]) is not ready.
  String missingAiHelperText(String missing) => trf(
    '{0} is not available. Start it or choose another AI helper in Settings › AI, then refresh.',
    [missing],
  );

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
    _aiStreamingHits = const [];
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
      // Never leak Ask AI prompts to remote Spotify/Apple APIs without explicit consent;
      // match only local saved streaming favorites when typed-only mode is off.
      final streamingHits = !typedOnly && _streamingFavorites.items.isNotEmpty
          ? _searchLocalStreamingFavorites(trimmed)
          : const <StreamingItem>[];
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
        playlists:
            (!typedOnly &&
                    shareFavorites &&
                    category == RadioAiCategory.playlists)
                ? _playlists.playlists
                : const [],
        streamingFavorites:
            (!typedOnly &&
                    shareFavorites &&
                    category == RadioAiCategory.playlists)
                ? _streamingFavorites.items
                : const [],
        typedOnly: typedOnly,
        includeFavorites:
            shareFavorites && category == RadioAiCategory.playlists,
        includePrivateNames:
            shareFavorites && category == RadioAiCategory.playlists,
        verifiedStations: verifiedPublic,
        favoritesApprovedFor:
            (shareFavorites && category == RadioAiCategory.playlists)
                ? approvedFavoritesHelperId(cfg)
                : null,
      );
      if (_disposed || seq != _aiAskSeq) return;
      _aiAnswer = answer;
      _aiStreamingHits = streamingHits;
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
        _programmeAsk == null &&
        _aiStreamingHits.isEmpty) {
      return;
    }
    _aiAnswer = null;
    _aiQuestion = null;
    _aiError = null;
    _aiStreamingHits = const [];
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
    _topicPlannedMode = action.planned;
    _activeViewId = 'topics';
    _selectedCluster = null;
    _syncContinentFilter();
    _applyFilter();
    setTopicQuery(action.query, immediate: true);
  }

  void applyAiPodcastAction(RadioAiPodcastAction action) {
    _podcastMode = action.isEpisodes ? 'episodes' : 'shows';
    _podcastLanguage = normalizeRadioAiTopicLanguage(action.language);
    _activeViewId = 'podcasts';
    _selectedCluster = null;
    _syncContinentFilter();
    _applyFilter();
    _podcastQuery = action.query;
    notifyListeners();
    if (action.query.trim().isNotEmpty) {
      unawaited(_runPodcastSearch());
    }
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
    if (view.isPools &&
        services.autoLoadCatalog &&
        selectedKnowledgePool != null &&
        !_poolItemsCache.containsKey(selectedKnowledgePool!.id) &&
        !_poolLoading) {
      unawaited(refreshSelectedKnowledgePool());
    }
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

  void setWidgetViewActive(bool active) {
    _widgetViewActive = active;
    if (active) {
      _remoteSearchDebounce?.cancel();
      _remoteSearchSeq++;
      if (_remoteSearching) {
        _remoteSearching = false;
        notifyListeners();
      }
    }
  }

  void setSearchQuery(String query, {bool triggerRemote = true}) {
    if (_filter.query == query) return;
    _filter = _filter.copyWith(query: query);
    _selectedCluster = null;
    _remoteExtra = const [];
    _remoteSearchDebounce?.cancel();
    _remoteSearchSeq++;
    _remoteSearching = false;
    _applyFilter();
    notifyListeners();

    final trimmed = query.trim();
    if (triggerRemote &&
        !_widgetViewActive &&
        services.autoLoadCatalog &&
        trimmed.length >= 3) {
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
    final seq = ++_remoteSearchSeq;
    _remoteSearching = true;
    notifyListeners();
    try {
      final tag = _filter.category == RadioCategory.all
          ? null
          : _filter.category.id;
      final remote = await services.client.searchRemote(query, tag: tag);
      if (_disposed || seq != _remoteSearchSeq || _filter.query.trim() != query) {
        return;
      }
      _remoteExtra = remote;
      _applyFilter();
    } on Object {
      // Local search results remain visible even if offline.
    } finally {
      if (!_disposed && seq == _remoteSearchSeq) {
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

  bool toggleFavoritePodcast(PodcastShow show) {
    final added = _favorites.togglePodcast(show);
    notifyListeners();
    return added;
  }

  (int index, PodcastShow show)? removeFavoritePodcast(String showId) {
    final removed = _favorites.removePodcast(showId);
    if (removed != null) notifyListeners();
    return removed;
  }

  void restoreFavoritePodcast(int index, PodcastShow show) {
    _favorites.restorePodcastAt(index, show);
    notifyListeners();
  }

  /// Loads [show]'s feed and plays its latest unfinished episode (or latest episode).
  Future<void> playFavoritePodcast(PodcastShow show) async {
    final seq = ++_podcastFeedSeq;
    _podcastFeedLoading = false;
    _loadingPodcastShowId = show.id;
    _podcastFeedError = null;
    notifyListeners();
    try {
      final result = await services.podcasts.loadFeed(
        show.feedUrl,
        fallbackShow: show,
      );
      if (_disposed || seq != _podcastFeedSeq) return;
      if (result.episodes.isEmpty) {
        _podcastFeedError = tr('No episodes found in this feed.');
        return;
      }
      AudioContribution? resumable;
      for (final ep in result.episodes) {
        final prog = _podcasts.progressFor(ep);
        if (prog != null && prog.canResume) {
          resumable = ep;
          break;
        }
      }
      await playContribution(resumable ?? result.episodes.first);
    } catch (_) {
      if (_disposed || seq != _podcastFeedSeq) return;
      _podcastFeedError = tr('Could not load this podcast feed.');
    } finally {
      if (!_disposed && seq == _podcastFeedSeq && _loadingPodcastShowId == show.id) {
        _loadingPodcastShowId = null;
        notifyListeners();
      }
    }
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
      _plannedTopicResult = null;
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
    if (_topicQuery.trim().isNotEmpty && !_topicPlannedMode) {
      unawaited(searchTopics());
    }
  }

  void setTopicPlannedMode(bool planned) {
    if (_topicPlannedMode == planned) return;
    _topicPlannedMode = planned;
    _topicSearchSeq++;
    _topicSearched = false;
    _topicErrors = const [];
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
      if (_topicPlannedMode) {
        final known = buildKnownStations(
          programmes.registry,
          favorites: _favorites.items,
        );
        final plannedRes = await searchPlannedTopics(
          query: trimmed,
          programmeService: programmes,
          knownStations: known,
          userCountry: localeCountry(),
          podcastClient: services.podcasts,
          subscribedShows: _podcasts.subscriptions,
          language: _topicLanguage,
          broadcaster: _topicBroadcaster,
          cancelled: () => _disposed || seq != _topicSearchSeq,
        );
        if (_disposed || seq != _topicSearchSeq) return;
        _plannedTopicResult = plannedRes;
        final errs = <TopicProviderError>[
          if (plannedRes.radioIncomplete)
            const TopicProviderError(
              providerId: 'programme',
              providerLabel: 'Radio',
              kind: TopicErrorKind.network,
              message: 'Some radio guides could not be loaded.',
            ),
          if (plannedRes.podcastHadError)
            const TopicProviderError(
              providerId: 'podcasts',
              providerLabel: 'Podcasts',
              kind: TopicErrorKind.network,
              message: 'Some podcast feeds could not be reached.',
            ),
        ];
        _topicErrors = errs;
        _topicFromCache = false;
        _topicSearched = true;
      } else {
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
      }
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
    if (!added && _lastPlannedBatchIds.contains(contribution.id)) {
      _lastPlannedBatchIds = [
        for (final id in _lastPlannedBatchIds)
          if (id != contribution.id) id,
      ];
    }
    notifyListeners();
    return added;
  }

  bool removeFromTopicQueue(String id) {
    final removed = _topicQueue.remove(id);
    if (removed) {
      if (_lastPlannedBatchIds.contains(id)) {
        _lastPlannedBatchIds = [
          for (final itemId in _lastPlannedBatchIds)
            if (itemId != id) itemId,
        ];
      }
      notifyListeners();
    }
    return removed;
  }

  void clearTopicQueue() {
    if (_topicQueue.isEmpty) return;
    _topicQueue.clear();
    _lastPlannedBatchIds = const [];
    notifyListeners();
  }

  List<AudioContribution> clearTopicQueueWithUndo() {
    final snapshot = _topicQueue.clearWithSnapshot();
    if (snapshot.isNotEmpty) {
      _lastPlannedBatchIds = const [];
      notifyListeners();
    }
    return snapshot;
  }

  void restoreTopicQueue(List<AudioContribution> items) {
    if (items.isEmpty) return;
    _topicQueue.restoreAll(items);
    notifyListeners();
  }

  void reorderTopicQueue(int oldIndex, int newIndex) {
    _topicQueue.reorder(oldIndex, newIndex);
    notifyListeners();
  }

  AudioContribution? get prevQueuedEpisode {
    if (!_playback.isOnDemand || _playback.contribution == null) return null;
    final c = _playback.contribution!;
    return _topicQueue.previousBefore(
      c.id,
      progressKey: podcastProgressKey(c),
    );
  }

  AudioContribution? get nextQueuedEpisode {
    if (!_playback.isOnDemand || _playback.contribution == null) return null;
    final c = _playback.contribution!;
    final next = _topicQueue.nextAfter(
      c.id,
      progressKey: podcastProgressKey(c),
    );
    if (next != null) return next;
    final inQueue =
        _topicQueue.contains(c.id) ||
        _topicQueue.items.any(
          (q) => podcastProgressKey(q) == podcastProgressKey(c),
        );
    if (!inQueue && _topicQueue.items.isNotEmpty) {
      return _topicQueue.items.first;
    }
    return null;
  }

  Future<AudioContribution?> stepQueue(int delta) async {
    final picked = delta < 0 ? prevQueuedEpisode : nextQueuedEpisode;
    if (picked == null) return null;
    await playContribution(picked);
    return picked;
  }

  Future<bool> playQueueStart() async {
    if (_topicQueue.items.isEmpty) return false;
    await playContribution(_topicQueue.items.first);
    return true;
  }

  // --- Podcasts (subscriptions, directory search, RSS feeds, resume) ---
  String _podcastQuery = '';
  String _podcastMode = 'shows'; // 'shows' | 'episodes'
  String _podcastLanguage = ''; // '', 'de', 'en', 'fr'
  bool _podcastSearching = false;
  String? _podcastError;
  List<PodcastShow> _podcastShowResults = const [];
  List<AudioContribution> _podcastEpisodeResults = const [];
  PodcastShow? _selectedPodcastShow;
  List<AudioContribution> _selectedPodcastEpisodes = const [];
  bool _podcastFeedLoading = false;
  String? _loadingPodcastShowId;
  String? _podcastFeedError;
  int _podcastSearchSeq = 0;
  int _podcastFeedSeq = 0;

  String get podcastQuery => _podcastQuery;
  String get podcastMode => _podcastMode;
  String get podcastLanguage => _podcastLanguage;
  bool get podcastSearching => _podcastSearching;
  String? get podcastError => _podcastError;
  List<PodcastShow> get podcastShowResults => _podcastShowResults;
  List<AudioContribution> get podcastEpisodeResults => _podcastEpisodeResults;
  PodcastShow? get selectedPodcastShow => _selectedPodcastShow;
  List<AudioContribution> get selectedPodcastEpisodes => _selectedPodcastEpisodes;
  bool get podcastFeedLoading => _podcastFeedLoading;
  String? get loadingPodcastShowId => _loadingPodcastShowId;
  String? get podcastFeedError => _podcastFeedError;
  List<PodcastShow> get podcastSubscriptions => _podcasts.subscriptions;

  void clearPodcastFeedError() {
    if (_podcastFeedError == null) return;
    _podcastFeedError = null;
    notifyListeners();
  }

  void clearPodcastSearchResults() {
    if (!_podcastSearching &&
        _podcastShowResults.isEmpty &&
        _podcastEpisodeResults.isEmpty &&
        _podcastError == null) {
      return;
    }
    _podcastSearchSeq++;
    _podcastSearching = false;
    _podcastShowResults = const [];
    _podcastEpisodeResults = const [];
    _podcastError = null;
    notifyListeners();
  }

  bool isPodcastSubscribed(String showId) => _podcasts.isSubscribed(showId);

  PodcastProgress? podcastProgressFor(AudioContribution c) =>
      _podcasts.progressFor(c);

  List<PodcastProgress> get resumableEpisodes => _podcasts.resumableEntries;

  void _flushPodcastProgress() {
    final last = _lastConfirmedOnDemand;
    if (last == null || last.pos <= 0) return;
    if (_podcasts.recordProgress(last.item, last.pos, durationSec: last.dur)) {
      _lastSavedProgressKey = podcastProgressKey(last.item);
      _lastSavedProgressSec = last.pos;
    }
  }

  static bool _isDirectUrlInput(String trimmed) =>
      RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(trimmed) ||
      isYouTubeUrl(trimmed) ||
      extractYouTubeChannelId(trimmed) != null ||
      extractYouTubeHandleUrl(trimmed) != null;

  void onYouTubeEnabledChanged(bool enabled) {
    if (enabled) return;
    _youtubeFeedSeq++;
    _youtubeResolveSeq++;
    _youtubeFeedLoading = false;
    _youtubeResolvingVideoId = null;
    _youtubeError = null;
    if (_podcastMode == 'youtube') {
      _podcastMode = 'shows';
      if (_isDirectUrlInput(_podcastQuery.trim())) {
        _podcastQuery = '';
      }
    }
    if (_playback.isOnDemand &&
        _playback.contribution?.providerId == 'youtube_audio') {
      unawaited(stopPlayback());
    }
    for (final entry in _poolItemsCache.entries.toList()) {
      _poolItemsCache[entry.key] = [
        for (final item in entry.value)
          if (item.providerId != 'youtube_audio') item,
      ];
    }
    notifyListeners();
  }

  void setPodcastMode(String mode) {
    final next = switch (mode) {
      'episodes' => 'episodes',
      'youtube' when youtubeEnabled => 'youtube',
      _ => 'shows',
    };
    if (_podcastMode == next) return;
    _podcastMode = next;
    _podcastError = null;
    notifyListeners();
    final trimmed = _podcastQuery.trim();
    if (next != 'youtube' &&
        trimmed.isNotEmpty &&
        !_isDirectUrlInput(trimmed)) {
      unawaited(_runPodcastSearch());
    }
  }

  void setPodcastLanguage(String lang) {
    final next = normalizeRadioAiTopicLanguage(lang);
    if (_podcastLanguage == next) return;
    _podcastLanguage = next;
    notifyListeners();
    final trimmed = _podcastQuery.trim();
    if (_podcastMode != 'youtube' &&
        trimmed.isNotEmpty &&
        !_isDirectUrlInput(trimmed)) {
      unawaited(_runPodcastSearch());
    }
  }

  void setPodcastQuery(String query, {bool immediate = false}) {
    _podcastQuery = query;
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      _podcastSearchSeq++;
      _podcastSearching = false;
      _podcastError = null;
      _podcastShowResults = const [];
      _podcastEpisodeResults = const [];
      notifyListeners();
      return;
    }
    notifyListeners();
    if (immediate) {
      if (isYouTubeUrl(trimmed)) {
        if (!youtubeEnabled) {
          _podcastSearchSeq++;
          _podcastSearching = false;
          _podcastShowResults = const [];
          _podcastEpisodeResults = const [];
          _podcastError = tr(
            'YouTube audio channels are disabled. Enable them under Settings → Podcasts & YouTube.',
          );
          notifyListeners();
          return;
        }
        _podcastMode = 'youtube';
        _podcastError = null;
        notifyListeners();
        unawaited(openYouTubeChannelInput(trimmed));
        return;
      }
      if (_podcastMode == 'youtube') {
        unawaited(openYouTubeChannelInput(trimmed));
        return;
      }
      final lower = trimmed.toLowerCase();
      if (lower.startsWith('https://')) {
        unawaited(openPodcastFeedUrl(trimmed));
      } else if (RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(trimmed)) {
        _podcastSearchSeq++;
        _podcastSearching = false;
        _podcastShowResults = const [];
        _podcastEpisodeResults = const [];
        _podcastError = tr(
          'Only public https:// podcast RSS feed URLs are supported.',
        );
        notifyListeners();
      } else {
        unawaited(_runPodcastSearch());
      }
    }
  }

  Future<void> _runPodcastSearch() async {
    final q = _podcastQuery.trim();
    if (q.isEmpty || _isDirectUrlInput(q)) return;
    final seq = ++_podcastSearchSeq;
    _podcastSearching = true;
    _podcastError = null;
    if (_podcastMode == 'episodes') {
      _podcastFeedSeq++;
      _selectedPodcastShow = null;
      _selectedPodcastEpisodes = const [];
      _podcastFeedLoading = false;
      _podcastFeedError = null;
    }
    notifyListeners();
    try {
      if (_podcastMode == 'episodes') {
        final eps = await services.podcasts.searchEpisodes(
          q,
          language: _podcastLanguage,
        );
        if (_disposed || seq != _podcastSearchSeq) return;
        _podcastEpisodeResults = eps;
      } else {
        final shows = await services.podcasts.searchShows(
          q,
          language: _podcastLanguage,
        );
        if (_disposed || seq != _podcastSearchSeq) return;
        _podcastShowResults = shows;
      }
      _podcastSearching = false;
      notifyListeners();
    } catch (_) {
      if (_disposed || seq != _podcastSearchSeq) return;
      _podcastSearching = false;
      _podcastError = tr('Could not search podcasts right now.');
      notifyListeners();
    }
  }

  Future<void> openPodcastShow(
    PodcastShow show, {
    bool forceRefresh = false,
  }) async {
    final seq = ++_podcastFeedSeq;
    _loadingPodcastShowId = null;
    _selectedPodcastShow = show;
    _podcastFeedLoading = true;
    _podcastFeedError = null;
    notifyListeners();
    try {
      final result = await services.podcasts.loadFeed(
        show.feedUrl,
        fallbackShow: show,
        forceRefresh: forceRefresh,
      );
      if (_disposed || seq != _podcastFeedSeq) return;
      _selectedPodcastShow = result.show;
      _selectedPodcastEpisodes = result.episodes;
      _podcastFeedLoading = false;
      if (_podcasts.isSubscribed(result.show.id)) {
        _podcasts.subscribe(result.show);
      }
      notifyListeners();
    } catch (_) {
      if (_disposed || seq != _podcastFeedSeq) return;
      _podcastFeedLoading = false;
      _podcastFeedError = tr('Could not load this podcast feed.');
      notifyListeners();
    }
  }

  Future<void> openPodcastFeedUrl(String feedUrl) async {
    final trimmed = feedUrl.trim();
    if (parseApplePodcastUrl(trimmed) != null) {
      await openApplePodcastUrl(trimmed);
      return;
    }
    final seq = ++_podcastFeedSeq;
    _loadingPodcastShowId = null;
    _podcastFeedLoading = true;
    _podcastFeedError = null;
    _lastApplePodcastFallbackUrl = null;
    notifyListeners();
    try {
      final result = await services.podcasts.loadFeed(
        trimmed,
        forceRefresh: true,
      );
      if (_disposed || seq != _podcastFeedSeq) return;
      _selectedPodcastShow = result.show;
      _selectedPodcastEpisodes = result.episodes;
      _podcastFeedLoading = false;
      notifyListeners();
    } catch (_) {
      if (_disposed || seq != _podcastFeedSeq) return;
      _podcastFeedLoading = false;
      _podcastFeedError = tr('Could not load this podcast feed.');
      notifyListeners();
    }
  }

  /// Resolves an Apple Podcasts URL via Apple's public iTunes Lookup API and
  /// opens the resulting RSS feed in the Podcasts workspace (no token needed).
  Future<ApplePodcastResolution> openApplePodcastUrl(String rawUrl) async {
    final seq = ++_podcastFeedSeq;
    _loadingPodcastShowId = null;
    _podcastFeedLoading = true;
    _podcastFeedError = null;
    _lastApplePodcastFallbackUrl = null;
    notifyListeners();
    try {
      final resolved = await services.podcasts.resolveApplePodcastUrl(rawUrl);
      if (_disposed || seq != _podcastFeedSeq) return resolved;
      final show = resolved.show;
      if (show == null) {
        _podcastFeedLoading = false;
        _lastApplePodcastFallbackUrl = resolved.webFallbackUrl;
        _podcastFeedError = resolved.error ??
            tr('This Apple Podcast does not publish a public RSS feed.');
        notifyListeners();
        return resolved;
      }
      final feed = await services.podcasts.loadFeed(
        show.feedUrl,
        fallbackShow: show,
        forceRefresh: true,
      );
      if (_disposed || seq != _podcastFeedSeq) return resolved;
      _selectedPodcastShow = feed.show;
      _selectedPodcastEpisodes = feed.episodes;
      _podcastFeedLoading = false;
      notifyListeners();
      return resolved;
    } on Object {
      if (_disposed || seq != _podcastFeedSeq) {
        return const ApplePodcastResolution(
          error: 'Cancelled',
        );
      }
      _podcastFeedLoading = false;
      _podcastFeedError = tr('Could not resolve this Apple Podcasts link.');
      notifyListeners();
      return ApplePodcastResolution(
        error: tr('Could not resolve this Apple Podcasts link.'),
      );
    }
  }

  String? get lastApplePodcastFallbackUrl => _lastApplePodcastFallbackUrl;

  bool subscribePodcast(PodcastShow show) {
    final ok = _podcasts.subscribe(show);
    if (ok) notifyListeners();
    return ok;
  }

  bool unsubscribePodcast(String showId) {
    final ok = _podcasts.unsubscribe(showId);
    if (ok) notifyListeners();
    return ok;
  }

  void clearSelectedPodcastShow() {
    if (_selectedPodcastShow == null &&
        !_podcastFeedLoading &&
        _podcastFeedError == null) {
      return;
    }
    _podcastFeedSeq++;
    _selectedPodcastShow = null;
    _selectedPodcastEpisodes = const [];
    _podcastFeedLoading = false;
    _podcastFeedError = null;
    notifyListeners();
  }

  // --- Optional YouTube Audio Channels (Atom feeds + hardened yt-dlp) ---
  YouTubeChannel? _selectedYouTubeChannel;
  List<AudioContribution> _selectedYouTubeEntries = const [];
  bool _youtubeFeedLoading = false;
  String? _youtubeError;
  String? _youtubeResolvingVideoId;
  int _youtubeFeedSeq = 0;
  int _youtubeResolveSeq = 0;

  bool get youtubeEnabled => services.settings.read()['youtube_enabled'] == true;
  List<YouTubeChannel> get youtubeChannels => services.youtubeStore.channels;
  YouTubeChannel? get selectedYouTubeChannel => _selectedYouTubeChannel;
  List<AudioContribution> get selectedYouTubeEntries => _selectedYouTubeEntries;
  bool get youtubeFeedLoading => _youtubeFeedLoading;
  String? get youtubeError => _youtubeError;
  String? get youtubeResolvingVideoId => _youtubeResolvingVideoId;

  bool isYouTubeChannelSubscribed(String channelId) =>
      services.youtubeStore.isSubscribed(channelId);

  Future<void> openYouTubeChannelInput(String rawInput) async {
    if (!youtubeEnabled) {
      _youtubeError = tr(
        'YouTube audio channels are disabled. Enable them under Settings → Podcasts & YouTube.',
      );
      notifyListeners();
      return;
    }
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return;

    final seq = ++_youtubeFeedSeq;
    _youtubeFeedLoading = true;
    _youtubeError = null;
    notifyListeners();
    try {
      String? channelId = extractYouTubeChannelId(trimmed);
      var handle = '';
      if (channelId == null) {
        final handleUrl = extractYouTubeHandleUrl(trimmed);
        if (handleUrl == null) {
          throw TopicSearchException(
            TopicErrorKind.parse,
            tr(
              'Paste a YouTube channel URL (/channel/UC… or /@handle) or UC… channel ID.',
            ),
          );
        }
        handle = Uri.parse(handleUrl).pathSegments.first;
        channelId = await services.youtube.resolveHandleToChannelId(handleUrl);
      }
      if (_disposed || seq != _youtubeFeedSeq || !youtubeEnabled) return;
      final feed = await services.youtube.loadChannelFeed(
        channelId,
        handle: handle,
      );
      if (_disposed || seq != _youtubeFeedSeq || !youtubeEnabled) return;
      _selectedYouTubeChannel = feed.channel;
      _selectedYouTubeEntries = feed.entries;
      _youtubeFeedLoading = false;
      services.youtubeStore.subscribe(feed.channel);
      notifyListeners();
    } catch (e) {
      if (_disposed || seq != _youtubeFeedSeq) return;
      _youtubeFeedLoading = false;
      _youtubeError = e.toString();
      notifyListeners();
    }
  }

  Future<void> openYouTubeChannel(YouTubeChannel channel) async {
    if (!youtubeEnabled) {
      _youtubeError = tr(
        'YouTube audio channels are disabled. Enable them under Settings → Podcasts & YouTube.',
      );
      notifyListeners();
      return;
    }
    final seq = ++_youtubeFeedSeq;
    _selectedYouTubeChannel = channel;
    _selectedYouTubeEntries = const [];
    _youtubeFeedLoading = true;
    _youtubeError = null;
    notifyListeners();
    try {
      final feed = await services.youtube.loadChannelFeed(
        channel.id,
        handle: channel.handle,
      );
      if (_disposed || seq != _youtubeFeedSeq || !youtubeEnabled) return;
      _selectedYouTubeChannel = feed.channel;
      _selectedYouTubeEntries = feed.entries;
      _youtubeFeedLoading = false;
      if (services.youtubeStore.isSubscribed(channel.id)) {
        services.youtubeStore.subscribe(feed.channel);
      }
      notifyListeners();
    } catch (e) {
      if (_disposed || seq != _youtubeFeedSeq) return;
      _youtubeFeedLoading = false;
      _youtubeError = e.toString();
      notifyListeners();
    }
  }

  bool subscribeYouTubeChannel(YouTubeChannel channel) {
    final ok = services.youtubeStore.subscribe(channel);
    if (ok) notifyListeners();
    return ok;
  }

  bool unsubscribeYouTubeChannel(String channelId) {
    final ok = services.youtubeStore.unsubscribe(channelId);
    if (ok) notifyListeners();
    return ok;
  }

  void clearSelectedYouTubeChannel() {
    if (_selectedYouTubeChannel == null &&
        !_youtubeFeedLoading &&
        _youtubeError == null) {
      return;
    }
    _youtubeFeedSeq++;
    _selectedYouTubeChannel = null;
    _selectedYouTubeEntries = const [];
    _youtubeFeedLoading = false;
    _youtubeError = null;
    notifyListeners();
  }

  // --- Topic Knowledge Pools & Timed Listening Planner ---
  String? _selectedPoolId;
  final Map<String, List<AudioContribution>> _poolItemsCache = {};
  bool _poolLoading = false;
  String? _poolError;
  PoolDurationFilter _poolDurationFilter = PoolDurationFilter.all;
  bool _poolHideCompleted = true;
  int _poolRefreshSeq = 0;
  List<String> _lastPlannedBatchIds = const [];

  List<KnowledgePool> get knowledgePools => services.knowledgePools.pools;

  KnowledgePool? get selectedKnowledgePool {
    final pools = knowledgePools;
    if (pools.isEmpty) return null;
    if (_selectedPoolId != null) {
      final found = services.knowledgePools.byId(_selectedPoolId!);
      if (found != null) return found;
    }
    return pools.first;
  }

  bool get poolLoading => _poolLoading;
  String? get poolError => _poolError;
  PoolDurationFilter get poolDurationFilter => _poolDurationFilter;
  bool get poolHideCompleted => _poolHideCompleted;
  bool get canUndoLastPlannedSession => _lastPlannedBatchIds.isNotEmpty;

  List<AudioContribution> get selectedPoolAllItems {
    final pool = selectedKnowledgePool;
    if (pool == null) return const [];
    final raw = _poolItemsCache[pool.id] ?? const [];
    if (youtubeEnabled) return raw;
    return [
      for (final item in raw)
        if (item.providerId != 'youtube_audio') item,
    ];
  }

  List<AudioContribution> get selectedPoolFilteredItems {
    final raw = selectedPoolAllItems;
    final out = <AudioContribution>[];
    for (final item in raw) {
      if (_poolHideCompleted) {
        final prog = _podcasts.progressFor(item);
        if (prog != null && prog.completed) continue;
      }
      if (!matchesPoolDurationFilter(item, _poolDurationFilter)) continue;
      out.add(item);
    }
    return out;
  }

  void setPoolDurationFilter(PoolDurationFilter filter) {
    if (_poolDurationFilter == filter) return;
    _poolDurationFilter = filter;
    notifyListeners();
  }

  void setPoolHideCompleted(bool hide) {
    if (_poolHideCompleted == hide) return;
    _poolHideCompleted = hide;
    notifyListeners();
  }

  void selectKnowledgePool(String id) {
    if (_selectedPoolId == id) return;
    _selectedPoolId = id;
    _poolError = null;
    notifyListeners();
    if (!_poolItemsCache.containsKey(id)) {
      unawaited(refreshSelectedKnowledgePool());
    }
  }

  bool upsertKnowledgePool(KnowledgePool pool) {
    final ok = services.knowledgePools.upsert(pool);
    if (ok) {
      _selectedPoolId = pool.id;
      _poolItemsCache.remove(pool.id);
      notifyListeners();
      unawaited(refreshSelectedKnowledgePool());
    }
    return ok;
  }

  bool deleteKnowledgePool(String id) {
    final ok = services.knowledgePools.delete(id);
    if (ok) {
      _poolItemsCache.remove(id);
      if (_selectedPoolId == id) {
        _selectedPoolId = knowledgePools.isNotEmpty ? knowledgePools.first.id : null;
      }
      notifyListeners();
    }
    return ok;
  }

  Future<void> refreshSelectedKnowledgePool({bool forceRefresh = false}) async {
    final pool = selectedKnowledgePool;
    if (pool == null) return;
    final seq = ++_poolRefreshSeq;
    _poolLoading = true;
    _poolError = null;
    notifyListeners();

    final collected = <AudioContribution>[];
    final errors = <String>[];

    // 1. Subscribed podcasts assigned to this pool.
    final subsById = {for (final s in _podcasts.subscriptions) s.id: s};
    for (final feedId in pool.podcastFeedIds) {
      final show = subsById[feedId];
      if (show == null) continue;
      try {
        final feed = await services.podcasts.loadFeed(
          show.feedUrl,
          fallbackShow: show,
          forceRefresh: forceRefresh,
        );
        if (_disposed || seq != _poolRefreshSeq) return;
        collected.addAll(feed.episodes.take(15));
      } catch (e) {
        errors.add('${show.title}: $e');
      }
    }

    // 2. Optional YouTube channels assigned to this pool (only when enabled).
    if (youtubeEnabled) {
      final ytById = {for (final c in youtubeChannels) c.id: c};
      for (final channelId in pool.youtubeChannelIds) {
        if (!youtubeEnabled) break;
        final ch = ytById[channelId];
        try {
          final feed = await services.youtube.loadChannelFeed(
            channelId,
            handle: ch?.handle ?? '',
          );
          if (_disposed || seq != _poolRefreshSeq) return;
          if (!youtubeEnabled) break;
          collected.addAll(feed.entries.take(10));
        } catch (e) {
          errors.add('${ch?.title ?? channelId}: $e');
        }
      }
    }

    // 3. Up to 2 topic keywords via podcast episode directory search.
    for (final kw in pool.keywords.take(2)) {
      try {
        final eps = await services.podcasts.searchEpisodes(
          kw,
          language: pool.language,
        );
        if (_disposed || seq != _poolRefreshSeq) return;
        collected.addAll(eps.take(12));
      } catch (e) {
        errors.add('$kw: $e');
      }
    }

    if (_disposed || seq != _poolRefreshSeq) return;
    _poolItemsCache[pool.id] = deduplicateAndSortPoolItems(collected);
    _poolLoading = false;
    _poolError = collected.isEmpty && errors.isNotEmpty ? errors.first : null;
    notifyListeners();
  }

  ({
    PlannedListeningSession plan,
    Map<String, double> resumeByKey,
  })
  _computePoolSessionPlan(int targetMinutes) {
    final candidates = selectedPoolFilteredItems;
    final completedKeys = <String>{};
    final resumeByKey = <String, double>{};
    for (final item in candidates) {
      final key = podcastProgressKey(item);
      final prog = _podcasts.progressFor(item);
      if (prog != null) {
        if (prog.completed) {
          completedKeys.add(key);
        } else if (prog.canResume) {
          resumeByKey[key] = prog.positionSec;
        }
      }
    }
    final alreadyQueuedKeys = {
      for (final q in _topicQueue.items) podcastProgressKey(q),
    };
    final plan = planListeningSession(
      candidates,
      targetMinutes: targetMinutes,
      completedKeys: completedKeys,
      alreadyQueuedKeys: alreadyQueuedKeys,
      resumePositionSecByKey: resumeByKey,
    );
    return (plan: plan, resumeByKey: resumeByKey);
  }

  int get freeTopicQueueSlots =>
      (_topicQueue.maxItems - _topicQueue.items.length).clamp(0, _topicQueue.maxItems);

  /// Previews a timed listening session using the currently visible pool items
  /// without mutating the Listening Queue, capped to available free queue slots.
  PlannedListeningSession previewPoolSession(int targetMinutes) {
    final full = _computePoolSessionPlan(targetMinutes).plan;
    final free = freeTopicQueueSlots;
    if (free <= 0 || full.items.length <= free) return full;
    final capped = full.items.take(free).toList();
    final totalSec = capped.fold<int>(0, (sum, item) => sum + item.durationSec);
    return PlannedListeningSession(
      items: capped,
      totalDurationSec: totalSec,
      skippedUnknownDuration: full.skippedUnknownDuration,
    );
  }

  /// Plans a timed listening session from the selected pool inbox (respecting
  /// active filters) and adds picked episodes to the Listening Queue without
  /// evicting existing items.
  ({
    PlannedListeningSession plan,
    int addedCount,
    int addedDurationSec,
    AudioContribution? firstAdded,
  })
  planAndEnqueuePoolSession(int targetMinutes) {
    final computed = _computePoolSessionPlan(targetMinutes);
    final plan = computed.plan;
    final resumeByKey = computed.resumeByKey;
    final addedIds = _topicQueue.addBatchNonEvicting(plan.items);
    final addedSet = addedIds.toSet();
    var addedDurSec = 0;
    AudioContribution? firstAdded;
    for (final item in plan.items) {
      if (!addedSet.contains(item.id)) continue;
      firstAdded ??= item;
      final key = podcastProgressKey(item);
      final resumePos = (resumeByKey[key] ?? 0.0).clamp(
        0.0,
        item.durationSec.toDouble(),
      );
      addedDurSec += (item.durationSec - resumePos.round()).clamp(
        1,
        item.durationSec,
      );
    }
    if (addedIds.isNotEmpty) {
      _lastPlannedBatchIds = addedIds;
      notifyListeners();
    }
    return (
      plan: plan,
      addedCount: addedIds.length,
      addedDurationSec: addedDurSec,
      firstAdded: firstAdded,
    );
  }

  int undoLastPlannedSession() {
    if (_lastPlannedBatchIds.isEmpty) return 0;
    final removed = _topicQueue.removeIds(_lastPlannedBatchIds);
    _lastPlannedBatchIds = const [];
    notifyListeners();
    return removed;
  }

  // --- Opt-in Live Radio & Podcast Translation ---
  bool _liveTranslationActive = false;
  bool _liveTranslationBusy = false;
  String? _liveTranslationError;
  final List<TranslationCaption> _liveCaptions = [];
  int _liveTranslationSeq = 0;

  bool get liveTranslationActive => _liveTranslationActive;
  bool get liveTranslationBusy => _liveTranslationBusy;
  String? get liveTranslationError => _liveTranslationError;
  List<TranslationCaption> get liveCaptions => List.unmodifiable(_liveCaptions);
  TranslationCaption? get latestLiveCaption =>
      _liveCaptions.isEmpty ? null : _liveCaptions.last;

  String get translationSourceLang =>
      (services.settings.read()['translation_source_lang']?.toString() ?? 'auto')
          .trim();

  String get translationTargetLang =>
      (services.settings.read()['translation_target_lang']?.toString() ?? 'en')
          .trim();

  ({RadioAiHelper? helper, bool explicitlySelectedUnavailable})
  resolveTranslationHelper() {
    final cfg = services.settings.read();
    final chosen = (cfg['translation_helper_id']?.toString() ?? '').trim();
    if (chosen.isNotEmpty && chosen != 'auto') {
      for (final h in readyAiHelpers) {
        if (h.id == chosen) {
          return (helper: h, explicitlySelectedUnavailable: false);
        }
      }
      // Never silently fall back to a different (e.g. online) provider when
      // the user explicitly selected a specific translation engine.
      return (helper: null, explicitlySelectedUnavailable: true);
    }
    return (
      helper: activeAiHelper(cfg),
      explicitlySelectedUnavailable: false,
    );
  }

  void toggleLiveTranslation() {
    if (_liveTranslationActive) {
      stopLiveTranslation();
    } else {
      startLiveTranslation();
    }
  }

  void startLiveTranslation() {
    if (_liveTranslationActive) return;
    final relayUrl = services.player.activeRelayUrl;
    if (relayUrl == null || !_playback.isActive) {
      _liveTranslationError = tr(
        'Start playing a radio station or podcast first to enable live translation.',
      );
      notifyListeners();
      return;
    }
    _liveTranslationActive = true;
    _liveTranslationError = null;
    final seq = ++_liveTranslationSeq;
    notifyListeners();
    unawaited(_runLiveTranslationLoop(seq));
  }

  void stopLiveTranslation() {
    if (!_liveTranslationActive && !_liveTranslationBusy) return;
    _liveTranslationSeq++;
    _liveTranslationActive = false;
    _liveTranslationBusy = false;
    notifyListeners();
  }

  void clearLiveTranscript() {
    if (_liveCaptions.isEmpty && _liveTranslationError == null) return;
    _liveCaptions.clear();
    _liveTranslationError = null;
    notifyListeners();
  }

  Future<void> _runLiveTranslationLoop(int seq) async {
    while (!_disposed && _liveTranslationActive && seq == _liveTranslationSeq) {
      final relayUrl = services.player.activeRelayUrl;
      if (relayUrl == null || !_playback.isActive) {
        _liveTranslationActive = false;
        _liveTranslationBusy = false;
        notifyListeners();
        return;
      }
      final resolvedHelper = resolveTranslationHelper();
      if (resolvedHelper.explicitlySelectedUnavailable) {
        _liveTranslationBusy = false;
        _liveTranslationActive = false;
        _liveTranslationError = tr(
          'Selected translation engine is not available. Choose another engine in Settings → Live & Podcast Translation.',
        );
        notifyListeners();
        return;
      }
      _liveTranslationBusy = true;
      notifyListeners();
      try {
        final caption = await services.liveTranslator.captureAndTranslateChunk(
          relayUrl: relayUrl,
          sourceLang: translationSourceLang,
          targetLang: translationTargetLang,
          askRunner: services.askAi,
          helper: resolvedHelper.helper,
          startAtSec: _playback.isOnDemand ? _playback.positionSec : null,
          isCancelled: () =>
              _disposed || !_liveTranslationActive || seq != _liveTranslationSeq,
        );
        if (_disposed || !_liveTranslationActive || seq != _liveTranslationSeq) {
          return;
        }
        _liveTranslationBusy = false;
        if (caption != null) {
          _liveCaptions.add(caption);
          if (_liveCaptions.length > maxTranscriptCaptions) {
            _liveCaptions.removeRange(
              0,
              _liveCaptions.length - maxTranscriptCaptions,
            );
          }
          _liveTranslationError = null;
        }
        notifyListeners();
      } catch (e) {
        if (_disposed || seq != _liveTranslationSeq) return;
        _liveTranslationBusy = false;
        _liveTranslationActive = false;
        _liveTranslationError = e.toString();
        notifyListeners();
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
  }

  Future<void> playContribution(
    AudioContribution contribution, {
    bool fromBeginning = false,
  }) async {
    _flushPodcastProgress();
    _lastConfirmedOnDemand = null;
    stopScanMode();
    final resolveSeq = ++_youtubeResolveSeq;
    AudioContribution playable = contribution;
    if (contribution.providerId == 'youtube_audio') {
      if (!youtubeEnabled) {
        _youtubeError = tr(
          'YouTube audio channels are disabled. Enable them under Settings → Podcasts & YouTube.',
        );
        notifyListeners();
        return;
      }
      final videoId =
          extractYouTubeVideoId(contribution.id) ??
          extractYouTubeVideoId(contribution.audioUrl);
      if (videoId == null) {
        _youtubeError = tr('Invalid YouTube video ID.');
        notifyListeners();
        return;
      }
      _youtubeResolvingVideoId = videoId;
      _youtubeError = null;
      notifyListeners();
      try {
        final streamUrl = await services.youtube.resolveAudioStreamUrl(videoId);
        if (_disposed || resolveSeq != _youtubeResolveSeq || !youtubeEnabled) {
          return;
        }
        _youtubeResolvingVideoId = null;
        playable = AudioContribution(
          id: 'yt_$videoId',
          title: contribution.title,
          broadcaster: contribution.broadcaster,
          showTitle: contribution.showTitle,
          summary: contribution.summary,
          audioUrl: streamUrl,
          webUrl: youtubeWatchUrl(videoId),
          coverUrl: contribution.coverUrl,
          publishedAt: contribution.publishedAt,
          durationSec: contribution.durationSec,
          providerId: 'youtube_audio',
        );
        notifyListeners();
      } catch (e) {
        if (_disposed || resolveSeq != _youtubeResolveSeq) return;
        _youtubeResolvingVideoId = null;
        _youtubeError = e.toString();
        notifyListeners();
        return;
      }
    } else if (_youtubeResolvingVideoId != null) {
      _youtubeResolvingVideoId = null;
      notifyListeners();
    }
    final saved = fromBeginning ? null : _podcasts.progressFor(playable);
    final startAt = saved != null && saved.canResume ? saved.positionSec : 0.0;
    final hadStreamingStop = _streamingStopTimer != null;
    _streamingStopTimer?.cancel();
    _streamingStopTimer = null;
    if (hadStreamingStop && isSpotifyConnected) {
      unawaited(services.spotify.pause());
    } else if (_externalMedia?.isPlaying == true) {
      unawaited(_pauseExternalMediaQuietly());
    }
    await services.player.playContribution(playable, startAtSec: startAt);
  }

  Future<void> seek(double seconds) {
    if (_playback.isOnDemand && _playback.contribution != null && seconds <= 1.0) {
      final item = _playback.contribution!;
      _lastConfirmedOnDemand = null;
      _lastSavedProgressKey = null;
      _lastSavedProgressSec = 0;
      _podcasts.clearProgress(item);
      notifyListeners();
    }
    return services.player.seek(seconds);
  }

  Future<void> seekRelative(double deltaSeconds) {
    if (_playback.isOnDemand &&
        _playback.contribution != null &&
        _playback.positionSec + deltaSeconds <= 1.0) {
      final item = _playback.contribution!;
      _lastConfirmedOnDemand = null;
      _lastSavedProgressKey = null;
      _lastSavedProgressSec = 0;
      _podcasts.clearProgress(item);
      notifyListeners();
    }
    return services.player.seekRelative(deltaSeconds);
  }

  // --- Playback controls ---
  Future<void> playStation(RadioStation station) async {
    _activePlaylistId = null;
    _activePlaylistEntryId = null;
    _flushPodcastProgress();
    _lastConfirmedOnDemand = null;
    _youtubeResolveSeq++;
    _youtubeResolvingVideoId = null;
    services.lastStation.save(station);
    _history.record(station);
    final hadStreamingStop = _streamingStopTimer != null;
    _streamingStopTimer?.cancel();
    _streamingStopTimer = null;
    if (hadStreamingStop && isSpotifyConnected) {
      unawaited(services.spotify.pause());
    } else if (_externalMedia?.isPlaying == true) {
      unawaited(_pauseExternalMediaQuietly());
    }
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
    _flushPodcastProgress();
    stopScanMode();
    return services.player.pause();
  }

  Future<void> resumePlayback() async {
    if (_playback.isOnDemand && _playback.contribution != null) {
      if (_playback.contribution!.providerId == 'youtube_audio' &&
          !youtubeEnabled) {
        _youtubeError = tr(
          'YouTube audio channels are disabled. Enable them under Settings → Podcasts & YouTube.',
        );
        notifyListeners();
        return;
      }
      if (_playback.status == PlaybackStatus.paused) {
        await services.player.resume();
      } else {
        await playContribution(_playback.contribution!);
      }
      return;
    }
    final st = _playback.station ?? services.lastStation.load();
    if (st == null) return;
    await playStation(st);
  }

  Future<void> stopPlayback() {
    _flushPodcastProgress();
    _lastConfirmedOnDemand = null;
    _youtubeResolveSeq++;
    stopLiveTranslation();
    if (_youtubeResolvingVideoId != null) {
      _youtubeResolvingVideoId = null;
      notifyListeners();
    }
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
    String? streamingUri,
    String? streamingTitle,
    String? streamingProvider,
  }) => services.schedules.draft(
    station: station,
    rule: rule,
    source: source,
    label: label,
    durationMin: durationMin,
    programme: programme,
    streamingUri: streamingUri,
    streamingTitle: streamingTitle,
    streamingProvider: streamingProvider,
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
          first.title,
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
    if (fire.entry.isStreaming) {
      final uri = fire.entry.streamingUri!;
      final provider = StreamingProvider.fromWire(fire.entry.streamingProvider);
      final title = fire.entry.title;
      final outcome = await playStreamingUriWithOutcome(uri, provider: provider);
      if (_disposed) return false;
      if (outcome == StreamingPlayOutcome.failed) {
        try {
          markScheduleOutcome(services.schedules, fire.entry.id, ScheduleStatus.error);
        } on Object {
          // status only
        }
        _reloadSchedules();
        await _notice(
          ScheduleNotice(
            ScheduleNoticeKind.failed,
            trf('Scheduled start failed: {0}', [title]),
          ),
        );
        return false;
      }
      _streamingStopTimer?.cancel();
      _streamingStopTimer = null;
      if (outcome == StreamingPlayOutcome.playing &&
          fire.stopAfterSeconds > 0 &&
          provider == StreamingProvider.spotify &&
          isSpotifyConnected) {
        _streamingStopTimer = Timer(
          Duration(seconds: fire.stopAfterSeconds),
          () {
            if (_disposed) return;
            _streamingStopTimer = null;
            unawaited(
              services.spotify.pause().whenComplete(() {
                if (!_disposed) {
                  notifyListeners();
                  onScheduledStopDone?.call();
                }
              }),
            );
          },
        );
      }
      await _notice(
        ScheduleNotice(
          ScheduleNoticeKind.started,
          trf('Scheduled start: {0}', [title]),
        ),
      );
      return outcome != StreamingPlayOutcome.failed;
    }

    final st = fire.entry.station;
    if (st.uuid.startsWith('podcast:')) {
      try {
        final feed = await services.podcasts.loadFeed(st.streamUrl);
        if (_disposed) return false;
        if (feed.episodes.isEmpty) {
          throw StateError('Empty podcast feed');
        }
        AudioContribution? target;
        for (final ep in feed.episodes) {
          final prog = _podcasts.progressFor(ep);
          if (prog != null && prog.canResume) {
            target = ep;
            break;
          }
        }
        target ??= feed.episodes.first;
        await playContribution(target);
        final started = await _awaitStreamStart(target.id, isOnDemand: true);
        if (_disposed) return false;
        if (!started) {
          throw StateError('Podcast playback failed');
        }
        if (fire.stopAfterSeconds > 0) {
          _autoStopUuid = target.id;
          _armSleepTimer(fire.stopAfterSeconds);
        }
        await _notice(
          ScheduleNotice(
            ScheduleNoticeKind.started,
            trf('Scheduled start: {0}', [st.displayName]),
          ),
        );
        return true;
      } on Object {
        try {
          markScheduleOutcome(
            services.schedules,
            fire.entry.id,
            ScheduleStatus.error,
          );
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
    }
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
  Future<bool> _awaitStreamStart(String id, {bool isOnDemand = false}) async {
    bool? verdict(PlaybackSnapshot s) {
      final activeId = isOnDemand
          ? (s.contribution?.id ?? s.station?.uuid)
          : s.station?.uuid;
      if (activeId != id || s.isOnDemand != isOnDemand) return true; // user switched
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

  /// Handles `--control play|pause|stop|run-scheduled|play-fav:<uuid>|play-podcast:<id>`
  /// sent silently from the bar icon menu or the schedule timer.
  Future<void> handleControlCommand(String command) async {
    final trimmed = command.trim();
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('play-fav:')) {
      final uuid = trimmed.substring('play-fav:'.length).trim();
      final station = _favorites.byUuid(uuid);
      if (station != null) {
        await playStation(station);
      }
      return;
    }
    if (lower.startsWith('play-podcast:')) {
      final showId = trimmed.substring('play-podcast:'.length).trim();
      final show = _favorites.podcastById(showId);
      if (show != null) {
        await playFavoritePodcast(show);
      }
      return;
    }
    switch (lower) {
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

  // ---------------------------------------------------------------------------
  // Music Streaming Services & Universal MPRIS/SMTC Bridge
  // ---------------------------------------------------------------------------

  List<StreamingItem> get streamingFavorites => _streamingFavorites.items;

  List<StreamingItem> get filteredStreamingFavorites {
    final q = normalizeSearchText(_favoritesQuery);
    if (q.isEmpty) return _streamingFavorites.items;
    return [
      for (final item in _streamingFavorites.items)
        if (normalizeSearchText('${item.title} ${item.subtitle} ${item.provider.label}')
            .contains(q))
          item,
    ];
  }

  bool isStreamingFavorite(String id) => _streamingFavorites.contains(id);

  bool addStreamingFavorite(StreamingItem item) {
    final added = _streamingFavorites.add(item);
    if (added) notifyListeners();
    return added;
  }

  bool removeStreamingFavorite(String id) {
    final removed = _streamingFavorites.remove(id);
    if (removed) notifyListeners();
    return removed;
  }

  bool toggleStreamingFavorite(StreamingItem item) {
    final added = _streamingFavorites.toggle(item);
    notifyListeners();
    return added;
  }

  StreamingAuthData get streamingAuth => _streamingAuth;
  bool get isSpotifyConnected => _streamingAuth.isSpotifyConnected;
  bool get isAppleMusicConnected => _streamingAuth.isAppleMusicConnected;
  bool get isAppleMusicCatalogConfigured =>
      _streamingAuth.appleDeveloperToken.isNotEmpty;

  bool get mprisBridgeEnabled =>
      services.settings.read()['mpris_bridge_enabled'] != false;

  void setMprisBridgeEnabled(bool enabled) {
    try {
      services.settings.set('mpris_bridge_enabled', enabled);
    } on Object {
      // Ignore settings write failure.
    }
    if (!enabled) {
      _externalMediaPollSeq++;
      _externalMedia = null;
      _externalMediaPollTimer?.cancel();
      _externalMediaPollTimer = null;
    }
    notifyListeners();
  }

  /// Starts or stops lightweight external media polling while visible UI needs it.
  void setExternalMediaPolling(bool active) {
    if (!active || _disposed || !services.autoLoadCatalog) {
      _externalMediaPollTimer?.cancel();
      _externalMediaPollTimer = null;
      return;
    }
    if (!mprisBridgeEnabled && !isSpotifyConnected) {
      _externalMediaPollTimer?.cancel();
      _externalMediaPollTimer = null;
      return;
    }
    if (services.mediaBridge.disabled && !isSpotifyConnected) {
      _externalMediaPollTimer?.cancel();
      _externalMediaPollTimer = null;
      return;
    }
    if (_externalMediaPollTimer != null) return;
    unawaited(refreshExternalMedia());
    _externalMediaPollTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) {
        if (_disposed || (!mprisBridgeEnabled && !isSpotifyConnected)) {
          _externalMediaPollTimer?.cancel();
          _externalMediaPollTimer = null;
          return;
        }
        if (_externalMediaPollInFlight) return;
        unawaited(refreshExternalMedia());
      },
    );
  }

  Future<void> _pauseExternalMediaQuietly() async {
    final media = _externalMedia;
    if (media == null || !media.isPlaying) return;
    try {
      if (media.playerName == 'spotify_connect') {
        await services.spotify.pause();
      } else if (mprisBridgeEnabled) {
        await services.mediaBridge.pause(media.playerName);
      }
    } on Object {
      // Best-effort handoff.
    }
  }

  ExternalMediaState? get externalMedia => _externalMedia;
  List<StreamingItem> get aiStreamingHits => _aiStreamingHits;

  Future<void> refreshExternalMedia() async {
    if (_disposed) return;
    final seq = ++_externalMediaPollSeq;
    _externalMediaPollInFlight = true;
    try {
      final mprisOn = mprisBridgeEnabled;
      final spotifyOn = isSpotifyConnected && services.autoLoadCatalog;
      ExternalMediaState? next;
      if (mprisOn) {
        next = await services.mediaBridge.queryActivePlayer();
      }
      if (spotifyOn && (next == null || !next.isPlaying)) {
        final sp = await services.spotify.currentlyPlaying();
        if (sp != null && (next == null || sp.isPlaying)) {
          next = sp;
        }
      }
      if (_disposed || seq != _externalMediaPollSeq) return;
      if (next != _externalMedia) {
        _externalMedia = next;
        notifyListeners();
      }
    } finally {
      if (seq == _externalMediaPollSeq) {
        _externalMediaPollInFlight = false;
      }
    }
  }

  Future<bool> externalPlayPause() async {
    final media = _externalMedia;
    bool ok = false;
    if (media != null && media.playerName == 'spotify_connect') {
      ok = media.isPlaying
          ? await services.spotify.pause()
          : await services.spotify.resume();
    } else if (mprisBridgeEnabled) {
      ok = await services.mediaBridge.playPause(media?.playerName);
    }
    if (ok) unawaited(refreshExternalMedia());
    return ok;
  }

  Future<bool> externalNext() async {
    final media = _externalMedia;
    final ok = media != null && media.playerName == 'spotify_connect'
        ? await services.spotify.next()
        : (mprisBridgeEnabled
            ? await services.mediaBridge.next(media?.playerName)
            : false);
    if (ok) unawaited(refreshExternalMedia());
    return ok;
  }

  Future<bool> externalPrevious() async {
    final media = _externalMedia;
    final ok = media != null && media.playerName == 'spotify_connect'
        ? await services.spotify.previous()
        : (mprisBridgeEnabled
            ? await services.mediaBridge.previous(media?.playerName)
            : false);
    if (ok) unawaited(refreshExternalMedia());
    return ok;
  }

  // --- Unified Mixed Playlists (Podcasts + Streaming) ---
  List<AudioPlaylist> get audioPlaylists => _playlists.playlists;
  String? get activePlaylistId => _activePlaylistId;
  String? get activePlaylistEntryId => _activePlaylistEntryId;

  AudioPlaylist? audioPlaylistById(String id) => _playlists.byId(id);

  AudioPlaylist? createAudioPlaylist(String name) {
    final created = _playlists.createPlaylist(name);
    if (created != null) notifyListeners();
    return created;
  }

  bool renameAudioPlaylist(String id, String newName) {
    final ok = _playlists.renamePlaylist(id, newName);
    if (ok) notifyListeners();
    return ok;
  }

  ({int index, AudioPlaylist playlist})? deleteAudioPlaylist(String id) {
    final removed = _playlists.deletePlaylist(id);
    if (removed != null) {
      if (_activePlaylistId == id) {
        _activePlaylistId = null;
        _activePlaylistEntryId = null;
      }
      notifyListeners();
    }
    return removed;
  }

  bool restoreAudioPlaylist(AudioPlaylist playlist, {int? index}) {
    final ok = _playlists.restorePlaylist(playlist, index: index);
    if (ok) notifyListeners();
    return ok;
  }

  bool addPodcastEpisodeToPlaylist(
    String playlistId,
    AudioContribution contribution,
  ) {
    final ok = _playlists.addPodcastEpisode(playlistId, contribution);
    if (ok) notifyListeners();
    return ok;
  }

  bool addStreamingItemToPlaylist(String playlistId, StreamingItem item) {
    final ok = _playlists.addStreamingItem(playlistId, item);
    if (ok) notifyListeners();
    return ok;
  }

  ({int index, AudioPlaylistEntry entry})? removePlaylistEntry(
    String playlistId,
    String entryId,
  ) {
    final removed = _playlists.removeEntry(playlistId, entryId);
    if (removed != null) {
      if (_activePlaylistId == playlistId &&
          _activePlaylistEntryId == entryId) {
        _activePlaylistEntryId = null;
      }
      notifyListeners();
    }
    return removed;
  }

  bool insertPlaylistEntry(
    String playlistId,
    int index,
    AudioPlaylistEntry entry,
  ) {
    final ok = _playlists.insertEntry(playlistId, index, entry);
    if (ok) notifyListeners();
    return ok;
  }

  bool movePlaylistEntry(
    String playlistId,
    int oldIndex,
    int newIndex, {
    bool reorderableListViewSemantics = false,
  }) {
    final ok = _playlists.moveEntry(
      playlistId,
      oldIndex,
      newIndex,
      reorderableListViewSemantics: reorderableListViewSemantics,
    );
    if (ok) notifyListeners();
    return ok;
  }

  List<AudioPlaylistEntry>? sortPlaylistEntries(
    String playlistId,
    RadioAiPlaylistSortOrder order,
  ) {
    final res = _playlists.sortEntriesChecked(playlistId, order.wire);
    if (res.ok) {
      _recordPlaylistUndo(res);
      notifyListeners();
    }
    return res.undoToken?.previousPlaylist?.items;
  }

  PlaylistUndoToken? _lastPlaylistUndoToken;

  PlaylistUndoToken? get lastPlaylistUndoToken => _lastPlaylistUndoToken;

  void _recordPlaylistUndo(PlaylistCommandResult res) {
    if (res.ok && res.undoToken != null) {
      _lastPlaylistUndoToken = res.undoToken;
    }
  }

  /// Returns all playlists whose trimmed name matches [name] case-insensitively.
  List<AudioPlaylist> findPlaylistsByName(String name) =>
      _playlists.findByName(name);

  PlaylistCommandResult executePlaylistCreate(
    String name,
    List<AudioPlaylistEntry> entries,
  ) {
    final res = _playlists.createWithEntries(name, entries);
    if (res.ok) {
      _recordPlaylistUndo(res);
      notifyListeners();
    }
    return res;
  }

  PlaylistCommandResult executePlaylistAppend(
    String playlistId,
    List<AudioPlaylistEntry> entries, {
    int? expectedRevision,
  }) {
    final res = _playlists.appendEntries(
      playlistId,
      entries,
      expectedRevision: expectedRevision,
    );
    if (res.ok) {
      _recordPlaylistUndo(res);
      notifyListeners();
    }
    return res;
  }

  PlaylistCommandResult executePlaylistRename(
    String playlistId,
    String newName, {
    int? expectedRevision,
  }) {
    final res = _playlists.renamePlaylistChecked(
      playlistId,
      newName,
      expectedRevision: expectedRevision,
    );
    if (res.ok) {
      _recordPlaylistUndo(res);
      notifyListeners();
    }
    return res;
  }

  PlaylistCommandResult executePlaylistDuplicate(
    String playlistId,
    String newName,
  ) {
    final res = _playlists.duplicatePlaylist(playlistId, newName);
    if (res.ok) {
      _recordPlaylistUndo(res);
      notifyListeners();
    }
    return res;
  }

  PlaylistCommandResult executePlaylistDelete(
    String playlistId, {
    int? expectedRevision,
  }) {
    final res = _playlists.deletePlaylistChecked(
      playlistId,
      expectedRevision: expectedRevision,
    );
    if (res.ok) {
      if (_activePlaylistId == playlistId) {
        _activePlaylistId = null;
        _activePlaylistEntryId = null;
      }
      _recordPlaylistUndo(res);
      notifyListeners();
    }
    return res;
  }

  PlaylistCommandResult executePlaylistRemoveByIds(
    String playlistId,
    Set<String> entryIds, {
    int? expectedRevision,
  }) {
    final res = _playlists.removeEntriesByIds(
      playlistId,
      entryIds,
      expectedRevision: expectedRevision,
    );
    if (res.ok) {
      if (_activePlaylistId == playlistId &&
          _activePlaylistEntryId != null &&
          entryIds.contains(_activePlaylistEntryId)) {
        _activePlaylistEntryId = null;
      }
      _recordPlaylistUndo(res);
      notifyListeners();
    }
    return res;
  }

  PlaylistCommandResult executePlaylistClear(
    String playlistId, {
    int? expectedRevision,
  }) {
    final res = _playlists.clearPlaylist(
      playlistId,
      expectedRevision: expectedRevision,
    );
    if (res.ok) {
      if (_activePlaylistId == playlistId) {
        _activePlaylistEntryId = null;
      }
      _recordPlaylistUndo(res);
      notifyListeners();
    }
    return res;
  }

  PlaylistCommandResult executePlaylistSort(
    String playlistId,
    RadioAiPlaylistSortOrder order, {
    int? expectedRevision,
  }) {
    final res = _playlists.sortEntriesChecked(
      playlistId,
      order.wire,
      expectedRevision: expectedRevision,
    );
    if (res.ok) {
      _recordPlaylistUndo(res);
      notifyListeners();
    }
    return res;
  }

  PlaylistCommandResult executePlaylistMove(
    String playlistId,
    int oldIndex,
    int newIndex, {
    bool reorderableListViewSemantics = false,
    int? expectedRevision,
  }) {
    final res = _playlists.moveEntryChecked(
      playlistId,
      oldIndex,
      newIndex,
      reorderableListViewSemantics: reorderableListViewSemantics,
      expectedRevision: expectedRevision,
    );
    if (res.ok) {
      _recordPlaylistUndo(res);
      notifyListeners();
    }
    return res;
  }

  PlaylistCommandResult undoPlaylistToken(PlaylistUndoToken token) {
    final res = _playlists.undo(token);
    if (res.ok) {
      if (identical(_lastPlaylistUndoToken, token) ||
          (_lastPlaylistUndoToken?.playlistId == token.playlistId &&
              _lastPlaylistUndoToken?.expectedPostRevision ==
                  token.expectedPostRevision)) {
        _lastPlaylistUndoToken = null;
      }
      if (_activePlaylistId == token.playlistId &&
          _playlists.byId(token.playlistId) == null) {
        _activePlaylistId = null;
        _activePlaylistEntryId = null;
      }
      notifyListeners();
    }
    return res;
  }

  PlaylistCommandResult undoLastPlaylistCommand() {
    final token = _lastPlaylistUndoToken;
    if (token == null) {
      return const PlaylistCommandResult(
        ok: false,
        errorCode: 'empty',
        message: 'Nothing to undo.',
      );
    }
    return undoPlaylistToken(token);
  }

  /// Balanced, track-focused candidate search across Spotify, Apple Music
  /// (official catalog or zero-login public iTunes fallback), and Podcasts.
  /// Never modifies playlists; callers present results for explicit selection.
  Future<PlaylistSearchResult> searchPlaylistCandidates(
    PlaylistSearchRequest request,
  ) async {
    final targetLimit = request.limit.clamp(1, 30);
    final providers = request.providers.isEmpty
        ? {'spotify', 'apple_music', 'podcasts'}
        : request.providers.toSet();
    final wantSpotify = providers.contains('spotify') && isSpotifyConnected;
    final wantApple = providers.contains('apple_music');
    final wantPodcasts = providers.contains('podcasts');
    final existingKeys = <String>{
      if (request.targetPlaylistId != null)
        for (final e
            in (_playlists.byId(request.targetPlaylistId!)?.items ??
                const <AudioPlaylistEntry>[]))
          e.dedupeKey,
    };

    final errors = <String>[];
    var usedPublicApple = false;
    final buckets = <List<PlaylistCandidate>>[];
    const maxCalls = 18;
    var calls = 0;

    Future<List<PlaylistCandidate>> searchMusicBucket({
      String artist = '',
      String title = '',
      String genre = '',
      String query = '',
      int perProviderLimit = 6,
      String matchLabel = '',
    }) async {
      final spItems = <PlaylistCandidate>[];
      final amItems = <PlaylistCandidate>[];

      if (wantSpotify && calls < maxCalls) {
        calls++;
        try {
          final rows = await services.spotify.searchTracks(
            artist: artist,
            title: title,
            genre: genre,
            query: query,
            limit: perProviderLimit.clamp(1, 10),
          );
          for (final item in rows) {
            final entry = AudioPlaylistEntry.streaming(item);
            spItems.add(
              PlaylistCandidate(
                entry: entry,
                sourceLabel: 'Spotify',
                matchLabel: matchLabel,
                alreadySaved: existingKeys.contains(entry.dedupeKey),
              ),
            );
          }
        } on Object catch (e) {
          errors.add('Spotify: $e');
        }
      }

      if (wantApple && calls < maxCalls) {
        calls++;
        List<StreamingItem> rows = const [];
        var fromPublic = false;
        if (isAppleMusicCatalogConfigured) {
          try {
            rows = await services.appleMusic.searchTracks(
              artist: artist,
              title: title,
              genre: genre,
              query: query,
              limit: perProviderLimit.clamp(1, 10),
            );
          } on Object {
            rows = const [];
          }
        }
        if (rows.isEmpty && !isAppleMusicCatalogConfigured) {
          fromPublic = true;
          try {
            rows = await services.appleMusic.searchPublicItunesTracks(
              artist: artist,
              title: title,
              genre: genre,
              query: query,
              limit: perProviderLimit.clamp(1, 10),
            );
          } on Object catch (e) {
            errors.add('Apple Music: $e');
          }
        } else if (rows.isEmpty && isAppleMusicCatalogConfigured) {
          fromPublic = true;
          try {
            rows = await services.appleMusic.searchPublicItunesTracks(
              artist: artist,
              title: title,
              genre: genre,
              query: query,
              limit: perProviderLimit.clamp(1, 10),
            );
          } on Object {
            // Keep silent fallback failure non-fatal.
          }
        }
        if (fromPublic && rows.isNotEmpty) usedPublicApple = true;
        final label = fromPublic ? 'Apple Music · Public' : 'Apple Music';
        for (final item in rows) {
          final entry = AudioPlaylistEntry.streaming(item);
          amItems.add(
            PlaylistCandidate(
              entry: entry,
              sourceLabel: label,
              matchLabel: matchLabel,
              alreadySaved: existingKeys.contains(entry.dedupeKey),
              isPublicCatalog: fromPublic,
            ),
          );
        }
      }

      // Alternate Spotify and Apple Music items for fair representation.
      final merged = <PlaylistCandidate>[];
      final maxLen = spItems.length > amItems.length
          ? spItems.length
          : amItems.length;
      for (var i = 0; i < maxLen; i++) {
        if (i < spItems.length) merged.add(spItems[i]);
        if (i < amItems.length) merged.add(amItems[i]);
      }
      return merged;
    }

    // 1. Explicit artist + title pairs first.
    for (final spec in request.tracks) {
      if (calls >= maxCalls) break;
      final b = await searchMusicBucket(
        artist: spec.artist,
        title: spec.title,
        perProviderLimit: 3,
        matchLabel: '${spec.artist} – ${spec.title}',
      );
      if (b.isNotEmpty) buckets.add(b);
    }

    // 2. Explicit titles.
    for (final title in request.titles) {
      if (calls >= maxCalls) break;
      final b = await searchMusicBucket(
        title: title,
        perProviderLimit: 4,
        matchLabel: title,
      );
      if (b.isNotEmpty) buckets.add(b);
    }

    // 3. Artists (balanced share per artist).
    final perArtist = request.artists.isEmpty
        ? 6
        : ((targetLimit / request.artists.length).ceil() + 2).clamp(3, 10);
    for (final artist in request.artists) {
      if (calls >= maxCalls) break;
      final b = await searchMusicBucket(
        artist: artist,
        perProviderLimit: perArtist,
        matchLabel: artist,
      );
      if (b.isNotEmpty) buckets.add(b);
    }

    // 4. Genres.
    final perGenre = request.genres.isEmpty
        ? 6
        : ((targetLimit / request.genres.length).ceil() + 2).clamp(3, 10);
    for (final genre in request.genres) {
      if (calls >= maxCalls) break;
      final b = await searchMusicBucket(
        genre: genre,
        perProviderLimit: perGenre,
        matchLabel: genre,
      );
      if (b.isNotEmpty) buckets.add(b);
    }

    // 5. Free-text streaming queries.
    for (final q in request.streamingQueries) {
      if (calls >= maxCalls) break;
      final b = await searchMusicBucket(
        query: q,
        perProviderLimit: 6,
        matchLabel: q,
      );
      if (b.isNotEmpty) buckets.add(b);
    }

    // 6. Podcast queries.
    if (wantPodcasts) {
      for (final q in request.podcastQueries) {
        if (calls >= maxCalls) break;
        calls++;
        try {
          final eps = await services.podcasts.searchEpisodes(q, limit: 5);
          final podBucket = <PlaylistCandidate>[];
          for (final ep in eps.take(5)) {
            final entry = AudioPlaylistEntry.podcastEpisode(ep);
            podBucket.add(
              PlaylistCandidate(
                entry: entry,
                sourceLabel: 'Podcast',
                matchLabel: q,
                alreadySaved: existingKeys.contains(entry.dedupeKey),
              ),
            );
          }
          if (podBucket.isNotEmpty) buckets.add(podBucket);
        } on Object catch (e) {
          errors.add('Podcasts: $e');
        }
      }
    }

    // Round-robin merge across buckets with canonical deduplication.
    final out = <PlaylistCandidate>[];
    final seen = <String>{};
    var round = 0;
    var progressed = true;
    while (out.length < targetLimit && progressed) {
      progressed = false;
      for (final bucket in buckets) {
        if (round < bucket.length) {
          progressed = true;
          final cand = bucket[round];
          if (seen.add(cand.entry.dedupeKey)) {
            out.add(cand);
            if (out.length >= targetLimit) break;
          }
        }
      }
      round++;
    }

    return PlaylistSearchResult(
      candidates: List.unmodifiable(out),
      errors: List.unmodifiable(errors.toSet().toList()),
      usedPublicAppleCatalog: usedPublicApple,
    );
  }

  bool replacePlaylistEntries(
    String playlistId,
    List<AudioPlaylistEntry> entries,
  ) {
    final ok = _playlists.replaceEntries(playlistId, entries);
    if (ok) notifyListeners();
    return ok;
  }

  AudioPlaylist? _findPlaylistByName(String name) {
    final norm = name.trim().toLowerCase();
    if (norm.isEmpty) return null;
    for (final pl in _playlists.playlists) {
      if (pl.name.trim().toLowerCase() == norm) return pl;
    }
    return null;
  }

  /// Applies a single validated [RadioAiPlaylistAction] explicitly confirmed by the user.
  /// Returns an outcome message and an optional Undo callback.
  Future<({bool ok, String message, void Function()? undo})>
  applyAiPlaylistAction(RadioAiPlaylistAction action) async {
    switch (action.kind) {
      case RadioAiPlaylistActionKind.create:
        final res = executePlaylistCreate(action.name.isNotEmpty ? action.name : 'New Playlist', const []);
        final msg = res.ok
            ? trf('Created "{0}"', [action.name.isNotEmpty ? action.name : 'New Playlist'])
            : tr('Could not create playlist.');
        return (
          ok: res.ok,
          message: msg,
          undo: res.undoToken != null ? () => undoPlaylistToken(res.undoToken!) : null,
        );
      case RadioAiPlaylistActionKind.rename:
        final pl = _findPlaylistByName(action.targetPlaylist);
        if (pl == null) {
          return (
            ok: false,
            message: trf('Playlist "{0}" not found.', [action.targetPlaylist]),
            undo: null,
          );
        }
        final oldName = pl.name;
        final res = executePlaylistRename(pl.id, action.newName);
        return (
          ok: res.ok,
          message: res.ok
              ? trf('Renamed "{0}" to "{1}"', [oldName, action.newName])
              : tr('Could not rename playlist.'),
          undo: res.undoToken != null ? () => undoPlaylistToken(res.undoToken!) : null,
        );
      case RadioAiPlaylistActionKind.duplicate:
        final pl = _findPlaylistByName(action.targetPlaylist);
        if (pl == null) {
          return (
            ok: false,
            message: trf('Playlist "{0}" not found.', [action.targetPlaylist]),
            undo: null,
          );
        }
        final copyName = action.newName.isNotEmpty
            ? action.newName
            : '${pl.name} (Copy)';
        final res = executePlaylistDuplicate(pl.id, copyName);
        return (
          ok: res.ok,
          message: res.ok
              ? trf('Duplicated "{0}" as "{1}"', [pl.name, copyName])
              : tr('Could not duplicate playlist.'),
          undo: res.undoToken != null ? () => undoPlaylistToken(res.undoToken!) : null,
        );
      case RadioAiPlaylistActionKind.delete:
        final pl = _findPlaylistByName(action.targetPlaylist);
        if (pl == null) {
          return (
            ok: false,
            message: trf('Playlist "{0}" not found.', [action.targetPlaylist]),
            undo: null,
          );
        }
        final res = executePlaylistDelete(pl.id);
        return (
          ok: res.ok,
          message: res.ok
              ? trf('Deleted "{0}"', [pl.name])
              : tr('Could not delete playlist.'),
          undo: res.undoToken != null ? () => undoPlaylistToken(res.undoToken!) : null,
        );
      case RadioAiPlaylistActionKind.clear:
        final pl = _findPlaylistByName(action.targetPlaylist);
        if (pl == null) {
          return (
            ok: false,
            message: trf('Playlist "{0}" not found.', [action.targetPlaylist]),
            undo: null,
          );
        }
        final res = executePlaylistClear(pl.id);
        return (
          ok: res.ok,
          message: res.ok
              ? trf('Cleared "{0}"', [pl.name])
              : tr('Could not update playlist.'),
          undo: res.undoToken != null ? () => undoPlaylistToken(res.undoToken!) : null,
        );
      case RadioAiPlaylistActionKind.addItems:
        final pl = _findPlaylistByName(action.targetPlaylist);
        if (pl == null) {
          return (
            ok: false,
            message: trf('Playlist "{0}" not found.', [action.targetPlaylist]),
            undo: null,
          );
        }
        final found = await searchPlaylistCandidates(
          PlaylistSearchRequest(
            targetPlaylistId: pl.id,
            artists: action.artists,
            titles: action.titles,
            genres: action.genres,
            tracks: action.tracks,
            podcastQueries: action.podcastQueries,
            streamingQueries: action.streamingQueries,
            providers: action.providers,
            limit: action.limit,
          ),
        );
        final toAdd = [
          for (final c in found.candidates)
            if (!c.alreadySaved) c.entry,
        ];
        final res = executePlaylistAppend(pl.id, toAdd);
        return (
          ok: res.ok,
          message: res.ok
              ? trf('Added {0} items to "{1}"', [res.affectedCount, pl.name])
              : tr('No matching items found to add.'),
          undo: res.undoToken != null ? () => undoPlaylistToken(res.undoToken!) : null,
        );
      case RadioAiPlaylistActionKind.removeItems:
        final pl = _findPlaylistByName(action.targetPlaylist);
        if (pl == null) {
          return (
            ok: false,
            message: trf('Playlist "{0}" not found.', [action.targetPlaylist]),
            undo: null,
          );
        }
        final needles = {
          for (final t in action.itemTitles) t.trim().toLowerCase(),
        }..remove('');
        final matchIds = {
          for (final e in pl.items)
            if (needles.contains(e.title.trim().toLowerCase())) e.id,
        };
        if (matchIds.isEmpty) {
          return (
            ok: false,
            message: tr('No matching items found to remove.'),
            undo: null,
          );
        }
        final res = executePlaylistRemoveByIds(pl.id, matchIds);
        return (
          ok: res.ok,
          message: res.ok
              ? trf('Removed {0} items from "{1}"', [res.affectedCount, pl.name])
              : tr('Could not update playlist.'),
          undo: res.undoToken != null ? () => undoPlaylistToken(res.undoToken!) : null,
        );
      case RadioAiPlaylistActionKind.reorder:
        final pl = _findPlaylistByName(action.targetPlaylist);
        if (pl == null) {
          return (
            ok: false,
            message: trf('Playlist "{0}" not found.', [action.targetPlaylist]),
            undo: null,
          );
        }
        if (action.fromIndex != null && action.toIndex != null) {
          final res = executePlaylistMove(
            pl.id,
            action.fromIndex! - 1,
            action.toIndex! - 1,
          );
          return (
            ok: res.ok,
            message: res.ok
                ? trf('Reordered "{0}"', [pl.name])
                : tr('Could not update playlist.'),
            undo: res.undoToken != null ? () => undoPlaylistToken(res.undoToken!) : null,
          );
        }
        final order = action.order;
        if (order == null) {
          return (
            ok: false,
            message: tr('Could not update playlist.'),
            undo: null,
          );
        }
        final res = executePlaylistSort(pl.id, order);
        return (
          ok: res.ok,
          message: res.ok
              ? trf('Sorted "{0}"', [pl.name])
              : tr('Playlist already has fewer than 2 items.'),
          undo: res.undoToken != null ? () => undoPlaylistToken(res.undoToken!) : null,
        );
      case RadioAiPlaylistActionKind.play:
        final pl = _findPlaylistByName(action.targetPlaylist);
        if (pl == null) {
          return (
            ok: false,
            message: trf('Playlist "{0}" not found.', [action.targetPlaylist]),
            undo: null,
          );
        }
        final ok = await playPlaylist(pl.id);
        return (
          ok: ok,
          message: ok
              ? trf('Playing "{0}"', [pl.name])
              : tr('Could not start playback.'),
          undo: null,
        );
      case RadioAiPlaylistActionKind.sendToSpotifyQueue:
        final pl = _findPlaylistByName(action.targetPlaylist);
        if (pl == null) {
          return (
            ok: false,
            message: trf('Playlist "{0}" not found.', [action.targetPlaylist]),
            undo: null,
          );
        }
        final qres = await sendPlaylistToSpotifyQueue(pl.id);
        return (
          ok: !qres.failed && qres.queued > 0,
          message: qres.failed
              ? trf('Queued {0}/{1} items on Spotify (stopped on error).', [
                  qres.queued,
                  qres.total,
                ])
              : trf('Added {0} items to Spotify Queue.', [qres.queued]),
          undo: null,
        );
      case RadioAiPlaylistActionKind.undo:
        final res = undoLastPlaylistCommand();
        return (
          ok: res.ok,
          message: res.ok ? tr('Undone.') : tr(res.message),
          undo: null,
        );
    }
  }

  void clearActivePlaylist() {
    if (_activePlaylistId == null && _activePlaylistEntryId == null) return;
    _activePlaylistId = null;
    _activePlaylistEntryId = null;
    notifyListeners();
  }

  Future<bool> playPlaylist(String playlistId, {int startIndex = 0}) async {
    final pl = _playlists.byId(playlistId);
    if (pl == null || pl.items.isEmpty) return false;
    final idx = startIndex.clamp(0, pl.items.length - 1);
    return playPlaylistEntry(playlistId, pl.items[idx].id);
  }

  Future<bool> playPlaylistEntry(String playlistId, String entryId) async {
    final pl = _playlists.byId(playlistId);
    if (pl == null) return false;
    final entry = pl.items.where((e) => e.id == entryId).firstOrNull;
    if (entry == null) return false;
    _activePlaylistId = playlistId;
    _activePlaylistEntryId = entry.id;
    notifyListeners();
    switch (entry.kind) {
      case AudioPlaylistEntryKind.podcastEpisode:
        final contrib = entry.contribution;
        if (contrib == null) return false;
        await playContribution(contrib);
        return true;
      case AudioPlaylistEntryKind.streaming:
        final item = entry.streaming;
        if (item == null) return false;
        final ok = await playStreamingItem(item);
        if (!ok) {
          notifyListeners();
        }
        return ok;
    }
  }

  Future<bool> playNextInPlaylist() async {
    final plId = _activePlaylistId;
    final entId = _activePlaylistEntryId;
    if (plId == null || entId == null) return false;
    final next = _playlists.nextAfter(plId, entId);
    if (next == null) return false;
    return playPlaylistEntry(plId, next.id);
  }

  Future<bool> playPreviousInPlaylist() async {
    final plId = _activePlaylistId;
    final entId = _activePlaylistEntryId;
    if (plId == null || entId == null) return false;
    final prev = _playlists.previousBefore(plId, entId);
    if (prev == null) return false;
    return playPlaylistEntry(plId, prev.id);
  }

  /// Adds a single Spotify track or episode to the active Spotify Connect queue.
  Future<bool> addSpotifyItemToQueue(StreamingItem item) async {
    if (!isSpotifyConnected || item.provider != StreamingProvider.spotify) {
      return false;
    }
    return services.spotify.addToQueue(item.uri);
  }

  /// Returns eligible Spotify track/episode count and skipped non-Spotify count.
  ({int eligibleTotal, int batchCount, int skipped}) spotifyQueueSummary(
    String playlistId,
  ) {
    final pl = _playlists.byId(playlistId);
    if (pl == null) return (eligibleTotal: 0, batchCount: 0, skipped: 0);
    var eligible = 0;
    for (final e in pl.items) {
      if (e.kind == AudioPlaylistEntryKind.streaming &&
          e.streaming != null &&
          e.streaming!.provider == StreamingProvider.spotify &&
          (e.streaming!.uri.startsWith('spotify:track:') ||
              e.streaming!.uri.startsWith('spotify:episode:'))) {
        eligible++;
      }
    }
    return (
      eligibleTotal: eligible,
      batchCount: eligible > 25 ? 25 : eligible,
      skipped: pl.items.length - eligible,
    );
  }

  /// Sends up to 25 Spotify tracks/episodes from [playlistId] to Spotify Connect queue.
  Future<({int queued, int total, int eligibleTotal, bool failed})>
  sendPlaylistToSpotifyQueue(
    String playlistId,
  ) async {
    final pl = _playlists.byId(playlistId);
    if (pl == null || !isSpotifyConnected) {
      return (queued: 0, total: 0, eligibleTotal: 0, failed: true);
    }
    final allUris = [
      for (final e in pl.items)
        if (e.kind == AudioPlaylistEntryKind.streaming &&
            e.streaming != null &&
            e.streaming!.provider == StreamingProvider.spotify &&
            (e.streaming!.uri.startsWith('spotify:track:') ||
                e.streaming!.uri.startsWith('spotify:episode:')))
          e.streaming!.uri,
    ];
    final uris = allUris.take(25).toList();
    if (uris.isEmpty) {
      return (queued: 0, total: 0, eligibleTotal: 0, failed: false);
    }
    var queued = 0;
    for (final uri in uris) {
      final ok = await services.spotify.addToQueue(uri);
      if (!ok) {
        return (
          queued: queued,
          total: uris.length,
          eligibleTotal: allUris.length,
          failed: true,
        );
      }
      queued++;
    }
    return (
      queued: queued,
      total: uris.length,
      eligibleTotal: allUris.length,
      failed: false,
    );
  }

  Future<bool> playStreamingItem(StreamingItem item) =>
      playStreamingUri(item.uri, provider: item.provider);

  Future<bool> playStreamingUri(
    String uri, {
    StreamingProvider? provider,
  }) async =>
      (await playStreamingUriWithOutcome(uri, provider: provider)) !=
      StreamingPlayOutcome.failed;

  Future<StreamingPlayOutcome> playStreamingUriWithOutcome(
    String uri, {
    StreamingProvider? provider,
  }) async {
    _streamingStopTimer?.cancel();
    _streamingStopTimer = null;
    if (_playback.isActive) {
      await stopPlayback();
    }
    final resolvedProvider = provider ??
        (uri.startsWith('spotify:') || uri.contains('open.spotify.com')
            ? StreamingProvider.spotify
            : uri.startsWith('apple:') || uri.contains('music.apple.com')
                ? StreamingProvider.appleMusic
                : uri.contains('music.amazon.')
                    ? StreamingProvider.amazonMusic
                    : StreamingProvider.mpris);
    return switch (resolvedProvider) {
      StreamingProvider.spotify =>
        isSpotifyConnected
            ? services.spotify.playUriWithOutcome(uri)
            : (await openExternalStreamingUri(
                  uri.startsWith('spotify:')
                      ? SpotifyClient.spotifyUriToWebUrl(uri)
                      : uri,
                )
                ? StreamingPlayOutcome.openedExternal
                : StreamingPlayOutcome.failed),
      StreamingProvider.appleMusic =>
        await services.appleMusic.openItem(uri)
            ? StreamingPlayOutcome.openedExternal
            : StreamingPlayOutcome.failed,
      StreamingProvider.amazonMusic =>
        await AmazonMusicHelper.openUrl(uri)
            ? StreamingPlayOutcome.openedExternal
            : StreamingPlayOutcome.failed,
      StreamingProvider.mpris =>
        await openExternalStreamingUri(uri)
            ? StreamingPlayOutcome.openedExternal
            : StreamingPlayOutcome.failed,
    };
  }

  Future<void> signInSpotify(
    String clientId,
    Future<bool> Function(Uri authUrl) launchBrowser,
  ) async {
    _streamingAuth = await services.spotify.authenticatePkce(
      clientId: clientId,
      launchBrowser: launchBrowser,
    );
    notifyListeners();
  }

  bool signOutSpotify() {
    services.spotify.invalidatePendingAuth();
    _externalMediaPollSeq++;
    _externalMediaPollInFlight = false;
    final (next, saved) = services.streamingAuth.update(
      (c) => c.copyWith(
        spotifyAccessToken: '',
        spotifyRefreshToken: '',
        spotifyExpiresAt: 0,
      ),
    );
    if (!saved) return false;
    _streamingStopTimer?.cancel();
    _streamingStopTimer = null;
    _streamingAuth = next;
    if (_externalMedia?.playerName == 'spotify_connect') {
      _externalMedia = null;
    }
    notifyListeners();
    return true;
  }

  bool saveAppleMusicTokens({
    required String developerToken,
    required String userToken,
  }) {
    final dev = developerToken.trim();
    final usr = userToken.trim();
    final (next, saved) = services.streamingAuth.update(
      (c) => c.copyWith(appleDeveloperToken: dev, appleUserToken: usr),
    );
    if (saved) _streamingAuth = next;
    notifyListeners();
    return saved;
  }

  bool signOutAppleMusic() {
    final (next, saved) = services.streamingAuth.update(
      (c) => c.copyWith(appleDeveloperToken: '', appleUserToken: ''),
    );
    if (saved) _streamingAuth = next;
    notifyListeners();
    return saved;
  }

  List<StreamingItem> _searchLocalStreamingFavorites(String query) {
    final normQ = normalizeSearchText(query);
    if (normQ.isEmpty) return const [];
    return [
      for (final fav in _streamingFavorites.items)
        if (normalizeSearchText('${fav.title} ${fav.subtitle} ${fav.provider.label}')
            .contains(normQ))
          fav,
    ];
  }

  /// Searches all configured streaming services (Spotify, Apple Music) and
  /// saved streaming favorites for [query] (title, artist, album, playlist, show).
  Future<List<StreamingItem>> searchConfiguredStreaming(String query) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    final out = <StreamingItem>[];
    final seen = <String>{};

    void addAll(Iterable<StreamingItem> items) {
      for (final item in items) {
        if (seen.add(item.id)) out.add(item);
      }
    }

    addAll(_searchLocalStreamingFavorites(q));

    if (isSpotifyConnected) {
      try {
        addAll(await services.spotify.search(q, limit: 8));
      } on Object {
        // Ignore transient API failures in combined search.
      }
    }
    if (isAppleMusicCatalogConfigured) {
      try {
        addAll(await services.appleMusic.search(q, limit: 8));
      } on Object {
        // Ignore transient API failures in combined search.
      }
    }
    return out;
  }

  @override
  void dispose() {
    _flushPodcastProgress();
    _disposed = true;
    guides.dispose();
    _remoteSearchDebounce?.cancel();
    _topicSearchDebounce?.cancel();
    _volumeSaveDebounce?.cancel();
    _sleepTimer?.cancel();
    _scanTimer?.cancel();
    _scheduleCheck?.cancel();
    _scheduleTimerRetry?.cancel();
    _externalMediaPollTimer?.cancel();
    _streamingStopTimer?.cancel();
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

/// Request parameters for balanced track/episode discovery in the Playlist Builder.
class PlaylistSearchRequest {
  const PlaylistSearchRequest({
    this.targetPlaylistId,
    this.artists = const [],
    this.titles = const [],
    this.genres = const [],
    this.tracks = const [],
    this.podcastQueries = const [],
    this.streamingQueries = const [],
    this.providers = const [],
    this.limit = 15,
  });

  final String? targetPlaylistId;
  final List<String> artists;
  final List<String> titles;
  final List<String> genres;
  final List<RadioAiTrackSpec> tracks;
  final List<String> podcastQueries;
  final List<String> streamingQueries;
  final List<String> providers;
  final int limit;
}

/// One resolved candidate entry returned by [RadioModel.searchPlaylistCandidates].
class PlaylistCandidate {
  const PlaylistCandidate({
    required this.entry,
    required this.sourceLabel,
    this.matchLabel = '',
    this.alreadySaved = false,
    this.isPublicCatalog = false,
  });

  final AudioPlaylistEntry entry;
  final String sourceLabel;
  final String matchLabel;
  final bool alreadySaved;
  final bool isPublicCatalog;
}

/// Aggregated result of a Playlist Builder candidate search.
class PlaylistSearchResult {
  const PlaylistSearchResult({
    required this.candidates,
    this.errors = const [],
    this.usedPublicAppleCatalog = false,
  });

  final List<PlaylistCandidate> candidates;
  final List<String> errors;
  final bool usedPublicAppleCatalog;
}
