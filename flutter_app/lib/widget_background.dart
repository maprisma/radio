import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Valid `widget_background` setting values.
const List<String> widgetBackgroundStyles = [
  'none',
  'aurora',
  'mesh',
  'synthwave_grid',
  'crt_wave',
  'rain',
  'vinyl_waves',
  'confetti_bubbles',
  'starfield_warp',
  'prism_bars',
];

/// Valid `widget_background_color` palette IDs.
const List<String> widgetBackgroundColors = [
  'rainbow',
  'neon_pop',
  'sunset',
  'ocean',
  'candy',
  'cyber',
  'theme',
];

/// Valid `widget_corners` override values (`'follow'` uses the main app corners).
const List<String> widgetCornerModes = [
  'follow',
  'pill',
  'rounded',
  'slight',
  'square',
];

String normalizeWidgetBackground(String? raw) =>
    widgetBackgroundStyles.contains(raw) ? raw! : 'none';

String normalizeWidgetBackgroundColor(String? raw) =>
    widgetBackgroundColors.contains(raw) ? raw! : 'rainbow';

double playerCornerRadius(String? playerCorners, double appRadius) =>
    switch (playerCorners) {
      'pill' => 22.0,
      'rounded' => 14.0,
      'slight' => 6.0,
      'square' => 0.0,
      _ => appRadius,
    };

/// Primary swatch color shown next to each palette choice in Settings.
Color? widgetBackgroundSwatch(String id) => switch (id) {
  'rainbow' => const Color(0xFFFF2E93),
  'neon_pop' => const Color(0xFF00F5D4),
  'sunset' => const Color(0xFFFF5E62),
  'ocean' => const Color(0xFF00D2FF),
  'candy' => const Color(0xFFFF6EC7),
  'cyber' => const Color(0xFF39FF14),
  _ => null,
};

/// Resolves a colorful 5-stop palette for animated player backgrounds.
List<Color> widgetBackgroundPalette(String id, ColorScheme scheme) =>
    switch (id) {
      'neon_pop' => const [
        Color(0xFFFF2E93),
        Color(0xFF00F5D4),
        Color(0xFFFEE440),
        Color(0xFF9B5DE5),
        Color(0xFFFF6B6B),
      ],
      'sunset' => const [
        Color(0xFFFF5E62),
        Color(0xFFFF9966),
        Color(0xFFD946EF),
        Color(0xFFFACC15),
        Color(0xFFFB7185),
      ],
      'ocean' => const [
        Color(0xFF00D2FF),
        Color(0xFF3A7BD5),
        Color(0xFF2CE8A2),
        Color(0xFF7B61FF),
        Color(0xFF38BDF8),
      ],
      'candy' => const [
        Color(0xFFFF6EC7),
        Color(0xFF5CE1E6),
        Color(0xFFC084FC),
        Color(0xFFFFAE70),
        Color(0xFFF472B6),
      ],
      'cyber' => const [
        Color(0xFF39FF14),
        Color(0xFF00F0FF),
        Color(0xFFFF10F0),
        Color(0xFF6366F1),
        Color(0xFFFACC15),
      ],
      'theme' => [
        scheme.primary,
        scheme.tertiary,
        scheme.secondary,
        scheme.primaryContainer,
        scheme.tertiaryContainer,
      ],
      _ => const [
        Color(0xFF00E5FF),
        Color(0xFFFF2E93),
        Color(0xFFFFD60A),
        Color(0xFF9D4EDD),
        Color(0xFF2CE868),
      ],
    };

/// Optional colorful animated background skin rendered behind [WidgetPlayerView]
/// using a single [AnimationController] and [CustomPaint] with zero external assets.
class WidgetAnimatedBackground extends StatefulWidget {
  const WidgetAnimatedBackground({
    super.key,
    required this.style,
    this.colorPalette = 'rainbow',
    this.animate = true,
    this.playing = false,
    this.visible = true,
  });

  final String style;
  final String colorPalette;
  final bool animate;
  final bool playing;
  final bool visible;

  @override
  State<WidgetAnimatedBackground> createState() =>
      _WidgetAnimatedBackgroundState();
}

class _WidgetAnimatedBackgroundState extends State<WidgetAnimatedBackground>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 14),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant WidgetAnimatedBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.style != widget.style ||
        oldWidget.animate != widget.animate ||
        oldWidget.visible != widget.visible) {
      _syncTicker();
    }
  }

  void _syncTicker() {
    final style = normalizeWidgetBackground(widget.style);
    final reduced =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    final shouldAnimate =
        style != 'none' && widget.animate && widget.visible && !reduced;
    if (shouldAnimate) {
      if (!_ctrl.isAnimating) {
        _ctrl.repeat();
      }
    } else if (_ctrl.isAnimating) {
      _ctrl.stop();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = normalizeWidgetBackground(widget.style);
    if (style == 'none') return const SizedBox.shrink();

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paletteId = normalizeWidgetBackgroundColor(widget.colorPalette);
    final palette = widgetBackgroundPalette(paletteId, scheme);
    final reduced =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    final animate = widget.animate && widget.visible && !reduced;
    final alphaScale = theme.scaffoldBackgroundColor.a < 0.99 ? 0.78 : 1.0;

    return ExcludeSemantics(
      child: IgnorePointer(
        key: ValueKey('widget-background-$style'),
        child: RepaintBoundary(
          child: AnimatedBuilder(
            animation: _ctrl,
            builder: (context, _) => CustomPaint(
              size: Size.infinite,
              painter: _WidgetBackgroundPainter(
                style: style,
                palette: palette,
                phase: animate ? _ctrl.value : 0.25,
                playing: widget.playing,
                scheme: scheme,
                alphaScale: alphaScale,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _WidgetBackgroundPainter extends CustomPainter {
  const _WidgetBackgroundPainter({
    required this.style,
    required this.palette,
    required this.phase,
    required this.playing,
    required this.scheme,
    this.alphaScale = 1.0,
  });

  final String style;
  final List<Color> palette;
  final double phase;
  final bool playing;
  final ColorScheme scheme;
  final double alphaScale;

  Color _col(int i) => palette[i % palette.length];

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final angle = phase * 2 * math.pi;
    switch (style) {
      case 'aurora':
        _paintAurora(canvas, size, angle);
      case 'mesh':
        _paintMesh(canvas, size, angle);
      case 'synthwave_grid':
        _paintSynthwaveGrid(canvas, size, angle);
      case 'crt_wave':
        _paintCrtWave(canvas, size, angle);
      case 'rain':
        _paintRain(canvas, size, phase);
      case 'vinyl_waves':
        _paintVinylWaves(canvas, size, angle);
      case 'confetti_bubbles':
        _paintConfettiBubbles(canvas, size, phase, angle);
      case 'starfield_warp':
        _paintStarfieldWarp(canvas, size, phase, angle);
      case 'prism_bars':
        _paintPrismBars(canvas, size, angle);
    }
  }

  void _paintAurora(Canvas canvas, Size size, double angle) {
    for (var i = 0; i < 4; i++) {
      final path = Path();
      final baseY = size.height * (0.20 + i * 0.19);
      final amp = size.height * (0.12 + (i % 2) * 0.04);
      path.moveTo(0, size.height);
      path.lineTo(0, baseY);
      const steps = 28;
      for (var s = 0; s <= steps; s++) {
        final x = size.width * (s / steps);
        final wave =
            math.sin(s * 0.34 + angle + i * 1.4) * amp +
            math.cos(s * 0.21 - angle + i) * (amp * 0.45);
        path.lineTo(x, baseY + wave);
      }
      path.lineTo(size.width, size.height);
      path.close();

      final c1 = _col(i);
      final c2 = _col(i + 1);
      final paint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            c1.withValues(alpha: (playing ? 0.30 : 0.20) * alphaScale),
            c2.withValues(alpha: (playing ? 0.18 : 0.10) * alphaScale),
            c2.withValues(alpha: 0.02 * alphaScale),
          ],
        ).createShader(Offset.zero & size);
      canvas.drawPath(path, paint);
    }
  }

  void _paintMesh(Canvas canvas, Size size, double angle) {
    final blobs = [
      (
        Offset(
          size.width * (0.22 + 0.16 * math.cos(angle)),
          size.height * (0.28 + 0.15 * math.sin(angle)),
        ),
        _col(0),
      ),
      (
        Offset(
          size.width * (0.78 + 0.14 * math.sin(angle)),
          size.height * (0.30 + 0.18 * math.cos(angle)),
        ),
        _col(1),
      ),
      (
        Offset(
          size.width * (0.50 + 0.20 * math.cos(angle + 2.1)),
          size.height * (0.78 + 0.14 * math.sin(angle + 1.1)),
        ),
        _col(2),
      ),
      (
        Offset(
          size.width * (0.25 + 0.18 * math.sin(angle + 3.2)),
          size.height * (0.74 + 0.12 * math.cos(angle + 2.5)),
        ),
        _col(3),
      ),
    ];
    final radius = math.max(size.width, size.height) * 0.62;
    for (final (center, color) in blobs) {
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [
            color.withValues(alpha: (playing ? 0.34 : 0.22) * alphaScale),
            color.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: radius));
      canvas.drawCircle(center, radius, paint);
    }
  }

  void _paintSynthwaveGrid(Canvas canvas, Size size, double angle) {
    final horizonY = size.height * 0.52;
    final sunCenter = Offset(size.width * 0.5, horizonY - size.height * 0.06);
    final sunRadius = math.min(size.width, size.height) * 0.25;

    final sunPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          _col(2).withValues(alpha: (playing ? 0.42 : 0.28) * alphaScale),
          _col(1).withValues(alpha: (playing ? 0.30 : 0.20) * alphaScale),
          _col(3).withValues(alpha: 0.04 * alphaScale),
        ],
      ).createShader(Rect.fromCircle(center: sunCenter, radius: sunRadius));
    canvas.drawCircle(sunCenter, sunRadius, sunPaint);

    // Horizon glow strip.
    canvas.drawRect(
      Rect.fromLTWH(0, horizonY - 18, size.width, 36),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            _col(1).withValues(alpha: 0.0),
            _col(1).withValues(alpha: 0.22 * alphaScale),
            _col(0).withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromLTWH(0, horizonY - 18, size.width, 36)),
    );

    final vPaint = Paint()
      ..color = _col(0).withValues(alpha: (playing ? 0.30 : 0.20) * alphaScale)
      ..strokeWidth = 1.2;

    canvas.drawLine(Offset(0, horizonY), Offset(size.width, horizonY), vPaint);
    const cols = 8;
    for (var i = -cols; i <= cols; i++) {
      final topX = size.width * 0.5 + i * (size.width * 0.06);
      final botX = size.width * 0.5 + i * (size.width * 0.22);
      canvas.drawLine(Offset(topX, horizonY), Offset(botX, size.height), vPaint);
    }

    final hPaint = Paint()
      ..color = _col(1).withValues(alpha: (playing ? 0.30 : 0.19) * alphaScale)
      ..strokeWidth = 1.2;
    final scroll = (angle / (2 * math.pi)) % 1.0;
    const rows = 6;
    for (var r = 0; r < rows; r++) {
      final t = ((r + scroll) / rows);
      final y = horizonY + (size.height - horizonY) * (t * t);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), hPaint);
    }
  }

  void _paintCrtWave(Canvas canvas, Size size, double angle) {
    final scanPaint = Paint()
      ..color = scheme.onSurface.withValues(alpha: 0.04)
      ..strokeWidth = 1.0;
    for (double y = 0; y < size.height; y += 4) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), scanPaint);
    }

    final amp = size.height * (playing ? 0.18 : 0.11);
    for (var w = 0; w < 3; w++) {
      final path = Path();
      final freq = 0.04 + w * 0.022;
      final dir = w.isEven ? 1.0 : -1.0;
      for (double x = 0; x <= size.width; x += 6) {
        final y =
            size.height * (0.48 + (w - 1) * 0.08) +
            math.sin(x * freq + angle * dir + w * 1.1) *
                amp *
                (0.7 + 0.3 * math.cos(x * 0.015 - angle));
        if (x == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = w == 0 ? 2.6 : 1.8
          ..color = _col(w).withValues(
            alpha: (playing ? 0.36 : 0.24) * alphaScale,
          ),
      );
    }
  }

  void _paintRain(Canvas canvas, Size size, double phase) {
    const count = 26;
    for (var i = 0; i < count; i++) {
      final seedX = ((i * 73) % 100) / 100.0;
      final seedY = ((i * 37) % 100) / 100.0;
      final speed = 1.0 + (i % 3);
      final y = (((seedY + phase * speed) % 1.0) * 1.2 - 0.1) * size.height;
      final x = seedX * size.width - (y * 0.08);
      final len = 14.0 + (i % 4) * 7.0;
      final dropPaint = Paint()
        ..color = _col(i).withValues(
          alpha: (playing ? 0.32 : 0.22) * alphaScale,
        )
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(x, y), Offset(x - len * 0.15, y + len), dropPaint);
    }

    final ripplePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    for (var r = 0; r < 4; r++) {
      final p = (phase + r / 4.0) % 1.0;
      final cx = size.width * (0.18 + r * 0.21);
      final cy = size.height * (0.30 + (r % 2) * 0.36);
      ripplePaint.color = _col(r + 1).withValues(
        alpha: (1.0 - p) * 0.28 * alphaScale,
      );
      canvas.drawCircle(Offset(cx, cy), 6 + p * 30, ripplePaint);
    }
  }

  void _paintVinylWaves(Canvas canvas, Size size, double angle) {
    final center = Offset(size.width * 0.80, size.height * 0.55);
    final maxR = math.max(size.width, size.height) * 0.72;
    final glowPaint = Paint()
      ..shader = RadialGradient(
        colors: [
          _col(1).withValues(alpha: (playing ? 0.24 : 0.14) * alphaScale),
          _col(0).withValues(alpha: 0.0),
        ],
      ).createShader(Rect.fromCircle(center: center, radius: maxR * 0.65));
    canvas.drawCircle(center, maxR * 0.65, glowPaint);

    final groovePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8;

    for (var i = 1; i <= 8; i++) {
      final pulse = playing ? math.sin(angle * 2 - i * 0.7) * 4.0 : 0.0;
      final r = (maxR * (i / 8.0)) + pulse;
      groovePaint.color = _col(i).withValues(
        alpha: (playing ? 0.28 : 0.18) * alphaScale,
      );
      canvas.drawCircle(center, math.max(4, r), groovePaint);
    }
  }

  void _paintConfettiBubbles(
    Canvas canvas,
    Size size,
    double phase,
    double angle,
  ) {
    const count = 18;
    for (var i = 0; i < count; i++) {
      final seedX = ((i * 53 + 11) % 97) / 97.0;
      final seedY = ((i * 29 + 7) % 89) / 89.0;
      final speed = 1.0 + (i % 3) * 0.5;
      final progress = (seedY + phase * speed) % 1.0;
      final cy = (1.12 - progress * 1.24) * size.height;
      final sway = math.sin(angle + i * 1.3) * 12.0;
      final cx = seedX * size.width + sway;
      final r = 7.0 + (i % 5) * 4.5 + (playing ? math.sin(angle * 2 + i) * 1.5 : 0.0);
      final c = _col(i);

      canvas.drawCircle(
        Offset(cx, cy),
        r,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(-0.35, -0.35),
            colors: [
              Colors.white.withValues(alpha: 0.28 * alphaScale),
              c.withValues(alpha: (playing ? 0.34 : 0.22) * alphaScale),
              c.withValues(alpha: 0.06 * alphaScale),
            ],
          ).createShader(Rect.fromCircle(center: Offset(cx, cy), radius: r)),
      );
      canvas.drawCircle(
        Offset(cx, cy),
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0
          ..color = c.withValues(alpha: (playing ? 0.40 : 0.25) * alphaScale),
      );
    }
  }

  void _paintStarfieldWarp(
    Canvas canvas,
    Size size,
    double phase,
    double angle,
  ) {
    // Soft colorful nebula backdrop.
    for (var n = 0; n < 2; n++) {
      final center = Offset(
        size.width * (n == 0 ? 0.25 : 0.78),
        size.height * (n == 0 ? 0.32 : 0.72),
      );
      final r = math.max(size.width, size.height) * 0.55;
      canvas.drawCircle(
        center,
        r,
        Paint()
          ..shader = RadialGradient(
            colors: [
              _col(n + 2).withValues(alpha: (playing ? 0.22 : 0.14) * alphaScale),
              _col(n).withValues(alpha: 0.0),
            ],
          ).createShader(Rect.fromCircle(center: center, radius: r)),
      );
    }

    // Twinkling colorful stars & gentle diagonal streaks.
    const stars = 32;
    for (var i = 0; i < stars; i++) {
      final sx = ((i * 61 + 17) % 100) / 100.0;
      final sy = ((i * 37 + 23) % 100) / 100.0;
      final twinkle = 0.45 + 0.55 * math.sin(angle * (1 + i % 3) + i);
      final cx = sx * size.width;
      final cy = sy * size.height;
      final c = _col(i);
      final radius = (i % 4 == 0) ? 2.6 : 1.5;
      canvas.drawCircle(
        Offset(cx, cy),
        radius,
        Paint()
          ..color = c.withValues(alpha: twinkle * (playing ? 0.75 : 0.50) * alphaScale),
      );
    }
    for (var s = 0; s < 3; s++) {
      final p = (phase * 1.4 + s * 0.33) % 1.0;
      final start = Offset(
        (p * 1.3 - 0.15) * size.width,
        ((s * 0.28 + 0.15) + p * 0.25) * size.height,
      );
      final end = Offset(start.dx - 26, start.dy - 10);
      canvas.drawLine(
        start,
        end,
        Paint()
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round
          ..color = _col(s + 1).withValues(
            alpha: (1.0 - (p - 0.5).abs() * 2) * 0.45 * alphaScale,
          ),
      );
    }
  }

  void _paintPrismBars(Canvas canvas, Size size, double angle) {
    const bars = 14;
    final gap = size.width * 0.018;
    final barW = ((size.width - gap * (bars + 1)) / bars).clamp(4.0, 28.0);
    final maxH = size.height * (playing ? 0.62 : 0.38);
    final totalW = bars * barW + (bars - 1) * gap;
    final startX = (size.width - totalW) * 0.5;

    for (var i = 0; i < bars; i++) {
      final wave = 0.22 + 0.78 * (0.5 + 0.5 * math.sin(angle * 2 + i * 0.55));
      final h = math.max(10.0, maxH * wave);
      final x = startX + i * (barW + gap);
      final rect = RRect.fromRectAndCorners(
        Rect.fromLTWH(x, size.height - h, barW, h + 4),
        topLeft: Radius.circular(barW * 0.5),
        topRight: Radius.circular(barW * 0.5),
      );
      final c1 = _col(i);
      final c2 = _col(i + 1);
      canvas.drawRRect(
        rect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [
              c1.withValues(alpha: (playing ? 0.34 : 0.22) * alphaScale),
              c2.withValues(alpha: (playing ? 0.16 : 0.09) * alphaScale),
            ],
          ).createShader(rect.outerRect),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _WidgetBackgroundPainter oldDelegate) =>
      oldDelegate.style != style ||
      oldDelegate.phase != phase ||
      oldDelegate.playing != playing ||
      oldDelegate.palette != palette ||
      oldDelegate.scheme != scheme ||
      oldDelegate.alphaScale != alphaScale;
}
