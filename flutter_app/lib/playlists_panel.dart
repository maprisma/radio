import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'playlist_builder_dialog.dart';
import 'radio_model.dart';
import 'streaming/remote_playback_guide.dart';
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
  final messenger = ScaffoldMessenger.maybeOf(context);
  await showDialog<void>(
    context: context,
    builder: (_) => _AddToPlaylistDialog(
      model: model,
      contribution: contribution,
      streamingItem: streamingItem,
      messenger: messenger,
    ),
  );
}

class _AddToPlaylistDialog extends StatefulWidget {
  const _AddToPlaylistDialog({
    required this.model,
    this.contribution,
    this.streamingItem,
    this.messenger,
  });

  final RadioModel model;
  final AudioContribution? contribution;
  final StreamingItem? streamingItem;
  final ScaffoldMessengerState? messenger;

  @override
  State<_AddToPlaylistDialog> createState() => _AddToPlaylistDialogState();
}

class _AddToPlaylistDialogState extends State<_AddToPlaylistDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _addTo(AudioPlaylist pl) {
    final contribution = widget.contribution;
    final streamingItem = widget.streamingItem;
    final ok = contribution != null
        ? widget.model.addPodcastEpisodeToPlaylist(pl.id, contribution)
        : widget.model.addStreamingItemToPlaylist(pl.id, streamingItem!);
    Navigator.of(context).pop();
    widget.messenger?.showSnackBar(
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

  void _createAndAdd() {
    final name = _ctrl.text.trim();
    if (name.isEmpty) return;
    final created = widget.model.createAudioPlaylist(name);
    if (created == null) return;
    _addTo(created);
  }

  @override
  Widget build(BuildContext context) {
    final contribution = widget.contribution;
    final streamingItem = widget.streamingItem;
    final dedupeKey = contribution != null
        ? 'podcast:${podcastProgressKey(contribution)}'
        : 'streaming:${streamingItem!.provider.wire}:${streamingItem.kind.wire}:${streamingItem.id}';
    final itemTitle = contribution?.title ?? streamingItem!.title;
    final playlists = widget.model.audioPlaylists;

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
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('new-playlist-name-input'),
                    controller: _ctrl,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: tr('New playlist name'),
                    ),
                    onSubmitted: (_) => _createAndAdd(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const ValueKey('create-and-add-playlist-btn'),
                  onPressed: _createAndAdd,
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
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                      title: Text(
                        pl.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(trf('{0} items', [pl.items.length])),
                      onTap: () => _addTo(pl),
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
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr('Cancel')),
        ),
      ],
    );
  }
}

/// Shows a playlist name dialog whose [TextEditingController] is disposed safely
/// when the dialog route finishes unmounting (never during the exit animation).
Future<String?> promptPlaylistNameDialog(
  BuildContext context, {
  required String title,
  String initial = '',
  required String confirmLabel,
}) async {
  final result = await showDialog<String>(
    context: context,
    builder: (_) => _PromptPlaylistNameDialog(
      title: title,
      initial: initial,
      confirmLabel: confirmLabel,
    ),
  );
  if (result == null || result.isEmpty) return null;
  return result;
}

class _PromptPlaylistNameDialog extends StatefulWidget {
  const _PromptPlaylistNameDialog({
    required this.title,
    required this.initial,
    required this.confirmLabel,
  });

  final String title;
  final String initial;
  final String confirmLabel;

  @override
  State<_PromptPlaylistNameDialog> createState() =>
      _PromptPlaylistNameDialogState();
}

class _PromptPlaylistNameDialogState extends State<_PromptPlaylistNameDialog> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initial);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        key: const ValueKey('playlist-name-dialog-input'),
        controller: _ctrl,
        autofocus: true,
        decoration: InputDecoration(labelText: tr('Playlist name')),
        onSubmitted: (_) => Navigator.of(context).pop(_ctrl.text.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr('Cancel')),
        ),
        FilledButton(
          key: const ValueKey('playlist-name-dialog-confirm'),
          onPressed: () => Navigator.of(context).pop(_ctrl.text.trim()),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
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
  bool _selectMode = false;
  final Set<String> _checkedIds = {};

  void _showUndoSnack(PlaylistCommandResult res, String okText) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (!res.ok) {
      if (res.message.isNotEmpty) {
        messenger?.showSnackBar(SnackBar(content: Text(tr(res.message))));
      }
      return;
    }
    messenger?.showSnackBar(
      SnackBar(
        content: Text(okText),
        action: res.undoToken != null
            ? SnackBarAction(
                label: tr('Undo'),
                onPressed: () {
                  final u = widget.model.undoPlaylistToken(res.undoToken!);
                  if (!u.ok && u.message.isNotEmpty) {
                    messenger.showSnackBar(
                      SnackBar(content: Text(tr(u.message))),
                    );
                  }
                },
              )
            : null,
      ),
    );
  }

  Future<void> _openBuilder({String? targetPlaylistId}) async {
    final res = await showPlaylistBuilderDialog(
      context,
      widget.model,
      targetPlaylistId: targetPlaylistId,
    );
    if (res != null && res.ok && res.playlistId != null && mounted) {
      setState(() => _selectedPlaylistId = res.playlistId);
    }
  }

  Future<void> _createPlaylist() async {
    final name = await promptPlaylistNameDialog(
      context,
      title: tr('New playlist'),
      confirmLabel: tr('Create'),
    );
    if (name == null || !mounted) return;
    final res = widget.model.executePlaylistCreate(name, const []);
    if (res.ok && res.playlistId != null) {
      setState(() => _selectedPlaylistId = res.playlistId);
    }
    _showUndoSnack(res, trf('Created "{0}"', [name]));
  }

  Future<void> _renamePlaylist(AudioPlaylist pl) async {
    final name = await promptPlaylistNameDialog(
      context,
      title: tr('Rename playlist'),
      initial: pl.name,
      confirmLabel: tr('Save'),
    );
    if (name == null || !mounted) return;
    final res = widget.model.executePlaylistRename(pl.id, name);
    _showUndoSnack(res, trf('Renamed "{0}" to "{1}"', [pl.name, name]));
  }

  Future<void> _duplicatePlaylist(AudioPlaylist pl) async {
    final name = await promptPlaylistNameDialog(
      context,
      title: tr('Duplicate playlist'),
      initial: '${pl.name} (Copy)',
      confirmLabel: tr('Duplicate'),
    );
    if (name == null || !mounted) return;
    final res = widget.model.executePlaylistDuplicate(pl.id, name);
    if (res.ok && res.playlistId != null) {
      setState(() => _selectedPlaylistId = res.playlistId);
    }
    _showUndoSnack(res, trf('Duplicated "{0}" as "{1}"', [pl.name, name]));
  }

  Future<void> _deletePlaylist(AudioPlaylist pl) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Delete playlist')),
        content: Text(
          trf('Delete "{0}" ({1} items)?', [pl.name, pl.items.length]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            key: const ValueKey('playlist-delete-confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(tr('Delete')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final res = widget.model.executePlaylistDelete(
      pl.id,
      expectedRevision: pl.revision,
    );
    if (res.ok && _selectedPlaylistId == pl.id) {
      setState(() {
        _selectedPlaylistId = null;
        _selectMode = false;
        _checkedIds.clear();
      });
    }
    _showUndoSnack(res, trf('Deleted "{0}"', [pl.name]));
  }

  Future<void> _clearPlaylist(AudioPlaylist pl) async {
    if (pl.items.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Clear playlist')),
        content: Text(
          trf('Remove all {0} items from "{1}"?', [pl.items.length, pl.name]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            key: const ValueKey('playlist-clear-confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(tr('Clear')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final res = widget.model.executePlaylistClear(
      pl.id,
      expectedRevision: pl.revision,
    );
    if (res.ok) {
      setState(() {
        _selectMode = false;
        _checkedIds.clear();
      });
    }
    _showUndoSnack(res, trf('Cleared "{0}"', [pl.name]));
  }

  void _removeEntry(AudioPlaylist pl, AudioPlaylistEntry entry) {
    final res = widget.model.executePlaylistRemoveByIds(pl.id, {entry.id});
    _showUndoSnack(res, trf('Removed "{0}"', [entry.title]));
  }

  Future<void> _removeSelectedEntries(AudioPlaylist pl) async {
    final targets = [
      for (final e in pl.items)
        if (_checkedIds.contains(e.id)) e,
    ];
    if (targets.isEmpty) return;
    final preview = targets.take(8).map((e) => '• ${e.title}').join('\n');
    final extra = targets.length > 8 ? '\n… (+${targets.length - 8})' : '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Remove selected items')),
        content: Text(
          '${trf('Remove {0} items from "{1}"?', [targets.length, pl.name])}\n\n$preview$extra',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            key: const ValueKey('playlist-remove-selected-confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(tr('Remove')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final res = widget.model.executePlaylistRemoveByIds(
      pl.id,
      {for (final e in targets) e.id},
      expectedRevision: pl.revision,
    );
    if (res.ok) {
      setState(() {
        _selectMode = false;
        _checkedIds.clear();
      });
    }
    _showUndoSnack(
      res,
      trf('Removed {0} items from "{1}"', [res.affectedCount, pl.name]),
    );
  }

  Future<void> _sendToSpotifyQueue(AudioPlaylist pl) async {
    final summary = widget.model.spotifyQueueSummary(pl.id);
    if (summary.eligibleTotal == 0) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(tr('No Spotify tracks or episodes in this playlist.')),
        ),
      );
      return;
    }
    final detail = [
      trf('{0} Spotify items ready to queue.', [summary.batchCount]),
      if (summary.eligibleTotal > 25)
        trf('First 25 of {0} eligible items will be sent.', [
          summary.eligibleTotal,
        ]),
      if (summary.skipped > 0)
        trf('{0} non-Spotify items will be skipped.', [summary.skipped]),
    ].join('\n');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Send to Spotify Queue')),
        content: Text(detail),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(tr('Queue on Spotify')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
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

  void _undoLast() {
    final res = widget.model.undoLastPlaylistCommand();
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(res.ok ? tr('Undone.') : tr(res.message)),
      ),
    );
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
              if (model.lastPlaylistUndoToken != null)
                IconButton(
                  key: const ValueKey('playlist-undo-btn'),
                  tooltip: tr('Undo'),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.undo_rounded, size: 18),
                  onPressed: _undoLast,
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
    final hasStreaming = pl.items.any(
      (e) => e.kind == AudioPlaylistEntryKind.streaming,
    );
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
                onPressed: () => setState(() {
                  _selectedPlaylistId = null;
                  _selectMode = false;
                  _checkedIds.clear();
                }),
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
              if (model.lastPlaylistUndoToken != null)
                IconButton(
                  tooltip: tr('Undo'),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.undo_rounded, size: 17),
                  onPressed: _undoLast,
                ),
              PopupMenuButton<String>(
                key: ValueKey('playlist-more-menu-${pl.id}'),
                tooltip: tr('More'),
                iconSize: 18,
                padding: EdgeInsets.zero,
                onSelected: (v) {
                  switch (v) {
                    case 'rename':
                      unawaited(_renamePlaylist(pl));
                    case 'duplicate':
                      unawaited(_duplicatePlaylist(pl));
                    case 'clear':
                      unawaited(_clearPlaylist(pl));
                    case 'delete':
                      unawaited(_deletePlaylist(pl));
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'rename', child: Text(tr('Rename'))),
                  PopupMenuItem(
                    value: 'duplicate',
                    child: Text(tr('Duplicate')),
                  ),
                  PopupMenuItem(
                    value: 'clear',
                    enabled: pl.items.isNotEmpty,
                    child: Text(tr('Clear playlist')),
                  ),
                  PopupMenuItem(value: 'delete', child: Text(tr('Delete'))),
                ],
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
              OutlinedButton.icon(
                key: ValueKey('playlist-add-music-${pl.id}'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => unawaited(_openBuilder(targetPlaylistId: pl.id)),
                icon: const Icon(Icons.add_rounded, size: 16),
                label: Text(tr('Add music')),
              ),
              if (pl.items.length >= 2)
                PopupMenuButton<RadioAiPlaylistSortOrder>(
                  key: ValueKey('playlist-sort-menu-${pl.id}'),
                  tooltip: tr('Sort'),
                  onSelected: (order) {
                    final res = model.executePlaylistSort(pl.id, order);
                    if (res.errorCode != 'unchanged') {
                      _showUndoSnack(res, trf('Sorted "{0}"', [pl.name]));
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: RadioAiPlaylistSortOrder.podcastsFirst,
                      child: Text(tr('Podcasts first')),
                    ),
                    PopupMenuItem(
                      value: RadioAiPlaylistSortOrder.streamingFirst,
                      child: Text(tr('Music first')),
                    ),
                    PopupMenuItem(
                      value: RadioAiPlaylistSortOrder.shortestFirst,
                      child: Text(tr('Shortest first')),
                    ),
                    PopupMenuItem(
                      value: RadioAiPlaylistSortOrder.longestFirst,
                      child: Text(tr('Longest first')),
                    ),
                    PopupMenuItem(
                      value: RadioAiPlaylistSortOrder.titleAsc,
                      child: Text(tr('Title A–Z')),
                    ),
                    PopupMenuItem(
                      value: RadioAiPlaylistSortOrder.artistAsc,
                      child: Text(tr('Artist A–Z')),
                    ),
                  ],
                  child: IgnorePointer(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: null,
                      icon: const Icon(Icons.sort_rounded, size: 16),
                      label: Text(tr('Sort')),
                    ),
                  ),
                ),
              if (pl.items.isNotEmpty)
                FilterChip(
                  key: ValueKey('playlist-select-mode-${pl.id}'),
                  label: Text(tr('Select')),
                  selected: _selectMode,
                  visualDensity: VisualDensity.compact,
                  onSelected: (v) => setState(() {
                    _selectMode = v;
                    if (!v) _checkedIds.clear();
                  }),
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
        if (hasStreaming)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
            child: Container(
              key: ValueKey('playlist-remote-hint-${pl.id}'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(radii.control),
              ),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.open_in_new_rounded,
                        size: 14,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          tr(
                            'Music titles play via your signed-in browser or player app (Cider / Spotify).',
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                  TextButton(
                    key: const ValueKey('playlist-open-guide-btn'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: () => unawaited(
                      showRemotePlaybackGuideDialog(context),
                    ),
                    child: Text(tr('How to play')),
                  ),
                ],
              ),
            ),
          ),
        if (_selectMode)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  trf('{0} selected', [_checkedIds.length]),
                  style: theme.textTheme.labelMedium,
                ),
                TextButton(
                  onPressed: () => setState(() {
                    _checkedIds
                      ..clear()
                      ..addAll(pl.items.map((e) => e.id));
                  }),
                  child: Text(tr('Select all')),
                ),
                TextButton(
                  onPressed: () => setState(() => _checkedIds.clear()),
                  child: Text(tr('Clear selection')),
                ),
                FilledButton.tonal(
                  key: ValueKey('playlist-remove-selected-${pl.id}'),
                  onPressed: _checkedIds.isEmpty
                      ? null
                      : () => unawaited(_removeSelectedEntries(pl)),
                  child: Text(tr('Remove selected')),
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
                  onReorderItem: (oldIndex, newIndex) {
                    final res = model.executePlaylistMove(
                      pl.id,
                      oldIndex,
                      newIndex,
                    );
                    if (!res.ok && res.message.isNotEmpty) {
                      _showUndoSnack(res, '');
                    }
                  },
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
                        leading: _selectMode
                            ? Checkbox(
                                value: _checkedIds.contains(entry.id),
                                onChanged: (v) => setState(() {
                                  if (v == true) {
                                    _checkedIds.add(entry.id);
                                  } else {
                                    _checkedIds.remove(entry.id);
                                  }
                                }),
                              )
                            : Row(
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
                                        Icons.music_note_rounded,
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
                        trailing: _selectMode
                            ? null
                            : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (i > 0)
                              IconButton(
                                tooltip: tr('Move up'),
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(
                                  Icons.arrow_upward_rounded,
                                  size: 16,
                                ),
                                onPressed: () => _showUndoSnack(
                                  model.executePlaylistMove(pl.id, i, i - 1),
                                  trf('Moved "{0}"', [entry.title]),
                                ),
                              ),
                            if (i + 1 < pl.items.length)
                              IconButton(
                                tooltip: tr('Move down'),
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(
                                  Icons.arrow_downward_rounded,
                                  size: 16,
                                ),
                                onPressed: () => _showUndoSnack(
                                  model.executePlaylistMove(pl.id, i, i + 1),
                                  trf('Moved "{0}"', [entry.title]),
                                ),
                              ),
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
                        onTap: _selectMode
                            ? () => setState(() {
                                if (!_checkedIds.remove(entry.id)) {
                                  _checkedIds.add(entry.id);
                                }
                              })
                            : () => unawaited(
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
