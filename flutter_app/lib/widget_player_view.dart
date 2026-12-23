import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'radio_model.dart';
import 'schedule_format.dart';
import 'station_badge.dart';
import 'theme.dart';
import 'widget_background.dart';

enum _WidgetFilter { all, stations, podcasts, music, playlists }

bool _reduceMotionOf(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ||
    MediaQuery.accessibleNavigationOf(context);

Widget _maybeAnimatedSize({
  required bool reduceMotion,
  required Duration duration,
  required Widget child,
}) => reduceMotion
    ? child
    : AnimatedSize(
        duration: duration,
        curve: Curves.easeOutCubic,
        child: child,
      );

/// Compact, day-to-day Widget Player layout:
/// - Translucent-friendly Now Playing hero card with tactile micro-animations,
///   scroll-wheel volume, drag-safe podcast seek, and favorite toggle
/// - Glanceable schedule indicator pill, next-schedule strip, and collapsible
///   inline schedule drawer (toggle entries, pause all, quick-add)
/// - Unified search across favorites, radio directory, and podcasts
/// - Full podcast support: Continue listening resumable episodes, active show
///   highlight & equalizer, feed loading/error states, and inline episode drawer
/// - Per-station schedule badges and keyboard shortcut slots (1–9)
class WidgetPlayerView extends StatefulWidget {
  const WidgetPlayerView({
    super.key,
    required this.model,
    required this.onOpenFullApp,
    required this.onOpenSettings,
    required this.onPlayStation,
    required this.onToggleFavorite,
    this.searchFocusNode,
    this.onOpenSchedule,
    this.onAddSchedule,
    this.onCopyTrack,
    this.widgetAnimations = true,
    this.widgetBackground = 'none',
    this.widgetBackgroundColor = 'rainbow',
    this.windowVisible = true,
    this.alwaysOnTop = false,
    this.onToggleAlwaysOnTop,
    this.onSnapSize,
  });

  final RadioModel model;
  final VoidCallback onOpenFullApp;
  final VoidCallback onOpenSettings;
  final ValueChanged<RadioStation> onPlayStation;
  final ValueChanged<RadioStation> onToggleFavorite;
  final FocusNode? searchFocusNode;
  final VoidCallback? onOpenSchedule;
  final void Function({RadioStation? station})? onAddSchedule;
  final VoidCallback? onCopyTrack;
  final bool widgetAnimations;
  final String widgetBackground;
  final String widgetBackgroundColor;
  final bool windowVisible;
  final bool alwaysOnTop;
  final VoidCallback? onToggleAlwaysOnTop;
  final void Function(int width, int height)? onSnapSize;

  @override
  State<WidgetPlayerView> createState() => WidgetPlayerViewState();
}

enum _WidgetTier { strip, card, drawer }

class WidgetPlayerViewState extends State<WidgetPlayerView> {
  late final TextEditingController _searchCtrl;
  final MenuController _stripVolumeMenu = MenuController();
  _WidgetFilter _filter = _WidgetFilter.all;
  _WidgetTier? _tier;
  String _query = '';
  double? _draggingSec;
  String? _lastContributionId;
  bool _schedulesExpanded = false;
  String? _expandedPodcastId;

  bool get hasOpenOverlay =>
      _stripVolumeMenu.isOpen || _schedulesExpanded || _expandedPodcastId != null;

  bool closeOpenOverlay() {
    if (_stripVolumeMenu.isOpen) {
      _stripVolumeMenu.close();
      return true;
    }
    if (_schedulesExpanded) {
      setState(() => _schedulesExpanded = false);
      return true;
    }
    if (_expandedPodcastId != null) {
      setState(() => _expandedPodcastId = null);
      return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    _query = widget.model.filter.query;
    _searchCtrl = TextEditingController(text: _query);
    _lastContributionId = widget.model.playback.contribution?.id;
    widget.model.addListener(_syncFromModel);
  }

  @override
  void didUpdateWidget(covariant WidgetPlayerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model != widget.model) {
      oldWidget.model.removeListener(_syncFromModel);
      widget.model.addListener(_syncFromModel);
      _syncFromModel();
    }
  }

  @override
  void dispose() {
    widget.model.removeListener(_syncFromModel);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _syncFromModel() {
    final modelQuery = widget.model.filter.query;
    final contribId = widget.model.playback.contribution?.id;
    var dirty = false;
    if (modelQuery != _query) {
      _query = modelQuery;
      if (_searchCtrl.text != modelQuery) {
        _searchCtrl.value = TextEditingValue(
          text: modelQuery,
          selection: TextSelection.collapsed(offset: modelQuery.length),
        );
      }
      dirty = true;
    }
    if (contribId != _lastContributionId) {
      _lastContributionId = contribId;
      if (_draggingSec != null) {
        _draggingSec = null;
        dirty = true;
      }
    }
    if (dirty && mounted) {
      setState(() {});
    }
  }

  void _onSearchChanged(String value) {
    setState(() => _query = value);
    widget.model.setSearchQuery(value, triggerRemote: false);
    if (value.trim().isEmpty) {
      widget.model.setPodcastQuery('');
    } else {
      widget.model.clearPodcastSearchResults();
    }
  }

  void _onSearchSubmitted(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return;
    if (trimmed != widget.model.podcastQuery.trim()) {
      widget.model.clearPodcastSearchResults();
    }
    widget.model.setSearchQuery(trimmed, triggerRemote: false);
    unawaited(widget.model.submitSearch());
    widget.model.setPodcastQuery(trimmed, immediate: true);
  }

  void _clearSearch() {
    _searchCtrl.clear();
    setState(() => _query = '');
    widget.model.setSearchQuery('', triggerRemote: false);
    widget.model.setPodcastQuery('');
    widget.searchFocusNode?.requestFocus();
  }

  void _onVolumeScroll(PointerSignalEvent signal, PlaybackSnapshot pb) {
    if (signal is! PointerScrollEvent || signal.scrollDelta.dy == 0) return;
    final step = signal.scrollDelta.dy > 0 ? -5.0 : 5.0;
    if (pb.muted) {
      if (step < 0) return;
      unawaited(widget.model.toggleMute());
      final next = (pb.volume > 0 ? pb.volume : step).clamp(0.0, 100.0);
      unawaited(widget.model.setVolume(next));
    } else {
      final next = (pb.volume + step).clamp(0.0, 100.0);
      unawaited(widget.model.setVolume(next));
    }
  }

  void _playFallbackOrToggle(PlaybackSnapshot pb) {
    final model = widget.model;
    final hasMedia = pb.station != null || pb.contribution != null;
    final isBusy =
        pb.status == PlaybackStatus.connecting ||
        pb.status == PlaybackStatus.buffering;
    if (pb.isActive || isBusy) {
      unawaited(model.togglePlayPause());
    } else if (hasMedia) {
      unawaited(model.resumePlayback());
    } else if (model.favorites.isNotEmpty) {
      unawaited(model.playFavoriteBySlot(0));
    } else if (model.favoritePodcasts.isNotEmpty) {
      unawaited(model.playFavoritePodcast(model.favoritePodcasts.first));
    } else if (model.resumableEpisodes.isNotEmpty) {
      final ep = model.resumableEpisodes.first.toContribution();
      if (ep != null) unawaited(model.playContribution(ep));
    } else if (model.streamingFavorites.isNotEmpty) {
      unawaited(model.playStreamingItem(model.streamingFavorites.first));
    }
  }

  bool _matchesShow(PodcastShow show, AudioContribution item) {
    final showTitle = show.title.trim().toLowerCase();
    if (showTitle.isEmpty) return false;
    final itemShow = item.showTitle.trim().toLowerCase();
    final itemBroadcaster = item.broadcaster.trim().toLowerCase();
    return (itemShow.isNotEmpty && itemShow == showTitle) ||
        (itemBroadcaster.isNotEmpty && itemBroadcaster == showTitle);
  }

  bool _progressMatchesShow(PodcastShow show, PodcastProgress prog) {
    final showTitle = show.title.trim().toLowerCase();
    if (showTitle.isEmpty) return false;
    final pShow = prog.showTitle.trim().toLowerCase();
    final pBroadcaster = prog.broadcaster.trim().toLowerCase();
    return (pShow.isNotEmpty && pShow == showTitle) ||
        (pBroadcaster.isNotEmpty && pBroadcaster == showTitle);
  }

  PodcastShow? _findPlayingPodcastShow(AudioContribution? contrib) {
    if (contrib == null) return null;
    final model = widget.model;
    final candidates = <PodcastShow>[
      ...model.favoritePodcasts,
      ...model.podcastSubscriptions,
      if (model.selectedPodcastShow != null) model.selectedPodcastShow!,
      ...model.podcastShowResults,
    ];
    for (final show in candidates) {
      if (_matchesShow(show, contrib)) return show;
    }
    return null;
  }

  PodcastProgress? _latestResumableForShow(PodcastShow show) {
    for (final prog in widget.model.resumableEpisodes) {
      if (_progressMatchesShow(show, prog)) return prog;
    }
    return null;
  }

  void _togglePodcastExpand(PodcastShow show) {
    if (_expandedPodcastId == show.id) {
      setState(() => _expandedPodcastId = null);
      return;
    }
    setState(() => _expandedPodcastId = show.id);
    if (widget.model.selectedPodcastShow?.id != show.id ||
        widget.model.selectedPodcastEpisodes.isEmpty) {
      unawaited(widget.model.openPodcastShow(show));
    }
  }

  String _formatDuration(double seconds) {
    final total = seconds.isFinite && seconds > 0 ? seconds.round() : 0;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$m:$ss';
  }

  String _formatRemaining(PodcastProgress prog) {
    if (prog.durationSec > prog.positionSec && prog.durationSec > 0) {
      return trf('{0} left', [_formatDuration(prog.durationSec - prog.positionSec)]);
    }
    return _formatDuration(prog.positionSec);
  }

  Map<String, ScheduleEntry> _nextScheduleByStation() {
    final map = <String, ScheduleEntry>{};
    for (final e in widget.model.pendingSchedules) {
      map.putIfAbsent(e.station.uuid, () => e);
    }
    return map;
  }

  List<PodcastShow> _dedupedSubscribedShows() {
    final favIds = {for (final p in widget.model.favoritePodcasts) p.id};
    return [
      for (final s in widget.model.podcastSubscriptions)
        if (!favIds.contains(s.id)) s,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final model = widget.model;
    final pb = model.playback;
    final reduceMotion = !widget.widgetAnimations || _reduceMotionOf(context);
    final textScaled = MediaQuery.textScalerOf(context).scale(14);

    return Scaffold(
      key: const ValueKey('widget-player-view'),
      body: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: WidgetAnimatedBackground(
              style: widget.widgetBackground,
              colorPalette: widget.widgetBackgroundColor,
              animate: widget.widgetAnimations,
              playing: pb.isActive || (model.externalMedia?.isPlaying ?? false),
              visible: widget.windowVisible,
            ),
          ),
          if (widget.widgetBackground != 'none')
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow.withValues(alpha: 0.28),
                  ),
                ),
              ),
            ),
          LayoutBuilder(
            builder: (context, constraints) {
          final maxH = constraints.maxHeight;
          final compact = constraints.maxWidth < 460 || textScaled > 18;
          final narrowTransport = constraints.maxWidth < 380 || textScaled > 17;
          final tier = _resolveTier(maxH);
          _tier = tier;

          void cycleSnapSize() {
            if (widget.onSnapSize == null) return;
            switch (tier) {
              case _WidgetTier.strip:
                widget.onSnapSize!(380, 320);
              case _WidgetTier.card:
                widget.onSnapSize!(400, 560);
              case _WidgetTier.drawer:
                widget.onSnapSize!(380, 120);
            }
          }

          if (tier == _WidgetTier.strip) {
            return _buildStripTier(
              context,
              theme,
              scheme,
              radii.control,
              pb,
              maxWidth: constraints.maxWidth,
              reduceMotion: reduceMotion,
              onCycleSnap: cycleSnapSize,
            );
          }

          if (tier == _WidgetTier.card) {
            return _buildCardTier(
              context,
              theme,
              scheme,
              radii.board,
              radii.control,
              pb,
              compact: compact,
              narrowTransport: narrowTransport,
              reduceMotion: reduceMotion,
              onCycleSnap: cycleSnapSize,
            );
          }

          final shortWindow = maxH < 480;
          final pad = compact ? 10.0 : 14.0;
          final hasQuery = _query.trim().isNotEmpty;
          final showScheduleStrip =
              model.scheduleEntries.isNotEmpty || _schedulesExpanded;

          final header = FocusTraversalGroup(
            child: _buildHeader(
              context,
              theme,
              scheme,
              pb,
              compact: compact,
              reduceMotion: reduceMotion,
              onCycleSnap: cycleSnapSize,
            ),
          );

          final topControls = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FocusTraversalGroup(
                child: _buildHeroCard(
                  context,
                  theme,
                  scheme,
                  radii.board,
                  radii.control,
                  pb,
                  compact: compact,
                  narrowTransport: narrowTransport,
                  reduceMotion: reduceMotion,
                ),
              ),
              if (showScheduleStrip) ...[
                const SizedBox(height: 8),
                FocusTraversalGroup(
                  child: _buildScheduleSection(
                    context,
                    theme,
                    scheme,
                    radii.control,
                    reduceMotion: reduceMotion,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              FocusTraversalGroup(
                child: _buildSearchBar(
                  context,
                  theme,
                  scheme,
                  radii.control,
                  reduceMotion: reduceMotion,
                ),
              ),
              if (!hasQuery) ...[
                const SizedBox(height: 8),
                FocusTraversalGroup(
                  child: _buildFilterChips(context, scheme),
                ),
              ],
              _maybeAnimatedSize(
                reduceMotion: reduceMotion,
                duration: const Duration(milliseconds: 180),
                child: model.podcastFeedError != null
                    ? Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: _buildPodcastErrorBanner(
                          context,
                          theme,
                          scheme,
                          radii.control,
                          model.podcastFeedError!,
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
              const SizedBox(height: 8),
            ],
          );

          if (shortWindow) {
            return KeyedSubtree(
              key: const ValueKey('widget-tier-drawer'),
              child: Padding(
                padding: EdgeInsets.all(pad),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    header,
                    const SizedBox(height: 8),
                    Expanded(
                      child: FocusTraversalGroup(
                        child: CustomScrollView(
                          slivers: [
                            SliverToBoxAdapter(child: topControls),
                            ..._buildContentSlivers(
                              context,
                              theme,
                              scheme,
                              radii.control,
                              pb,
                              hasQuery: hasQuery,
                              reduceMotion: reduceMotion,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          return KeyedSubtree(
            key: const ValueKey('widget-tier-drawer'),
            child: Padding(
              padding: EdgeInsets.all(pad),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  header,
                  const SizedBox(height: 10),
                  topControls,
                  Expanded(
                    child: FocusTraversalGroup(
                      child: hasQuery
                          ? _buildSearchResults(
                              context,
                              theme,
                              scheme,
                              radii.control,
                              pb,
                              reduceMotion: reduceMotion,
                            )
                          : _buildFavoritesList(
                              context,
                              theme,
                              scheme,
                              radii.control,
                              pb,
                              reduceMotion: reduceMotion,
                            ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
        ],
      ),
    );
  }

  List<Widget> _buildContentSlivers(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    double controlRadius,
    PlaybackSnapshot pb, {
    required bool hasQuery,
    required bool reduceMotion,
  }) {
    final items = hasQuery
        ? _buildSearchItems(
            context,
            theme,
            scheme,
            controlRadius,
            pb,
            reduceMotion: reduceMotion,
          )
        : _buildFavoriteItems(
            context,
            theme,
            scheme,
            controlRadius,
            pb,
            reduceMotion: reduceMotion,
          );
    if (items == null) {
      return [
        SliverToBoxAdapter(
          child: hasQuery
              ? _buildSearchEmptyState(theme, scheme)
              : _buildFavoritesEmptyState(theme, scheme),
        ),
      ];
    }
    return [
      SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, index) => items[index],
          childCount: items.length,
        ),
      ),
    ];
  }

  _WidgetTier _resolveTier(double maxH) {
    final prev = _tier;
    if (prev == null) {
      if (maxH < 220) return _WidgetTier.strip;
      if (maxH < 500) return _WidgetTier.card;
      return _WidgetTier.drawer;
    }
    switch (prev) {
      case _WidgetTier.strip:
        if (maxH >= 500) return _WidgetTier.drawer;
        if (maxH >= 240) return _WidgetTier.card;
        return _WidgetTier.strip;
      case _WidgetTier.card:
        if (maxH < 200) return _WidgetTier.strip;
        if (maxH >= 500) return _WidgetTier.drawer;
        return _WidgetTier.card;
      case _WidgetTier.drawer:
        if (maxH < 200) return _WidgetTier.strip;
        if (maxH < 440) return _WidgetTier.card;
        return _WidgetTier.drawer;
    }
  }

  Widget _buildStripTier(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    double controlRadius,
    PlaybackSnapshot pb, {
    required double maxWidth,
    required bool reduceMotion,
    required VoidCallback onCycleSnap,
  }) {
    final model = widget.model;
    final st = pb.station;
    final contrib = pb.contribution;
    final isOnDemand = pb.isOnDemand;
    final hasMedia = st != null || contrib != null;
    final localActive =
        pb.isActive ||
        pb.status == PlaybackStatus.connecting ||
        pb.status == PlaybackStatus.buffering;
    final ext = !localActive ? model.externalMedia : null;
    final isExternal =
        ext != null &&
        (ext.isPlaying || !hasMedia || pb.status == PlaybackStatus.stopped);
    final isPlaying = isExternal
        ? ext.isPlaying
        : (pb.status == PlaybackStatus.playing);
    final isBusy =
        !isExternal &&
        (pb.status == PlaybackStatus.connecting ||
            pb.status == PlaybackStatus.buffering);

    final primaryLabel = isExternal
        ? ext.title
        : (isOnDemand
            ? (contrib?.title ?? st?.displayName ?? tr('Podcast'))
            : (pb.streamTitle.isNotEmpty
                  ? pb.streamTitle
                  : (st?.displayName ?? tr('Ready to listen'))));
    final secondaryLabel =
        (!isExternal && pb.status == PlaybackStatus.error && pb.errorMessage != null)
            ? tr(pb.errorMessage!)
            : (isExternal
                ? '${ext.provider.label} · ${ext.subtitle}'
                : (isOnDemand
                    ? (contrib?.showTitle.isNotEmpty == true
                          ? contrib!.showTitle
                          : (contrib?.broadcaster ?? ''))
                    : (st?.displayName ?? tr('Pick a favorite or search below'))));

    final canPlayOrResume =
        hasMedia ||
        isExternal ||
        model.favorites.isNotEmpty ||
        model.favoritePodcasts.isNotEmpty ||
        model.resumableEpisodes.isNotEmpty ||
        model.streamingFavorites.isNotEmpty;

    const btnConstraints = BoxConstraints(minWidth: 28, minHeight: 28);
    final stripBtnStyle = IconButton.styleFrom(
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      minimumSize: const Size(28, 28),
      fixedSize: const Size(28, 28),
      padding: EdgeInsets.zero,
    );

    return KeyedSubtree(
      key: const ValueKey('widget-tier-strip'),
      child: FocusTraversalGroup(
        child: Listener(
        onPointerSignal: (signal) => _onVolumeScroll(signal, pb),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: (pb.isActive || isPlaying)
                    ? Color.lerp(
                        scheme.surfaceContainerLow,
                        scheme.primaryContainer,
                        0.14,
                      )
                    : scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(controlRadius),
                border: Border.all(
                  color: !isExternal && pb.status == PlaybackStatus.error
                      ? scheme.error.withValues(alpha: 0.6)
                      : ((pb.isActive || isPlaying)
                            ? scheme.primary.withValues(alpha: 0.42)
                            : scheme.outlineVariant.withValues(alpha: 0.75)),
                ),
                boxShadow: (pb.isActive || isPlaying) && !reduceMotion
                    ? [
                        BoxShadow(
                          color: scheme.primary.withValues(alpha: 0.10),
                          blurRadius: 10,
                          offset: const Offset(0, 2),
                        ),
                      ]
                    : const [],
              ),
              child: Row(
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      if (isExternal)
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer,
                            borderRadius: BorderRadius.circular(controlRadius),
                          ),
                          child: Icon(
                            Icons.music_note_rounded,
                            color: scheme.onPrimaryContainer,
                            size: 22,
                          ),
                        )
                      else if (isOnDemand)
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer,
                            borderRadius: BorderRadius.circular(controlRadius),
                          ),
                          child: Icon(
                            Icons.podcasts_rounded,
                            color: scheme.onPrimaryContainer,
                            size: 22,
                          ),
                        )
                      else if (st != null)
                        StationBadge(
                          station: st,
                          size: 44,
                          active: pb.isActive,
                        )
                      else
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(controlRadius),
                          ),
                          child: Icon(
                            Icons.radio_rounded,
                            color: scheme.onSurfaceVariant,
                            size: 20,
                          ),
                        ),
                      Positioned(
                        right: -2,
                        bottom: -2,
                        child: _PulsingDot(
                          active: pb.isActive,
                          color: pb.status == PlaybackStatus.error
                              ? scheme.error
                              : (pb.isActive
                                    ? markColors(context).running
                                    : scheme.onSurfaceVariant.withValues(
                                        alpha: 0.72,
                                      )),
                          reduceMotion: reduceMotion,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        InkWell(
                          borderRadius: BorderRadius.circular(4),
                          onTap: !isExternal &&
                                  !isOnDemand &&
                                  st != null &&
                                  widget.onCopyTrack != null
                              ? widget.onCopyTrack
                              : null,
                          child: Text(
                            primaryLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        if (!isExternal && isOnDemand && pb.durationSec > 0)
                          ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: LinearProgressIndicator(
                              minHeight: 4,
                              value: (pb.positionSec / pb.durationSec).clamp(
                                0.0,
                                1.0,
                              ),
                            ),
                          )
                        else
                          Row(
                            children: [
                              if (isPlaying) ...[
                                _WidgetEqualizer(
                                  playing: true,
                                  color: accentText(context),
                                  reduceMotion: reduceMotion,
                                ),
                                const SizedBox(width: 5),
                              ],
                              Expanded(
                                child: Text(
                                  secondaryLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: isExternal
                        ? tr('Previous track')
                        : (isOnDemand
                              ? tr('Back 15s')
                              : tr('Previous station')),
                    constraints: btnConstraints,
                    style: stripBtnStyle,
                    onPressed: () => unawaited(
                      isExternal
                          ? model.externalPrevious()
                          : (isOnDemand
                              ? model.seekRelative(-15)
                              : model.stepStation(-1)),
                    ),
                    icon: Icon(
                      !isExternal && isOnDemand
                          ? Icons.replay_rounded
                          : Icons.skip_previous_rounded,
                      size: 18,
                    ),
                  ),
                  _TactilePlayButton(
                    key: const ValueKey('widget-play-pause'),
                    isPlaying: isPlaying,
                    isBusy: isBusy,
                    enabled: canPlayOrResume,
                    reduceMotion: reduceMotion,
                    size: 34,
                    onPressed: () => isExternal
                        ? unawaited(model.externalPlayPause())
                        : _playFallbackOrToggle(pb),
                  ),
                  IconButton(
                    tooltip: isExternal
                        ? tr('Next track')
                        : (isOnDemand
                              ? tr('Forward 30s')
                              : tr('Next station')),
                    constraints: btnConstraints,
                    style: stripBtnStyle,
                    onPressed: () => unawaited(
                      isExternal
                          ? model.externalNext()
                          : (isOnDemand
                              ? model.seekRelative(30)
                              : model.stepStation(1)),
                    ),
                    icon: Icon(
                      !isExternal && isOnDemand
                          ? Icons.forward_30_rounded
                          : Icons.skip_next_rounded,
                      size: 18,
                    ),
                  ),
                  MenuAnchor(
                    controller: _stripVolumeMenu,
                    menuChildren: [
                      SizedBox(
                        width: 190,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Row(
                            children: [
                              IconButton(
                                tooltip: pb.muted ? tr('Unmute') : tr('Mute'),
                                constraints: btnConstraints,
                                style: stripBtnStyle,
                                onPressed: () => unawaited(model.toggleMute()),
                                icon: Icon(
                                  pb.muted || pb.volume == 0
                                      ? Icons.volume_off_rounded
                                      : Icons.volume_up_rounded,
                                  size: 17,
                                ),
                              ),
                              Expanded(
                                child: Semantics(
                                  label: tr('Volume'),
                                  child: Slider(
                                    value: pb.muted ? 0 : pb.volume.clamp(0, 100),
                                    min: 0,
                                    max: 100,
                                    semanticFormatterCallback: (v) => '${v.round()}%',
                                    onChanged: (v) {
                                      if (pb.muted && v > 0) {
                                        unawaited(model.toggleMute());
                                      }
                                      unawaited(model.setVolume(v));
                                    },
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    builder: (context, controller, child) => IconButton(
                      key: const ValueKey('widget-strip-volume'),
                      tooltip: isExternal
                          ? tr('Local radio volume')
                          : tr('Volume'),
                      constraints: btnConstraints,
                      style: stripBtnStyle,
                      onPressed: () => controller.isOpen
                          ? controller.close()
                          : controller.open(),
                      icon: Icon(
                        pb.muted || pb.volume == 0
                            ? Icons.volume_off_rounded
                            : (pb.volume < 45
                                  ? Icons.volume_down_rounded
                                  : Icons.volume_up_rounded),
                        size: 17,
                        color: pb.muted ? scheme.error : null,
                      ),
                    ),
                  ),
                  if (widget.onSnapSize != null)
                    IconButton(
                      key: const ValueKey('widget-snap-size'),
                      tooltip: tr('Expand to Card view'),
                      constraints: btnConstraints,
                      style: stripBtnStyle,
                      onPressed: onCycleSnap,
                      icon: const Icon(Icons.aspect_ratio_rounded, size: 17),
                    ),
                  if (widget.onToggleAlwaysOnTop != null && maxWidth >= 310)
                    IconButton(
                      key: const ValueKey('widget-pin-topmost'),
                      tooltip: widget.alwaysOnTop
                          ? tr('Unpin from top')
                          : tr('Keep always on top'),
                      constraints: btnConstraints,
                      style: stripBtnStyle,
                      onPressed: widget.onToggleAlwaysOnTop,
                      icon: Icon(
                        widget.alwaysOnTop
                            ? Icons.push_pin_rounded
                            : Icons.push_pin_outlined,
                        size: 17,
                        color: widget.alwaysOnTop ? accentText(context) : null,
                      ),
                    ),
                  IconButton(
                    key: const ValueKey('widget-open-full-app'),
                    tooltip: tr('Open Full App'),
                    constraints: btnConstraints,
                    style: stripBtnStyle,
                    onPressed: widget.onOpenFullApp,
                    icon: const Icon(Icons.open_in_full_rounded, size: 16),
                  ),
                ],
              ),
            ),
          ),
        ),
        ),
      ),
    );
  }

  Widget _buildCardTier(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    double boardRadius,
    double controlRadius,
    PlaybackSnapshot pb, {
    required bool compact,
    required bool narrowTransport,
    required bool reduceMotion,
    required VoidCallback onCycleSnap,
  }) {
    final model = widget.model;
    final favs = model.favorites;
    final presetCount = math.min(9, favs.length);
    final pad = compact ? 10.0 : 12.0;

    return KeyedSubtree(
      key: const ValueKey('widget-tier-card'),
      child: Padding(
        padding: EdgeInsets.all(pad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(
              context,
              theme,
              scheme,
              pb,
              compact: true,
              reduceMotion: reduceMotion,
              onCycleSnap: onCycleSnap,
              showSchedule: false,
            ),
            const SizedBox(height: 8),
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildHeroCard(
                      context,
                      theme,
                      scheme,
                      boardRadius,
                      controlRadius,
                      pb,
                      compact: compact,
                      narrowTransport: narrowTransport,
                      reduceMotion: reduceMotion,
                    ),
                    const SizedBox(height: 8),
                    if (presetCount > 0)
                      SizedBox(
                        key: const ValueKey('widget-quick-presets'),
                        height: 36,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: presetCount,
                          separatorBuilder: (_, _) => const SizedBox(width: 6),
                          itemBuilder: (context, index) {
                            final st = favs[index];
                            final isCurrent =
                                !pb.isOnDemand && pb.station?.uuid == st.uuid;
                            return ActionChip(
                              avatar: CircleAvatar(
                                radius: 9,
                                backgroundColor: isCurrent
                                    ? scheme.primary
                                    : scheme.surfaceContainerHighest,
                                child: Text(
                                  '${index + 1}',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: isCurrent
                                        ? scheme.onPrimary
                                        : scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              label: Text(
                                st.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              side: isCurrent
                                  ? BorderSide(color: scheme.primary)
                                  : null,
                              onPressed: () => widget.onPlayStation(st),
                            );
                          },
                        ),
                      )
                    else
                      Padding(
                        key: const ValueKey('widget-quick-presets'),
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Text(
                          tr(
                            'Click the star on any station to save it here for instant tuning.',
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    if (model.streamingFavorites.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      SizedBox(
                        key: const ValueKey('widget-streaming-presets'),
                        height: 34,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: math.min(9, model.streamingFavorites.length),
                          separatorBuilder: (_, _) => const SizedBox(width: 6),
                          itemBuilder: (context, index) {
                            final item = model.streamingFavorites[index];
                            return ActionChip(
                              avatar: const Icon(Icons.music_note_rounded, size: 15),
                              label: Text(
                                item.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onPressed: () =>
                                  unawaited(model.playStreamingItem(item)),
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    PlaybackSnapshot pb, {
    required bool compact,
    required bool reduceMotion,
    VoidCallback? onCycleSnap,
    bool showSchedule = true,
  }) {
    final model = widget.model;
    final nextSched = model.nextPendingSchedule;
    final paused = model.schedulesPaused;
    final timerFailed = model.scheduleTimerFailed;
    final hasSchedules = model.scheduleEntries.isNotEmpty;
    final pendingCount = model.pendingSchedules.length;
    final zone = model.scheduleZone;

    final schedIcon = timerFailed
        ? Icons.alarm_off_rounded
        : (paused
              ? Icons.alarm_off_rounded
              : (nextSched != null
                    ? Icons.alarm_on_rounded
                    : Icons.alarm_rounded));
    final schedColor = timerFailed
        ? scheme.error
        : (nextSched != null && !paused
              ? accentText(context)
              : scheme.onSurfaceVariant);
    final schedTooltip = timerFailed
        ? tr('Schedule timer unavailable')
        : (paused
              ? tr('Schedules paused')
              : (nextSched != null
                    ? '${tr('Next schedule')}: ${scheduleTime(nextSched.nextFireEpoch, zone)} · ${nextSched.station.displayName}'
                    : tr('Schedule')));

    return Row(
      children: [
        _PulsingDot(
          active: pb.isActive,
          color: pb.status == PlaybackStatus.error
              ? scheme.error
              : (pb.isActive
                    ? markColors(context).running
                    : scheme.onSurfaceVariant.withValues(alpha: 0.72)),
          reduceMotion: reduceMotion,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              tr('Audio Atlas'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
              ),
            ),
          ),
        ),
        if (showSchedule) ...[
          Tooltip(
            message: schedTooltip,
            excludeFromSemantics: !compact && nextSched != null && !paused,
            child: compact || nextSched == null || paused
                ? IconButton(
                    key: const ValueKey('widget-schedules-toggle'),
                    tooltip: schedTooltip,
                    constraints: const BoxConstraints(
                      minWidth: 38,
                      minHeight: 38,
                    ),
                    onPressed: () => setState(
                      () => _schedulesExpanded = !_schedulesExpanded,
                    ),
                    icon: Badge(
                      isLabelVisible: hasSchedules && pendingCount > 0 && !paused,
                      label: Text(
                        '$pendingCount',
                        style: const TextStyle(fontSize: 11),
                      ),
                      backgroundColor: timerFailed
                          ? scheme.error
                          : scheme.primary,
                      child: Icon(schedIcon, size: 19, color: schedColor),
                    ),
                  )
                : OutlinedButton.icon(
                    key: const ValueKey('widget-schedules-toggle'),
                    onPressed: () => setState(
                      () => _schedulesExpanded = !_schedulesExpanded,
                    ),
                    icon: Icon(schedIcon, size: 15, color: schedColor),
                    label: Text(
                      scheduleTime(nextSched.nextFireEpoch, zone),
                      style: const TextStyle(
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 38),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                  ),
          ),
          const SizedBox(width: 4),
        ],
        if (widget.onSnapSize != null && onCycleSnap != null)
          IconButton(
            key: const ValueKey('widget-snap-size'),
            tooltip: tr('Snap widget size'),
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            onPressed: onCycleSnap,
            icon: const Icon(Icons.aspect_ratio_rounded, size: 18),
          ),
        if (widget.onToggleAlwaysOnTop != null)
          IconButton(
            key: const ValueKey('widget-pin-topmost'),
            tooltip: widget.alwaysOnTop
                ? tr('Unpin from top')
                : tr('Keep always on top'),
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            onPressed: widget.onToggleAlwaysOnTop,
            icon: Icon(
              widget.alwaysOnTop
                  ? Icons.push_pin_rounded
                  : Icons.push_pin_outlined,
              size: 18,
              color: widget.alwaysOnTop ? accentText(context) : null,
            ),
          ),
        Tooltip(
          message: tr('Open Full App'),
          excludeFromSemantics: !compact,
          child: compact
              ? IconButton.outlined(
                  key: const ValueKey('widget-open-full-app'),
                  tooltip: tr('Open Full App'),
                  constraints: const BoxConstraints(
                    minWidth: 38,
                    minHeight: 38,
                  ),
                  onPressed: widget.onOpenFullApp,
                  icon: const Icon(Icons.open_in_full_rounded, size: 17),
                )
              : OutlinedButton.icon(
                  key: const ValueKey('widget-open-full-app'),
                  onPressed: widget.onOpenFullApp,
                  icon: const Icon(Icons.open_in_full_rounded, size: 15),
                  label: Text(tr('Full app')),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                ),
        ),
        const SizedBox(width: 2),
        IconButton(
          key: const ValueKey('widget-open-settings'),
          tooltip: tr('Settings'),
          constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
          onPressed: widget.onOpenSettings,
          icon: const Icon(Icons.settings_rounded, size: 19),
        ),
      ],
    );
  }

  Widget _buildHeroCard(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    double cardRadius,
    double controlRadius,
    PlaybackSnapshot pb, {
    required bool compact,
    required bool narrowTransport,
    required bool reduceMotion,
  }) {
    final model = widget.model;
    final st = pb.station;
    final contrib = pb.contribution;
    final isOnDemand = pb.isOnDemand;
    final hasMedia = st != null || contrib != null;
    final localActive =
        pb.isActive ||
        pb.status == PlaybackStatus.connecting ||
        pb.status == PlaybackStatus.buffering;
    final ext = !localActive ? model.externalMedia : null;
    final isExternal =
        ext != null &&
        (ext.isPlaying || !hasMedia || pb.status == PlaybackStatus.stopped);
    final isPlaying = isExternal
        ? ext.isPlaying
        : (pb.status == PlaybackStatus.playing);
    final isBusy =
        !isExternal &&
        (pb.status == PlaybackStatus.connecting ||
            pb.status == PlaybackStatus.buffering);

    final primaryLabel = isExternal
        ? ext.title
        : (isOnDemand
            ? (contrib?.title ?? st?.displayName ?? tr('Podcast'))
            : (pb.streamTitle.isNotEmpty
                  ? pb.streamTitle
                  : (st?.displayName ?? tr('Ready to listen'))));
    final secondaryLabel = isExternal
        ? '${ext.provider.label} · ${ext.subtitle}'
        : (isOnDemand
            ? (contrib?.showTitle.isNotEmpty == true
                  ? contrib!.showTitle
                  : (contrib?.broadcaster ?? ''))
            : (st?.displayName ?? tr('Pick a favorite or search below')));

    final playingShow = !isExternal && isOnDemand ? _findPlayingPodcastShow(contrib) : null;
    final isFav = !isExternal && (isOnDemand
        ? (playingShow != null && model.isPodcastFavorite(playingShow.id))
        : (st != null && model.isFavorite(st.uuid)));
    final canFavorite = !isExternal && (isOnDemand ? playingShow != null : st != null);
    final favTargetName = isOnDemand
        ? (playingShow?.title ?? '')
        : (st?.displayName ?? '');

    final canPlayOrResume =
        hasMedia ||
        isExternal ||
        model.favorites.isNotEmpty ||
        model.favoritePodcasts.isNotEmpty ||
        model.resumableEpisodes.isNotEmpty ||
        model.streamingFavorites.isNotEmpty;
    final canStop = pb.isActive || pb.isPaused || isBusy;

    final animDuration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 220);

    final transportButtons = <Widget>[
      if (!isExternal && isOnDemand)
        IconButton(
          tooltip: tr('Back 15s'),
          constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
          onPressed: () => unawaited(model.seekRelative(-15)),
          icon: const Icon(Icons.replay_rounded, size: 20),
        )
      else
        IconButton(
          tooltip: isExternal
              ? tr('Previous track')
              : tr('Previous station'),
          constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
          onPressed: () => unawaited(
            isExternal ? model.externalPrevious() : model.stepStation(-1),
          ),
          icon: const Icon(Icons.skip_previous_rounded, size: 20),
        ),
      const SizedBox(width: 2),
      _TactilePlayButton(
        key: const ValueKey('widget-play-pause'),
        isPlaying: isPlaying,
        isBusy: isBusy,
        enabled: canPlayOrResume,
        reduceMotion: reduceMotion,
        onPressed: () => isExternal
            ? unawaited(model.externalPlayPause())
            : _playFallbackOrToggle(pb),
      ),
      const SizedBox(width: 2),
      if (!isExternal && isOnDemand)
        IconButton(
          tooltip: tr('Forward 30s'),
          constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
          onPressed: () => unawaited(model.seekRelative(30)),
          icon: const Icon(Icons.forward_30_rounded, size: 20),
        )
      else
        IconButton(
          tooltip: isExternal
              ? tr('Next track')
              : tr('Next station'),
          constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
          onPressed: () => unawaited(
            isExternal ? model.externalNext() : model.stepStation(1),
          ),
          icon: const Icon(Icons.skip_next_rounded, size: 20),
        ),
      IconButton(
        key: const ValueKey('widget-stop'),
        tooltip: tr('Stop'),
        constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
        onPressed: canStop ? () => unawaited(model.stopPlayback()) : null,
        icon: const Icon(Icons.stop_rounded, size: 19),
      ),
    ];

    final volumeControl = Row(
      children: [
        IconButton(
          key: const ValueKey('widget-mute'),
          tooltip: pb.muted ? tr('Unmute') : tr('Mute'),
          constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
          onPressed: () => unawaited(model.toggleMute()),
          icon: Icon(
            pb.muted || pb.volume == 0
                ? Icons.volume_off_rounded
                : (pb.volume < 45
                      ? Icons.volume_down_rounded
                      : Icons.volume_up_rounded),
            size: 18,
            color: pb.muted ? scheme.error : scheme.onSurfaceVariant,
          ),
        ),
        Expanded(
          child: Semantics(
            label: tr('Volume'),
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
              ),
              child: Slider(
                key: const ValueKey('widget-volume-slider'),
                value: pb.muted ? 0 : pb.volume.clamp(0, 100),
                min: 0,
                max: 100,
                semanticFormatterCallback: (v) => '${v.round()}%',
                onChanged: (v) {
                  if (pb.muted && v > 0) {
                    unawaited(model.toggleMute());
                  }
                  unawaited(model.setVolume(v));
                },
              ),
            ),
          ),
        ),
      ],
    );

    final shownPos = (_draggingSec ?? pb.positionSec).clamp(
      0.0,
      pb.durationSec > 0 ? pb.durationSec : 0.0,
    );

    final seekSlider = Semantics(
      label: tr('Playback position'),
      child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 3,
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
          overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
        ),
        child: Slider(
          key: const ValueKey('widget-seek-slider'),
          value: shownPos,
          min: 0,
          max: pb.durationSec > 0 ? pb.durationSec : 1.0,
          semanticFormatterCallback: _formatDuration,
          onChanged: (v) => setState(() => _draggingSec = v),
          onChangeEnd: (v) {
            setState(() => _draggingSec = null);
            unawaited(model.seek(v));
          },
        ),
      ),
    );

    final metaKey = ValueKey(
      'hero-meta-${isOnDemand ? contrib?.id : st?.uuid}-$primaryLabel',
    );

    return Listener(
      onPointerSignal: (signal) => _onVolumeScroll(signal, pb),
      child: AnimatedContainer(
        key: const ValueKey('widget-now-playing-card'),
        duration: animDuration,
        curve: Curves.easeOutCubic,
        padding: EdgeInsets.all(compact ? 10 : 12),
        decoration: BoxDecoration(
          // Use surfaceContainerLow so Maprisma's withWindowAlpha keeps the
          // hero card translucent in Glassy / Transparent desktop modes.
          color: (pb.isActive || isPlaying)
              ? Color.lerp(
                  scheme.surfaceContainerLow,
                  scheme.primaryContainer,
                  0.14,
                )
              : scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(cardRadius),
          border: Border.all(
            color: !isExternal && pb.status == PlaybackStatus.error
                ? scheme.error.withValues(alpha: 0.6)
                : ((pb.isActive || isPlaying)
                      ? scheme.primary.withValues(alpha: 0.42)
                      : scheme.outlineVariant.withValues(alpha: 0.75)),
          ),
          boxShadow: (pb.isActive || isPlaying) && !reduceMotion
              ? [
                  BoxShadow(
                    color: scheme.primary.withValues(alpha: 0.10),
                    blurRadius: 12,
                    offset: const Offset(0, 3),
                  ),
                ]
              : const [],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                ExcludeSemantics(
                  child: AnimatedSwitcher(
                    duration: animDuration,
                    child: isExternal
                        ? Container(
                            key: const ValueKey('art-external'),
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              color: scheme.primaryContainer,
                              borderRadius: BorderRadius.circular(
                                controlRadius,
                              ),
                            ),
                            child: Icon(
                              Icons.music_note_rounded,
                              color: scheme.onPrimaryContainer,
                              size: 24,
                            ),
                          )
                        : (isOnDemand
                        ? Container(
                            key: const ValueKey('art-podcast'),
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              color: scheme.primaryContainer,
                              borderRadius: BorderRadius.circular(
                                controlRadius,
                              ),
                            ),
                            child: Icon(
                              Icons.podcasts_rounded,
                              color: scheme.onPrimaryContainer,
                              size: 24,
                            ),
                          )
                        : (st != null
                              ? StationBadge(
                                  key: ValueKey('art-st-${st.uuid}'),
                                  station: st,
                                  size: 48,
                                  active: pb.isActive,
                                )
                              : Container(
                                  key: const ValueKey('art-idle'),
                                  width: 48,
                                  height: 48,
                                  decoration: BoxDecoration(
                                    color: scheme.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(
                                      controlRadius,
                                    ),
                                  ),
                                  child: Icon(
                                    Icons.radio_rounded,
                                    color: scheme.onSurfaceVariant,
                                    size: 22,
                                  ),
                                ))),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: AnimatedSwitcher(
                      duration: animDuration,
                      transitionBuilder: (child, animation) {
                        if (reduceMotion) return child;
                        final slide = Tween<Offset>(
                          begin: const Offset(0, 0.18),
                          end: Offset.zero,
                        ).animate(
                          CurvedAnimation(
                            parent: animation,
                            curve: Curves.easeOutCubic,
                          ),
                        );
                        return FadeTransition(
                          opacity: animation,
                          child: SlideTransition(position: slide, child: child),
                        );
                      },
                      layoutBuilder: (currentChild, previousChildren) => Stack(
                        alignment: Alignment.centerLeft,
                        children: [...previousChildren, ?currentChild],
                      ),
                      child: Column(
                        key: metaKey,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: (pb.isActive || isPlaying)
                                      ? scheme.primaryContainer
                                      : scheme.surfaceContainerHighest,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  isExternal
                                      ? ext.provider.label.toUpperCase()
                                      : (isOnDemand
                                            ? tr('PODCAST')
                                            : tr('LIVE')),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontSize: 11,
                                    height: 1.0,
                                    fontWeight: FontWeight.w700,
                                    color: (pb.isActive || isPlaying)
                                        ? scheme.onPrimaryContainer
                                        : scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              if (isPlaying) ...[
                                const SizedBox(width: 6),
                                _WidgetEqualizer(
                                  playing: true,
                                  color: accentText(context),
                                  reduceMotion: reduceMotion,
                                ),
                              ],
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  secondaryLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              if (model.sleepSecondsLeft > 0) ...[
                                const SizedBox(width: 4),
                                InkWell(
                                  borderRadius: BorderRadius.circular(4),
                                  onTap: () => model.cancelSleepTimer(),
                                  child: Tooltip(
                                    message: tr('Cancel sleep timer'),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: scheme.primaryContainer,
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.timer_outlined,
                                            size: 12,
                                            color: scheme.onPrimaryContainer,
                                          ),
                                          const SizedBox(width: 3),
                                          Text(
                                            _formatDuration(
                                              model.sleepSecondsLeft.toDouble(),
                                            ),
                                            style: theme.textTheme.labelSmall
                                                ?.copyWith(
                                                  fontSize: 11,
                                                  height: 1.0,
                                                  fontWeight: FontWeight.w600,
                                                  fontFeatures: const [
                                                    FontFeature.tabularFigures(),
                                                  ],
                                                  color:
                                                      scheme.onPrimaryContainer,
                                                ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 3),
                          InkWell(
                            borderRadius: BorderRadius.circular(4),
                            onTap: !isExternal && !isOnDemand && st != null && widget.onCopyTrack != null
                                ? widget.onCopyTrack
                                : null,
                            child: Text(
                              primaryLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (!isExternal &&
                              pb.status == PlaybackStatus.error &&
                              pb.errorMessage != null)
                            Semantics(
                              container: true,
                              liveRegion: true,
                              child: Text(
                                tr(pb.errorMessage!),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.error,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                ),
                if (canFavorite)
                  _AnimatedFavButton(
                    key: const ValueKey('widget-hero-favorite'),
                    isFavorite: isFav,
                    itemName: favTargetName,
                    reduceMotion: reduceMotion,
                    onPressed: () {
                      if (isOnDemand && playingShow != null) {
                        model.toggleFavoritePodcast(playingShow);
                      } else if (st != null) {
                        widget.onToggleFavorite(st);
                      }
                    },
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (narrowTransport) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: transportButtons,
              ),
              const SizedBox(height: 2),
              volumeControl,
            ] else
              Row(
                children: [
                  ...transportButtons,
                  const SizedBox(width: 4),
                  Expanded(child: volumeControl),
                ],
              ),
            if (!isExternal && isOnDemand && pb.durationSec > 0) ...[
              const SizedBox(height: 2),
              if (narrowTransport) ...[
                seekSlider,
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        _formatDuration(shownPos),
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      Text(
                        _formatDuration(pb.durationSec),
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ] else
                Row(
                  children: [
                    Text(
                      _formatDuration(shownPos),
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    Expanded(child: seekSlider),
                    Text(
                      _formatDuration(pb.durationSec),
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildScheduleSection(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    double controlRadius, {
    required bool reduceMotion,
  }) {
    final model = widget.model;
    final zone = model.scheduleZone;
    final now = model.scheduleNow;
    final paused = model.schedulesPaused;
    final pending = model.pendingSchedules;
    final next = model.nextPendingSchedule;
    final entries = model.scheduleEntries;
    final timerFailed = model.scheduleTimerFailed;

    final sortedEntries = [...entries]
      ..sort((a, b) {
        final aUp = a.enabled && a.nextFireEpoch > 0 ? 0 : 1;
        final bUp = b.enabled && b.nextFireEpoch > 0 ? 0 : 1;
        if (aUp != bUp) return aUp.compareTo(bUp);
        if (aUp == 0) return a.nextFireEpoch.compareTo(b.nextFireEpoch);
        return b.createdAt.compareTo(a.createdAt);
      });

    String summary;
    String trailingMeta = '';
    if (paused && entries.isNotEmpty) {
      summary = tr('Schedules paused');
      trailingMeta = '${entries.length}';
    } else if (next != null) {
      summary = next.label.isNotEmpty
          ? '${scheduleTime(next.nextFireEpoch, zone)} · ${next.station.displayName} · ${next.label}'
          : '${scheduleTime(next.nextFireEpoch, zone)} · ${next.station.displayName}';
      trailingMeta = scheduleIn(next.nextFireEpoch - now);
    } else if (entries.isNotEmpty) {
      summary = tr('No upcoming schedules');
      trailingMeta = '${entries.length}';
    } else {
      summary = tr('No scheduled starts yet');
    }

    final animDuration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 200);

    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(controlRadius),
        border: Border.all(
          color: timerFailed
              ? scheme.error.withValues(alpha: 0.55)
              : scheme.outlineVariant.withValues(alpha: 0.6),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: const ValueKey('widget-schedule-strip'),
            borderRadius: BorderRadius.circular(controlRadius),
            onTap: () => setState(
              () => _schedulesExpanded = !_schedulesExpanded,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 38),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    ExcludeSemantics(
                      child: Icon(
                        timerFailed || paused
                            ? Icons.alarm_off_rounded
                            : (next != null
                                  ? Icons.alarm_on_rounded
                                  : Icons.alarm_rounded),
                        size: 16,
                        color: timerFailed
                            ? scheme.error
                            : (next != null && !paused
                                  ? accentText(context)
                                  : scheme.onSurfaceVariant),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        summary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          fontWeight: next != null && !paused
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: next != null && !paused
                              ? scheme.onSurface
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (trailingMeta.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Text(
                        trailingMeta,
                        maxLines: 1,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (!paused && pending.length > 1) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.primaryContainer,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '+${pending.length - 1}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 11,
                            height: 1.0,
                            fontWeight: FontWeight.w700,
                            color: scheme.onPrimaryContainer,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(width: 4),
                    AnimatedRotation(
                      turns: _schedulesExpanded ? 0.5 : 0.0,
                      duration: animDuration,
                      child: Icon(
                        Icons.expand_more_rounded,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          _maybeAnimatedSize(
            reduceMotion: reduceMotion,
            duration: animDuration,
            child: _schedulesExpanded
                ? Container(
                    key: const ValueKey('widget-schedule-drawer'),
                    padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                    decoration: BoxDecoration(
                      border: Border(
                        top: BorderSide(
                          color: scheme.outlineVariant.withValues(alpha: 0.45),
                        ),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (timerFailed)
                          Semantics(
                            container: true,
                            liveRegion: true,
                            child: Padding(
                              padding: const EdgeInsets.only(top: 6, bottom: 2),
                              child: Text(
                                tr(
                                  'The system timer for scheduled starts could not be set up: starts happen only while Maprisma Radio is running. It is tried again every minute.',
                                ),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.error,
                                ),
                              ),
                            ),
                          ),
                        if (sortedEntries.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(
                              tr(
                                'Use "Schedule start…" in a station menu or the Add start button.',
                              ),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        for (final e in sortedEntries.take(5))
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Row(
                              children: [
                                ExcludeSemantics(
                                  child: Icon(
                                    scheduleSourceIcon(e.source),
                                    size: 16,
                                    color: e.enabled && !paused
                                        ? accentText(context)
                                        : scheme.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        e.label.isNotEmpty
                                            ? '${e.station.displayName} · ${e.label}'
                                            : e.station.displayName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                      Text(
                                        [
                                          if (e.nextFireEpoch > 0)
                                            scheduleDateTime(
                                              context,
                                              e.nextFireEpoch,
                                              zone,
                                            )
                                          else if (e.rule.kind ==
                                              ScheduleRepeat.once)
                                            scheduleDateTime(
                                              context,
                                              e.rule.startAt,
                                              zone,
                                            ),
                                          if (e.rule.kind.repeats)
                                            '${scheduleRepeatLabel(e.rule)} ${e.rule.localTime}',
                                          ?scheduleStopLabel(e.durationMin),
                                        ].join(' · '),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                                Switch(
                                  key: ValueKey('widget-schedule-switch-${e.id}'),
                                  value: e.enabled,
                                  onChanged:
                                      (e.rule.kind == ScheduleRepeat.once &&
                                              e.rule.startAt <= now &&
                                              !e.enabled)
                                          ? null
                                          : (on) => model.setScheduleEnabled(
                                              e.id,
                                              on,
                                            ),
                                ),
                              ],
                            ),
                          ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            if (entries.isNotEmpty)
                              TextButton.icon(
                                key: const ValueKey(
                                  'widget-schedule-pause-all',
                                ),
                                onPressed: () =>
                                    model.setSchedulesPaused(!paused),
                                icon: Icon(
                                  paused
                                      ? Icons.play_arrow_rounded
                                      : Icons.pause_rounded,
                                  size: 16,
                                ),
                                label: Text(
                                  paused ? tr('Resume') : tr('Pause all'),
                                ),
                              ),
                            if (widget.onAddSchedule != null)
                              TextButton.icon(
                                key: const ValueKey('widget-schedule-add'),
                                onPressed: () => widget.onAddSchedule?.call(),
                                icon: const Icon(
                                  Icons.alarm_add_rounded,
                                  size: 16,
                                ),
                                label: Text(tr('Add')),
                              ),
                            if (widget.onOpenSchedule != null)
                              TextButton.icon(
                                key: const ValueKey('widget-open-schedule'),
                                onPressed: widget.onOpenSchedule,
                                icon: const Icon(
                                  Icons.open_in_new_rounded,
                                  size: 15,
                                ),
                                label: Text(tr('Manage')),
                              ),
                          ],
                        ),
                      ],
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  Widget _buildPodcastErrorBanner(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    double controlRadius,
    String error,
  ) {
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        key: const ValueKey('widget-podcast-error'),
        padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
        decoration: BoxDecoration(
          color: scheme.errorContainer,
          borderRadius: BorderRadius.circular(controlRadius),
        ),
        child: Row(
          children: [
            ExcludeSemantics(
              child: Icon(
                Icons.error_outline_rounded,
                size: 17,
                color: scheme.onErrorContainer,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                error,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onErrorContainer,
                ),
              ),
            ),
            IconButton(
              tooltip: tr('Dismiss'),
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              onPressed: widget.model.clearPodcastFeedError,
              icon: Icon(
                Icons.close_rounded,
                size: 16,
                color: scheme.onErrorContainer,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchBar(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    double controlRadius, {
    required bool reduceMotion,
  }) {
    final searching =
        widget.model.remoteSearching || widget.model.podcastSearching;

    return TextField(
      key: const ValueKey('widget-search'),
      controller: _searchCtrl,
      focusNode: widget.searchFocusNode,
      maxLength: 160,
      buildCounter: (_, {required currentLength, required isFocused, maxLength}) =>
          null,
      onChanged: _onSearchChanged,
      onSubmitted: _onSearchSubmitted,
      textInputAction: TextInputAction.search,
      style: theme.textTheme.bodyMedium,
      decoration: InputDecoration(
        hintText: tr('Search favorites, stations & podcasts…'),
        prefixIcon: const Icon(Icons.search_rounded, size: 18),
        isDense: true,
        filled: true,
        fillColor: scheme.surfaceContainerLow,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 11,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(controlRadius),
          borderSide: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(controlRadius),
          borderSide: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (searching)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: reduceMotion
                    ? Icon(
                        Icons.hourglass_top_rounded,
                        size: 16,
                        color: scheme.onSurfaceVariant,
                      )
                    : const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
              ),
            if (_query.isNotEmpty)
              IconButton(
                tooltip: tr('Clear search'),
                constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
                iconSize: 16,
                onPressed: _clearSearch,
                icon: const Icon(Icons.close_rounded),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterChips(BuildContext context, ColorScheme scheme) {
    final model = widget.model;
    final stCount = model.favorites.length;
    final extraSubs = _dedupedSubscribedShows().length;
    final podCount = model.favoritePodcasts.length + extraSubs;
    final musicCount = model.streamingFavorites.length;
    final playlistCount = model.audioPlaylists.length;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          ChoiceChip(
            key: const ValueKey('widget-filter-all'),
            selected: _filter == _WidgetFilter.all,
            showCheckmark: false,
            materialTapTargetSize: MaterialTapTargetSize.padded,
            label: Text(
              '${tr('All')} (${stCount + model.favoritePodcasts.length + musicCount + playlistCount})',
            ),
            onSelected: (_) => setState(() => _filter = _WidgetFilter.all),
          ),
          const SizedBox(width: 6),
          ChoiceChip(
            key: const ValueKey('widget-filter-stations'),
            selected: _filter == _WidgetFilter.stations,
            showCheckmark: false,
            materialTapTargetSize: MaterialTapTargetSize.padded,
            avatar: const ExcludeSemantics(
              child: Icon(Icons.radio_rounded, size: 15),
            ),
            label: Text('${tr('Stations')} ($stCount)'),
            onSelected: (_) =>
                setState(() => _filter = _WidgetFilter.stations),
          ),
          const SizedBox(width: 6),
          ChoiceChip(
            key: const ValueKey('widget-filter-podcasts'),
            selected: _filter == _WidgetFilter.podcasts,
            showCheckmark: false,
            materialTapTargetSize: MaterialTapTargetSize.padded,
            avatar: const ExcludeSemantics(
              child: Icon(Icons.podcasts_rounded, size: 15),
            ),
            label: Text('${tr('Podcasts')} ($podCount)'),
            onSelected: (_) =>
                setState(() => _filter = _WidgetFilter.podcasts),
          ),
          if (musicCount > 0) ...[
            const SizedBox(width: 6),
            ChoiceChip(
              key: const ValueKey('widget-filter-music'),
              selected: _filter == _WidgetFilter.music,
              showCheckmark: false,
              materialTapTargetSize: MaterialTapTargetSize.padded,
              avatar: const ExcludeSemantics(
                child: Icon(Icons.music_note_rounded, size: 15),
              ),
              label: Text('${tr('Music')} ($musicCount)'),
              onSelected: (_) =>
                  setState(() => _filter = _WidgetFilter.music),
            ),
          ],
          if (playlistCount > 0) ...[
            const SizedBox(width: 6),
            ChoiceChip(
              key: const ValueKey('widget-filter-playlists'),
              selected: _filter == _WidgetFilter.playlists,
              showCheckmark: false,
              materialTapTargetSize: MaterialTapTargetSize.padded,
              avatar: const ExcludeSemantics(
                child: Icon(Icons.queue_music_rounded, size: 15),
              ),
              label: Text('${tr('Playlists')} ($playlistCount)'),
              onSelected: (_) =>
                  setState(() => _filter = _WidgetFilter.playlists),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget>? _buildFavoriteItems(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    double controlRadius,
    PlaybackSnapshot pb, {
    required bool reduceMotion,
  }) {
    final model = widget.model;
    final scheduleByStation = _nextScheduleByStation();
    final stations =
        (_filter == _WidgetFilter.podcasts ||
                _filter == _WidgetFilter.music ||
                _filter == _WidgetFilter.playlists)
            ? const <RadioStation>[]
            : model.favorites;
    final favPodcasts =
        (_filter == _WidgetFilter.stations ||
                _filter == _WidgetFilter.music ||
                _filter == _WidgetFilter.playlists)
            ? const <PodcastShow>[]
            : model.favoritePodcasts;
    final extraSubs = _filter == _WidgetFilter.podcasts
        ? _dedupedSubscribedShows()
        : const <PodcastShow>[];
    final resumable =
        (_filter == _WidgetFilter.stations ||
                _filter == _WidgetFilter.music ||
                _filter == _WidgetFilter.playlists)
            ? const <PodcastProgress>[]
            : [
                for (final r in model.resumableEpisodes)
                  if (r.toContribution() != null) r,
              ].take(4).toList();
    final streamingFavs =
        (_filter == _WidgetFilter.all || _filter == _WidgetFilter.music)
            ? model.streamingFavorites
            : const <StreamingItem>[];
    final playlists =
        (_filter == _WidgetFilter.all || _filter == _WidgetFilter.playlists)
            ? model.audioPlaylists
            : const <AudioPlaylist>[];

    if (stations.isEmpty &&
        favPodcasts.isEmpty &&
        extraSubs.isEmpty &&
        resumable.isEmpty &&
        streamingFavs.isEmpty &&
        playlists.isEmpty) {
      return null;
    }

    final items = <Widget>[];
    if (playlists.isNotEmpty) {
      items.add(_sectionHeader(theme, scheme, tr('Playlists')));
      for (final pl in playlists) {
        final isActive = model.activePlaylistId == pl.id;
        items.add(
          ListTile(
            key: ValueKey('widget-playlist-${pl.id}'),
            dense: true,
            selected: isActive,
            leading: Icon(
              isActive
                  ? Icons.playlist_play_rounded
                  : Icons.queue_music_rounded,
              size: 18,
              color: isActive ? scheme.primary : null,
            ),
            title: Text(pl.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              trf('{0} items', [pl.items.length]),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.play_arrow_rounded, size: 18),
            onTap: pl.items.isEmpty
                ? null
                : () => unawaited(model.playPlaylist(pl.id)),
          ),
        );
      }
    }
    if (streamingFavs.isNotEmpty) {
      items.add(_sectionHeader(theme, scheme, tr('Music')));
      for (final s in streamingFavs) {
        items.add(
          ListTile(
            key: ValueKey('widget-stream-fav-${s.id}'),
            dense: true,
            leading: const Icon(Icons.music_note_rounded, size: 18),
            title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              s.subtitle.isNotEmpty ? '${s.provider.label} · ${s.subtitle}' : s.provider.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.play_arrow_rounded, size: 18),
            onTap: () => unawaited(model.playStreamingItem(s)),
          ),
        );
      }
    }
    if (resumable.isNotEmpty) {
      items.add(_sectionHeader(theme, scheme, tr('Continue listening')));
      for (final prog in resumable) {
        items.add(
          _buildResumableTile(
            context,
            theme,
            scheme,
            controlRadius,
            prog,
            pb,
            reduceMotion: reduceMotion,
          ),
        );
      }
    }

    if (stations.isNotEmpty) {
      if (resumable.isNotEmpty || favPodcasts.isNotEmpty) {
        items.add(_sectionHeader(theme, scheme, tr('Stations')));
      }
      for (var i = 0; i < stations.length; i++) {
        items.add(
          _buildStationTile(
            context,
            theme,
            scheme,
            controlRadius,
            stations[i],
            pb,
            slot: i < 9 ? i + 1 : null,
            nextSchedule: scheduleByStation[stations[i].uuid],
            reduceMotion: reduceMotion,
          ),
        );
      }
    }

    if (favPodcasts.isNotEmpty) {
      if (stations.isNotEmpty || resumable.isNotEmpty) {
        items.add(_sectionHeader(theme, scheme, tr('Podcasts')));
      }
      for (final show in favPodcasts) {
        items.add(
          _buildPodcastSection(
            context,
            theme,
            scheme,
            controlRadius,
            show,
            pb,
            reduceMotion: reduceMotion,
          ),
        );
      }
    }

    if (extraSubs.isNotEmpty) {
      items.add(_sectionHeader(theme, scheme, tr('Subscribed')));
      for (final show in extraSubs) {
        items.add(
          _buildPodcastSection(
            context,
            theme,
            scheme,
            controlRadius,
            show,
            pb,
            reduceMotion: reduceMotion,
          ),
        );
      }
    }

    return items;
  }

  Widget _buildFavoritesEmptyState(ThemeData theme, ColorScheme scheme) {
    final title = switch (_filter) {
      _WidgetFilter.stations => tr('No favorite stations yet'),
      _WidgetFilter.podcasts => tr('No favorite podcasts yet'),
      _WidgetFilter.music => tr('No favorite music yet'),
      _WidgetFilter.playlists => tr('No playlists yet'),
      _WidgetFilter.all => tr('No favorites yet'),
    };
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(
              child: Icon(
                _filter == _WidgetFilter.podcasts
                    ? Icons.podcasts_rounded
                    : Icons.star_outline_rounded,
                size: 36,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              tr('Search above or star stations and podcasts in Full app.'),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFavoritesList(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    double controlRadius,
    PlaybackSnapshot pb, {
    required bool reduceMotion,
  }) {
    final items = _buildFavoriteItems(
      context,
      theme,
      scheme,
      controlRadius,
      pb,
      reduceMotion: reduceMotion,
    );
    if (items == null) {
      return _buildFavoritesEmptyState(theme, scheme);
    }
    return ListView(padding: EdgeInsets.zero, children: items);
  }

  List<Widget>? _buildSearchItems(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    double controlRadius,
    PlaybackSnapshot pb, {
    required bool reduceMotion,
  }) {
    final model = widget.model;
    final scheduleByStation = _nextScheduleByStation();
    final qLower = _query.trim().toLowerCase();
    final favStations = [
      for (final s in model.favorites)
        if (s.searchIndex.contains(qLower)) s,
    ];
    final favPodcasts = [
      for (final p in model.favoritePodcasts)
        if (p.title.toLowerCase().contains(qLower) ||
            p.author.toLowerCase().contains(qLower))
          p,
    ];
    final favMusic = [
      for (final m in model.streamingFavorites)
        if (m.title.toLowerCase().contains(qLower) ||
            m.subtitle.toLowerCase().contains(qLower) ||
            m.provider.label.toLowerCase().contains(qLower))
          m,
    ];
    final favIds = {for (final st in favStations) st.uuid};
    final favPodIds = {for (final p in favPodcasts) p.id};
    final dirStations = model.filteredStations
        .where((st) => !favIds.contains(st.uuid))
        .take(30)
        .toList();
    final podResults = model.podcastShowResults
        .where((p) => !favPodIds.contains(p.id))
        .take(15)
        .toList();
    final podEpisodes = model.podcastEpisodeResults.take(10).toList();

    if (favStations.isEmpty &&
        favPodcasts.isEmpty &&
        favMusic.isEmpty &&
        dirStations.isEmpty &&
        podResults.isEmpty &&
        podEpisodes.isEmpty) {
      return null;
    }

    return [
      if (favStations.isNotEmpty || favPodcasts.isNotEmpty || favMusic.isNotEmpty) ...[
        _sectionHeader(theme, scheme, tr('Favorites')),
        for (final m in favMusic)
          ListTile(
            key: ValueKey('widget-search-stream-${m.id}'),
            dense: true,
            leading: const Icon(Icons.music_note_rounded, size: 18),
            title: Text(m.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              m.subtitle.isNotEmpty ? '${m.provider.label} · ${m.subtitle}' : m.provider.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.play_arrow_rounded, size: 18),
            onTap: () => unawaited(model.playStreamingItem(m)),
          ),
        for (final st in favStations)
          _buildStationTile(
            context,
            theme,
            scheme,
            controlRadius,
            st,
            pb,
            nextSchedule: scheduleByStation[st.uuid],
            reduceMotion: reduceMotion,
          ),
        for (final show in favPodcasts)
          _buildPodcastSection(
            context,
            theme,
            scheme,
            controlRadius,
            show,
            pb,
            reduceMotion: reduceMotion,
          ),
      ],
      if (dirStations.isNotEmpty) ...[
        _sectionHeader(theme, scheme, tr('Stations')),
        for (final st in dirStations)
          _buildStationTile(
            context,
            theme,
            scheme,
            controlRadius,
            st,
            pb,
            nextSchedule: scheduleByStation[st.uuid],
            reduceMotion: reduceMotion,
          ),
      ],
      if (podResults.isNotEmpty) ...[
        _sectionHeader(theme, scheme, tr('Podcasts')),
        for (final show in podResults)
          _buildPodcastSection(
            context,
            theme,
            scheme,
            controlRadius,
            show,
            pb,
            reduceMotion: reduceMotion,
          ),
      ],
      if (podEpisodes.isNotEmpty) ...[
        _sectionHeader(theme, scheme, tr('Episodes')),
        for (final ep in podEpisodes)
          _buildEpisodeTile(
            context,
            theme,
            scheme,
            controlRadius,
            ep,
            pb,
            reduceMotion: reduceMotion,
          ),
      ],
    ];
  }

  Widget _buildSearchEmptyState(ThemeData theme, ColorScheme scheme) {
    final searching =
        widget.model.remoteSearching || widget.model.podcastSearching;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Text(
          searching
              ? tr('Searching…')
              : tr(
                  'No matching stations or podcasts. Press Enter to search online.',
                ),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _buildSearchResults(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    double controlRadius,
    PlaybackSnapshot pb, {
    required bool reduceMotion,
  }) {
    final items = _buildSearchItems(
      context,
      theme,
      scheme,
      controlRadius,
      pb,
      reduceMotion: reduceMotion,
    );
    if (items == null) {
      return _buildSearchEmptyState(theme, scheme);
    }
    return ListView(padding: EdgeInsets.zero, children: items);
  }

  Widget _sectionHeader(ThemeData theme, ColorScheme scheme, String title) =>
      Semantics(
        header: true,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 4),
          child: Text(
            title,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.2,
            ),
          ),
        ),
      );

  Widget _buildResumableTile(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    double controlRadius,
    PodcastProgress prog,
    PlaybackSnapshot pb, {
    required bool reduceMotion,
  }) {
    final ep = prog.toContribution();
    if (ep == null) return const SizedBox.shrink();
    final active =
        pb.isOnDemand &&
        pb.contribution != null &&
        podcastProgressKey(pb.contribution!) == prog.key &&
        pb.isActive;
    final playing = active && pb.status == PlaybackStatus.playing;
    final sub = prog.showTitle.isNotEmpty ? prog.showTitle : prog.broadcaster;

    return ListTile(
      key: ValueKey('widget-continue-${prog.key}'),
      dense: true,
      selected: active,
      selectedColor: accentText(context),
      selectedTileColor: scheme.primary.withValues(alpha: 0.12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(controlRadius),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      leading: ExcludeSemantics(
        child: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: active
                ? scheme.primaryContainer
                : scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Center(
            child: playing
                ? _WidgetEqualizer(
                    playing: true,
                    color: scheme.onPrimaryContainer,
                    reduceMotion: reduceMotion,
                  )
                : Icon(
                    Icons.play_arrow_rounded,
                    size: 19,
                    color: active
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
                  ),
          ),
        ),
      ),
      title: Text(
        ep.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          fontWeight: active ? FontWeight.w700 : FontWeight.w600,
        ),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            [if (sub.isNotEmpty) sub, _formatRemaining(prog)].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 3),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: prog.fraction,
              minHeight: 3,
              backgroundColor: scheme.surfaceContainerHighest,
              color: accentText(context),
            ),
          ),
        ],
      ),
      onTap: () => unawaited(widget.model.playContribution(ep)),
    );
  }

  Widget _buildStationTile(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    double controlRadius,
    RadioStation st,
    PlaybackSnapshot pb, {
    int? slot,
    ScheduleEntry? nextSchedule,
    required bool reduceMotion,
  }) {
    final active = !pb.isOnDemand && pb.station?.uuid == st.uuid && pb.isActive;
    final playing = active && pb.status == PlaybackStatus.playing;
    final isFav = widget.model.isFavorite(st.uuid);
    final subtitleText = [
      if (st.country.isNotEmpty) st.country,
      if (st.tags.isNotEmpty) st.tags.first,
    ].join(' · ');
    final schedZone = widget.model.scheduleZone;
    final schedPaused = widget.model.schedulesPaused;

    return ListTile(
      key: ValueKey('widget-station-${st.uuid}'),
      dense: true,
      selected: active,
      selectedColor: accentText(context),
      selectedTileColor: scheme.primary.withValues(alpha: 0.12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(controlRadius),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      leading: ExcludeSemantics(
        child: StationBadge(station: st, size: 34, active: active),
      ),
      title: Row(
        children: [
          if (playing) ...[
            _WidgetEqualizer(
              playing: true,
              color: accentText(context),
              reduceMotion: reduceMotion,
            ),
            const SizedBox(width: 6),
          ],
          Expanded(
            child: Text(
              st.displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: active ? FontWeight.w700 : FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
      subtitle: subtitleText.isNotEmpty
          ? Text(
              subtitleText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            )
          : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (nextSchedule != null)
            Tooltip(
              message:
                  '${scheduleTime(nextSchedule.nextFireEpoch, schedZone)} · ${scheduleRepeatLabel(nextSchedule.rule)}${nextSchedule.label.isNotEmpty ? ' · ${nextSchedule.label}' : ''}',
              child: Container(
                key: ValueKey('widget-station-schedule-${st.uuid}'),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                margin: const EdgeInsets.only(right: 4),
                decoration: BoxDecoration(
                  color: schedPaused
                      ? scheme.surfaceContainerHighest
                      : scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      schedPaused
                          ? Icons.alarm_off_rounded
                          : Icons.alarm_rounded,
                      size: 12,
                      color: schedPaused
                          ? scheme.onSurfaceVariant
                          : scheme.onPrimaryContainer,
                    ),
                    const SizedBox(width: 2),
                    Text(
                      scheduleTime(nextSchedule.nextFireEpoch, schedZone),
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: 11,
                        height: 1.0,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: schedPaused
                            ? scheme.onSurfaceVariant
                            : scheme.onPrimaryContainer,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (slot != null)
            Semantics(
              label: trf('Shortcut key {0}', [slot]),
              excludeSemantics: true,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                margin: const EdgeInsets.only(right: 2),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  '$slot',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontSize: 11,
                    height: 1.0,
                    color: scheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          _AnimatedFavButton(
            isFavorite: isFav,
            itemName: st.displayName,
            iconSize: 18,
            reduceMotion: reduceMotion,
            onPressed: () => widget.onToggleFavorite(st),
          ),
        ],
      ),
      onTap: () => widget.onPlayStation(st),
    );
  }

  Widget _buildPodcastSection(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    double controlRadius,
    PodcastShow show,
    PlaybackSnapshot pb, {
    required bool reduceMotion,
  }) {
    final model = widget.model;
    final isFav = model.isPodcastFavorite(show.id);
    final isLoading = model.loadingPodcastShowId == show.id;
    final active =
        pb.isOnDemand &&
        pb.contribution != null &&
        _matchesShow(show, pb.contribution!) &&
        pb.isActive;
    final playing = active && pb.status == PlaybackStatus.playing;
    final expanded = _expandedPodcastId == show.id;
    final resumable = _latestResumableForShow(show);
    final episodesLoaded =
        model.selectedPodcastShow?.id == show.id &&
        model.selectedPodcastEpisodes.isNotEmpty;
    final episodesLoading =
        expanded && model.selectedPodcastShow?.id == show.id && model.podcastFeedLoading;
    final animDuration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 200);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          key: ValueKey('widget-podcast-${show.id}'),
          dense: true,
          selected: active,
          selectedColor: accentText(context),
          selectedTileColor: scheme.primary.withValues(alpha: 0.12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(controlRadius),
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 2,
          ),
          leading: ExcludeSemantics(
            child: CircleAvatar(
              radius: 17,
              backgroundColor: active
                  ? scheme.primaryContainer
                  : scheme.surfaceContainerHighest,
              child: isLoading
                  ? (reduceMotion
                        ? Icon(
                            Icons.hourglass_top_rounded,
                            size: 16,
                            color: scheme.onSurfaceVariant,
                          )
                        : SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: accentText(context),
                            ),
                          ))
                  : (playing
                        ? _WidgetEqualizer(
                            playing: true,
                            color: scheme.onPrimaryContainer,
                            reduceMotion: reduceMotion,
                          )
                        : Icon(
                            Icons.podcasts_rounded,
                            size: 17,
                            color: active
                                ? scheme.onPrimaryContainer
                                : scheme.onSurfaceVariant,
                          )),
            ),
          ),
          title: Text(
            show.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: active ? FontWeight.w700 : FontWeight.w600,
            ),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (show.author.isNotEmpty || resumable != null)
                Text(
                  [
                    if (show.author.isNotEmpty) show.author,
                    if (resumable != null) _formatRemaining(resumable),
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              if (resumable != null) ...[
                const SizedBox(height: 3),
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: resumable.fraction,
                    minHeight: 2.5,
                    backgroundColor: scheme.surfaceContainerHighest,
                    color: accentText(context),
                  ),
                ),
              ],
            ],
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                key: ValueKey('widget-podcast-expand-${show.id}'),
                tooltip: expanded ? tr('Hide episodes') : tr('Show episodes'),
                constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
                onPressed: () => _togglePodcastExpand(show),
                icon: AnimatedRotation(
                  turns: expanded ? 0.5 : 0.0,
                  duration: animDuration,
                  child: const Icon(Icons.expand_more_rounded, size: 19),
                ),
              ),
              _AnimatedFavButton(
                isFavorite: isFav,
                itemName: show.title,
                iconSize: 18,
                reduceMotion: reduceMotion,
                onPressed: () => model.toggleFavoritePodcast(show),
              ),
            ],
          ),
          onTap: () => unawaited(model.playFavoritePodcast(show)),
        ),
        _maybeAnimatedSize(
          reduceMotion: reduceMotion,
          duration: animDuration,
          child: expanded
              ? Container(
                  key: ValueKey('widget-podcast-episodes-${show.id}'),
                  margin: const EdgeInsets.only(left: 18, bottom: 4),
                  padding: const EdgeInsets.only(left: 8),
                  decoration: BoxDecoration(
                    border: Border(
                      left: BorderSide(
                        color: scheme.outlineVariant.withValues(alpha: 0.7),
                        width: 2,
                      ),
                    ),
                  ),
                  child: episodesLoading
                      ? Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Row(
                            children: [
                              if (!reduceMotion)
                                const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              else
                                const Icon(Icons.hourglass_top_rounded, size: 14),
                              const SizedBox(width: 8),
                              Text(
                                tr('Loading episodes…'),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        )
                      : episodesLoaded
                      ? Column(
                          children: [
                            for (final ep in model.selectedPodcastEpisodes.take(6))
                              _buildEpisodeTile(
                                context,
                                theme,
                                scheme,
                                controlRadius,
                                ep,
                                pb,
                                reduceMotion: reduceMotion,
                              ),
                          ],
                        )
                      : Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text(
                            tr('No episodes found in this feed.'),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _buildEpisodeTile(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    double controlRadius,
    AudioContribution ep,
    PlaybackSnapshot pb, {
    required bool reduceMotion,
  }) {
    final model = widget.model;
    final prog = model.podcastProgressFor(ep);
    final active =
        pb.isOnDemand &&
        pb.contribution != null &&
        podcastProgressKey(pb.contribution!) == podcastProgressKey(ep) &&
        pb.isActive;
    final playing = active && pb.status == PlaybackStatus.playing;
    final inQueue = model.isInTopicQueue(ep.id);
    final durText = ep.durationSec > 0
        ? _formatDuration(ep.durationSec.toDouble())
        : '';

    return ListTile(
      key: ValueKey('widget-episode-${ep.id}'),
      dense: true,
      selected: active,
      selectedColor: accentText(context),
      selectedTileColor: scheme.primary.withValues(alpha: 0.10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(controlRadius),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      leading: ExcludeSemantics(
        child: playing
            ? _WidgetEqualizer(
                playing: true,
                color: accentText(context),
                reduceMotion: reduceMotion,
              )
            : Icon(
                prog?.completed == true
                    ? Icons.check_circle_outline_rounded
                    : Icons.play_circle_outline_rounded,
                size: 19,
                color: active
                    ? accentText(context)
                    : (prog?.completed == true
                          ? scheme.onSurfaceVariant.withValues(alpha: 0.7)
                          : scheme.onSurfaceVariant),
              ),
      ),
      title: Text(
        ep.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          fontWeight: active ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (durText.isNotEmpty || (prog != null && prog.canResume))
            Text(
              [
                if (durText.isNotEmpty) durText,
                if (prog != null && prog.canResume) _formatRemaining(prog),
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          if (prog != null && prog.canResume) ...[
            const SizedBox(height: 2),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: prog.fraction,
                minHeight: 2.5,
                backgroundColor: scheme.surfaceContainerHighest,
                color: accentText(context),
              ),
            ),
          ],
        ],
      ),
      trailing: IconButton(
        tooltip: inQueue ? tr('Remove from Up Next') : tr('Add to Up Next'),
        constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
        icon: Icon(
          inQueue ? Icons.playlist_add_check_rounded : Icons.playlist_add_rounded,
          size: 18,
          color: inQueue ? accentText(context) : scheme.onSurfaceVariant,
        ),
        onPressed: () => model.toggleTopicQueue(ep),
      ),
      onTap: () => unawaited(model.playContribution(ep)),
    );
  }
}

/// Pulsing live beacon dot in the header (stops cleanly when inactive or reduced motion).
class _PulsingDot extends StatefulWidget {
  const _PulsingDot({
    required this.active,
    required this.color,
    required this.reduceMotion,
  });

  final bool active;
  final Color color;
  final bool reduceMotion;

  @override
  State<_PulsingDot> createState() => _PulsingDotState();
}

class _PulsingDotState extends State<_PulsingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  void _sync() {
    final shouldAnimate = widget.active && !widget.reduceMotion;
    if (shouldAnimate && !_ctrl.isAnimating) {
      _ctrl.repeat(reverse: true);
    } else if (!shouldAnimate && _ctrl.isAnimating) {
      _ctrl.stop();
      _ctrl.value = 0;
    }
  }

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _PulsingDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: SizedBox(
        width: 14,
        height: 14,
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (_, _) {
            final t = widget.active && !widget.reduceMotion ? _ctrl.value : 0.0;
            return Stack(
              alignment: Alignment.center,
              children: [
                if (widget.active)
                  Container(
                    width: 9 + (5 * t),
                    height: 9 + (5 * t),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: widget.color.withValues(alpha: 0.28 * (1 - t * 0.55)),
                    ),
                  ),
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: widget.color,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Compact 4-bar equalizer that stops its ticker when paused or reduced-motion.
class _WidgetEqualizer extends StatefulWidget {
  const _WidgetEqualizer({
    required this.playing,
    required this.color,
    required this.reduceMotion,
  });

  final bool playing;
  final Color color;
  final bool reduceMotion;

  @override
  State<_WidgetEqualizer> createState() => _WidgetEqualizerState();
}

class _WidgetEqualizerState extends State<_WidgetEqualizer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  void _sync() {
    final shouldAnimate = widget.playing && !widget.reduceMotion;
    if (shouldAnimate && !_ctrl.isAnimating) {
      _ctrl.repeat();
    } else if (!shouldAnimate && _ctrl.isAnimating) {
      _ctrl.stop();
    }
  }

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _WidgetEqualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (_, _) => CustomPaint(
          size: const Size(15, 12),
          painter: _MiniEqPainter(
            phase: widget.reduceMotion ? 0.65 : _ctrl.value * 2 * math.pi,
            color: widget.color,
            staticBars: !widget.playing || widget.reduceMotion,
          ),
        ),
      ),
    );
  }
}

class _MiniEqPainter extends CustomPainter {
  const _MiniEqPainter({
    required this.phase,
    required this.color,
    required this.staticBars,
  });

  final double phase;
  final Color color;
  final bool staticBars;

  @override
  void paint(Canvas canvas, Size size) {
    const bars = 4;
    const gap = 1.4;
    final barW = (size.width - gap * (bars - 1)) / bars;
    final paint = Paint()..color = color;
    const staticHeights = [0.45, 0.9, 0.62, 0.8];
    const freqs = [1.0, 2.0, 1.0, 2.0];
    const offsets = [0.0, 1.1, 2.3, 0.6];
    for (var i = 0; i < bars; i++) {
      final v = staticBars
          ? staticHeights[i]
          : (0.28 + 0.72 * math.sin(phase * freqs[i] + offsets[i]).abs());
      final bh = math.max(2.0, size.height * v);
      final x = i * (barW + gap);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, size.height - bh, barW, bh),
          const Radius.circular(1.2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_MiniEqPainter old) =>
      old.phase != phase ||
      old.color != color ||
      old.staticBars != staticBars;
}

/// Primary Play/Pause button with tactile press scale and icon morph.
class _TactilePlayButton extends StatefulWidget {
  const _TactilePlayButton({
    super.key,
    required this.isPlaying,
    required this.isBusy,
    required this.enabled,
    required this.reduceMotion,
    required this.onPressed,
    this.size = 44.0,
  });

  final bool isPlaying;
  final bool isBusy;
  final bool enabled;
  final bool reduceMotion;
  final VoidCallback onPressed;
  final double size;

  @override
  State<_TactilePlayButton> createState() => _TactilePlayButtonState();
}

class _TactilePlayButtonState extends State<_TactilePlayButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tooltip = widget.isBusy
        ? tr('Connecting…')
        : (widget.isPlaying ? tr('Pause') : tr('Play'));
    final duration = widget.reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 120);

    return Listener(
      onPointerDown: widget.enabled
          ? (_) => setState(() => _pressed = true)
          : null,
      onPointerUp: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      onPointerCancel: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      child: AnimatedScale(
        scale: _pressed && !widget.reduceMotion ? 0.93 : 1.0,
        duration: duration,
        curve: Curves.easeOutCubic,
        child: IconButton.filled(
          tooltip: tooltip,
          onPressed: widget.enabled ? widget.onPressed : null,
          style: IconButton.styleFrom(
            shape: const CircleBorder(),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            minimumSize: Size(widget.size, widget.size),
            fixedSize: Size(widget.size, widget.size),
            padding: EdgeInsets.zero,
          ),
          icon: AnimatedSwitcher(
            duration: widget.reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 180),
            transitionBuilder: (child, animation) => widget.reduceMotion
                ? child
                : ScaleTransition(
                    scale: animation,
                    child: FadeTransition(opacity: animation, child: child),
                  ),
            child: widget.isBusy
                ? (widget.reduceMotion
                      ? Icon(
                          Icons.hourglass_top_rounded,
                          key: const ValueKey('busy-static'),
                          size: 20,
                          color: scheme.onPrimary,
                        )
                      : SizedBox(
                          key: const ValueKey('busy-spin'),
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: scheme.onPrimary,
                            semanticsLabel: tr('Connecting…'),
                          ),
                        ))
                : Icon(
                    widget.isPlaying
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    key: ValueKey('play-${widget.isPlaying}'),
                    size: 24,
                  ),
          ),
        ),
      ),
    );
  }
}

/// Star button with a quick celebratory scale bounce on toggle and disambiguated label.
class _AnimatedFavButton extends StatefulWidget {
  const _AnimatedFavButton({
    super.key,
    required this.isFavorite,
    required this.itemName,
    required this.reduceMotion,
    required this.onPressed,
    this.iconSize = 20,
  });

  final bool isFavorite;
  final String itemName;
  final bool reduceMotion;
  final VoidCallback onPressed;
  final double iconSize;

  @override
  State<_AnimatedFavButton> createState() => _AnimatedFavButtonState();
}

class _AnimatedFavButtonState extends State<_AnimatedFavButton> {
  double _scale = 1.0;
  Timer? _resetTimer;

  @override
  void didUpdateWidget(covariant _AnimatedFavButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isFavorite != widget.isFavorite && !widget.reduceMotion) {
      _resetTimer?.cancel();
      setState(() => _scale = 1.24);
      _resetTimer = Timer(const Duration(milliseconds: 140), () {
        if (mounted) setState(() => _scale = 1.0);
      });
    }
  }

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tooltip = widget.isFavorite
        ? (widget.itemName.isNotEmpty
              ? trf('Remove {0} from favorites', [widget.itemName])
              : tr('Remove from favorites'))
        : (widget.itemName.isNotEmpty
              ? trf('Add {0} to favorites', [widget.itemName])
              : tr('Add to favorites'));

    return IconButton(
      tooltip: tooltip,
      constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
      onPressed: widget.onPressed,
      icon: AnimatedScale(
        scale: widget.reduceMotion ? 1.0 : _scale,
        duration: widget.reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 150),
        curve: Curves.easeOutBack,
        child: Icon(
          widget.isFavorite ? Icons.star_rounded : Icons.star_outline_rounded,
          size: widget.iconSize,
          color: widget.isFavorite
              ? accentText(context)
              : scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
