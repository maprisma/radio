import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_core_kit/process.dart' show readBoundedText;
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/update.dart';
import 'package:path/path.dart' as p;

import 'ask_ai_view.dart';
import 'earth_globe.dart';
import 'favorites_panel.dart';
import 'help_page.dart';
import 'knowledge_pools_view.dart';
import 'library_view.dart';
import 'live_caption_strip.dart';
import 'now_playing_bar.dart';
import 'osm_map.dart';
import 'podcasts_view.dart';
import 'programme_answer_card.dart';
import 'programme_dialog.dart';
import 'radio_model.dart';
import 'schedule_editor.dart';
import 'schedule_page.dart';
import 'scroll_row.dart';
import 'settings_page.dart';
import 'station_badge.dart';
import 'station_drawer.dart';
import 'station_menu.dart';
import 'streaming/streaming_view.dart';
import 'theme.dart';
import 'topic_search_view.dart';
import 'up_next_panel.dart';
import 'widget_background.dart';
import 'widget_player_view.dart';

enum _RightPanelMode { stations, queue, favorites }

/// Main Maprisma Audio Atlas workspace: responsive Navigation Rail, contextual
/// workspace header (Explore 3D/2D/List + Region + Genre), optional single
/// right-hand context panel (Stations / Up Next / Favorites), beacon preview
/// card, and persistent LiveCaptionStrip + NowPlayingBar across all views.
class RadioHome extends StatefulWidget {
  const RadioHome({
    super.key,
    required this.model,
    required this.settings,
    required this.onSetting,
    this.windowVisible = true,
    this.playerTheme,
    this.updater,
    this.onViewModeChanged,
    this.onSnapWidgetSize,
    this.words = const [],
  });

  final RadioModel model;
  final Map<String, dynamic> settings;
  final void Function(String key, Object? value) onSetting;
  final bool windowVisible;
  final ThemeData? playerTheme;
  final Updater? updater;
  final ValueChanged<String>? onViewModeChanged;
  final void Function(int width, int height)? onSnapWidgetSize;
  final List<String> words;

  @override
  State<RadioHome> createState() => RadioHomeState();
}

class RadioHomeState extends State<RadioHome> {
  final _globeKey = GlobalKey(debugLabel: 'earth-globe');
  final _osmKey = GlobalKey(debugLabel: 'osm-map');
  final _favPanelKey = GlobalKey(debugLabel: 'favorites-panel');
  final _widgetPlayerKey = GlobalKey<WidgetPlayerViewState>(debugLabel: 'widget-player');
  final _globeController = EarthGlobeController();
  final _osmController = OsmMapController();
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'explore-search');
  final _widgetSearchFocus = FocusNode(debugLabel: 'widget-search');
  final _topicSearchFocus = FocusNode(debugLabel: 'topic-search');
  final _podcastSearchFocus = FocusNode(debugLabel: 'podcast-search');
  final _librarySearchFocus = FocusNode(debugLabel: 'library-search');
  int _librarySearchTrigger = 0;

  bool _showSettings = false;
  String? _settingsInitialCategory;
  bool _showSchedule = false;
  bool _showHelp = false;
  bool _smallView = false;
  bool _widgetView = false;
  bool _returnToWidgetAfterOverlay = false;
  int _smallTab = 0; // 0 = Favorites, 1 = Stations, 2 = Up Next
  bool _liveCaptionHidden = false;
  _RightPanelMode? _rightPanel;
  double _rightPanelWidth = 332.0;
  int _askAiPromptTrigger = 0;
  String _lastMapViewId = 'atlas';
  String _last2dViewId = 'world';
  RadioStation? _previewStation;

  bool get _hideMap => widget.settings['hide_map'] == true;

  @override
  void initState() {
    super.initState();
    String? wordMode;
    for (var i = 0; i < widget.words.length; i++) {
      final w = widget.words[i];
      if (w == '--widget') {
        wordMode = 'widget';
      } else if (w == '--full') {
        wordMode = 'full';
      } else if (w == '--view' && i + 1 < widget.words.length) {
        final v = widget.words[i + 1].trim().toLowerCase();
        if (v == 'widget' || v == 'small' || v == 'full') {
          wordMode = v;
        }
        i++;
      }
    }
    final defaultView = wordMode ?? (widget.settings['default_view'] as String?);
    if (defaultView == 'widget') {
      _widgetView = true;
    } else if (defaultView == 'small' ||
        (defaultView == null && widget.settings['start_small_view'] == true)) {
      _smallView = true;
    }
    widget.model.setWidgetViewActive(_widgetView);
    if (widget.settings['drawer_open'] == true) {
      _rightPanel = _RightPanelMode.stations;
    }
    final savedRightW = widget.settings['right_width'];
    if (savedRightW is num && savedRightW >= 220 && savedRightW <= 640) {
      _rightPanelWidth = savedRightW.toDouble();
    }
    final savedView = widget.settings['last_view'] as String?;
    if (savedView != null && savedView != widget.model.activeViewId) {
      final view = viewTabFromId(savedView);
      if (!view.isAskAi || widget.settings['ai_enabled'] != false) {
        widget.model.setActiveView(view.id);
        if (!view.isNonMap) {
          _lastMapViewId = view.id;
          if (!view.isGlobe) {
            _last2dViewId = view.id;
            _osmController.jumpTo(view.centerLat, view.centerLon, view.osmZoom);
          }
        }
      }
    }
    widget.model.onAutoStepStation = (st) {
      if (mounted) _flyToStation(st, globeMinZoom: 1.9);
    };
    widget.model.addListener(_onModelChanged);
    HardwareKeyboard.instance.addHandler(_onKey);
    _syncExternalMediaPolling();
  }

  void _syncExternalMediaPolling() {
    final isMusic = widget.model.effectiveActiveView(widget.settings).isMusic;
    widget.model.setExternalMediaPolling(
      widget.windowVisible &&
          !_showSettings &&
          !_showSchedule &&
          !_showHelp &&
          (_widgetView || isMusic),
    );
  }

  @override
  void didUpdateWidget(covariant RadioHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.windowVisible != widget.windowVisible) {
      _syncExternalMediaPolling();
    }
  }

  @override
  void dispose() {
    widget.model.setExternalMediaPolling(false);
    HardwareKeyboard.instance.removeHandler(_onKey);
    widget.model.onAutoStepStation = null;
    widget.model.removeListener(_onModelChanged);
    widget.model.setWidgetViewActive(false);
    _globeController.dispose();
    _osmController.dispose();
    _searchController.dispose();
    _searchFocus.dispose();
    _widgetSearchFocus.dispose();
    _topicSearchFocus.dispose();
    _podcastSearchFocus.dispose();
    _librarySearchFocus.dispose();
    super.dispose();
  }

  void _onModelChanged() {
    if (mounted) setState(() {});
  }

  bool get _isRightPanelVisible {
    if (_smallView || _widgetView) return false;
    if (_showHelp || _showSettings || _showSchedule) {
      return _rightPanel == _RightPanelMode.queue;
    }
    if (_rightPanel == null) return false;
    final mapHiddenOrNonMap =
        _hideMap || widget.model.effectiveActiveView(widget.settings).isNonMap;
    return !(mapHiddenOrNonMap && _rightPanel == _RightPanelMode.stations);
  }

  /// Used by Maprisma's EscFallback (rule 5a): close topmost layer before hiding window.
  bool get hasSidePage =>
      _showHelp ||
      _showSettings ||
      _showSchedule ||
      _previewStation != null ||
      _isRightPanelVisible ||
      widget.model.filter.query.isNotEmpty ||
      (_widgetView &&
          (_widgetSearchFocus.hasFocus ||
              (_widgetPlayerKey.currentState?.hasOpenOverlay ?? false)));

  void _closeOverlayReturningIfWidget(void Function() clearOverlay) {
    final restoreWidget = _returnToWidgetAfterOverlay;
    setState(() {
      clearOverlay();
      if (restoreWidget) {
        _widgetView = true;
        _smallView = false;
        _returnToWidgetAfterOverlay = false;
      }
    });
    if (restoreWidget) {
      widget.model.setWidgetViewActive(true);
      _syncExternalMediaPolling();
      widget.onViewModeChanged?.call('widget');
    }
  }

  void back() {
    if (_widgetView &&
        (_widgetPlayerKey.currentState?.closeOpenOverlay() ?? false)) {
      return;
    }
    if (_showHelp) {
      _closeOverlayReturningIfWidget(() => _showHelp = false);
      return;
    }
    if (_showSettings) {
      _closeOverlayReturningIfWidget(() => _showSettings = false);
      return;
    }
    if (_showSchedule) {
      _closeOverlayReturningIfWidget(() => _showSchedule = false);
      return;
    }
    if (_previewStation != null) {
      setState(() => _previewStation = null);
      return;
    }
    if (_isRightPanelVisible) {
      final wasStations = _rightPanel == _RightPanelMode.stations;
      setState(() => _rightPanel = null);
      if (wasStations) {
        widget.model.selectCluster(null);
        widget.onSetting('drawer_open', false);
      }
      return;
    }
    if (widget.model.filter.query.isNotEmpty) {
      _searchController.clear();
      widget.model.setSearchQuery('');
      if (_widgetView) {
        widget.model.setPodcastQuery('');
        _widgetSearchFocus.unfocus();
      }
      return;
    }
    if (_widgetView && _widgetSearchFocus.hasFocus) {
      _widgetSearchFocus.unfocus();
    }
  }

  void resetForClose() {
    if (_showHelp || _showSettings || _showSchedule || _previewStation != null) {
      setState(() {
        _showHelp = false;
        _showSettings = false;
        _showSchedule = false;
        _previewStation = null;
      });
    }
  }

  void _applyViewMode(String mode) {
    final lower = mode.trim().toLowerCase();
    final nextMode = lower == 'widget'
        ? 'widget'
        : (lower == 'small' ? 'small' : 'full');
    setState(() {
      _showHelp = false;
      _showSettings = false;
      _showSchedule = false;
      _previewStation = null;
      _returnToWidgetAfterOverlay = false;
      if (nextMode == 'widget') {
        _widgetView = true;
        _smallView = false;
      } else if (nextMode == 'small') {
        _smallView = true;
        _widgetView = false;
      } else {
        _widgetView = false;
        _smallView = false;
      }
    });
    widget.model.setWidgetViewActive(_widgetView);
    _syncExternalMediaPolling();
    widget.onViewModeChanged?.call(nextMode);
  }

  void openWords(List<String> words) {
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      if (w == '--page' && i + 1 < words.length) {
        if (words[i + 1] == 'settings') {
          _openSettingsCategory(null);
        } else if (words[i + 1] == 'schedule') {
          openSchedulePage();
        }
      } else if (w == '--view' && i + 1 < words.length) {
        _applyViewMode(words[i + 1]);
        i++;
      } else if (w == '--widget') {
        _applyViewMode('widget');
      } else if (w == '--full') {
        _applyViewMode('full');
      }
    }
  }

  void _openSettingsCategory(String? category) {
    final fromWidget = _widgetView;
    setState(() {
      _returnToWidgetAfterOverlay = fromWidget || _returnToWidgetAfterOverlay;
      _smallView = false;
      _widgetView = false;
      _showHelp = false;
      _showSchedule = false;
      _settingsInitialCategory = category;
      _showSettings = true;
    });
    if (fromWidget) {
      widget.model.setWidgetViewActive(false);
      widget.onViewModeChanged?.call('full');
    }
  }

  bool _isTextInputFocused() {
    final primary = FocusManager.instance.primaryFocus;
    final ctx = primary?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool _isActionControlFocused() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is ButtonStyleButton ||
        ctx.widget is InkWell ||
        ctx.widget is RawChip ||
        ctx.widget is ListTile ||
        ctx.widget is Switch ||
        ctx.widget is Checkbox ||
        ctx.widget is Radio ||
        ctx.widget is DropdownButton ||
        ctx.widget is PopupMenuButton ||
        ctx.widget is MenuAnchor ||
        ctx.findAncestorWidgetOfExactType<ButtonStyleButton>() != null ||
        ctx.findAncestorWidgetOfExactType<RawChip>() != null ||
        ctx.findAncestorWidgetOfExactType<Switch>() != null ||
        ctx.findAncestorWidgetOfExactType<Checkbox>() != null ||
        ctx.findAncestorWidgetOfExactType<ListTile>() != null ||
        ctx.findAncestorWidgetOfExactType<DropdownButton>() != null ||
        ctx.findAncestorWidgetOfExactType<PopupMenuButton>() != null ||
        ctx.findAncestorWidgetOfExactType<MenuAnchor>() != null;
  }

  bool _isSliderFocused() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is Slider ||
        ctx.findAncestorWidgetOfExactType<Slider>() != null;
  }

  bool _isWidgetExternalFocused() {
    if (!_widgetView) return false;
    final pb = widget.model.playback;
    final localBusy =
        pb.isActive ||
        pb.status == PlaybackStatus.connecting ||
        pb.status == PlaybackStatus.buffering;
    if (localBusy) return false;
    final ext = widget.model.externalMedia;
    if (ext == null) return false;
    final hasLocal = pb.station != null || pb.contribution != null;
    return ext.isPlaying || !hasLocal || pb.status == PlaybackStatus.stopped;
  }

  MapSkin _activeSkin(Brightness brightness) {
    final pref = widget.settings['map_skin'] as String? ?? 'auto';
    return mapSkinFromId(
      pref == 'auto' ? null : pref,
      preferDark: brightness == Brightness.dark,
    );
  }

  void _selectView(String viewId, {bool animate = true}) {
    final view = viewTabFromId(viewId);
    if (view.isAskAi && !widget.model.effectiveAiEnabled(widget.settings)) {
      return;
    }
    final wasNonOsm =
        widget.model.activeView.isGlobe || widget.model.activeView.isNonMap;
    final wasWidget = _widgetView;
    setState(() {
      _smallView = false;
      _widgetView = false;
      _showSettings = false;
      _showSchedule = false;
      _showHelp = false;
      _previewStation = null;
      if (!view.isNonMap) {
        _lastMapViewId = view.id;
        if (!view.isGlobe) {
          _last2dViewId = view.id;
        }
      }
    });
    widget.model.setWidgetViewActive(false);
    widget.model.setActiveView(view.id);
    widget.onSetting('last_view', view.id);
    _syncExternalMediaPolling();
    if (wasWidget) {
      widget.onViewModeChanged?.call('full');
    }
    if (!view.isGlobe && !view.isNonMap) {
      final skin = _activeSkin(Theme.of(context).brightness);
      if (animate && !wasNonOsm) {
        _osmController.flyTo(
          view.centerLat,
          view.centerLon,
          zoom: view.osmZoom,
          maxZoom: skin.maxZoom.toDouble(),
        );
      } else {
        _osmController.jumpTo(
          view.centerLat,
          view.centerLon,
          view.osmZoom,
          maxZoom: skin.maxZoom.toDouble(),
        );
      }
    }
  }

  void _openExplore() {
    _selectView(_lastMapViewId);
  }

  void _setExploreMode(String mode) {
    if (mode == 'list') {
      setState(() {
        _previewStation = null;
        if (_rightPanel == _RightPanelMode.stations) {
          _rightPanel = null;
        }
      });
      widget.onSetting('hide_map', true);
      if (widget.model.activeView.isNonMap) {
        _selectView(_lastMapViewId);
      }
      return;
    }
    widget.onSetting('hide_map', false);
    if (mode == 'atlas') {
      _selectView('atlas');
    } else {
      _selectView(_last2dViewId);
    }
  }

  void _toggleRightPanel(_RightPanelMode mode) {
    setState(() {
      if (_rightPanel == mode) {
        _rightPanel = null;
        if (mode == _RightPanelMode.stations) {
          widget.model.selectCluster(null);
          widget.onSetting('drawer_open', false);
        }
      } else {
        _rightPanel = mode;
        if (mode == _RightPanelMode.stations) {
          widget.onSetting('drawer_open', true);
        }
      }
    });
  }

  void _openQueuePanel() {
    if (_smallView) {
      setState(() => _smallTab = 2);
      return;
    }
    setState(() {
      _rightPanel = _RightPanelMode.queue;
    });
  }

  void _toggleTranslationButton() {
    if (widget.model.liveTranslationActive && _liveCaptionHidden) {
      setState(() => _liveCaptionHidden = false);
      return;
    }
    if (!widget.model.liveTranslationActive) {
      setState(() => _liveCaptionHidden = false);
    }
    widget.model.toggleLiveTranslation();
  }

  void _focusContextualSearch() {
    if (_widgetView) {
      _widgetSearchFocus.requestFocus();
      return;
    }
    if (_smallView) {
      setState(() => _smallTab = 1);
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _searchFocus.requestFocus(),
      );
      return;
    }
    if (_showSettings || _showSchedule || _showHelp) {
      setState(() {
        _showSettings = false;
        _showSchedule = false;
        _showHelp = false;
      });
      _openExplore();
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _searchFocus.requestFocus(),
      );
      return;
    }
    final view = widget.model.effectiveActiveView(widget.settings);
    if (view.isTopics) {
      _topicSearchFocus.requestFocus();
    } else if (view.isPodcasts) {
      _podcastSearchFocus.requestFocus();
    } else if (view.isLibrary) {
      setState(() => _librarySearchTrigger++);
    } else if (!view.isNonMap) {
      _searchFocus.requestFocus();
    } else {
      _openExplore();
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _searchFocus.requestFocus(),
      );
    }
  }

  void _resetAllStationFilters() {
    _searchController.clear();
    widget.model.clearFilters();
  }

  void _clearQueueWithUndo() {
    final snapshot = widget.model.clearTopicQueueWithUndo();
    if (snapshot.isEmpty || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(trf('Cleared {0} item(s) from Up Next', [snapshot.length])),
          action: SnackBarAction(
            label: tr('Undo'),
            onPressed: () => widget.model.restoreTopicQueue(snapshot),
          ),
        ),
      );
  }

  void _openAskAi({RadioAiCategory? category, String? prompt}) {
    if (!widget.model.effectiveAiEnabled(widget.settings)) return;
    if (category != null) {
      widget.model.setAiCategory(category);
    }
    if (prompt != null && prompt.isNotEmpty) {
      widget.model.setAiDraft(prompt);
    }
    setState(() => _askAiPromptTrigger++);
    _selectView('ask_ai');
  }

  void _askAiAboutNowPlaying() {
    _openAskAi(
      category: RadioAiCategory.nowPlaying,
      prompt: tr('Tell me about what is currently playing'),
    );
  }

  void _runAiTopicAction(RadioAiTopicAction action) {
    widget.model.applyAiTopicAction(action);
    widget.onSetting('last_view', 'topics');
  }

  void _runAiPodcastAction(RadioAiPodcastAction action) {
    widget.model.applyAiPodcastAction(action);
    widget.onSetting('last_view', 'podcasts');
  }

  void _runAiStationAction(RadioAiStationAction action) {
    _searchController.value = TextEditingValue(
      text: action.query,
      selection: TextSelection.collapsed(offset: action.query.length),
    );
    widget.model.applyAiStationAction(action);
    widget.onSetting('last_view', 'atlas');
    setState(() {
      _lastMapViewId = 'atlas';
      if (!_hideMap) {
        _rightPanel = _RightPanelMode.stations;
      }
    });
  }

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    final keys = HardwareKeyboard.instance;
    final logical = event.logicalKey;

    if (keys.isControlPressed && !keys.isAltPressed && !keys.isMetaPressed) {
      if (logical == LogicalKeyboardKey.keyF) {
        _focusContextualSearch();
        return true;
      }
      if (logical == LogicalKeyboardKey.digit0) {
        if (widget.model.effectiveAiEnabled(widget.settings)) {
          _selectView('ask_ai');
          return true;
        }
        return false;
      }
      if (logical == LogicalKeyboardKey.digit1) {
        _openExplore();
        return true;
      }
      if (logical == LogicalKeyboardKey.digit2) {
        _selectView('library');
        return true;
      }
      if (logical == LogicalKeyboardKey.digit3) {
        _selectView('topics');
        return true;
      }
      if (logical == LogicalKeyboardKey.digit4) {
        _selectView('podcasts');
        return true;
      }
      if (logical == LogicalKeyboardKey.digit5) {
        _selectView('pools');
        return true;
      }
      if (logical == LogicalKeyboardKey.digit6) {
        openSchedulePage();
        return true;
      }
      if (logical == LogicalKeyboardKey.digit7) {
        _selectView('music');
        return true;
      }
      return false;
    }

    if (_showSettings || _showSchedule || _showHelp) return false;

    if (keys.isAltPressed && !keys.isControlPressed && !keys.isMetaPressed) {
      if (logical == LogicalKeyboardKey.arrowLeft) {
        unawaited(_stepTransport(-1));
        return true;
      }
      if (logical == LogicalKeyboardKey.arrowRight) {
        unawaited(_stepTransport(1));
        return true;
      }
    }

    if (keys.isControlPressed || keys.isAltPressed || keys.isMetaPressed) {
      return false;
    }
    if (_isTextInputFocused()) return false;

    final activeView = widget.model.effectiveActiveView(widget.settings);
    final isGlobe = activeView.isGlobe;
    final isNonMap = activeView.isNonMap || _hideMap || _widgetView || _smallView;
    final skin = _activeSkin(Theme.of(context).brightness);
    final maxOsmZ = skin.maxZoom.toDouble();

    if (logical == LogicalKeyboardKey.f1 || event.character == '?') {
      final wasWidget = _widgetView;
      final wasFloating = _widgetView || _smallView;
      if (wasFloating) {
        if (wasWidget) widget.model.setWidgetViewActive(false);
        widget.onViewModeChanged?.call('full');
      }
      setState(() {
        if (wasWidget) _returnToWidgetAfterOverlay = true;
        _smallView = false;
        _widgetView = false;
        _showSettings = false;
        _showSchedule = false;
        _showHelp = true;
      });
      return true;
    }
    if (event.character == '/' ||
        (logical == LogicalKeyboardKey.slash && !keys.isShiftPressed)) {
      _focusContextualSearch();
      return true;
    }
    if (logical == LogicalKeyboardKey.space) {
      if (_isActionControlFocused()) return false;
      if (_widgetView) {
        final pb = widget.model.playback;
        final localBusy =
            pb.isActive ||
            pb.status == PlaybackStatus.connecting ||
            pb.status == PlaybackStatus.buffering;
        final ext = !localBusy ? widget.model.externalMedia : null;
        final hasLocal = pb.station != null || pb.contribution != null;
        final extFocused =
            ext != null &&
            (ext.isPlaying || !hasLocal || pb.status == PlaybackStatus.stopped);
        if (extFocused) {
          unawaited(widget.model.externalPlayPause());
        } else if (localBusy) {
          unawaited(widget.model.togglePlayPause());
        } else if (hasLocal) {
          unawaited(widget.model.resumePlayback());
        } else if (widget.model.favorites.isNotEmpty) {
          unawaited(widget.model.playFavoriteBySlot(0));
        } else if (widget.model.favoritePodcasts.isNotEmpty) {
          unawaited(
            widget.model.playFavoritePodcast(
              widget.model.favoritePodcasts.first,
            ),
          );
        } else if (widget.model.resumableEpisodes.isNotEmpty) {
          final ep = widget.model.resumableEpisodes.first.toContribution();
          if (ep != null) unawaited(widget.model.playContribution(ep));
        }
        return true;
      }
      unawaited(widget.model.togglePlayPause());
      return true;
    }
    if (logical == LogicalKeyboardKey.keyS && !keys.isShiftPressed) {
      unawaited(widget.model.stopPlayback());
      return true;
    }
    if (logical == LogicalKeyboardKey.keyM && !keys.isShiftPressed) {
      unawaited(widget.model.toggleMute());
      return true;
    }
    if (logical == LogicalKeyboardKey.keyR && !keys.isShiftPressed) {
      unawaited(_surpriseMe());
      return true;
    }
    if (logical == LogicalKeyboardKey.keyC && !keys.isShiftPressed) {
      unawaited(_copyActiveTrack());
      return true;
    }
    if (logical == LogicalKeyboardKey.keyX && !keys.isShiftPressed) {
      if (!widget.model.playback.isOnDemand) {
        _toggleScanMode();
        return true;
      }
    }
    if (logical == LogicalKeyboardKey.keyT && !keys.isShiftPressed) {
      _cycleSleepTimer();
      return true;
    }
    if (logical == LogicalKeyboardKey.keyB &&
        !keys.isShiftPressed &&
        !isGlobe &&
        !isNonMap) {
      final showBorders = widget.settings['show_borders'] != false;
      widget.onSetting('show_borders', !showBorders);
      return true;
    }
    if (!isNonMap &&
        (logical == LogicalKeyboardKey.digit0 ||
            logical == LogicalKeyboardKey.numpad0 ||
            logical == LogicalKeyboardKey.home)) {
      _resetView(isGlobe: isGlobe, activeView: activeView, maxOsmZ: maxOsmZ);
      return true;
    }
    if (logical == LogicalKeyboardKey.bracketLeft ||
        (logical == LogicalKeyboardKey.keyP && !keys.isShiftPressed)) {
      unawaited(_stepTransport(-1));
      return true;
    }
    if (logical == LogicalKeyboardKey.bracketRight ||
        (logical == LogicalKeyboardKey.keyN && !keys.isShiftPressed)) {
      unawaited(_stepTransport(1));
      return true;
    }
    if (logical == LogicalKeyboardKey.keyF && !keys.isShiftPressed) {
      final active = widget.model.playback.station;
      if (active != null && !widget.model.playback.isOnDemand) {
        _toggleFavoriteWithUndo(active);
        return true;
      }
    }
    if (!isNonMap &&
        (event.character == '+' ||
            logical == LogicalKeyboardKey.equal ||
            logical == LogicalKeyboardKey.add ||
            logical == LogicalKeyboardKey.numpadAdd)) {
      if (isGlobe) {
        _globeController.zoomBy(1.25);
      } else {
        _osmController.zoomBy(1.0, maxZoom: maxOsmZ);
      }
      return true;
    }
    if (!isNonMap &&
        (event.character == '-' ||
            logical == LogicalKeyboardKey.minus ||
            logical == LogicalKeyboardKey.numpadSubtract)) {
      if (isGlobe) {
        _globeController.zoomBy(1 / 1.25);
      } else {
        _osmController.zoomBy(-1.0, maxZoom: maxOsmZ);
      }
      return true;
    }
    if (logical == LogicalKeyboardKey.arrowLeft) {
      if (_isSliderFocused() ||
          (_widgetView &&
              (_isActionControlFocused() ||
                  (_widgetPlayerKey.currentState?.hasOpenOverlay ?? false)))) {
        return false;
      }
      if (isNonMap) {
        if (_widgetView && _isWidgetExternalFocused()) {
          unawaited(widget.model.externalPrevious());
          return true;
        }
        if (widget.model.playback.isOnDemand) {
          unawaited(widget.model.seekRelative(-15.0));
          return true;
        }
        if (_widgetView) {
          unawaited(widget.model.stepStation(-1));
          return true;
        }
        return false;
      }
      if (isGlobe) {
        _globeController.nudge(0, -14);
      } else {
        _osmController.nudge(90, 0);
      }
      return true;
    }
    if (logical == LogicalKeyboardKey.arrowRight) {
      if (_isSliderFocused() ||
          (_widgetView &&
              (_isActionControlFocused() ||
                  (_widgetPlayerKey.currentState?.hasOpenOverlay ?? false)))) {
        return false;
      }
      if (isNonMap) {
        if (_widgetView && _isWidgetExternalFocused()) {
          unawaited(widget.model.externalNext());
          return true;
        }
        if (widget.model.playback.isOnDemand) {
          unawaited(
            widget.model.seekRelative(_widgetView ? 30.0 : 15.0),
          );
          return true;
        }
        if (_widgetView) {
          unawaited(widget.model.stepStation(1));
          return true;
        }
        return false;
      }
      if (isGlobe) {
        _globeController.nudge(0, 14);
      } else {
        _osmController.nudge(-90, 0);
      }
      return true;
    }
    if (logical == LogicalKeyboardKey.arrowUp) {
      if (_isSliderFocused() ||
          (_widgetView &&
              (_isActionControlFocused() ||
                  (_widgetPlayerKey.currentState?.hasOpenOverlay ?? false)))) {
        return false;
      }
      if (_widgetView) {
        final pb = widget.model.playback;
        if (pb.muted) {
          unawaited(widget.model.toggleMute());
        }
        unawaited(
          widget.model.setVolume((pb.volume + 5.0).clamp(0.0, 100.0)),
        );
        return true;
      }
      if (!isNonMap) {
        if (isGlobe) {
          _globeController.nudge(12, 0);
        } else {
          _osmController.nudge(0, 90);
        }
        return true;
      }
    }
    if (logical == LogicalKeyboardKey.arrowDown) {
      if (_isSliderFocused() ||
          (_widgetView &&
              (_isActionControlFocused() ||
                  (_widgetPlayerKey.currentState?.hasOpenOverlay ?? false)))) {
        return false;
      }
      if (_widgetView) {
        final pb = widget.model.playback;
        unawaited(
          widget.model.setVolume((pb.volume - 5.0).clamp(0.0, 100.0)),
        );
        return true;
      }
      if (!isNonMap) {
        if (isGlobe) {
          _globeController.nudge(-12, 0);
        } else {
          _osmController.nudge(0, -90);
        }
        return true;
      }
    }

    if (!keys.isShiftPressed) {
      const digits = [
        LogicalKeyboardKey.digit1,
        LogicalKeyboardKey.digit2,
        LogicalKeyboardKey.digit3,
        LogicalKeyboardKey.digit4,
        LogicalKeyboardKey.digit5,
        LogicalKeyboardKey.digit6,
        LogicalKeyboardKey.digit7,
        LogicalKeyboardKey.digit8,
        LogicalKeyboardKey.digit9,
      ];
      const numpadDigits = [
        LogicalKeyboardKey.numpad1,
        LogicalKeyboardKey.numpad2,
        LogicalKeyboardKey.numpad3,
        LogicalKeyboardKey.numpad4,
        LogicalKeyboardKey.numpad5,
        LogicalKeyboardKey.numpad6,
        LogicalKeyboardKey.numpad7,
        LogicalKeyboardKey.numpad8,
        LogicalKeyboardKey.numpad9,
      ];
      var digitIdx = digits.indexOf(logical);
      if (digitIdx < 0) digitIdx = numpadDigits.indexOf(logical);
      if (digitIdx >= 0) {
        unawaited(_playFavoriteSlot(digitIdx));
        return true;
      }
    }

    return false;
  }

  void _resetView({
    required bool isGlobe,
    required ContinentView activeView,
    required double maxOsmZ,
  }) {
    if (isGlobe) {
      _globeController.resetView();
    } else {
      _osmController.flyTo(
        activeView.centerLat,
        activeView.centerLon,
        zoom: activeView.osmZoom,
        maxZoom: maxOsmZ,
      );
    }
  }

  Future<void> _stepTransport(int delta) async {
    if (widget.model.playback.isOnDemand) {
      await widget.model.stepQueue(delta);
      return;
    }
    final picked = await widget.model.stepStation(delta);
    if (!mounted || picked == null) return;
    if (!_smallView &&
        !_widgetView &&
        !_hideMap &&
        !_showSettings &&
        !_showSchedule &&
        !_showHelp &&
        !widget.model.effectiveActiveView(widget.settings).isNonMap) {
      _flyToStation(picked, globeMinZoom: 1.9);
    }
  }

  Future<void> _copyActiveTrack() async {
    final snap = widget.model.playback;
    final st = snap.station;
    if (st == null) return;
    final text = snap.streamTitle.isNotEmpty
        ? snap.streamTitle
        : st.displayName;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    final clipped = text.length > 48 ? '${text.substring(0, 48)}…' : text;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(trf('Copied: {0}', [clipped])),
        ),
      );
  }

  Future<void> _copyStreamUrl(RadioStation station) async {
    if (!isSafeStreamUrl(station.streamUrl)) return;
    await Clipboard.setData(ClipboardData(text: station.streamUrl));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(tr('Stream URL copied')),
        ),
      );
  }

  void _toggleFavoriteWithUndo(RadioStation station) {
    if (widget.model.isFavorite(station.uuid)) {
      final removed = widget.model.removeFavorite(station.uuid);
      if (removed != null) _onFavoriteRemoved(removed.$1, removed.$2);
    } else {
      widget.model.toggleFavorite(station);
    }
  }

  late final StationMenuActions _stationMenu = StationMenuActions(
    isFavorite: (uuid) => widget.model.isFavorite(uuid),
    onPlay: _playAndFly,
    onProgramme: (st) => unawaited(openProgramme(st)),
    onSchedule: (st) => unawaited(openScheduleEditor(station: st)),
    onShowOnMap: _flyOnly,
    onToggleFavorite: _toggleFavoriteWithUndo,
    onOpenWebsite: (st) => unawaited(_openWebsite(st)),
    onCopyStreamUrl: (st) => unawaited(_copyStreamUrl(st)),
    onRename: (st) => unawaited(
      showRenameFavoriteDialog(context, widget.model, _favoriteSnapshot(st)),
    ),
    onSetGroup: (st) => unawaited(
      showSetGroupDialog(context, widget.model, _favoriteSnapshot(st)),
    ),
  );

  RadioStation _favoriteSnapshot(RadioStation st) {
    for (final f in widget.model.favorites) {
      if (f.uuid == st.uuid) return f;
    }
    return st;
  }

  void _exitSmallView() {
    if (!_smallView) return;
    setState(() => _smallView = false);
    widget.onViewModeChanged?.call('full');
  }

  void openSchedulePage() {
    final fromWidget = _widgetView;
    final fromSmall = _smallView;
    setState(() {
      _returnToWidgetAfterOverlay = fromWidget || _returnToWidgetAfterOverlay;
      _smallView = false;
      _widgetView = false;
      _showHelp = false;
      _showSettings = false;
      _showSchedule = true;
    });
    if (fromWidget || fromSmall) {
      if (fromWidget) widget.model.setWidgetViewActive(false);
      widget.onViewModeChanged?.call('full');
    }
  }

  Future<ScheduleEntry?> openScheduleEditor({
    RadioStation? station,
    ScheduleEntry? entry,
    ScheduleEntry? prefill,
  }) async {
    final saved = await showScheduleEditor(
      context,
      widget.model,
      station: station,
      entry: entry,
      prefill: prefill,
    );
    if (saved != null && mounted && !_showSchedule) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              trf('Start scheduled: {0}', [
                saved.nextFireEpoch > 0
                    ? '${saved.station.displayName} · ${formatLocalHm(saved.nextFireEpoch, widget.model.scheduleZone)}'
                    : saved.station.displayName,
              ]),
            ),
            action: SnackBarAction(
              label: tr('Open schedule'),
              onPressed: openSchedulePage,
            ),
          ),
        );
    }
    return saved;
  }

  void _deleteScheduleWithUndo(ScheduleEntry entry) {
    final removed = widget.model.removeSchedule(entry.id);
    if (removed == null) {
      final error = widget.model.scheduleError;
      if (error != null) _showToast(error);
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            trf('Deleted start: {0}', [removed.$2.station.displayName]),
          ),
          action: SnackBarAction(
            label: tr('Undo'),
            onPressed: () =>
                widget.model.restoreSchedule(removed.$1, removed.$2),
          ),
        ),
      );
  }

  Future<void> openProgramme(RadioStation station) async {
    final choice = await showProgrammeDialog(context, widget.model, station);
    if (!mounted) return;
    switch (choice) {
      case ProgrammeDialogAction.openSchedule:
        openSchedulePage();
      case ProgrammeDialogAction.scheduleStart:
        await openScheduleEditor(station: station);
      case ProgrammeDialogAction.openWebsite:
        await _openWebsite(station);
      case null:
        break;
    }
  }

  void flyToStation(RadioStation station) =>
      _flyToStation(station, globeMinZoom: 1.9);

  bool get _isOnVisibleMap =>
      !_smallView &&
      !_widgetView &&
      !_hideMap &&
      !_showSettings &&
      !_showSchedule &&
      !_showHelp &&
      !widget.model.effectiveActiveView(widget.settings).isNonMap;

  void flyToStationIfOnMap(RadioStation station) {
    if (_isOnVisibleMap) {
      _flyToStation(station, globeMinZoom: 1.9);
    }
  }

  void _flyToStation(RadioStation station, {double globeMinZoom = 1.9}) {
    if (!station.hasValidGeo) return;
    var view = widget.model.effectiveActiveView(widget.settings);
    if (view.isNonMap) {
      widget.model.setActiveView(_lastMapViewId);
      widget.onSetting('last_view', _lastMapViewId);
      view = widget.model.effectiveActiveView(widget.settings);
    }
    if (view.isGlobe) {
      _globeController.flyTo(
        station.lat!,
        station.lon!,
        zoom: math.max(_globeController.camera.zoom, globeMinZoom),
      );
    } else {
      if (widget.model.continentOnly &&
          continentViewIds.contains(view.id) &&
          continentViewIds.contains(station.continent) &&
          station.continent != view.id) {
        widget.model.setActiveView(station.continent);
        widget.onSetting('last_view', station.continent);
        _lastMapViewId = station.continent;
        _last2dViewId = station.continent;
      }
      final maxZ = _activeSkin(Theme.of(context).brightness).maxZoom.toDouble();
      _osmController.flyTo(
        station.lat!,
        station.lon!,
        zoom: math.max(_osmController.camera.zoom, 6.5).clamp(2.0, maxZ),
        maxZoom: maxZ,
      );
    }
  }

  Future<void> _playFavoriteSlot(int idx) async {
    final st = await widget.model.playFavoriteBySlot(idx);
    if (!mounted || st == null) return;
    if (_isOnVisibleMap) {
      _flyToStation(st, globeMinZoom: 1.8);
    }
  }

  void _playAndFly(RadioStation station) {
    setState(() => _previewStation = null);
    unawaited(widget.model.playStation(station));
    if (!_smallView &&
        !_widgetView &&
        !_hideMap &&
        !_showSettings &&
        !_showSchedule &&
        !_showHelp &&
        !widget.model.effectiveActiveView(widget.settings).isNonMap) {
      _flyToStation(station, globeMinZoom: 1.9);
    }
  }

  void _flyOnly(RadioStation station) {
    final wasFloating = _widgetView || _smallView;
    widget.model.setWidgetViewActive(false);
    setState(() {
      _smallView = false;
      _widgetView = false;
      _showSettings = false;
      _showSchedule = false;
      _showHelp = false;
      _previewStation = station;
    });
    if (wasFloating) widget.onViewModeChanged?.call('full');
    if (_hideMap) widget.onSetting('hide_map', false);
    if (widget.model.effectiveActiveView(widget.settings).isNonMap) {
      _selectView(_lastMapViewId);
    }
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _flyToStation(station, globeMinZoom: 2.2),
    );
  }

  Future<void> _openExternalUrl(String url) async {
    try {
      if (Platform.isWindows) {
        await Process.start('rundll32.exe', [
          'url.dll,FileProtocolHandler',
          url,
        ], mode: ProcessStartMode.detached);
      } else {
        await Process.start('xdg-open', [
          url,
        ], mode: ProcessStartMode.detached);
      }
    } on Object {
      // Ignore if browser opener is unavailable in headless/minimal environments.
    }
  }

  Future<void> _openWebsite(RadioStation station) async {
    final url = station.homepage.trim();
    if (!isSafeStreamUrl(url)) return;
    await _openExternalUrl(url);
  }

  Future<void> _openHttpsUrl(String url) async {
    final trimmed = url.trim();
    if (!isSafeHttpsUrl(trimmed)) return;
    await _openExternalUrl(trimmed);
  }

  late final ProgrammeAskActions _programmeActions = ProgrammeAskActions(
    openSchedule: openSchedulePage,
    editSchedule: (e) => unawaited(openScheduleEditor(entry: e)),
    newSchedule: ({prefill}) => unawaited(openScheduleEditor(prefill: prefill)),
    openProgramme: (st) => unawaited(openProgramme(st)),
    play: (st) => unawaited(widget.model.playStation(st)),
    toast: (message, {undo}) {
      if (undo == null) {
        _showToast(message);
        return;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(message),
            action: SnackBarAction(label: tr('Undo'), onPressed: undo),
          ),
        );
    },
  );

  void _showToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(duration: const Duration(seconds: 2), content: Text(message)),
      );
  }

  void _setSleepTimer(int minutes) {
    widget.model.setSleepTimer(minutes);
    if (minutes <= 0) {
      _showToast(tr('Sleep timer off'));
    } else {
      _showToast(trf('Sleep timer set for {0} min', [minutes]));
    }
  }

  void _cycleSleepTimer() {
    final left = widget.model.sleepSecondsLeft;
    if (left <= 0) {
      _setSleepTimer(15);
    } else if (left <= 15 * 60) {
      _setSleepTimer(30);
    } else if (left <= 30 * 60) {
      _setSleepTimer(60);
    } else if (left <= 60 * 60) {
      _setSleepTimer(90);
    } else {
      _setSleepTimer(0);
    }
  }

  void _toggleScanMode() {
    final willScan = !widget.model.scanActive;
    widget.model.toggleScanMode();
    _showToast(
      willScan ? tr('Scan mode started (12s)') : tr('Scan mode stopped'),
    );
  }

  void _onSortChanged(StationSortMode mode) {
    if (mode == StationSortMode.nearest) {
      final isGlobe = widget.model.activeView.isGlobe;
      final lat = isGlobe
          ? _globeController.camera.centerLatDeg
          : _osmController.camera.centerLat;
      final lon = isGlobe
          ? _globeController.camera.centerLonDeg
          : _osmController.camera.centerLon;
      widget.model.setSortMode(mode, centerLat: lat, centerLon: lon);
    } else {
      widget.model.setSortMode(mode);
    }
  }

  Future<void> _copySong(String title) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: trimmed));
    final clipped = trimmed.length > 48
        ? '${trimmed.substring(0, 48)}…'
        : trimmed;
    _showToast(trf('Copied: {0}', [clipped]));
  }

  Future<void> _lookupSong(String provider, String title) async {
    final url = lookupSongUrl(provider, title);
    if (!isSafeStreamUrl(url)) return;
    await _openExternalUrl(url);
  }

  String _musicExportPath(String fileName) {
    final home = userHome();
    if (home.isEmpty || home == '/' || home == r'C:\') {
      throw const FileSystemException('No home folder for the export');
    }
    final musicDir = Directory(p.join(home, 'Music'));
    final base = musicDir.existsSync() ? musicDir.path : home;
    return p.join(base, fileName);
  }

  void _exportSongsCsv() {
    final entries = widget.model.songLog;
    if (entries.isEmpty) return;
    try {
      final path = _musicExportPath('Maprisma Radio Songs.csv');
      exportSongsCsvFile(path, entries);
      _showToast(trf('Exported {0} songs to {1}', [entries.length, path]));
    } on Object {
      _showToast(tr('Export failed'));
    }
  }

  void _exportFavoritesM3u() {
    final favs = widget.model.favorites;
    if (favs.isEmpty) return;
    try {
      final path = _musicExportPath('Maprisma Radio Favorites.m3u');
      exportM3uFile(path, favs);
      _showToast(trf('Exported {0} favorites to {1}', [favs.length, path]));
    } on Object {
      _showToast(tr('Export failed'));
    }
  }

  void _exportFavoritesJson() {
    final favs = widget.model.favorites;
    if (favs.isEmpty) return;
    try {
      final path = _musicExportPath('Maprisma Radio Favorites.json');
      exportJsonFavoritesFile(path, favs);
      _showToast(trf('Exported {0} favorites to {1}', [favs.length, path]));
    } on Object {
      _showToast(tr('Export failed'));
    }
  }

  void _syncEarthRadioMap() {
    final incoming = loadEarthRadioMapFavorites();
    if (incoming.isEmpty) {
      _showToast(tr('No Earth Radio Map favorites found'));
      return;
    }
    final added = widget.model.importFavorites(incoming);
    if (added > 0) {
      _showToast(trf('Imported {0} favorites from Earth Radio Map', [added]));
    } else {
      _showToast(tr('All Earth Radio Map favorites are already saved'));
    }
  }

  Future<void> _showAddCustomStationDialog() async {
    final created = await showDialog<RadioStation>(
      context: context,
      builder: (_) => const _AddCustomStationDialog(),
    );
    if (created == null || !mounted) return;
    widget.model.importFavorites([created]);
    unawaited(widget.model.playStation(created));
    _showToast(trf('Added "{0}" to favorites', [created.displayName]));
  }

  Future<void> _showImportPlaylistDialog() async {
    final stations = await showDialog<List<RadioStation>>(
      context: context,
      builder: (_) => const _ImportPlaylistDialog(),
    );
    if (stations == null || stations.isEmpty || !mounted) return;
    final added = widget.model.importFavorites(stations);
    if (added > 0) {
      _showToast(trf('Imported {0} stations into favorites', [added]));
    } else {
      _showToast(tr('All stations in this playlist are already saved'));
    }
  }

  void _onPodcastHubTap(PodcastMapHub hub, GlobeCluster? overlappingCluster) {
    if (overlappingCluster != null) {
      unawaited(
        showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(tr('Choose location')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: const Icon(
                    Icons.podcasts_rounded,
                    color: Color(0xFFA78BFA),
                  ),
                  title: Text(hub.name),
                  subtitle: Text(hub.locationLabel),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _showPodcastHubSheet(hub);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.radio_rounded),
                  title: Text(overlappingCluster.primary.displayName),
                  subtitle: Text(
                    overlappingCluster.count > 1
                        ? trf('{0} stations', [overlappingCluster.count])
                        : overlappingCluster.primary.locationLabel,
                  ),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _onClusterTap(overlappingCluster);
                  },
                ),
              ],
            ),
          ),
        ),
      );
      return;
    }
    _showPodcastHubSheet(hub);
  }

  void _showPodcastHubSheet(PodcastMapHub hub) {
    unawaited(
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Row(
            children: [
              const Icon(
                Icons.podcasts_rounded,
                color: Color(0xFFA78BFA),
                size: 22,
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(hub.name)),
            ],
          ),
          content: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    hub.locationLabel,
                    style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                      color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  for (final show in hub.shows)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.rss_feed_rounded, size: 18),
                      title: Text(
                        show.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: show.author.isNotEmpty
                          ? Text(
                              show.author,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            )
                          : null,
                      trailing: const Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                      ),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        widget.model.setPodcastMode('shows');
                        _selectView('podcasts');
                        unawaited(widget.model.openPodcastShow(show));
                      },
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(tr('Close')),
            ),
          ],
        ),
      ),
    );
  }

  void _onClusterTap(GlobeCluster cluster) {
    if (cluster.count == 1) {
      final st = cluster.primary;
      widget.model.selectCluster(null);
      if (_previewStation?.uuid == st.uuid) {
        _playAndFly(st);
      } else {
        setState(() {
          _previewStation = st;
          // Close the right overlay panel so preview actions stay clickable on narrow windows.
          _rightPanel = null;
        });
      }
      return;
    }
    final view = widget.model.activeView;
    if (view.isGlobe) {
      _globeController.flyTo(
        cluster.lat,
        cluster.lon,
        zoom: math.max(_globeController.camera.zoom, 2.0),
      );
    } else {
      final maxZ = _activeSkin(Theme.of(context).brightness).maxZoom.toDouble();
      final nextZ = math.max(_osmController.camera.zoom + 1.4, 5.5);
      _osmController.flyTo(
        cluster.lat,
        cluster.lon,
        zoom: nextZ.clamp(2.0, maxZ),
        maxZoom: maxZ,
      );
    }
    setState(() {
      _previewStation = null;
      _rightPanel = _RightPanelMode.stations;
    });
    widget.model.selectCluster(cluster);
  }

  Future<void> _surpriseMe() async {
    final picked = await widget.model.playRandom();
    if (!mounted || picked == null) return;
    setState(() => _previewStation = null);
    if (!_hideMap && !widget.model.effectiveActiveView(widget.settings).isNonMap) {
      _flyToStation(picked, globeMinZoom: 2.1);
    }
  }

  void _onFavoriteRemoved(int index, RadioStation station) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            trf('Removed "{0}" from favorites', [station.displayName]),
          ),
          action: SnackBarAction(
            label: tr('Undo'),
            onPressed: () => widget.model.restoreFavorite(index, station),
          ),
        ),
      );
  }

  IconData _categoryIcon(RadioCategory cat) => switch (cat) {
    RadioCategory.all => Icons.public_rounded,
    RadioCategory.news => Icons.newspaper_rounded,
    RadioCategory.jazz => Icons.music_note_rounded,
    RadioCategory.rock => Icons.electric_bolt_rounded,
    RadioCategory.pop => Icons.auto_awesome_rounded,
    RadioCategory.classical => Icons.piano_rounded,
    RadioCategory.electronic => Icons.graphic_eq_rounded,
    RadioCategory.chill => Icons.spa_rounded,
    RadioCategory.hiphop => Icons.headphones_rounded,
    RadioCategory.blues => Icons.nightlife_rounded,
    RadioCategory.metal => Icons.whatshot_rounded,
    RadioCategory.folk => Icons.park_rounded,
    RadioCategory.world => Icons.language_rounded,
    RadioCategory.talk => Icons.forum_rounded,
    RadioCategory.sports => Icons.sports_soccer_rounded,
  };

  Widget _buildNavRail({
    required bool extended,
    required ContinentView activeView,
    required bool aiOn,
    required ColorScheme scheme,
    required ThemeData theme,
  }) {
    final pendingCount = widget.model.pendingSchedules.length;
    final exploreActive =
        !_showHelp && !_showSettings && !_showSchedule && !activeView.isNonMap;
    final libraryActive =
        !_showHelp && !_showSettings && !_showSchedule && activeView.isLibrary;
    final topicsActive =
        !_showHelp && !_showSettings && !_showSchedule && activeView.isTopics;
    final podcastsActive =
        !_showHelp && !_showSettings && !_showSchedule && activeView.isPodcasts;
    final poolsActive =
        !_showHelp && !_showSettings && !_showSchedule && activeView.isPools;
    final musicActive =
        !_showHelp && !_showSettings && !_showSchedule && activeView.isMusic;
    final askAiActive =
        !_showHelp && !_showSettings && !_showSchedule && activeView.isAskAi;

    Widget item({
      Key? key,
      required IconData icon,
      required String label,
      required bool selected,
      required VoidCallback onTap,
      int badgeCount = 0,
    }) {
      final iconWidget = Badge(
        isLabelVisible: badgeCount > 0,
        label: Text('$badgeCount'),
        child: Icon(
          icon,
          size: 19,
          color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
        ),
      );
      if (!extended) {
        return Tooltip(
          message: label,
          child: InkWell(
            key: key,
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: Container(
              height: 40,
              width: 44,
              decoration: BoxDecoration(
                color: selected ? scheme.primary : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
              ),
              alignment: Alignment.center,
              child: iconWidget,
            ),
          ),
        );
      }
      return InkWell(
        key: key,
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? scheme.primary : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              iconWidget,
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? scheme.onPrimary : scheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      key: const ValueKey('nav-rail'),
      width: extended ? 176 : 58,
      padding: EdgeInsets.symmetric(horizontal: extended ? 8 : 7, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(cornerSizes(context).radius),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  item(
                    key: const ValueKey('nav-explore'),
                    icon: Icons.public_rounded,
                    label: tr('Explore'),
                    selected: exploreActive,
                    onTap: _openExplore,
                  ),
                  const SizedBox(height: 3),
                  item(
                    key: const ValueKey('view-library'),
                    icon: Icons.star_rounded,
                    label: tr('Library'),
                    selected: libraryActive,
                    onTap: () => _selectView('library'),
                  ),
                  const SizedBox(height: 3),
                  item(
                    key: const ValueKey('view-topics'),
                    icon: Icons.travel_explore_rounded,
                    label: tr('Topics'),
                    selected: topicsActive,
                    onTap: () => _selectView('topics'),
                  ),
                  const SizedBox(height: 3),
                  item(
                    key: const ValueKey('view-podcasts'),
                    icon: Icons.podcasts_rounded,
                    label: tr('Podcasts'),
                    selected: podcastsActive,
                    onTap: () => _selectView('podcasts'),
                  ),
                  const SizedBox(height: 3),
                  item(
                    key: const ValueKey('view-pools'),
                    icon: Icons.hub_rounded,
                    label: tr('Pools'),
                    selected: poolsActive,
                    onTap: () => _selectView('pools'),
                  ),
                  const SizedBox(height: 3),
                  item(
                    key: const ValueKey('view-music'),
                    icon: Icons.music_note_rounded,
                    label: tr('Music'),
                    selected: musicActive,
                    onTap: () => _selectView('music'),
                  ),
                  const SizedBox(height: 3),
                  item(
                    key: const ValueKey('open-schedule'),
                    icon: pendingCount > 0
                        ? Icons.alarm_on_rounded
                        : Icons.alarm_rounded,
                    label: tr('Schedule'),
                    selected: _showSchedule,
                    badgeCount: pendingCount,
                    onTap: openSchedulePage,
                  ),
                ],
              ),
            ),
          ),
          Divider(height: 12, color: scheme.outlineVariant),
          if (aiOn) ...[
            item(
              key: const ValueKey('view-ask_ai'),
              icon: Icons.auto_awesome_rounded,
              label: tr('Ask AI'),
              selected: askAiActive,
              onTap: () => _selectView('ask_ai'),
            ),
            const SizedBox(height: 3),
          ],
          item(
            key: const ValueKey('toggle-widget-view'),
            icon: Icons.widgets_rounded,
            label: tr('Widget player'),
            selected: false,
            onTap: () => _applyViewMode('widget'),
          ),
          const SizedBox(height: 3),
          item(
            key: const ValueKey('toggle-small-view'),
            icon: Icons.close_fullscreen_rounded,
            label: tr('Mini-player'),
            selected: false,
            onTap: () => _applyViewMode('small'),
          ),
          const SizedBox(height: 3),
          item(
            key: const ValueKey('open-help'),
            icon: Icons.help_outline_rounded,
            label: tr('Help'),
            selected: _showHelp,
            onTap: () => setState(() {
              _showSettings = false;
              _showSchedule = false;
              _showHelp = true;
            }),
          ),
          if (widget.updater case final updater?) ...[
            const SizedBox(height: 3),
            UpdateHeaderButton(
              updater: updater,
              onOpenSettings: () => _openSettingsCategory(null),
              language: currentLanguage,
              compact: !extended,
            ),
          ],
          const SizedBox(height: 3),
          item(
            key: const ValueKey('open-settings'),
            icon: Icons.settings_rounded,
            label: tr('Settings'),
            selected: _showSettings,
            onTap: () => _openSettingsCategory(null),
          ),
        ],
      ),
    );
  }

  Widget _buildTopNavStrip({
    required ContinentView activeView,
    required bool aiOn,
    required ColorScheme scheme,
  }) {
    final pendingCount = widget.model.pendingSchedules.length;
    final exploreActive =
        !_showHelp && !_showSettings && !_showSchedule && !activeView.isNonMap;

    Widget chip({
      Key? key,
      required IconData icon,
      required String label,
      required bool selected,
      required VoidCallback onTap,
    }) => ChoiceChip(
      key: key,
      selected: selected,
      showCheckmark: false,
      visualDensity: VisualDensity.compact,
      avatar: Icon(
        icon,
        size: 15,
        color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
      ),
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          color: selected ? scheme.onPrimary : scheme.onSurface,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
        ),
      ),
      backgroundColor: scheme.surfaceContainerLow,
      selectedColor: scheme.primary,
      side: BorderSide(
        color: selected ? scheme.primary : scheme.outlineVariant,
      ),
      onSelected: (_) => onTap(),
    );

    return Row(
      children: [
        Expanded(
          child: ScrollRow(
            key: const ValueKey('compact-nav-strip'),
            keyPrefix: 'compact-nav-strip',
            height: 34,
            builder: (context, controller) => SingleChildScrollView(
              controller: controller,
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  chip(
                    key: const ValueKey('nav-explore'),
                    icon: Icons.public_rounded,
                    label: tr('Explore'),
                    selected: exploreActive,
                    onTap: _openExplore,
                  ),
                  const SizedBox(width: 5),
                  chip(
                    key: const ValueKey('view-library'),
                    icon: Icons.star_rounded,
                    label: tr('Library'),
                    selected:
                        !_showHelp &&
                        !_showSettings &&
                        !_showSchedule &&
                        activeView.isLibrary,
                    onTap: () => _selectView('library'),
                  ),
                  const SizedBox(width: 5),
                  chip(
                    key: const ValueKey('view-topics'),
                    icon: Icons.travel_explore_rounded,
                    label: tr('Topics'),
                    selected:
                        !_showHelp &&
                        !_showSettings &&
                        !_showSchedule &&
                        activeView.isTopics,
                    onTap: () => _selectView('topics'),
                  ),
                  const SizedBox(width: 5),
                  chip(
                    key: const ValueKey('view-podcasts'),
                    icon: Icons.podcasts_rounded,
                    label: tr('Podcasts'),
                    selected:
                        !_showHelp &&
                        !_showSettings &&
                        !_showSchedule &&
                        activeView.isPodcasts,
                    onTap: () => _selectView('podcasts'),
                  ),
                  const SizedBox(width: 5),
                  chip(
                    key: const ValueKey('view-pools'),
                    icon: Icons.hub_rounded,
                    label: tr('Pools'),
                    selected:
                        !_showHelp &&
                        !_showSettings &&
                        !_showSchedule &&
                        activeView.isPools,
                    onTap: () => _selectView('pools'),
                  ),
                  const SizedBox(width: 5),
                  chip(
                    key: const ValueKey('view-music'),
                    icon: Icons.music_note_rounded,
                    label: tr('Music'),
                    selected:
                        !_showHelp &&
                        !_showSettings &&
                        !_showSchedule &&
                        activeView.isMusic,
                    onTap: () => _selectView('music'),
                  ),
                  if (aiOn) ...[
                    const SizedBox(width: 5),
                    chip(
                      key: const ValueKey('view-ask_ai'),
                      icon: Icons.auto_awesome_rounded,
                      label: tr('Ask AI'),
                      selected:
                          !_showHelp &&
                          !_showSettings &&
                          !_showSchedule &&
                          activeView.isAskAi,
                      onTap: () => _selectView('ask_ai'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        IconButton(
          key: const ValueKey('open-schedule'),
          tooltip: tr('Schedule'),
          visualDensity: VisualDensity.compact,
          onPressed: openSchedulePage,
          icon: Badge(
            isLabelVisible: pendingCount > 0,
            label: Text('$pendingCount'),
            child: Icon(
              pendingCount > 0 ? Icons.alarm_on_rounded : Icons.alarm_rounded,
              size: 19,
            ),
          ),
        ),
        IconButton(
          key: const ValueKey('toggle-widget-view'),
          tooltip: tr('Widget player'),
          visualDensity: VisualDensity.compact,
          onPressed: () => _applyViewMode('widget'),
          icon: const Icon(Icons.widgets_rounded, size: 18),
        ),
        IconButton(
          key: const ValueKey('toggle-small-view'),
          tooltip: tr('Mini-player'),
          visualDensity: VisualDensity.compact,
          onPressed: () => _applyViewMode('small'),
          icon: const Icon(Icons.close_fullscreen_rounded, size: 18),
        ),
        IconButton(
          key: const ValueKey('open-help'),
          tooltip: tr('Help & Guide (F1)'),
          visualDensity: VisualDensity.compact,
          onPressed: () => setState(() {
            _showSettings = false;
            _showSchedule = false;
            _showHelp = true;
          }),
          icon: const Icon(Icons.help_outline_rounded, size: 19),
        ),
        if (widget.updater case final updater?)
          UpdateHeaderButton(
            updater: updater,
            onOpenSettings: () => _openSettingsCategory(null),
            language: currentLanguage,
            compact: true,
          ),
        IconButton(
          key: const ValueKey('open-settings'),
          tooltip: tr('Settings'),
          visualDensity: VisualDensity.compact,
          onPressed: () => _openSettingsCategory(null),
          icon: const Icon(Icons.settings_rounded, size: 19),
        ),
      ],
    );
  }

  Widget _buildExploreToolbar({
    required double maxWidth,
    required ContinentView activeView,
    required MapSkin skin,
    required bool autoRotate,
    required bool dayNight,
    required bool showBorders,
    required bool showPodcastHubs,
    required ColorScheme scheme,
    required ThemeData theme,
  }) {
    final compact = maxWidth < 820;
    final currentMode = _hideMap
        ? 'list'
        : (activeView.isGlobe ? 'atlas' : 'world');
    final currentRegionId =
        activeView.isGlobe || activeView.isNonMap ? 'world' : activeView.id;
    final currentRegion = viewTabFromId(currentRegionId);

    final modeToggle = Container(
      key: const ValueKey('explore-mode-toggle'),
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(cornerSizes(context).control),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ModePill(
            key: const ValueKey('view-atlas'),
            icon: Icons.public_rounded,
            label: compact ? '3D' : tr('3D Globe'),
            selected: currentMode == 'atlas',
            onTap: () => _setExploreMode('atlas'),
          ),
          _ModePill(
            key: const ValueKey('view-world'),
            icon: Icons.map_rounded,
            label: compact ? '2D' : tr('2D Map'),
            selected: currentMode == 'world',
            onTap: () => _setExploreMode('world'),
          ),
          _ModePill(
            key: const ValueKey('view-list'),
            icon: Icons.list_rounded,
            label: tr('List'),
            selected: currentMode == 'list',
            onTap: () => _setExploreMode('list'),
          ),
        ],
      ),
    );

    final regionMenu = PopupMenuButton<String>(
      key: const ValueKey('region-selector'),
      tooltip: tr('Region'),
      initialValue: currentRegionId,
      onSelected: (rid) {
        if (rid == 'world' && activeView.isGlobe && !_hideMap) {
          _globeController.resetView();
          return;
        }
        if (rid != 'world') {
          _last2dViewId = rid;
        } else {
          _last2dViewId = 'world';
        }
        if (_hideMap) {
          _selectView(rid);
        } else {
          widget.onSetting('hide_map', false);
          _selectView(rid);
        }
      },
      itemBuilder: (_) => [
        for (final rid in const ['world', ...continentViewIds])
          PopupMenuItem<String>(
            key: ValueKey('region-$rid'),
            value: rid,
            child: Row(
              children: [
                Icon(
                  rid == currentRegionId
                      ? Icons.check_circle_rounded
                      : Icons.place_outlined,
                  size: 16,
                  color: rid == currentRegionId ? scheme.primary : null,
                ),
                const SizedBox(width: 8),
                Flexible(child: Text(tr(viewTabFromId(rid).labelKey))),
              ],
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(cornerSizes(context).control),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.travel_explore_rounded, size: 15, color: scheme.primary),
            const SizedBox(width: 5),
            Text(
              compact
                  ? currentRegion.shortLabel
                  : tr(currentRegion.labelKey),
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const Icon(Icons.arrow_drop_down_rounded, size: 16),
          ],
        ),
      ),
    );

    final searchField = TextField(
      key: const ValueKey('global-search'),
      controller: _searchController,
      focusNode: _searchFocus,
      onChanged: (v) {
        widget.model.setSearchQuery(v);
        if (v.trim().isNotEmpty &&
            !_hideMap &&
            _rightPanel != _RightPanelMode.stations) {
          setState(() => _rightPanel = _RightPanelMode.stations);
        }
      },
      onSubmitted: (_) {
        if (!_hideMap) {
          setState(() => _rightPanel = _RightPanelMode.stations);
        }
        unawaited(widget.model.submitSearch());
      },
      decoration: InputDecoration(
        isDense: true,
        hintText: compact
            ? tr('Search stations… (/)')
            : tr('Search stations, countries, cities, genres… (/)'),
        prefixIcon: const Icon(Icons.search_rounded, size: 18),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        suffixIcon: _searchController.text.isNotEmpty
            ? IconButton(
                tooltip: tr('Clear search'),
                iconSize: 17,
                onPressed: () {
                  _searchController.clear();
                  widget.model.setSearchQuery('');
                },
                icon: const Icon(Icons.close_rounded),
              )
            : null,
      ),
    );

    final surpriseBtn = IconButton.outlined(
      key: const ValueKey('surprise-button'),
      tooltip: tr('Tune to a random station'),
      visualDensity: VisualDensity.compact,
      onPressed: _surpriseMe,
      style: IconButton.styleFrom(
        backgroundColor: scheme.surfaceContainerLow,
        side: BorderSide(color: scheme.outlineVariant),
      ),
      icon: const Icon(Icons.explore_rounded, size: 18),
    );

    final stationsBtn = _hideMap
        ? null
        : IconButton.outlined(
            key: const ValueKey('toggle-drawer'),
            tooltip: _rightPanel == _RightPanelMode.stations
                ? tr('Hide station list')
                : tr('Browse station list'),
            visualDensity: VisualDensity.compact,
            onPressed: () => _toggleRightPanel(_RightPanelMode.stations),
            style: IconButton.styleFrom(
              backgroundColor: _rightPanel == _RightPanelMode.stations
                  ? scheme.primary.withValues(alpha: 0.14)
                  : scheme.surfaceContainerLow,
              side: BorderSide(
                color: _rightPanel == _RightPanelMode.stations
                    ? scheme.primary
                    : scheme.outlineVariant,
              ),
            ),
            icon: const Icon(Icons.list_rounded, size: 18),
          );

    final mapOptionsBtn = _hideMap
        ? null
        : PopupMenuButton<String>(
            key: const ValueKey('map-options-menu'),
            tooltip: tr('Map options'),
            onSelected: (val) {
              if (val.startsWith('skin:')) {
                widget.onSetting('map_skin', val.substring(5));
              } else if (val == 'borders') {
                widget.onSetting('show_borders', !showBorders);
              } else if (val == 'rotate') {
                widget.onSetting('auto_rotate', !autoRotate);
              } else if (val == 'day_night') {
                widget.onSetting('day_night', !dayNight);
              } else if (val == 'podcasts') {
                widget.onSetting('map_show_podcasts', !showPodcastHubs);
              }
            },
            itemBuilder: (_) => [
              for (final s in radioMapSkins)
                PopupMenuItem<String>(
                  key: ValueKey('skin-${s.id}'),
                  value: 'skin:${s.id}',
                  child: Row(
                    children: [
                      Icon(
                        s.id == skin.id
                            ? Icons.check_circle_rounded
                            : Icons.layers_outlined,
                        size: 16,
                        color: s.id == skin.id ? scheme.primary : null,
                      ),
                      const SizedBox(width: 8),
                      Flexible(child: Text(tr(s.labelKey))),
                    ],
                  ),
                ),
              const PopupMenuDivider(),
              if (!activeView.isGlobe)
                PopupMenuItem<String>(
                  key: const ValueKey('toggle-borders'),
                  value: 'borders',
                  child: Row(
                    children: [
                      Icon(
                        showBorders
                            ? Icons.check_box_rounded
                            : Icons.check_box_outline_blank_rounded,
                        size: 17,
                        color: showBorders ? scheme.primary : null,
                      ),
                      const SizedBox(width: 8),
                      Flexible(child: Text(tr('Borders'))),
                    ],
                  ),
                ),
              if (activeView.isGlobe) ...[
                PopupMenuItem<String>(
                  value: 'rotate',
                  child: Row(
                    children: [
                      Icon(
                        autoRotate
                            ? Icons.check_box_rounded
                            : Icons.check_box_outline_blank_rounded,
                        size: 17,
                        color: autoRotate ? scheme.primary : null,
                      ),
                      const SizedBox(width: 8),
                      Flexible(child: Text(tr('Auto-rotate'))),
                    ],
                  ),
                ),
                PopupMenuItem<String>(
                  key: const ValueKey('toggle-day-night'),
                  value: 'day_night',
                  child: Row(
                    children: [
                      Icon(
                        dayNight
                            ? Icons.check_box_rounded
                            : Icons.check_box_outline_blank_rounded,
                        size: 17,
                        color: dayNight ? scheme.primary : null,
                      ),
                      const SizedBox(width: 8),
                      Flexible(child: Text(tr('Live Day/Night terminator'))),
                    ],
                  ),
                ),
              ],
              PopupMenuItem<String>(
                value: 'podcasts',
                child: Row(
                  children: [
                    Icon(
                      showPodcastHubs
                          ? Icons.check_box_rounded
                          : Icons.check_box_outline_blank_rounded,
                      size: 17,
                      color: showPodcastHubs ? scheme.primary : null,
                    ),
                    const SizedBox(width: 8),
                    Flexible(child: Text(tr('Show podcast hubs on the map'))),
                  ],
                ),
              ),
            ],
            child: Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(
                  cornerSizes(context).control,
                ),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Icon(
                Icons.layers_rounded,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
            ),
          );

    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                modeToggle,
                const SizedBox(width: 6),
                regionMenu,
                const SizedBox(width: 6),
                surpriseBtn,
                if (stationsBtn != null) ...[
                  const SizedBox(width: 4),
                  stationsBtn,
                ],
                if (mapOptionsBtn != null) ...[
                  const SizedBox(width: 4),
                  mapOptionsBtn,
                ],
              ],
            ),
          ),
          const SizedBox(height: 6),
          searchField,
        ],
      );
    }

    return Row(
      children: [
        modeToggle,
        const SizedBox(width: 6),
        regionMenu,
        const SizedBox(width: 8),
        Expanded(child: searchField),
        const SizedBox(width: 6),
        surpriseBtn,
        if (stationsBtn != null) ...[const SizedBox(width: 4), stationsBtn],
        if (mapOptionsBtn != null) ...[
          const SizedBox(width: 4),
          mapOptionsBtn,
        ],
      ],
    );
  }

  Widget _buildStationPreviewCard(
    BuildContext context,
    RadioStation st,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final isFav = widget.model.isFavorite(st.uuid);
    final quality = st.codec.isNotEmpty && st.bitrate > 0
        ? '${st.codec} · ${st.bitrate} kbps'
        : (st.bitrate > 0 ? '${st.bitrate} kbps' : st.codec);

    return Material(
      key: const ValueKey('station-preview-card'),
      elevation: 4,
      color: scheme.surfaceContainerHigh.withValues(alpha: 0.96),
      borderRadius: BorderRadius.circular(radii.radius),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radii.radius),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            StationBadge(station: st, size: 38),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    st.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    [
                      if (st.locationLabel.isNotEmpty) st.locationLabel,
                      if (quality.isNotEmpty) quality,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            FilledButton.tonalIcon(
              key: const ValueKey('preview-play'),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
              ),
              onPressed: () => _playAndFly(st),
              icon: const Icon(Icons.play_arrow_rounded, size: 17),
              label: Text(tr('Play')),
            ),
            IconButton(
              tooltip: isFav
                  ? tr('Remove from favorites (F)')
                  : tr('Add to favorites (F)'),
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              onPressed: () => _toggleFavoriteWithUndo(st),
              icon: Icon(
                isFav ? Icons.star_rounded : Icons.star_outline_rounded,
                color: isFav ? scheme.primary : scheme.onSurfaceVariant,
              ),
            ),
            StationMenuButton(
              station: st,
              actions: _stationMenu,
              iconSize: 18,
            ),
            IconButton(
              key: const ValueKey('preview-close'),
              tooltip: tr('Close'),
              visualDensity: VisualDensity.compact,
              iconSize: 17,
              onPressed: () => setState(() => _previewStation = null),
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRightPanel({
    required double width,
    required bool overlay,
  }) {
    final mode = _rightPanel;
    if (mode == null) return const SizedBox.shrink();
    final panel = switch (mode) {
      _RightPanelMode.stations => StationDrawer(
        model: widget.model,
        width: width,
        onPlayAndFly: _playAndFly,
        onFlyOnly: _flyOnly,
        menu: _stationMenu,
        onToggleFavorite: _toggleFavoriteWithUndo,
        onSortChanged: _onSortChanged,
        onResetFilters: _resetAllStationFilters,
        onClose: () {
          setState(() => _rightPanel = null);
          widget.model.selectCluster(null);
          widget.onSetting('drawer_open', false);
        },
        onClearCluster: () => widget.model.selectCluster(null),
      ),
      _RightPanelMode.queue => UpNextPanel(
        model: widget.model,
        width: width,
        onPlayContribution: (c) => unawaited(widget.model.playContribution(c)),
        onClearWithUndo: _clearQueueWithUndo,
        onClose: () => setState(() => _rightPanel = null),
      ),
      _RightPanelMode.favorites => FavoritesPanel(
        key: _favPanelKey,
        model: widget.model,
        width: width,
        showQueueTab: false,
        showContinueTab: true,
        onPlayAndFly: _playAndFly,
        onFlyOnly: _flyOnly,
        menu: _stationMenu,
        onCopySong: (title) => unawaited(_copySong(title)),
        onLookupSong: (prov, title) => unawaited(_lookupSong(prov, title)),
        onExportSongs: _exportSongsCsv,
        onAddCustom: () => unawaited(_showAddCustomStationDialog()),
        onImportPlaylist: () => unawaited(_showImportPlaylistDialog()),
        onExportM3u: _exportFavoritesM3u,
        onExportJson: _exportFavoritesJson,
        onSyncEarthRadioMap: _syncEarthRadioMap,
        onPlayContribution: (c) => unawaited(widget.model.playContribution(c)),
        onClose: () => setState(() => _rightPanel = null),
        onRemoved: _onFavoriteRemoved,
      ),
    };
    if (overlay) {
      return Material(elevation: 8, borderRadius: BorderRadius.circular(12), child: panel);
    }
    return panel;
  }

  Widget _buildNowPlayingFooter() => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (!_liveCaptionHidden)
        LiveCaptionStrip(
          model: widget.model,
          onSetting: widget.onSetting,
          onHide: () => setState(() => _liveCaptionHidden = true),
          onOpenSettings: () => _openSettingsCategory('translation'),
        ),
      NowPlayingBar(
        model: widget.model,
        liveCaptionHidden: _liveCaptionHidden,
        onToggleTranslation: _toggleTranslationButton,
        onLocateStation: _flyOnly,
        onPrev: () => unawaited(_stepTransport(-1)),
        onNext: () => unawaited(_stepTransport(1)),
        onPrevEpisode: () => unawaited(widget.model.stepQueue(-1)),
        onNextEpisode: () => unawaited(widget.model.stepQueue(1)),
        onRetry: () => unawaited(widget.model.retryActiveStation()),
        onCopyTrack: () => unawaited(_copyActiveTrack()),
        onToggleFavorite: _toggleFavoriteWithUndo,
        onToggleScan: _toggleScanMode,
        onSetSleepTimer: _setSleepTimer,
        onOpenQueue: _openQueuePanel,
        onAskAi:
            widget.model.effectiveAiEnabled(widget.settings) &&
                widget.model.playback.station != null
            ? _askAiAboutNowPlaying
            : null,
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    if (_widgetView) {
      final child = WidgetPlayerView(
        key: _widgetPlayerKey,
        model: widget.model,
        searchFocusNode: _widgetSearchFocus,
        widgetAnimations: widget.settings['widget_animations'] != false,
        widgetBackground:
            widget.settings['widget_background'] as String? ?? 'none',
        widgetBackgroundColor:
            widget.settings['widget_background_color'] as String? ?? 'rainbow',
        windowVisible: widget.windowVisible,
        alwaysOnTop: widget.settings['widget_always_on_top'] == true,
        onToggleAlwaysOnTop: () => widget.onSetting(
          'widget_always_on_top',
          widget.settings['widget_always_on_top'] != true,
        ),
        onSnapSize: widget.onSnapWidgetSize,
        onOpenFullApp: () => _applyViewMode('full'),
        onOpenSettings: () => _openSettingsCategory(null),
        onOpenSchedule: openSchedulePage,
        onAddSchedule: ({RadioStation? station}) =>
            unawaited(openScheduleEditor(station: station)),
        onCopyTrack: () => unawaited(_copyActiveTrack()),
        onPlayStation: (st) => unawaited(widget.model.playStation(st)),
        onToggleFavorite: _toggleFavoriteWithUndo,
      );
      if (widget.playerTheme != null) {
        return Theme(data: widget.playerTheme!, child: child);
      }
      return child;
    }
    if (_smallView) {
      final small = _buildSmallView(context);
      if (widget.playerTheme != null) {
        return Theme(data: widget.playerTheme!, child: small);
      }
      return small;
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final autoRotate =
        widget.settings['auto_rotate'] != false &&
        !MediaQuery.disableAnimationsOf(context);
    final dayNight = widget.settings['day_night'] != false;
    final showBorders = widget.settings['show_borders'] != false;
    final showPodcastHubs = widget.settings['map_show_podcasts'] != false;
    final podcastHubs = showPodcastHubs
        ? buildPodcastMapHubs(widget.model.podcastSubscriptions)
        : const <PodcastMapHub>[];
    final skin = _activeSkin(theme.brightness);
    final aiOn = widget.model.effectiveAiEnabled(widget.settings);
    final rawView = widget.model.activeView;
    final activeView = rawView.isAskAi && !aiOn
        ? viewTabFromId('atlas')
        : rawView;
    final isGlobe = activeView.isGlobe;
    final isLibrary = activeView.isLibrary;
    final isTopics = activeView.isTopics;
    final isPodcasts = activeView.isPodcasts;
    final isPools = activeView.isPools;
    final isMusic = activeView.isMusic;
    final isAskAi = activeView.isAskAi;
    final isExplore =
        !_showHelp && !_showSettings && !_showSchedule && !activeView.isNonMap;
    final geoCount = widget.model.filteredStations
        .where((s) => s.hasValidGeo)
        .length;

    return Scaffold(
      body: LayoutBuilder(
        builder: (context, outer) {
          final showSideRail = outer.maxWidth >= 640;
          final extendedRail = outer.maxWidth >= 960;
          final shortWindow = outer.maxHeight < 480;
          final padV = shortWindow ? 6.0 : 10.0;
          final railW = showSideRail ? (extendedRail ? 184.0 : 66.0) : 0.0;
          final contentW = outer.maxWidth - 20.0 - railW;

          Widget workspaceContent;
          if (_showHelp) {
            workspaceContent = RadioHelpPage(
              onBack: () => setState(() => _showHelp = false),
            );
          } else if (_showSettings) {
            workspaceContent = RadioSettingsPage(
              settings: widget.settings,
              model: widget.model,
              onSetting: widget.onSetting,
              onBack: () =>
                  _closeOverlayReturningIfWidget(() => _showSettings = false),
              onSyncEarthRadioMap: _syncEarthRadioMap,
              updater: widget.updater,
              initialCategory: _settingsInitialCategory,
            );
          } else if (_showSchedule) {
            workspaceContent = SchedulePage(
              model: widget.model,
              onBack: () =>
                  _closeOverlayReturningIfWidget(() => _showSchedule = false),
              onAdd: () => unawaited(openScheduleEditor()),
              onEdit: (e) => unawaited(openScheduleEditor(entry: e)),
              onDelete: _deleteScheduleWithUndo,
            );
          } else {
            workspaceContent = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (isExplore) ...[
                  _buildExploreToolbar(
                    maxWidth: contentW,
                    activeView: activeView,
                    skin: skin,
                    autoRotate: autoRotate,
                    dayNight: dayNight,
                    showBorders: showBorders,
                    showPodcastHubs: showPodcastHubs,
                    scheme: scheme,
                    theme: theme,
                  ),
                  SizedBox(height: shortWindow ? 5 : 6),
                  ScrollRow(
                    key: const ValueKey('category-chips'),
                    keyPrefix: 'category-chips',
                    height: 34,
                    builder: (context, controller) => ListView.separated(
                      controller: controller,
                      scrollDirection: Axis.horizontal,
                      itemCount: RadioCategory.values.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 6),
                      itemBuilder: (ctx, i) {
                        final cat = RadioCategory.values[i];
                        final selected = widget.model.filter.category == cat;
                        return FilterChip(
                          key: ValueKey('cat-${cat.id}'),
                          selected: selected,
                          avatar: Icon(
                            _categoryIcon(cat),
                            size: 16,
                            color: selected
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                          label: Text(tr(cat.labelKey)),
                          backgroundColor: scheme.surfaceContainerLow,
                          selectedColor: scheme.primary.withValues(alpha: 0.16),
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => widget.model.setCategory(cat),
                        );
                      },
                    ),
                  ),
                  SizedBox(height: shortWindow ? 6 : 8),
                ],
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final maxW = constraints.maxWidth;
                      final maxH = constraints.maxHeight;
                      final narrowStage = maxW < 760;
                      final tightControls = maxH < 210;
                      final maxPanelW = narrowStage
                          ? math.min(330.0, math.max(220.0, maxW - 16))
                          : math.min(440.0, math.max(240.0, maxW * 0.38));
                      final panelW = _rightPanelWidth.clamp(220.0, maxPanelW);

                      final globeStage = ClipRRect(
                        borderRadius: BorderRadius.circular(radii.radius),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (isGlobe)
                              EarthGlobe(
                                key: _globeKey,
                                controller: _globeController,
                                stations: widget.model.filteredStations,
                                activeStation: widget.model.playback.station,
                                selectedClusterId:
                                    widget.model.selectedCluster?.id,
                                skin:
                                    (widget.settings['map_skin'] as String?) ==
                                            null ||
                                        widget.settings['map_skin'] == 'auto'
                                    ? null
                                    : skin,
                                autoRotate: autoRotate,
                                dayNight: dayNight,
                                isPlaying: widget.model.playback.isActive,
                                active: widget.windowVisible && isGlobe,
                                podcastHubs: podcastHubs,
                                onPodcastHubTap: _onPodcastHubTap,
                                onClusterTap: _onClusterTap,
                                onBeaconDoubleTap: _playAndFly,
                              )
                            else
                              OsmMap(
                                key: _osmKey,
                                controller: _osmController,
                                tileCache: widget.model.services.tileCache,
                                skin: skin,
                                showBorders: showBorders,
                                stations: widget.model.filteredStations,
                                activeStation: widget.model.playback.station,
                                selectedClusterId:
                                    widget.model.selectedCluster?.id,
                                isPlaying: widget.model.playback.isActive,
                                active: widget.windowVisible && !isGlobe,
                                podcastHubs: podcastHubs,
                                onPodcastHubTap: _onPodcastHubTap,
                                onClusterTap: _onClusterTap,
                                onBeaconDoubleTap: _playAndFly,
                              ),
                            // Top-left HUD: station counter + subtle legend + continent scope
                            Positioned(
                              left: 8,
                              top: 6,
                              child: Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: scheme.surfaceContainerHigh
                                          .withValues(alpha: 0.9),
                                      borderRadius: BorderRadius.circular(
                                        radii.control,
                                      ),
                                      border: Border.all(
                                        color: scheme.outlineVariant,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (widget.model.loadingCatalog) ...[
                                          const SizedBox(
                                            width: 11,
                                            height: 11,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 1.8,
                                            ),
                                          ),
                                          const SizedBox(width: 7),
                                        ] else
                                          Container(
                                            width: 7,
                                            height: 7,
                                            margin: const EdgeInsets.only(
                                              right: 6,
                                            ),
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              color: markColors(context)
                                                  .running,
                                            ),
                                          ),
                                        Text(
                                          isGlobe
                                              ? trf('{0} stations on globe', [
                                                  geoCount,
                                                ])
                                              : trf('{0} stations', [geoCount]),
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: scheme.onSurfaceVariant,
                                                fontWeight: FontWeight.w500,
                                              ),
                                        ),
                                        if (showPodcastHubs &&
                                            podcastHubs.isNotEmpty) ...[
                                          const SizedBox(width: 8),
                                          Container(
                                            width: 7,
                                            height: 7,
                                            margin: const EdgeInsets.only(
                                              right: 4,
                                            ),
                                            decoration: const BoxDecoration(
                                              shape: BoxShape.circle,
                                              color: Color(0xFFA78BFA),
                                            ),
                                          ),
                                          Text(
                                            tr('Podcasts'),
                                            style: theme.textTheme.labelSmall
                                                ?.copyWith(
                                                  color:
                                                      scheme.onSurfaceVariant,
                                                ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  if (widget.model.catalogError != null &&
                                      widget.model.catalogSource ==
                                          CatalogSource.seed &&
                                      !widget.model.loadingCatalog)
                                    _HudPillButton(
                                      key: const ValueKey('offline-retry'),
                                      label: tr('Offline · Retry'),
                                      icon: Icons.cloud_off_rounded,
                                      active: false,
                                      tooltip: tr(
                                        'Could not reach Radio Browser — click to retry',
                                      ),
                                      onPressed: () => unawaited(
                                        widget.model.refreshCatalog(),
                                      ),
                                    ),
                                  if (continentViewIds.contains(activeView.id))
                                    _HudPillButton(
                                      key: const ValueKey('continent-scope'),
                                      label: widget.model.continentOnly
                                          ? trf('{0} only', [
                                              tr(activeView.labelKey),
                                            ])
                                          : tr('All world'),
                                      active: widget.model.continentOnly,
                                      tooltip: tr(
                                        'Toggle between this continent\'s stations and all global stations',
                                      ),
                                      onPressed: () =>
                                          widget.model.setContinentOnly(
                                            !widget.model.continentOnly,
                                          ),
                                    ),
                                ],
                              ),
                            ),
                            // Bottom-left HUD: attribution
                            Positioned(
                              left: 8,
                              right: 68,
                              bottom: 8,
                              child: Align(
                                alignment: Alignment.bottomLeft,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: scheme.surfaceContainerHigh
                                        .withValues(alpha: 0.85),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    isGlobe
                                        ? 'Natural Earth (Public Domain) · Radio Browser'
                                        : skin.attribution,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      fontSize: 10,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            // Bottom-center floating single-station preview card
                            if (_previewStation case final previewSt?)
                              Positioned(
                                left: 8,
                                right: 64,
                                bottom: 34,
                                child: Align(
                                  alignment: Alignment.bottomCenter,
                                  child: _buildStationPreviewCard(
                                    context,
                                    previewSt,
                                  ),
                                ),
                              ),
                            // Bottom-right HUD: zoom indicator & controls
                            Positioned(
                              right: 8,
                              bottom: 8,
                              child: AnimatedBuilder(
                                animation: isGlobe
                                    ? _globeController
                                    : _osmController,
                                builder: (ctx, _) => Container(
                                  decoration: BoxDecoration(
                                    color: scheme.surfaceContainerHigh
                                        .withValues(alpha: 0.92),
                                    borderRadius: BorderRadius.circular(
                                      radii.control,
                                    ),
                                    border: Border.all(
                                      color: scheme.outlineVariant,
                                    ),
                                  ),
                                  child: tightControls
                                      ? Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: _stageControlButtons(
                                            isGlobe: isGlobe,
                                            autoRotate: autoRotate,
                                            dayNight: dayNight,
                                            activeView: activeView,
                                            skin: skin,
                                            scheme: scheme,
                                          ),
                                        )
                                      : Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                top: 5,
                                                bottom: 2,
                                              ),
                                              child: Text(
                                                isGlobe
                                                    ? '${_globeController.camera.zoom.toStringAsFixed(1)}×'
                                                    : 'z${_osmController.camera.zoom.round()}',
                                                style: theme
                                                    .textTheme
                                                    .labelSmall
                                                    ?.copyWith(
                                                      fontFamily: monoFont(
                                                        context,
                                                      ),
                                                      fontSize: 10,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: scheme
                                                          .onSurfaceVariant,
                                                    ),
                                              ),
                                            ),
                                            ..._stageControlButtons(
                                              isGlobe: isGlobe,
                                              autoRotate: autoRotate,
                                              dayNight: dayNight,
                                              activeView: activeView,
                                              skin: skin,
                                              scheme: scheme,
                                            ),
                                          ],
                                        ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );

                      final Widget mainStage = isLibrary
                          ? LibraryView(
                              model: widget.model,
                              searchFocusNode: _librarySearchFocus,
                              searchTrigger: _librarySearchTrigger,
                              onPlayAndFly: _playAndFly,
                              onFlyOnly: _flyOnly,
                              menu: _stationMenu,
                              onCopySong: (title) => unawaited(_copySong(title)),
                              onLookupSong: (prov, title) =>
                                  unawaited(_lookupSong(prov, title)),
                              onExportSongs: _exportSongsCsv,
                              onAddCustom: () =>
                                  unawaited(_showAddCustomStationDialog()),
                              onImportPlaylist: () =>
                                  unawaited(_showImportPlaylistDialog()),
                              onExportM3u: _exportFavoritesM3u,
                              onExportJson: _exportFavoritesJson,
                              onSyncEarthRadioMap: _syncEarthRadioMap,
                              onPlayContribution: (c) => unawaited(
                                widget.model.playContribution(c),
                              ),
                              onAskAiPlaylists: () => _openAskAi(
                                category: RadioAiCategory.playlists,
                              ),
                              onRemoved: _onFavoriteRemoved,
                            )
                          : (isTopics
                                ? TopicSearchView(
                                    model: widget.model,
                                    searchFocusNode: _topicSearchFocus,
                                    onPlayContribution: (c) => unawaited(
                                      widget.model.playContribution(c),
                                    ),
                                    onOpenUrl: (u) => unawaited(_openHttpsUrl(u)),
                                    onAskAi: aiOn
                                        ? () => _openAskAi(
                                            category: RadioAiCategory.topics,
                                            prompt:
                                                widget.model.topicQuery
                                                    .trim()
                                                    .isNotEmpty
                                                ? widget.model.topicQuery.trim()
                                                : null,
                                          )
                                        : null,
                                  )
                                : (isPodcasts
                                      ? PodcastsView(
                                          model: widget.model,
                                          searchFocusNode: _podcastSearchFocus,
                                          onPlayContribution: (c) => unawaited(
                                            widget.model.playContribution(c),
                                          ),
                                          onToggleQueue: (c) =>
                                              widget.model.toggleTopicQueue(c),
                                        )
                                      : (isPools
                                            ? KnowledgePoolsView(
                                                model: widget.model,
                                                onPlayContribution: (c) =>
                                                    unawaited(
                                                      widget.model
                                                          .playContribution(c),
                                                    ),
                                                onToggleQueue: (c) => widget
                                                    .model
                                                    .toggleTopicQueue(c),
                                                onOpenQueue: _openQueuePanel,
                                              )
                                            : (isMusic
                                                  ? StreamingView(
                                                      model: widget.model,
                                                      onOpenMusicSettings: () =>
                                                          _openSettingsCategory(
                                                            'music',
                                                          ),
                                                    )
                                                  : (isAskAi
                                                  ? AskAiView(
                                                      model: widget.model,
                                                      settings: widget.settings,
                                                      onSetting:
                                                          widget.onSetting,
                                                      onOpenSettings: () =>
                                                          _openSettingsCategory(
                                                            'ai',
                                                          ),
                                                      onRunTopicAction:
                                                          _runAiTopicAction,
                                                      onRunPodcastAction:
                                                          _runAiPodcastAction,
                                                      onRunStationAction:
                                                          _runAiStationAction,
                                                      onCopyToast: _showToast,
                                                      programmeActions:
                                                          _programmeActions,
                                                      promptTrigger:
                                                          _askAiPromptTrigger,
                                                    )
                                                  : (_hideMap
                                                        ? StationDrawer(
                                                            model: widget.model,
                                                            width: null,
                                                            onPlayAndFly:
                                                                _playAndFly,
                                                            onFlyOnly: _flyOnly,
                                                            menu: _stationMenu,
                                                            onToggleFavorite:
                                                                _toggleFavoriteWithUndo,
                                                            onSortChanged:
                                                                _onSortChanged,
                                                            onResetFilters:
                                                                _resetAllStationFilters,
                                                            onClearCluster: () =>
                                                                widget.model
                                                                    .selectCluster(
                                                                      null,
                                                                    ),
                                                          )
                                                        : globeStage))))));

                      final showRight = _isRightPanelVisible;
                      final dockRight = showRight && !narrowStage;
                      final rightOffset = dockRight ? panelW + 8.0 : 0.0;

                      return Stack(
                        children: [
                          Positioned.fill(right: rightOffset, child: mainStage),
                          if (dockRight)
                            Positioned(
                              right: panelW,
                              top: 0,
                              bottom: 0,
                              width: 8,
                              child: _PanelResizeHandle(
                                onDrag: (dx) => setState(() {
                                  _rightPanelWidth = (panelW - dx).clamp(
                                    220.0,
                                    maxPanelW,
                                  );
                                }),
                                onDragEnd: () => widget.onSetting(
                                  'right_width',
                                  _rightPanelWidth.round(),
                                ),
                              ),
                            ),
                          if (showRight)
                            Positioned(
                              right: 0,
                              top: 0,
                              bottom: 0,
                              child: _buildRightPanel(
                                width: panelW,
                                overlay: narrowStage,
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            );
          }

          final sidePageWithQueue =
              (_showHelp || _showSettings || _showSchedule) &&
              _rightPanel == _RightPanelMode.queue;
          final effectiveWorkspace = sidePageWithQueue
              ? LayoutBuilder(
                  builder: (context, c) {
                    final narrow = c.maxWidth < 760;
                    final maxPW = narrow
                        ? math.min(330.0, math.max(220.0, c.maxWidth - 16))
                        : math.min(440.0, math.max(240.0, c.maxWidth * 0.38));
                    final pw = _rightPanelWidth.clamp(220.0, maxPW);
                    final dock = !narrow;
                    return Stack(
                      children: [
                        Positioned.fill(
                          right: dock ? pw + 8.0 : 0.0,
                          child: workspaceContent,
                        ),
                        Positioned(
                          right: 0,
                          top: 0,
                          bottom: 0,
                          child: _buildRightPanel(width: pw, overlay: narrow),
                        ),
                      ],
                    );
                  },
                )
              : workspaceContent;

          return Padding(
            padding: EdgeInsets.fromLTRB(10, padV, 10, shortWindow ? 8 : 12),
            child: Column(
              children: [
                if (!showSideRail) ...[
                  _buildTopNavStrip(
                    activeView: activeView,
                    aiOn: aiOn,
                    scheme: scheme,
                  ),
                  SizedBox(height: shortWindow ? 5 : 6),
                ],
                Expanded(
                  child: showSideRail
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildNavRail(
                              extended: extendedRail,
                              activeView: activeView,
                              aiOn: aiOn,
                              scheme: scheme,
                              theme: theme,
                            ),
                            const SizedBox(width: 8),
                            Expanded(child: effectiveWorkspace),
                          ],
                        )
                      : effectiveWorkspace,
                ),
                SizedBox(height: shortWindow ? 6 : 8),
                _buildNowPlayingFooter(),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildSmallView(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final aiOn = widget.model.effectiveAiEnabled(widget.settings);
    final favCount = widget.model.favorites.length;
    final queueCount = widget.model.topicQueue.length;
    final bgStyle = widget.settings['widget_background'] as String? ?? 'none';
    final bgPalette =
        widget.settings['widget_background_color'] as String? ?? 'rainbow';
    final bgAnimate = widget.settings['widget_animations'] != false;

    return Scaffold(
      key: const ValueKey('small-view'),
      body: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: WidgetAnimatedBackground(
              style: bgStyle,
              colorPalette: bgPalette,
              animate: bgAnimate,
              playing:
                  widget.model.playback.isActive ||
                  (widget.model.externalMedia?.isPlaying ?? false),
              visible: widget.windowVisible,
            ),
          ),
          LayoutBuilder(
            builder: (context, outer) {
          final shortWindow = outer.maxHeight < 480;
          final compactBar = outer.maxWidth < 680;
          return Padding(
            padding: EdgeInsets.fromLTRB(
              10,
              shortWindow ? 6 : 10,
              10,
              shortWindow ? 8 : 12,
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ChoiceChip(
                              key: const ValueKey('small-tab-favorites'),
                              selected: _smallTab == 0,
                              showCheckmark: false,
                              avatar: Icon(
                                _smallTab == 0
                                    ? Icons.star_rounded
                                    : Icons.star_outline_rounded,
                                size: 16,
                                color: _smallTab == 0
                                    ? scheme.onPrimary
                                    : scheme.onSurfaceVariant,
                              ),
                              label: Text(
                                favCount == 0
                                    ? tr('Favorites')
                                    : '${tr('Favorites')} ($favCount)',
                              ),
                              selectedColor: scheme.primary,
                              labelStyle: TextStyle(
                                color: _smallTab == 0
                                    ? scheme.onPrimary
                                    : scheme.onSurface,
                                fontWeight: _smallTab == 0
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) => setState(() => _smallTab = 0),
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              key: const ValueKey('small-tab-stations'),
                              selected: _smallTab == 1,
                              showCheckmark: false,
                              avatar: Icon(
                                Icons.list_rounded,
                                size: 16,
                                color: _smallTab == 1
                                    ? scheme.onPrimary
                                    : scheme.onSurfaceVariant,
                              ),
                              label: Text(tr('Stations')),
                              selectedColor: scheme.primary,
                              labelStyle: TextStyle(
                                color: _smallTab == 1
                                    ? scheme.onPrimary
                                    : scheme.onSurface,
                                fontWeight: _smallTab == 1
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) => setState(() => _smallTab = 1),
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              key: const ValueKey('small-tab-queue'),
                              selected: _smallTab == 2,
                              showCheckmark: false,
                              avatar: Icon(
                                Icons.queue_music_rounded,
                                size: 16,
                                color: _smallTab == 2
                                    ? scheme.onPrimary
                                    : scheme.onSurfaceVariant,
                              ),
                              label: Text(
                                queueCount == 0
                                    ? tr('Up Next')
                                    : '${tr('Up Next')} ($queueCount)',
                              ),
                              selectedColor: scheme.primary,
                              labelStyle: TextStyle(
                                color: _smallTab == 2
                                    ? scheme.onPrimary
                                    : scheme.onSurface,
                                fontWeight: _smallTab == 2
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) => setState(() => _smallTab = 2),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Tooltip(
                      message: tr('Expand to full view'),
                      child: compactBar
                          ? IconButton.outlined(
                              key: const ValueKey('expand-full-view'),
                              visualDensity: VisualDensity.compact,
                              onPressed: _exitSmallView,
                              icon: const Icon(
                                Icons.open_in_full_rounded,
                                size: 18,
                              ),
                            )
                          : OutlinedButton.icon(
                              key: const ValueKey('expand-full-view'),
                              onPressed: _exitSmallView,
                              icon: const Icon(
                                Icons.open_in_full_rounded,
                                size: 16,
                              ),
                              label: Text(tr('Full view')),
                            ),
                    ),
                    if (widget.updater case final updater?)
                      UpdateHeaderButton(
                        updater: updater,
                        onOpenSettings: () {
                          _exitSmallView();
                          _openSettingsCategory(null);
                        },
                        language: currentLanguage,
                        compact: true,
                      ),
                    IconButton(
                      key: const ValueKey('open-settings'),
                      tooltip: tr('Settings'),
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        _exitSmallView();
                        _openSettingsCategory(null);
                      },
                      icon: const Icon(Icons.settings_rounded),
                    ),
                  ],
                ),
                if (_smallTab == 1) ...[
                  SizedBox(height: shortWindow ? 6 : 8),
                  TextField(
                    key: const ValueKey('small-search'),
                    controller: _searchController,
                    focusNode: _searchFocus,
                    onChanged: widget.model.setSearchQuery,
                    onSubmitted: (_) => unawaited(widget.model.submitSearch()),
                    decoration: InputDecoration(
                      hintText: tr('Search stations… (/)'),
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 8,
                      ),
                      suffixIcon: _searchController.text.isNotEmpty
                          ? IconButton(
                              tooltip: tr('Clear search'),
                              iconSize: 16,
                              onPressed: () {
                                _searchController.clear();
                                widget.model.setSearchQuery('');
                              },
                              icon: const Icon(Icons.close_rounded),
                            )
                          : null,
                    ),
                  ),
                ],
                SizedBox(height: shortWindow ? 6 : 8),
                Expanded(
                  child: _smallTab == 1
                      ? StationDrawer(
                          model: widget.model,
                          width: null,
                          onPlayAndFly: _playAndFly,
                          onFlyOnly: _flyOnly,
                          menu: _stationMenu,
                          onToggleFavorite: _toggleFavoriteWithUndo,
                          onSortChanged: _onSortChanged,
                          onResetFilters: _resetAllStationFilters,
                          onClearCluster: () =>
                              widget.model.selectCluster(null),
                        )
                      : (_smallTab == 2
                            ? UpNextPanel(
                                model: widget.model,
                                width: null,
                                onPlayContribution: (c) => unawaited(
                                  widget.model.playContribution(c),
                                ),
                                onClearWithUndo: _clearQueueWithUndo,
                              )
                            : FavoritesPanel(
                                key: _favPanelKey,
                                model: widget.model,
                                width: null,
                                showQueueTab: false,
                                showContinueTab: true,
                                showHint: outer.maxHeight >= 360,
                                onPlayAndFly: _playAndFly,
                                onFlyOnly: _flyOnly,
                                menu: _stationMenu,
                                onCopySong: (title) =>
                                    unawaited(_copySong(title)),
                                onLookupSong: (prov, title) =>
                                    unawaited(_lookupSong(prov, title)),
                                onExportSongs: _exportSongsCsv,
                                onAddCustom: () =>
                                    unawaited(_showAddCustomStationDialog()),
                                onImportPlaylist: () =>
                                    unawaited(_showImportPlaylistDialog()),
                                onExportM3u: _exportFavoritesM3u,
                                onExportJson: _exportFavoritesJson,
                                onSyncEarthRadioMap: _syncEarthRadioMap,
                                onPlayContribution: (c) => unawaited(
                                  widget.model.playContribution(c),
                                ),
                                onRemoved: _onFavoriteRemoved,
                              )),
                ),
                SizedBox(height: shortWindow ? 6 : 8),
                if (!_liveCaptionHidden)
                  LiveCaptionStrip(
                    model: widget.model,
                    onSetting: widget.onSetting,
                    onHide: () => setState(() => _liveCaptionHidden = true),
                    onOpenSettings: () {
                      _exitSmallView();
                      _openSettingsCategory('translation');
                    },
                  ),
                NowPlayingBar(
                  model: widget.model,
                  liveCaptionHidden: _liveCaptionHidden,
                  onToggleTranslation: _toggleTranslationButton,
                  onLocateStation: _flyOnly,
                  onPrev: () => unawaited(_stepTransport(-1)),
                  onNext: () => unawaited(_stepTransport(1)),
                  onPrevEpisode: () => unawaited(widget.model.stepQueue(-1)),
                  onNextEpisode: () => unawaited(widget.model.stepQueue(1)),
                  onRetry: () => unawaited(widget.model.retryActiveStation()),
                  onCopyTrack: () => unawaited(_copyActiveTrack()),
                  onToggleFavorite: _toggleFavoriteWithUndo,
                  onToggleScan: _toggleScanMode,
                  onSetSleepTimer: _setSleepTimer,
                  onOpenQueue: _openQueuePanel,
                  onAskAi: aiOn && widget.model.playback.station != null
                      ? () {
                          _exitSmallView();
                          _askAiAboutNowPlaying();
                        }
                      : null,
                ),
              ],
            ),
          );
        },
      ),
        ],
      ),
    );
  }

  List<Widget> _stageControlButtons({
    required bool isGlobe,
    required bool autoRotate,
    required bool dayNight,
    required ContinentView activeView,
    required MapSkin skin,
    required ColorScheme scheme,
  }) => [
    IconButton(
      tooltip: tr('Zoom in (+)'),
      visualDensity: VisualDensity.compact,
      iconSize: 18,
      onPressed: () {
        if (isGlobe) {
          _globeController.zoomBy(1.3);
        } else {
          _osmController.zoomBy(1.0, maxZoom: skin.maxZoom.toDouble());
        }
      },
      icon: const Icon(Icons.add_rounded),
    ),
    IconButton(
      tooltip: tr('Zoom out (-)'),
      visualDensity: VisualDensity.compact,
      iconSize: 18,
      onPressed: () {
        if (isGlobe) {
          _globeController.zoomBy(1 / 1.3);
        } else {
          _osmController.zoomBy(-1.0, maxZoom: skin.maxZoom.toDouble());
        }
      },
      icon: const Icon(Icons.remove_rounded),
    ),
    IconButton(
      tooltip: isGlobe ? tr('Reset globe view') : tr('Reset view'),
      visualDensity: VisualDensity.compact,
      iconSize: 18,
      onPressed: () {
        if (isGlobe) {
          _globeController.resetView();
        } else {
          _osmController.flyTo(
            activeView.centerLat,
            activeView.centerLon,
            zoom: activeView.osmZoom,
            maxZoom: skin.maxZoom.toDouble(),
          );
        }
      },
      icon: const Icon(Icons.my_location_rounded),
    ),
  ];
}

class _ModePill extends StatelessWidget {
  const _ModePill({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    return InkWell(
      borderRadius: BorderRadius.circular(radii.control - 1),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? scheme.primary : Colors.transparent,
          borderRadius: BorderRadius.circular(radii.control - 1),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: selected ? scheme.onPrimary : scheme.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HudPillButton extends StatelessWidget {
  const _HudPillButton({
    super.key,
    required this.label,
    required this.active,
    required this.tooltip,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final bool active;
  final String tooltip;
  final VoidCallback onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active
            ? scheme.primary
            : scheme.surfaceContainerHigh.withValues(alpha: 0.90),
        borderRadius: BorderRadius.circular(radii.control),
        child: InkWell(
          borderRadius: BorderRadius.circular(radii.control),
          onTap: onPressed,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radii.control),
              border: Border.all(
                color: active ? scheme.primary : scheme.outlineVariant,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(
                    icon,
                    size: 14,
                    color: active ? scheme.onPrimary : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 5),
                ],
                Text(
                  label,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: active ? scheme.onPrimary : scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PanelResizeHandle extends StatefulWidget {
  const _PanelResizeHandle({required this.onDrag, this.onDragEnd});
  final void Function(double deltaX) onDrag;
  final VoidCallback? onDragEnd;

  @override
  State<_PanelResizeHandle> createState() => _PanelResizeHandleState();
}

class _PanelResizeHandleState extends State<_PanelResizeHandle> {
  bool _hovered = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final active = _hovered || _dragging;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (_) => setState(() => _dragging = true),
        onHorizontalDragUpdate: (d) => widget.onDrag(d.delta.dx),
        onHorizontalDragEnd: (_) {
          setState(() => _dragging = false);
          widget.onDragEnd?.call();
        },
        child: SizedBox(
          width: 10,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: active ? 3 : 1.5,
              height: active ? 56 : 28,
              decoration: BoxDecoration(
                color: active
                    ? scheme.primary.withValues(alpha: 0.75)
                    : scheme.outlineVariant.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AddCustomStationDialog extends StatefulWidget {
  const _AddCustomStationDialog();

  @override
  State<_AddCustomStationDialog> createState() =>
      _AddCustomStationDialogState();
}

class _AddCustomStationDialogState extends State<_AddCustomStationDialog> {
  final _nameCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  final _siteCtrl = TextEditingController();
  final _countryCtrl = TextEditingController();
  final _groupCtrl = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    _siteCtrl.dispose();
    _countryCtrl.dispose();
    _groupCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(tr('Add custom stream')),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _nameCtrl,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: tr('Station name'),
                  hintText: tr('e.g. SomaFM Groove Salad'),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _urlCtrl,
                decoration: InputDecoration(
                  labelText: tr('Stream URL (http / https)'),
                  hintText: 'https://…',
                  errorText: _errorText,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _siteCtrl,
                decoration: InputDecoration(
                  labelText: tr('Website (optional)'),
                  hintText: 'https://…',
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _countryCtrl,
                      decoration: InputDecoration(
                        labelText: tr('Country (optional)'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _groupCtrl,
                      decoration: InputDecoration(
                        labelText: tr('Group (optional)'),
                        hintText: tr('e.g. Focus'),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel')),
        ),
        FilledButton(
          onPressed: () {
            final st = createCustomStation(
              name: _nameCtrl.text,
              streamUrl: _urlCtrl.text,
              homepage: _siteCtrl.text,
              country: _countryCtrl.text,
              group: _groupCtrl.text,
            );
            if (st == null) {
              setState(
                () => _errorText = tr(
                  'Enter a valid http:// or https:// stream URL',
                ),
              );
              return;
            }
            Navigator.pop(context, st);
          },
          child: Text(tr('Add & Play')),
        ),
      ],
    );
  }
}

class _ImportPlaylistDialog extends StatefulWidget {
  const _ImportPlaylistDialog();

  @override
  State<_ImportPlaylistDialog> createState() => _ImportPlaylistDialogState();
}

class _ImportPlaylistDialogState extends State<_ImportPlaylistDialog> {
  final _pathCtrl = TextEditingController();
  final _pasteCtrl = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _pathCtrl.dispose();
    _pasteCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(tr('Import playlist (M3U / PLS / JSON)')),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _pathCtrl,
                      decoration: InputDecoration(
                        labelText: tr('Playlist file path'),
                        hintText: '/path/to/favorites.m3u',
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton(
                    onPressed: () async {
                      try {
                        final out = await readBoundedText(
                          [
                            'zenity',
                            '--file-selection',
                            '--title=${tr('Import playlist (M3U / PLS / JSON)')}',
                            '--file-filter=Playlists | *.m3u *.m3u8 *.pls *.json',
                          ],
                          maxBytes: 16 * 1024,
                          timeout: const Duration(minutes: 30),
                        );
                        if (out != null && mounted) {
                          final picked = out.trim();
                          if (picked.isNotEmpty) {
                            _pathCtrl.text = picked;
                            setState(() => _errorText = null);
                          }
                        }
                      } on Object {
                        // zenity unavailable; user can paste path or text directly.
                      }
                    },
                    child: Text(tr('Browse')),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _pasteCtrl,
                minLines: 4,
                maxLines: 7,
                decoration: InputDecoration(
                  labelText: tr('Or paste M3U / PLS / JSON content'),
                  alignLabelWithHint: true,
                  border: const OutlineInputBorder(),
                  errorText: _errorText,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel')),
        ),
        FilledButton(
          onPressed: () {
            final filePath = _pathCtrl.text.trim();
            final pasted = _pasteCtrl.text.trim();
            List<RadioStation> parsed = const [];
            if (filePath.isNotEmpty) {
              parsed = importPlaylistFile(filePath);
            } else if (pasted.isNotEmpty) {
              parsed = parsePlaylistText(pasted);
            }
            if (parsed.isEmpty) {
              setState(
                () => _errorText = tr('No valid http/https stations found'),
              );
              return;
            }
            Navigator.pop(context, parsed);
          },
          child: Text(tr('Import')),
        ),
      ],
    );
  }
}
