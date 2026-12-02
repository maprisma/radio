import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

/// A one-line row of chips/tabs that scrolls sideways when the window is too
/// narrow for it, and stays reachable with a plain mouse: the vertical wheel
/// scrolls it, the mouse can drag it, and arrow buttons appear at an edge
/// while items are hidden behind it.
class ScrollRow extends StatefulWidget {
  const ScrollRow({
    super.key,
    required this.height,
    required this.builder,
    this.fadeColor,
    this.keyPrefix,
  });

  final double height;

  /// Builds the horizontal scrollable; it must use the given controller.
  final Widget Function(BuildContext context, ScrollController controller)
  builder;

  /// Background the edge arrows fade into (defaults to the scaffold colour).
  final Color? fadeColor;

  /// Arrow keys become `$keyPrefix-scroll-left` / `-scroll-right`.
  final String? keyPrefix;

  @override
  State<ScrollRow> createState() => ScrollRowState();
}

class ScrollRowState extends State<ScrollRow> {
  final ScrollController controller = ScrollController();
  bool _before = false;
  bool _after = false;

  bool get canScrollLeft => _before;
  bool get canScrollRight => _after;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void _sync() {
    if (!mounted || !controller.hasClients) return;
    final pos = controller.position;
    if (!pos.hasContentDimensions || !pos.hasViewportDimension) return;
    final before = pos.pixels > pos.minScrollExtent + 0.5;
    final after = pos.pixels < pos.maxScrollExtent - 0.5;
    if (before != _before || after != _after) {
      setState(() {
        _before = before;
        _after = after;
      });
    }
  }

  bool _onNotification(Notification n) {
    if (n is ScrollMetricsNotification || n is ScrollUpdateNotification) {
      // metrics notifications arrive during layout
      WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
    }
    return false;
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !controller.hasClients) return;
    final d = event.scrollDelta;
    // horizontal deltas (trackpads, Shift+wheel) are handled by the list itself
    if (d.dy == 0 || d.dy.abs() < d.dx.abs()) return;
    final pos = controller.position;
    final target = (pos.pixels + d.dy).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if (target == pos.pixels) return; // at the end: let the page scroll
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (controller.hasClients) controller.position.jumpTo(target);
    });
  }

  /// Scrolls by most of a viewport to the left (-1) or right (1).
  void page(int direction) {
    if (!controller.hasClients) return;
    final pos = controller.position;
    final step = math.max(80.0, pos.viewportDimension * 0.7);
    final target = (pos.pixels + direction * step).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    controller.animateTo(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  Widget _arrow(BuildContext context, {required bool left}) {
    final scheme = Theme.of(context).colorScheme;
    final fade = widget.fadeColor ?? Theme.of(context).scaffoldBackgroundColor;
    final prefix = widget.keyPrefix;
    final button = Material(
      color: scheme.surfaceContainerHigh,
      shape: CircleBorder(side: BorderSide(color: scheme.outlineVariant)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: prefix == null
            ? null
            : ValueKey('$prefix-scroll-${left ? 'left' : 'right'}'),
        onTap: () => page(left ? -1 : 1),
        child: SizedBox(
          width: 26,
          height: 26,
          child: Icon(
            left ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
            size: 18,
            color: scheme.onSurface,
          ),
        ),
      ),
    );
    return Container(
      width: 40,
      alignment: left ? Alignment.centerLeft : Alignment.centerRight,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: left ? Alignment.centerLeft : Alignment.centerRight,
          end: left ? Alignment.centerRight : Alignment.centerLeft,
          colors: [fade, fade, fade.withValues(alpha: 0)],
          stops: const [0, 0.55, 1],
        ),
      ),
      child: Tooltip(
        message: left ? tr('Scroll left') : tr('Scroll right'),
        child: button,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
    return SizedBox(
      height: widget.height,
      child: Stack(
        children: [
          Positioned.fill(
            child: Listener(
              onPointerSignal: _onPointerSignal,
              child: NotificationListener<Notification>(
                onNotification: _onNotification,
                child: ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context).copyWith(
                    scrollbars: false,
                    dragDevices: {
                      PointerDeviceKind.touch,
                      PointerDeviceKind.mouse,
                      PointerDeviceKind.trackpad,
                      PointerDeviceKind.stylus,
                    },
                  ),
                  child: widget.builder(context, controller),
                ),
              ),
            ),
          ),
          if (_before)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: _arrow(context, left: true),
            ),
          if (_after)
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              child: _arrow(context, left: false),
            ),
        ],
      ),
    );
  }
}
