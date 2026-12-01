import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

/// Compact station avatar: a crisp radio icon (no remote logos are loaded).
class StationBadge extends StatelessWidget {
  const StationBadge({
    super.key,
    required this.station,
    this.size = 36,
    this.active = false,
  });

  final RadioStation station;
  final double size;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = active
        ? scheme.primary.withValues(alpha: 0.18)
        : scheme.surfaceContainerHighest;
    final borderColor = active ? scheme.primary : scheme.outlineVariant;

    Widget fallback() => Center(
          child: Icon(
            active ? Icons.graphic_eq : Icons.radio_rounded,
            size: size * 0.52,
            color: active ? scheme.primary : scheme.onSurfaceVariant,
          ),
        );

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(size * 0.24),
        border: Border.all(color: borderColor, width: active ? 1.5 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      // Station logos are not downloaded: their addresses come from a public directory anyone
      // can edit (Image.network would follow redirects into the local network, unbounded).
      child: fallback(),
    );
  }
}
