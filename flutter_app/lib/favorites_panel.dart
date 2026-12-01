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
    this.onCopySong,
    this.onLookupSong,
    this.onExportSongs,
    this.onAddCustom,
    this.onImportPlaylist,
    this.onExportM3u,
    this.onExportJson,
    this.onSyncEarthRadioMap,
    this.onPlayContribution,
    required this.onClose,
    required this.onRemoved,
    this.width = 288,
  });

  final RadioModel model;
  final void Function(RadioStation station) onPlayAndFly;
  final void Function(RadioStation station) onFlyOnly;
  final void Function(RadioStation station)? onOpenWebsite;
  final void Function(RadioStation station)? onCopyStreamUrl;
  final void Function(String title)? onCopySong;
  final void Function(String provider, String title)? onLookupSong;
  final VoidCallback? onExportSongs;
  final VoidCallback? onAddCustom;
  final VoidCallback? onImportPlaylist;
  final VoidCallback? onExportM3u;
  final VoidCallback? onExportJson;
  final VoidCallback? onSyncEarthRadioMap;
  final void Function(AudioContribution contribution)? onPlayContribution;
  final VoidCallback onClose;
  final void Function(int index, RadioStation station) onRemoved;
  final double width;

  @override
  State<FavoritesPanel> createState() => _FavoritesPanelState();
}

enum _RailTab { favorites, recent, songs, queue }

class _FavoritesPanelState extends State<FavoritesPanel> {
  late final TextEditingController _searchController = TextEditingController(
    text: widget.model.favoritesQuery,
  );
  _RailTab _tab = _RailTab.favorites;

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

  Future<void> _groupDialog(RadioStation station) async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _SetGroupDialog(
        station: station,
        existingGroups: widget.model.favoriteGroups,
      ),
    );
    if (result != null) {
      widget.model.setFavoriteGroup(station.uuid, result.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final favorites = widget.model.filteredFavorites;
    final total = widget.model.favorites.length;
    final groups = widget.model.favoriteGroups;
    final activeGroup = widget.model.favoritesGroup;
    final history = widget.model.history;
    final songs = widget.model.songLog;
    final queue = widget.model.topicQueue;
    final searching = widget.model.favoritesQuery.trim().isNotEmpty;
    final filtered = searching || activeGroup.isNotEmpty;
    final activeUuid = widget.model.playback.station?.uuid;
    final activeContributionId = widget.model.playback.isOnDemand
        ? widget.model.playback.contribution?.id
        : null;
    final isPlaying = widget.model.playback.isActive;

    Widget segTab(_RailTab tab, String label, {Key? key}) {
      final selected = _tab == tab;
      return Expanded(
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(radii.control - 1),
          onTap: () => setState(() => _tab = tab),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 5),
            decoration: BoxDecoration(
              color: selected ? scheme.primary : Colors.transparent,
              borderRadius: BorderRadius.circular(radii.control - 1),
            ),
            alignment: Alignment.center,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      );
    }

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
          // Header with Favorites | Recent | Songs | Queue segmented switch
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 6, 4),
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
                        segTab(
                          _RailTab.favorites,
                          tr('Favorites'),
                          key: const ValueKey('rail-tab-favorites'),
                        ),
                        segTab(
                          _RailTab.recent,
                          tr('Recent'),
                          key: const ValueKey('rail-tab-recent'),
                        ),
                        segTab(
                          _RailTab.songs,
                          tr('Songs'),
                          key: const ValueKey('rail-tab-songs'),
                        ),
                        segTab(
                          _RailTab.queue,
                          tr('Queue'),
                          key: const ValueKey('rail-tab-queue'),
                        ),
                      ],
                    ),
                  ),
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

          // Sub-header count + tab actions
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 8, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    switch (_tab) {
                      _RailTab.favorites => trf('{0} favorites', [total]),
                      _RailTab.recent => trf('{0} recent', [history.length]),
                      _RailTab.songs => trf('{0} songs', [songs.length]),
                      _RailTab.queue => trf('{0} in queue', [queue.length]),
                    },
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (_tab == _RailTab.favorites && widget.onAddCustom != null)
                  IconButton(
                    key: const ValueKey('add-custom-stream'),
                    tooltip: tr('Add custom stream'),
                    visualDensity: VisualDensity.compact,
                    iconSize: 17,
                    onPressed: widget.onAddCustom,
                    icon: const Icon(Icons.add_rounded),
                  ),
                if (_tab == _RailTab.favorites)
                  PopupMenuButton<String>(
                    tooltip: tr('Import / Export favorites'),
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
                    onSelected: (act) {
                      switch (act) {
                        case 'add':
                          widget.onAddCustom?.call();
                        case 'import':
                          widget.onImportPlaylist?.call();
                        case 'export_m3u':
                          widget.onExportM3u?.call();
                        case 'export_json':
                          widget.onExportJson?.call();
                        case 'sync':
                          widget.onSyncEarthRadioMap?.call();
                      }
                    },
                    itemBuilder: (_) => [
                      if (widget.onAddCustom != null)
                        PopupMenuItem(
                          value: 'add',
                          child: Text(tr('Add custom stream…')),
                        ),
                      if (widget.onImportPlaylist != null)
                        PopupMenuItem(
                          value: 'import',
                          child: Text(tr('Import playlist (M3U/PLS/JSON)…')),
                        ),
                      if (widget.onExportM3u != null)
                        PopupMenuItem(
                          value: 'export_m3u',
                          child: Text(tr('Export favorites (.m3u)')),
                        ),
                      if (widget.onExportJson != null)
                        PopupMenuItem(
                          value: 'export_json',
                          child: Text(tr('Export favorites (.json)')),
                        ),
                      if (widget.onSyncEarthRadioMap != null)
                        PopupMenuItem(
                          value: 'sync',
                          child: Text(tr('Import from Earth Radio Map')),
                        ),
                    ],
                  ),
                if (_tab == _RailTab.recent && history.isNotEmpty)
                  IconButton(
                    tooltip: tr('Clear listening history'),
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    onPressed: widget.model.clearHistory,
                    icon: const Icon(Icons.delete_sweep_outlined),
                  ),
                if (_tab == _RailTab.songs &&
                    songs.isNotEmpty &&
                    widget.onExportSongs != null)
                  IconButton(
                    tooltip: tr('Export song log as CSV'),
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    onPressed: widget.onExportSongs,
                    icon: const Icon(Icons.download_rounded),
                  ),
                if (_tab == _RailTab.songs && songs.isNotEmpty)
                  IconButton(
                    tooltip: tr('Clear song log'),
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    onPressed: widget.model.clearSongs,
                    icon: const Icon(Icons.delete_sweep_outlined),
                  ),
                if (_tab == _RailTab.queue && queue.isNotEmpty)
                  IconButton(
                    key: const ValueKey('clear-queue-button'),
                    tooltip: tr('Clear queue'),
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    onPressed: widget.model.clearTopicQueue,
                    icon: const Icon(Icons.delete_sweep_outlined),
                  ),
              ],
            ),
          ),

          // Mood Collections / Group filter chips
          if (_tab == _RailTab.favorites && groups.isNotEmpty)
            SizedBox(
              height: 32,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 4),
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: ChoiceChip(
                      selected: activeGroup.isEmpty,
                      showCheckmark: false,
                      label: Text(tr('All')),
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => widget.model.setFavoritesGroup(''),
                    ),
                  ),
                  for (final g in groups)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: ChoiceChip(
                        selected: activeGroup == g,
                        showCheckmark: false,
                        label: Text(g),
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => widget.model.setFavoritesGroup(g),
                      ),
                    ),
                ],
              ),
            ),

          // Dedicated favorites search box
          if (_tab == _RailTab.favorites && total > 0)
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

          // Favorites / Recent / Songs / Queue list
          Expanded(
            child: _tab == _RailTab.queue
                ? (queue.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Text(
                              tr(
                                'Saved topic episodes will appear here and play automatically in order.',
                              ),
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          itemCount: queue.length,
                          itemBuilder: (ctx, i) {
                            final item = queue[i];
                            return _QueueTile(
                              item: item,
                              isPlaying:
                                  isPlaying && activeContributionId == item.id,
                              onTap: () {
                                if (widget.onPlayContribution != null) {
                                  widget.onPlayContribution!(item);
                                } else {
                                  widget.model.playContribution(item);
                                }
                              },
                              onRemove: () =>
                                  widget.model.removeFromTopicQueue(item.id),
                            );
                          },
                        ))
                : _tab == _RailTab.songs
                ? (songs.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Text(
                              tr(
                                'Song titles heard on live radio will be logged here.',
                              ),
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          itemCount: songs.length,
                          itemBuilder: (ctx, i) => _SongTile(
                            entry: songs[i],
                            onCopy: widget.onCopySong != null
                                ? () => widget.onCopySong!(songs[i].title)
                                : null,
                            onLookup: widget.onLookupSong != null
                                ? (prov) =>
                                      widget.onLookupSong!(prov, songs[i].title)
                                : null,
                          ),
                        ))
                : _tab == _RailTab.recent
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
                : filtered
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
                      onSetGroup: () => _groupDialog(favorites[i]),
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
                      onSetGroup: () => _groupDialog(favorites[i]),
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

          if (_tab == _RailTab.favorites && total > 0 && !filtered)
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
    this.onSetGroup,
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
  final VoidCallback? onSetGroup;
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
                        if ((st.group != null && st.group!.isNotEmpty) ||
                            st.locationLabel.isNotEmpty)
                          Text(
                            [
                              if (st.group != null && st.group!.isNotEmpty)
                                st.group!,
                              if (st.locationLabel.isNotEmpty) st.locationLabel,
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
                        case 'group':
                          widget.onSetGroup?.call();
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
                      if (widget.onSetGroup != null)
                        PopupMenuItem(
                          value: 'group',
                          child: Row(
                            children: [
                              const Icon(Icons.folder_outlined, size: 17),
                              const SizedBox(width: 8),
                              Text(tr('Set group')),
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

class _SetGroupDialog extends StatefulWidget {
  const _SetGroupDialog({required this.station, required this.existingGroups});
  final RadioStation station;
  final List<String> existingGroups;

  @override
  State<_SetGroupDialog> createState() => _SetGroupDialogState();
}

class _SetGroupDialogState extends State<_SetGroupDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.station.group ?? '',
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(tr('Set group')),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              maxLength: 48,
              decoration: InputDecoration(
                hintText: tr('Group (e.g. Focus)…'),
                counterText: '',
              ),
              onSubmitted: (v) => Navigator.pop(context, v),
            ),
            if (widget.existingGroups.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final g in widget.existingGroups)
                    ActionChip(
                      label: Text(g),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.pop(context, g),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (widget.station.group != null && widget.station.group!.isNotEmpty)
          TextButton(
            onPressed: () => Navigator.pop(context, ''),
            child: Text(tr('Clear')),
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

class _SongTile extends StatelessWidget {
  const _SongTile({required this.entry, this.onCopy, this.onLookup});

  final SongLogEntry entry;
  final VoidCallback? onCopy;
  final void Function(String provider)? onLookup;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    var ts = '';
    if (entry.heardAtMs > 0) {
      final dt = DateTime.fromMillisecondsSinceEpoch(entry.heardAtMs);
      ts =
          '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    }
    final sub = [
      if (ts.isNotEmpty) ts,
      if (entry.stationName.isNotEmpty) entry.stationName,
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(radii.control),
        child: InkWell(
          borderRadius: BorderRadius.circular(radii.control),
          onTap: onCopy,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
            child: Row(
              children: [
                Icon(
                  Icons.music_note_rounded,
                  size: 16,
                  color: scheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Tooltip(
                        message: '${entry.title}\n${tr('Click to copy')}',
                        child: Text(
                          entry.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (sub.isNotEmpty)
                        Text(
                          sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                if (onLookup != null)
                  PopupMenuButton<String>(
                    tooltip: tr('Find song'),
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
                    onSelected: (act) {
                      if (act == 'copy') {
                        onCopy?.call();
                      } else {
                        onLookup!(act);
                      }
                    },
                    itemBuilder: (_) => [
                      if (onCopy != null)
                        PopupMenuItem(
                          value: 'copy',
                          child: Text(tr('Copy song title')),
                        ),
                      PopupMenuItem(
                        value: 'musicbrainz',
                        child: Text(tr('Search MusicBrainz')),
                      ),
                      PopupMenuItem(
                        value: 'youtube_music',
                        child: Text(tr('Search YouTube Music')),
                      ),
                      PopupMenuItem(
                        value: 'spotify',
                        child: Text(tr('Search Spotify')),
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


class _QueueTile extends StatelessWidget {
  const _QueueTile({
    required this.item,
    required this.isPlaying,
    required this.onTap,
    required this.onRemove,
  });

  final AudioContribution item;
  final bool isPlaying;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final subParts = <String>[
      if (item.broadcaster.isNotEmpty) item.broadcaster,
      if (item.showTitle.isNotEmpty) item.showTitle,
      if (item.durationSec > 0) item.formattedDuration,
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Material(
        color: isPlaying
            ? scheme.primary.withValues(alpha: 0.14)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(radii.control),
        child: InkWell(
          key: ValueKey('queue-item-${item.id}'),
          borderRadius: BorderRadius.circular(radii.control),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 7, 4, 7),
            child: Row(
              children: [
                Icon(
                  isPlaying
                      ? Icons.graphic_eq_rounded
                      : Icons.play_circle_outline_rounded,
                  size: 20,
                  color: isPlaying ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: isPlaying
                              ? FontWeight.w700
                              : FontWeight.w600,
                          color: isPlaying
                              ? accentText(context)
                              : scheme.onSurface,
                        ),
                      ),
                      if (subParts.isNotEmpty)
                        Text(
                          subParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  key: ValueKey('queue-remove-${item.id}'),
                  tooltip: tr('Remove'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  onPressed: onRemove,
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
  }
}
