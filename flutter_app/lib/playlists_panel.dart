import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'radio_model.dart';
import 'theme.dart';

String _fmtDuration(int? sec) {
  if (sec == null || sec <= 0) return '';
  final h = sec ~/ 3600;
  final m = (sec % 3600) ~/ 60;
  final s = sec % 60;
  if (h > 0) return '${h}h ${m}m';
  if (m > 0) return '${m}m';
  return '${s}s';
}

String _fmtPos(double sec) {
  final total = sec.round().clamp(0, 864000);
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  final mm = m.toString().padLeft(2, '0');
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
}

String _streamingKindLabel(StreamingItemKind kind) => switch (kind) {
  StreamingItemKind.track => tr('Track'),
  StreamingItemKind.playlist => tr('Playlist'),
  StreamingItemKind.album => tr('Album'),
  StreamingItemKind.show => tr('Show'),
  StreamingItemKind.episode => tr('Episode'),
  StreamingItemKind.url => tr('Link'),
};

/// Shows a dialog letting the user add a podcast episode or streaming item
/// to an existing playlist or create a new playlist and add it immediately.
Future<void> showAddToPlaylistDialog(
  BuildContext context,
  RadioModel model, {
  AudioContribution? contribution,
  StreamingItem? streamingItem,
}) async {
  if (contribution == null && streamingItem == null) return;
  final dedupeKey = contribution != null
      ? 'podcast:${podcastProgressKey(contribution)}'
      : 'streaming:${streamingItem!.provider.wire}:${streamingItem.kind.wire}:${streamingItem.id}';
  final itemTitle = contribution?.title ?? streamingItem!.title;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final ctrl = TextEditingController();

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) {
        final playlists = model.audioPlaylists;
        void addTo(AudioPlaylist pl) {
          final ok = contribution != null
              ? model.addPodcastEpisodeToPlaylist(pl.id, contribution)
              : model.addStreamingItemToPlaylist(pl.id, streamingItem!);
          Navigator.of(ctx).pop();
          messenger?.showSnackBar(
            SnackBar(
              content: Text(
                ok
                    ? trf('Added to "{0}"', [pl.name])
                    : trf('Already in "{0}"', [pl.name]),
              ),
              duration: const Duration(seconds: 2),
            ),
          );
        }

        void createAndAdd() {
          final name = ctrl.text.trim();
          if (name.isEmpty) return;
          final created = model.createAudioPlaylist(name);
          if (created == null) return;
          addTo(created);
        }

        return AlertDialog(
          key: const ValueKey('add-to-playlist-dialog'),
          title: Text(tr('Add to playlist')),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400, maxHeight: 380),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  itemTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                    color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('new-playlist-name-input'),
                        controller: ctrl,
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: tr('New playlist name'),
                        ),
                        onSubmitted: (_) => createAndAdd(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('create-and-add-playlist-btn'),
                      onPressed: createAndAdd,
                      child: Text(tr('Create')),
                    ),
                  ],
                ),
                if (playlists.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Divider(height: 1),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: playlists.length,
                      itemBuilder: (_, i) {
                        final pl = playlists[i];
                        final exists = pl.items.any(
                          (e) => e.dedupeKey == dedupeKey,
                        );
                        return ListTile(
                          key: ValueKey('add-to-pl-${pl.id}'),
                          dense: true,
                          leading: Icon(
                            exists
                                ? Icons.check_circle_rounded
                                : Icons.playlist_add_rounded,
                            size: 20,
                            color: exists
                                ? Theme.of(ctx).colorScheme.primary
                                : null,
                          ),
                          title: Text(
                            pl.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(trf('{0} items', [pl.items.length])),
                          onTap: () => addTo(pl),
                        );
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(tr('Cancel')),
            ),
          ],
        );
      },
    ),
  );
  ctrl.dispose();
}

Future<String?> _promptPlaylistName(
  BuildContext context, {
  required String title,
  String initial = '',
  required String confirmLabel,
}) async {
  final ctrl = TextEditingController(text: initial);
  final result = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        key: const ValueKey('playlist-name-dialog-input'),
        controller: ctrl,
        autofocus: true,
        decoration: InputDecoration(labelText: tr('Playlist name')),
        onSubmitted: (_) => Navigator.of(ctx).pop(ctrl.text.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(tr('Cancel')),
        ),
        FilledButton(
          key: const ValueKey('playlist-name-dialog-confirm'),
          onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  ctrl.dispose();
  if (result == null || result.isEmpty) return null;
  return result;
}

/// Manages named mixed playlists (Podcast episodes + Spotify/Apple/Amazon items).
class PlaylistsPanel extends StatefulWidget {
  const PlaylistsPanel({
    super.key,
    required this.model,
    this.onAskAiPlaylists,
  });

  final RadioModel model;
  final VoidCallback? onAskAiPlaylists;

  @override
  State<PlaylistsPanel> createState() => _PlaylistsPanelState();
}

class _PlaylistsPanelState extends State<PlaylistsPanel> {
  String? _selectedPlaylistId;

  Future<void> _createPlaylist() async {
    final name = await _promptPlaylistName(
      context,
      title: tr('New playlist'),
      confirmLabel: tr('Create'),
    );
    if (name == null || !mounted) return;
    final created = widget.model.createAudioPlaylist(name);
    if (created != null) {
      setState(() => _selectedPlaylistId = created.id);
    }
  }

  Future<void> _renamePlaylist(AudioPlaylist pl) async {
    final name = await _promptPlaylistName(
      context,
      title: tr('Rename playlist'),
      initial: pl.name,
      confirmLabel: tr('Save'),
    );
    if (name == null || !mounted) return;
    widget.model.renameAudioPlaylist(pl.id, name);
  }

  void _deletePlaylist(AudioPlaylist pl) {
    final removed = widget.model.deleteAudioPlaylist(pl.id);
    if (removed == null) return;
    if (_selectedPlaylistId == pl.id) {
      setState(() => _selectedPlaylistId = null);
    }
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(trf('Deleted "{0}"', [pl.name])),
        action: SnackBarAction(
          label: tr('Undo'),
          onPressed: () => widget.model.restoreAudioPlaylist(
            removed.playlist,
            index: removed.index,
          ),
        ),
      ),
    );
  }

  void _removeEntry(AudioPlaylist pl, AudioPlaylistEntry entry) {
    final removed = widget.model.removePlaylistEntry(pl.id, entry.id);
    if (removed == null) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(trf('Removed "{0}"', [entry.title])),
        action: SnackBarAction(
          label: tr('Undo'),
          onPressed: () => widget.model.insertPlaylistEntry(
            pl.id,
            removed.index,
            removed.entry,
          ),
        ),
      ),
    );
  }

  Future<void> _sendToSpotifyQueue(AudioPlaylist pl) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final res = await widget.model.sendPlaylistToSpotifyQueue(pl.id);
    if (!mounted) return;
    final msg = res.total == 0
        ? tr('No Spotify tracks or episodes in this playlist.')
        : res.failed
            ? trf('Queued {0} of {1} items on Spotify.', [res.queued, res.total])
            : trf('Queued {0} items on Spotify.', [res.queued]);
    messenger?.showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final playlists = model.audioPlaylists;
    final selected = _selectedPlaylistId == null
        ? null
        : playlists.where((p) => p.id == _selectedPlaylistId).firstOrNull;

    if (selected != null) {
      return _buildDetail(context, selected);
    }

    return Column(
      key: const ValueKey('playlists-panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 8, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  trf('{0} playlists', [playlists.length]),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (widget.onAskAiPlaylists != null)
                IconButton(
                  key: const ValueKey('playlist-ask-ai-btn'),
                  tooltip: tr('Ask AI'),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.auto_awesome_rounded, size: 17),
                  onPressed: widget.onAskAiPlaylists,
                ),
              TextButton.icon(
                key: const ValueKey('playlist-create-btn'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => unawaited(_createPlaylist()),
                icon: const Icon(Icons.add_rounded, size: 16),
                label: Text(tr('New')),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: playlists.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.queue_music_rounded,
                          size: 36,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          tr(
                            'Create a playlist to mix podcast episodes with Spotify, Apple Music, and Amazon Music.',
                          ),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          key: const ValueKey('playlist-empty-create-btn'),
                          onPressed: () => unawaited(_createPlaylist()),
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: Text(tr('New playlist')),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.separated(
                  itemCount: playlists.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (ctx, i) {
                    final pl = playlists[i];
                    final isActive = model.activePlaylistId == pl.id;
                    return ListTile(
                      key: ValueKey('playlist-row-${pl.id}'),
                      dense: true,
                      selected: isActive,
                      leading: Icon(
                        isActive
                            ? Icons.playlist_play_rounded
                            : Icons.queue_music_rounded,
                        size: 20,
                        color: isActive ? scheme.primary : null,
                      ),
                      title: Text(
                        pl.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(trf('{0} items', [pl.items.length])),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            key: ValueKey('playlist-play-${pl.id}'),
                            tooltip: tr('Play'),
                            icon: const Icon(Icons.play_arrow_rounded, size: 20),
                            onPressed: pl.items.isEmpty
                                ? null
                                : () => unawaited(model.playPlaylist(pl.id)),
                          ),
                          PopupMenuButton<String>(
                            tooltip: tr('More actions'),
                            icon: const Icon(Icons.more_vert_rounded, size: 18),
                            onSelected: (act) {
                              if (act == 'rename') {
                                unawaited(_renamePlaylist(pl));
                              } else if (act == 'delete') {
                                _deletePlaylist(pl);
                              }
                            },
                            itemBuilder: (_) => [
                              PopupMenuItem(
                                value: 'rename',
                                child: Text(tr('Rename')),
                              ),
                              PopupMenuItem(
                                value: 'delete',
                                child: Text(tr('Delete')),
                              ),
                            ],
                          ),
                        ],
                      ),
                      onTap: () => setState(() => _selectedPlaylistId = pl.id),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildDetail(BuildContext context, AudioPlaylist pl) {
    final model = widget.model;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final hasSpotifyQueueable = model.isSpotifyConnected &&
        pl.items.any(
          (e) =>
              e.kind == AudioPlaylistEntryKind.streaming &&
              e.streaming?.provider == StreamingProvider.spotify &&
              (e.streaming!.uri.startsWith('spotify:track:') ||
                  e.streaming!.uri.startsWith('spotify:episode:')),
        );
    final isActivePlaylist = model.activePlaylistId == pl.id;

    return Column(
      key: ValueKey('playlist-detail-${pl.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
          child: Row(
            children: [
              IconButton(
                tooltip: tr('Back'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                onPressed: () => setState(() => _selectedPlaylistId = null),
              ),
              Expanded(
                child: Text(
                  pl.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                tooltip: tr('Rename'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.edit_outlined, size: 17),
                onPressed: () => unawaited(_renamePlaylist(pl)),
              ),
              IconButton(
                tooltip: tr('Delete'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.delete_outline_rounded, size: 17),
                onPressed: () => _deletePlaylist(pl),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              FilledButton.icon(
                key: ValueKey('playlist-detail-play-${pl.id}'),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: pl.items.isEmpty
                    ? null
                    : () => unawaited(model.playPlaylist(pl.id)),
                icon: const Icon(Icons.play_arrow_rounded, size: 16),
                label: Text(tr('Play')),
              ),
              if (isActivePlaylist) ...[
                IconButton(
                  tooltip: tr('Previous'),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.skip_previous_rounded, size: 18),
                  onPressed: () => unawaited(model.playPreviousInPlaylist()),
                ),
                IconButton(
                  tooltip: tr('Next'),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.skip_next_rounded, size: 18),
                  onPressed: () => unawaited(model.playNextInPlaylist()),
                ),
              ],
              if (hasSpotifyQueueable)
                OutlinedButton.icon(
                  key: ValueKey('playlist-send-spotify-queue-${pl.id}'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => unawaited(_sendToSpotifyQueue(pl)),
                  icon: const Icon(Icons.queue_music_rounded, size: 16),
                  label: Text(tr('Queue on Spotify')),
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: pl.items.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      tr('No items yet. Use the + Playlist button on any podcast episode or music item.'),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              : ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  itemCount: pl.items.length,
                  onReorderItem: (oldIndex, newIndex) => model.movePlaylistEntry(
                    pl.id,
                    oldIndex,
                    newIndex,
                  ),
                  itemBuilder: (ctx, i) {
                    final entry = pl.items[i];
                    final isCurrent = isActivePlaylist &&
                        model.activePlaylistEntryId == entry.id;
                    final isPodcast =
                        entry.kind == AudioPlaylistEntryKind.podcastEpisode;
                    final prog = isPodcast && entry.contribution != null
                        ? model.podcastProgressFor(entry.contribution!)
                        : null;
                    final badgeText = isPodcast
                        ? tr('Podcast')
                        : '${entry.streaming!.provider.label} · ${_streamingKindLabel(entry.streaming!.kind)}';
                    final dur = _fmtDuration(entry.durationSec);
                    final subParts = <String>[
                      badgeText,
                      if (entry.subtitle.isNotEmpty) entry.subtitle,
                      if (dur.isNotEmpty) dur,
                      if (prog != null && prog.completed)
                        tr('Played')
                      else if (prog != null && prog.canResume)
                        _fmtPos(prog.positionSec),
                    ];
                    return Container(
                      key: ValueKey('pl-entry-${entry.id}'),
                      decoration: BoxDecoration(
                        color: isCurrent
                            ? scheme.primaryContainer.withValues(alpha: 0.45)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(radii.control),
                      ),
                      child: Semantics(
                        selected: isCurrent,
                        child: ListTile(
                          dense: true,
                          selected: isCurrent,
                          contentPadding: const EdgeInsets.fromLTRB(6, 0, 4, 0),
                        leading: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ReorderableDragStartListener(
                              index: i,
                              child: Icon(
                                Icons.drag_indicator_rounded,
                                size: 16,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              isPodcast
                                  ? Icons.podcasts_rounded
                                  : switch (entry.streaming!.provider) {
                                      StreamingProvider.spotify =>
                                        Icons.graphic_eq_rounded,
                                      StreamingProvider.appleMusic =>
                                        Icons.album_rounded,
                                      StreamingProvider.amazonMusic =>
                                        Icons.music_video_rounded,
                                      StreamingProvider.mpris =>
                                        Icons.music_note_rounded,
                                    },
                              size: 18,
                              color: isCurrent
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                            ),
                          ],
                        ),
                        title: Text(
                          entry.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          subParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: tr('Play'),
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(
                                Icons.play_arrow_rounded,
                                size: 18,
                              ),
                              onPressed: () => unawaited(
                                model.playPlaylistEntry(pl.id, entry.id),
                              ),
                            ),
                            IconButton(
                              tooltip: tr('Remove'),
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.close_rounded, size: 16),
                              onPressed: () => _removeEntry(pl, entry),
                            ),
                          ],
                        ),
                        onTap: () => unawaited(
                          model.playPlaylistEntry(pl.id, entry.id),
                        ),
                      ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
