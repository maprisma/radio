import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'radio_model.dart';
import 'theme.dart';

String _fmtDur(int? sec) {
  if (sec == null || sec <= 0) return '';
  final h = sec ~/ 3600;
  final m = (sec % 3600) ~/ 60;
  final s = sec % 60;
  if (h > 0) return '${h}h ${m}m';
  return '$m:${s.toString().padLeft(2, '0')}';
}

/// Shows a reusable interactive Playlist Builder & Preview dialog.
///
/// Zero outbound requests run on open; searches execute only when the user
/// explicitly clicks **Search & Preview** or **Search more**.
Future<PlaylistCommandResult?> showPlaylistBuilderDialog(
  BuildContext context,
  RadioModel model, {
  RadioAiPlaylistAction? initialAction,
  String? targetPlaylistId,
  VoidCallback? onUndone,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final res = await showDialog<PlaylistCommandResult>(
    context: context,
    builder: (ctx) => _PlaylistBuilderDialog(
      model: model,
      initialAction: initialAction,
      targetPlaylistId: targetPlaylistId,
    ),
  );
  if (res != null && res.ok) {
    final msg = res.message.isNotEmpty ? res.message : tr('Playlist saved.');
    messenger?.showSnackBar(
      SnackBar(
        content: Text(msg),
        action: res.undoToken != null
            ? SnackBarAction(
                label: tr('Undo'),
                onPressed: () {
                  final u = model.undoPlaylistToken(res.undoToken!);
                  if (u.ok) {
                    onUndone?.call();
                  } else {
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
  return res;
}

class _PlaylistBuilderDialog extends StatefulWidget {
  const _PlaylistBuilderDialog({
    required this.model,
    this.initialAction,
    this.targetPlaylistId,
  });

  final RadioModel model;
  final RadioAiPlaylistAction? initialAction;
  final String? targetPlaylistId;

  @override
  State<_PlaylistBuilderDialog> createState() => _PlaylistBuilderDialogState();
}

class _PlaylistBuilderDialogState extends State<_PlaylistBuilderDialog> {
  late bool _createNew;
  late final TextEditingController _nameCtrl;
  String? _selectedPlaylistId;
  late final TextEditingController _addCritCtrl;
  String _addCritKind = 'artist';
  late final TextEditingController _filterCtrl;

  late final List<String> _artists;
  late final List<String> _titles;
  late final List<String> _genres;
  late final List<RadioAiTrackSpec> _tracks;
  late final List<String> _podcastQueries;
  late final List<String> _streamingQueries;
  late final Set<String> _providers;
  late int _limit;

  final List<PlaylistCandidate> _candidates = [];
  final Set<String> _selectedKeys = {};
  final Set<String> _candidateKeys = {};
  List<String> _searchErrors = const [];
  bool _usedPublicApple = false;
  bool _searching = false;
  bool _saving = false;
  bool _hasSearched = false;
  int _searchGen = 0;

  @override
  void initState() {
    super.initState();
    final act = widget.initialAction;
    final playlists = widget.model.audioPlaylists;
    if (widget.targetPlaylistId != null &&
        playlists.any((p) => p.id == widget.targetPlaylistId)) {
      _createNew = false;
      _selectedPlaylistId = widget.targetPlaylistId;
    } else if (act?.kind == RadioAiPlaylistActionKind.addItems) {
      _createNew = false;
      final matches = act!.targetPlaylist.isNotEmpty
          ? widget.model.findPlaylistsByName(act.targetPlaylist)
          : const <AudioPlaylist>[];
      _selectedPlaylistId = matches.length == 1 ? matches.first.id : null;
    } else {
      _createNew = true;
      _selectedPlaylistId = playlists.isNotEmpty ? playlists.first.id : null;
    }

    _nameCtrl = TextEditingController(
      text: (act?.name.isNotEmpty == true)
          ? act!.name
          : ((act?.targetPlaylist.isNotEmpty == true && _createNew)
                ? act!.targetPlaylist
                : ''),
    );
    _addCritCtrl = TextEditingController();
    _filterCtrl = TextEditingController()..addListener(() => setState(() {}));

    _artists = List<String>.from(act?.artists ?? const []);
    _titles = List<String>.from(act?.titles ?? const []);
    _genres = List<String>.from(act?.genres ?? const []);
    _tracks = List<RadioAiTrackSpec>.from(act?.tracks ?? const []);
    _podcastQueries = List<String>.from(act?.podcastQueries ?? const []);
    _streamingQueries = List<String>.from(act?.streamingQueries ?? const []);
    _limit = (act?.limit ?? 15).clamp(1, 30);

    _providers = <String>{};
    if (act != null && act.providers.isNotEmpty) {
      _providers.addAll(act.providers);
    } else {
      if (widget.model.isSpotifyConnected) _providers.add('spotify');
      _providers.add('apple_music');
      if (_podcastQueries.isNotEmpty) _providers.add('podcasts');
    }
  }

  @override
  void dispose() {
    _searchGen++;
    _nameCtrl.dispose();
    _addCritCtrl.dispose();
    _filterCtrl.dispose();
    super.dispose();
  }

  bool get _hasCriteria =>
      _artists.isNotEmpty ||
      _titles.isNotEmpty ||
      _genres.isNotEmpty ||
      _tracks.isNotEmpty ||
      _podcastQueries.isNotEmpty ||
      _streamingQueries.isNotEmpty;

  void _addCriterion() {
    final val = _addCritCtrl.text.trim();
    if (val.isEmpty) return;
    setState(() {
      switch (_addCritKind) {
        case 'artist':
          if (!_artists.any((e) => e.toLowerCase() == val.toLowerCase())) {
            _artists.add(val);
          }
        case 'title':
          if (!_titles.any((e) => e.toLowerCase() == val.toLowerCase())) {
            _titles.add(val);
          }
        case 'genre':
          if (!_genres.any((e) => e.toLowerCase() == val.toLowerCase())) {
            _genres.add(val);
          }
        case 'podcast':
          if (!_podcastQueries.any(
            (e) => e.toLowerCase() == val.toLowerCase(),
          )) {
            _podcastQueries.add(val);
            _providers.add('podcasts');
          }
        default:
          if (!_streamingQueries.any(
            (e) => e.toLowerCase() == val.toLowerCase(),
          )) {
            _streamingQueries.add(val);
          }
      }
      _addCritCtrl.clear();
    });
  }

  Set<String> _savedKeysForDestination() {
    if (_createNew || _selectedPlaylistId == null) return const {};
    final pl = widget.model.audioPlaylistById(_selectedPlaylistId!);
    if (pl == null) return const {};
    return {for (final e in pl.items) e.dedupeKey};
  }

  void _recomputeAlreadySaved() {
    final savedKeys = _savedKeysForDestination();
    for (var i = 0; i < _candidates.length; i++) {
      final c = _candidates[i];
      final key = c.entry.dedupeKey;
      final isSaved = savedKeys.contains(key);
      if (c.alreadySaved != isSaved) {
        _candidates[i] = PlaylistCandidate(
          entry: c.entry,
          sourceLabel: c.sourceLabel,
          matchLabel: c.matchLabel,
          alreadySaved: isSaved,
          isPublicCatalog: c.isPublicCatalog,
        );
        if (isSaved) _selectedKeys.remove(key);
      }
    }
  }

  Future<void> _runSearch({bool append = false}) async {
    if (_searching) return;
    if (_addCritCtrl.text.trim().isNotEmpty) {
      _addCriterion();
    }
    if (!_hasCriteria) return;
    final activeProviders = _providers.where((p) {
      if (p == 'spotify') return widget.model.isSpotifyConnected;
      return true;
    }).toList();
    if (activeProviders.isEmpty) return;

    final req = PlaylistSearchRequest(
      targetPlaylistId: _createNew ? null : _selectedPlaylistId,
      artists: List<String>.unmodifiable(_artists),
      titles: List<String>.unmodifiable(_titles),
      genres: List<String>.unmodifiable(_genres),
      tracks: List<RadioAiTrackSpec>.unmodifiable(_tracks),
      podcastQueries: List<String>.unmodifiable(_podcastQueries),
      streamingQueries: List<String>.unmodifiable(_streamingQueries),
      providers: List<String>.unmodifiable(activeProviders),
      limit: _limit,
    );
    final gen = ++_searchGen;
    setState(() {
      _searching = true;
      _searchErrors = const [];
    });
    PlaylistSearchResult? res;
    Object? err;
    try {
      res = await widget.model.searchPlaylistCandidates(req);
    } on Object catch (e) {
      err = e;
    }
    if (!mounted || gen != _searchGen) return;
    setState(() {
      _searching = false;
      _hasSearched = true;
      if (err != null || res == null) {
        _searchErrors = [tr('Search failed.')];
        return;
      }
      _searchErrors = res.errors;
      _usedPublicApple = _usedPublicApple || res.usedPublicAppleCatalog;
      if (!append) {
        _candidates.clear();
        _candidateKeys.clear();
        _selectedKeys.clear();
      }
      final savedKeys = _savedKeysForDestination();
      for (final c in res.candidates) {
        final key = c.entry.dedupeKey;
        if (_candidateKeys.add(key)) {
          final isSaved = savedKeys.contains(key);
          _candidates.add(
            isSaved == c.alreadySaved
                ? c
                : PlaylistCandidate(
                    entry: c.entry,
                    sourceLabel: c.sourceLabel,
                    matchLabel: c.matchLabel,
                    alreadySaved: isSaved,
                    isPublicCatalog: c.isPublicCatalog,
                  ),
          );
          if (!isSaved) _selectedKeys.add(key);
        }
      }
    });
  }

  Future<void> _runRefineSearch() async {
    final val = _addCritCtrl.text.trim();
    if (val.isEmpty || _searching) return;
    final activeProviders = _providers.where((p) {
      if (p == 'spotify') return widget.model.isSpotifyConnected;
      return true;
    }).toList();
    if (activeProviders.isEmpty) return;

    final kind = _addCritKind;
    final req = PlaylistSearchRequest(
      targetPlaylistId: _createNew ? null : _selectedPlaylistId,
      artists: kind == 'artist' ? [val] : const [],
      titles: kind == 'title' ? [val] : const [],
      genres: kind == 'genre' ? [val] : const [],
      podcastQueries: kind == 'podcast' ? [val] : const [],
      streamingQueries: kind == 'text' ? [val] : const [],
      providers: kind == 'podcast' ? const ['podcasts'] : activeProviders,
      limit: _limit,
    );
    _addCriterion();

    final gen = ++_searchGen;
    setState(() {
      _searching = true;
      _searchErrors = const [];
    });
    PlaylistSearchResult? res;
    Object? err;
    try {
      res = await widget.model.searchPlaylistCandidates(req);
    } on Object catch (e) {
      err = e;
    }
    if (!mounted || gen != _searchGen) return;
    setState(() {
      _searching = false;
      _hasSearched = true;
      if (err != null || res == null) {
        _searchErrors = [tr('Search failed.')];
        return;
      }
      _searchErrors = res.errors;
      _usedPublicApple = _usedPublicApple || res.usedPublicAppleCatalog;
      final savedKeys = _savedKeysForDestination();
      for (final c in res.candidates) {
        final key = c.entry.dedupeKey;
        if (_candidateKeys.add(key)) {
          final isSaved = savedKeys.contains(key);
          _candidates.add(
            isSaved == c.alreadySaved
                ? c
                : PlaylistCandidate(
                    entry: c.entry,
                    sourceLabel: c.sourceLabel,
                    matchLabel: c.matchLabel,
                    alreadySaved: isSaved,
                    isPublicCatalog: c.isPublicCatalog,
                  ),
          );
          if (!isSaved) _selectedKeys.add(key);
        }
      }
    });
  }

  List<PlaylistCandidate> _filteredCandidates() {
    final q = _filterCtrl.text.trim().toLowerCase();
    if (q.isEmpty) return _candidates;
    return [
      for (final c in _candidates)
        if ('${c.entry.title} ${c.entry.subtitle} ${c.sourceLabel}'
            .toLowerCase()
            .contains(q))
          c,
    ];
  }

  void _selectAllVisible(bool select) {
    final visible = _filteredCandidates();
    setState(() {
      for (final c in visible) {
        if (c.alreadySaved) continue;
        if (select) {
          _selectedKeys.add(c.entry.dedupeKey);
        } else {
          _selectedKeys.remove(c.entry.dedupeKey);
        }
      }
    });
  }

  void _auditionCandidate(PlaylistCandidate c) {
    if (c.entry.kind == AudioPlaylistEntryKind.podcastEpisode &&
        c.entry.contribution != null) {
      unawaited(widget.model.playContribution(c.entry.contribution!));
    } else if (c.entry.streaming != null) {
      unawaited(widget.model.playStreamingItem(c.entry.streaming!));
    }
  }

  void _save({bool allowEmpty = false}) {
    if (_saving) return;
    final entries = [
      for (final c in _candidates)
        if (!c.alreadySaved && _selectedKeys.contains(c.entry.dedupeKey))
          c.entry,
    ];
    if (!allowEmpty && entries.isEmpty) return;

    setState(() => _saving = true);
    PlaylistCommandResult res;
    if (_createNew) {
      final name = _nameCtrl.text.trim();
      if (name.isEmpty) {
        setState(() => _saving = false);
        return;
      }
      final raw = widget.model.executePlaylistCreate(name, entries);
      res = PlaylistCommandResult(
        ok: raw.ok,
        errorCode: raw.errorCode,
        message: raw.ok
            ? (raw.affectedCount > 0
                  ? trf('Created "{0}" ({1} items)', [name, raw.affectedCount])
                  : trf('Created "{0}"', [name]))
            : tr(raw.message.isNotEmpty ? raw.message : 'Could not create playlist.'),
        playlistId: raw.playlistId,
        affectedCount: raw.affectedCount,
        skippedDuplicates: raw.skippedDuplicates,
        newRevision: raw.newRevision,
        undoToken: raw.undoToken,
      );
    } else {
      final pid = _selectedPlaylistId;
      if (pid == null) {
        setState(() => _saving = false);
        return;
      }
      final plName =
          widget.model.audioPlaylists
              .where((p) => p.id == pid)
              .firstOrNull
              ?.name ??
          '';
      final raw = widget.model.executePlaylistAppend(pid, entries);
      res = PlaylistCommandResult(
        ok: raw.ok,
        errorCode: raw.errorCode,
        message: raw.ok
            ? trf('Added {0} items to "{1}"', [raw.affectedCount, plName])
            : tr(raw.message.isNotEmpty ? raw.message : 'Could not update playlist.'),
        playlistId: raw.playlistId,
        affectedCount: raw.affectedCount,
        skippedDuplicates: raw.skippedDuplicates,
        newRevision: raw.newRevision,
        undoToken: raw.undoToken,
      );
    }

    if (!mounted) return;
    setState(() => _saving = false);
    if (res.ok) {
      Navigator.of(context).pop(res);
    } else {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(res.message)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radii = cornerSizes(context);
    final playlists = widget.model.audioPlaylists;
    final visible = _filteredCandidates();
    final selectedCount = _candidates
        .where((c) => !c.alreadySaved && _selectedKeys.contains(c.entry.dedupeKey))
        .length;
    final dupName = _createNew &&
        _nameCtrl.text.trim().isNotEmpty &&
        widget.model.findPlaylistsByName(_nameCtrl.text.trim()).isNotEmpty;
    final canSave = !_saving &&
        (_createNew
            ? _nameCtrl.text.trim().isNotEmpty
            : _selectedPlaylistId != null) &&
        selectedCount > 0;
    final canCreateEmpty =
        !_saving && _createNew && _nameCtrl.text.trim().isNotEmpty;
    final appleLabel = widget.model.isAppleMusicCatalogConfigured
        ? 'Apple Music'
        : tr('Apple Music · Public');

    final chipItems = <Widget>[
      for (final trSpec in _tracks)
        InputChip(
          label: Text('${trSpec.artist} – ${trSpec.title}'),
          onDeleted: () => setState(() => _tracks.remove(trSpec)),
        ),
      for (final a in _artists)
        InputChip(
          label: Text('${tr('Artist')}: $a'),
          onDeleted: () => setState(() => _artists.remove(a)),
        ),
      for (final t in _titles)
        InputChip(
          label: Text('${tr('Title')}: $t'),
          onDeleted: () => setState(() => _titles.remove(t)),
        ),
      for (final g in _genres)
        InputChip(
          label: Text('${tr('Genre')}: $g'),
          onDeleted: () => setState(() => _genres.remove(g)),
        ),
      for (final q in _streamingQueries)
        InputChip(
          label: Text(q),
          onDeleted: () => setState(() => _streamingQueries.remove(q)),
        ),
      for (final q in _podcastQueries)
        InputChip(
          label: Text('${tr('Podcast')}: $q'),
          onDeleted: () => setState(() => _podcastQueries.remove(q)),
        ),
    ];

    return Dialog(
      key: const ValueKey('playlist-builder-dialog'),
      backgroundColor: scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radii.board),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: 320,
          maxWidth: 820,
          maxHeight: 680,
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header
              Row(
                children: [
                  Icon(Icons.playlist_add_rounded, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      tr('Playlist builder'),
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: tr('Close'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // Scrollable top controls so the results list always has room.
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: _candidates.isNotEmpty ? 240 : 420,
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Destination mode + name/dropdown
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          ChoiceChip(
                            key: const ValueKey('builder-dest-new'),
                            label: Text(tr('New playlist')),
                            selected: _createNew,
                            onSelected: (_) => setState(() {
                              _createNew = true;
                              _recomputeAlreadySaved();
                            }),
                          ),
                          ChoiceChip(
                            key: const ValueKey('builder-dest-existing'),
                            label: Text(tr('Existing playlist')),
                            selected: !_createNew,
                            onSelected: playlists.isEmpty
                                ? null
                                : (_) => setState(() {
                                    _createNew = false;
                                    _selectedPlaylistId ??= playlists.first.id;
                                    _recomputeAlreadySaved();
                                  }),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (_createNew) ...[
                        TextField(
                          key: const ValueKey('builder-playlist-name'),
                          controller: _nameCtrl,
                          maxLength: maxAudioPlaylistNameLength,
                          decoration: InputDecoration(
                            labelText: tr('Playlist name'),
                            counterText: '',
                            isDense: true,
                            border: const OutlineInputBorder(),
                            helperText: dupName
                                ? tr('A playlist with this name already exists.')
                                : null,
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ] else ...[
                        DropdownButtonFormField<String>(
                          key: const ValueKey('builder-existing-dropdown'),
                          initialValue:
                              playlists.any((p) => p.id == _selectedPlaylistId)
                              ? _selectedPlaylistId
                              : null,
                          decoration: InputDecoration(
                            labelText: tr('Select playlist'),
                            isDense: true,
                            border: const OutlineInputBorder(),
                          ),
                          items: [
                            for (final p in playlists)
                              DropdownMenuItem(
                                value: p.id,
                                child: Text('${p.name} (${p.items.length})'),
                              ),
                          ],
                          onChanged: (v) => setState(() {
                            _selectedPlaylistId = v;
                            _recomputeAlreadySaved();
                          }),
                        ),
                      ],
                      const SizedBox(height: 8),

                      // Provider chips + limit
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          FilterChip(
                            key: const ValueKey('builder-prov-spotify'),
                            label: Text(
                              widget.model.isSpotifyConnected
                                  ? 'Spotify'
                                  : tr('Spotify (disconnected)'),
                            ),
                            selected:
                                _providers.contains('spotify') &&
                                widget.model.isSpotifyConnected,
                            onSelected: widget.model.isSpotifyConnected
                                ? (v) => setState(
                                    () => v
                                        ? _providers.add('spotify')
                                        : _providers.remove('spotify'),
                                  )
                                : null,
                          ),
                          FilterChip(
                            key: const ValueKey('builder-prov-apple'),
                            label: Text(appleLabel),
                            selected: _providers.contains('apple_music'),
                            onSelected: (v) => setState(
                              () => v
                                  ? _providers.add('apple_music')
                                  : _providers.remove('apple_music'),
                            ),
                          ),
                          FilterChip(
                            key: const ValueKey('builder-prov-podcasts'),
                            label: Text(tr('Podcasts')),
                            selected: _providers.contains('podcasts'),
                            onSelected: (v) => setState(
                              () => v
                                  ? _providers.add('podcasts')
                                  : _providers.remove('podcasts'),
                            ),
                          ),
                          const SizedBox(width: 4),
                          DropdownButton<int>(
                            value: _limit,
                            isDense: true,
                            underline: const SizedBox.shrink(),
                            items: [
                              for (final v in ({10, 15, 20, 30, _limit}.toList()
                                ..sort()))
                                DropdownMenuItem(value: v, child: Text('$v')),
                            ],
                            onChanged: (v) {
                              if (v != null) setState(() => _limit = v);
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),

                      // Criteria chips
                      if (chipItems.isNotEmpty) ...[
                        Wrap(spacing: 6, runSpacing: 4, children: chipItems),
                        const SizedBox(height: 6),
                      ],

                      // Add / refine criterion + explicit Search & Preview
                      Row(
                        children: [
                          DropdownButton<String>(
                            value: _addCritKind,
                            isDense: true,
                            items: [
                              DropdownMenuItem(
                                value: 'artist',
                                child: Text(tr('Artist')),
                              ),
                              DropdownMenuItem(
                                value: 'title',
                                child: Text(tr('Title')),
                              ),
                              DropdownMenuItem(
                                value: 'genre',
                                child: Text(tr('Genre')),
                              ),
                              DropdownMenuItem(
                                value: 'text',
                                child: Text(tr('Keywords')),
                              ),
                              DropdownMenuItem(
                                value: 'podcast',
                                child: Text(tr('Podcast')),
                              ),
                            ],
                            onChanged: (v) {
                              if (v != null) setState(() => _addCritKind = v);
                            },
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              key: const ValueKey('builder-criterion-input'),
                              controller: _addCritCtrl,
                              decoration: InputDecoration(
                                hintText: tr('Add artist, title or genre…'),
                                isDense: true,
                                border: const OutlineInputBorder(),
                              ),
                              onSubmitted: (_) => _hasSearched
                                  ? _runRefineSearch()
                                  : _addCriterion(),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.icon(
                            key: const ValueKey('builder-search-btn'),
                            onPressed: _searching
                                ? null
                                : () {
                                    if (_hasSearched &&
                                        _addCritCtrl.text.trim().isNotEmpty) {
                                      unawaited(_runRefineSearch());
                                    } else {
                                      unawaited(
                                        _runSearch(append: _hasSearched),
                                      );
                                    }
                                  },
                            icon: _searching
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.search_rounded, size: 16),
                            label: Text(
                              _hasSearched
                                  ? tr('Search more')
                                  : tr('Search & Preview'),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        tr(
                          'Selected artists, titles and genres will be sent to the chosen services.',
                        ),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      if (_searchErrors.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          _searchErrors.join(' · '),
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: scheme.error),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),

              // Results toolbar
              if (_candidates.isNotEmpty) ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      trf('{0} results · {1} selected', [
                        _candidates.length,
                        selectedCount,
                      ]),
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                    TextButton(
                      onPressed: () => _selectAllVisible(true),
                      child: Text(tr('Select all')),
                    ),
                    TextButton(
                      onPressed: () => _selectAllVisible(false),
                      child: Text(tr('Clear selection')),
                    ),
                  ],
                ),
                TextField(
                  controller: _filterCtrl,
                  decoration: InputDecoration(
                    hintText: tr('Filter results…'),
                    prefixIcon: const Icon(Icons.filter_list_rounded, size: 16),
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 6),
              ],

              // Results list
              Flexible(
                child: _candidates.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 28),
                          child: Text(
                            _hasSearched
                                ? tr('No matching tracks or episodes found.')
                                : tr(
                                    'Add artists, titles or genres and click Search & Preview.',
                                  ),
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(color: scheme.onSurfaceVariant),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        itemCount: visible.length,
                        itemBuilder: (ctx, i) {
                          final c = visible[i];
                          final key = c.entry.dedupeKey;
                          final checked =
                              !c.alreadySaved && _selectedKeys.contains(key);
                          final dur = _fmtDur(c.entry.durationSec);
                          return CheckboxListTile(
                            key: ValueKey('builder-result-$i'),
                            value: checked,
                            dense: true,
                            controlAffinity: ListTileControlAffinity.leading,
                            onChanged: c.alreadySaved
                                ? null
                                : (v) => setState(() {
                                    if (v == true) {
                                      _selectedKeys.add(key);
                                    } else {
                                      _selectedKeys.remove(key);
                                    }
                                  }),
                            title: Text(
                              c.entry.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              [
                                c.entry.subtitle,
                                c.sourceLabel,
                                if (dur.isNotEmpty) dur,
                                if (c.alreadySaved) tr('Saved'),
                              ].where((s) => s.isNotEmpty).join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            secondary: IconButton(
                              tooltip: tr('Play'),
                              icon: Icon(
                                c.entry.kind ==
                                        AudioPlaylistEntryKind.podcastEpisode
                                    ? Icons.play_arrow_rounded
                                    : Icons.open_in_new_rounded,
                                size: 18,
                              ),
                              onPressed: () => _auditionCandidate(c),
                            ),
                          );
                        },
                      ),
              ),
              const SizedBox(height: 10),

              // Footer actions
              Row(
                children: [
                  if (_createNew && selectedCount == 0)
                    TextButton(
                      key: const ValueKey('builder-create-empty-btn'),
                      onPressed: canCreateEmpty
                          ? () => _save(allowEmpty: true)
                          : null,
                      child: Text(tr('Create empty')),
                    ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(tr('Cancel')),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const ValueKey('builder-save-btn'),
                    onPressed: canSave ? () => _save(allowEmpty: false) : null,
                    child: Text(
                      _createNew
                          ? trf('Save playlist ({0})', [selectedCount])
                          : trf('Add {0} selected', [selectedCount]),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
