import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'radio_model.dart';
import 'station_badge.dart';
import 'theme.dart';

/// Collapsible left-hand Favorites panel: searchable, drag-to-reorder, rename, remove with Undo,
/// quick-play slots 1-9, and click-to-fly on the 3D globe.
class FavoritesPanel extends StatefulWidget {
  const FavoritesPanel({
    super.key,
    required this.model,
    required this.onPlayAndFly,
    required this.onFlyOnly,
    this.onOpenWebsite,
    this.onCopyStreamUrl,
    required this.onClose,
    required this.onRemoved,
    this.width = 288,
  });

  final RadioModel model;
  final void Function(RadioStation station) onPlayAndFly;
  final void Function(RadioStation station) onFlyOnly;
  final void Function(RadioStation station)? onOpenWebsite;
  final void Function(RadioStation station)? onCopyStreamUrl;
  final VoidCallback onClose;
  final void Function(int index, RadioStation station) onRemoved;
  final double width;

  @override
  State<FavoritesPanel> createState() => _FavoritesPanelState();
}

class _FavoritesPanelState extends State<FavoritesPanel> {
  late final TextEditingController _searchController = TextEditingController(
    text: widget.model.favoritesQuery,
  );
  bool _showRecent = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _renameDialog(RadioStation station) async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _RenameFavoriteDialog(station: station),
    );
    if (result != null) {
      final trimmed = result.trim();
      widget.model.renameFavorite(
        station.uuid,
        trimmed == station.name ? null : trimmed,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final favorites = widget.model.filteredFavorites;
    final total = widget.model.favorites.length;
    final history = widget.model.history;
    final searching = widget.model.favoritesQuery.trim().isNotEmpty;
    final activeUuid = widget.model.playback.station?.uuid;
    final isPlaying = widget.model.playback.isActive;

    return Container(
      width: widget.width,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(radii.radius),
        border: Border.all(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          // Header with Favorites | Recent segmented switch
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 6, 8),
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(radii.control),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: InkWell(
                            borderRadius: BorderRadius.circular(
                              radii.control - 1,
                            ),
                            onTap: () => setState(() => _showRecent = false),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: !_showRecent
                                    ? scheme.primary
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(
                                  radii.control - 1,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                total > 0
                                    ? '${tr('Favorites')} ($total)'
                                    : tr('Favorites'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: !_showRecent
                                      ? scheme.onPrimary
                                      : scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: InkWell(
                            borderRadius: BorderRadius.circular(
                              radii.control - 1,
                            ),
                            onTap: () => setState(() => _showRecent = true),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: _showRecent
                                    ? scheme.primary
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(
                                  radii.control - 1,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                history.isNotEmpty
                                    ? '${tr('Recent')} (${history.length})'
                                    : tr('Recent'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: _showRecent
                                      ? scheme.onPrimary
                                      : scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_showRecent && history.isNotEmpty)
                  IconButton(
                    tooltip: tr('Clear listening history'),
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    onPressed: widget.model.clearHistory,
                    icon: const Icon(Icons.delete_sweep_outlined),
                  ),
                IconButton(
                  tooltip: tr('Hide favorites'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
              ],
            ),
          ),

          // Dedicated favorites search box
          if (!_showRecent && total > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
              child: TextField(
                key: const ValueKey('favorites-search'),
                controller: _searchController,
                onChanged: widget.model.setFavoritesQuery,
                style: theme.textTheme.bodySmall,
                decoration: InputDecoration(
                  hintText: tr('Search favorites…'),
                  prefixIcon: const Icon(Icons.search_rounded, size: 16),
                  prefixIconConstraints: const BoxConstraints(minWidth: 34),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  suffixIcon: searching
                      ? IconButton(
                          tooltip: tr('Clear'),
                          iconSize: 16,
                          visualDensity: VisualDensity.compact,
                          onPressed: () {
                            _searchController.clear();
                            widget.model.setFavoritesQuery('');
                          },
                          icon: const Icon(Icons.close_rounded),
                        )
                      : null,
                ),
              ),
            ),

          Divider(height: 1, color: scheme.outlineVariant),

          // Favorites or Recent list
          Expanded(
            child: _showRecent
                ? (history.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Text(
                              tr('Stations you listen to will appear here.'),
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          itemCount: history.length,
                          itemBuilder: (ctx, i) {
                            final entry = history[i];
                            final st = entry.station;
                            final isFav = widget.model.isFavorite(st.uuid);
                            return _RecentTile(
                              entry: entry,
                              isPlaying: isPlaying && activeUuid == st.uuid,
                              isFavorite: isFav,
                              onTap: () => widget.onPlayAndFly(st),
                              onToggleFavorite: () {
                                if (isFav) {
                                  final removed = widget.model.removeFavorite(
                                    st.uuid,
                                  );
                                  if (removed != null) {
                                    widget.onRemoved(removed.$1, removed.$2);
                                  }
                                } else {
                                  widget.model.toggleFavorite(st);
                                }
                              },
                              onFly: () => widget.onFlyOnly(st),
                              onOpenWebsite: widget.onOpenWebsite != null
                                  ? () => widget.onOpenWebsite!(st)
                                  : null,
                              onCopyStreamUrl: widget.onCopyStreamUrl != null
                                  ? () => widget.onCopyStreamUrl!(st)
                                  : null,
                            );
                          },
                        ))
                : total == 0
                ? _EmptyFavorites(scheme: scheme, theme: theme)
                : favorites.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        tr('No matching favorites'),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  )
                : searching
                ? ListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    itemCount: favorites.length,
                    itemBuilder: (ctx, i) => _FavoriteTile(
                      key: ValueKey('fav-search-${favorites[i].uuid}'),
                      station: favorites[i],
                      slotIndex: widget.model.favorites.indexWhere(
                        (s) => s.uuid == favorites[i].uuid,
                      ),
                      isPlaying: isPlaying && activeUuid == favorites[i].uuid,
                      showDragHandle: false,
                      onTap: () => widget.onPlayAndFly(favorites[i]),
                      onFly: () => widget.onFlyOnly(favorites[i]),
                      onOpenWebsite: widget.onOpenWebsite != null
                          ? () => widget.onOpenWebsite!(favorites[i])
                          : null,
                      onCopyStreamUrl: widget.onCopyStreamUrl != null
                          ? () => widget.onCopyStreamUrl!(favorites[i])
                          : null,
                      onRename: () => _renameDialog(favorites[i]),
                      onRemove: () {
                        final removed = widget.model.removeFavorite(
                          favorites[i].uuid,
                        );
                        if (removed != null) {
                          widget.onRemoved(removed.$1, removed.$2);
                        }
                      },
                    ),
                  )
                : ReorderableListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    buildDefaultDragHandles: false,
                    itemCount: favorites.length,
                    onReorderItem: (from, to) => widget.model.reorderFavorites(
                      from,
                      to > from ? to + 1 : to,
                    ),
                    itemBuilder: (ctx, i) => _FavoriteTile(
                      key: ValueKey('fav-${favorites[i].uuid}'),
                      station: favorites[i],
                      slotIndex: i,
                      isPlaying: isPlaying && activeUuid == favorites[i].uuid,
                      showDragHandle: true,
                      onTap: () => widget.onPlayAndFly(favorites[i]),
                      onFly: () => widget.onFlyOnly(favorites[i]),
                      onOpenWebsite: widget.onOpenWebsite != null
                          ? () => widget.onOpenWebsite!(favorites[i])
                          : null,
                      onCopyStreamUrl: widget.onCopyStreamUrl != null
                          ? () => widget.onCopyStreamUrl!(favorites[i])
                          : null,
                      onRename: () => _renameDialog(favorites[i]),
                      onRemove: () {
                        final removed = widget.model.removeFavorite(
                          favorites[i].uuid,
                        );
                        if (removed != null) {
                          widget.onRemoved(removed.$1, removed.$2);
                        }
                      },
                    ),
                  ),
          ),

          if (!_showRecent && total > 0 && !searching)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
              child: Text(
                tr('Drag to reorder · Press 1–9 for quick play'),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
            ),
        ],
      ),
    );
  }
}

class _RenameFavoriteDialog extends StatefulWidget {
  const _RenameFavoriteDialog({required this.station});
  final RadioStation station;

  @override
  State<_RenameFavoriteDialog> createState() => _RenameFavoriteDialogState();
}

class _RenameFavoriteDialogState extends State<_RenameFavoriteDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.station.customName ?? widget.station.name,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.station;
    return AlertDialog(
      title: Text(tr('Rename favorite')),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: TextField(
          controller: _controller,
          autofocus: true,
          maxLength: 80,
          decoration: InputDecoration(hintText: st.name, counterText: ''),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
      ),
      actions: [
        if (st.customName != null && st.customName!.isNotEmpty)
          TextButton(
            onPressed: () => Navigator.pop(context, ''),
            child: Text(tr('Reset')),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: Text(tr('Save')),
        ),
      ],
    );
  }
}

class _EmptyFavorites extends StatelessWidget {
  const _EmptyFavorites({required this.scheme, required this.theme});

  final ColorScheme scheme;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.star_outline_rounded,
              size: 36,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
            ),
            const SizedBox(height: 10),
            Text(tr('No favorites yet'), style: theme.textTheme.titleSmall),
            const SizedBox(height: 6),
            Text(
              tr(
                'Click the star on any station to save it here for instant tuning.',
              ),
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
}

class _FavoriteTile extends StatefulWidget {
  const _FavoriteTile({
    super.key,
    required this.station,
    required this.slotIndex,
    required this.isPlaying,
    required this.showDragHandle,
    required this.onTap,
    required this.onFly,
    this.onOpenWebsite,
    this.onCopyStreamUrl,
    required this.onRename,
    required this.onRemove,
  });

  final RadioStation station;
  final int slotIndex;
  final bool isPlaying;
  final bool showDragHandle;
  final VoidCallback onTap;
  final VoidCallback onFly;
  final VoidCallback? onOpenWebsite;
  final VoidCallback? onCopyStreamUrl;
  final VoidCallback onRename;
  final VoidCallback onRemove;

  @override
  State<_FavoriteTile> createState() => _FavoriteTileState();
}

class _FavoriteTileState extends State<_FavoriteTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final st = widget.station;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Material(
          color: widget.isPlaying
              ? scheme.primary.withValues(alpha: 0.14)
              : (_hovered ? scheme.surfaceContainerHigh : Colors.transparent),
          borderRadius: BorderRadius.circular(radii.control),
          child: InkWell(
            borderRadius: BorderRadius.circular(radii.control),
            onTap: widget.onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 7, 4, 7),
              child: Row(
                children: [
                  if (widget.showDragHandle)
                    ReorderableDragStartListener(
                      index: widget.slotIndex,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Icon(
                          Icons.drag_indicator_rounded,
                          size: 16,
                          color: scheme.onSurfaceVariant.withValues(
                            alpha: _hovered ? 0.9 : 0.45,
                          ),
                        ),
                      ),
                    ),
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      StationBadge(
                        station: st,
                        size: 32,
                        active: widget.isPlaying,
                      ),
                      if (widget.slotIndex >= 0 && widget.slotIndex < 9)
                        Positioned(
                          right: -4,
                          bottom: -4,
                          child: Container(
                            width: 15,
                            height: 15,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: widget.isPlaying
                                  ? scheme.primary
                                  : scheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: scheme.outlineVariant,
                                width: 0.8,
                              ),
                            ),
                            child: Text(
                              '${widget.slotIndex + 1}',
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                                color: widget.isPlaying
                                    ? scheme.onPrimary
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          st.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: widget.isPlaying
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: widget.isPlaying
                                ? accentText(context)
                                : scheme.onSurface,
                          ),
                        ),
                        if (st.locationLabel.isNotEmpty)
                          Text(
                            st.locationLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: tr('Manage favorite'),
                    icon: Icon(
                      Icons.more_vert_rounded,
                      size: 16,
                      color: scheme.onSurfaceVariant,
                    ),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 28,
                      minHeight: 28,
                    ),
                    onSelected: (action) {
                      switch (action) {
                        case 'fly':
                          widget.onFly();
                        case 'website':
                          widget.onOpenWebsite?.call();
                        case 'copy_url':
                          widget.onCopyStreamUrl?.call();
                        case 'rename':
                          widget.onRename();
                        case 'remove':
                          widget.onRemove();
                      }
                    },
                    itemBuilder: (ctx) => [
                      if (st.hasValidGeo)
                        PopupMenuItem(
                          value: 'fly',
                          child: Row(
                            children: [
                              const Icon(Icons.public_rounded, size: 17),
                              const SizedBox(width: 8),
                              Text(tr('Show on globe')),
                            ],
                          ),
                        ),
                      if (widget.onOpenWebsite != null &&
                          isSafeStreamUrl(st.homepage))
                        PopupMenuItem(
                          value: 'website',
                          child: Row(
                            children: [
                              const Icon(Icons.open_in_new_rounded, size: 17),
                              const SizedBox(width: 8),
                              Text(tr('Open website')),
                            ],
                          ),
                        ),
                      if (widget.onCopyStreamUrl != null &&
                          isSafeStreamUrl(st.streamUrl))
                        PopupMenuItem(
                          value: 'copy_url',
                          child: Row(
                            children: [
                              const Icon(Icons.link_rounded, size: 17),
                              const SizedBox(width: 8),
                              Text(tr('Copy stream URL')),
                            ],
                          ),
                        ),
                      PopupMenuItem(
                        value: 'rename',
                        child: Row(
                          children: [
                            const Icon(Icons.edit_rounded, size: 17),
                            const SizedBox(width: 8),
                            Text(tr('Rename')),
                          ],
                        ),
                      ),
                      PopupMenuItem(
                        value: 'remove',
                        child: Row(
                          children: [
                            Icon(
                              Icons.delete_outline_rounded,
                              size: 17,
                              color: scheme.error,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              tr('Remove'),
                              style: TextStyle(color: scheme.error),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RecentTile extends StatelessWidget {
  const _RecentTile({
    required this.entry,
    required this.isPlaying,
    required this.isFavorite,
    required this.onTap,
    required this.onToggleFavorite,
    required this.onFly,
    this.onOpenWebsite,
    this.onCopyStreamUrl,
  });

  final HistoryEntry entry;
  final bool isPlaying;
  final bool isFavorite;
  final VoidCallback onTap;
  final VoidCallback onToggleFavorite;
  final VoidCallback onFly;
  final VoidCallback? onOpenWebsite;
  final VoidCallback? onCopyStreamUrl;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final st = entry.station;
    final subtitle = entry.lastTitle.isNotEmpty
        ? '♪ ${entry.lastTitle}'
        : st.locationLabel;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Material(
        color: isPlaying
            ? scheme.primary.withValues(alpha: 0.14)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(radii.control),
        child: InkWell(
          borderRadius: BorderRadius.circular(radii.control),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 7, 4, 7),
            child: Row(
              children: [
                StationBadge(station: st, size: 32, active: isPlaying),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        st.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: isPlaying
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: isPlaying
                              ? accentText(context)
                              : scheme.onSurface,
                        ),
                      ),
                      if (subtitle.isNotEmpty)
                        Tooltip(
                          message: entry.lastTitle.isNotEmpty
                              ? entry.lastTitle
                              : '',
                          child: Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: isFavorite
                      ? tr('Remove from favorites')
                      : tr('Add to favorites'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  onPressed: onToggleFavorite,
                  icon: Icon(
                    isFavorite
                        ? Icons.star_rounded
                        : Icons.star_outline_rounded,
                    color: isFavorite
                        ? scheme.primary
                        : scheme.onSurfaceVariant.withValues(alpha: 0.8),
                  ),
                ),
                if (st.hasValidGeo ||
                    (onOpenWebsite != null && isSafeStreamUrl(st.homepage)) ||
                    (onCopyStreamUrl != null && isSafeStreamUrl(st.streamUrl)))
                  PopupMenuButton<String>(
                    tooltip: tr('Station options'),
                    icon: Icon(
                      Icons.more_vert_rounded,
                      size: 16,
                      color: scheme.onSurfaceVariant,
                    ),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 28,
                      minHeight: 28,
                    ),
                    onSelected: (action) {
                      switch (action) {
                        case 'fly':
                          onFly();
                        case 'website':
                          onOpenWebsite?.call();
                        case 'copy_url':
                          onCopyStreamUrl?.call();
                      }
                    },
                    itemBuilder: (_) => [
                      if (st.hasValidGeo)
                        PopupMenuItem(
                          value: 'fly',
                          child: Row(
                            children: [
                              const Icon(Icons.public_rounded, size: 17),
                              const SizedBox(width: 8),
                              Text(tr('Show on map')),
                            ],
                          ),
                        ),
                      if (onOpenWebsite != null && isSafeStreamUrl(st.homepage))
                        PopupMenuItem(
                          value: 'website',
                          child: Row(
                            children: [
                              const Icon(Icons.open_in_new_rounded, size: 17),
                              const SizedBox(width: 8),
                              Text(tr('Open website')),
                            ],
                          ),
                        ),
                      if (onCopyStreamUrl != null &&
                          isSafeStreamUrl(st.streamUrl))
                        PopupMenuItem(
                          value: 'copy_url',
                          child: Row(
                            children: [
                              const Icon(Icons.link_rounded, size: 17),
                              const SizedBox(width: 8),
                              Text(tr('Copy stream URL')),
                            ],
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
