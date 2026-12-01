import 'categories.dart';
import 'continents.dart';
import 'station.dart';

/// Unified filter state shared by the 3D globe, OpenStreetMap map, and station list drawer.
class StationFilterState {
  const StationFilterState({
    this.category = RadioCategory.all,
    this.query = '',
    this.continentId,
  });

  final RadioCategory category;
  final String query;

  /// Optional continent id (`europe`, `north_america`, etc.), ignored while searching globally.
  final String? continentId;

  bool get isActive =>
      category != RadioCategory.all ||
      query.trim().isNotEmpty ||
      (continentId != null && continentViewIds.contains(continentId));

  StationFilterState copyWith({
    RadioCategory? category,
    String? query,
    String? continentId,
    bool clearContinent = false,
  }) => StationFilterState(
    category: category ?? this.category,
    query: query ?? this.query,
    continentId: clearContinent ? null : (continentId ?? this.continentId),
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is StationFilterState &&
          other.category == category &&
          other.query == query &&
          other.continentId == continentId);

  @override
  int get hashCode => Object.hash(category, query, continentId);
}

/// Applies [filter] across [stations] using category bitmask, continent table,
/// and multi-token accent-folded search.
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
