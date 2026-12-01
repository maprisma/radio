import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'earth_globe.dart';
import 'favorites_panel.dart';
import 'now_playing_bar.dart';
import 'radio_model.dart';
import 'settings_page.dart';
import 'station_drawer.dart';
import 'theme.dart';

/// Main Maprisma Radio workspace: responsive top search & category filter bar,
/// resizable Favorites rail, center interactive 3D Earth globe, resizable station drawer,
/// and responsive floating Now Playing bar. Scales smoothly from 440×400 up to 4K.
class RadioHome extends StatefulWidget {
  const RadioHome({
    super.key,
    required this.model,
    required this.settings,
    required this.onSetting,
    this.windowVisible = true,
  });

  final RadioModel model;
  final Map<String, dynamic> settings;
  final void Function(String key, Object? value) onSetting;
  final bool windowVisible;

  @override
  State<RadioHome> createState() => RadioHomeState();
}

class RadioHomeState extends State<RadioHome> {
  final _globeKey = GlobalKey(debugLabel: 'earth-globe');
  final _globeController = EarthGlobeController();
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode();

  bool _showSettings = false;
  bool _favoritesOpen = true;
  bool _drawerOpen = false;
  bool _narrowInitialized = false;
  bool _isNarrowStage = false;

  // Draggable side panel widths on wide windows.
  double _favoritesWidth = 288.0;
  double _drawerWidth = 332.0;

  @override
  void initState() {
    super.initState();
    widget.model.addListener(_onModelChanged);
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    widget.model.removeListener(_onModelChanged);
    _globeController.dispose();
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _onModelChanged() {
    if (mounted) setState(() {});
  }

  /// Used by Maprisma's EscFallback (rule 5a): close topmost layer before hiding window.
  bool get hasSidePage =>
      _showSettings || _drawerOpen || widget.model.filter.query.isNotEmpty;

  void back() {
    if (_showSettings) {
      setState(() => _showSettings = false);
      return;
    }
    if (_drawerOpen) {
      setState(() => _drawerOpen = false);
      widget.model.selectCluster(null);
      return;
    }
    if (widget.model.filter.query.isNotEmpty) {
      _searchController.clear();
      widget.model.setSearchQuery('');
    }
  }

  void resetForClose() {
    if (_showSettings) setState(() => _showSettings = false);
  }

  void openWords(List<String> words) {
    for (var i = 0; i < words.length; i++) {
      if (words[i] == '--page' && i + 1 < words.length) {
        if (words[i + 1] == 'settings') {
          setState(() => _showSettings = true);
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

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    if (_showSettings) return false;
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isAltPressed || keys.isMetaPressed) {
      return false;
    }
    if (_isTextInputFocused()) return false;

    final logical = event.logicalKey;
    if (event.character == '/' || logical == LogicalKeyboardKey.slash) {
      _searchFocus.requestFocus();
      return true;
    }
    if (logical == LogicalKeyboardKey.space) {
      unawaited(widget.model.togglePlayPause());
      return true;
    }
    if (logical == LogicalKeyboardKey.keyF && !keys.isShiftPressed) {
      final active = widget.model.playback.station;
      if (active != null) {
        widget.model.toggleFavorite(active);
        return true;
      }
    }
    if (event.character == '+' ||
        logical == LogicalKeyboardKey.equal ||
        logical == LogicalKeyboardKey.add ||
        logical == LogicalKeyboardKey.numpadAdd) {
      _globeController.zoomBy(1.25);
      return true;
    }
    if (event.character == '-' ||
        logical == LogicalKeyboardKey.minus ||
        logical == LogicalKeyboardKey.numpadSubtract) {
      _globeController.zoomBy(1 / 1.25);
      return true;
    }
    if (logical == LogicalKeyboardKey.arrowLeft) {
      _globeController.nudge(0, -14);
      return true;
    }
    if (logical == LogicalKeyboardKey.arrowRight) {
      _globeController.nudge(0, 14);
      return true;
    }
    if (logical == LogicalKeyboardKey.arrowUp) {
      _globeController.nudge(12, 0);
      return true;
    }
    if (logical == LogicalKeyboardKey.arrowDown) {
      _globeController.nudge(-12, 0);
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
      final digitIdx = digits.indexOf(logical);
      if (digitIdx >= 0) {
        unawaited(_playFavoriteSlot(digitIdx));
        return true;
      }
    }

    return false;
  }

  Future<void> _playFavoriteSlot(int idx) async {
    final st = await widget.model.playFavoriteBySlot(idx);
    if (st != null && st.hasValidGeo) {
      _globeController.flyTo(
        st.lat!,
        st.lon!,
        zoom: math.max(_globeController.camera.zoom, 1.8),
      );
    }
  }

  void _playAndFly(RadioStation station) {
    unawaited(widget.model.playStation(station));
    if (station.hasValidGeo) {
      _globeController.flyTo(
        station.lat!,
        station.lon!,
        zoom: math.max(_globeController.camera.zoom, 1.9),
      );
    }
  }

  void _flyOnly(RadioStation station) {
    if (station.hasValidGeo) {
      _globeController.flyTo(
        station.lat!,
        station.lon!,
        zoom: math.max(_globeController.camera.zoom, 2.2),
      );
    }
  }

  void _onClusterTap(GlobeCluster cluster) {
    _globeController.flyTo(
      cluster.lat,
      cluster.lon,
      zoom: math.max(_globeController.camera.zoom, 2.0),
    );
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
    if (picked != null && picked.hasValidGeo) {
      _globeController.flyTo(picked.lat!, picked.lon!, zoom: 2.1);
    }
  }

  void _onFavoriteRemoved(int index, RadioStation station) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content:
              Text(trf('Removed "{0}" from favorites', [station.displayName])),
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
    final compact = maxWidth < 840;
    final favCount = widget.model.favorites.length;

    void toggleFavorites() {
      setState(() {
        _favoritesOpen = !_favoritesOpen;
        if (narrowStage && _favoritesOpen) {
          _drawerOpen = false;
          widget.model.selectCluster(null);
        }
      });
    }

    void toggleDrawer() {
      setState(() {
        final effectiveOpen =
            _drawerOpen && (!narrowStage || !_favoritesOpen);
        _drawerOpen = !effectiveOpen;
        if (!_drawerOpen) widget.model.selectCluster(null);
        if (narrowStage && _drawerOpen) _favoritesOpen = false;
      });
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
                  color:
                      _favoritesOpen ? scheme.primary : scheme.outlineVariant,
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
                  color:
                      _favoritesOpen ? scheme.primary : scheme.outlineVariant,
                ),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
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
        const SizedBox(width: 8),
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
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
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
        const SizedBox(width: 8),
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
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
              icon: const Icon(Icons.explore_rounded, size: 18),
              label: Text(tr('Surprise me')),
            ),
          ),
        const SizedBox(width: 6),
        if (compact)
          Tooltip(
            message: _drawerOpen
                ? tr('Hide station list')
                : tr('Browse station list'),
            child: IconButton.outlined(
              key: const ValueKey('toggle-drawer'),
              onPressed: toggleDrawer,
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
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
              icon: const Icon(Icons.list_rounded, size: 18),
              label: Text(tr('Stations')),
            ),
          ),
        const SizedBox(width: 4),
        IconButton(
          key: const ValueKey('open-settings'),
          tooltip: tr('Settings'),
          visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
          onPressed: () => setState(() => _showSettings = true),
          icon: const Icon(Icons.settings_rounded),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_showSettings) {
      return Scaffold(
        body: RadioSettingsPage(
          settings: widget.settings,
          model: widget.model,
          onSetting: widget.onSetting,
          onBack: () => setState(() => _showSettings = false),
        ),
      );
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final autoRotate = widget.settings['auto_rotate'] != false;
    final geoCount =
        widget.model.filteredStations.where((s) => s.hasValidGeo).length;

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
                SizedBox(height: shortWindow ? 6 : 8),
                SizedBox(
                  height: 36,
                  child: ListView.separated(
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
                SizedBox(height: shortWindow ? 6 : 10),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final maxW = constraints.maxWidth;
                      final maxH = constraints.maxHeight;
                      final tightControls = maxH < 210;

                      final globeStage = Stack(
                        fit: StackFit.expand,
                        children: [
                          EarthGlobe(
                            key: _globeKey,
                            controller: _globeController,
                            stations: widget.model.filteredStations,
                            activeStation: widget.model.playback.station,
                            selectedClusterId: widget.model.selectedCluster?.id,
                            autoRotate: autoRotate,
                            isPlaying: widget.model.playback.isActive,
                            active: widget.windowVisible,
                            onClusterTap: _onClusterTap,
                          ),
                          Positioned(
                            left: 8,
                            top: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.surfaceContainerHigh
                                    .withValues(alpha: 0.9),
                                borderRadius:
                                    BorderRadius.circular(radii.control),
                                border:
                                    Border.all(color: scheme.outlineVariant),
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
                                      margin: const EdgeInsets.only(right: 7),
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: markColors(context).running,
                                      ),
                                    ),
                                  Text(
                                    trf('{0} stations on globe', [geoCount]),
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          Positioned(
                            right: 8,
                            bottom: 8,
                            child: Container(
                              decoration: BoxDecoration(
                                color: scheme.surfaceContainerHigh
                                    .withValues(alpha: 0.92),
                                borderRadius:
                                    BorderRadius.circular(radii.control),
                                border:
                                    Border.all(color: scheme.outlineVariant),
                              ),
                              child: tightControls
                                  ? Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: _globeControlButtons(
                                        autoRotate,
                                        scheme,
                                      ),
                                    )
                                  : Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: _globeControlButtons(
                                        autoRotate,
                                        scheme,
                                      ),
                                    ),
                            ),
                          ),
                        ],
                      );

                      // Clamp side panel widths dynamically so the globe always has breathing room.
                      final maxFavW = narrowStage
                          ? math.min(300.0, math.max(200.0, maxW - 16))
                          : math.min(400.0, math.max(220.0, maxW * 0.34));
                      final maxDrawerW = narrowStage
                          ? math.min(340.0, math.max(220.0, maxW - 16))
                          : math.min(460.0, math.max(250.0, maxW * 0.38));

                      final favW = _favoritesWidth.clamp(210.0, maxFavW);
                      final drawerW = _drawerWidth.clamp(240.0, maxDrawerW);

                      final favPanel = FavoritesPanel(
                        model: widget.model,
                        width: favW,
                        onPlayAndFly: _playAndFly,
                        onFlyOnly: _flyOnly,
                        onClose: () => setState(() => _favoritesOpen = false),
                        onRemoved: _onFavoriteRemoved,
                      );

                      final drawerPanel = StationDrawer(
                        model: widget.model,
                        width: drawerW,
                        onPlayAndFly: _playAndFly,
                        onClose: () {
                          setState(() => _drawerOpen = false);
                          widget.model.selectCluster(null);
                        },
                        onClearCluster: () => widget.model.selectCluster(null),
                      );

                      if (narrowStage) {
                        return Stack(
                          children: [
                            globeStage,
                            if (_favoritesOpen)
                              Positioned(
                                left: 0,
                                top: 0,
                                bottom: 0,
                                child: favPanel,
                              ),
                            if (_drawerOpen && !_favoritesOpen)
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
                          if (_favoritesOpen) ...[
                            favPanel,
                            _PanelResizeHandle(
                              onDrag: (dx) => setState(() {
                                _favoritesWidth =
                                    (_favoritesWidth + dx).clamp(210.0, maxFavW);
                              }),
                            ),
                          ],
                          Expanded(child: globeStage),
                          if (_drawerOpen) ...[
                            _PanelResizeHandle(
                              onDrag: (dx) => setState(() {
                                _drawerWidth =
                                    (_drawerWidth - dx).clamp(240.0, maxDrawerW);
                              }),
                            ),
                            drawerPanel,
                          ],
                        ],
                      );
                    },
                  ),
                ),
                SizedBox(height: shortWindow ? 6 : 10),
                NowPlayingBar(
                  model: widget.model,
                  onLocateStation: _flyOnly,
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  List<Widget> _globeControlButtons(bool autoRotate, ColorScheme scheme) => [
        IconButton(
          tooltip: tr('Zoom in (+)'),
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          onPressed: () => _globeController.zoomBy(1.3),
          icon: const Icon(Icons.add_rounded),
        ),
        IconButton(
          tooltip: tr('Zoom out (-)'),
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          onPressed: () => _globeController.zoomBy(1 / 1.3),
          icon: const Icon(Icons.remove_rounded),
        ),
        IconButton(
          tooltip: tr('Reset globe view'),
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          onPressed: _globeController.resetView,
          icon: const Icon(Icons.my_location_rounded),
        ),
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
      ];
}

class _PanelResizeHandle extends StatefulWidget {
  const _PanelResizeHandle({required this.onDrag});
  final void Function(double deltaX) onDrag;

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
        onHorizontalDragEnd: (_) => setState(() => _dragging = false),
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
