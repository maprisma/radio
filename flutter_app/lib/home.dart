import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_core_kit/process.dart' show readBoundedText;
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/update.dart';

import 'ask_ai_view.dart';
import 'earth_globe.dart';
import 'favorites_panel.dart';
import 'knowledge_pools_view.dart';
import 'live_caption_strip.dart';
import 'now_playing_bar.dart';
import 'osm_map.dart';
import 'programme_answer_card.dart';
import 'programme_dialog.dart';
import 'radio_model.dart';
import 'schedule_editor.dart';
import 'schedule_page.dart';
import 'scroll_row.dart';
import 'settings_page.dart';
import 'station_drawer.dart';
import 'station_menu.dart';
import 'theme.dart';
import 'help_page.dart';
import 'podcasts_view.dart';
import 'topic_search_view.dart';

/// Main Maprisma Radio workspace: responsive top search & category filter bar,
/// resizable Favorites rail, center interactive 3D Earth globe, resizable station drawer,
/// and responsive floating Now Playing bar. Scales from the window minimum
/// (600×540 incl. header bar, linux/runner) up to 4K; tab and chip rows scroll
/// sideways when narrow.
class RadioHome extends StatefulWidget {
  const RadioHome({
    super.key,
    required this.model,
    required this.settings,
    required this.onSetting,
    this.windowVisible = true,
    this.updater,
  });

  final RadioModel model;
  final Map<String, dynamic> settings;
  final void Function(String key, Object? value) onSetting;
  final bool windowVisible;
  final Updater? updater;

  @override
  State<RadioHome> createState() => RadioHomeState();
}

class RadioHomeState extends State<RadioHome> {
  final _globeKey = GlobalKey(debugLabel: 'earth-globe');
  final _osmKey = GlobalKey(debugLabel: 'osm-map');
  final _favPanelKey = GlobalKey(debugLabel: 'favorites-panel');
  final _globeController = EarthGlobeController();
  final _osmController = OsmMapController();
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode();

  bool _showSettings = false;
  bool _showSchedule = false;
  bool _showHelp = false;
  bool _smallView = false;
  bool _smallShowStations = false;
  bool _favoritesOpen = true;
  bool _drawerOpen = false;
  bool _narrowInitialized = false;
  bool _isNarrowStage = false;
  int _askAiPromptTrigger = 0;

  bool get _hideMap => widget.settings['hide_map'] == true;

  /// One key per view tab, so the active tab can be scrolled into sight.
  final _tabKeys = <String, GlobalKey>{};
  String? _tabShown;

  // Draggable side panel widths on wide windows.
  double _favoritesWidth = 288.0;
  double _drawerWidth = 332.0;

  @override
  void initState() {
    super.initState();
    final savedFavOpen = widget.settings['favorites_open'];
    if (savedFavOpen is bool) _favoritesOpen = savedFavOpen;
    final savedDrawerOpen = widget.settings['drawer_open'];
    if (savedDrawerOpen is bool) _drawerOpen = savedDrawerOpen;
    _smallView = widget.settings['start_small_view'] == true;
    _smallShowStations =
        widget.model.favorites.isEmpty && savedFavOpen == false;
    final savedLeftW = widget.settings['left_width'];
    if (savedLeftW is num && savedLeftW >= 180 && savedLeftW <= 600) {
      _favoritesWidth = savedLeftW.toDouble();
    }
    final savedRightW = widget.settings['right_width'];
    if (savedRightW is num && savedRightW >= 200 && savedRightW <= 640) {
      _drawerWidth = savedRightW.toDouble();
    }
    final savedView = widget.settings['last_view'] as String?;
    if (savedView != null && savedView != widget.model.activeViewId) {
      final view = viewTabFromId(savedView);
      if (!view.isAskAi || widget.settings['ai_enabled'] != false) {
        widget.model.setActiveView(view.id);
        if (!view.isGlobe && !view.isNonMap) {
          _osmController.jumpTo(view.centerLat, view.centerLon, view.osmZoom);
        }
      }
    }
    widget.model.onAutoStepStation = (st) {
      if (mounted) _flyToStation(st, globeMinZoom: 1.9);
    };
    widget.model.addListener(_onModelChanged);
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    widget.model.onAutoStepStation = null;
    widget.model.removeListener(_onModelChanged);
    _globeController.dispose();
    _osmController.dispose();
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _onModelChanged() {
    if (mounted) setState(() {});
  }

  /// Used by Maprisma's EscFallback (rule 5a): close topmost layer before hiding window.
  bool get hasSidePage =>
      _showHelp ||
      _showSettings ||
      _showSchedule ||
      (!_smallView && _drawerOpen && (!_hideMap || _favoritesOpen)) ||
      widget.model.filter.query.isNotEmpty;

  void back() {
    if (_showHelp) {
      setState(() => _showHelp = false);
      return;
    }
    if (_showSettings) {
      setState(() => _showSettings = false);
      return;
    }
    if (_showSchedule) {
      setState(() => _showSchedule = false);
      return;
    }
    if (!_smallView && _drawerOpen && (!_hideMap || _favoritesOpen)) {
      setState(() => _drawerOpen = false);
      widget.model.selectCluster(null);
      return;
    }
    if (widget.model.filter.query.isNotEmpty) {
      _searchController.clear();
      widget.model.setSearchQuery('');
    }
  }

  void _toggleHideMap() {
    final next = !_hideMap;
    if (next && !_favoritesOpen && !_drawerOpen) {
      setState(() {
        if (widget.model.favorites.isNotEmpty) {
          _favoritesOpen = true;
        } else {
          _drawerOpen = true;
        }
      });
    }
    widget.onSetting('hide_map', next);
  }

  void resetForClose() {
    if (_showHelp || _showSettings || _showSchedule) {
      setState(() {
        _showHelp = false;
        _showSettings = false;
        _showSchedule = false;
      });
    }
  }

  void openWords(List<String> words) {
    for (var i = 0; i < words.length; i++) {
      if (words[i] == '--page' && i + 1 < words.length) {
        if (words[i + 1] == 'settings') {
          setState(() {
            _showSchedule = false;
            _showSettings = true;
          });
        } else if (words[i + 1] == 'schedule') {
          openSchedulePage();
        }
      }
    }
  }

  bool _isTextInputFocused() {
    final primary = FocusManager.instance.primaryFocus;
    final ctx = primary?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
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
    widget.model.setActiveView(view.id);
    widget.onSetting('last_view', view.id);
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
      _drawerOpen = true;
      if (_isNarrowStage) _favoritesOpen = false;
    });
  }

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    if (_showSettings || _showSchedule || _showHelp) return false;
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    final keys = HardwareKeyboard.instance;
    final logical = event.logicalKey;

    // Ctrl+F focuses search bar; Ctrl+1..9 switch Atlas 3D, World, Continent, and Topics tabs;
    // Ctrl+0 opens Ask AI when enabled.
    if (keys.isControlPressed && !keys.isAltPressed && !keys.isMetaPressed) {
      if (logical == LogicalKeyboardKey.keyF) {
        _searchFocus.requestFocus();
        return true;
      }
      if (logical == LogicalKeyboardKey.digit0) {
        if (widget.model.effectiveAiEnabled(widget.settings)) {
          _selectView('ask_ai');
          return true;
        }
        return false;
      }
      const tabDigits = [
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
      final idx = tabDigits.indexOf(logical);
      if (idx >= 0 && idx < radioViewTabs.length) {
        _selectView(radioViewTabs[idx].id);
        return true;
      }
      return false;
    }

    if (keys.isAltPressed && !keys.isControlPressed && !keys.isMetaPressed) {
      if (logical == LogicalKeyboardKey.arrowLeft) {
        unawaited(_stepStation(-1));
        return true;
      }
      if (logical == LogicalKeyboardKey.arrowRight) {
        unawaited(_stepStation(1));
        return true;
      }
    }

    if (keys.isControlPressed || keys.isAltPressed || keys.isMetaPressed) {
      return false;
    }
    if (_isTextInputFocused()) return false;

    final activeView = widget.model.effectiveActiveView(widget.settings);
    final isGlobe = activeView.isGlobe;
    final isNonMap = activeView.isNonMap;
    final skin = _activeSkin(Theme.of(context).brightness);
    final maxOsmZ = skin.maxZoom.toDouble();

    if (logical == LogicalKeyboardKey.f1) {
      setState(() => _showHelp = true);
      return true;
    }
    if (event.character == '?') {
      unawaited(_showShortcutsDialog());
      return true;
    }
    if (event.character == '/' ||
        (logical == LogicalKeyboardKey.slash && !keys.isShiftPressed)) {
      _searchFocus.requestFocus();
      return true;
    }
    if (logical == LogicalKeyboardKey.space) {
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
      _toggleScanMode();
      return true;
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
      unawaited(_stepStation(-1));
      return true;
    }
    if (logical == LogicalKeyboardKey.bracketRight ||
        (logical == LogicalKeyboardKey.keyN && !keys.isShiftPressed)) {
      unawaited(_stepStation(1));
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
      if (isNonMap) {
        if (widget.model.playback.isOnDemand) {
          unawaited(widget.model.seekRelative(-15.0));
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
      if (isNonMap) {
        if (widget.model.playback.isOnDemand) {
          unawaited(widget.model.seekRelative(15.0));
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
    if (!isNonMap && logical == LogicalKeyboardKey.arrowUp) {
      if (isGlobe) {
        _globeController.nudge(12, 0);
      } else {
        _osmController.nudge(0, 90);
      }
      return true;
    }
    if (!isNonMap && logical == LogicalKeyboardKey.arrowDown) {
      if (isGlobe) {
        _globeController.nudge(-12, 0);
      } else {
        _osmController.nudge(0, -90);
      }
      return true;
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

  Future<void> _stepStation(int delta) async {
    final picked = await widget.model.stepStation(delta);
    if (!mounted || picked == null) return;
    _flyToStation(picked, globeMinZoom: 1.9);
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

  /// The unified station menu (Favorites, Recent, station list, search results).
  late final StationMenuActions _stationMenu = StationMenuActions(
    isFavorite: (uuid) => widget.model.isFavorite(uuid),
    onPlay: _playAndFly,
    onProgramme: (st) => unawaited(openProgramme(st)),
    onSchedule: (st) => unawaited(openScheduleEditor(station: st)),
    onShowOnMap: _flyOnly,
    onToggleFavorite: _toggleFavoriteWithUndo,
    onOpenWebsite: (st) => unawaited(_openWebsite(st)),
    onCopyStreamUrl: (st) => unawaited(_copyStreamUrl(st)),
    // from the station list the favorite's own snapshot (nickname, group) is edited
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

  /// Opens the Schedule side page (header clock, `--page schedule`, Programme dialog).
  void openSchedulePage() {
    setState(() {
      _showSettings = false;
      _showSchedule = true;
    });
  }

  /// Opens the schedule editor for a new start (optionally for [station]) or [entry].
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

  /// Station menu "Programme…": the station's guide, or the no-guide state with
  /// "Schedule a start…" and "Open website".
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

  Future<void> _showShortcutsDialog() async {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final pairs = [
      ('Space', tr('Play / Pause')),
      ('S', tr('Stop')),
      ('M', tr('Mute / Unmute')),
      ('[  /  ]', tr('Previous / Next station')),
      ('R', tr('Surprise me')),
      ('F', tr('Favorite')),
      ('C', tr('Copy song title')),
      ('X', tr('Scan mode (12s preview)')),
      ('T', tr('Sleep timer')),
      ('1–9', tr('Play favorite slot')),
      ('Ctrl+1–9', tr('Switch map tab')),
      ('Ctrl+9', tr('Topic Search')),
      ('Ctrl+0', tr('Ask AI')),
      ('/  ·  Ctrl+F', tr('Search stations')),
      ('B', tr('Toggle borders')),
      ('0  ·  Home', tr('Reset view')),
      ('+  /  −', tr('Zoom in / out')),
    ];
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Keyboard shortcuts')),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final pair in pairs)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(color: scheme.outlineVariant),
                          ),
                          child: Text(
                            pair.$1,
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontFamily: monoFont(context),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            pair.$2,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Close')),
          ),
        ],
      ),
    );
  }

  void flyToStation(RadioStation station) =>
      _flyToStation(station, globeMinZoom: 1.9);

  void _flyToStation(RadioStation station, {double globeMinZoom = 1.9}) {
    if (!station.hasValidGeo) return;
    var view = widget.model.effectiveActiveView(widget.settings);
    if (view.isNonMap) {
      widget.model.setActiveView('atlas');
      widget.onSetting('last_view', 'atlas');
      view = widget.model.effectiveActiveView(widget.settings);
    }
    if (view.isGlobe) {
      _globeController.flyTo(
        station.lat!,
        station.lon!,
        zoom: math.max(_globeController.camera.zoom, globeMinZoom),
      );
    } else {
      // If viewing a different continent with continent-only filter, switch smoothly there.
      if (widget.model.continentOnly &&
          continentViewIds.contains(view.id) &&
          continentViewIds.contains(station.continent) &&
          station.continent != view.id) {
        widget.model.setActiveView(station.continent);
        widget.onSetting('last_view', station.continent);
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
    _flyToStation(st, globeMinZoom: 1.8);
  }

  void _playAndFly(RadioStation station) {
    unawaited(widget.model.playStation(station));
    if (!_smallView &&
        !_hideMap &&
        !widget.model.effectiveActiveView(widget.settings).isNonMap) {
      _flyToStation(station, globeMinZoom: 1.9);
    }
  }

  void _flyOnly(RadioStation station) {
    if (_smallView) setState(() => _smallView = false);
    if (_hideMap) widget.onSetting('hide_map', false);
    _flyToStation(station, globeMinZoom: 2.2);
  }

  Future<void> _openWebsite(RadioStation station) async {
    final url = station.homepage.trim();
    if (!isSafeStreamUrl(url)) return;
    try {
      await Process.start('xdg-open', [url], mode: ProcessStartMode.detached);
    } on Object {
      // Ignore if xdg-open is unavailable in headless/minimal environments.
    }
  }

  Future<void> _openHttpsUrl(String url) async {
    final trimmed = url.trim();
    if (!isSafeHttpsUrl(trimmed)) return;
    try {
      await Process.start(
        'xdg-open',
        [trimmed],
        mode: ProcessStartMode.detached,
      );
    } on Object {
      // Ignore if xdg-open is unavailable in headless/minimal environments.
    }
  }

  /// Actions of the Ask AI "Programme & schedule" card.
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
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(message),
        ),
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
    _showToast(willScan ? tr('Scan mode started (12s)') : tr('Scan mode stopped'));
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
    final clipped =
        trimmed.length > 48 ? '${trimmed.substring(0, 48)}…' : trimmed;
    _showToast(trf('Copied: {0}', [clipped]));
  }

  Future<void> _lookupSong(String provider, String title) async {
    final url = lookupSongUrl(provider, title);
    if (!isSafeStreamUrl(url)) return;
    try {
      await Process.start('xdg-open', [url], mode: ProcessStartMode.detached);
    } on Object {
      // Ignore if xdg-open is unavailable in headless/minimal environments.
    }
  }

  String _musicExportPath(String fileName) {
    final home = Platform.environment['HOME'] ?? '';
    // never a shared /tmp: without a home folder the export fails (callers catch it)
    if (!home.startsWith('/') || home == '/') {
      throw const FileSystemException('No home folder for the export');
    }
    final musicDir = Directory('$home/Music');
    final base = musicDir.existsSync() ? musicDir.path : home;
    return '$base/$fileName';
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
                  leading: const Icon(Icons.podcasts_rounded, color: Color(0xFFA78BFA)),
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
              const Icon(Icons.podcasts_rounded, color: Color(0xFFA78BFA), size: 22),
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
                      title: Text(show.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: show.author.isNotEmpty
                          ? Text(show.author, maxLines: 1, overflow: TextOverflow.ellipsis)
                          : null,
                      trailing: const Icon(Icons.chevron_right_rounded, size: 18),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        widget.model.setPodcastMode('shows');
                        widget.model.setActiveView('podcasts');
                        widget.onSetting('last_view', 'podcasts');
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
    final view = widget.model.activeView;
    if (view.isGlobe) {
      _globeController.flyTo(
        cluster.lat,
        cluster.lon,
        zoom: math.max(_globeController.camera.zoom, 2.0),
      );
    } else {
      final maxZ = _activeSkin(Theme.of(context).brightness).maxZoom.toDouble();
      final nextZ = cluster.count == 1
          ? math.max(_osmController.camera.zoom, 6.0)
          : math.max(_osmController.camera.zoom + 1.4, 5.5);
      _osmController.flyTo(
        cluster.lat,
        cluster.lon,
        zoom: nextZ.clamp(2.0, maxZ),
        maxZoom: maxZ,
      );
    }
    if (cluster.count == 1) {
      widget.model.selectCluster(null);
      unawaited(widget.model.playStation(cluster.primary));
    } else {
      widget.model.selectCluster(cluster);
      setState(() {
        _drawerOpen = true;
        if (_isNarrowStage) _favoritesOpen = false;
      });
    }
  }

  Future<void> _surpriseMe() async {
    final picked = await widget.model.playRandom();
    if (!mounted || picked == null) return;
    _flyToStation(picked, globeMinZoom: 2.1);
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

  Widget _buildToolbar({
    required double maxWidth,
    required ColorScheme scheme,
    required bool narrowStage,
  }) {
    final compact = maxWidth < 960;
    final tight = maxWidth < 520;
    final iconConstraints = tight
        ? const BoxConstraints(minWidth: 30, minHeight: 30)
        : null;
    final iconPadding = tight ? const EdgeInsets.all(4) : null;
    final favCount = widget.model.favorites.length;

    void toggleFavorites() {
      setState(() {
        _favoritesOpen = !_favoritesOpen;
        if (narrowStage && _favoritesOpen) {
          _drawerOpen = false;
          widget.model.selectCluster(null);
        }
      });
      widget.onSetting('favorites_open', _favoritesOpen);
    }

    void toggleDrawer() {
      setState(() {
        final effectiveOpen = _drawerOpen && (!narrowStage || !_favoritesOpen);
        _drawerOpen = !effectiveOpen;
        if (!_drawerOpen) widget.model.selectCluster(null);
        if (narrowStage && _drawerOpen) _favoritesOpen = false;
      });
      widget.onSetting('drawer_open', _drawerOpen);
    }

    return Row(
      children: [
        if (compact)
          Tooltip(
            message: _favoritesOpen
                ? tr('Hide favorites')
                : tr('Show favorites'),
            child: IconButton.outlined(
              key: const ValueKey('toggle-favorites'),
              onPressed: toggleFavorites,
              style: IconButton.styleFrom(
                backgroundColor: _favoritesOpen
                    ? scheme.primary.withValues(alpha: 0.14)
                    : scheme.surfaceContainerLow,
                side: BorderSide(
                  color: _favoritesOpen
                      ? scheme.primary
                      : scheme.outlineVariant,
                ),
              ),
              icon: Badge(
                isLabelVisible: favCount > 0,
                label: Text('$favCount'),
                child: Icon(
                  _favoritesOpen
                      ? Icons.star_rounded
                      : Icons.star_outline_rounded,
                  size: 19,
                ),
              ),
            ),
          )
        else
          Tooltip(
            message: _favoritesOpen
                ? tr('Hide favorites')
                : tr('Show favorites'),
            child: OutlinedButton.icon(
              key: const ValueKey('toggle-favorites'),
              onPressed: toggleFavorites,
              style: OutlinedButton.styleFrom(
                backgroundColor: _favoritesOpen
                    ? scheme.primary.withValues(alpha: 0.12)
                    : scheme.surfaceContainerLow,
                side: BorderSide(
                  color: _favoritesOpen
                      ? scheme.primary
                      : scheme.outlineVariant,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
              ),
              icon: Icon(
                _favoritesOpen
                    ? Icons.star_rounded
                    : Icons.star_outline_rounded,
                size: 18,
              ),
              label: Text(
                favCount == 0
                    ? tr('Favorites')
                    : '${tr('Favorites')} ($favCount)',
              ),
            ),
          ),
        SizedBox(width: tight ? 4 : 8),
        Expanded(
          child: TextField(
            key: const ValueKey('global-search'),
            controller: _searchController,
            focusNode: _searchFocus,
            onChanged: (v) {
              widget.model.setSearchQuery(v);
              if (v.trim().isNotEmpty && !_drawerOpen) {
                setState(() {
                  _drawerOpen = true;
                  if (narrowStage) _favoritesOpen = false;
                });
              }
            },
            onSubmitted: (_) {
              setState(() {
                _drawerOpen = true;
                if (narrowStage) _favoritesOpen = false;
              });
              unawaited(widget.model.submitSearch());
            },
            decoration: InputDecoration(
              hintText: compact
                  ? tr('Search stations… (/)')
                  : tr('Search stations, countries, cities, genres… (/)'),
              prefixIcon: const Icon(Icons.search_rounded, size: 19),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 10,
              ),
              suffixIcon: _searchController.text.isNotEmpty
                  ? IconButton(
                      tooltip: tr('Clear search'),
                      iconSize: 18,
                      onPressed: () {
                        _searchController.clear();
                        widget.model.setSearchQuery('');
                      },
                      icon: const Icon(Icons.close_rounded),
                    )
                  : null,
            ),
          ),
        ),
        SizedBox(width: tight ? 4 : 8),
        if (compact)
          Tooltip(
            message: tr('Tune to a random station'),
            child: IconButton.outlined(
              key: const ValueKey('surprise-button'),
              onPressed: _surpriseMe,
              style: IconButton.styleFrom(
                backgroundColor: scheme.surfaceContainerLow,
                side: BorderSide(color: scheme.outlineVariant),
              ),
              icon: const Icon(Icons.explore_rounded, size: 19),
            ),
          )
        else
          Tooltip(
            message: tr('Tune to a random station'),
            child: OutlinedButton.icon(
              key: const ValueKey('surprise-button'),
              onPressed: _surpriseMe,
              style: OutlinedButton.styleFrom(
                backgroundColor: scheme.surfaceContainerLow,
                side: BorderSide(color: scheme.outlineVariant),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
              ),
              icon: const Icon(Icons.explore_rounded, size: 18),
              label: Text(tr('Surprise me')),
            ),
          ),
        SizedBox(width: tight ? 2 : 6),
        if (compact)
          Tooltip(
            message: _drawerOpen
                ? tr('Hide station list')
                : tr('Browse station list'),
            child: IconButton.outlined(
              key: const ValueKey('toggle-drawer'),
              onPressed: toggleDrawer,
              constraints: iconConstraints,
              padding: iconPadding,
              style: IconButton.styleFrom(
                backgroundColor: _drawerOpen
                    ? scheme.primary.withValues(alpha: 0.14)
                    : scheme.surfaceContainerLow,
                side: BorderSide(
                  color: _drawerOpen ? scheme.primary : scheme.outlineVariant,
                ),
              ),
              icon: const Icon(Icons.list_rounded, size: 19),
            ),
          )
        else
          Tooltip(
            message: _drawerOpen
                ? tr('Hide station list')
                : tr('Browse station list'),
            child: OutlinedButton.icon(
              key: const ValueKey('toggle-drawer'),
              onPressed: toggleDrawer,
              style: OutlinedButton.styleFrom(
                backgroundColor: _drawerOpen
                    ? scheme.primary.withValues(alpha: 0.12)
                    : scheme.surfaceContainerLow,
                side: BorderSide(
                  color: _drawerOpen ? scheme.primary : scheme.outlineVariant,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
              ),
              icon: const Icon(Icons.list_rounded, size: 18),
              label: Text(tr('Stations')),
            ),
          ),
        SizedBox(width: tight ? 2 : 6),
        Tooltip(
          message: _hideMap
              ? tr('Show map column · Also available in Settings › Window')
              : tr('Hide map column · Also available in Settings › Window'),
          child: IconButton.outlined(
            key: const ValueKey('toggle-map'),
            onPressed: _toggleHideMap,
            constraints: iconConstraints,
            padding: iconPadding,
            style: IconButton.styleFrom(
              backgroundColor: !_hideMap
                  ? scheme.primary.withValues(alpha: 0.14)
                  : scheme.surfaceContainerLow,
              side: BorderSide(
                color: !_hideMap ? scheme.primary : scheme.outlineVariant,
              ),
            ),
            icon: Icon(
              _hideMap ? Icons.map_outlined : Icons.map_rounded,
              size: 19,
            ),
          ),
        ),
        SizedBox(width: tight ? 2 : 4),
        IconButton(
          key: const ValueKey('toggle-small-view'),
          tooltip: tr(
            'Small view · Set as startup default in Settings › Window',
          ),
          constraints: iconConstraints,
          padding: iconPadding,
          visualDensity: compact
              ? VisualDensity.compact
              : VisualDensity.standard,
          onPressed: () => setState(() => _smallView = true),
          icon: const Icon(Icons.close_fullscreen_rounded, size: 19),
        ),
        Builder(
          builder: (context) {
            final pending = widget.model.pendingSchedules;
            final next = pending.isEmpty ? null : pending.first;
            return IconButton(
              key: const ValueKey('open-schedule'),
              tooltip: next == null
                  ? tr('Schedule')
                  : trf('Next start: {0} · {1}', [
                      next.station.displayName,
                      formatLocalHm(next.nextFireEpoch, widget.model.scheduleZone),
                    ]),
              constraints: iconConstraints,
              padding: iconPadding,
              visualDensity: compact
                  ? VisualDensity.compact
                  : VisualDensity.standard,
              onPressed: openSchedulePage,
              icon: Badge(
                isLabelVisible: pending.isNotEmpty,
                label: Text('${pending.length}'),
                child: Icon(
                  pending.isNotEmpty
                      ? Icons.alarm_on_rounded
                      : Icons.alarm_rounded,
                  size: 20,
                ),
              ),
            );
          },
        ),
        IconButton(
          key: const ValueKey('open-help'),
          tooltip: tr('Help & Guide (F1)'),
          constraints: iconConstraints,
          padding: iconPadding,
          visualDensity: compact
              ? VisualDensity.compact
              : VisualDensity.standard,
          onPressed: () => setState(() => _showHelp = true),
          icon: const Icon(Icons.menu_book_rounded, size: 20),
        ),
        IconButton(
          key: const ValueKey('open-shortcuts'),
          tooltip: tr('Keyboard shortcuts (?)'),
          constraints: iconConstraints,
          padding: iconPadding,
          visualDensity: compact
              ? VisualDensity.compact
              : VisualDensity.standard,
          onPressed: _showShortcutsDialog,
          icon: const Icon(Icons.help_outline_rounded, size: 20),
        ),
        if (widget.updater case final updater?)
          UpdateHeaderButton(
            updater: updater,
            onOpenSettings: () => setState(() => _showSettings = true),
            language: currentLanguage,
            compact: compact,
          ),
        IconButton(
          key: const ValueKey('open-settings'),
          tooltip: tr('Settings'),
          constraints: iconConstraints,
          padding: iconPadding,
          visualDensity: compact
              ? VisualDensity.compact
              : VisualDensity.standard,
          onPressed: () => setState(() => _showSettings = true),
          icon: const Icon(Icons.settings_rounded),
        ),
      ],
    );
  }

  /// Centres the tab [id] in its row when it is hidden or under an edge arrow.
  Future<void> _showTab(String id) async {
    final ctx = _tabKeys[id]?.currentContext;
    if (ctx == null || !ctx.mounted) return;
    final tab = ctx.findRenderObject();
    final row = Scrollable.maybeOf(ctx)?.context.findRenderObject();
    if (tab is! RenderBox || row is! RenderBox || !tab.attached) return;
    final left = tab.localToGlobal(Offset.zero, ancestor: row).dx;
    const arrow = 40.0; // ScrollRow's edge arrow incl. fade
    if (left >= arrow && left + tab.size.width <= row.size.width - arrow) {
      return;
    }
    await Scrollable.ensureVisible(
      ctx,
      alignment: 0.5,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    // the side pages replace the tab row; it comes back scrolled to the start
    if (_showSettings || _showSchedule || _showHelp) _tabShown = null;
    if (_showHelp) {
      return Scaffold(
        body: RadioHelpPage(onBack: () => setState(() => _showHelp = false)),
      );
    }
    if (_showSettings) {
      return Scaffold(
        body: RadioSettingsPage(
          settings: widget.settings,
          model: widget.model,
          onSetting: widget.onSetting,
          onBack: () => setState(() => _showSettings = false),
          onSyncEarthRadioMap: _syncEarthRadioMap,
          updater: widget.updater,
        ),
      );
    }
    if (_showSchedule) {
      return Scaffold(
        body: SchedulePage(
          model: widget.model,
          onBack: () => setState(() => _showSchedule = false),
          onAdd: () => unawaited(openScheduleEditor()),
          onEdit: (e) => unawaited(openScheduleEditor(entry: e)),
          onDelete: _deleteScheduleWithUndo,
        ),
      );
    }
    if (_smallView) {
      return _buildSmallView(context);
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final autoRotate = widget.settings['auto_rotate'] != false;
    final dayNight = widget.settings['day_night'] != false;
    final showBorders = widget.settings['show_borders'] != false;
    final podcastHubs = widget.settings['map_show_podcasts'] != false
        ? buildPodcastMapHubs(widget.model.podcastSubscriptions)
        : const <PodcastMapHub>[];
    final skin = _activeSkin(theme.brightness);
    final aiOn = widget.model.effectiveAiEnabled(widget.settings);
    final rawView = widget.model.activeView;
    final activeView = rawView.isAskAi && !aiOn
        ? viewTabFromId('atlas')
        : rawView;
    final isGlobe = activeView.isGlobe;
    final isTopics = activeView.isTopics;
    final isPodcasts = activeView.isPodcasts;
    final isPools = activeView.isPools;
    final isAskAi = activeView.isAskAi;
    final visibleTabs = [
      for (final v in radioViewTabs)
        if (!v.isAskAi || aiOn) v,
    ];
    final geoCount = widget.model.filteredStations
        .where((s) => s.hasValidGeo)
        .length;
    if (_tabShown != activeView.id) {
      // keyboard shortcuts and a restored last view may pick a tab that is
      // scrolled out of a narrow window: bring it into sight
      _tabShown = activeView.id;
      final id = activeView.id;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(_showTab(id)),
      );
    }

    return Scaffold(
      body: LayoutBuilder(
        builder: (context, outer) {
          final narrowStage = outer.maxWidth < 920;
          _isNarrowStage = narrowStage;
          final shortWindow = outer.maxHeight < 480;
          // On initial launch in a very narrow window, start with panels collapsed so the globe shines.
          if (!_narrowInitialized) {
            _narrowInitialized = true;
            if (narrowStage) _favoritesOpen = false;
          }

          return Padding(
            padding: EdgeInsets.fromLTRB(
              10,
              shortWindow ? 6 : 10,
              10,
              shortWindow ? 8 : 12,
            ),
            child: Column(
              children: [
                _buildToolbar(
                  maxWidth: outer.maxWidth - 20,
                  scheme: scheme,
                  narrowStage: narrowStage,
                ),
                SizedBox(height: shortWindow ? 5 : 7),
                // Atlas 3D + World + 6 Continent tabs + Topics + Ask AI
                ScrollRow(
                  key: const ValueKey('view-tabs'),
                  keyPrefix: 'view-tabs',
                  height: 34,
                  builder: (context, controller) => SingleChildScrollView(
                    controller: controller,
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (var i = 0; i < visibleTabs.length; i++) ...[
                          if (i > 0) const SizedBox(width: 6),
                          Builder(
                            key: _tabKeys.putIfAbsent(
                              visibleTabs[i].id,
                              () => GlobalKey(
                                debugLabel: 'tab-${visibleTabs[i].id}',
                              ),
                            ),
                            builder: (ctx) {
                              final view = visibleTabs[i];
                              final selected = activeView.id == view.id;
                              final icon = view.isGlobe
                                  ? Icons.public_rounded
                                  : (view.isTopics
                                        ? Icons.travel_explore_rounded
                                        : (view.isPodcasts
                                              ? Icons.podcasts_rounded
                                              : (view.isPools
                                                    ? Icons.hub_rounded
                                                    : (view.isAskAi
                                                          ? Icons.auto_awesome_rounded
                                                          : (view.id == 'world'
                                                                ? Icons.map_rounded
                                                                : Icons.place_outlined)))));
                              final shortcutHint = view.shortcutIndex <= 9
                                  ? ' (Ctrl+${view.shortcutIndex})'
                                  : '';
                              return Tooltip(
                                message: '${tr(view.labelKey)}$shortcutHint',
                                child: ChoiceChip(
                                  key: ValueKey('view-${view.id}'),
                                  selected: selected,
                                  showCheckmark: false,
                                  avatar: Icon(
                                    icon,
                                    size: 15,
                                    color: selected
                                        ? scheme.onPrimary
                                        : scheme.onSurfaceVariant,
                                  ),
                                  label: Text(
                                    tr(view.labelKey),
                                    style: TextStyle(
                                      color: selected
                                          ? scheme.onPrimary
                                          : scheme.onSurface,
                                      fontWeight: selected
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                    ),
                                  ),
                                  backgroundColor: scheme.surfaceContainerLow,
                                  selectedColor: scheme.primary,
                                  side: BorderSide(
                                    color: selected
                                        ? scheme.primary
                                        : scheme.outlineVariant,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  onSelected: (_) => _selectView(view.id),
                                ),
                              );
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (!activeView.isNonMap) ...[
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
                ],
                SizedBox(height: shortWindow ? 6 : 10),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final maxW = constraints.maxWidth;
                      final maxH = constraints.maxHeight;
                      final tightControls = maxH < 210;

                      // Clamp side panel widths dynamically so the globe always has breathing room.
                      final maxFavW = narrowStage
                          ? math.min(300.0, math.max(200.0, maxW - 16))
                          : math.min(400.0, math.max(220.0, maxW * 0.34));
                      final maxDrawerW = narrowStage
                          ? math.min(340.0, math.max(220.0, maxW - 16))
                          : math.min(460.0, math.max(250.0, maxW * 0.38));

                      var favW = _favoritesWidth.clamp(210.0, maxFavW);
                      var drawerW = _drawerWidth.clamp(240.0, maxDrawerW);
                      if (!narrowStage && _favoritesOpen && _drawerOpen) {
                        // both panels in a ~940 px (half-screen) window: give
                        // the map at least 360 px, down to the panel minimums
                        final short =
                            360.0 - (maxW - favW - drawerW - 20);
                        if (short > 0) {
                          final favCut = math.min(favW - 210.0, short / 2);
                          favW -= favCut;
                          drawerW = math.max(240.0, drawerW - (short - favCut));
                        }
                      }
                      final stageW = narrowStage
                          ? maxW
                          : maxW -
                                (_favoritesOpen ? favW + 10 : 0) -
                                (_drawerOpen ? drawerW + 10 : 0);
                      final compactSkinHud = stageW < 1020;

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
                              ),
                            // Top-left HUD: station counter + continent scope toggle
                            Positioned(
                              left: 8,
                              top: 6,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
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
                                              right: 7,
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
                                      ],
                                    ),
                                  ),
                                  if (widget.model.catalogError != null &&
                                      widget.model.catalogSource ==
                                          CatalogSource.seed &&
                                      !widget.model.loadingCatalog) ...[
                                    const SizedBox(width: 6),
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
                                  ],
                                  if (continentViewIds.contains(
                                    activeView.id,
                                  )) ...[
                                    const SizedBox(width: 6),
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
                                ],
                              ),
                            ),
                            // Top-right HUD: Skin switcher + Borders toggle
                            Positioned(
                              right: 8,
                              top: 6,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _buildSkinSwitcher(
                                    context: context,
                                    skin: skin,
                                    compact: compactSkinHud,
                                  ),
                                  if (!isGlobe) ...[
                                    const SizedBox(width: 6),
                                    _HudPillButton(
                                      key: const ValueKey('toggle-borders'),
                                      label: tr('Borders'),
                                      icon: Icons.border_outer_rounded,
                                      active: showBorders,
                                      tooltip: tr(
                                        'Show or hide country border lines',
                                      ),
                                      onPressed: () => widget.onSetting(
                                        'show_borders',
                                        !showBorders,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(width: 6),
                                  _HudIconButton(
                                    key: const ValueKey('hud-hide-map'),
                                    icon: Icons.visibility_off_outlined,
                                    tooltip: tr(
                                      'Hide map column · Also available in Settings › Window',
                                    ),
                                    onPressed: _toggleHideMap,
                                  ),
                                ],
                              ),
                            ),
                            // Bottom-left HUD: Map/Atlas attribution (constrained left of zoom buttons)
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
                            // Bottom-right HUD: Zoom indicator + Zoom & Reset controls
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

                      final Widget mainStage = isTopics
                          ? TopicSearchView(
                              model: widget.model,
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
                                    onPlayContribution: (c) => unawaited(
                                      widget.model.playContribution(c),
                                    ),
                                    onToggleQueue: (c) =>
                                        widget.model.toggleTopicQueue(c),
                                  )
                                : (isPools
                                      ? KnowledgePoolsView(
                                          model: widget.model,
                                          onPlayContribution: (c) => unawaited(
                                            widget.model.playContribution(c),
                                          ),
                                          onToggleQueue: (c) =>
                                              widget.model.toggleTopicQueue(c),
                                        )
                                      : (isAskAi
                                            ? AskAiView(
                                                model: widget.model,
                                                settings: widget.settings,
                                                onSetting: widget.onSetting,
                                                onOpenSettings: () => setState(
                                                  () => _showSettings = true,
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
                                            : globeStage)));

                      final hideMapStage = _hideMap && !activeView.isNonMap;
                      var showFav = _favoritesOpen;
                      var showDrawer = _drawerOpen;
                      if (hideMapStage && !showFav && !showDrawer) {
                        showFav = widget.model.favorites.isNotEmpty;
                        showDrawer = !showFav;
                      }
                      final favExpanded =
                          hideMapStage && showFav && (!showDrawer || narrowStage);
                      final drawerExpanded =
                          hideMapStage && showDrawer && (!showFav || !narrowStage);

                      final favoritesPanel = FavoritesPanel(
                        key: _favPanelKey,
                        model: widget.model,
                        width: favExpanded ? null : favW,
                        showHint: maxH >= 320,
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
                        onPlayContribution: (c) =>
                            unawaited(widget.model.playContribution(c)),
                        onClose: () {
                          if (hideMapStage && !showDrawer) {
                            _toggleHideMap();
                            return;
                          }
                          setState(() => _favoritesOpen = false);
                          widget.onSetting('favorites_open', false);
                        },
                        onRemoved: _onFavoriteRemoved,
                      );
                      // very short windows (tiles below the minimum): the
                      // panel scrolls as a whole and its list keeps room
                      const minFavH = 280.0;
                      final favPanel = maxH >= minFavH
                          ? favoritesPanel
                          : SingleChildScrollView(
                              child: SizedBox(
                                height: minFavH,
                                child: favoritesPanel,
                              ),
                            );

                      final drawerPanel = StationDrawer(
                        model: widget.model,
                        width: drawerExpanded ? null : drawerW,
                        onPlayAndFly: _playAndFly,
                        onFlyOnly: _flyOnly,
                        menu: _stationMenu,
                        onToggleFavorite: _toggleFavoriteWithUndo,
                        onSortChanged: _onSortChanged,
                        onClose: () {
                          if (hideMapStage && !showFav) {
                            _toggleHideMap();
                            return;
                          }
                          setState(() => _drawerOpen = false);
                          widget.model.selectCluster(null);
                          widget.onSetting('drawer_open', false);
                        },
                        onClearCluster: () => widget.model.selectCluster(null),
                      );

                      if (hideMapStage) {
                        if (narrowStage) {
                          return showFav ? favPanel : drawerPanel;
                        }
                        if (showFav && showDrawer) {
                          return Row(
                            children: [
                              favPanel,
                              _PanelResizeHandle(
                                onDrag: (dx) => setState(() {
                                  _favoritesWidth = (favW + dx).clamp(
                                    210.0,
                                    maxFavW,
                                  );
                                }),
                                onDragEnd: () => widget.onSetting(
                                  'left_width',
                                  _favoritesWidth.round(),
                                ),
                              ),
                              Expanded(child: drawerPanel),
                            ],
                          );
                        }
                        return showFav ? favPanel : drawerPanel;
                      }

                      if (narrowStage) {
                        return Stack(
                          children: [
                            mainStage,
                            if (showFav)
                              Positioned(
                                left: 0,
                                top: 0,
                                bottom: 0,
                                child: favPanel,
                              ),
                            if (showDrawer && !showFav)
                              Positioned(
                                right: 0,
                                top: 0,
                                bottom: 0,
                                child: drawerPanel,
                              ),
                          ],
                        );
                      }

                      return Row(
                        children: [
                          if (showFav) ...[
                            favPanel,
                            _PanelResizeHandle(
                              onDrag: (dx) => setState(() {
                                _favoritesWidth = (favW + dx).clamp(
                                  210.0,
                                  maxFavW,
                                );
                              }),
                              onDragEnd: () => widget.onSetting(
                                'left_width',
                                _favoritesWidth.round(),
                              ),
                            ),
                          ],
                          Expanded(child: mainStage),
                          if (showDrawer) ...[
                            _PanelResizeHandle(
                              onDrag: (dx) => setState(() {
                                _drawerWidth = (drawerW - dx).clamp(
                                  240.0,
                                  maxDrawerW,
                                );
                              }),
                              onDragEnd: () => widget.onSetting(
                                'right_width',
                                _drawerWidth.round(),
                              ),
                            ),
                            drawerPanel,
                          ],
                        ],
                      );
                    },
                  ),
                ),
                SizedBox(height: shortWindow ? 6 : 10),
                LiveCaptionStrip(
                  model: widget.model,
                  onOpenSettings: () => setState(() => _showSettings = true),
                ),
                NowPlayingBar(
                  model: widget.model,
                  onLocateStation: _flyOnly,
                  onPrev: () => unawaited(_stepStation(-1)),
                  onNext: () => unawaited(_stepStation(1)),
                  onRetry: () => unawaited(widget.model.retryActiveStation()),
                  onCopyTrack: () => unawaited(_copyActiveTrack()),
                  onToggleFavorite: _toggleFavoriteWithUndo,
                  onToggleScan: _toggleScanMode,
                  onSetSleepTimer: _setSleepTimer,
                  onAskAi: aiOn && widget.model.playback.station != null
                      ? _askAiAboutNowPlaying
                      : null,
                ),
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

    return Scaffold(
      key: const ValueKey('small-view'),
      body: LayoutBuilder(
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
                              selected: !_smallShowStations,
                              showCheckmark: false,
                              avatar: Icon(
                                !_smallShowStations
                                    ? Icons.star_rounded
                                    : Icons.star_outline_rounded,
                                size: 16,
                                color: !_smallShowStations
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
                                color: !_smallShowStations
                                    ? scheme.onPrimary
                                    : scheme.onSurface,
                                fontWeight: !_smallShowStations
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) =>
                                  setState(() => _smallShowStations = false),
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              key: const ValueKey('small-tab-stations'),
                              selected: _smallShowStations,
                              showCheckmark: false,
                              avatar: Icon(
                                Icons.list_rounded,
                                size: 16,
                                color: _smallShowStations
                                    ? scheme.onPrimary
                                    : scheme.onSurfaceVariant,
                              ),
                              label: Text(tr('Stations')),
                              selectedColor: scheme.primary,
                              labelStyle: TextStyle(
                                color: _smallShowStations
                                    ? scheme.onPrimary
                                    : scheme.onSurface,
                                fontWeight: _smallShowStations
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) =>
                                  setState(() => _smallShowStations = true),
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
                              onPressed: () =>
                                  setState(() => _smallView = false),
                              icon: const Icon(
                                Icons.open_in_full_rounded,
                                size: 18,
                              ),
                            )
                          : OutlinedButton.icon(
                              key: const ValueKey('expand-full-view'),
                              onPressed: () =>
                                  setState(() => _smallView = false),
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
                        onOpenSettings: () =>
                            setState(() => _showSettings = true),
                        language: currentLanguage,
                        compact: true,
                      ),
                    IconButton(
                      key: const ValueKey('open-settings'),
                      tooltip: tr('Settings'),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => setState(() => _showSettings = true),
                      icon: const Icon(Icons.settings_rounded),
                    ),
                  ],
                ),
                if (_smallShowStations) ...[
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
                  child: _smallShowStations
                      ? StationDrawer(
                          model: widget.model,
                          width: null,
                          onPlayAndFly: _playAndFly,
                          onFlyOnly: _flyOnly,
                          menu: _stationMenu,
                          onToggleFavorite: _toggleFavoriteWithUndo,
                          onSortChanged: _onSortChanged,
                          onClearCluster: () =>
                              widget.model.selectCluster(null),
                        )
                      : FavoritesPanel(
                          key: _favPanelKey,
                          model: widget.model,
                          width: null,
                          showHint: outer.maxHeight >= 360,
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
                          onPlayContribution: (c) =>
                              unawaited(widget.model.playContribution(c)),
                          onRemoved: _onFavoriteRemoved,
                        ),
                ),
                SizedBox(height: shortWindow ? 6 : 8),
                NowPlayingBar(
                  model: widget.model,
                  onLocateStation: _flyOnly,
                  onPrev: () => unawaited(_stepStation(-1)),
                  onNext: () => unawaited(_stepStation(1)),
                  onRetry: () => unawaited(widget.model.retryActiveStation()),
                  onCopyTrack: () => unawaited(_copyActiveTrack()),
                  onToggleFavorite: _toggleFavoriteWithUndo,
                  onToggleScan: _toggleScanMode,
                  onSetSleepTimer: _setSleepTimer,
                  onAskAi: aiOn && widget.model.playback.station != null
                      ? _askAiAboutNowPlaying
                      : null,
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildSkinSwitcher({
    required BuildContext context,
    required MapSkin skin,
    required bool compact,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);

    if (compact) {
      return PopupMenuButton<String>(
        key: const ValueKey('skin-menu'),
        tooltip: tr('Map skin'),
        initialValue: skin.id,
        onSelected: (sid) => widget.onSetting('map_skin', sid),
        itemBuilder: (_) => [
          for (final s in radioMapSkins)
            PopupMenuItem<String>(
              value: s.id,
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
                  Text(tr(s.labelKey)),
                ],
              ),
            ),
        ],
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh.withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(radii.control),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.layers_rounded, size: 14, color: scheme.primary),
              const SizedBox(width: 5),
              Text(
                tr(skin.labelKey),
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 2),
              const Icon(Icons.arrow_drop_down_rounded, size: 16),
            ],
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.90),
        borderRadius: BorderRadius.circular(radii.control),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final s in radioMapSkins)
            Tooltip(
              message: s.attribution,
              child: InkWell(
                key: ValueKey('skin-${s.id}'),
                borderRadius: BorderRadius.circular(radii.control),
                onTap: () => widget.onSetting('map_skin', s.id),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: s.id == skin.id
                        ? scheme.primary
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(radii.control),
                  ),
                  child: Text(
                    tr(s.labelKey),
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: s.id == skin.id
                          ? scheme.onPrimary
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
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
    if (isGlobe)
      IconButton(
        tooltip: autoRotate
            ? tr('Pause auto-rotation')
            : tr('Resume auto-rotation'),
        visualDensity: VisualDensity.compact,
        iconSize: 18,
        onPressed: () => widget.onSetting('auto_rotate', !autoRotate),
        icon: Icon(
          autoRotate ? Icons.sync_rounded : Icons.sync_disabled_rounded,
          color: autoRotate ? scheme.primary : scheme.onSurfaceVariant,
        ),
      ),
    if (isGlobe)
      IconButton(
        key: const ValueKey('toggle-day-night'),
        tooltip: tr('Live Day/Night terminator'),
        visualDensity: VisualDensity.compact,
        iconSize: 18,
        onPressed: () => widget.onSetting('day_night', !dayNight),
        icon: Icon(
          dayNight ? Icons.wb_twilight_rounded : Icons.light_mode_outlined,
          color: dayNight ? scheme.primary : scheme.onSurfaceVariant,
        ),
      ),
  ];
}

class _HudIconButton extends StatelessWidget {
  const _HudIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radii = cornerSizes(context);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.90),
        borderRadius: BorderRadius.circular(radii.control),
        child: InkWell(
          borderRadius: BorderRadius.circular(radii.control),
          onTap: onPressed,
          child: Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radii.control),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Icon(icon, size: 15, color: scheme.onSurfaceVariant),
          ),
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
                        // a path is all it prints: output capped, the dialog may stay open a while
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
