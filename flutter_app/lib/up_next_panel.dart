import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'radio_model.dart';
import 'theme.dart';

/// Dedicated, reorderable Up Next playback queue panel shared across Topics,
/// Podcasts, YouTube Audio, and Knowledge Pool listening sessions.
class UpNextPanel extends StatelessWidget {
  const UpNextPanel({
    super.key,
    required this.model,
    required this.onPlayContribution,
    this.onClearWithUndo,
    this.onClose,
    this.width = 320,
  });

  final RadioModel model;
  final ValueChanged<AudioContribution> onPlayContribution;
  final VoidCallback? onClearWithUndo;
  final VoidCallback? onClose;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final queue = model.topicQueue;
    final activeId = model.playback.isOnDemand
        ? model.playback.contribution?.id
        : null;
    final activeKey =
        model.playback.isOnDemand && model.playback.contribution != null
        ? podcastProgressKey(model.playback.contribution!)
        : null;
    final isPlaying = model.playback.isActive;
    final playingFromQueue =
        isPlaying &&
        activeId != null &&
        queue.any(
          (q) => q.id == activeId || (activeKey != null && podcastProgressKey(q) == activeKey),
        );

    final totalSec = queue.fold<int>(
      0,
      (sum, item) => sum + (item.durationSec > 0 ? item.durationSec : 0),
    );
    final subtitle = totalSec > 0
        ? '${trf('{0} in queue', [queue.length])} · ${formatDurationSeconds(totalSec)}'
        : trf('{0} in queue', [queue.length]);

    return Container(
      key: const ValueKey('up-next-panel'),
      width: width,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(radii.radius),
        border: Border.all(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 6, 8),
            child: Row(
              children: [
                Icon(Icons.queue_music_rounded, size: 19, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tr('Up Next'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (queue.isNotEmpty && !playingFromQueue)
                  Padding(
                    padding: const EdgeInsets.only(right: 2),
                    child: FilledButton.tonalIcon(
                      key: const ValueKey('play-queue-button'),
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                      ),
                      onPressed: () => onPlayContribution(queue.first),
                      icon: const Icon(Icons.play_arrow_rounded, size: 16),
                      label: Text(tr('Play')),
                    ),
                  ),
                if (queue.isNotEmpty)
                  IconButton(
                    key: const ValueKey('clear-queue-button'),
                    tooltip: tr('Clear queue'),
                    visualDensity: VisualDensity.compact,
                    iconSize: 18,
                    onPressed: () {
                      if (onClearWithUndo != null) {
                        onClearWithUndo!();
                      } else {
                        model.clearTopicQueue();
                      }
                    },
                    icon: const Icon(Icons.delete_sweep_outlined),
                  ),
                if (onClose != null)
                  IconButton(
                    tooltip: tr('Close'),
                    visualDensity: VisualDensity.compact,
                    iconSize: 18,
                    onPressed: onClose,
                    icon: const Icon(Icons.close_rounded),
                  ),
              ],
            ),
          ),
          Divider(height: 1, color: scheme.outlineVariant),
          Expanded(
            child: queue.isEmpty
                ? Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.queue_music_rounded,
                            size: 36,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.5,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            tr('Up Next is empty'),
                            style: theme.textTheme.titleSmall,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            tr(
                              'Queue episodes from Topics, Podcasts, YouTube, or Knowledge Pools. They play automatically in order.',
                            ),
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : ReorderableListView.builder(
                    buildDefaultDragHandles: false,
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    itemCount: queue.length,
                    onReorderItem: (from, to) => model.reorderTopicQueue(
                      from,
                      to > from ? to + 1 : to,
                    ),
                    itemBuilder: (ctx, i) {
                      final item = queue[i];
                      final active =
                          isPlaying &&
                          (activeId == item.id ||
                              (activeKey != null &&
                                  podcastProgressKey(item) == activeKey));
                      final prog = model.podcastProgressFor(item);
                      final subParts = <String>[
                        if (item.broadcaster.isNotEmpty) item.broadcaster,
                        if (item.showTitle.isNotEmpty) item.showTitle,
                        if (item.durationSec > 0) item.formattedDuration,
                      ];
                      return Padding(
                        key: ValueKey('queue-row-${item.id}'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        child: Material(
                          color: active
                              ? scheme.primary.withValues(alpha: 0.14)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(radii.control),
                          child: InkWell(
                            key: ValueKey('queue-item-${item.id}'),
                            borderRadius: BorderRadius.circular(radii.control),
                            onTap: () => onPlayContribution(item),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(4, 7, 4, 7),
                              child: Row(
                                children: [
                                  ReorderableDragStartListener(
                                    index: i,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 4,
                                      ),
                                      child: Icon(
                                        Icons.drag_indicator_rounded,
                                        size: 16,
                                        color: scheme.onSurfaceVariant
                                            .withValues(alpha: 0.65),
                                      ),
                                    ),
                                  ),
                                  Icon(
                                    active
                                        ? Icons.graphic_eq_rounded
                                        : Icons.play_circle_outline_rounded,
                                    size: 19,
                                    color: active
                                        ? scheme.primary
                                        : scheme.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          item.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                fontWeight: active
                                                    ? FontWeight.w700
                                                    : FontWeight.w600,
                                                color: active
                                                    ? accentText(context)
                                                    : scheme.onSurface,
                                              ),
                                        ),
                                        if (subParts.isNotEmpty)
                                          Text(
                                            subParts.join(' · '),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.labelSmall
                                                ?.copyWith(
                                                  color:
                                                      scheme.onSurfaceVariant,
                                                ),
                                          ),
                                        if (prog != null &&
                                            prog.canResume &&
                                            prog.fraction > 0) ...[
                                          const SizedBox(height: 3),
                                          ClipRRect(
                                            borderRadius: BorderRadius.circular(
                                              2,
                                            ),
                                            child: LinearProgressIndicator(
                                              value: prog.fraction,
                                              minHeight: 2.5,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    key: ValueKey('queue-remove-${item.id}'),
                                    tooltip: tr('Remove'),
                                    visualDensity: VisualDensity.compact,
                                    iconSize: 16,
                                    onPressed: () =>
                                        model.removeFromTopicQueue(item.id),
                                    icon: Icon(
                                      Icons.close_rounded,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
