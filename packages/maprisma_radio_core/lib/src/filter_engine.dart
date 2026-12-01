import 'categories.dart';
import 'station.dart';

/// Unified filter state shared by the 3D globe and station list drawer.
class StationFilterState {
  const StationFilterState({
    this.category = RadioCategory.all,
    this.query = '',
  });

  final RadioCategory category;
  final String query;

  bool get isActive =>
      category != RadioCategory.all || query.trim().isNotEmpty;

  StationFilterState copyWith({
    RadioCategory? category,
    String? query,
  }) =>
      StationFilterState(
        category: category ?? this.category,
        query: query ?? this.query,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is StationFilterState &&
          other.category == category &&
          other.query == query);

  @override
  int get hashCode => Object.hash(category, query);
}

/// Applies [filter] across [stations] using category bitmask + multi-token accent-folded search.
List<RadioStation> filterStations(
  Iterable<RadioStation> stations,
  StationFilterState filter,
) {
  final normalized = normalizeSearchText(filter.query);
  final tokens = normalized.isEmpty
      ? const <String>[]
      : normalized
          .split(RegExp(r'\s+'))
          .where((t) => t.isNotEmpty)
          .toList();

  final results = <RadioStation>[];
  for (final s in stations) {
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
