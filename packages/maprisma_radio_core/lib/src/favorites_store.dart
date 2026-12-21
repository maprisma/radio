import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart';

import 'categories.dart';
import 'podcasts.dart';
import 'station.dart';

/// Imports stop here; the favorites file stays far below its read cap.
const int maxFavorites = 2000;

/// Persistent, ordered, searchable favorites store saved atomically to JSON.
///
/// Stores full station snapshots so favorites survive offline use and API changes,
/// and supports custom user nicknames, drag-to-reorder, and undo restoration.
class FavoritesStore {
  FavoritesStore(this.filePath);

  final String filePath;
  final List<RadioStation> _items = [];
  final List<PodcastShow> _podcasts = [];

  List<RadioStation> get items => List.unmodifiable(_items);
  List<PodcastShow> get podcasts => List.unmodifiable(_podcasts);
  int get length => _items.length;
  int get podcastLength => _podcasts.length;
  bool get isEmpty => _items.isEmpty && _podcasts.isEmpty;

  bool contains(String uuid) => _items.any((s) => s.uuid == uuid);

  bool containsPodcast(String showId) => _podcasts.any((p) => p.id == showId);

  int indexOf(String uuid) => _items.indexWhere((s) => s.uuid == uuid);

  int indexOfPodcast(String showId) =>
      _podcasts.indexWhere((p) => p.id == showId);

  RadioStation? byUuid(String uuid) {
    final idx = indexOf(uuid);
    return idx < 0 ? null : _items[idx];
  }

  PodcastShow? podcastById(String showId) {
    final idx = indexOfPodcast(showId);
    return idx < 0 ? null : _podcasts[idx];
  }

  /// Loads favorites from disk. Safe on missing/corrupt files.
  List<RadioStation> load() {
    _items.clear();
    _podcasts.clear();
    try {
      final raw = readRegularNoFollow(filePath, maxBytes: 4 * 1024 * 1024);
      if (raw.trim().isEmpty) return items;
      final decoded = jsonDecode(raw);
      final list = decoded is Map ? decoded['favorites'] : decoded;
      if (list is List) {
        final seen = <String>{};
        for (final entry in list) {
          if (_items.length >= maxFavorites) break;
          if (entry is Map) {
            final RadioStation? station;
            try {
              station = RadioStation.fromJson(Map<String, dynamic>.from(entry));
            } on Object {
              continue; // one bad entry never discards the others
            }
            if (station != null && seen.add(station.uuid)) {
              _items.add(station);
            }
          }
        }
      }
      final podList = decoded is Map ? decoded['podcasts'] : null;
      if (podList is List) {
        final seenPods = <String>{};
        for (final entry in podList) {
          if (_podcasts.length >= maxFavorites) break;
          final PodcastShow? show;
          try {
            show = PodcastShow.fromJson(entry);
          } on Object {
            continue;
          }
          if (show != null && seenPods.add(show.id)) {
            _podcasts.add(show);
          }
        }
      }
    } on Object {
      // Keep empty list on unreadable or corrupt file.
    }
    return items;
  }

  /// Saves current favorites atomically with a file lock.
  /// Write errors (read-only or full config folder) are swallowed like in the other stores,
  /// so they never escape the UI callbacks; the in-memory list stays current.
  void save() {
    try {
      final parent = File(filePath).parent.path;
      makePrivateFolder(parent);
      final payload = jsonEncode({
        'version': 1,
        'favorites': [for (final s in _items) s.toJson()],
        if (_podcasts.isNotEmpty)
          'podcasts': [for (final p in _podcasts) p.toJson()],
      });
      withFileLock('$filePath.lock', () {
        atomicPrivateWrite(filePath, payload);
      });
    } on Object {
      // Favorites write failure must not break the UI.
    }
  }

  /// Adds [station] to favorites if not present. Returns true if added.
  bool add(RadioStation station) {
    if (contains(station.uuid) || _items.length >= maxFavorites) return false;
    _items.add(station);
    save();
    return true;
  }

  /// Removes a favorite by [uuid]. Returns `(removedIndex, removedStation)` for Undo, or null.
  (int index, RadioStation station)? remove(String uuid) {
    final idx = indexOf(uuid);
    if (idx < 0) return null;
    final removed = _items.removeAt(idx);
    save();
    return (idx, removed);
  }

  /// Restores [station] at [index] (clamped), used for Undo after removal.
  void restoreAt(int index, RadioStation station) {
    if (contains(station.uuid) || _items.length >= maxFavorites) return;
    final clamped = index.clamp(0, _items.length);
    _items.insert(clamped, station);
    save();
  }

  /// Toggles favorite membership. Returns `true` if now favorited, `false` if removed.
  bool toggle(RadioStation station) {
    if (contains(station.uuid)) {
      remove(station.uuid);
      return false;
    }
    add(station);
    return true;
  }

  /// Reorders favorite from [oldIndex] to [newIndex] (Flutter `ReorderableListView` semantics).
  void reorder(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _items.length) return;
    var target = newIndex;
    if (target > oldIndex) target -= 1;
    target = target.clamp(0, _items.length - 1);
    if (oldIndex == target) return;
    final item = _items.removeAt(oldIndex);
    _items.insert(target, item);
    save();
  }

  /// Sets or clears a custom nickname for a favorite station.
  bool rename(String uuid, String? customName) {
    final idx = indexOf(uuid);
    if (idx < 0) return false;
    // cleaned before the empty check: a nickname of only control characters clears it
    final clean = cleanLabelText(customName ?? '');
    _items[idx] = _items[idx].copyWith(
      customName: clean.isEmpty ? null : clean,
      clearCustomName: clean.isEmpty,
    );
    save();
    return true;
  }

  /// Assigns or clears a mood collection/group tag on a favorite station.
  bool setGroup(String uuid, String? group) {
    final idx = indexOf(uuid);
    if (idx < 0) return false;
    final clipped = cleanLabelText(group ?? '', maxLength: 48);
    _items[idx] = _items[idx].copyWith(
      group: clipped.isEmpty ? null : clipped,
      clearGroup: clipped.isEmpty,
    );
    save();
    return true;
  }

  /// Distinct non-empty user group names in order of appearance.
  List<String> get groups {
    final seen = <String>[];
    for (final s in _items) {
      final g = s.group?.trim();
      if (g != null && g.isNotEmpty && !seen.contains(g)) {
        seen.add(g);
      }
    }
    return seen;
  }

  /// Adds stations not already present (by UUID or stream URL). Returns count added.
  int importStations(Iterable<RadioStation> stations) {
    final seenUuids = {for (final s in _items) s.uuid};
    final seenUrls = {for (final s in _items) s.streamUrl};
    var added = 0;
    for (final st in stations) {
      if (_items.length >= maxFavorites) break;
      if (seenUuids.contains(st.uuid) || seenUrls.contains(st.streamUrl)) {
        continue;
      }
      _items.add(st);
      seenUuids.add(st.uuid);
      seenUrls.add(st.streamUrl);
      added++;
    }
    if (added > 0) save();
    return added;
  }

  /// Filters favorites by a free-text query (matches name, nickname, country, tags).
  List<RadioStation> search(String query) {
    final normalized = normalizeSearchText(query);
    if (normalized.isEmpty) return items;
    final tokens = normalized
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    return [
      for (final s in _items)
        if (tokens.every((t) => s.searchIndex.contains(t))) s,
    ];
  }

  /// Adds a podcast [show] to favorites if not present. Returns true if added.
  bool addPodcast(PodcastShow show) {
    final clean = show.bounded();
    if (clean.title.isEmpty ||
        clean.feedUrl.isEmpty ||
        containsPodcast(clean.id) ||
        _podcasts.length >= maxFavorites) {
      return false;
    }
    _podcasts.add(clean);
    save();
    return true;
  }

  /// Removes a favorite podcast by [showId]. Returns `(index, show)` for Undo, or null.
  (int index, PodcastShow show)? removePodcast(String showId) {
    final idx = indexOfPodcast(showId);
    if (idx < 0) return null;
    final removed = _podcasts.removeAt(idx);
    save();
    return (idx, removed);
  }

  /// Restores [show] at [index] (clamped), used for Undo after removal.
  void restorePodcastAt(int index, PodcastShow show) {
    if (containsPodcast(show.id) || _podcasts.length >= maxFavorites) return;
    final clamped = index.clamp(0, _podcasts.length);
    _podcasts.insert(clamped, show);
    save();
  }

  /// Toggles favorite podcast membership. Returns `true` if now favorited.
  bool togglePodcast(PodcastShow show) {
    if (containsPodcast(show.id)) {
      removePodcast(show.id);
      return false;
    }
    return addPodcast(show);
  }

  /// Filters favorite podcasts by a free-text query (matches title, author, genres).
  List<PodcastShow> searchPodcasts(String query) {
    final normalized = normalizeSearchText(query);
    if (normalized.isEmpty) return podcasts;
    final tokens = normalized
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    return [
      for (final p in _podcasts)
        if (tokens.every(
          (t) => normalizeSearchText(
            '${p.title} ${p.author} ${p.genres.join(' ')}',
          ).contains(t),
        ))
          p,
    ];
  }
}
