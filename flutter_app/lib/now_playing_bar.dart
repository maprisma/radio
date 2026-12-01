import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'radio_model.dart';
import 'station_badge.dart';
import 'theme.dart';

/// Responsive floating bottom Now Playing bar with live ICY stream title, quality pill,
/// favorite star toggle, Play/Pause + Stop transport buttons, and volume control.
///
/// Adapts smoothly from compact 440px windows (two-row layout) up to 4K monitors (single row).
class NowPlayingBar extends StatelessWidget {
  const NowPlayingBar({
    super.key,
    required this.model,
    required this.onLocateStation,
  });

  final RadioModel model;
  final void Function(RadioStation station) onLocateStation;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final marks = markColors(context);
    final snap = model.playback;
    final station = snap.station;
    final isFav = station != null && model.isFavorite(station.uuid);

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
      PlaybackStatus.paused =>
        marks.fresh,
      PlaybackStatus.error => scheme.error,
      PlaybackStatus.stopped => scheme.onSurfaceVariant,
    };

    final statusLine = switch (snap.status) {
      PlaybackStatus.playing => snap.streamTitle.isNotEmpty
          ? snap.streamTitle
          : (station?.locationLabel.isNotEmpty == true
              ? trf('Live · {0}', [station!.locationLabel])
              : tr('Live')),
      PlaybackStatus.connecting => tr('Connecting to stream…'),
      PlaybackStatus.buffering => tr('Buffering…'),
      PlaybackStatus.paused => station?.locationLabel.isNotEmpty == true
          ? trf('Paused · {0}', [station!.locationLabel])
          : tr('Paused'),
      PlaybackStatus.error => snap.errorMessage ?? tr('Stream unavailable'),
      PlaybackStatus.stopped => station != null
          ? (station.locationLabel.isNotEmpty
              ? station.locationLabel
              : tr('Stopped'))
          : tr('Spin the globe and click a glowing beacon to tune in'),
    };

    Widget stationInfo({required bool showQuality}) => InkWell(
          borderRadius: BorderRadius.circular(radii.control),
          onTap: station != null && station.hasValidGeo
              ? () => onLocateStation(station)
              : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
            child: Row(
              children: [
                if (station != null)
                  StationBadge(
                    station: station,
                    size: 40,
                    active: snap.isActive,
                  )
                else
                  Container(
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
                const SizedBox(width: 10),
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
                          Flexible(
                            child: Text(
                              station?.displayName ?? tr('Maprisma Radio'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (showQuality && quality.isNotEmpty) ...[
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
                      Text(
                        statusLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: snap.status == PlaybackStatus.error
                              ? scheme.error
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );

    final canStop = snap.isActive || snap.isPaused;
    final playIcon = snap.status == PlaybackStatus.connecting ||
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
            snap.isActive ? Icons.pause_rounded : Icons.play_arrow_rounded,
            size: 20,
          );

    Widget controls({required bool compact, required double sliderWidth}) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (station != null)
              IconButton(
                key: const ValueKey('now-playing-favorite'),
                tooltip: isFav
                    ? tr('Remove from favorites (F)')
                    : tr('Add to favorites (F)'),
                visualDensity: VisualDensity.compact,
                onPressed: () => model.toggleFavorite(station),
                icon: Icon(
                  isFav ? Icons.star_rounded : Icons.star_outline_rounded,
                  color: isFav ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
            const SizedBox(width: 2),
            if (compact)
              IconButton.filledTonal(
                key: const ValueKey('play-stop-button'),
                tooltip: snap.isActive ? tr('Pause') : tr('Play'),
                onPressed: model.togglePlayPause,
                icon: playIcon,
              )
            else
              FilledButton.tonalIcon(
                key: const ValueKey('play-stop-button'),
                onPressed: model.togglePlayPause,
                icon: playIcon,
                label: Text(snap.isActive ? tr('Pause') : tr('Play')),
              ),
            const SizedBox(width: 4),
            IconButton(
              key: const ValueKey('stop-button'),
              tooltip: tr('Stop'),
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
            const SizedBox(width: 6),
            IconButton(
              tooltip: snap.muted ? tr('Unmute') : tr('Mute'),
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
        );

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final twoRow = w < 640;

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
          child: twoRow
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    stationInfo(showQuality: w >= 480),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        controls(
                          compact: w < 520,
                          sliderWidth: w >= 460 ? 84 : 64,
                        ),
                      ],
                    ),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: stationInfo(showQuality: w >= 720)),
                    const SizedBox(width: 8),
                    controls(
                      compact: w < 740,
                      sliderWidth: w >= 860 ? 112 : 84,
                    ),
                  ],
                ),
        );
      },
    );
  }
}
