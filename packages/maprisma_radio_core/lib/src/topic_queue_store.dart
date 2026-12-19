import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart';

import 'podcasts.dart' show podcastProgressKey;
import 'topic_search.dart';

/// Persistent watchlist / playback queue for on-demand topic audio contributions.
///
/// Stored atomically in `$XDG_CONFIG_HOME/maprisma-radio/topic_queue.json`, capped at [maxItems].
class TopicQueueStore {
  TopicQueueStore(this.filePath, {this.maxItems = 100});

  final String filePath;
  final int maxItems;
  final List<AudioContribution> _items = [];

  List<AudioContribution> get items => List.unmodifiable(_items);
  int get length => _items.length;
  bool get isEmpty => _items.isEmpty;

  bool contains(String id) => _items.any((c) => c.id == id);

  int indexOf(String id) => _items.indexWhere((c) => c.id == id);

  /// Returns the contribution immediately following [id] (or [progressKey])
  /// in the queue, or null.
  AudioContribution? nextAfter(String id, {String? progressKey}) {
    var idx = indexOf(id);
    if (idx < 0 && progressKey != null && progressKey.isNotEmpty) {
      idx = _items.indexWhere((c) => podcastProgressKey(c) == progressKey);
    }
    if (idx < 0 || idx + 1 >= _items.length) return null;
    return _items[idx + 1];
  }

  /// Returns the contribution immediately preceding [id] (or [progressKey])
  /// in the queue, or null.
  AudioContribution? previousBefore(String id, {String? progressKey}) {
    var idx = indexOf(id);
    if (idx < 0 && progressKey != null && progressKey.isNotEmpty) {
      idx = _items.indexWhere((c) => podcastProgressKey(c) == progressKey);
    }
    if (idx <= 0) return null;
    return _items[idx - 1];
  }

  /// Reorders an item inside the queue (Flutter ReorderableListView semantics).
  void reorder(int oldIndex, int newIndex) {
    if (newIndex > oldIndex) newIndex -= 1;
    if (oldIndex < 0 ||
        oldIndex >= _items.length ||
        newIndex < 0 ||
        newIndex >= _items.length ||
        oldIndex == newIndex) {
      return;
    }
    final moved = _items.removeAt(oldIndex);
    _items.insert(newIndex, moved);
    save();
  }

  /// Loads queued contributions from disk. Safe on missing or corrupt files.
  List<AudioContribution> load() {
    _items.clear();
    try {
      final raw = readRegularNoFollow(filePath);
      if (raw.trim().isEmpty) return items;
      final decoded = jsonDecode(raw);
      final list = decoded is Map ? decoded['items'] : decoded;
      if (list is List) {
        final seen = <String>{};
        for (final entry in list) {
          if (_items.length >= maxItems) break;
          if (entry is Map) {
            try {
              final item = AudioContribution.fromJson(
                Map<String, dynamic>.from(entry),
              );
              if (item != null && seen.add(item.id)) {
                _items.add(item);
              }
            } on Object {
              // Skip individual malformed entries without losing the rest.
            }
          }
        }
      }
    } on Object {
      // Keep empty queue on unreadable or corrupt file.
    }
    return items;
  }

  /// Saves current queue atomically with a file lock.
  void save() {
    try {
      final parent = File(filePath).parent.path;
      makePrivateFolder(parent);
      final payload = jsonEncode({
        'version': 1,
        'items': [for (final c in _items) c.toJson()],
      });
      withFileLock('$filePath.lock', () {
        atomicPrivateWrite(filePath, payload);
      });
    } on Object {
      // Never crash UI on transient disk write failure.
    }
  }

  /// Appends [contribution] to the queue if not already present. Returns true if added.
  bool add(AudioContribution contribution) {
    if (contains(contribution.id)) return false;
    if (_items.any((c) => c.audioUrl == contribution.audioUrl)) return false;
    _items.add(contribution);
    if (_items.length > maxItems) {
      _items.removeRange(0, _items.length - maxItems);
    }
    save();
    return true;
  }

  /// Removes a queued item by [id]. Returns true if removed.
  bool remove(String id) {
    final idx = indexOf(id);
    if (idx < 0) return false;
    _items.removeAt(idx);
    save();
    return true;
  }

  /// Toggles membership in the queue. Returns `true` if now queued, `false` if removed.
  bool toggle(AudioContribution contribution) {
    if (contains(contribution.id)) {
      remove(contribution.id);
      return false;
    }
    return add(contribution);
  }

  /// Appends [contributions] without evicting any existing queued items.
  /// Stops once [maxItems] is reached and returns the exact IDs newly added
  /// (used for safe Undo of a planned listening session).
  List<String> addBatchNonEvicting(Iterable<AudioContribution> contributions) {
    final addedIds = <String>[];
    for (final c in contributions) {
      if (_items.length >= maxItems) break;
      if (contains(c.id)) continue;
      if (_items.any((e) => e.audioUrl == c.audioUrl)) continue;
      _items.add(c);
      addedIds.add(c.id);
    }
    if (addedIds.isNotEmpty) save();
    return addedIds;
  }

  /// Removes only the items whose IDs are in [ids] (for safe batch Undo).
  int removeIds(Iterable<String> ids) {
    final set = ids.toSet();
    if (set.isEmpty) return 0;
    final before = _items.length;
    _items.removeWhere((c) => set.contains(c.id));
    final removed = before - _items.length;
    if (removed > 0) save();
    return removed;
  }

  /// Clears all items from the queue and returns a snapshot for Undo.
  List<AudioContribution> clearWithSnapshot() {
    if (_items.isEmpty) return const [];
    final snapshot = List<AudioContribution>.from(_items);
    _items.clear();
    save();
    return snapshot;
  }

  /// Restores missing snapshot items at the front while keeping any items
  /// added after Clear (deduped by ID and capped at [maxItems]). When the
  /// merged queue exceeds [maxItems], newly added entries are preserved first
  /// and snapshot items fill the remaining budget.
  void restoreAll(Iterable<AudioContribution> items) {
    final existing = List<AudioContribution>.from(_items);
    final newUnique = <AudioContribution>[];
    final seen = <String>{};
    for (final c in existing) {
      if (newUnique.length >= maxItems) break;
      if (seen.add(c.id)) {
        newUnique.add(c);
      }
    }
    final budget = (maxItems - newUnique.length).clamp(0, maxItems);
    final restored = <AudioContribution>[];
    for (final c in items) {
      if (restored.length >= budget) break;
      if (seen.add(c.id)) {
        restored.add(c);
      }
    }
    _items
      ..clear()
      ..addAll(restored)
      ..addAll(newUnique);
    save();
  }

  /// Clears all items from the queue.
  void clear() {
    if (_items.isEmpty) return;
    _items.clear();
    save();
  }
}
