import 'categories.dart';
import 'continents.dart';
import 'globe_math.dart';
import 'station.dart';

enum StationSortMode { popular, bitrate, name, nearest }

/// Unified filter state shared by the 3D globe, OpenStreetMap map, and station list drawer.
class StationFilterState {
  const StationFilterState({
    this.category = RadioCategory.all,
    this.query = '',
    this.continentId,
    this.hdOnly = false,
    this.exactGeoOnly = false,
  });

  final RadioCategory category;
  final String query;

  /// Optional continent id (`europe`, `north_america`, etc.), ignored while searching globally.
  final String? continentId;
  final bool hdOnly;
  final bool exactGeoOnly;

  bool get isActive =>
      category != RadioCategory.all ||
      query.trim().isNotEmpty ||
      hdOnly ||
      exactGeoOnly ||
      (continentId != null && continentViewIds.contains(continentId));

  StationFilterState copyWith({
    RadioCategory? category,
    String? query,
    String? continentId,
    bool clearContinent = false,
    bool? hdOnly,
    bool? exactGeoOnly,
  }) => StationFilterState(
    category: category ?? this.category,
    query: query ?? this.query,
    continentId: clearContinent ? null : (continentId ?? this.continentId),
    hdOnly: hdOnly ?? this.hdOnly,
    exactGeoOnly: exactGeoOnly ?? this.exactGeoOnly,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is StationFilterState &&
          other.category == category &&
          other.query == query &&
          other.continentId == continentId &&
          other.hdOnly == hdOnly &&
          other.exactGeoOnly == exactGeoOnly);

  @override
  int get hashCode =>
      Object.hash(category, query, continentId, hdOnly, exactGeoOnly);
}

/// Applies [filter] across [stations] using category bitmask, continent table,
/// quality/GPS toggles, and multi-token accent-folded search.
List<RadioStation> filterStations(
  Iterable<RadioStation> stations,
  StationFilterState filter,
) {
  final normalized = normalizeSearchText(filter.query);
  final tokens = normalized.isEmpty
      ? const <String>[]
      : normalized.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
  // Search always spans the entire world so picking a result can jump across continents.
  final activeContinent =
      tokens.isEmpty &&
          filter.continentId != null &&
          continentViewIds.contains(filter.continentId)
      ? filter.continentId
      : null;

  final results = <RadioStation>[];
  for (final s in stations) {
    if (activeContinent != null && s.continent != activeContinent) continue;
    if (!s.matchesCategory(filter.category)) continue;
    if (filter.hdOnly && s.bitrate < 128) continue;
    if (filter.exactGeoOnly && (!s.hasValidGeo || s.estimatedGeo)) continue;
    if (tokens.isNotEmpty) {
      final hay = s.searchIndex;
      var matched = true;
      for (final token in tokens) {
        if (!hay.contains(token)) {
          matched = false;
          break;
        }
      }
      if (!matched) continue;
    }
    results.add(s);
  }
  return results;
}

/// Sorts [stations] according to [mode] (with optional map/globe center for `nearest`).
List<RadioStation> sortStations(
  Iterable<RadioStation> stations,
  StationSortMode mode, {
  double? centerLat,
  double? centerLon,
}) {
  final out = List<RadioStation>.from(stations);
  switch (mode) {
    case StationSortMode.bitrate:
      out.sort((a, b) {
        final br = b.bitrate.compareTo(a.bitrate);
        if (br != 0) return br;
        final v = b.votes.compareTo(a.votes);
        if (v != 0) return v;
        return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
      });
    case StationSortMode.name:
      out.sort((a, b) {
        final n = a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
        if (n != 0) return n;
        return b.votes.compareTo(a.votes);
      });
    case StationSortMode.nearest:
      if (centerLat != null && centerLon != null) {
        out.sort((a, b) {
          final da = a.hasValidGeo
              ? haversineKm(centerLat, centerLon, a.lat!, a.lon!)
              : 1e9;
          final db = b.hasValidGeo
              ? haversineKm(centerLat, centerLon, b.lat!, b.lon!)
              : 1e9;
          final d = da.compareTo(db);
          if (d != 0) return d;
          return b.votes.compareTo(a.votes);
        });
      } else {
        out.sort((a, b) => b.votes.compareTo(a.votes));
      }
    case StationSortMode.popular:
      out.sort((a, b) {
        final v = b.votes.compareTo(a.votes);
        if (v != 0) return v;
        final c = b.clickCount.compareTo(a.clickCount);
        if (c != 0) return c;
        return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
      });
  }
  return out;
}
