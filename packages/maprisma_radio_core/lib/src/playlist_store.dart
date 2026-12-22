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
    final addedRaw = raw['added_at'];
    final addedAt = addedRaw is num && addedRaw.isFinite && addedRaw >= 0
        ? addedRaw.toInt()
        : 0;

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
    List<AudioPlaylistEntry> items = const [],
  }) : items = List.unmodifiable(items);

  final String id;
  final String name;
  final int createdAt;
  final int updatedAt;
  final List<AudioPlaylistEntry> items;

  AudioPlaylist copyWith({
    String? id,
    String? name,
    int? createdAt,
    int? updatedAt,
    List<AudioPlaylistEntry>? items,
  }) => AudioPlaylist(
    id: id ?? this.id,
    name: name ?? this.name,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    items: items ?? this.items,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'created_at': createdAt,
    'updated_at': updatedAt,
    'items': [for (final item in items) item.toJson()],
  };

  static AudioPlaylist? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'] is String ? (raw['id'] as String).trim() : '';
    final name = raw['name'] is String
        ? _cleanPlaylistName(raw['name'] as String)
        : '';
    if (id.isEmpty || name.isEmpty) return null;
    final createdRaw = raw['created_at'];
    final updatedRaw = raw['updated_at'];
    final createdAt = createdRaw is num && createdRaw.isFinite && createdRaw >= 0
        ? createdRaw.toInt()
        : 0;
    final updatedAt = updatedRaw is num && updatedRaw.isFinite && updatedRaw >= 0
        ? updatedRaw.toInt()
        : createdAt;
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
      items: items,
    );
  }
}

/// Persistent private store for named mixed audio playlists (`playlists.json`).
/// Schema is shared with Earth Radio Map (`version: 1`).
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

  String? lastError;

  List<AudioPlaylist> get playlists => List.unmodifiable(_playlists);
  int get length => _playlists.length;
  bool get isEmpty => _playlists.isEmpty;

  AudioPlaylist? byId(String id) {
    for (final p in _playlists) {
      if (p.id == id) return p;
    }
    return null;
  }

  bool containsKey(String playlistId, String dedupeKey) {
    final pl = byId(playlistId);
    if (pl == null) return false;
    return pl.items.any((e) => e.dedupeKey == dedupeKey);
  }

  /// Loads playlists from disk. Safe on missing or corrupt files.
  List<AudioPlaylist> load() {
    _playlists.clear();
    lastError = null;
    try {
      final raw = readRegularNoFollow(
        filePath,
        maxBytes: maxAudioPlaylistsFileBytes,
      );
      if (raw.trim().isEmpty) return playlists;
      final decoded = jsonDecode(raw);
      final list = decoded is Map ? decoded['playlists'] : decoded;
      if (list is List) {
        final seen = <String>{};
        for (final entry in list) {
          if (_playlists.length >= maxPlaylists) break;
          final pl = AudioPlaylist.fromJson(entry);
          if (pl != null && seen.add(pl.id)) {
            final cappedItems = pl.items.length > maxItemsPerPlaylist
                ? pl.items.sublist(0, maxItemsPerPlaylist)
                : pl.items;
            _playlists.add(pl.copyWith(items: cappedItems));
          }
        }
      }
    } on Object {
      // Keep empty list on unreadable or corrupt file.
    }
    return playlists;
  }

  /// Atomically persists playlists with `0600` permissions and file locking.
  bool save() {
    try {
      final parent = File(filePath).parent.path;
      makePrivateFolder(parent);
      final payload = jsonEncode({
        'version': 1,
        'playlists': [for (final p in _playlists) p.toJson()],
      });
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

  /// Creates a new empty playlist. Returns null if name is blank, limit hit, or save failed.
  AudioPlaylist? createPlaylist(String name) {
    final cleaned = _cleanPlaylistName(name);
    if (cleaned.isEmpty || _playlists.length >= maxPlaylists) return null;
    final now = _clockSec();
    final pl = AudioPlaylist(
      id: _randomHexId('pl'),
      name: cleaned,
      createdAt: now,
      updatedAt: now,
    );
    _playlists.add(pl);
    if (!save()) {
      _playlists.removeLast();
      return null;
    }
    return pl;
  }

  /// Renames an existing playlist. Returns true on success.
  bool renamePlaylist(String id, String newName) {
    final cleaned = _cleanPlaylistName(newName);
    if (cleaned.isEmpty) return false;
    final idx = _playlists.indexWhere((p) => p.id == id);
    if (idx < 0) return false;
    final prev = _playlists[idx];
    if (prev.name == cleaned) return true;
    _playlists[idx] = prev.copyWith(name: cleaned, updatedAt: _clockSec());
    if (!save()) {
      _playlists[idx] = prev;
      return false;
    }
    return true;
  }

  /// Deletes a playlist and returns its snapshot & index for Undo.
  ({int index, AudioPlaylist playlist})? deletePlaylist(String id) {
    final idx = _playlists.indexWhere((p) => p.id == id);
    if (idx < 0) return null;
    final removed = _playlists.removeAt(idx);
    if (!save()) {
      _playlists.insert(idx, removed);
      return null;
    }
    return (index: idx, playlist: removed);
  }

  /// Restores a deleted playlist (used for Undo).
  bool restorePlaylist(AudioPlaylist playlist, {int? index}) {
    if (_playlists.length >= maxPlaylists) return false;
    if (_playlists.any((p) => p.id == playlist.id)) return false;
    final insertAt = (index ?? _playlists.length).clamp(0, _playlists.length);
    _playlists.insert(insertAt, playlist);
    if (!save()) {
      _playlists.removeAt(insertAt);
      return false;
    }
    return true;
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
  bool addEntry(String playlistId, AudioPlaylistEntry entry) {
    final idx = _playlists.indexWhere((p) => p.id == playlistId);
    if (idx < 0) return false;
    final prev = _playlists[idx];
    if (prev.items.length >= maxItemsPerPlaylist) return false;
    if (prev.items.any(
      (e) => e.id == entry.id || e.dedupeKey == entry.dedupeKey,
    )) {
      return false;
    }
    _playlists[idx] = prev.copyWith(
      updatedAt: _clockSec(),
      items: [...prev.items, entry],
    );
    if (!save()) {
      _playlists[idx] = prev;
      return false;
    }
    return true;
  }

  /// Removes [entryId] from [playlistId] and returns snapshot & index for Undo.
  ({int index, AudioPlaylistEntry entry})? removeEntry(
    String playlistId,
    String entryId,
  ) {
    final idx = _playlists.indexWhere((p) => p.id == playlistId);
    if (idx < 0) return null;
    final prev = _playlists[idx];
    final itemIdx = prev.items.indexWhere((e) => e.id == entryId);
    if (itemIdx < 0) return null;
    final nextItems = List<AudioPlaylistEntry>.from(prev.items);
    final removed = nextItems.removeAt(itemIdx);
    _playlists[idx] = prev.copyWith(updatedAt: _clockSec(), items: nextItems);
    if (!save()) {
      _playlists[idx] = prev;
      return null;
    }
    return (index: itemIdx, entry: removed);
  }

  /// Re-inserts an entry at [index] (used for Undo).
  bool insertEntry(String playlistId, int index, AudioPlaylistEntry entry) {
    final idx = _playlists.indexWhere((p) => p.id == playlistId);
    if (idx < 0) return false;
    final prev = _playlists[idx];
    if (prev.items.length >= maxItemsPerPlaylist) return false;
    if (prev.items.any(
      (e) => e.id == entry.id || e.dedupeKey == entry.dedupeKey,
    )) {
      return false;
    }
    final nextItems = List<AudioPlaylistEntry>.from(prev.items);
    final insertAt = index.clamp(0, nextItems.length);
    nextItems.insert(insertAt, entry);
    _playlists[idx] = prev.copyWith(updatedAt: _clockSec(), items: nextItems);
    if (!save()) {
      _playlists[idx] = prev;
      return false;
    }
    return true;
  }

  /// Moves an entry inside [playlistId].
  /// When [reorderableListViewSemantics] is true, adjusts [newIndex] down by 1
  /// when [newIndex] > [oldIndex] (matching Flutter's ReorderableListView).
  bool moveEntry(
    String playlistId,
    int oldIndex,
    int newIndex, {
    bool reorderableListViewSemantics = false,
  }) {
    final idx = _playlists.indexWhere((p) => p.id == playlistId);
    if (idx < 0) return false;
    final prev = _playlists[idx];
    if (reorderableListViewSemantics && newIndex > oldIndex) {
      newIndex -= 1;
    }
    if (oldIndex < 0 ||
        oldIndex >= prev.items.length ||
        newIndex < 0 ||
        newIndex >= prev.items.length ||
        oldIndex == newIndex) {
      return false;
    }
    final nextItems = List<AudioPlaylistEntry>.from(prev.items);
    final moved = nextItems.removeAt(oldIndex);
    nextItems.insert(newIndex, moved);
    _playlists[idx] = prev.copyWith(updatedAt: _clockSec(), items: nextItems);
    if (!save()) {
      _playlists[idx] = prev;
      return false;
    }
    return true;
  }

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
  /// `streaming_first`, `shortest_first`, or `longest_first`).
  /// Returns the previous entry list snapshot for Undo, or null on failure.
  List<AudioPlaylistEntry>? sortEntries(String playlistId, String order) {
    final idx = _playlists.indexWhere((p) => p.id == playlistId);
    if (idx < 0) return null;
    final prev = _playlists[idx];
    if (prev.items.length < 2) return null;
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
          final da = a.durationSec ?? 0;
          final db = b.durationSec ?? 0;
          return da != db ? db.compareTo(da) : cmpStable(a, b);
        });
      default:
        return null;
    }

    _playlists[idx] = prev.copyWith(updatedAt: _clockSec(), items: nextItems);
    if (!save()) {
      _playlists[idx] = prev;
      return null;
    }
    return prev.items;
  }

  /// Replaces the full entry list of [playlistId] (used for Undo after sorting/removing).
  bool replaceEntries(String playlistId, List<AudioPlaylistEntry> entries) {
    final idx = _playlists.indexWhere((p) => p.id == playlistId);
    if (idx < 0) return false;
    final prev = _playlists[idx];
    final capped = entries.length > maxItemsPerPlaylist
        ? entries.sublist(0, maxItemsPerPlaylist)
        : entries;
    _playlists[idx] = prev.copyWith(updatedAt: _clockSec(), items: capped);
    if (!save()) {
      _playlists[idx] = prev;
      return false;
    }
    return true;
  }
}
