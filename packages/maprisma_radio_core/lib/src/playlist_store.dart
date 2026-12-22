import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:maprisma_core_kit/files.dart';

import 'podcasts.dart' show podcastProgressKey;
import 'station.dart' show isSafeStreamUrl;
import 'streaming_service.dart';
import 'topic_search.dart';

/// Maximum number of saved user playlists in `playlists.json`.
const int maxAudioPlaylists = 100;

/// Maximum number of entries in a single saved playlist.
const int maxAudioPlaylistItems = 200;

/// Maximum playlist name length (UTF-16 code units after trimming).
const int maxAudioPlaylistNameLength = 80;

/// Maximum file size for `playlists.json` (4 MiB).
const int maxAudioPlaylistsFileBytes = 4 * 1024 * 1024;

/// Supported deterministic sort orders for [AudioPlaylistStore.sortEntries].
const List<String> validAudioPlaylistSortOrders = [
  'podcasts_first',
  'streaming_first',
  'shortest_first',
  'longest_first',
  'title_asc',
  'artist_asc',
];

String _cleanPlaylistName(String raw) {
  final cleaned = raw
      .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (cleaned.length <= maxAudioPlaylistNameLength) return cleaned;
  return cleaned.substring(0, maxAudioPlaylistNameLength).trimRight();
}

String _randomHexId(String prefix) {
  final rng = Random.secure();
  final bytes = List<int>.generate(8, (_) => rng.nextInt(256));
  final hex = [
    for (final b in bytes) b.toRadixString(16).padLeft(2, '0'),
  ].join();
  return '${prefix}_$hex';
}

int _nowEpochSec() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

int _readNonNegInt(Object? raw, {int fallback = 0}) {
  if (raw is bool) return fallback;
  if (raw is int && raw >= 0) return raw;
  if (raw is num && raw.isFinite && raw >= 0) return raw.toInt();
  return fallback;
}

/// Kind of entry inside a mixed [AudioPlaylist].
enum AudioPlaylistEntryKind {
  podcastEpisode('podcast_episode'),
  streaming('streaming');

  const AudioPlaylistEntryKind(this.wire);

  final String wire;

  static AudioPlaylistEntryKind? fromWire(Object? raw) {
    if (raw is! String) return null;
    for (final v in values) {
      if (v.wire == raw || v.name == raw) return v;
    }
    return null;
  }
}

/// A single playable entry inside a user [AudioPlaylist]:
/// either a local/RSS/YouTube podcast episode ([AudioContribution])
/// or a streaming item ([StreamingItem] — Spotify, Apple Music, Amazon Music).
class AudioPlaylistEntry {
  const AudioPlaylistEntry({
    required this.id,
    required this.kind,
    required this.addedAt,
    this.contribution,
    this.streaming,
  });

  factory AudioPlaylistEntry.podcastEpisode(
    AudioContribution contribution, {
    String? id,
    int? addedAt,
  }) => AudioPlaylistEntry(
    id: id ?? _randomHexId('ent'),
    kind: AudioPlaylistEntryKind.podcastEpisode,
    addedAt: addedAt ?? _nowEpochSec(),
    contribution: contribution,
  );

  factory AudioPlaylistEntry.streaming(
    StreamingItem item, {
    String? id,
    int? addedAt,
  }) => AudioPlaylistEntry(
    id: id ?? _randomHexId('ent'),
    kind: AudioPlaylistEntryKind.streaming,
    addedAt: addedAt ?? _nowEpochSec(),
    streaming: item,
  );

  final String id;
  final AudioPlaylistEntryKind kind;
  final int addedAt;
  final AudioContribution? contribution;
  final StreamingItem? streaming;

  String get title => switch (kind) {
    AudioPlaylistEntryKind.podcastEpisode => contribution?.title ?? '',
    AudioPlaylistEntryKind.streaming => streaming?.title ?? '',
  };

  String get subtitle => switch (kind) {
    AudioPlaylistEntryKind.podcastEpisode =>
      (contribution?.showTitle.isNotEmpty == true)
          ? contribution!.showTitle
          : (contribution?.broadcaster ?? ''),
    AudioPlaylistEntryKind.streaming => streaming?.subtitle ?? '',
  };

  int? get durationSec => switch (kind) {
    AudioPlaylistEntryKind.podcastEpisode =>
      (contribution != null && contribution!.durationSec > 0)
          ? contribution!.durationSec
          : null,
    AudioPlaylistEntryKind.streaming => streaming?.durationSec,
  };

  /// Stable deduplication key within a playlist.
  String get dedupeKey => switch (kind) {
    AudioPlaylistEntryKind.podcastEpisode =>
      contribution != null
          ? 'podcast:${podcastProgressKey(contribution!)}'
          : 'podcast:$id',
    AudioPlaylistEntryKind.streaming =>
      streaming != null
          ? 'streaming:${streaming!.provider.wire}:${streaming!.kind.wire}:${streaming!.id}'
          : 'streaming:$id',
  };

  bool get isValid => switch (kind) {
    AudioPlaylistEntryKind.podcastEpisode =>
      contribution != null && isSafeStreamUrl(contribution!.audioUrl),
    AudioPlaylistEntryKind.streaming =>
      streaming != null && isSafeStreamingUri(streaming!.uri),
  };

  /// Returns a clone with a fresh entry ID (used when duplicating a playlist).
  AudioPlaylistEntry withFreshId({int? addedAt}) => AudioPlaylistEntry(
    id: _randomHexId('ent'),
    kind: kind,
    addedAt: addedAt ?? this.addedAt,
    contribution: contribution,
    streaming: streaming,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.wire,
    'added_at': addedAt,
    if (kind == AudioPlaylistEntryKind.podcastEpisode && contribution != null)
      'contribution': contribution!.toJson(),
    if (kind == AudioPlaylistEntryKind.streaming && streaming != null)
      'streaming': streaming!.toJson(),
  };

  static AudioPlaylistEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'] is String ? (raw['id'] as String).trim() : '';
    final kind = AudioPlaylistEntryKind.fromWire(raw['kind']);
    if (id.isEmpty || kind == null) return null;
    final addedAt = _readNonNegInt(raw['added_at']);

    switch (kind) {
      case AudioPlaylistEntryKind.podcastEpisode:
        final contribRaw = raw['contribution'];
        if (contribRaw is! Map) return null;
        final contribution = AudioContribution.fromJson(
          Map<String, dynamic>.from(contribRaw),
        );
        if (contribution == null || !isSafeStreamUrl(contribution.audioUrl)) {
          return null;
        }
        return AudioPlaylistEntry(
          id: id,
          kind: kind,
          addedAt: addedAt,
          contribution: contribution,
        );
      case AudioPlaylistEntryKind.streaming:
        final item = StreamingItem.fromJson(raw['streaming']);
        if (item == null || !isSafeStreamingUri(item.uri)) return null;
        return AudioPlaylistEntry(
          id: id,
          kind: kind,
          addedAt: addedAt,
          streaming: item,
        );
    }
  }
}

/// A named, persistent mixed playlist of podcast episodes and streaming items.
class AudioPlaylist {
  AudioPlaylist({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.updatedAt,
    this.revision = 0,
    List<AudioPlaylistEntry> items = const [],
  }) : items = List.unmodifiable(items);

  final String id;
  final String name;
  final int createdAt;
  final int updatedAt;
  final int revision;
  final List<AudioPlaylistEntry> items;

  AudioPlaylist copyWith({
    String? id,
    String? name,
    int? createdAt,
    int? updatedAt,
    int? revision,
    List<AudioPlaylistEntry>? items,
  }) => AudioPlaylist(
    id: id ?? this.id,
    name: name ?? this.name,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    revision: revision ?? this.revision,
    items: items ?? this.items,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'created_at': createdAt,
    'updated_at': updatedAt,
    'revision': revision,
    'items': [for (final item in items) item.toJson()],
  };

  static AudioPlaylist? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'] is String ? (raw['id'] as String).trim() : '';
    final name = raw['name'] is String
        ? _cleanPlaylistName(raw['name'] as String)
        : '';
    if (id.isEmpty || name.isEmpty) return null;
    final createdAt = _readNonNegInt(raw['created_at']);
    final updatedAt = _readNonNegInt(raw['updated_at'], fallback: createdAt);
    final revision = _readNonNegInt(raw['revision']);
    final items = <AudioPlaylistEntry>[];
    final seenIds = <String>{};
    final seenKeys = <String>{};
    final rawItems = raw['items'];
    if (rawItems is List) {
      for (final entryRaw in rawItems) {
        if (items.length >= maxAudioPlaylistItems) break;
        try {
          final entry = AudioPlaylistEntry.fromJson(entryRaw);
          if (entry != null &&
              seenIds.add(entry.id) &&
              seenKeys.add(entry.dedupeKey)) {
            items.add(entry);
          }
        } on Object {
          // Drop individual malformed entries cleanly.
        }
      }
    }
    return AudioPlaylist(
      id: id,
      name: name,
      createdAt: createdAt,
      updatedAt: updatedAt,
      revision: revision,
      items: items,
    );
  }
}

/// Immutable token capturing the state required for a revision-safe Undo.
class PlaylistUndoToken {
  const PlaylistUndoToken({
    required this.operation,
    required this.playlistId,
    required this.expectedPostRevision,
    required this.expectedStoreRevision,
    required this.description,
    this.previousPlaylist,
    this.previousIndex,
  });

  /// One of `create`, `duplicate`, `add`, `rename`, `delete`, `remove`, `clear`, `sort`, `move`, `replace`.
  final String operation;
  final String playlistId;
  final AudioPlaylist? previousPlaylist;
  final int? previousIndex;
  final int expectedPostRevision;
  final int expectedStoreRevision;
  final String description;
}

/// Structured outcome returned by atomic revision-safe playlist commands.
class PlaylistCommandResult {
  const PlaylistCommandResult({
    required this.ok,
    this.errorCode = '',
    this.message = '',
    this.playlistId,
    this.affectedCount = 0,
    this.skippedDuplicates = 0,
    this.newRevision = 0,
    this.undoToken,
  });

  final bool ok;
  final String errorCode;
  final String message;
  final String? playlistId;
  final int affectedCount;
  final int skippedDuplicates;
  final int newRevision;
  final PlaylistUndoToken? undoToken;
}

/// Persistent private store for named mixed audio playlists (`playlists.json`).
/// Schema `version: 2` with monotonic `storeRevision` & per-playlist `revision`.
/// Backwards compatible with legacy `version: 1` files (read as revision `0`).
class AudioPlaylistStore {
  AudioPlaylistStore(
    this.filePath, {
    this.maxPlaylists = maxAudioPlaylists,
    this.maxItemsPerPlaylist = maxAudioPlaylistItems,
    int Function()? clockSec,
  }) : _clockSec = clockSec ?? _nowEpochSec;

  final String filePath;
  final int maxPlaylists;
  final int maxItemsPerPlaylist;
  final int Function() _clockSec;
  final List<AudioPlaylist> _playlists = [];
  int _storeRevision = 0;

  String? lastError;

  List<AudioPlaylist> get playlists => List.unmodifiable(_playlists);
  int get storeRevision => _storeRevision;
  int get length => _playlists.length;
  bool get isEmpty => _playlists.isEmpty;

  AudioPlaylist? byId(String id) {
    for (final p in _playlists) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// Returns all playlists whose trimmed name matches [name] case-insensitively.
  List<AudioPlaylist> findByName(String name) {
    final norm = name.trim().toLowerCase();
    if (norm.isEmpty) return const [];
    return [
      for (final p in _playlists)
        if (p.name.trim().toLowerCase() == norm) p,
    ];
  }

  bool containsKey(String playlistId, String dedupeKey) {
    final pl = byId(playlistId);
    if (pl == null) return false;
    return pl.items.any((e) => e.dedupeKey == dedupeKey);
  }

  /// Reads disk state into a fresh tuple without touching in-memory fields.
  ({int storeRevision, List<AudioPlaylist> playlists}) _readFromDisk() {
    final raw = readRegularNoFollow(
      filePath,
      maxBytes: maxAudioPlaylistsFileBytes,
    );
    if (raw.trim().isEmpty) {
      return (storeRevision: 0, playlists: <AudioPlaylist>[]);
    }
    final decoded = jsonDecode(raw);
    final rev = decoded is Map
        ? _readNonNegInt(decoded['storeRevision'] ?? decoded['store_revision'])
        : 0;
    final list = decoded is Map ? decoded['playlists'] : decoded;
    final loaded = <AudioPlaylist>[];
    if (list is List) {
      final seen = <String>{};
      for (final entry in list) {
        if (loaded.length >= maxPlaylists) break;
        final pl = AudioPlaylist.fromJson(entry);
        if (pl != null && seen.add(pl.id)) {
          final cappedItems = pl.items.length > maxItemsPerPlaylist
              ? pl.items.sublist(0, maxItemsPerPlaylist)
              : pl.items;
          loaded.add(pl.copyWith(items: cappedItems));
        }
      }
    }
    return (storeRevision: rev, playlists: loaded);
  }

  /// Loads playlists from disk. Safe on missing or corrupt files.
  List<AudioPlaylist> load() {
    _playlists.clear();
    _storeRevision = 0;
    lastError = null;
    try {
      final disk = _readFromDisk();
      _storeRevision = disk.storeRevision;
      _playlists.addAll(disk.playlists);
    } on Object {
      // Keep empty list on unreadable or corrupt file.
    }
    return playlists;
  }

  String _encodeState(int storeRev, List<AudioPlaylist> list) => jsonEncode({
    'version': 2,
    'storeRevision': storeRev,
    'playlists': [for (final p in list) p.toJson()],
  });

  /// Runs a locked read-modify-write transaction on `playlists.json`.
  /// Reloads disk state under lock (if file exists), calls [mutate], checks
  /// serialized size, writes atomically with `0600`, and only publishes the new
  /// in-memory state after the atomic write succeeds.
  T _transact<T>(
    T Function(
      List<AudioPlaylist> draft,
      int currentStoreRev,
      void Function(int nextStoreRev) commit,
    ) mutate,
  ) {
    final parent = File(filePath).parent.path;
    makePrivateFolder(parent);
    return withFileLock('$filePath.lock', () {
      var diskRev = _storeRevision;
      List<AudioPlaylist> draft;
      if (File(filePath).existsSync()) {
        try {
          final disk = _readFromDisk();
          diskRev = disk.storeRevision > _storeRevision
              ? disk.storeRevision
              : _storeRevision;
          draft = List<AudioPlaylist>.from(disk.playlists);
        } on Object catch (e) {
          lastError = 'Could not read playlists file: $e';
          rethrow;
        }
      } else {
        draft = List<AudioPlaylist>.from(_playlists);
      }

      var shouldCommit = false;
      var nextRev = diskRev;
      final result = mutate(draft, diskRev, (rev) {
        shouldCommit = true;
        nextRev = rev;
      });
      if (!shouldCommit) return result;

      final payload = _encodeState(nextRev, draft);
      if (utf8.encode(payload).length > maxAudioPlaylistsFileBytes) {
        lastError = 'Playlists exceed 4 MiB limit';
        throw const FormatException('Playlists exceed 4 MiB limit');
      }
      atomicPrivateWrite(filePath, payload);
      _playlists
        ..clear()
        ..addAll(draft);
      _storeRevision = nextRev;
      lastError = null;
      return result;
    });
  }

  /// Atomically persists the current in-memory playlists with `0600` permissions.
  bool save() {
    try {
      final parent = File(filePath).parent.path;
      makePrivateFolder(parent);
      final payload = _encodeState(_storeRevision, _playlists);
      if (utf8.encode(payload).length > maxAudioPlaylistsFileBytes) {
        lastError = 'Playlists exceed 4 MiB limit';
        return false;
      }
      withFileLock('$filePath.lock', () {
        atomicPrivateWrite(filePath, payload);
      });
      lastError = null;
      return true;
    } on Object catch (e) {
      lastError = '$e';
      return false;
    }
  }

  /// Atomically creates a new playlist with initial deduplicated entries in ONE write.
  PlaylistCommandResult createWithEntries(
    String name,
    List<AudioPlaylistEntry> entries,
  ) {
    final cleaned = _cleanPlaylistName(name);
    if (cleaned.isEmpty) {
      return const PlaylistCommandResult(
        ok: false,
        errorCode: 'invalid_name',
        message: 'Playlist name is required.',
      );
    }
    try {
      return _transact((draft, rev, commit) {
        if (draft.length >= maxPlaylists) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'max_playlists',
            message: 'Playlist limit reached.',
          );
        }
        final validItems = <AudioPlaylistEntry>[];
        final seenIds = <String>{};
        final seenKeys = <String>{};
        var skipped = 0;
        for (final e in entries) {
          if (!e.isValid) continue;
          if (validItems.length >= maxItemsPerPlaylist) break;
          final entry = seenIds.contains(e.id) ? e.withFreshId() : e;
          if (seenKeys.contains(entry.dedupeKey)) {
            skipped++;
            continue;
          }
          seenIds.add(entry.id);
          seenKeys.add(entry.dedupeKey);
          validItems.add(entry);
        }
        final now = _clockSec();
        final nextRev = rev + 1;
        final pl = AudioPlaylist(
          id: _randomHexId('pl'),
          name: cleaned,
          createdAt: now,
          updatedAt: now,
          revision: nextRev,
          items: validItems,
        );
        draft.add(pl);
        commit(nextRev);
        return PlaylistCommandResult(
          ok: true,
          playlistId: pl.id,
          affectedCount: validItems.length,
          skippedDuplicates: skipped,
          newRevision: nextRev,
          undoToken: PlaylistUndoToken(
            operation: 'create',
            playlistId: pl.id,
            expectedPostRevision: nextRev,
            expectedStoreRevision: nextRev,
            description: 'Create "${pl.name}"',
          ),
        );
      });
    } on Object catch (e) {
      lastError = '$e';
      return PlaylistCommandResult(
        ok: false,
        errorCode: 'save_failed',
        message: '$e',
      );
    }
  }

  /// Atomically appends deduplicated [entries] to [playlistId] in ONE write.
  PlaylistCommandResult appendEntries(
    String playlistId,
    List<AudioPlaylistEntry> entries, {
    int? expectedRevision,
  }) {
    try {
      return _transact((draft, rev, commit) {
        final idx = draft.indexWhere((p) => p.id == playlistId);
        if (idx < 0) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'not_found',
            message: 'Playlist not found.',
          );
        }
        final prev = draft[idx];
        if (expectedRevision != null && prev.revision != expectedRevision) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'stale',
            message: 'Playlist changed in the meantime.',
          );
        }
        final remaining = maxItemsPerPlaylist - prev.items.length;
        if (remaining <= 0) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'max_items',
            message: 'Playlist is full.',
          );
        }
        final seenIds = {for (final e in prev.items) e.id};
        final seenKeys = {for (final e in prev.items) e.dedupeKey};
        final added = <AudioPlaylistEntry>[];
        var skipped = 0;
        for (final e in entries) {
          if (!e.isValid) continue;
          if (seenKeys.contains(e.dedupeKey)) {
            skipped++;
            continue;
          }
          if (added.length >= remaining) break;
          final entry = seenIds.contains(e.id) ? e.withFreshId() : e;
          seenIds.add(entry.id);
          seenKeys.add(entry.dedupeKey);
          added.add(entry);
        }
        if (added.isEmpty) {
          return PlaylistCommandResult(
            ok: false,
            errorCode: 'duplicate',
            message: 'All selected items are already in this playlist.',
            playlistId: prev.id,
            skippedDuplicates: skipped,
            newRevision: prev.revision,
          );
        }
        final nextRev = rev + 1;
        draft[idx] = prev.copyWith(
          updatedAt: _clockSec(),
          revision: nextRev,
          items: [...prev.items, ...added],
        );
        commit(nextRev);
        return PlaylistCommandResult(
          ok: true,
          playlistId: prev.id,
          affectedCount: added.length,
          skippedDuplicates: skipped,
          newRevision: nextRev,
          undoToken: PlaylistUndoToken(
            operation: 'add',
            playlistId: prev.id,
            previousPlaylist: prev,
            previousIndex: idx,
            expectedPostRevision: nextRev,
            expectedStoreRevision: nextRev,
            description: 'Add ${added.length} items to "${prev.name}"',
          ),
        );
      });
    } on Object catch (e) {
      lastError = '$e';
      return PlaylistCommandResult(
        ok: false,
        errorCode: 'save_failed',
        message: '$e',
      );
    }
  }

  /// Atomically duplicates [playlistId] under [newName] with fresh IDs.
  PlaylistCommandResult duplicatePlaylist(String playlistId, String newName) {
    final cleaned = _cleanPlaylistName(newName);
    if (cleaned.isEmpty) {
      return const PlaylistCommandResult(
        ok: false,
        errorCode: 'invalid_name',
        message: 'Playlist name is required.',
      );
    }
    try {
      return _transact((draft, rev, commit) {
        if (draft.length >= maxPlaylists) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'max_playlists',
            message: 'Playlist limit reached.',
          );
        }
        final src = draft.where((p) => p.id == playlistId).firstOrNull;
        if (src == null) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'not_found',
            message: 'Playlist not found.',
          );
        }
        final now = _clockSec();
        final nextRev = rev + 1;
        final copy = AudioPlaylist(
          id: _randomHexId('pl'),
          name: cleaned,
          createdAt: now,
          updatedAt: now,
          revision: nextRev,
          items: [for (final e in src.items) e.withFreshId(addedAt: now)],
        );
        draft.add(copy);
        commit(nextRev);
        return PlaylistCommandResult(
          ok: true,
          playlistId: copy.id,
          affectedCount: copy.items.length,
          newRevision: nextRev,
          undoToken: PlaylistUndoToken(
            operation: 'duplicate',
            playlistId: copy.id,
            expectedPostRevision: nextRev,
            expectedStoreRevision: nextRev,
            description: 'Duplicate "${src.name}" as "${copy.name}"',
          ),
        );
      });
    } on Object catch (e) {
      lastError = '$e';
      return PlaylistCommandResult(
        ok: false,
        errorCode: 'save_failed',
        message: '$e',
      );
    }
  }

  /// Atomically removes the exact entries matching [entryIds] from [playlistId].
  PlaylistCommandResult removeEntriesByIds(
    String playlistId,
    Set<String> entryIds, {
    int? expectedRevision,
  }) {
    if (entryIds.isEmpty) {
      return const PlaylistCommandResult(
        ok: false,
        errorCode: 'empty_selection',
        message: 'No items selected.',
      );
    }
    try {
      return _transact((draft, rev, commit) {
        final idx = draft.indexWhere((p) => p.id == playlistId);
        if (idx < 0) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'not_found',
            message: 'Playlist not found.',
          );
        }
        final prev = draft[idx];
        if (expectedRevision != null && prev.revision != expectedRevision) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'stale',
            message: 'Playlist changed in the meantime.',
          );
        }
        final kept = [
          for (final e in prev.items)
            if (!entryIds.contains(e.id)) e,
        ];
        final removedCount = prev.items.length - kept.length;
        if (removedCount == 0) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'not_found',
            message: 'No matching items found to remove.',
          );
        }
        final nextRev = rev + 1;
        draft[idx] = prev.copyWith(
          updatedAt: _clockSec(),
          revision: nextRev,
          items: kept,
        );
        commit(nextRev);
        return PlaylistCommandResult(
          ok: true,
          playlistId: prev.id,
          affectedCount: removedCount,
          newRevision: nextRev,
          undoToken: PlaylistUndoToken(
            operation: 'remove',
            playlistId: prev.id,
            previousPlaylist: prev,
            previousIndex: idx,
            expectedPostRevision: nextRev,
            expectedStoreRevision: nextRev,
            description: 'Remove $removedCount items from "${prev.name}"',
          ),
        );
      });
    } on Object catch (e) {
      lastError = '$e';
      return PlaylistCommandResult(
        ok: false,
        errorCode: 'save_failed',
        message: '$e',
      );
    }
  }

  /// Atomically removes all entries from [playlistId], preserving the playlist itself.
  PlaylistCommandResult clearPlaylist(
    String playlistId, {
    int? expectedRevision,
  }) {
    try {
      return _transact((draft, rev, commit) {
        final idx = draft.indexWhere((p) => p.id == playlistId);
        if (idx < 0) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'not_found',
            message: 'Playlist not found.',
          );
        }
        final prev = draft[idx];
        if (expectedRevision != null && prev.revision != expectedRevision) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'stale',
            message: 'Playlist changed in the meantime.',
          );
        }
        if (prev.items.isEmpty) {
          return PlaylistCommandResult(
            ok: true,
            playlistId: prev.id,
            affectedCount: 0,
            newRevision: prev.revision,
          );
        }
        final nextRev = rev + 1;
        draft[idx] = prev.copyWith(
          updatedAt: _clockSec(),
          revision: nextRev,
          items: const [],
        );
        commit(nextRev);
        return PlaylistCommandResult(
          ok: true,
          playlistId: prev.id,
          affectedCount: prev.items.length,
          newRevision: nextRev,
          undoToken: PlaylistUndoToken(
            operation: 'clear',
            playlistId: prev.id,
            previousPlaylist: prev,
            previousIndex: idx,
            expectedPostRevision: nextRev,
            expectedStoreRevision: nextRev,
            description: 'Clear "${prev.name}"',
          ),
        );
      });
    } on Object catch (e) {
      lastError = '$e';
      return PlaylistCommandResult(
        ok: false,
        errorCode: 'save_failed',
        message: '$e',
      );
    }
  }

  /// Creates a new empty playlist. Returns null if name is blank, limit hit, or save failed.
  AudioPlaylist? createPlaylist(String name) {
    final res = createWithEntries(name, const []);
    return res.ok && res.playlistId != null ? byId(res.playlistId!) : null;
  }

  /// Renames an existing playlist with revision-safe Undo token.
  PlaylistCommandResult renamePlaylistChecked(
    String id,
    String newName, {
    int? expectedRevision,
  }) {
    final cleaned = _cleanPlaylistName(newName);
    if (cleaned.isEmpty) {
      return const PlaylistCommandResult(
        ok: false,
        errorCode: 'invalid_name',
        message: 'Playlist name is required.',
      );
    }
    try {
      return _transact((draft, rev, commit) {
        final idx = draft.indexWhere((p) => p.id == id);
        if (idx < 0) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'not_found',
            message: 'Playlist not found.',
          );
        }
        final prev = draft[idx];
        if (expectedRevision != null && prev.revision != expectedRevision) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'stale',
            message: 'Playlist changed in the meantime.',
          );
        }
        if (prev.name == cleaned) {
          return PlaylistCommandResult(
            ok: true,
            playlistId: prev.id,
            newRevision: prev.revision,
          );
        }
        final nextRev = rev + 1;
        draft[idx] = prev.copyWith(
          name: cleaned,
          updatedAt: _clockSec(),
          revision: nextRev,
        );
        commit(nextRev);
        return PlaylistCommandResult(
          ok: true,
          playlistId: prev.id,
          affectedCount: 1,
          newRevision: nextRev,
          undoToken: PlaylistUndoToken(
            operation: 'rename',
            playlistId: prev.id,
            previousPlaylist: prev,
            previousIndex: idx,
            expectedPostRevision: nextRev,
            expectedStoreRevision: nextRev,
            description: 'Rename "${prev.name}" → "$cleaned"',
          ),
        );
      });
    } on Object catch (e) {
      lastError = '$e';
      return PlaylistCommandResult(
        ok: false,
        errorCode: 'save_failed',
        message: '$e',
      );
    }
  }

  /// Renames an existing playlist. Returns true on success.
  bool renamePlaylist(String id, String newName) =>
      renamePlaylistChecked(id, newName).ok;

  /// Deletes a playlist with revision-safe Undo token.
  PlaylistCommandResult deletePlaylistChecked(
    String id, {
    int? expectedRevision,
  }) {
    try {
      return _transact((draft, rev, commit) {
        final idx = draft.indexWhere((p) => p.id == id);
        if (idx < 0) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'not_found',
            message: 'Playlist not found.',
          );
        }
        final prev = draft[idx];
        if (expectedRevision != null && prev.revision != expectedRevision) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'stale',
            message: 'Playlist changed in the meantime.',
          );
        }
        draft.removeAt(idx);
        final nextRev = rev + 1;
        commit(nextRev);
        return PlaylistCommandResult(
          ok: true,
          playlistId: prev.id,
          affectedCount: 1,
          newRevision: nextRev,
          undoToken: PlaylistUndoToken(
            operation: 'delete',
            playlistId: prev.id,
            previousPlaylist: prev,
            previousIndex: idx,
            expectedPostRevision: nextRev,
            expectedStoreRevision: nextRev,
            description: 'Delete "${prev.name}"',
          ),
        );
      });
    } on Object catch (e) {
      lastError = '$e';
      return PlaylistCommandResult(
        ok: false,
        errorCode: 'save_failed',
        message: '$e',
      );
    }
  }

  /// Deletes a playlist and returns its snapshot & index for Undo.
  ({int index, AudioPlaylist playlist})? deletePlaylist(String id) {
    final res = deletePlaylistChecked(id);
    if (!res.ok || res.undoToken?.previousPlaylist == null) return null;
    return (
      index: res.undoToken!.previousIndex ?? _playlists.length,
      playlist: res.undoToken!.previousPlaylist!,
    );
  }

  /// Restores a deleted playlist (used for Undo).
  bool restorePlaylist(AudioPlaylist playlist, {int? index}) {
    try {
      return _transact((draft, rev, commit) {
        if (draft.length >= maxPlaylists) return false;
        if (draft.any((p) => p.id == playlist.id)) return false;
        final insertAt = (index ?? draft.length).clamp(0, draft.length);
        final nextRev = rev + 1;
        draft.insert(insertAt, playlist.copyWith(revision: nextRev));
        commit(nextRev);
        return true;
      });
    } on Object catch (e) {
      lastError = '$e';
      return false;
    }
  }

  /// Adds a podcast episode to [playlistId]. Returns false if duplicate, full, or invalid.
  bool addPodcastEpisode(String playlistId, AudioContribution contribution) {
    if (!isSafeStreamUrl(contribution.audioUrl)) return false;
    return addEntry(
      playlistId,
      AudioPlaylistEntry.podcastEpisode(contribution, addedAt: _clockSec()),
    );
  }

  /// Adds a streaming item to [playlistId]. Returns false if duplicate, full, or invalid.
  bool addStreamingItem(String playlistId, StreamingItem item) {
    if (!isSafeStreamingUri(item.uri)) return false;
    return addEntry(
      playlistId,
      AudioPlaylistEntry.streaming(item, addedAt: _clockSec()),
    );
  }

  /// Appends [entry] to [playlistId] if not a duplicate and within [maxItemsPerPlaylist].
  bool addEntry(String playlistId, AudioPlaylistEntry entry) =>
      appendEntries(playlistId, [entry]).ok;

  /// Removes [entryId] from [playlistId] and returns snapshot & index for Undo.
  ({int index, AudioPlaylistEntry entry})? removeEntry(
    String playlistId,
    String entryId,
  ) {
    final prev = byId(playlistId);
    if (prev == null) return null;
    final itemIdx = prev.items.indexWhere((e) => e.id == entryId);
    if (itemIdx < 0) return null;
    final removed = prev.items[itemIdx];
    final res = removeEntriesByIds(playlistId, {entryId});
    if (!res.ok) return null;
    return (index: itemIdx, entry: removed);
  }

  /// Re-inserts an entry at [index] (used for Undo).
  bool insertEntry(String playlistId, int index, AudioPlaylistEntry entry) {
    if (!entry.isValid) return false;
    try {
      return _transact((draft, rev, commit) {
        final idx = draft.indexWhere((p) => p.id == playlistId);
        if (idx < 0) return false;
        final prev = draft[idx];
        if (prev.items.length >= maxItemsPerPlaylist) return false;
        if (prev.items.any(
          (e) => e.id == entry.id || e.dedupeKey == entry.dedupeKey,
        )) {
          return false;
        }
        final nextItems = List<AudioPlaylistEntry>.from(prev.items);
        final insertAt = index.clamp(0, nextItems.length);
        nextItems.insert(insertAt, entry);
        final nextRev = rev + 1;
        draft[idx] = prev.copyWith(
          updatedAt: _clockSec(),
          revision: nextRev,
          items: nextItems,
        );
        commit(nextRev);
        return true;
      });
    } on Object catch (e) {
      lastError = '$e';
      return false;
    }
  }

  /// Moves an entry inside [playlistId] with revision-safe Undo token.
  PlaylistCommandResult moveEntryChecked(
    String playlistId,
    int oldIndex,
    int newIndex, {
    bool reorderableListViewSemantics = false,
    int? expectedRevision,
  }) {
    try {
      return _transact((draft, rev, commit) {
        final idx = draft.indexWhere((p) => p.id == playlistId);
        if (idx < 0) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'not_found',
            message: 'Playlist not found.',
          );
        }
        final prev = draft[idx];
        if (expectedRevision != null && prev.revision != expectedRevision) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'stale',
            message: 'Playlist changed in the meantime.',
          );
        }
        var target = newIndex;
        if (reorderableListViewSemantics && target > oldIndex) {
          target -= 1;
        }
        if (oldIndex < 0 ||
            oldIndex >= prev.items.length ||
            target < 0 ||
            target >= prev.items.length ||
            oldIndex == target) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'invalid_index',
            message: 'Invalid move position.',
          );
        }
        final nextItems = List<AudioPlaylistEntry>.from(prev.items);
        final moved = nextItems.removeAt(oldIndex);
        nextItems.insert(target, moved);
        final nextRev = rev + 1;
        draft[idx] = prev.copyWith(
          updatedAt: _clockSec(),
          revision: nextRev,
          items: nextItems,
        );
        commit(nextRev);
        return PlaylistCommandResult(
          ok: true,
          playlistId: prev.id,
          affectedCount: 1,
          newRevision: nextRev,
          undoToken: PlaylistUndoToken(
            operation: 'move',
            playlistId: prev.id,
            previousPlaylist: prev,
            previousIndex: idx,
            expectedPostRevision: nextRev,
            expectedStoreRevision: nextRev,
            description: 'Move "${moved.title}"',
          ),
        );
      });
    } on Object catch (e) {
      lastError = '$e';
      return PlaylistCommandResult(
        ok: false,
        errorCode: 'save_failed',
        message: '$e',
      );
    }
  }

  /// Moves an entry inside [playlistId].
  bool moveEntry(
    String playlistId,
    int oldIndex,
    int newIndex, {
    bool reorderableListViewSemantics = false,
  }) => moveEntryChecked(
    playlistId,
    oldIndex,
    newIndex,
    reorderableListViewSemantics: reorderableListViewSemantics,
  ).ok;

  /// Returns the entry immediately after [entryId] inside [playlistId], or null.
  AudioPlaylistEntry? nextAfter(String playlistId, String entryId) {
    final pl = byId(playlistId);
    if (pl == null) return null;
    final idx = pl.items.indexWhere((e) => e.id == entryId);
    if (idx < 0 || idx + 1 >= pl.items.length) return null;
    return pl.items[idx + 1];
  }

  /// Returns the entry immediately before [entryId] inside [playlistId], or null.
  AudioPlaylistEntry? previousBefore(String playlistId, String entryId) {
    final pl = byId(playlistId);
    if (pl == null) return null;
    final idx = pl.items.indexWhere((e) => e.id == entryId);
    if (idx <= 0) return null;
    return pl.items[idx - 1];
  }

  /// Sorts entries inside [playlistId] according to [order] (`podcasts_first`,
  /// `streaming_first`, `shortest_first`, `longest_first`, `title_asc`, `artist_asc`).
  /// Returns a [PlaylistCommandResult] with a revision-safe Undo token.
  PlaylistCommandResult sortEntriesChecked(
    String playlistId,
    String order, {
    int? expectedRevision,
  }) {
    if (!validAudioPlaylistSortOrders.contains(order)) {
      return const PlaylistCommandResult(
        ok: false,
        errorCode: 'invalid_order',
        message: 'Unknown sort order.',
      );
    }
    try {
      return _transact((draft, rev, commit) {
        final idx = draft.indexWhere((p) => p.id == playlistId);
        if (idx < 0) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'not_found',
            message: 'Playlist not found.',
          );
        }
        final prev = draft[idx];
        if (expectedRevision != null && prev.revision != expectedRevision) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'stale',
            message: 'Playlist changed in the meantime.',
          );
        }
        if (prev.items.length < 2) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'unchanged',
            message: 'Playlist already has fewer than 2 items.',
          );
        }
        final nextItems = List<AudioPlaylistEntry>.from(prev.items);
        final origIndex = {
          for (var i = 0; i < prev.items.length; i++) prev.items[i].id: i,
        };
        int cmpStable(AudioPlaylistEntry a, AudioPlaylistEntry b) =>
            (origIndex[a.id] ?? 0).compareTo(origIndex[b.id] ?? 0);

        switch (order) {
          case 'podcasts_first':
            nextItems.sort((a, b) {
              final ga = a.kind == AudioPlaylistEntryKind.podcastEpisode ? 0 : 1;
              final gb = b.kind == AudioPlaylistEntryKind.podcastEpisode ? 0 : 1;
              return ga != gb ? ga.compareTo(gb) : cmpStable(a, b);
            });
          case 'streaming_first':
            nextItems.sort((a, b) {
              final ga = a.kind == AudioPlaylistEntryKind.streaming ? 0 : 1;
              final gb = b.kind == AudioPlaylistEntryKind.streaming ? 0 : 1;
              return ga != gb ? ga.compareTo(gb) : cmpStable(a, b);
            });
          case 'shortest_first':
            nextItems.sort((a, b) {
              final da = (a.durationSec != null && a.durationSec! > 0)
                  ? a.durationSec!
                  : 1 << 30;
              final db = (b.durationSec != null && b.durationSec! > 0)
                  ? b.durationSec!
                  : 1 << 30;
              return da != db ? da.compareTo(db) : cmpStable(a, b);
            });
          case 'longest_first':
            nextItems.sort((a, b) {
              final da = (a.durationSec != null && a.durationSec! > 0)
                  ? a.durationSec!
                  : -1;
              final db = (b.durationSec != null && b.durationSec! > 0)
                  ? b.durationSec!
                  : -1;
              return da != db ? db.compareTo(da) : cmpStable(a, b);
            });
          case 'title_asc':
            nextItems.sort((a, b) {
              final c = a.title.trim().toLowerCase().compareTo(
                b.title.trim().toLowerCase(),
              );
              return c != 0 ? c : cmpStable(a, b);
            });
          case 'artist_asc':
            nextItems.sort((a, b) {
              final sa = a.subtitle.trim().toLowerCase();
              final sb = b.subtitle.trim().toLowerCase();
              if (sa.isEmpty != sb.isEmpty) return sa.isEmpty ? 1 : -1;
              final c = sa.compareTo(sb);
              return c != 0 ? c : cmpStable(a, b);
            });
        }

        var changed = false;
        for (var i = 0; i < prev.items.length; i++) {
          if (prev.items[i].id != nextItems[i].id) {
            changed = true;
            break;
          }
        }
        if (!changed) {
          return PlaylistCommandResult(
            ok: true,
            errorCode: 'unchanged',
            playlistId: prev.id,
            affectedCount: 0,
            newRevision: prev.revision,
          );
        }

        final nextRev = rev + 1;
        draft[idx] = prev.copyWith(
          updatedAt: _clockSec(),
          revision: nextRev,
          items: nextItems,
        );
        commit(nextRev);
        return PlaylistCommandResult(
          ok: true,
          playlistId: prev.id,
          affectedCount: nextItems.length,
          newRevision: nextRev,
          undoToken: PlaylistUndoToken(
            operation: 'sort',
            playlistId: prev.id,
            previousPlaylist: prev,
            previousIndex: idx,
            expectedPostRevision: nextRev,
            expectedStoreRevision: nextRev,
            description: 'Sort "${prev.name}"',
          ),
        );
      });
    } on Object catch (e) {
      lastError = '$e';
      return PlaylistCommandResult(
        ok: false,
        errorCode: 'save_failed',
        message: '$e',
      );
    }
  }

  /// Legacy helper returning previous entries snapshot for Undo.
  List<AudioPlaylistEntry>? sortEntries(String playlistId, String order) {
    final res = sortEntriesChecked(playlistId, order);
    if (!res.ok) return null;
    return res.undoToken?.previousPlaylist?.items;
  }

  /// Replaces the full entry list of [playlistId] (bumping revision).
  bool replaceEntries(String playlistId, List<AudioPlaylistEntry> entries) {
    try {
      return _transact((draft, rev, commit) {
        final idx = draft.indexWhere((p) => p.id == playlistId);
        if (idx < 0) return false;
        final prev = draft[idx];
        final capped = entries.length > maxItemsPerPlaylist
            ? entries.sublist(0, maxItemsPerPlaylist)
            : entries;
        final nextRev = rev + 1;
        draft[idx] = prev.copyWith(
          updatedAt: _clockSec(),
          revision: nextRev,
          items: capped,
        );
        commit(nextRev);
        return true;
      });
    } on Object catch (e) {
      lastError = '$e';
      return false;
    }
  }

  /// Reverts the mutation represented by [token] ONLY if the playlist (or store,
  /// for delete Undo) has not been modified since that mutation.
  PlaylistCommandResult undo(PlaylistUndoToken token) {
    try {
      return _transact((draft, rev, commit) {
        if (token.operation == 'create' || token.operation == 'duplicate') {
          final idx = draft.indexWhere((p) => p.id == token.playlistId);
          if (idx < 0) {
            return const PlaylistCommandResult(
              ok: false,
              errorCode: 'missing',
              message: 'Playlist no longer exists.',
            );
          }
          if (draft[idx].revision != token.expectedPostRevision) {
            return const PlaylistCommandResult(
              ok: false,
              errorCode: 'stale',
              message:
                  'Cannot undo: this playlist was changed in the meantime.',
            );
          }
          final removed = draft.removeAt(idx);
          final nextRev = rev + 1;
          commit(nextRev);
          return PlaylistCommandResult(
            ok: true,
            playlistId: removed.id,
            affectedCount: 1,
            newRevision: nextRev,
          );
        }

        if (token.operation == 'delete') {
          final prev = token.previousPlaylist;
          if (prev == null) {
            return const PlaylistCommandResult(
              ok: false,
              errorCode: 'invalid_token',
              message: 'Cannot undo this action.',
            );
          }
          if (draft.any((p) => p.id == token.playlistId) ||
              rev != token.expectedStoreRevision) {
            return const PlaylistCommandResult(
              ok: false,
              errorCode: 'stale',
              message:
                  'Cannot undo: playlists were changed in the meantime.',
            );
          }
          if (draft.length >= maxPlaylists) {
            return const PlaylistCommandResult(
              ok: false,
              errorCode: 'max_playlists',
              message: 'Playlist limit reached.',
            );
          }
          final insertAt = (token.previousIndex ?? draft.length).clamp(
            0,
            draft.length,
          );
          final nextRev = rev + 1;
          draft.insert(insertAt, prev.copyWith(revision: nextRev));
          commit(nextRev);
          return PlaylistCommandResult(
            ok: true,
            playlistId: prev.id,
            affectedCount: 1,
            newRevision: nextRev,
          );
        }

        // add, rename, remove, clear, sort, move
        final prev = token.previousPlaylist;
        if (prev == null) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'invalid_token',
            message: 'Cannot undo this action.',
          );
        }
        final idx = draft.indexWhere((p) => p.id == token.playlistId);
        if (idx < 0) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'missing',
            message: 'Playlist no longer exists.',
          );
        }
        if (draft[idx].revision != token.expectedPostRevision) {
          return const PlaylistCommandResult(
            ok: false,
            errorCode: 'stale',
            message:
                'Cannot undo: this playlist was changed in the meantime.',
          );
        }
        final nextRev = rev + 1;
        draft[idx] = prev.copyWith(revision: nextRev);
        commit(nextRev);
        return PlaylistCommandResult(
          ok: true,
          playlistId: prev.id,
          affectedCount: 1,
          newRevision: nextRev,
        );
      });
    } on Object catch (e) {
      lastError = '$e';
      return PlaylistCommandResult(
        ok: false,
        errorCode: 'save_failed',
        message: '$e',
      );
    }
  }
}
