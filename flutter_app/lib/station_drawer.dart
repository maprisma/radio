import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'radio_model.dart';
import 'station_badge.dart';
import 'station_menu.dart';
import 'theme.dart';

/// Collapsible right-hand station drawer for clicked globe clusters, category lists, or search results.
class StationDrawer extends StatelessWidget {
  const StationDrawer({
    super.key,
    required this.model,
    required this.onPlayAndFly,
    this.onFlyOnly,
    required this.menu,
    this.onToggleFavorite,
    this.onSortChanged,
    this.onResetFilters,
    this.onClose,
    required this.onClearCluster,
    this.width = 332,
  });

  final RadioModel model;
  final void Function(RadioStation station) onPlayAndFly;
  final void Function(RadioStation station)? onFlyOnly;
  final StationMenuActions menu;
  final void Function(RadioStation station)? onToggleFavorite;
  final void Function(StationSortMode mode)? onSortChanged;
  final VoidCallback? onResetFilters;
  final VoidCallback? onClose;
  final VoidCallback onClearCluster;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final cluster = model.selectedCluster;
    final stations = model.drawerStations;
    final activeUuid = model.playback.station?.uuid;
    final isPlaying = model.playback.isActive;

    final headerTitle = cluster != null
        ? cluster.title
        : (model.filter.query.trim().isNotEmpty
              ? trf('Results for "{0}"', [model.filter.query.trim()])
              : (model.filter.continentId != null
                    ? tr(viewTabFromId(model.filter.continentId).labelKey)
                    : (model.filter.category == RadioCategory.all
                          ? tr('World Stations')
                          : tr(model.filter.category.labelKey))));

    return Container(
      width: width,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(radii.radius),
        border: Border.all(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
            child: Row(
              children: [
                if (cluster != null)
                  IconButton(
                    tooltip: tr('Back to all stations'),
                    visualDensity: VisualDensity.compact,
                    iconSize: 18,
                    onPressed: onClearCluster,
                    icon: const Icon(Icons.arrow_back_rounded),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(right: 8, left: 2),
                    child: Icon(
                      Icons.podcasts_rounded,
                      size: 18,
                      color: scheme.primary,
                    ),
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        headerTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        trf('{0} stations', [stations.length]),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (model.remoteSearching || model.loadingCatalog)
                  const Padding(
                    padding: EdgeInsets.only(right: 6),
                    child: SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                if (onClose != null)
                  IconButton(
                    tooltip: tr('Close station list'),
                    visualDensity: VisualDensity.compact,
                    iconSize: 18,
                    onPressed: onClose,
                    icon: const Icon(Icons.close_rounded),
                  ),
              ],
            ),
          ),
          // Compact sort + quality filter bar
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
            child: Row(
              children: [
                Expanded(
                  child: PopupMenuButton<StationSortMode>(
                    key: const ValueKey('drawer-sort'),
                    tooltip: tr('Sort station list'),
                    initialValue: model.sortMode,
                    onSelected: (m) {
                      if (onSortChanged != null) {
                        onSortChanged!(m);
                      } else {
                        model.setSortMode(m);
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: StationSortMode.popular,
                        child: Text(tr('Popular')),
                      ),
                      PopupMenuItem(
                        value: StationSortMode.bitrate,
                        child: Text(tr('Bitrate')),
                      ),
                      PopupMenuItem(
                        value: StationSortMode.name,
                        child: Text(tr('A–Z')),
                      ),
                      PopupMenuItem(
                        value: StationSortMode.nearest,
                        child: Text(tr('Nearest')),
                      ),
                    ],
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(radii.control),
                        border: Border.all(color: scheme.outlineVariant),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.sort_rounded,
                            size: 14,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              switch (model.sortMode) {
                                StationSortMode.popular => tr('Popular'),
                                StationSortMode.bitrate => tr('Bitrate'),
                                StationSortMode.name => tr('A–Z'),
                                StationSortMode.nearest => tr('Nearest'),
                              },
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const Icon(Icons.arrow_drop_down_rounded, size: 16),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 5),
                Tooltip(
                  message: tr('HD audio only (≥ 128 kbps)'),
                  child: FilterChip(
                    key: const ValueKey('drawer-hd-chip'),
                    selected: model.filter.hdOnly,
                    showCheckmark: false,
                    label: const Text('HD'),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    onSelected: model.setHdOnly,
                  ),
                ),
                const SizedBox(width: 4),
                Tooltip(
                  message: tr(
                    'Exact GPS coordinates only (hide country estimates)',
                  ),
                  child: FilterChip(
                    key: const ValueKey('drawer-gps-chip'),
                    selected: model.filter.exactGeoOnly,
                    showCheckmark: false,
                    label: const Text('GPS'),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    onSelected: model.setExactGeoOnly,
                  ),
                ),
              ],
            ),
          ),
          if (cluster == null && model.filter.isActive)
            Padding(
              key: const ValueKey('drawer-active-filters'),
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        if (model.filter.continentId != null)
                          _FilterSummaryTag(
                            label: tr(
                              viewTabFromId(model.filter.continentId).labelKey,
                            ),
                          ),
                        if (model.filter.category != RadioCategory.all)
                          _FilterSummaryTag(
                            label: tr(model.filter.category.labelKey),
                          ),
                        if (model.filter.query.trim().isNotEmpty)
                          _FilterSummaryTag(
                            label: '"${model.filter.query.trim()}"',
                          ),
                        if (model.filter.hdOnly)
                          const _FilterSummaryTag(label: 'HD'),
                        if (model.filter.exactGeoOnly)
                          const _FilterSummaryTag(label: 'GPS'),
                      ],
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('drawer-clear-filters-chip'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: onResetFilters ?? model.clearFilters,
                    child: Text(tr('Reset')),
                  ),
                ],
              ),
            ),
          Divider(height: 1, color: scheme.outlineVariant),
          Expanded(
            child: stations.isEmpty
                ? Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (model.remoteSearching) ...[
                            const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              tr('Searching Radio Browser…'),
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ] else ...[
                            Icon(
                              Icons.travel_explore_rounded,
                              size: 36,
                              color: scheme.onSurfaceVariant.withValues(
                                alpha: 0.6,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              tr('No stations found'),
                              style: theme.textTheme.titleSmall,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              tr(
                                'Try a different search term or choose another category.',
                              ),
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            if (model.filter.isActive) ...[
                              const SizedBox(height: 12),
                              OutlinedButton(
                                key: const ValueKey('drawer-reset-filters'),
                                onPressed: onResetFilters ?? model.clearFilters,
                                child: Text(tr('Reset filters')),
                              ),
                            ],
                          ],
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    itemCount: stations.length,
                    itemExtent: 68,
                    itemBuilder: (ctx, i) {
                      final st = stations[i];
                      final active = isPlaying && activeUuid == st.uuid;
                      final fav = model.isFavorite(st.uuid);
                      return _StationRow(
                        station: st,
                        active: active,
                        favorite: fav,
                        onTap: () => onPlayAndFly(st),
                        menu: menu,
                        onToggleFavorite: () {
                          if (onToggleFavorite != null) {
                            onToggleFavorite!(st);
                          } else {
                            model.toggleFavorite(st);
                          }
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _StationRow extends StatelessWidget {
  const _StationRow({
    required this.station,
    required this.active,
    required this.favorite,
    required this.onTap,
    required this.menu,
    required this.onToggleFavorite,
  });

  final RadioStation station;
  final bool active;
  final bool favorite;
  final VoidCallback onTap;
  final StationMenuActions menu;
  final VoidCallback onToggleFavorite;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final subtitleParts = <String>[
      if (station.locationLabel.isNotEmpty) station.locationLabel,
      if (station.qualityLabel.isNotEmpty) station.qualityLabel,
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Material(
        color: active
            ? scheme.primary.withValues(alpha: 0.14)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(radii.control),
        child: InkWell(
          borderRadius: BorderRadius.circular(radii.control),
          onTap: onTap,
          onSecondaryTapUp: (d) =>
              showStationContextMenu(context, d.globalPosition, station, menu),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                StationBadge(station: station, size: 38, active: active),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        station.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: active
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: active
                              ? accentText(context)
                              : scheme.onSurface,
                        ),
                      ),
                      if (subtitleParts.isNotEmpty)
                        Text(
                          subtitleParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      if (station.tags.isNotEmpty)
                        Text(
                          station.tags.take(3).join(', '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.78,
                            ),
                            fontSize: 10.5,
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: favorite
                      ? tr('Remove from favorites')
                      : tr('Add to favorites'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 20,
                  onPressed: onToggleFavorite,
                  icon: Icon(
                    favorite ? Icons.star_rounded : Icons.star_outline_rounded,
                    color: favorite
                        ? scheme.primary
                        : scheme.onSurfaceVariant.withValues(alpha: 0.8),
                  ),
                ),
                StationMenuButton(
                  station: station,
                  actions: menu,
                  iconSize: 18,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FilterSummaryTag extends StatelessWidget {
  const _FilterSummaryTag({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: accentText(context),
        ),
      ),
    );
  }
}
