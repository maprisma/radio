import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'radio_model.dart';

/// Topic Knowledge Pools & Timed Listening Planner workspace.
class KnowledgePoolsView extends StatefulWidget {
  const KnowledgePoolsView({
    super.key,
    required this.model,
    required this.onPlayContribution,
    required this.onToggleQueue,
    this.onOpenQueue,
  });

  final RadioModel model;
  final ValueChanged<AudioContribution> onPlayContribution;
  final ValueChanged<AudioContribution> onToggleQueue;
  final VoidCallback? onOpenQueue;

  @override
  State<KnowledgePoolsView> createState() => _KnowledgePoolsViewState();
}

class _KnowledgePoolsViewState extends State<KnowledgePoolsView> {
  static IconData _iconFor(String name) => switch (name) {
    'science' => Icons.science_rounded,
    'public' => Icons.public_rounded,
    'history_edu' => Icons.history_edu_rounded,
    'newspaper' => Icons.newspaper_rounded,
    'school' => Icons.school_rounded,
    'headphones' => Icons.headphones_rounded,
    'podcasts' => Icons.podcasts_rounded,
    _ => Icons.auto_awesome_rounded,
  };

  static String _formatDuration(int sec) {
    if (sec <= 0) return tr('Unknown length');
    final mins = (sec / 60).round();
    if (mins < 60) return '$mins min';
    final h = mins ~/ 60;
    final m = mins % 60;
    return m == 0 ? '${h}h' : '${h}h ${m}m';
  }

  static String _formatDate(String iso) {
    final dt = DateTime.tryParse(iso);
    if (dt == null) return '';
    final local = dt.toLocal();
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
  }

  Future<void> _planSession(int minutes) async {
    final preview = widget.model.previewPoolSession(minutes);
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    if (preview.items.isEmpty) {
      final msg = preview.skippedUnknownDuration > 0
          ? trf(
              'No timed episodes available ({0} item(s) had unknown length and were skipped).',
              ['${preview.skippedUnknownDuration}'],
            )
          : tr('No unheard episodes fit this listening session.');
      messenger.showSnackBar(SnackBar(content: Text(msg)));
      return;
    }

    final freeSlots = widget.model.freeTopicQueueSlots;
    final estMins = (preview.totalDurationSec / 60).round();
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('pool-session-preview'),
        title: Text(
          trf('{0} min session · {1} episode(s)', [
            '$estMins',
            '${preview.items.length}',
          ]),
        ),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (freeSlots <= 0) ...[
                  Text(
                    tr('Up Next queue is full. Clear items to enqueue this session.'),
                    style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                      color: Theme.of(ctx).colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                for (final item in preview.items)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.play_circle_outline_rounded, size: 18),
                    title: Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      [
                        if (item.broadcaster.isNotEmpty) item.broadcaster,
                        _formatDuration(item.durationSec),
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                if (preview.skippedUnknownDuration > 0) ...[
                  const SizedBox(height: 8),
                  Text(
                    trf('{0} item(s) skipped (unknown length).', [
                      '${preview.skippedUnknownDuration}',
                    ]),
                    style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                      color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(tr('Cancel')),
          ),
          OutlinedButton(
            key: const ValueKey('pool-session-enqueue'),
            onPressed: freeSlots > 0
                ? () => Navigator.of(ctx).pop('enqueue')
                : null,
            child: Text(tr('Add to Up Next')),
          ),
          FilledButton.icon(
            key: const ValueKey('pool-session-play'),
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            label: Text(tr('Play now')),
            onPressed: () => Navigator.of(ctx).pop('play'),
          ),
        ],
      ),
    );
    if (action == null || !mounted) return;

    final res = widget.model.planAndEnqueuePoolSession(minutes);
    final mins = (res.addedDurationSec / 60).round();
    if (action == 'play') {
      final first = res.firstAdded ?? preview.items.first;
      widget.onPlayContribution(first);
    }
    if (res.addedCount == 0) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(tr('Up Next queue is full. No episodes were added.')),
          action: widget.onOpenQueue != null
              ? SnackBarAction(
                  label: tr('View queue'),
                  onPressed: widget.onOpenQueue!,
                )
              : null,
        ),
      );
      return;
    }
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          trf('Added {0} episode(s) ({1} min) to Listening Queue', [
            '${res.addedCount}',
            '$mins',
          ]),
        ),
        action: widget.onOpenQueue != null
            ? SnackBarAction(
                label: tr('View queue'),
                onPressed: widget.onOpenQueue!,
              )
            : SnackBarAction(
                label: tr('Undo'),
                onPressed: () => widget.model.undoLastPlannedSession(),
              ),
      ),
    );
  }

  Future<void> _openPoolEditor({KnowledgePool? existing}) async {
    final model = widget.model;
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final kwCtrl = TextEditingController(
      text: existing?.keywords.join(', ') ?? '',
    );
    var iconName = existing?.iconName ?? 'auto_awesome';
    var language = existing?.language ?? '';
    final selectedFeeds = <String>{...?existing?.podcastFeedIds};
    final selectedYt = <String>{...?existing?.youtubeChannelIds};

    final saved = await showDialog<KnowledgePool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final subs = model.podcastSubscriptions;
          final ytChannels = model.youtubeEnabled
              ? model.youtubeChannels
              : const <YouTubeChannel>[];
          return AlertDialog(
            title: Text(
              existing == null
                  ? tr('New Knowledge Pool')
                  : tr('Edit Knowledge Pool'),
            ),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      key: const ValueKey('pool-name-input'),
                      controller: nameCtrl,
                      decoration: InputDecoration(
                        labelText: tr('Pool name'),
                        hintText: 'AI & Local LLMs',
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const ValueKey('pool-keywords-input'),
                      controller: kwCtrl,
                      decoration: InputDecoration(
                        labelText: tr('Topic keywords (comma-separated)'),
                        hintText: 'quantum physics, space, climate',
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Text(tr('Language')),
                        const SizedBox(width: 12),
                        DropdownButton<String>(
                          value: language,
                          isDense: true,
                          items: [
                            DropdownMenuItem(
                              value: '',
                              child: Text(tr('All languages')),
                            ),
                            const DropdownMenuItem(value: 'de', child: Text('DE')),
                            const DropdownMenuItem(value: 'en', child: Text('EN')),
                            const DropdownMenuItem(value: 'fr', child: Text('FR')),
                          ],
                          onChanged: (v) {
                            if (v != null) setDialogState(() => language = v);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final ic in KnowledgePool.allowedIcons)
                          ChoiceChip(
                            label: Icon(_iconFor(ic), size: 16),
                            selected: iconName == ic,
                            onSelected: (_) =>
                                setDialogState(() => iconName = ic),
                          ),
                      ],
                    ),
                    if (subs.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(
                        tr('Subscribed podcasts'),
                        style: Theme.of(ctx).textTheme.labelLarge,
                      ),
                      const SizedBox(height: 4),
                      for (final s in subs)
                        CheckboxListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          value: selectedFeeds.contains(s.id),
                          title: Text(
                            s.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onChanged: (v) => setDialogState(() {
                            if (v == true) {
                              selectedFeeds.add(s.id);
                            } else {
                              selectedFeeds.remove(s.id);
                            }
                          }),
                        ),
                    ],
                    if (ytChannels.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        tr('YouTube channels'),
                        style: Theme.of(ctx).textTheme.labelLarge,
                      ),
                      const SizedBox(height: 4),
                      for (final ch in ytChannels)
                        CheckboxListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          value: selectedYt.contains(ch.id),
                          title: Text(
                            ch.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onChanged: (v) => setDialogState(() {
                            if (v == true) {
                              selectedYt.add(ch.id);
                            } else {
                              selectedYt.remove(ch.id);
                            }
                          }),
                        ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(tr('Cancel')),
              ),
              FilledButton(
                key: const ValueKey('pool-save-button'),
                onPressed: () {
                  final rawName = nameCtrl.text.trim();
                  if (rawName.isEmpty) return;
                  final kws = kwCtrl.text
                      .split(',')
                      .map((s) => s.trim())
                      .where((s) => s.isNotEmpty)
                      .toList();
                  final pool = KnowledgePool.sanitized(
                    id: existing?.id ??
                        KnowledgePool.idForName(
                          rawName,
                          salt: DateTime.now().millisecondsSinceEpoch,
                        ),
                    name: rawName,
                    iconName: iconName,
                    keywords: kws,
                    podcastFeedIds: selectedFeeds,
                    youtubeChannelIds: selectedYt,
                    language: language,
                  );
                  Navigator.of(ctx).pop(pool);
                },
                child: Text(tr('Save')),
              ),
            ],
          );
        },
      ),
    );
    nameCtrl.dispose();
    kwCtrl.dispose();
    if (saved != null) {
      model.upsertKnowledgePool(saved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    final pools = model.knowledgePools;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 740;
          if (pools.isEmpty) {
            return _buildEmptyStarterView(context);
          }
          if (wide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: 270, child: _buildPoolsSidebar(context)),
                const SizedBox(width: 14),
                Expanded(child: _buildPoolInboxPane(context)),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildCompactPoolSelector(context),
              const SizedBox(height: 10),
              Expanded(child: _buildPoolInboxPane(context)),
            ],
          );
        },
      ),
    );
  }

  Widget _buildEmptyStarterView(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 580),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.hub_rounded,
                  size: 44,
                  color: scheme.primary,
                ),
                const SizedBox(height: 10),
                Text(
                  tr('Topic Knowledge Pools'),
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  tr(
                    'Group topic keywords, subscribed podcasts, and optional YouTube channels into themed pools, then build timed listening sessions with one click.',
                  ),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final starter in starterKnowledgePools)
                      ActionChip(
                        key: ValueKey('starter-${starter.id}'),
                        avatar: Icon(_iconFor(starter.iconName), size: 16),
                        label: Text(starter.name),
                        onPressed: () =>
                            widget.model.upsertKnowledgePool(starter),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                FilledButton.icon(
                  key: const ValueKey('create-first-pool'),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: Text(tr('New Knowledge Pool')),
                  onPressed: () => unawaited(_openPoolEditor()),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPoolsSidebar(BuildContext context) {
    final model = widget.model;
    final scheme = Theme.of(context).colorScheme;
    final pools = model.knowledgePools;
    final selected = model.selectedKnowledgePool;

    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    tr('Knowledge Pools'),
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('add-pool-button'),
                  tooltip: tr('New Knowledge Pool'),
                  icon: const Icon(Icons.add_rounded, size: 20),
                  onPressed: () => unawaited(_openPoolEditor()),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.separated(
              itemCount: pools.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final pool = pools[i];
                final isSel = selected?.id == pool.id;
                final sourceCount =
                    pool.keywords.length +
                    pool.podcastFeedIds.length +
                    (model.youtubeEnabled ? pool.youtubeChannelIds.length : 0);
                return ListTile(
                  dense: true,
                  selected: isSel,
                  leading: Icon(
                    _iconFor(pool.iconName),
                    size: 19,
                    color: isSel ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  title: Text(
                    pool.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    trf('{0} source(s)', ['$sourceCount']),
                    style: const TextStyle(fontSize: 11),
                  ),
                  trailing: PopupMenuButton<String>(
                    iconSize: 18,
                    onSelected: (action) {
                      if (action == 'edit') {
                        unawaited(_openPoolEditor(existing: pool));
                      } else if (action == 'delete') {
                        model.deleteKnowledgePool(pool.id);
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'edit', child: Text(tr('Edit'))),
                      PopupMenuItem(value: 'delete', child: Text(tr('Delete'))),
                    ],
                  ),
                  onTap: () => model.selectKnowledgePool(pool.id),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactPoolSelector(BuildContext context) {
    final model = widget.model;
    final pools = model.knowledgePools;
    final selected = model.selectedKnowledgePool;
    return Row(
      children: [
        Expanded(
          child: DropdownButton<String>(
            isExpanded: true,
            value: selected?.id,
            items: [
              for (final p in pools)
                DropdownMenuItem(value: p.id, child: Text(p.name)),
            ],
            onChanged: (id) {
              if (id != null) model.selectKnowledgePool(id);
            },
          ),
        ),
        const SizedBox(width: 8),
        IconButton(
          tooltip: tr('New Knowledge Pool'),
          icon: const Icon(Icons.add_rounded),
          onPressed: () => unawaited(_openPoolEditor()),
        ),
      ],
    );
  }

  Widget _buildPoolInboxPane(BuildContext context) {
    final model = widget.model;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final pool = model.selectedKnowledgePool;
    if (pool == null) return const SizedBox.shrink();

    final items = model.selectedPoolFilteredItems;
    final pendingSchedules = model.pendingSchedules;

    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 12, 8),
            child: Row(
              children: [
                Icon(_iconFor(pool.iconName), size: 22, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        pool.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (pool.keywords.isNotEmpty)
                        Text(
                          pool.keywords.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: tr('Edit'),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  onPressed: () => unawaited(_openPoolEditor(existing: pool)),
                ),
                IconButton(
                  key: const ValueKey('refresh-pool-button'),
                  tooltip: tr('Refresh'),
                  icon: const Icon(Icons.refresh_rounded, size: 19),
                  onPressed: () => unawaited(
                    model.refreshSelectedKnowledgePool(forceRefresh: true),
                  ),
                ),
              ],
            ),
          ),
          // Timed Listening Session Planner bar
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  tr('Plan listening session:'),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                for (final mins in const [30, 60, 90])
                  ActionChip(
                    key: ValueKey('plan-session-$mins'),
                    avatar: const Icon(Icons.playlist_play_rounded, size: 16),
                    label: Text('$mins min'),
                    onPressed: () => _planSession(mins),
                  ),
                if (model.canUndoLastPlannedSession)
                  TextButton.icon(
                    onPressed: () => model.undoLastPlannedSession(),
                    icon: const Icon(Icons.undo_rounded, size: 16),
                    label: Text(tr('Undo')),
                  ),
              ],
            ),
          ),
          // Duration filter + Hide completed toggle
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final entry in [
                  (PoolDurationFilter.all, tr('All')),
                  (PoolDurationFilter.short, '< 15m'),
                  (PoolDurationFilter.medium, '15–45m'),
                  (PoolDurationFilter.long, '45m+'),
                ])
                  FilterChip(
                    label: Text(entry.$2),
                    selected: model.poolDurationFilter == entry.$1,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => model.setPoolDurationFilter(entry.$1),
                  ),
                FilterChip(
                  label: Text(tr('Hide completed')),
                  selected: model.poolHideCompleted,
                  visualDensity: VisualDensity.compact,
                  onSelected: (v) => model.setPoolHideCompleted(v),
                ),
              ],
            ),
          ),
          if (pendingSchedules.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              color: scheme.surfaceContainerLow,
              child: Row(
                children: [
                  Icon(Icons.alarm_on_rounded, size: 15, color: scheme.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      trf('Upcoming live broadcast: {0} · {1}', [
                        pendingSchedules.first.station.displayName,
                        formatLocalHm(
                          pendingSchedules.first.nextFireEpoch,
                          model.scheduleZone,
                        ),
                      ]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
          const Divider(height: 1),
          Expanded(
            child: model.poolLoading
                ? const Center(child: CircularProgressIndicator())
                : model.poolError != null && items.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        model.poolError!,
                        style: TextStyle(color: scheme.error),
                      ),
                    ),
                  )
                : items.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            tr('No items loaded for this pool yet.'),
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 10),
                          FilledButton.tonalIcon(
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: Text(tr('Refresh pool')),
                            onPressed: () => unawaited(
                              model.refreshSelectedKnowledgePool(
                                forceRefresh: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(12),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, i) => _buildInboxTile(context, items[i]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildInboxTile(BuildContext context, AudioContribution ep) {
    final model = widget.model;
    final scheme = Theme.of(context).colorScheme;
    final progress = model.podcastProgressFor(ep);
    final epKey = podcastProgressKey(ep);
    final playing =
        model.playback.isOnDemand &&
        model.playback.contribution != null &&
        podcastProgressKey(model.playback.contribution!) == epKey;
    final queuedItem = model.topicQueue
        .where((q) => podcastProgressKey(q) == epKey)
        .firstOrNull;
    final queued = queuedItem != null;
    final dateStr = _formatDate(ep.publishedAt);
    final durStr = _formatDuration(ep.durationSec);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: playing
            ? scheme.primaryContainer.withValues(alpha: 0.25)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: playing ? scheme.primary : scheme.outlineVariant,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ep.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      [
                        if (ep.broadcaster.isNotEmpty) ep.broadcaster,
                        if (dateStr.isNotEmpty) dateStr,
                        durStr,
                      ].join(' · '),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: queued ? tr('Remove from queue') : tr('Add to queue'),
                icon: Icon(
                  queued
                      ? Icons.playlist_add_check_rounded
                      : Icons.playlist_add_rounded,
                  size: 18,
                  color: queued ? scheme.primary : scheme.onSurfaceVariant,
                ),
                onPressed: () => widget.onToggleQueue(queuedItem ?? ep),
              ),
              IconButton(
                tooltip: tr('Play'),
                icon: Icon(
                  playing && model.playback.status == PlaybackStatus.playing
                      ? Icons.pause_circle_filled_rounded
                      : Icons.play_circle_filled_rounded,
                  size: 26,
                  color: scheme.primary,
                ),
                onPressed: () {
                  if (playing &&
                      model.playback.status == PlaybackStatus.playing) {
                    unawaited(model.pausePlayback());
                  } else if (playing &&
                      model.playback.status == PlaybackStatus.paused) {
                    unawaited(model.resumePlayback());
                  } else {
                    widget.onPlayContribution(ep);
                  }
                },
              ),
            ],
          ),
          if (progress != null &&
              progress.fraction > 0 &&
              !progress.completed) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: progress.fraction,
                minHeight: 4,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
