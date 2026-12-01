import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

/// Pre-projected normalized Web Mercator `[0..1]` country border segment with bounding box.
class MercatorBorderRing {
  const MercatorBorderRing({
    required this.points,
    required this.minX,
    required this.maxX,
    required this.minY,
    required this.maxY,
  });

  final List<(double nx, double ny)> points;
  final double minX;
  final double maxX;
  final double minY;
  final double maxY;
}

/// Parsed Natural Earth polygon rings (`[lon, lat]` degrees) loaded from `assets/world_map.json`.
class WorldMapGeometry {
  const WorldMapGeometry({
    required this.land,
    required this.borders,
    required this.mercatorBorders,
  });

  final List<List<(double lon, double lat)>> land;
  final List<List<(double lon, double lat)>> borders;
  final List<MercatorBorderRing> mercatorBorders;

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
        if (ring is! List || ring.length < 2) continue;
        final pts = <(double, double)>[];
        for (final pt in ring) {
          if (pt is List && pt.length >= 2) {
            pts.add(((pt[0] as num).toDouble(), (pt[1] as num).toDouble()));
          }
        }
        if (pts.length >= 2) rings.add(pts);
      }
      return rings;
    }

    final land = parseRings(decoded['land'])
        .where((r) => r.length >= 3)
        .toList(growable: false);
    final borders = parseRings(decoded['borders']);

    // Pre-project country borders into antimeridian-split Web Mercator segments.
    final mercBorders = <MercatorBorderRing>[];
    for (final ring in borders) {
      var cur = <(double, double)>[];
      void flush() {
        if (cur.length < 2) {
          cur = [];
          return;
        }
        var minX = double.infinity, maxX = double.negativeInfinity;
        var minY = double.infinity, maxY = double.negativeInfinity;
        final mpts = <(double, double)>[];
        for (final (lon, lat) in cur) {
          final nx = lonToNormX(lon);
          final ny = latToNormY(lat);
          if (nx < minX) minX = nx;
          if (nx > maxX) maxX = nx;
          if (ny < minY) minY = ny;
          if (ny > maxY) maxY = ny;
          mpts.add((nx, ny));
        }
        mercBorders.add(
          MercatorBorderRing(
            points: List.unmodifiable(mpts),
            minX: minX,
            maxX: maxX,
            minY: minY,
            maxY: maxY,
          ),
        );
        cur = [];
      }

      for (final pt in ring) {
        if (cur.isNotEmpty && (pt.$1 - cur.last.$1).abs() > 180.0) {
          flush();
        }
        cur.add(pt);
      }
      flush();
    }

    final geom = WorldMapGeometry(
      land: land,
      borders: borders,
      mercatorBorders: List.unmodifiable(mercBorders),
    );
    _cached = geom;
    return geom;
  }
}

/// Paints a high-resolution equirectangular Earth map texture styled for the active [skin]
/// (or Maprisma theme when [skin] is null).
///
/// Texture coordinates match `shaders/earth.frag`:
/// `x = (lon + 180) / 360 * width`, `y = (90 - lat) / 180 * height`.
Future<ui.Image> buildEarthTexture({
  required WorldMapGeometry geometry,
  required Brightness brightness,
  required Color accent,
  MapSkin? skin,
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
  final dark = skin != null ? skin.isDark : (brightness == Brightness.dark);

  // 1. Ocean gradient (polar deep -> equatorial luminous)
  final oceanPolar = skin != null
      ? Color.lerp(Color(skin.globeOceanPoleArgb), accent, 0.07)!
      : (dark
            ? Color.lerp(const Color(0xFF07111F), accent, 0.08)!
            : Color.lerp(const Color(0xFF9AC3E4), accent, 0.06)!);
  final oceanEquator = skin != null
      ? Color.lerp(Color(skin.globeOceanEqArgb), accent, 0.08)!
      : (dark
            ? Color.lerp(const Color(0xFF0D213A), accent, 0.12)!
            : Color.lerp(const Color(0xFFC9E2F6), accent, 0.05)!);

  final oceanPaint = Paint()
    ..shader = ui.Gradient.linear(
      Offset.zero,
      Offset(0, h),
      [oceanPolar, oceanEquator, oceanPolar],
      const [0.0, 0.5, 1.0],
    );
  canvas.drawRect(Rect.fromLTWH(0, 0, w, h), oceanPaint);

  // 2. Subtle latitude / longitude graticule (every 15 degrees)
  final gridBase = skin != null
      ? Color(skin.globeGridArgb)
      : (dark ? const Color(0xFF60A5FA) : const Color(0xFF1E3A5F));
  final gridPaint = Paint()
    ..color = gridBase.withValues(
      alpha: skin != null ? 0.32 : (dark ? 0.11 : 0.10),
    )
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
            ..color = gridBase.withValues(
              alpha: skin != null ? 0.52 : (dark ? 0.22 : 0.18),
            )
            ..strokeWidth = 1.2)
        : gridPaint;
    canvas.drawLine(Offset(0, y), Offset(w, y), paint);
  }

  Path ringToPath(List<(double lon, double lat)> ring, {bool close = true}) {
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
    if (close && !wrapped) path.close();
    return path;
  }

  // 3. Continents & islands fill
  final landTop = skin != null
      ? Color(skin.globeLandTopArgb)
      : (dark
            ? Color.lerp(const Color(0xFF21364A), accent, 0.08)!
            : const Color(0xFFEDF2EC));
  final landBot = skin != null
      ? Color(skin.globeLandBotArgb)
      : (dark
            ? Color.lerp(const Color(0xFF1A2D3D), accent, 0.06)!
            : const Color(0xFFE3ECE2));

  final landFill = Paint()
    ..shader = ui.Gradient.linear(
      Offset.zero,
      Offset(0, h),
      [landTop, landBot, landTop],
      const [0.0, 0.5, 1.0],
    )
    ..style = PaintingStyle.fill;

  final coastColor = skin != null
      ? Color.lerp(
          Color(skin.globeCoastArgb),
          accent,
          0.18,
        )!.withValues(alpha: 0.76)
      : (dark
            ? Color.lerp(
                const Color(0xFF47789E),
                accent,
                0.25,
              )!.withValues(alpha: 0.72)
            : const Color(0xFF7B9AB5).withValues(alpha: 0.75));

  final coastStroke = Paint()
    ..color = coastColor
    ..strokeWidth = 1.15
    ..strokeJoin = StrokeJoin.round
    ..style = PaintingStyle.stroke;

  for (final ring in geometry.land) {
    final path = ringToPath(ring, close: true);
    canvas.drawPath(path, landFill);
    canvas.drawPath(path, coastStroke);
  }

  // 4. Crisp national borders
  final borderColor = skin != null
      ? Color(skin.globeBorderArgb).withValues(alpha: 0.50)
      : (dark ? const Color(0xFF6489A8) : const Color(0xFF6A859D)).withValues(
          alpha: dark ? 0.26 : 0.34,
        );

  final borderPaint = Paint()
    ..color = borderColor
    ..strokeWidth = math.max(0.85, width / 2048.0 * 0.95)
    ..style = PaintingStyle.stroke;

  for (final ring in geometry.borders) {
    canvas.drawPath(ringToPath(ring, close: false), borderPaint);
  }

  final picture = recorder.endRecording();
  try {
    return await picture.toImage(width, height);
  } finally {
    picture.dispose();
  }
}
