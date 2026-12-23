import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'radio_model.dart';
import 'station_badge.dart';
import 'theme.dart';

/// Compact 5-bar animated live audio meter shown next to the station name while playing.
class _LiveEqualizer extends StatefulWidget {
  const _LiveEqualizer({required this.color, required this.playing});

  final Color color;
  final bool playing;

  @override
  State<_LiveEqualizer> createState() => _LiveEqualizerState();
}

class _LiveEqualizerState extends State<_LiveEqualizer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncEq();
  }

  @override
  void didUpdateWidget(covariant _LiveEqualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncEq();
  }

  void _syncEq() {
    final reduced =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    if (widget.playing && !reduced) {
      if (!_ctrl.isAnimating) _ctrl.repeat();
    } else if (_ctrl.isAnimating) {
      _ctrl.stop();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.playing) return const SizedBox.shrink();
    final reduced =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    return ExcludeSemantics(
      child: Padding(
        padding: const EdgeInsets.only(right: 6),
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (_, _) => CustomPaint(
            size: const Size(18, 12),
            painter: _EqPainter(
              phase: reduced ? 0.8 : _ctrl.value * 2 * math.pi,
              color: widget.color,
            ),
          ),
        ),
      ),
    );
  }
}

class _EqPainter extends CustomPainter {
  const _EqPainter({required this.phase, required this.color});
  final double phase;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const bars = 5;
    const gap = 1.5;
    final barW = (size.width - gap * (bars - 1)) / bars;
    final paint = Paint()..color = color;
    const freqs = [1.0, 2.0, 1.0, 2.0, 1.0];
    const offsets = [0.0, 1.2, 2.4, 0.7, 1.9];
    for (var i = 0; i < bars; i++) {
      final v = 0.28 + 0.72 * math.sin(phase * freqs[i] + offsets[i]).abs();
      final bh = math.max(2.0, size.height * v);
      final x = i * (barW + gap);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, size.height - bh, barW, bh),
          const Radius.circular(1),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_EqPainter old) => old.phase != phase || old.color != color;
}

/// Responsive floating bottom Now Playing bar with live ICY stream title copy, quality pill,
/// favorite star toggle, Prev/Next surfing, Play/Pause/Retry + Stop transport buttons, and scroll volume.
///
/// Adapts from the 600 px window minimum (two-row layout below 680 px; the
/// controls shrink rather than overflow in even narrower tiles) up to 4K (single row).
class NowPlayingBar extends StatelessWidget {
  const NowPlayingBar({
    super.key,
    required this.model,
    required this.onLocateStation,
    this.onPrev,
    this.onNext,
    this.onRetry,
    this.onCopyTrack,
    this.onToggleFavorite,
    this.onToggleScan,
    this.onSetSleepTimer,
    this.onAskAi,
    this.onOpenQueue,
    this.onPrevEpisode,
    this.onNextEpisode,
    this.onToggleTranslation,
    this.liveCaptionHidden = false,
  });

  final RadioModel model;
  final void Function(RadioStation station) onLocateStation;
  final VoidCallback? onPrev;
  final VoidCallback? onNext;
  final VoidCallback? onRetry;
  final VoidCallback? onCopyTrack;
  final void Function(RadioStation station)? onToggleFavorite;
  final VoidCallback? onToggleScan;
  final void Function(int minutes)? onSetSleepTimer;
  final VoidCallback? onAskAi;
  final VoidCallback? onOpenQueue;
  final VoidCallback? onPrevEpisode;
  final VoidCallback? onNextEpisode;
  final VoidCallback? onToggleTranslation;
  final bool liveCaptionHidden;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final marks = markColors(context);
    final snap = model.playback;
    final station = snap.station;
    final contribution = snap.contribution;
    final isOnDemand = snap.isOnDemand;
    final isFav = !isOnDemand && station != null && model.isFavorite(station.uuid);
    final isQueued =
        isOnDemand && contribution != null && model.isInTopicQueue(contribution.id);
    final isError = snap.status == PlaybackStatus.error;

    final liveCodec = snap.liveCodec ?? station?.codec ?? '';
    final liveBitrate = snap.liveBitrate ?? station?.bitrate ?? 0;
    final quality = liveCodec.isNotEmpty && liveBitrate > 0
        ? '$liveCodec · $liveBitrate kbps'
        : (liveCodec.isNotEmpty
              ? liveCodec
              : (liveBitrate > 0 ? '$liveBitrate kbps' : ''));

    final statusColor = switch (snap.status) {
      PlaybackStatus.playing => marks.running,
      PlaybackStatus.connecting ||
      PlaybackStatus.buffering ||
      PlaybackStatus.paused => marks.fresh,
      PlaybackStatus.error => scheme.error,
      PlaybackStatus.stopped => scheme.onSurfaceVariant,
    };

    final onDemandSubtitle = contribution != null
        ? [
            if (contribution.broadcaster.isNotEmpty) contribution.broadcaster,
            if (contribution.showTitle.isNotEmpty) contribution.showTitle,
          ].join(' · ')
        : '';

    final statusLine = switch (snap.status) {
      PlaybackStatus.playing =>
        isOnDemand
            ? (onDemandSubtitle.isNotEmpty ? onDemandSubtitle : tr('On Demand'))
            : (snap.streamTitle.isNotEmpty
                  ? snap.streamTitle
                  : (station?.locationLabel.isNotEmpty == true
                        ? trf('Live · {0}', [station!.locationLabel])
                        : tr('Live'))),
      PlaybackStatus.connecting => tr('Connecting to stream…'),
      PlaybackStatus.buffering => tr('Buffering…'),
      PlaybackStatus.paused =>
        isOnDemand
            ? (onDemandSubtitle.isNotEmpty
                  ? trf('Paused · {0}', [onDemandSubtitle])
                  : tr('Paused'))
            : (station?.locationLabel.isNotEmpty == true
                  ? trf('Paused · {0}', [station!.locationLabel])
                  : tr('Paused')),
      PlaybackStatus.error =>
        snap.errorMessage != null
            ? tr(snap.errorMessage!)
            : tr('Stream unavailable'),
      PlaybackStatus.stopped =>
        isOnDemand
            ? (onDemandSubtitle.isNotEmpty ? onDemandSubtitle : tr('Stopped'))
            : (station != null
                  ? (station.locationLabel.isNotEmpty
                        ? station.locationLabel
                        : tr('Stopped'))
                  : tr('Spin the globe and click a glowing beacon to tune in')),
    };

    Widget stationInfo({required bool showQuality}) => Row(
      children: [
        Tooltip(
          message: station != null && station.hasValidGeo
              ? tr('Show on map')
              : '',
          child: InkWell(
            borderRadius: BorderRadius.circular(radii.control),
            onTap: station != null && station.hasValidGeo
                ? () => onLocateStation(station)
                : null,
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: station != null
                  ? StationBadge(
                      station: station,
                      size: 40,
                      active: snap.isActive,
                    )
                  : Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.public_rounded,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    margin: const EdgeInsets.only(right: 6),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: statusColor,
                    ),
                  ),
                  _LiveEqualizer(
                    color: marks.running,
                    playing: snap.status == PlaybackStatus.playing,
                  ),
                  Flexible(
                    child: Tooltip(
                      message: station != null && station.hasValidGeo
                          ? '${station.displayName} — ${tr('Show on map')}'
                          : (station?.displayName ?? ''),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(4),
                        onTap: station != null && station.hasValidGeo
                            ? () => onLocateStation(station)
                            : null,
                        child: Text(
                          station?.displayName ?? tr('Maprisma Radio'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (isOnDemand) ...[
                    const SizedBox(width: 8),
                    Container(
                      key: const ValueKey('on-demand-badge'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.primary.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: scheme.primary.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Text(
                        tr('ON DEMAND'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontFamily: monoFont(context),
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          color: accentText(context),
                        ),
                      ),
                    ),
                  ] else if (showQuality && quality.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        quality,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontFamily: monoFont(context),
                          fontSize: 10.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  Flexible(
                    child: Tooltip(
                      message: station != null && onCopyTrack != null
                          ? '$statusLine\n${tr('Click to copy')}'
                          : statusLine,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(4),
                        onTap: station != null ? onCopyTrack : null,
                        child: Text(
                          statusLine,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: isError
                                ? scheme.error
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (station != null && onCopyTrack != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Tooltip(
                        message: tr('Copy song title (C)'),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(4),
                          onTap: onCopyTrack,
                          child: Padding(
                            padding: const EdgeInsets.all(2),
                            child: Icon(
                              Icons.content_copy_rounded,
                              size: 13,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );

    final canStop = snap.isActive || snap.isPaused;
    final playIcon =
        snap.status == PlaybackStatus.connecting ||
            snap.status == PlaybackStatus.buffering
        ? SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: scheme.onSecondaryContainer,
            ),
          )
        : Icon(
            isError
                ? Icons.refresh_rounded
                : (snap.isActive
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded),
            size: 20,
          );

    final playAction = isError
        ? (onRetry ?? model.retryActiveStation)
        : model.togglePlayPause;
    final playLabel = isError
        ? tr('Retry')
        : (snap.isActive ? tr('Pause') : tr('Play'));

    final queueCount = model.topicQueue.length;
    final hasPrevEpisode = isOnDemand && model.prevQueuedEpisode != null;
    final hasNextEpisode = isOnDemand && model.nextQueuedEpisode != null;
    final prevAction = isOnDemand
        ? (hasPrevEpisode ? (onPrevEpisode ?? () => model.stepQueue(-1)) : null)
        : onPrev;
    final nextAction = isOnDemand
        ? (hasNextEpisode ? (onNextEpisode ?? () => model.stepQueue(1)) : null)
        : onNext;

    final hasMoreItems =
        (!isOnDemand && onToggleScan != null) ||
        onSetSleepTimer != null ||
        (onAskAi != null && station != null) ||
        (station != null && onCopyTrack != null) ||
        (station != null && station.hasValidGeo);

    Widget controls({required bool compact, required double sliderWidth}) =>
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              key: const ValueKey('now-playing-transport-group'),
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isOnDemand || onPrev != null)
                    IconButton(
                      key: const ValueKey('prev-station-button'),
                      tooltip: isOnDemand
                          ? tr('Previous queued episode')
                          : tr('Previous station ([)'),
                      visualDensity: VisualDensity.compact,
                      onPressed: prevAction,
                      icon: Icon(
                        Icons.skip_previous_rounded,
                        size: 20,
                        color: prevAction != null
                            ? scheme.onSurfaceVariant
                            : scheme.onSurfaceVariant.withValues(alpha: 0.35),
                      ),
                    ),
                  const SizedBox(width: 2),
                  if (compact)
                    IconButton.filledTonal(
                      key: const ValueKey('play-stop-button'),
                      tooltip: playLabel,
                      style: isError
                          ? IconButton.styleFrom(
                              backgroundColor: scheme.errorContainer,
                              foregroundColor: scheme.onErrorContainer,
                            )
                          : null,
                      onPressed: playAction,
                      icon: playIcon,
                    )
                  else
                    FilledButton.tonalIcon(
                      key: const ValueKey('play-stop-button'),
                      style: isError
                          ? FilledButton.styleFrom(
                              backgroundColor: scheme.errorContainer,
                              foregroundColor: scheme.onErrorContainer,
                            )
                          : null,
                      onPressed: playAction,
                      icon: playIcon,
                      label: Text(playLabel),
                    ),
                  if (isOnDemand || onNext != null)
                    IconButton(
                      key: const ValueKey('next-station-button'),
                      tooltip: isOnDemand
                          ? tr('Next queued episode')
                          : tr('Next station (])'),
                      visualDensity: VisualDensity.compact,
                      onPressed: nextAction,
                      icon: Icon(
                        Icons.skip_next_rounded,
                        size: 20,
                        color: nextAction != null
                            ? scheme.onSurfaceVariant
                            : scheme.onSurfaceVariant.withValues(alpha: 0.35),
                      ),
                    ),
                  const SizedBox(width: 2),
                  IconButton(
                    key: const ValueKey('stop-button'),
                    tooltip: tr('Stop (S)'),
                    visualDensity: VisualDensity.compact,
                    onPressed: canStop ? model.stopPlayback : null,
                    icon: Icon(
                      Icons.stop_rounded,
                      size: 20,
                      color: canStop
                          ? scheme.onSurface
                          : scheme.onSurfaceVariant.withValues(alpha: 0.38),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            if (isOnDemand && contribution != null)
              IconButton(
                key: const ValueKey('now-playing-queue'),
                tooltip: isQueued
                    ? tr('Remove from queue')
                    : tr('Add to queue'),
                visualDensity: VisualDensity.compact,
                onPressed: () => model.toggleTopicQueue(contribution),
                icon: Icon(
                  isQueued
                      ? Icons.playlist_add_check_rounded
                      : Icons.playlist_add_rounded,
                  color: isQueued ? scheme.primary : scheme.onSurfaceVariant,
                ),
              )
            else if (station != null)
              IconButton(
                key: const ValueKey('now-playing-favorite'),
                tooltip: isFav
                    ? tr('Remove from favorites (F)')
                    : tr('Add to favorites (F)'),
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  if (onToggleFavorite != null) {
                    onToggleFavorite!(station);
                  } else {
                    model.toggleFavorite(station);
                  }
                },
                icon: Icon(
                  isFav ? Icons.star_rounded : Icons.star_outline_rounded,
                  color: isFav ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
            if (onToggleScan != null && model.scanActive && !isOnDemand)
              TextButton(
                key: const ValueKey('scan-active-pill'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  backgroundColor: scheme.primary.withValues(alpha: 0.16),
                ),
                onPressed: onToggleScan,
                child: Text(
                  '${tr('Scan')} · ${model.scanSecondsLeft}s',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            if (onSetSleepTimer != null && model.sleepSecondsLeft > 0)
              TextButton.icon(
                key: const ValueKey('sleep-timer-active-pill'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  backgroundColor: scheme.primary.withValues(alpha: 0.14),
                ),
                onPressed: () => onSetSleepTimer!(0),
                icon: Icon(
                  Icons.bedtime_outlined,
                  size: 14,
                  color: scheme.primary,
                ),
                label: Text(
                  '${model.sleepSecondsLeft ~/ 60}:${(model.sleepSecondsLeft % 60).toString().padLeft(2, '0')}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontFamily: monoFont(context),
                    fontWeight: FontWeight.w700,
                    color: scheme.primary,
                  ),
                ),
              ),
            if (onOpenQueue != null)
              IconButton(
                key: const ValueKey('now-playing-queue-open'),
                tooltip: tr('Up Next'),
                visualDensity: VisualDensity.compact,
                onPressed: onOpenQueue,
                icon: Badge(
                  isLabelVisible: queueCount > 0,
                  label: Text('$queueCount'),
                  child: Icon(
                    Icons.queue_music_rounded,
                    size: 20,
                    color: queueCount > 0
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                  ),
                ),
              ),
            IconButton(
              key: const ValueKey('toggle-live-translation'),
              tooltip: model.liveTranslationActive && liveCaptionHidden
                  ? tr('Show captions')
                  : trf('Live translation ({0} → {1})', [
                      model.translationSourceLang.toUpperCase(),
                      model.translationTargetLang.toUpperCase(),
                    ]),
              visualDensity: VisualDensity.compact,
              onPressed: onToggleTranslation ?? model.toggleLiveTranslation,
              icon: Badge(
                isLabelVisible: model.liveTranslationActive && liveCaptionHidden,
                smallSize: 7,
                child: Icon(
                  Icons.translate_rounded,
                  size: 18,
                  color: model.liveTranslationActive
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
            if (hasMoreItems)
              PopupMenuButton<String>(
                key: const ValueKey('now-playing-more'),
                tooltip: tr('More controls'),
                icon: Icon(
                  Icons.more_horiz_rounded,
                  size: 20,
                  color: scheme.onSurfaceVariant,
                ),
                padding: EdgeInsets.zero,
                onSelected: (val) {
                  switch (val) {
                    case 'scan':
                      onToggleScan?.call();
                    case 'ask_ai':
                      onAskAi?.call();
                    case 'copy':
                      onCopyTrack?.call();
                    case 'locate':
                      if (station != null && station.hasValidGeo) {
                        onLocateStation(station);
                      }
                    case 'sleep_0':
                      onSetSleepTimer?.call(0);
                    case 'sleep_15':
                      onSetSleepTimer?.call(15);
                    case 'sleep_30':
                      onSetSleepTimer?.call(30);
                    case 'sleep_60':
                      onSetSleepTimer?.call(60);
                    case 'sleep_90':
                      onSetSleepTimer?.call(90);
                  }
                },
                itemBuilder: (_) => [
                  if (onAskAi != null && station != null)
                    PopupMenuItem(
                      key: const ValueKey('now-playing-ask-ai'),
                      value: 'ask_ai',
                      child: Row(
                        children: [
                          Icon(
                            Icons.auto_awesome_rounded,
                            size: 17,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Flexible(child: Text(tr('Ask AI about this'))),
                        ],
                      ),
                    ),
                  if (!isOnDemand && onToggleScan != null)
                    PopupMenuItem(
                      key: const ValueKey('scan-button'),
                      value: 'scan',
                      child: Row(
                        children: [
                          Icon(
                            Icons.radar_rounded,
                            size: 17,
                            color: model.scanActive
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              model.scanActive
                                  ? tr('Stop scan mode')
                                  : tr('Auto-scan stations every 12s (X)'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (station != null && onCopyTrack != null)
                    PopupMenuItem(
                      value: 'copy',
                      child: Row(
                        children: [
                          Icon(
                            Icons.content_copy_rounded,
                            size: 17,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Flexible(child: Text(tr('Copy song title (C)'))),
                        ],
                      ),
                    ),
                  if (station != null && station.hasValidGeo)
                    PopupMenuItem(
                      value: 'locate',
                      child: Row(
                        children: [
                          Icon(
                            Icons.my_location_rounded,
                            size: 17,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Flexible(child: Text(tr('Show on map'))),
                        ],
                      ),
                    ),
                  if (onSetSleepTimer != null) ...[
                    const PopupMenuDivider(),
                    PopupMenuItem(
                      key: const ValueKey('sleep-timer-off'),
                      value: 'sleep_0',
                      enabled: model.sleepSecondsLeft > 0,
                      child: Row(
                        children: [
                          Icon(
                            Icons.bedtime_off_outlined,
                            size: 17,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text('${tr('Sleep timer')}: ${tr('Off')}'),
                          ),
                        ],
                      ),
                    ),
                    for (final m in const [15, 30, 60, 90])
                      PopupMenuItem(
                        key: ValueKey('sleep-timer-$m'),
                        value: 'sleep_$m',
                        child: Row(
                          children: [
                            Icon(
                              Icons.bedtime_outlined,
                              size: 17,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                '${tr('Sleep timer')}: ${trf('{0} min', [m])}',
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ],
              ),
            const SizedBox(width: 2),
            Listener(
              onPointerSignal: (signal) {
                if (signal is PointerScrollEvent &&
                    signal.scrollDelta.dy != 0) {
                  final step = signal.scrollDelta.dy > 0 ? -5.0 : 5.0;
                  if (snap.muted) {
                    if (step < 0) return;
                    model.toggleMute();
                    final next = (snap.volume > 0 ? snap.volume : step).clamp(
                      0.0,
                      100.0,
                    );
                    model.setVolume(next);
                  } else {
                    final next = (snap.volume + step).clamp(0.0, 100.0);
                    model.setVolume(next);
                  }
                }
              },
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: snap.muted ? tr('Unmute (M)') : tr('Mute (M)'),
                    visualDensity: VisualDensity.compact,
                    onPressed: model.toggleMute,
                    icon: Icon(
                      snap.muted || snap.volume <= 0
                          ? Icons.volume_off_rounded
                          : (snap.volume < 45
                                ? Icons.volume_down_rounded
                                : Icons.volume_up_rounded),
                      size: 20,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (sliderWidth > 0)
                    SizedBox(
                      width: sliderWidth,
                      child: Slider(
                        value: snap.muted ? 0 : snap.volume,
                        min: 0,
                        max: 100,
                        onChanged: (v) {
                          if (snap.muted && v > 0) model.toggleMute();
                          model.setVolume(v);
                        },
                      ),
                    ),
                ],
              ),
            ),
          ],
        );

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final twoRow = w < 820;

        final mainContent = twoRow
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  stationInfo(showQuality: w >= 480),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      // below the window minimum (tiled windows can get
                      // smaller) the controls shrink instead of overflowing
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: controls(
                            compact: w < 560,
                            sliderWidth: w >= 480 ? 84 : 60,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              )
            : Row(
                children: [
                  Expanded(child: stationInfo(showQuality: w >= 780)),
                  const SizedBox(width: 8),
                  controls(
                    compact: w < 820,
                    sliderWidth: w >= 940 ? 108 : 80,
                  ),
                ],
              );

        return Container(
          constraints: const BoxConstraints(minHeight: 62),
          padding: EdgeInsets.symmetric(
            horizontal: twoRow ? 10 : 14,
            vertical: twoRow ? 6 : 8,
          ),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(radii.radius),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: isOnDemand
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    mainContent,
                    const SizedBox(height: 4),
                    _OnDemandSeekBar(
                      positionSec: snap.positionSec,
                      durationSec: snap.durationSec,
                      enabled:
                          snap.status == PlaybackStatus.playing ||
                          snap.status == PlaybackStatus.paused,
                      onSeek: (sec) => model.seek(sec),
                      onSeekRelative: (delta) => model.seekRelative(delta),
                    ),
                  ],
                )
              : mainContent,
        );
      },
    );
  }
}

class _OnDemandSeekBar extends StatefulWidget {
  const _OnDemandSeekBar({
    required this.positionSec,
    required this.durationSec,
    required this.enabled,
    required this.onSeek,
    required this.onSeekRelative,
  });

  final double positionSec;
  final double durationSec;
  final bool enabled;
  final void Function(double seconds) onSeek;
  final void Function(double deltaSeconds) onSeekRelative;

  @override
  State<_OnDemandSeekBar> createState() => _OnDemandSeekBarState();
}

class _OnDemandSeekBarState extends State<_OnDemandSeekBar> {
  double? _draggingSec;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasDuration = widget.durationSec > 0;
    final maxDur = math.max(widget.durationSec, 1.0);
    final shownPos = (_draggingSec ?? widget.positionSec).clamp(0.0, maxDur);
    final posLabel = formatDurationSeconds(shownPos.round());
    final durLabel = hasDuration
        ? formatDurationSeconds(widget.durationSec.round())
        : '--:--';
    final canSeek = widget.enabled && hasDuration;

    return SizedBox(
      key: const ValueKey('on-demand-seek-bar'),
      height: 28,
      child: Row(
        children: [
          IconButton(
            key: const ValueKey('seek-back-15'),
            tooltip: tr('Back 15s'),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: widget.enabled
                ? () => widget.onSeekRelative(-15.0)
                : null,
            icon: Icon(
              Icons.fast_rewind_rounded,
              size: 18,
              color: widget.enabled
                  ? scheme.onSurfaceVariant
                  : scheme.onSurfaceVariant.withValues(alpha: 0.38),
            ),
          ),
          const SizedBox(width: 4),
          Text(
            posLabel,
            key: const ValueKey('seek-pos-label'),
            style: theme.textTheme.labelSmall?.copyWith(
              fontFamily: monoFont(context),
              fontSize: 10.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
          Expanded(
            child: SliderTheme(
              data: theme.sliderTheme.copyWith(
                trackHeight: 3,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
              ),
              child: Slider(
                key: const ValueKey('on-demand-seek-slider'),
                value: shownPos,
                min: 0.0,
                max: maxDur,
                onChanged: canSeek
                    ? (v) => setState(() => _draggingSec = v)
                    : null,
                onChangeEnd: canSeek
                    ? (v) {
                        setState(() => _draggingSec = null);
                        widget.onSeek(v);
                      }
                    : null,
              ),
            ),
          ),
          Text(
            durLabel,
            key: const ValueKey('seek-dur-label'),
            style: theme.textTheme.labelSmall?.copyWith(
              fontFamily: monoFont(context),
              fontSize: 10.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            key: const ValueKey('seek-forward-15'),
            tooltip: tr('Forward 15s'),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: widget.enabled
                ? () => widget.onSeekRelative(15.0)
                : null,
            icon: Icon(
              Icons.fast_forward_rounded,
              size: 18,
              color: widget.enabled
                  ? scheme.onSurfaceVariant
                  : scheme.onSurfaceVariant.withValues(alpha: 0.38),
            ),
          ),
        ],
      ),
    );
  }
}
