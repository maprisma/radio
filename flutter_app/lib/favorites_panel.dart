import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'playlists_panel.dart';
import 'radio_model.dart';
import 'schedule_editor.dart';
import 'scroll_row.dart';
import 'station_badge.dart';
import 'station_menu.dart';
import 'theme.dart';

/// Collapsible left-hand Favorites panel: searchable, drag-to-reorder, rename, remove with Undo,
/// quick-play slots 1-9, and click-to-fly on the 3D globe.
class FavoritesPanel extends StatefulWidget {
  const FavoritesPanel({
    super.key,
    required this.model,
    required this.onPlayAndFly,
    required this.onFlyOnly,
    required this.menu,
    this.onCopySong,
    this.onLookupSong,
    this.onExportSongs,
    this.onAddCustom,
    this.onImportPlaylist,
    this.onExportM3u,
    this.onExportJson,
    this.onSyncEarthRadioMap,
    this.onPlayContribution,
    this.onClearQueueWithUndo,
    this.onAskAiPlaylists,
    this.onClose,
    required this.onRemoved,
    this.width = 288,
    this.showHint = true,
    this.showQueueTab = true,
    this.showContinueTab = false,
    this.searchFocusNode,
    this.searchTrigger = 0,
  });

  final RadioModel model;
  final void Function(RadioStation station) onPlayAndFly;
  final void Function(RadioStation station) onFlyOnly;
  final StationMenuActions menu;
  final void Function(String title)? onCopySong;
  final void Function(String provider, String title)? onLookupSong;
  final VoidCallback? onExportSongs;
  final VoidCallback? onAddCustom;
  final VoidCallback? onImportPlaylist;
  final VoidCallback? onExportM3u;
  final VoidCallback? onExportJson;
  final VoidCallback? onSyncEarthRadioMap;
  final void Function(AudioContribution contribution)? onPlayContribution;
  final VoidCallback? onClearQueueWithUndo;
  final VoidCallback? onAskAiPlaylists;
  final VoidCallback? onClose;
  final void Function(int index, RadioStation station) onRemoved;
  final double? width;

  /// The "Drag to reorder" line; off in short windows.
  final bool showHint;
  final bool showQueueTab;
  final bool showContinueTab;
  final FocusNode? searchFocusNode;
  final int searchTrigger;

  @override
  State<FavoritesPanel> createState() => _FavoritesPanelState();
}

enum _RailTab { favorites, continueListening, playlists, recent, songs, queue }

/// Rename dialog for a favorite (station menu "Rename…" in any list).
Future<void> showRenameFavoriteDialog(
  BuildContext context,
  RadioModel model,
  RadioStation station,
) async {
  final result = await showDialog<String>(
    context: context,
    builder: (_) => _RenameFavoriteDialog(station: station),
  );
  if (result != null) {
    final trimmed = result.trim();
    model.renameFavorite(
      station.uuid,
      trimmed == station.name ? null : trimmed,
    );
  }
}

/// Group dialog for a favorite (station menu "Set group…" in any list).
Future<void> showSetGroupDialog(
  BuildContext context,
  RadioModel model,
  RadioStation station,
) async {
  final result = await showDialog<String>(
    context: context,
    builder: (_) => _SetGroupDialog(
      station: station,
      existingGroups: model.favoriteGroups,
    ),
  );
  if (result != null) {
    model.setFavoriteGroup(station.uuid, result.trim());
  }
}

class _FavoritesPanelState extends State<FavoritesPanel> {
  late final TextEditingController _searchController = TextEditingController(
    text: widget.model.favoritesQuery,
  );
  _RailTab _tab = _RailTab.favorites;

  @override
  void didUpdateWidget(covariant FavoritesPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.searchTrigger != oldWidget.searchTrigger) {
      if (_tab != _RailTab.favorites) {
        setState(() => _tab = _RailTab.favorites);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.searchFocusNode?.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final favorites = widget.model.filteredFavorites;
    final groups = widget.model.favoriteGroups;
    final activeGroup = widget.model.favoritesGroup;
    final favPodcasts = activeGroup.isEmpty
        ? widget.model.filteredFavoritePodcasts
        : const <PodcastShow>[];
    final favStreaming = activeGroup.isEmpty
        ? widget.model.filteredStreamingFavorites
        : const <StreamingItem>[];
    final total =
        widget.model.favorites.length +
        widget.model.favoritePodcasts.length +
        widget.model.streamingFavorites.length;
    final history = widget.model.history;
    final songs = widget.model.songLog;
    final queue = widget.model.topicQueue;
    final resumable = widget.model.resumableEpisodes;
    if (_tab == _RailTab.queue && !widget.showQueueTab) {
      _tab = _RailTab.favorites;
    }
    if (_tab == _RailTab.continueListening && !widget.showContinueTab) {
      _tab = _RailTab.favorites;
    }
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
                        if (widget.showContinueTab)
                          segTab(
                            _RailTab.continueListening,
                            resumable.isEmpty
                                ? tr('Continue')
                                : '${tr('Continue')} (${resumable.length})',
                            key: const ValueKey('library-tab-continue'),
                          ),
                        segTab(
                          _RailTab.playlists,
                          tr('Playlists'),
                          key: const ValueKey('rail-tab-playlists'),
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
                        if (widget.showQueueTab)
                          segTab(
                            _RailTab.queue,
                            tr('Queue'),
                            key: const ValueKey('rail-tab-queue'),
                          ),
                      ],
                    ),
                  ),
                ),
                if (widget.onClose != null)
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
                      _RailTab.continueListening => trf('{0} unfinished', [
                        resumable.length,
                      ]),
                      _RailTab.playlists => trf('{0} playlists', [
                        widget.model.audioPlaylists.length,
                      ]),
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
                    onPressed: () {
                      if (widget.onClearQueueWithUndo != null) {
                        widget.onClearQueueWithUndo!();
                      } else {
                        widget.model.clearTopicQueue();
                      }
                    },
                    icon: const Icon(Icons.delete_sweep_outlined),
                  ),
              ],
            ),
          ),

          // Mood Collections / Group filter chips
          if (_tab == _RailTab.favorites && groups.isNotEmpty)
            ScrollRow(
              keyPrefix: 'favorites-groups',
              height: 32,
              fadeColor: scheme.surfaceContainerLow,
              builder: (context, controller) => ListView(
                controller: controller,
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
                focusNode: widget.searchFocusNode,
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

          // Favorites / Continue / Recent / Songs / Queue list
          Expanded(
            child: _tab == _RailTab.playlists
                ? PlaylistsPanel(
                    model: widget.model,
                    onAskAiPlaylists: widget.onAskAiPlaylists,
                  )
                : _tab == _RailTab.continueListening
                ? (resumable.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Text(
                              tr(
                                'Unfinished podcast, topic, and YouTube episodes will appear here so you can resume right where you left off.',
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
                          itemCount: resumable.length,
                          itemBuilder: (ctx, i) {
                            final prog = resumable[i];
                            final item = prog.toContribution()!;
                            return _ContinueTile(
                              item: item,
                              progress: prog,
                              isPlaying:
                                  isPlaying && activeContributionId == item.id,
                              onTap: () {
                                if (widget.onPlayContribution != null) {
                                  widget.onPlayContribution!(item);
                                } else {
                                  widget.model.playContribution(item);
                                }
                              },
                            );
                          },
                        ))
                : _tab == _RailTab.queue
                ? (queue.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Text(
                              tr(
                                'Queue episodes from Topics, Podcasts, YouTube, or Knowledge Pools. They play automatically in order.',
                              ),
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                      : ReorderableListView.builder(
                          buildDefaultDragHandles: false,
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          itemCount: queue.length,
                          onReorderItem: (from, to) => widget.model
                              .reorderTopicQueue(
                                from,
                                to > from ? to + 1 : to,
                              ),
                          itemBuilder: (ctx, i) {
                            final item = queue[i];
                            return KeyedSubtree(
                              key: ValueKey('fav-queue-row-${item.id}'),
                              child: _QueueTile(
                                item: item,
                                dragIndex: i,
                                isPlaying:
                                    isPlaying &&
                                    activeContributionId == item.id,
                                onTap: () {
                                  if (widget.onPlayContribution != null) {
                                    widget.onPlayContribution!(item);
                                  } else {
                                    widget.model.playContribution(item);
                                  }
                                },
                                onRemove: () =>
                                    widget.model.removeFromTopicQueue(item.id),
                              ),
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
                              menu: widget.menu,
                            );
                          },
                        ))
                : total == 0
                ? _EmptyFavorites(scheme: scheme, theme: theme)
                : (favorites.isEmpty && favPodcasts.isEmpty && favStreaming.isEmpty)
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
                : Column(
                    children: [
                      if (favorites.isNotEmpty)
                        Expanded(
                          child: filtered
                              ? ListView.builder(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 6,
                                  ),
                                  itemCount: favorites.length,
                                  itemBuilder: (ctx, i) => _FavoriteTile(
                                    key: ValueKey(
                                      'fav-search-${favorites[i].uuid}',
                                    ),
                                    station: favorites[i],
                                    slotIndex: widget.model.favorites
                                        .indexWhere(
                                          (s) => s.uuid == favorites[i].uuid,
                                        ),
                                    isPlaying:
                                        isPlaying &&
                                        activeUuid == favorites[i].uuid,
                                    showDragHandle: false,
                                    onTap: () =>
                                        widget.onPlayAndFly(favorites[i]),
                                    menu: widget.menu,
                                  ),
                                )
                              : ReorderableListView.builder(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 6,
                                  ),
                                  buildDefaultDragHandles: false,
                                  itemCount: favorites.length,
                                  onReorderItem: (from, to) =>
                                      widget.model.reorderFavorites(
                                        from,
                                        to > from ? to + 1 : to,
                                      ),
                                  itemBuilder: (ctx, i) => _FavoriteTile(
                                    key: ValueKey('fav-${favorites[i].uuid}'),
                                    station: favorites[i],
                                    slotIndex: i,
                                    isPlaying:
                                        isPlaying &&
                                        activeUuid == favorites[i].uuid,
                                    showDragHandle: true,
                                    onTap: () =>
                                        widget.onPlayAndFly(favorites[i]),
                                    menu: widget.menu,
                                  ),
                                ),
                        ),
                      if (favPodcasts.isNotEmpty) ...[
                        if (favorites.isNotEmpty)
                          Divider(height: 1, color: scheme.outlineVariant),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                          child: Row(
                            children: [
                              Icon(
                                Icons.podcasts_rounded,
                                size: 14,
                                color: scheme.primary,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                tr('Podcasts'),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          flex: favorites.isEmpty ? 1 : 0,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: favorites.isEmpty ? 10000 : 180,
                            ),
                            child: ListView.builder(
                              shrinkWrap: favorites.isNotEmpty,
                              padding: const EdgeInsets.only(bottom: 6),
                              itemCount: favPodcasts.length,
                              itemBuilder: (ctx, i) {
                                final show = favPodcasts[i];
                                return ListTile(
                                  key: ValueKey('fav-podcast-${show.id}'),
                                  dense: true,
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 1,
                                  ),
                                  leading: CircleAvatar(
                                    radius: 14,
                                    backgroundColor:
                                        scheme.surfaceContainerHighest,
                                    child: Icon(
                                      Icons.podcasts_rounded,
                                      size: 16,
                                      color: scheme.primary,
                                    ),
                                  ),
                                  title: Text(
                                    show.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  subtitle: show.author.isNotEmpty
                                      ? Text(
                                          show.author,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: scheme.onSurfaceVariant,
                                              ),
                                        )
                                      : null,
                                  trailing: IconButton(
                                    tooltip: tr('Remove from favorites'),
                                    visualDensity: VisualDensity.compact,
                                    icon: Icon(
                                      Icons.star_rounded,
                                      size: 17,
                                      color: scheme.primary,
                                    ),
                                    onPressed: () {
                                      final removed = widget.model
                                          .removeFavoritePodcast(show.id);
                                      if (removed != null) {
                                        final messenger =
                                            ScaffoldMessenger.maybeOf(context);
                                        messenger
                                          ?..hideCurrentSnackBar()
                                          ..showSnackBar(
                                            SnackBar(
                                              duration: const Duration(
                                                seconds: 5,
                                              ),
                                              content: Text(
                                                trf('Removed {0}', [
                                                  removed.$2.title,
                                                ]),
                                              ),
                                              action: SnackBarAction(
                                                label: tr('Undo'),
                                                onPressed: () => widget.model
                                                    .restoreFavoritePodcast(
                                                      removed.$1,
                                                      removed.$2,
                                                    ),
                                              ),
                                            ),
                                          );
                                      }
                                    },
                                  ),
                                  onTap: () => widget.model
                                      .playFavoritePodcast(show),
                                );
                              },
                            ),
                          ),
                        ),
                      ],
                      if (favStreaming.isNotEmpty) ...[
                        if (favorites.isNotEmpty || favPodcasts.isNotEmpty)
                          Divider(height: 1, color: scheme.outlineVariant),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                          child: Row(
                            children: [
                              Icon(
                                Icons.music_note_rounded,
                                size: 14,
                                color: scheme.primary,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                tr('Music'),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          flex: (favorites.isEmpty && favPodcasts.isEmpty) ? 1 : 0,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight:
                                  (favorites.isEmpty && favPodcasts.isEmpty)
                                      ? 10000
                                      : 180,
                            ),
                            child: ListView.builder(
                              shrinkWrap:
                                  favorites.isNotEmpty || favPodcasts.isNotEmpty,
                              padding: const EdgeInsets.only(bottom: 6),
                              itemCount: favStreaming.length,
                              itemBuilder: (ctx, i) {
                                final item = favStreaming[i];
                                return ListTile(
                                  key: ValueKey('fav-stream-${item.id}'),
                                  dense: true,
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  leading: Icon(switch (item.provider) {
                                    StreamingProvider.spotify =>
                                      Icons.graphic_eq_rounded,
                                    StreamingProvider.appleMusic =>
                                      Icons.album_rounded,
                                    StreamingProvider.amazonMusic =>
                                      Icons.music_video_rounded,
                                    StreamingProvider.mpris =>
                                      Icons.music_note_rounded,
                                  }, size: 18),
                                  title: Text(
                                    item.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(
                                    item.subtitle.isNotEmpty
                                        ? '${item.provider.label} · ${item.subtitle}'
                                        : item.provider.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        icon: const Icon(
                                          Icons.schedule_rounded,
                                          size: 16,
                                        ),
                                        tooltip: tr('Schedule a start'),
                                        onPressed: () => unawaited(
                                          showScheduleEditor(
                                            ctx,
                                            widget.model,
                                            streamingItem: item,
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        icon: const Icon(
                                          Icons.close_rounded,
                                          size: 16,
                                        ),
                                        tooltip: tr('Remove from favorites'),
                                        onPressed: () {
                                          final ok = widget.model
                                              .removeStreamingFavorite(item.id);
                                          if (!ok) {
                                            ScaffoldMessenger.maybeOf(context)
                                              ?..hideCurrentSnackBar()
                                              ..showSnackBar(
                                                SnackBar(
                                                  content: Text(
                                                    widget.model.services
                                                            .streamingFavorites
                                                            .lastError ??
                                                        tr(
                                                          'Could not save the setting.',
                                                        ),
                                                  ),
                                                ),
                                              );
                                            return;
                                          }
                                          ScaffoldMessenger.maybeOf(context)
                                            ?..hideCurrentSnackBar()
                                            ..showSnackBar(
                                              SnackBar(
                                                content: Text(
                                                  trf(
                                                    'Removed {0} from favorites',
                                                    [item.title],
                                                  ),
                                                ),
                                                action: SnackBarAction(
                                                  label: tr('Undo'),
                                                  onPressed: () => widget.model
                                                      .addStreamingFavorite(
                                                        item,
                                                      ),
                                                ),
                                              ),
                                            );
                                        },
                                      ),
                                    ],
                                  ),
                                  onTap: () => unawaited(
                                    widget.model.playStreamingItem(item),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
          ),

          if (_tab == _RailTab.favorites &&
              total > 0 &&
              !filtered &&
              widget.showHint)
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
    required this.menu,
  });

  final RadioStation station;
  final int slotIndex;
  final bool isPlaying;
  final bool showDragHandle;
  final VoidCallback onTap;
  final StationMenuActions menu;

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
            onSecondaryTapUp: (d) => showStationContextMenu(
              context,
              d.globalPosition,
              st,
              widget.menu,
            ),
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
                  StationMenuButton(station: st, actions: widget.menu),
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
    required this.menu,
  });

  final HistoryEntry entry;
  final bool isPlaying;
  final bool isFavorite;
  final VoidCallback onTap;
  final VoidCallback onToggleFavorite;
  final StationMenuActions menu;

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
          onSecondaryTapUp: (d) =>
              showStationContextMenu(context, d.globalPosition, st, menu),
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
                StationMenuButton(station: st, actions: menu),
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


class _ContinueTile extends StatelessWidget {
  const _ContinueTile({
    required this.item,
    required this.progress,
    required this.isPlaying,
    required this.onTap,
  });

  final AudioContribution item;
  final PodcastProgress progress;
  final bool isPlaying;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final subParts = <String>[
      if (item.broadcaster.isNotEmpty) item.broadcaster,
      if (item.showTitle.isNotEmpty) item.showTitle,
    ];
    final resumeLabel = formatDurationSeconds(progress.positionSec.round());
    final durLabel = progress.durationSec > 0
        ? formatDurationSeconds(progress.durationSec.round())
        : '';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      child: Material(
        color: isPlaying
            ? scheme.primary.withValues(alpha: 0.14)
            : scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(radii.control),
        child: InkWell(
          key: ValueKey('continue-item-${item.id}'),
          borderRadius: BorderRadius.circular(radii.control),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(
                      isPlaying
                          ? Icons.graphic_eq_rounded
                          : Icons.play_circle_filled_rounded,
                      size: 22,
                      color: scheme.primary,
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
                              fontWeight: FontWeight.w600,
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
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        trf('Resume · {0}', [resumeLabel]),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onPrimaryContainer,
                          fontWeight: FontWeight.w600,
                          fontSize: 10.5,
                        ),
                      ),
                    ),
                  ],
                ),
                if (progress.fraction > 0) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            value: progress.fraction,
                            minHeight: 3,
                          ),
                        ),
                      ),
                      if (durLabel.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          '$resumeLabel / $durLabel',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 10,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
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
    this.dragIndex,
  });

  final AudioContribution item;
  final bool isPlaying;
  final VoidCallback onTap;
  final VoidCallback onRemove;
  final int? dragIndex;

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
            padding: const EdgeInsets.fromLTRB(4, 7, 4, 7),
            child: Row(
              children: [
                if (dragIndex != null)
                  ReorderableDragStartListener(
                    index: dragIndex!,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 3,
                        vertical: 4,
                      ),
                      child: Icon(
                        Icons.drag_indicator_rounded,
                        size: 15,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
                      ),
                    ),
                  )
                else
                  const SizedBox(width: 4),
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
