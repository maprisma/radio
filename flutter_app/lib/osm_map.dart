import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'globe_texture.dart';

const double _tileSize = 256.0;
const double _minOsmZoom = 2.0;
const int _maxDecodedImages = 512;

/// Camera state for the interactive 2D OpenStreetMap view.
class OsmMapCamera {
  const OsmMapCamera({
    this.centerLat = 20.0,
    this.centerLon = 10.0,
    this.zoom = 2.4,
  });

  final double centerLat;
  final double centerLon;
  final double zoom;

  OsmMapCamera copyWith({
    double? centerLat,
    double? centerLon,
    double? zoom,
    double maxZoom = 18.0,
  }) => OsmMapCamera(
    centerLat: (centerLat ?? this.centerLat).clamp(-80.0, 80.0),
    centerLon: GlobeCamera.wrapLongitude(centerLon ?? this.centerLon),
    zoom: (zoom ?? this.zoom).clamp(_minOsmZoom, maxZoom),
  );

  static OsmMapCamera lerp(OsmMapCamera a, OsmMapCamera b, double t) {
    final ct = t.clamp(0.0, 1.0);
    final dLon = GlobeCamera.shortestLonDelta(a.centerLon, b.centerLon);
    return OsmMapCamera(
      centerLat: a.centerLat + (b.centerLat - a.centerLat) * ct,
      centerLon: GlobeCamera.wrapLongitude(a.centerLon + dLon * ct),
      zoom: a.zoom + (b.zoom - a.zoom) * ct,
    );
  }
}

/// Controller for commanding the OpenStreetMap view (fly-to, zoom, pan, jump).
class OsmMapController extends ChangeNotifier {
  OsmMapController({OsmMapCamera initialCamera = const OsmMapCamera()})
    : _camera = initialCamera;

  OsmMapCamera _camera;
  OsmMapCamera get camera => _camera;

  void Function(OsmMapCamera target, Duration duration)? _onFlyTo;
  VoidCallback? _onCancelMotion;

  void updateCamera(OsmMapCamera next) {
    _camera = next;
    notifyListeners();
  }

  void jumpTo(double lat, double lon, double zoom, {double maxZoom = 18.0}) {
    _onCancelMotion?.call();
    updateCamera(
      OsmMapCamera(
        centerLat: lat.clamp(-80.0, 80.0),
        centerLon: GlobeCamera.wrapLongitude(lon),
        zoom: zoom.clamp(_minOsmZoom, maxZoom),
      ),
    );
  }

  void flyTo(
    double lat,
    double lon, {
    double? zoom,
    double maxZoom = 18.0,
    Duration duration = const Duration(milliseconds: 520),
  }) {
    final target = _camera.copyWith(
      centerLat: lat,
      centerLon: lon,
      zoom: zoom ?? _camera.zoom,
      maxZoom: maxZoom,
    );
    if (_onFlyTo != null) {
      _onFlyTo!(target, duration);
    } else {
      updateCamera(target);
    }
  }

  void zoomBy(double delta, {double maxZoom = 18.0}) {
    final target = _camera.copyWith(
      zoom: _camera.zoom + delta,
      maxZoom: maxZoom,
    );
    if (_onFlyTo != null) {
      _onFlyTo!(target, const Duration(milliseconds: 200));
    } else {
      updateCamera(target);
    }
  }

  void nudge(double dxPx, double dyPx) {
    _onCancelMotion?.call();
    final ws = _tileSize * math.pow(2.0, _camera.zoom).toDouble();
    final nx = (lonToNormX(_camera.centerLon) * ws - dxPx) / ws;
    final ny = (latToNormY(_camera.centerLat) * ws - dyPx) / ws;
    updateCamera(
      OsmMapCamera(
        centerLat: normYToLat(ny.clamp(0.02, 0.98)).clamp(-80.0, 80.0),
        centerLon: normXToLon((nx % 1.0 + 1.0) % 1.0),
        zoom: _camera.zoom,
      ),
    );
  }
}

/// Interactive OpenStreetMap slippy-tile widget with switchable skins, Natural Earth
/// country borders overlay, seamless ±180° Oceania wrapping, and radio station clusters.
class OsmMap extends StatefulWidget {
  const OsmMap({
    super.key,
    required this.controller,
    required this.tileCache,
    required this.skin,
    required this.stations,
    required this.onClusterTap,
    this.onBeaconDoubleTap,
    this.podcastHubs = const [],
    this.onPodcastHubTap,
    this.showBorders = true,
    this.activeStation,
    this.selectedClusterId,
    this.isPlaying = false,
    this.active = true,
  });

  final OsmMapController controller;
  final MapTileCache tileCache;
  final MapSkin skin;
  final List<RadioStation> stations;
  final bool showBorders;
  final RadioStation? activeStation;
  final String? selectedClusterId;
  final bool isPlaying;
  final bool active;
  final void Function(GlobeCluster cluster) onClusterTap;
  final void Function(RadioStation station)? onBeaconDoubleTap;
  final List<PodcastMapHub> podcastHubs;
  final void Function(PodcastMapHub hub, GlobeCluster? overlappingCluster)?
      onPodcastHubTap;

  @override
  State<OsmMap> createState() => _OsmMapState();
}

class _OsmMapState extends State<OsmMap> with TickerProviderStateMixin {
  final LinkedHashMap<String, ui.Image> _images = LinkedHashMap();
  final Set<String> _decoding = <String>{};

  WorldMapGeometry? _geometry;
  List<GlobeCluster> _clusters = const [];
  int _lastClusterZoomInt = -1;

  late final Ticker _ticker;
  Duration _lastTick = Duration.zero;
  double _pulsePhase = 0.0;
  double _velX = 0.0;
  double _velY = 0.0;
  bool _dragging = false;

  late final AnimationController _flyController;
  OsmMapCamera? _flyFrom;
  OsmMapCamera? _flyTo;

  GlobeCluster? _hoveredCluster;
  Offset? _hoverPos;
  Size _viewportSize = Size.zero;
  int _paintVersion = 0;

  void _attachController(OsmMapController ctrl) {
    ctrl._onFlyTo = _startFlyTo;
    ctrl._onCancelMotion = _cancelMotion;
    ctrl.addListener(_onCameraChanged);
  }

  void _detachController(OsmMapController ctrl) {
    if (ctrl._onFlyTo == _startFlyTo) ctrl._onFlyTo = null;
    if (ctrl._onCancelMotion == _cancelMotion) ctrl._onCancelMotion = null;
    ctrl.removeListener(_onCameraChanged);
  }

  @override
  void initState() {
    super.initState();
    _attachController(widget.controller);

    _flyController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    )..addListener(_onFlyTick);

    _ticker = createTicker(_onFrameTick);
    _syncTickerState();

    _recomputeClusters(force: true);
    unawaited(_loadGeometry());
  }

  Future<void> _loadGeometry() async {
    try {
      final geom = await WorldMapGeometry.load();
      if (!mounted) return;
      setState(() => _geometry = geom);
    } on Object {
      // Map tiles still work even if bundled border JSON is unavailable.
    }
  }

  @override
  void didUpdateWidget(covariant OsmMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _detachController(oldWidget.controller);
      _attachController(widget.controller);
    }
    if (oldWidget.skin.id != widget.skin.id) {
      widget.tileCache.bumpGeneration();
      if (widget.controller.camera.zoom > widget.skin.maxZoom) {
        widget.controller.updateCamera(
          widget.controller.camera.copyWith(
            zoom: widget.skin.maxZoom.toDouble(),
            maxZoom: widget.skin.maxZoom.toDouble(),
          ),
        );
      }
    }
    if (!identical(oldWidget.stations, widget.stations)) {
      _hoveredCluster = null;
      _recomputeClusters(force: true);
    }
    if (oldWidget.active != widget.active ||
        oldWidget.isPlaying != widget.isPlaying) {
      _syncTickerState();
    }
  }

  @override
  void dispose() {
    widget.tileCache.bumpGeneration();
    _detachController(widget.controller);
    _ticker.dispose();
    _flyController.dispose();
    for (final img in _images.values) {
      img.dispose();
    }
    _images.clear();
    super.dispose();
  }

  bool get _needsTicker =>
      widget.active &&
      (widget.isPlaying || _velX.abs() > 8.0 || _velY.abs() > 8.0);

  void _syncTickerState() {
    if (_needsTicker) {
      if (!_ticker.isActive) {
        _lastTick = Duration.zero;
        _ticker.start();
      }
      _ticker.muted = false;
    } else if (_ticker.isActive) {
      _ticker.stop();
    }
  }

  void _cancelMotion() {
    _flyController.stop();
    _velX = 0;
    _velY = 0;
    _syncTickerState();
  }

  void _startFlyTo(OsmMapCamera target, Duration duration) {
    _velX = 0;
    _velY = 0;
    _flyFrom = widget.controller.camera;
    _flyTo = target;
    widget.tileCache.bumpGeneration();
    _flyController.duration = duration;
    _flyController.forward(from: 0);
  }

  void _onFlyTick() {
    if (_flyFrom == null || _flyTo == null) return;
    final t = Curves.easeOutCubic.transform(_flyController.value);
    widget.controller.updateCamera(OsmMapCamera.lerp(_flyFrom!, _flyTo!, t));
  }

  void _onCameraChanged() {
    _recomputeClusters();
    if (mounted) setState(() {});
  }

  void _recomputeClusters({bool force = false}) {
    final zi = widget.controller.camera.zoom.round();
    if (!force && zi == _lastClusterZoomInt) return;
    _lastClusterZoomInt = zi;
    _clusters = clusterStationsForOsm(
      widget.stations,
      zoom: widget.controller.camera.zoom,
    );
    if (_hoveredCluster != null &&
        !_clusters.any((c) => c.id == _hoveredCluster!.id)) {
      _hoveredCluster = null;
    }
  }

  void _onFrameTick(Duration elapsed) {
    if (_lastTick == Duration.zero) {
      _lastTick = elapsed;
      return;
    }
    final dt = ((elapsed - _lastTick).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _lastTick = elapsed;

    var needsPaint = false;
    if (widget.isPlaying && widget.activeStation?.hasValidGeo == true) {
      _pulsePhase = (_pulsePhase + dt * 0.85) % 1.0;
      needsPaint = true;
    }

    if (!_dragging && !_flyController.isAnimating) {
      if (_velX.abs() > 8.0 || _velY.abs() > 8.0) {
        _panBy(_velX * dt, _velY * dt);
        final damp = math.pow(0.04, dt).toDouble();
        _velX *= damp;
        _velY *= damp;
        if (_velX.abs() <= 8.0) _velX = 0;
        if (_velY.abs() <= 8.0) _velY = 0;
        needsPaint = true;
      }
    }

    if (needsPaint && mounted) {
      setState(() {});
    }
    if (!_needsTicker) {
      _ticker.stop();
    }
  }

  double get _worldSize =>
      _tileSize * math.pow(2.0, widget.controller.camera.zoom).toDouble();

  Offset _geoToScreen(double lat, double lon, Size size) {
    final cam = widget.controller.camera;
    final ws = _worldSize;
    final cxWorld = lonToNormX(cam.centerLon) * ws;
    final cyWorld = latToNormY(cam.centerLat) * ws;
    final pxWorld = lonToNormX(lon) * ws;
    final pyWorld = latToNormY(lat) * ws;

    var dx = pxWorld - cxWorld;
    if (dx > ws * 0.5) {
      dx -= ws;
    } else if (dx < -ws * 0.5) {
      dx += ws;
    }
    return Offset(
      size.width * 0.5 + dx,
      size.height * 0.5 + (pyWorld - cyWorld),
    );
  }

  (double lat, double lon) _screenToGeo(Offset localPos, Size size) {
    final cam = widget.controller.camera;
    final ws = _worldSize;
    final cxWorld = lonToNormX(cam.centerLon) * ws;
    final cyWorld = latToNormY(cam.centerLat) * ws;
    final nx =
        (((cxWorld + (localPos.dx - size.width * 0.5)) / ws) % 1.0 + 1.0) % 1.0;
    final ny = ((cyWorld + (localPos.dy - size.height * 0.5)) / ws).clamp(
      0.0,
      1.0,
    );
    return (normYToLat(ny), normXToLon(nx));
  }

  void _panBy(double dx, double dy) {
    final cam = widget.controller.camera;
    final ws = _worldSize;
    final nx = (((lonToNormX(cam.centerLon) * ws - dx) / ws) % 1.0 + 1.0) % 1.0;
    final ny = ((latToNormY(cam.centerLat) * ws - dy) / ws).clamp(0.02, 0.98);
    widget.controller.updateCamera(
      OsmMapCamera(
        centerLat: normYToLat(ny).clamp(-80.0, 80.0),
        centerLon: normXToLon(nx),
        zoom: cam.zoom,
      ),
    );
  }

  ui.Image? _lookupOrRequestTile(
    String skinId,
    String layer,
    int z,
    int x,
    int y,
  ) {
    final n = 1 << z;
    final wx = ((x % n) + n) % n;
    final key = '$skinId:$layer:$z:$wx:$y';
    final existing = _images.remove(key);
    if (existing != null) {
      _images[key] = existing;
      return existing;
    }
    if (!_decoding.contains(key)) {
      _decoding.add(key);
      unawaited(_fetchAndDecode(key, skinId, layer, z, wx, y));
    }
    return null;
  }

  Future<void> _fetchAndDecode(
    String key,
    String skinId,
    String layer,
    int z,
    int wx,
    int y,
  ) async {
    try {
      final Uint8List? bytes = await widget.tileCache.fetchTile(
        skinId,
        layer,
        z,
        wx,
        y,
      );
      if (bytes == null || !mounted) return;
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        final frame = await codec.getNextFrame();
        if (!mounted) {
          frame.image.dispose();
          return;
        }
        final prev = _images.remove(key);
        prev?.dispose();
        _images[key] = frame.image;
        while (_images.length > _maxDecodedImages) {
          final oldestKey = _images.keys.first;
          _images.remove(oldestKey)?.dispose();
        }
        if (skinId == widget.skin.id && widget.active) {
          setState(() => _paintVersion++);
        }
      } finally {
        codec.dispose();
      }
    } on Object {
      // Failed/corrupt tile is skipped cleanly.
    } finally {
      _decoding.remove(key);
    }
  }

  GlobeCluster? _hitTestCluster(Offset localPos, Size size) {
    if (size.isEmpty || _clusters.isEmpty) return null;
    GlobeCluster? best;
    var bestDist = 18.0;
    for (var i = _clusters.length - 1; i >= 0; i--) {
      final c = _clusters[i];
      final pt = _geoToScreen(c.lat, c.lon, size);
      if (pt.dx < -24 ||
          pt.dx > size.width + 24 ||
          pt.dy < -24 ||
          pt.dy > size.height + 24) {
        continue;
      }
      final d = (pt - localPos).distance;
      final hitR = math.max(12.0, 4.5 + math.log(c.count + 1) * 2.4);
      if (d <= hitR && d < bestDist) {
        bestDist = d;
        best = c;
      }
    }
    return best;
  }

  void _onPanStart(DragStartDetails details) {
    _dragging = true;
    _cancelMotion();
  }

  void _onPanUpdate(DragUpdateDetails details) {
    _panBy(details.delta.dx, details.delta.dy);
  }

  void _onPanEnd(DragEndDetails details) {
    _dragging = false;
    final v = details.velocity.pixelsPerSecond;
    _velX = (v.dx * 0.45).clamp(-1600.0, 1600.0);
    _velY = (v.dy * 0.45).clamp(-1600.0, 1600.0);
    widget.tileCache.bumpGeneration();
    _syncTickerState();
    // Trigger repaint so tiles currently on screen are re-requested even after a slow pan.
    setState(() => _paintVersion++);
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || _viewportSize.isEmpty) return;
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;
    _flyController.stop();
    final step = (-dy / 180.0).clamp(-1.4, 1.4);
    final cam = widget.controller.camera;
    final maxZ = widget.skin.maxZoom.toDouble();
    final newZ = (cam.zoom + step).clamp(_minOsmZoom, maxZ);
    if ((newZ - cam.zoom).abs() < 1e-4) return;

    // Cursor-anchored zoom: keep geographic point under pointer fixed.
    final anchor = event.localPosition;
    final (latA, lonA) = _screenToGeo(anchor, _viewportSize);
    final newWs = _tileSize * math.pow(2.0, newZ).toDouble();
    final pxA = lonToNormX(lonA) * newWs;
    final pyA = latToNormY(latA) * newWs;
    final cxNew =
        (((pxA - (anchor.dx - _viewportSize.width * 0.5)) / newWs) % 1.0 +
            1.0) %
        1.0;
    final cyNew = ((pyA - (anchor.dy - _viewportSize.height * 0.5)) / newWs)
        .clamp(0.02, 0.98);
    widget.tileCache.bumpGeneration();
    widget.controller.updateCamera(
      OsmMapCamera(
        centerLat: normYToLat(cyNew).clamp(-80.0, 80.0),
        centerLon: normXToLon(cxNew),
        zoom: newZ,
      ),
    );
  }

  void _onHover(PointerHoverEvent event) {
    final hit = _hitTestCluster(event.localPosition, _viewportSize);
    if (hit?.id != _hoveredCluster?.id ||
        (hit != null && _hoverPos != event.localPosition)) {
      setState(() {
        _hoveredCluster = hit;
        _hoverPos = hit != null ? event.localPosition : null;
      });
    }
  }

  PodcastMapHub? _hitTestPodcastHub(Offset localPos, Size size) {
    if (size.isEmpty || widget.podcastHubs.isEmpty) return null;
    PodcastMapHub? best;
    var bestDist = 18.0;
    for (final hub in widget.podcastHubs) {
      final pos = _geoToScreen(hub.lat, hub.lon, size);
      if (pos.dx < -24 ||
          pos.dx > size.width + 24 ||
          pos.dy < -24 ||
          pos.dy > size.height + 24) {
        continue;
      }
      final dist = (pos - localPos).distance;
      if (dist < bestDist) {
        bestDist = dist;
        best = hub;
      }
    }
    return best;
  }

  void _onTapUp(TapUpDetails details) {
    final hit = _hitTestCluster(details.localPosition, _viewportSize);
    final hubHit = _hitTestPodcastHub(details.localPosition, _viewportSize);
    if (hubHit != null && widget.onPodcastHubTap != null) {
      widget.onPodcastHubTap!(hubHit, hit);
      return;
    }
    if (hit != null) {
      widget.onClusterTap(hit);
    }
  }

  void _onDoubleTapDown(TapDownDetails details) {
    if (_viewportSize.isEmpty) return;
    final hit = _hitTestCluster(details.localPosition, _viewportSize);
    if (hit != null && hit.count == 1 && widget.onBeaconDoubleTap != null) {
      widget.onBeaconDoubleTap!(hit.primary);
      return;
    }
    final (lat, lon) = _screenToGeo(details.localPosition, _viewportSize);
    widget.controller.flyTo(
      lat,
      lon,
      zoom: math.min(
        widget.skin.maxZoom.toDouble(),
        widget.controller.camera.zoom + 1.5,
      ),
      maxZoom: widget.skin.maxZoom.toDouble(),
      duration: const Duration(milliseconds: 360),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return LayoutBuilder(
      builder: (context, constraints) {
        _viewportSize = constraints.biggest;
        return Listener(
          onPointerDown: (_) {
            _velX = 0;
            _velY = 0;
          },
          onPointerSignal: _onPointerSignal,
          child: MouseRegion(
            cursor: _dragging
                ? SystemMouseCursors.grabbing
                : (_hoveredCluster != null
                      ? SystemMouseCursors.click
                      : SystemMouseCursors.grab),
            onHover: _onHover,
            onExit: (_) {
              if (_hoveredCluster != null) {
                setState(() {
                  _hoveredCluster = null;
                  _hoverPos = null;
                });
              }
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: _onPanStart,
              onPanUpdate: _onPanUpdate,
              onPanEnd: _onPanEnd,
              onTapUp: _onTapUp,
              onDoubleTapDown: _onDoubleTapDown,
              onDoubleTap: () {},
              child: Stack(
                fit: StackFit.expand,
                children: [
                  CustomPaint(
                    painter: _OsmMapPainter(
                      camera: widget.controller.camera,
                      skin: widget.skin,
                      showBorders: widget.showBorders,
                      geometry: _geometry,
                      clusters: _clusters,
                      podcastHubs: widget.podcastHubs,
                      activeStation: widget.activeStation,
                      selectedClusterId: widget.selectedClusterId,
                      hoveredClusterId: _hoveredCluster?.id,
                      isPlaying: widget.isPlaying,
                      pulsePhase: _pulsePhase,
                      accentColor: scheme.primary,
                      images: _images,
                      lookupTile: _lookupOrRequestTile,
                      paintVersion: _paintVersion,
                      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
                    ),
                  ),
                  if (_hoveredCluster != null && _hoverPos != null)
                    _OsmHoverTooltip(
                      cluster: _hoveredCluster!,
                      position: _hoverPos!,
                      viewport: _viewportSize,
                      isDark: isDark,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _OsmMapPainter extends CustomPainter {
  _OsmMapPainter({
    required this.camera,
    required this.skin,
    required this.showBorders,
    required this.geometry,
    required this.clusters,
    required this.podcastHubs,
    required this.activeStation,
    required this.selectedClusterId,
    required this.hoveredClusterId,
    required this.isPlaying,
    required this.pulsePhase,
    required this.accentColor,
    required this.images,
    required this.lookupTile,
    required this.paintVersion,
    required this.devicePixelRatio,
  });

  final OsmMapCamera camera;
  final MapSkin skin;
  final bool showBorders;
  final WorldMapGeometry? geometry;
  final List<GlobeCluster> clusters;
  final List<PodcastMapHub> podcastHubs;
  final RadioStation? activeStation;
  final String? selectedClusterId;
  final String? hoveredClusterId;
  final bool isPlaying;
  final double pulsePhase;
  final Color accentColor;
  final LinkedHashMap<String, ui.Image> images;
  final ui.Image? Function(String skinId, String layer, int z, int x, int y)
  lookupTile;
  final int paintVersion;
  final double devicePixelRatio;

  /// Tile level for the current zoom: rounded (tiles are scaled by at most
  /// ~1.41x), plus extra levels for sharp imagery on HiDPI screens.
  int _tileZoom(int extraLevels) =>
      (camera.zoom + extraLevels + 0.5).floor().clamp(2, skin.maxZoom);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    // Base ocean backdrop while initial tiles arrive
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = Color(skin.globeOceanPoleArgb),
    );

    // Text-free imagery loads one level deeper per doubling of the screen
    // scale (crisp on HiDPI); tiles with labels keep their level so text stays
    // readable.
    final hidpiExtra = skin.hidpiBase
        ? (math.log(math.max(1.0, devicePixelRatio)) / math.ln2).round()
        : 0;
    final baseZ = _tileZoom(hidpiExtra);
    final labelZ = _tileZoom(0);
    final ws = _tileSize * math.pow(2.0, camera.zoom).toDouble();
    final cxWorld = lonToNormX(camera.centerLon) * ws;
    final cyWorld = latToNormY(camera.centerLat) * ws;

    // 1. Base map tiles
    _paintTileLayer(
      canvas,
      'base',
      baseZ,
      math.pow(2.0, camera.zoom - baseZ).toDouble(),
      cxWorld,
      cyWorld,
      size,
    );

    // 2. Vector country borders (Natural Earth)
    if (showBorders && geometry != null) {
      _paintCountryBorders(canvas, size, ws, cxWorld, cyWorld);
    }

    // 3. Label overlay tiles (above borders so place names stay crisp)
    if (skin.overlayUrl != null) {
      _paintTileLayer(
        canvas,
        'overlay',
        labelZ,
        math.pow(2.0, camera.zoom - labelZ).toDouble(),
        cxWorld,
        cyWorld,
        size,
      );
    }

    // 4. Radio station clusters & active broadcast pulse
    _paintStations(canvas, size, ws, cxWorld, cyWorld);

    canvas.restore();
  }

  void _paintTileLayer(
    Canvas canvas,
    String layer,
    int tileZ,
    double scale,
    double cxWorld,
    double cyWorld,
    Size size,
  ) {
    final n = 1 << tileZ;
    final tilePx = _tileSize * scale;
    final halfW = size.width * 0.5;
    final halfH = size.height * 0.5;

    final tx0 = ((cxWorld - halfW) / tilePx).floor();
    final tx1 = ((cxWorld + halfW) / tilePx).floor();
    final ty0 = math.max(0, ((cyWorld - halfH) / tilePx).floor());
    final ty1 = math.min(n - 1, ((cyWorld + halfH) / tilePx).floor());

    // Medium = bilinear with mipmaps: smooth when tiles are drawn smaller.
    final imgPaint = Paint()..filterQuality = FilterQuality.medium;

    for (var ty = ty0; ty <= ty1; ty++) {
      final sy = halfH + (ty * tilePx - cyWorld);
      for (var tx = tx0; tx <= tx1; tx++) {
        final sx = halfW + (tx * tilePx - cxWorld);
        final wx = ((tx % n) + n) % n;
        final dst = Rect.fromLTWH(sx, sy, tilePx + 0.6, tilePx + 0.6);
        final img = lookupTile(skin.id, layer, tileZ, wx, ty);
        if (img != null) {
          final src = Rect.fromLTWH(
            0,
            0,
            img.width.toDouble(),
            img.height.toDouble(),
          );
          canvas.drawImageRect(img, src, dst, imgPaint);
        } else if (layer == 'base' && tileZ > 2) {
          _paintParentFallback(canvas, tileZ, wx, ty, dst, imgPaint);
        }
      }
    }
  }

  void _paintParentFallback(
    Canvas canvas,
    int tileZ,
    int wx,
    int ty,
    Rect dst,
    Paint imgPaint,
  ) {
    for (final dz in const [1, 2, 3]) {
      final pz = tileZ - dz;
      if (pz < 2) break;
      final factor = 1 << dz;
      final px = wx >> dz;
      final py = ty >> dz;
      final key = '${skin.id}:base:$pz:$px:$py';
      final parent = images[key];
      if (parent != null) {
        final subX = wx - (px << dz);
        final subY = ty - (py << dz);
        final subW = parent.width / factor;
        final subH = parent.height / factor;
        final src = Rect.fromLTWH(subX * subW, subY * subH, subW, subH);
        canvas.drawImageRect(parent, src, dst, imgPaint);
        return;
      }
    }
  }

  void _paintCountryBorders(
    Canvas canvas,
    Size size,
    double ws,
    double cxWorld,
    double cyWorld,
  ) {
    final rings = geometry!.mercatorBorders;
    if (rings.isEmpty) return;

    final halfW = size.width * 0.5;
    final halfH = size.height * 0.5;
    final minCopy = ((cxWorld - halfW) / ws).floor();
    final maxCopy = ((cxWorld + halfW) / ws).floor();
    final visMinY = ((cyWorld - halfH) / ws).clamp(0.0, 1.0);
    final visMaxY = ((cyWorld + halfH) / ws).clamp(0.0, 1.0);

    final borderPaint = Paint()
      ..color = Color(skin.borderColorArgb)
      ..strokeWidth = camera.zoom < 5.0 ? 1.15 : 1.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final path = Path();
    for (var copy = minCopy; copy <= maxCopy; copy++) {
      final xOff = copy * ws;
      final visMinX = (cxWorld - halfW - xOff) / ws;
      final visMaxX = (cxWorld + halfW - xOff) / ws;
      for (final ring in rings) {
        if (ring.maxY < visMinY || ring.minY > visMaxY) continue;
        if (ring.maxX < visMinX || ring.minX > visMaxX) continue;
        final pts = ring.points;
        path.moveTo(
          halfW + (pts[0].$1 * ws + xOff - cxWorld),
          halfH + (pts[0].$2 * ws - cyWorld),
        );
        for (var i = 1; i < pts.length; i++) {
          path.lineTo(
            halfW + (pts[i].$1 * ws + xOff - cxWorld),
            halfH + (pts[i].$2 * ws - cyWorld),
          );
        }
      }
    }
    canvas.drawPath(path, borderPaint);
  }

  Offset _project(
    double lat,
    double lon,
    Size size,
    double ws,
    double cxWorld,
    double cyWorld,
  ) {
    final px = lonToNormX(lon) * ws;
    final py = latToNormY(lat) * ws;
    var dx = px - cxWorld;
    if (dx > ws * 0.5) {
      dx -= ws;
    } else if (dx < -ws * 0.5) {
      dx += ws;
    }
    return Offset(size.width * 0.5 + dx, size.height * 0.5 + (py - cyWorld));
  }

  void _paintStations(
    Canvas canvas,
    Size size,
    double ws,
    double cxWorld,
    double cyWorld,
  ) {
    final beaconBase = skin.isDark
        ? const Color(0xFF34D399)
        : const Color(0xFF059669);
    final activeUuid = activeStation?.uuid;

    for (final cl in clusters) {
      final pos = _project(cl.lat, cl.lon, size, ws, cxWorld, cyWorld);
      if (pos.dx < -28 ||
          pos.dx > size.width + 28 ||
          pos.dy < -28 ||
          pos.dy > size.height + 28) {
        continue;
      }
      final isHov = cl.id == hoveredClusterId;
      final isSel = cl.id == selectedClusterId;
      final hasActive =
          activeUuid != null && cl.stations.any((s) => s.uuid == activeUuid);
      final color = (isSel || hasActive) ? accentColor : beaconBase;
      final dotR = 3.6 + cl.glowWeight * 5.2 + ((isHov || isSel) ? 2.0 : 0.0);

      // Glow halo
      final haloR = dotR * ((isHov || isSel) ? 2.9 : 2.3);
      canvas.drawCircle(
        pos,
        haloR,
        Paint()
          ..shader = ui.Gradient.radial(pos, haloR, [
            color.withValues(alpha: 0.50),
            color.withValues(alpha: 0.0),
          ]),
      );

      // Dark contrast ring for crisp readability over satellite/light tiles
      canvas.drawCircle(
        pos,
        dotR + 1.2,
        Paint()..color = const Color(0xB80D121F),
      );

      // Solid core
      canvas.drawCircle(
        pos,
        dotR,
        Paint()..color = color.withValues(alpha: 0.96),
      );

      if (cl.count >= 3 || isHov || isSel) {
        canvas.drawCircle(
          pos,
          dotR * 0.36,
          Paint()..color = Colors.white.withValues(alpha: 0.92),
        );
      }

      if (isHov || isSel) {
        canvas.drawCircle(
          pos,
          dotR + 3.2,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.94)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.7,
        );
      }
    }

    // Podcast hubs & located subscriptions (violet ring + dot)
    const hubColor = Color(0xFFA78BFA);
    for (final hub in podcastHubs) {
      final pos = _project(hub.lat, hub.lon, size, ws, cxWorld, cyWorld);
      if (pos.dx < -24 ||
          pos.dx > size.width + 24 ||
          pos.dy < -24 ||
          pos.dy > size.height + 24) {
        continue;
      }
      canvas.drawCircle(
        pos,
        8.0,
        Paint()
          ..color = const Color(0xFF141824).withValues(alpha: 0.85)
          ..style = PaintingStyle.fill,
      );
      canvas.drawCircle(
        pos,
        7.5,
        Paint()
          ..color = hubColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
      canvas.drawCircle(pos, 3.8, Paint()..color = hubColor);
    }

    // Active broadcast radar pulse rings
    final act = activeStation;
    if (act != null && act.hasValidGeo) {
      final pos = _project(act.lat!, act.lon!, size, ws, cxWorld, cyWorld);
      if (pos.dx >= -40 &&
          pos.dx <= size.width + 40 &&
          pos.dy >= -40 &&
          pos.dy <= size.height + 40) {
        if (isPlaying) {
          for (final offset in const [0.0, 0.5]) {
            final phase = (pulsePhase + offset) % 1.0;
            final pr = 8.0 + phase * 28.0;
            final pa = (1.0 - phase) * 0.78;
            canvas.drawCircle(
              pos,
              pr,
              Paint()
                ..color = accentColor.withValues(alpha: pa)
                ..style = PaintingStyle.stroke
                ..strokeWidth = 2.2 - phase * 1.1,
            );
          }
        }
        canvas.drawCircle(pos, 8.2, Paint()..color = const Color(0xD90D121F));
        canvas.drawCircle(pos, 6.8, Paint()..color = accentColor);
        canvas.drawCircle(pos, 2.8, Paint()..color = Colors.white);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _OsmMapPainter oldDelegate) =>
      oldDelegate.camera.centerLat != camera.centerLat ||
      oldDelegate.camera.centerLon != camera.centerLon ||
      oldDelegate.camera.zoom != camera.zoom ||
      oldDelegate.skin.id != skin.id ||
      oldDelegate.showBorders != showBorders ||
      oldDelegate.geometry != geometry ||
      oldDelegate.clusters != clusters ||
      !identical(oldDelegate.podcastHubs, podcastHubs) ||
      oldDelegate.podcastHubs.length != podcastHubs.length ||
      oldDelegate.activeStation != activeStation ||
      oldDelegate.selectedClusterId != selectedClusterId ||
      oldDelegate.hoveredClusterId != hoveredClusterId ||
      oldDelegate.isPlaying != isPlaying ||
      oldDelegate.pulsePhase != pulsePhase ||
      oldDelegate.accentColor != accentColor ||
      oldDelegate.paintVersion != paintVersion ||
      oldDelegate.devicePixelRatio != devicePixelRatio;
}

class _OsmHoverTooltip extends StatelessWidget {
  const _OsmHoverTooltip({
    required this.cluster,
    required this.position,
    required this.viewport,
    required this.isDark,
  });

  final GlobeCluster cluster;
  final Offset position;
  final Size viewport;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final primary = cluster.primary;
    final title = cluster.title;
    final sub = cluster.count == 1
        ? [
            if (primary.locationLabel.isNotEmpty) primary.locationLabel,
            if (primary.qualityLabel.isNotEmpty) primary.qualityLabel,
            if (primary.estimatedGeo) tr('approx.'),
          ].join(' · ')
        : trf('{0} stations · {1}', [cluster.count, primary.displayName]);

    const maxW = 260.0;
    final left = (position.dx + 14)
        .clamp(8.0, math.max(8.0, viewport.width - maxW - 8))
        .toDouble();
    final top = (position.dy - 54)
        .clamp(8.0, math.max(8.0, viewport.height - 64))
        .toDouble();

    return Positioned(
      left: left,
      top: top,
      child: IgnorePointer(
        child: Container(
          constraints: const BoxConstraints(maxWidth: maxW),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: (isDark ? const Color(0xEB151A26) : const Color(0xF5FAFAFC)),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: scheme.primary.withValues(alpha: 0.55)),
            boxShadow: const [
              BoxShadow(
                color: Color(0x38000000),
                blurRadius: 10,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (sub.isNotEmpty)
                Text(
                  sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
