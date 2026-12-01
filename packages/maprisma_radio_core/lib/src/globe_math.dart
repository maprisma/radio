import 'dart:math' as math;

import 'station.dart';

const double _degToRad = math.pi / 180.0;
const double _radToDeg = 180.0 / math.pi;
const double mercatorMaxLat = 85.05112877980659;

/// Normalized Web Mercator X coordinate in `[0, 1]`.
double lonToNormX(double lonDeg) => (lonDeg + 180.0) / 360.0;

/// Normalized Web Mercator Y coordinate in `[0, 1]`.
double latToNormY(double latDeg) {
  final clamped = latDeg.clamp(-mercatorMaxLat, mercatorMaxLat);
  final rad = clamped * _degToRad;
  final val =
      (1.0 - math.log(math.tan(rad) + 1.0 / math.cos(rad)) / math.pi) * 0.5;
  return val.clamp(0.0, 1.0);
}

/// Inverse normalized Web Mercator X -> longitude in `[-180, 180]`.
double normXToLon(double nx) => GlobeCamera.wrapLongitude(nx * 360.0 - 180.0);

/// Inverse normalized Web Mercator Y -> latitude in `[-85.05, 85.05]`.
double normYToLat(double ny) {
  final clamped = ny.clamp(0.0, 1.0);
  final n = math.pi * (1.0 - 2.0 * clamped);
  final sinhN = (math.exp(n) - math.exp(-n)) * 0.5;
  return math.atan(sinhN) * _radToDeg;
}

/// 3D point on the unit sphere.
class Vec3 {
  const Vec3(this.x, this.y, this.z);
  final double x, y, z;

  double dot(Vec3 o) => x * o.x + y * o.y + z * o.z;

  Vec3 normalized() {
    final len = math.sqrt(x * x + y * y + z * z);
    if (len < 1e-12) return const Vec3(0, 0, 1);
    return Vec3(x / len, y / len, z / len);
  }
}

/// Result of projecting a geographic coordinate onto the 2D globe viewport.
class ProjectedPoint {
  const ProjectedPoint({
    required this.dx,
    required this.dy,
    required this.z,
    required this.visible,
  });

  final double dx;
  final double dy;

  /// Depth in camera space: `+1` is dead-center facing camera, `0` is the horizon limb, `< 0` is back side.
  final double z;
  final bool visible;
}

/// Shared camera & orthographic sphere projection math.
///
/// Used identically by:
/// - the GLSL raycast sphere shader (`shaders/earth.frag`)
/// - the Flutter `CustomPainter` station pin overlay
/// - pointer hover & click hit-testing
class GlobeCamera {
  const GlobeCamera({
    this.centerLatDeg = 25.0,
    this.centerLonDeg = 12.0,
    this.zoom = 1.0,
  });

  /// Latitude at the center of the globe, in degrees (`[-82, +82]`).
  final double centerLatDeg;

  /// Longitude at the center of the globe, in degrees (`[-180, +180]`).
  final double centerLonDeg;

  /// Zoom multiplier (`[0.85, 6.0]`).
  final double zoom;

  static const double minLatDeg = -82.0;
  static const double maxLatDeg = 82.0;
  static const double minZoom = 0.85;
  static const double maxZoom = 6.0;

  double get centerLatRad => centerLatDeg * _degToRad;
  double get centerLonRad => centerLonDeg * _degToRad;

  GlobeCamera copyWith({
    double? centerLatDeg,
    double? centerLonDeg,
    double? zoom,
  }) => GlobeCamera(
    centerLatDeg: (centerLatDeg ?? this.centerLatDeg).clamp(
      minLatDeg,
      maxLatDeg,
    ),
    centerLonDeg: wrapLongitude(centerLonDeg ?? this.centerLonDeg),
    zoom: (zoom ?? this.zoom).clamp(minZoom, maxZoom),
  );

  /// Wraps longitude into `[-180, 180]`.
  static double wrapLongitude(double lonDeg) {
    var v = (lonDeg + 180.0) % 360.0;
    if (v < 0) v += 360.0;
    return v - 180.0;
  }

  /// Shortest angular difference in degrees from [fromLon] to [toLon] in `[-180, 180]`.
  static double shortestLonDelta(double fromLon, double toLon) =>
      wrapLongitude(toLon - fromLon);

  /// Converts `(latDeg, lonDeg)` to a right-handed unit vector where
  /// `(0, 0) -> (0, 0, 1)`, `(0, +90E) -> (1, 0, 0)`, `(+90N, 0) -> (0, 1, 0)`.
  static Vec3 latLonToUnit(double latDeg, double lonDeg) {
    final lat = latDeg * _degToRad;
    final lon = lonDeg * _degToRad;
    final cosLat = math.cos(lat);
    return Vec3(cosLat * math.sin(lon), math.sin(lat), cosLat * math.cos(lon));
  }

  /// Converts a unit vector back to `(latDeg, lonDeg)`.
  static (double latDeg, double lonDeg) unitToLatLon(Vec3 v) {
    final n = v.normalized();
    final lat = math.asin(n.y.clamp(-1.0, 1.0)) * _radToDeg;
    final lon = math.atan2(n.x, n.z) * _radToDeg;
    return (lat, lon);
  }

  /// Great-circle angular distance in radians between two geographic points.
  static double angularDistanceRad(
    double lat1Deg,
    double lon1Deg,
    double lat2Deg,
    double lon2Deg,
  ) {
    final a = latLonToUnit(lat1Deg, lon1Deg);
    final b = latLonToUnit(lat2Deg, lon2Deg);
    return math.acos(a.dot(b).clamp(-1.0, 1.0));
  }

  /// Effective rendered sphere radius in logical pixels for a viewport of size `(width, height)`.
  double sphereRadius(double width, double height) =>
      math.min(width, height) * 0.43 * zoom;

  /// Projects `(latDeg, lonDeg)` onto screen coordinates for a sphere centered at `(cx, cy)` with [radius].
  ProjectedPoint project(
    double latDeg,
    double lonDeg, {
    required double cx,
    required double cy,
    required double radius,
  }) {
    final p = latLonToUnit(latDeg, lonDeg);
    final cLon = math.cos(centerLonRad);
    final sLon = math.sin(centerLonRad);
    final cLat = math.cos(centerLatRad);
    final sLat = math.sin(centerLatRad);

    // 1. Rotate around Y by -centerLon
    final x1 = p.x * cLon - p.z * sLon;
    final y1 = p.y;
    final z1 = p.x * sLon + p.z * cLon;

    // 2. Rotate around X by +centerLat
    final x2 = x1;
    final y2 = y1 * cLat - z1 * sLat;
    final z2 = y1 * sLat + z1 * cLat;

    return ProjectedPoint(
      dx: cx + x2 * radius,
      dy: cy - y2 * radius,
      z: z2,
      visible: z2 > 0.02,
    );
  }

  /// Inverse orthographic projection: screen coordinates `(px, py)` -> `(latDeg, lonDeg)`,
  /// or `null` if the point lies outside the globe disk.
  (double latDeg, double lonDeg)? unproject(
    double px,
    double py, {
    required double cx,
    required double cy,
    required double radius,
  }) {
    if (radius <= 0) return null;
    final x2 = (px - cx) / radius;
    final y2 = -(py - cy) / radius;
    final r2 = x2 * x2 + y2 * y2;
    if (r2 > 1.0) return null;
    final z2 = math.sqrt(math.max(0.0, 1.0 - r2));

    final cLat = math.cos(centerLatRad);
    final sLat = math.sin(centerLatRad);
    final cLon = math.cos(centerLonRad);
    final sLon = math.sin(centerLonRad);

    // Inverse of step 2 (rotate around X by -centerLat)
    final x1 = x2;
    final y1 = y2 * cLat + z2 * sLat;
    final z1 = -y2 * sLat + z2 * cLat;

    // Inverse of step 1 (rotate around Y by +centerLon)
    final x = x1 * cLon + z1 * sLon;
    final y = y1;
    final z = -x1 * sLon + z1 * cLon;

    final lat = math.asin(y.clamp(-1.0, 1.0)) * _radToDeg;
    final lon = math.atan2(x, z) * _radToDeg;
    return (lat, lon);
  }

  /// Interpolates smoothly along shortest longitude path from [a] to [b].
  static GlobeCamera lerp(GlobeCamera a, GlobeCamera b, double t) {
    final ct = t.clamp(0.0, 1.0);
    final dLon = shortestLonDelta(a.centerLonDeg, b.centerLonDeg);
    return GlobeCamera(
      centerLatDeg: a.centerLatDeg + (b.centerLatDeg - a.centerLatDeg) * ct,
      centerLonDeg: wrapLongitude(a.centerLonDeg + dLon * ct),
      zoom: a.zoom + (b.zoom - a.zoom) * ct,
    );
  }
}

/// A cluster of one or more nearby radio stations shown as a glowing beacon on the 3D globe.
class GlobeCluster {
  GlobeCluster({
    required this.id,
    required this.lat,
    required this.lon,
    required this.stations,
  }) : assert(stations.isNotEmpty);

  final String id;
  final double lat;
  final double lon;

  /// Stations in this cluster, ordered by popularity (votes / clicks descending).
  final List<RadioStation> stations;

  int get count => stations.length;
  RadioStation get primary => stations.first;

  /// Human-friendly title for tooltip & drawer header.
  String get title {
    if (stations.length == 1) return primary.displayName;
    final loc = primary.locationLabel;
    if (loc.isNotEmpty) return loc;
    return primary.displayName;
  }

  /// Subtle visual weight in `[0, 1]` scaling logarithmically with station count.
  double get glowWeight =>
      (math.log(count + 1) / math.log(120)).clamp(0.18, 1.0);
}

/// Groups geo-tagged stations into spatial clusters suitable for the given [zoom] level.
///
/// Uses a fast equal-area-ish lat/lon grid adjusted by `cos(lat)` so clusters stay
/// evenly spaced near poles and equator, while identical coordinates always share a cluster.
List<GlobeCluster> clusterStations(
  Iterable<RadioStation> stations, {
  required double zoom,
}) {
  // Cell angular size shrinks as you zoom in so cities resolve cleanly.
  final (tier, cellDeg) = switch (zoom) {
    < 1.35 => (0, 4.2),
    < 2.1 => (1, 2.2),
    < 3.4 => (2, 1.05),
    < 4.8 => (3, 0.45),
    _ => (4, 0.16),
  };

  final buckets = <String, List<RadioStation>>{};
  for (final s in stations) {
    if (!s.hasValidGeo) continue;
    final la = s.lat!;
    final lo = s.lon!;
    final latIdx = ((la + 90.0) / cellDeg).floor();
    final cosLat = math.cos(la * _degToRad).abs().clamp(0.18, 1.0);
    final lonStep = cellDeg / cosLat;
    final lonIdx = ((lo + 180.0) / lonStep).floor();
    final key = '$tier:$latIdx:$lonIdx';
    (buckets[key] ??= <RadioStation>[]).add(s);
  }

  final clusters = <GlobeCluster>[];
  for (final entry in buckets.entries) {
    final list = entry.value;
    list.sort((a, b) {
      final v = b.votes.compareTo(a.votes);
      if (v != 0) return v;
      final c = b.clickCount.compareTo(a.clickCount);
      if (c != 0) return c;
      return a.name.compareTo(b.name);
    });
    // Weighted spherical mean on unit sphere (avoids ±180° dateline wrapping artifacts).
    var sx = 0.0, sy = 0.0, sz = 0.0;
    for (final s in list) {
      final v = GlobeCamera.latLonToUnit(s.lat!, s.lon!);
      sx += v.x;
      sy += v.y;
      sz += v.z;
    }
    final (meanLat, meanLon) = GlobeCamera.unitToLatLon(Vec3(sx, sy, sz));
    clusters.add(
      GlobeCluster(
        id: entry.key,
        lat: meanLat,
        lon: meanLon,
        stations: List.unmodifiable(list),
      ),
    );
  }

  // Paint smaller clusters first, larger/popular ones on top.
  clusters.sort((a, b) => a.count.compareTo(b.count));
  return clusters;
}

/// Spatial station clustering tuned for OpenStreetMap slippy-tile zoom levels (`2..18`).
List<GlobeCluster> clusterStationsForOsm(
  Iterable<RadioStation> stations, {
  required double zoom,
}) {
  final zi = zoom.round();
  final double cellDeg = switch (zi) {
    <= 2 => 7.0,
    3 => 4.0,
    4 => 2.0,
    5 => 1.0,
    6 => 0.5,
    7 => 0.25,
    8 => 0.12,
    9 => 0.05,
    10 => 0.02,
    _ => 0.005,
  };

  final buckets = <String, List<RadioStation>>{};
  for (final s in stations) {
    if (!s.hasValidGeo) continue;
    final la = s.lat!;
    final lo = s.lon!;
    final latIdx = ((la + 90.0) / cellDeg).floor();
    final cosLat = math.cos(la * _degToRad).abs().clamp(0.18, 1.0);
    final lonStep = cellDeg / cosLat;
    final lonIdx = ((lo + 180.0) / lonStep).floor();
    final key = 'osm:$zi:$latIdx:$lonIdx';
    (buckets[key] ??= <RadioStation>[]).add(s);
  }

  final clusters = <GlobeCluster>[];
  for (final entry in buckets.entries) {
    final list = entry.value;
    list.sort((a, b) {
      final v = b.votes.compareTo(a.votes);
      if (v != 0) return v;
      final c = b.clickCount.compareTo(a.clickCount);
      if (c != 0) return c;
      return a.name.compareTo(b.name);
    });
    if (list.length == 1) {
      final s = list.first;
      clusters.add(
        GlobeCluster(
          id: entry.key,
          lat: s.lat!,
          lon: s.lon!,
          stations: List.unmodifiable(list),
        ),
      );
      continue;
    }
    var sx = 0.0, sy = 0.0, sz = 0.0;
    for (final s in list) {
      final v = GlobeCamera.latLonToUnit(s.lat!, s.lon!);
      sx += v.x;
      sy += v.y;
      sz += v.z;
    }
    final (meanLat, meanLon) = GlobeCamera.unitToLatLon(Vec3(sx, sy, sz));
    clusters.add(
      GlobeCluster(
        id: entry.key,
        lat: meanLat,
        lon: meanLon,
        stations: List.unmodifiable(list),
      ),
    );
  }

  clusters.sort((a, b) => a.count.compareTo(b.count));
  return clusters;
}

/// Computes approximate subsolar `(latDeg, lonDeg)` for the given UTC time.
(double latDeg, double lonDeg) subsolarPoint([DateTime? utcTime]) {
  final dt = (utcTime ?? DateTime.now().toUtc()).toUtc();
  final jan1 = DateTime.utc(dt.year, 1, 1);
  final doy = dt.difference(jan1).inDays + 1;
  final utcHours = dt.hour + dt.minute / 60.0 + dt.second / 3600.0;
  final gamma = (2.0 * math.pi / 365.0) * (doy - 1 + (utcHours - 12.0) / 24.0);
  final declRad =
      0.006918 -
      0.399912 * math.cos(gamma) +
      0.070257 * math.sin(gamma) -
      0.006758 * math.cos(2.0 * gamma) +
      0.000907 * math.sin(2.0 * gamma) -
      0.002697 * math.cos(3.0 * gamma) +
      0.00148 * math.sin(3.0 * gamma);
  final eqTime =
      229.18 *
      (0.000075 +
          0.001868 * math.cos(gamma) -
          0.032077 * math.sin(gamma) -
          0.014615 * math.cos(2.0 * gamma) -
          0.040849 * math.sin(2.0 * gamma));
  final latDeg = declRad * _radToDeg;
  final lonDeg = GlobeCamera.wrapLongitude(
    180.0 - (utcHours * 15.0 + eqTime * 0.25),
  );
  return (latDeg, lonDeg);
}

/// Unit vector pointing toward the live Sun in Earth world coordinates (matching `earth.frag`).
Vec3 subsolarVector([DateTime? utcTime]) {
  final (latDeg, lonDeg) = subsolarPoint(utcTime);
  return GlobeCamera.latLonToUnit(latDeg, lonDeg);
}

/// Great-circle distance in kilometers between two geographic coordinates.
double haversineKm(double lat1, double lon1, double lat2, double lon2) {
  final p1 = lat1 * _degToRad;
  final p2 = lat2 * _degToRad;
  final dp = (lat2 - lat1) * _degToRad;
  final dl = (lon2 - lon1) * _degToRad;
  final sinDp = math.sin(dp * 0.5);
  final sinDl = math.sin(dl * 0.5);
  final a = sinDp * sinDp + math.cos(p1) * math.cos(p2) * sinDl * sinDl;
  return 6371.0 * 2.0 * math.atan2(math.sqrt(a), math.sqrt(math.max(0.0, 1.0 - a)));
}
