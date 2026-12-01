import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Parsed Natural Earth polygon rings (`[lon, lat]` degrees) loaded from `assets/world_map.json`.
class WorldMapGeometry {
  const WorldMapGeometry({required this.land, required this.borders});

  final List<List<(double lon, double lat)>> land;
  final List<List<(double lon, double lat)>> borders;

  static WorldMapGeometry? _cached;
  static Future<WorldMapGeometry>? _loading;

  static Future<WorldMapGeometry> load() {
    if (_cached != null) return Future.value(_cached!);
    return _loading ??= _loadNow();
  }

  static Future<WorldMapGeometry> _loadNow() async {
    final raw = await rootBundle.loadString('assets/world_map.json');
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    List<List<(double, double)>> parseRings(Object? value) {
      if (value is! List) return const [];
      final rings = <List<(double, double)>>[];
      for (final ring in value) {
        if (ring is! List || ring.length < 3) continue;
        final pts = <(double, double)>[];
        for (final pt in ring) {
          if (pt is List && pt.length >= 2) {
            pts.add(((pt[0] as num).toDouble(), (pt[1] as num).toDouble()));
          }
        }
        if (pts.length >= 3) rings.add(pts);
      }
      return rings;
    }

    final geom = WorldMapGeometry(
      land: parseRings(decoded['land']),
      borders: parseRings(decoded['borders']),
    );
    _cached = geom;
    return geom;
  }
}

/// Paints a high-resolution equirectangular Earth map texture tinted to the active Maprisma theme.
///
/// Texture coordinates match `shaders/earth.frag`:
/// `x = (lon + 180) / 360 * width`, `y = (90 - lat) / 180 * height`.
Future<ui.Image> buildEarthTexture({
  required WorldMapGeometry geometry,
  required Brightness brightness,
  required Color accent,
  int width = 2048,
  int height = 1024,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(
    recorder,
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  final w = width.toDouble();
  final h = height.toDouble();
  final dark = brightness == Brightness.dark;

  // 1. Ocean gradient (polar deep -> equatorial luminous)
  final oceanPolar = dark
      ? Color.lerp(const Color(0xFF07111F), accent, 0.08)!
      : Color.lerp(const Color(0xFF9AC3E4), accent, 0.06)!;
  final oceanEquator = dark
      ? Color.lerp(const Color(0xFF0D213A), accent, 0.12)!
      : Color.lerp(const Color(0xFFC9E2F6), accent, 0.05)!;

  final oceanPaint = Paint()
    ..shader = ui.Gradient.linear(
      Offset(0, 0),
      Offset(0, h),
      [oceanPolar, oceanEquator, oceanPolar],
      const [0.0, 0.5, 1.0],
    );
  canvas.drawRect(Rect.fromLTWH(0, 0, w, h), oceanPaint);

  // 2. Subtle latitude / longitude graticule (every 15 degrees)
  final gridPaint = Paint()
    ..color = (dark ? const Color(0xFF60A5FA) : const Color(0xFF1E3A5F))
        .withValues(alpha: dark ? 0.11 : 0.10)
    ..strokeWidth = 0.8
    ..style = PaintingStyle.stroke;

  for (var lon = -180; lon <= 180; lon += 15) {
    final x = ((lon + 180.0) / 360.0) * w;
    canvas.drawLine(Offset(x, 0), Offset(x, h), gridPaint);
  }
  for (var lat = -75; lat <= 75; lat += 15) {
    final y = ((90.0 - lat) / 180.0) * h;
    final paint = lat == 0
        ? (Paint()
          ..color = (dark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8))
              .withValues(alpha: dark ? 0.22 : 0.18)
          ..strokeWidth = 1.2)
        : gridPaint;
    canvas.drawLine(Offset(0, y), Offset(w, y), paint);
  }

  Path ringToPath(List<(double lon, double lat)> ring) {
    final path = Path();
    var wrapped = false;
    for (var i = 0; i < ring.length; i++) {
      final (lon, lat) = ring[i];
      final x = ((lon + 180.0) / 360.0) * w;
      final y = ((90.0 - lat) / 180.0) * h;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        final prevLon = ring[i - 1].$1;
        if ((lon - prevLon).abs() > 180.0) {
          wrapped = true;
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
    }
    if (!wrapped) path.close();
    return path;
  }

  // 3. Continents & islands fill
  final landFill = Paint()
    ..shader = ui.Gradient.linear(
      Offset(0, 0),
      Offset(0, h),
      dark
          ? [
              Color.lerp(const Color(0xFF21364A), accent, 0.08)!,
              Color.lerp(const Color(0xFF1A2D3D), accent, 0.06)!,
              Color.lerp(const Color(0xFF243A4E), accent, 0.08)!,
            ]
          : [
              const Color(0xFFEDF2EC),
              const Color(0xFFE3ECE2),
              const Color(0xFFECF1EB),
            ],
      const [0.0, 0.5, 1.0],
    )
    ..style = PaintingStyle.fill;

  final coastStroke = Paint()
    ..color = dark
        ? Color.lerp(const Color(0xFF47789E), accent, 0.25)!
            .withValues(alpha: 0.72)
        : const Color(0xFF7B9AB5).withValues(alpha: 0.75)
    ..strokeWidth = 1.15
    ..strokeJoin = StrokeJoin.round
    ..style = PaintingStyle.stroke;

  for (final ring in geometry.land) {
    final path = ringToPath(ring);
    canvas.drawPath(path, landFill);
    canvas.drawPath(path, coastStroke);
  }

  // 4. Subtle national borders
  final borderPaint = Paint()
    ..color = (dark ? const Color(0xFF6489A8) : const Color(0xFF6A859D))
        .withValues(alpha: dark ? 0.26 : 0.34)
    ..strokeWidth = 0.85
    ..style = PaintingStyle.stroke;

  for (final ring in geometry.borders) {
    canvas.drawPath(ringToPath(ring), borderPaint);
  }

  final picture = recorder.endRecording();
  try {
    return await picture.toImage(width, height);
  } finally {
    picture.dispose();
  }
}
