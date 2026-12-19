import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'globe_texture.dart';

/// Controller for commanding the 3D Earth globe (fly-to, zoom, rotate, reset).
class EarthGlobeController extends ChangeNotifier {
  EarthGlobeController({
    GlobeCamera initialCamera = const GlobeCamera(
      centerLatDeg: 32.0,
      centerLonDeg: 10.0,
      zoom: 1.05,
    ),
  }) : _camera = initialCamera;

  GlobeCamera _camera;
  GlobeCamera get camera => _camera;

  void Function(GlobeCamera target, Duration duration)? _onFlyTo;
  VoidCallback? _onCancelMotion;

  void updateCamera(GlobeCamera next) {
    _camera = next;
    notifyListeners();
  }

  /// Smoothly animates the globe to center on `(latDeg, lonDeg)`.
  void flyTo(
    double latDeg,
    double lonDeg, {
    double? zoom,
    Duration duration = const Duration(milliseconds: 680),
  }) {
    final target = _camera.copyWith(
      centerLatDeg: latDeg,
      centerLonDeg: lonDeg,
      zoom: zoom ?? math.max(_camera.zoom, 1.55),
    );
    if (_onFlyTo != null) {
      _onFlyTo!(target, duration);
    } else {
      updateCamera(target);
    }
  }

  void zoomBy(double factor) {
    final target = _camera.copyWith(zoom: _camera.zoom * factor);
    if (_onFlyTo != null) {
      _onFlyTo!(target, const Duration(milliseconds: 220));
    } else {
      updateCamera(target);
    }
  }

  void nudge(double dLatDeg, double dLonDeg) {
    _onCancelMotion?.call();
    final stepScale = 1.0 / _camera.zoom;
    updateCamera(
      _camera.copyWith(
        centerLatDeg: _camera.centerLatDeg + dLatDeg * stepScale,
        centerLonDeg: _camera.centerLonDeg + dLonDeg * stepScale,
      ),
    );
  }

  void resetView() {
    flyTo(30.0, 10.0, zoom: 1.05);
  }
}

/// Interactive 3D Earth globe ("Erdkugel") rendered via GLSL raycast shader + Natural Earth texture,
/// with mouse-drag inertia, scroll-wheel zoom, fly-to animation, glowing station clusters,
/// active broadcast pulse beacon, hover tooltips, and click selection.
class EarthGlobe extends StatefulWidget {
  const EarthGlobe({
    super.key,
    required this.controller,
    required this.stations,
    required this.onClusterTap,
    this.onBeaconDoubleTap,
    this.podcastHubs = const [],
    this.onPodcastHubTap,
    this.activeStation,
    this.selectedClusterId,
    this.skin,
    this.autoRotate = true,
    this.dayNight = true,
    this.isPlaying = false,
    this.active = true,
  });

  final EarthGlobeController controller;
  final List<RadioStation> stations;
  final RadioStation? activeStation;
  final String? selectedClusterId;
  final MapSkin? skin;
  final bool autoRotate;
  final bool dayNight;
  final bool isPlaying;
  final bool active;
  final void Function(GlobeCluster cluster) onClusterTap;
  final void Function(RadioStation station)? onBeaconDoubleTap;
  final List<PodcastMapHub> podcastHubs;
  final void Function(PodcastMapHub hub, GlobeCluster? overlappingCluster)?
      onPodcastHubTap;

  @override
  State<EarthGlobe> createState() => _EarthGlobeState();
}

class _EarthGlobeState extends State<EarthGlobe> with TickerProviderStateMixin {
  ui.FragmentShader? _shader;
  ui.Image? _earthTexture;
  WorldMapGeometry? _geometry;
  Brightness? _textureBrightness;
  int? _textureAccentArgb;
  String? _textureSkinId;
  bool _loadingTexture = false;
  (Brightness, Color, MapSkin?)? _pendingTextureRequest;

  // Spatial clusters recomputed only when stations or zoom tier changes.
  List<GlobeCluster> _clusters = const [];
  int _lastZoomBucket = -1;

  // Drag inertia + auto-rotate + pulse animation ticker.
  late final Ticker _ticker;
  Duration _lastTick = Duration.zero;
  double _velLon = 0.0; // deg/sec
  double _velLat = 0.0; // deg/sec
  bool _dragging = false;
  double _pulsePhase = 0.0;

  // Smooth fly-to animation.
  late final AnimationController _flyController;
  GlobeCamera? _flyFrom;
  GlobeCamera? _flyTo;

  // Hover tracking.
  GlobeCluster? _hoveredCluster;
  Offset? _hoverScreenPos;
  Size _viewportSize = Size.zero;

  void _attachController(EarthGlobeController ctrl) {
    ctrl._onFlyTo = _startFlyTo;
    ctrl._onCancelMotion = _cancelMotion;
    ctrl.addListener(_onCameraChanged);
  }

  void _detachController(EarthGlobeController ctrl) {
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
      duration: const Duration(milliseconds: 680),
    )..addListener(_onFlyTick);

    _ticker = createTicker(_onFrameTick)..start();
    _ticker.muted = !widget.active;

    _recomputeClusters();
    unawaited(_initGraphics());
  }

  @override
  void didUpdateWidget(covariant EarthGlobe oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _ticker.muted = !widget.active;
      if (widget.active) _lastTick = Duration.zero;
    }
    if (oldWidget.controller != widget.controller) {
      _detachController(oldWidget.controller);
      _attachController(widget.controller);
    }
    if (!identical(oldWidget.stations, widget.stations)) {
      _hoveredCluster = null;
      _recomputeClusters(force: true);
    }
    if (oldWidget.skin?.id != widget.skin?.id && _geometry != null) {
      final theme = Theme.of(context);
      unawaited(
        _rebuildTexture(
          theme.brightness,
          theme.colorScheme.primary,
          widget.skin,
        ),
      );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final theme = Theme.of(context);
    final accentArgb = theme.colorScheme.primary.toARGB32();
    if (_geometry != null &&
        (_textureBrightness != theme.brightness ||
            _textureAccentArgb != accentArgb ||
            _textureSkinId != widget.skin?.id)) {
      unawaited(
        _rebuildTexture(
          theme.brightness,
          theme.colorScheme.primary,
          widget.skin,
        ),
      );
    }
  }

  @override
  void dispose() {
    _detachController(widget.controller);
    _ticker.dispose();
    _flyController.dispose();
    _shader?.dispose();
    _earthTexture?.dispose();
    super.dispose();
  }

  void _cancelMotion() {
    _flyController.stop();
    _velLat = 0;
    _velLon = 0;
  }

  Future<void> _initGraphics() async {
    try {
      final results = await Future.wait([
        ui.FragmentProgram.fromAsset('shaders/earth.frag'),
        WorldMapGeometry.load(),
      ]);
      if (!mounted) return;
      _shader = (results[0] as ui.FragmentProgram).fragmentShader();
      _geometry = results[1] as WorldMapGeometry;
      final theme = Theme.of(context);
      await _rebuildTexture(
        theme.brightness,
        theme.colorScheme.primary,
        widget.skin,
      );
    } on Object {
      // Headless / test environment without shaders falls back gracefully to Canvas sphere.
      try {
        _geometry ??= await WorldMapGeometry.load();
        if (mounted) setState(() {});
      } on Object {
        // Plain fallback sphere still renders cleanly.
      }
    }
  }

  Future<void> _rebuildTexture(
    Brightness brightness,
    Color accent,
    MapSkin? skin,
  ) async {
    final geom = _geometry;
    if (geom == null) return;
    if (_loadingTexture) {
      // Queue latest theme/skin change instead of dropping it while a build is in flight.
      _pendingTextureRequest = (brightness, accent, skin);
      return;
    }
    _loadingTexture = true;
    final targetArgb = accent.toARGB32();
    try {
      final image = await buildEarthTexture(
        geometry: geom,
        brightness: brightness,
        accent: accent,
        skin: skin,
      );
      if (!mounted) {
        image.dispose();
        return;
      }
      final prev = _earthTexture;
      setState(() {
        _earthTexture = image;
        _textureBrightness = brightness;
        _textureAccentArgb = targetArgb;
        _textureSkinId = skin?.id;
      });
      prev?.dispose();
    } on Object {
      // Keep previous texture or vector fallback.
    } finally {
      _loadingTexture = false;
      final pending = _pendingTextureRequest;
      _pendingTextureRequest = null;
      if (pending != null && mounted) {
        unawaited(_rebuildTexture(pending.$1, pending.$2, pending.$3));
      }
    }
  }

  int _zoomBucket(double zoom) => switch (zoom) {
    < 1.35 => 0,
    < 2.1 => 1,
    < 3.4 => 2,
    < 4.8 => 3,
    _ => 4,
  };

  void _recomputeClusters({bool force = false}) {
    final bucket = _zoomBucket(widget.controller.camera.zoom);
    if (!force && bucket == _lastZoomBucket) return;
    _lastZoomBucket = bucket;
    _clusters = clusterStations(
      widget.stations,
      zoom: widget.controller.camera.zoom,
    );
    if (_hoveredCluster != null &&
        !_clusters.any((c) => c.id == _hoveredCluster!.id)) {
      _hoveredCluster = null;
    }
  }

  void _onCameraChanged() {
    _recomputeClusters();
    if (mounted) setState(() {});
  }

  void _startFlyTo(GlobeCamera target, Duration duration) {
    _velLat = 0;
    _velLon = 0;
    _flyFrom = widget.controller.camera;
    _flyTo = target;
    _flyController.duration = duration;
    _flyController.forward(from: 0);
  }

  void _onFlyTick() {
    if (_flyFrom == null || _flyTo == null) return;
    final t = Curves.easeOutCubic.transform(_flyController.value);
    widget.controller.updateCamera(GlobeCamera.lerp(_flyFrom!, _flyTo!, t));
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
      if (_velLon.abs() > 0.15 || _velLat.abs() > 0.15) {
        final cam = widget.controller.camera;
        widget.controller.updateCamera(
          cam.copyWith(
            centerLatDeg: cam.centerLatDeg + _velLat * dt,
            centerLonDeg: cam.centerLonDeg + _velLon * dt,
          ),
        );
        final damp = math.pow(0.06, dt).toDouble();
        _velLon *= damp;
        _velLat *= damp;
        return;
      } else if (widget.autoRotate &&
          _hoveredCluster == null &&
          !widget.isPlaying &&
          widget.selectedClusterId == null) {
        final cam = widget.controller.camera;
        widget.controller.updateCamera(
          cam.copyWith(centerLonDeg: cam.centerLonDeg + 2.8 * dt),
        );
        return;
      }
    }

    if (needsPaint && mounted) setState(() {});
  }

  GlobeCluster? _hitTestCluster(Offset localPos, Size size) {
    if (size.isEmpty || _clusters.isEmpty) return null;
    final cam = widget.controller.camera;
    final cx = size.width / 2;
    final cy = size.height / 2;
    final radius = cam.sphereRadius(size.width, size.height);

    GlobeCluster? best;
    var bestDist = double.infinity;
    for (var i = _clusters.length - 1; i >= 0; i--) {
      final c = _clusters[i];
      final p = cam.project(c.lat, c.lon, cx: cx, cy: cy, radius: radius);
      if (!p.visible) continue;
      final d = (Offset(p.dx, p.dy) - localPos).distance;
      final hitRadius = math.max(13.0, 9.0 + c.glowWeight * 7.0);
      if (d <= hitRadius && d < bestDist) {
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
    if (_viewportSize.isEmpty) return;
    final cam = widget.controller.camera;
    final radius = cam.sphereRadius(_viewportSize.width, _viewportSize.height);
    if (radius <= 0) return;

    final degPerPx = (180.0 / math.pi) / radius;
    final dLon = -details.delta.dx * degPerPx;
    final dLat = details.delta.dy * degPerPx;

    widget.controller.updateCamera(
      cam.copyWith(
        centerLatDeg: cam.centerLatDeg + dLat,
        centerLonDeg: cam.centerLonDeg + dLon,
      ),
    );
  }

  void _onPanEnd(DragEndDetails details) {
    _dragging = false;
    if (_viewportSize.isEmpty) return;
    final cam = widget.controller.camera;
    final radius = cam.sphereRadius(_viewportSize.width, _viewportSize.height);
    if (radius <= 0) return;
    // Use GestureDetector's tracked release velocity so pausing before release doesn't fling.
    final v = details.velocity.pixelsPerSecond;
    final degPerPx = (180.0 / math.pi) / radius;
    _velLon = (-v.dx * degPerPx * 0.55).clamp(-140.0, 140.0);
    _velLat = (v.dy * degPerPx * 0.55).clamp(-90.0, 90.0);
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;
    _flyController.stop();
    // Scale proportionally so smooth touchpad micro-scrolls don't jump zoom levels.
    final notches = (-dy / 100.0).clamp(-2.5, 2.5);
    final factor = math.pow(1.16, notches).toDouble();
    final cam = widget.controller.camera;
    widget.controller.updateCamera(cam.copyWith(zoom: cam.zoom * factor));
  }

  void _onHover(PointerHoverEvent event) {
    final hit = _hitTestCluster(event.localPosition, _viewportSize);
    if (hit?.id != _hoveredCluster?.id ||
        (hit != null && _hoverScreenPos != event.localPosition)) {
      setState(() {
        _hoveredCluster = hit;
        _hoverScreenPos = hit != null ? event.localPosition : null;
      });
    }
  }

  PodcastMapHub? _hitTestPodcastHub(Offset localPos, Size size) {
    if (size.isEmpty || widget.podcastHubs.isEmpty) return null;
    final cam = widget.controller.camera;
    final cx = size.width / 2;
    final cy = size.height / 2;
    final radius = cam.sphereRadius(size.width, size.height);
    PodcastMapHub? best;
    var bestDist = 18.0;
    for (final hub in widget.podcastHubs) {
      final pt = cam.project(hub.lat, hub.lon, cx: cx, cy: cy, radius: radius);
      if (!pt.visible) continue;
      final dist = (Offset(pt.dx, pt.dy) - localPos).distance;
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
    final cam = widget.controller.camera;
    final cx = _viewportSize.width / 2;
    final cy = _viewportSize.height / 2;
    final r = cam.sphereRadius(_viewportSize.width, _viewportSize.height);
    final hitGeo = cam.unproject(
      details.localPosition.dx,
      details.localPosition.dy,
      cx: cx,
      cy: cy,
      radius: r,
    );
    if (hitGeo != null) {
      widget.controller.flyTo(
        hitGeo.$1,
        hitGeo.$2,
        zoom: math.min(GlobeCamera.maxZoom, cam.zoom * 1.65),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return LayoutBuilder(
      builder: (context, constraints) {
        _viewportSize = constraints.biggest;
        return Listener(
          onPointerDown: (_) {
            // Stop ongoing momentum immediately on touch/click.
            _velLat = 0;
            _velLon = 0;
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
                  _hoverScreenPos = null;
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
                  RepaintBoundary(
                    child: CustomPaint(
                      painter: _GlobePainter(
                        camera: widget.controller.camera,
                        shader: _shader,
                        texture: _earthTexture,
                        clusters: _clusters,
                        podcastHubs: widget.podcastHubs,
                        activeStation: widget.activeStation,
                        selectedClusterId: widget.selectedClusterId,
                        hoveredClusterId: _hoveredCluster?.id,
                        pulsePhase: _pulsePhase,
                        isPlaying: widget.isPlaying,
                        dayNight: widget.dayNight,
                        isDark: isDark,
                        accent: scheme.primary,
                        beaconColor: isDark
                            ? const Color(0xFF34D399)
                            : const Color(0xFF059669),
                      ),
                    ),
                  ),
                  if (_hoveredCluster != null && _hoverScreenPos != null)
                    _HoverTooltip(
                      cluster: _hoveredCluster!,
                      anchor: _hoverScreenPos!,
                      viewport: _viewportSize,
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

class _GlobePainter extends CustomPainter {
  const _GlobePainter({
    required this.camera,
    required this.shader,
    required this.texture,
    required this.clusters,
    required this.podcastHubs,
    required this.activeStation,
    required this.selectedClusterId,
    required this.hoveredClusterId,
    required this.pulsePhase,
    required this.isPlaying,
    required this.dayNight,
    required this.isDark,
    required this.accent,
    required this.beaconColor,
  });

  final GlobeCamera camera;
  final ui.FragmentShader? shader;
  final ui.Image? texture;
  final List<GlobeCluster> clusters;
  final List<PodcastMapHub> podcastHubs;
  final RadioStation? activeStation;
  final String? selectedClusterId;
  final String? hoveredClusterId;
  final double pulsePhase;
  final bool isPlaying;
  final bool dayNight;
  final bool isDark;
  final Color accent;
  final Color beaconColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    try {
      _paintClipped(canvas, size);
    } finally {
      canvas.restore();
    }
  }

  void _paintClipped(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final radius = camera.sphereRadius(size.width, size.height);
    if (radius < 12) return;

    // 1. Render 3D Earth sphere via reused GLSL fragment shader (or crisp Canvas fallback).
    if (shader != null && texture != null) {
      final sun = subsolarVector();
      shader!
        ..setFloat(0, cx)
        ..setFloat(1, cy)
        ..setFloat(2, radius)
        ..setFloat(3, camera.centerLatRad)
        ..setFloat(4, camera.centerLonRad)
        ..setFloat(5, isDark ? 1.0 : 0.0)
        ..setFloat(6, accent.r)
        ..setFloat(7, accent.g)
        ..setFloat(8, accent.b)
        ..setFloat(9, 1.0 / radius)
        ..setFloat(10, sun.x)
        ..setFloat(11, sun.y)
        ..setFloat(12, sun.z)
        ..setFloat(13, dayNight ? 1.0 : 0.0)
        ..setImageSampler(0, texture!);

      final bounds = Rect.fromCircle(
        center: Offset(cx, cy),
        radius: radius * 1.16,
      ).intersect(Offset.zero & size);
      canvas.drawRect(
        bounds,
        Paint()
          ..shader = shader
          ..filterQuality = FilterQuality.medium,
      );
    } else {
      _paintFallbackSphere(canvas, Offset(cx, cy), radius);
    }

    // 2. Render glowing radio station clusters on the visible hemisphere.
    final haloPaint = Paint()..style = PaintingStyle.fill;
    final corePaint = Paint()..style = PaintingStyle.fill;
    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;

    for (final cluster in clusters) {
      final pt = camera.project(
        cluster.lat,
        cluster.lon,
        cx: cx,
        cy: cy,
        radius: radius,
      );
      if (!pt.visible) continue;

      final pos = Offset(pt.dx, pt.dy);
      final limbFade = (pt.z / 0.25).clamp(0.25, 1.0);
      final isHovered = cluster.id == hoveredClusterId;
      final isSelected = cluster.id == selectedClusterId;
      final containsActive =
          activeStation != null &&
          cluster.stations.any((s) => s.uuid == activeStation!.uuid);

      final baseR = 2.6 + cluster.glowWeight * 4.4;
      final dotR = isHovered || isSelected ? baseR + 1.8 : baseR;
      final color = containsActive
          ? accent
          : (isSelected ? accent : beaconColor);

      final haloR = dotR * (isHovered ? 3.2 : 2.5);
      haloPaint.shader = ui.Gradient.radial(pos, haloR, [
        color.withValues(alpha: (isHovered ? 0.55 : 0.36) * limbFade),
        color.withValues(alpha: 0.0),
      ]);
      canvas.drawCircle(pos, haloR, haloPaint);

      corePaint.color = color.withValues(alpha: 0.94 * limbFade);
      canvas.drawCircle(pos, dotR, corePaint);

      if (cluster.count >= 4 || isHovered || isSelected) {
        corePaint.color = Colors.white.withValues(alpha: 0.85 * limbFade);
        canvas.drawCircle(pos, dotR * 0.42, corePaint);
      }

      if (isSelected || isHovered) {
        ringPaint.color = Colors.white.withValues(alpha: 0.92 * limbFade);
        canvas.drawCircle(pos, dotR + 3.2, ringPaint);
      }
    }

    // 2b. Podcast studio hubs & located subscriptions (violet ring + dot).
    const hubColor = Color(0xFFA78BFA);
    for (final hub in podcastHubs) {
      final pt = camera.project(hub.lat, hub.lon, cx: cx, cy: cy, radius: radius);
      if (!pt.visible) continue;
      final limbFade = (pt.z / 0.25).clamp(0.25, 1.0);
      final pos = Offset(pt.dx, pt.dy);
      ringPaint
        ..color = hubColor.withValues(alpha: 0.95 * limbFade)
        ..strokeWidth = 2.0;
      canvas.drawCircle(pos, 7.2, ringPaint);
      corePaint.color = hubColor.withValues(alpha: 0.92 * limbFade);
      canvas.drawCircle(pos, 3.8, corePaint);
    }

    // 3. Active playing broadcast beacon with animated radar pulse rings.
    final active = activeStation;
    if (active != null && active.hasValidGeo) {
      final pt = camera.project(
        active.lat!,
        active.lon!,
        cx: cx,
        cy: cy,
        radius: radius,
      );
      if (pt.visible) {
        final pos = Offset(pt.dx, pt.dy);
        if (isPlaying) {
          for (final offset in const [0.0, 0.5]) {
            final p = (pulsePhase + offset) % 1.0;
            final r = 7.0 + p * 26.0;
            final alpha = (1.0 - p) * 0.72;
            canvas.drawCircle(
              pos,
              r,
              Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 2.0 * (1.0 - p * 0.5)
                ..color = accent.withValues(alpha: alpha),
            );
          }
        }
        canvas.drawCircle(pos, 6.5, Paint()..color = accent);
        canvas.drawCircle(pos, 3.0, Paint()..color = Colors.white);
      }
    }
  }

  void _paintFallbackSphere(Canvas canvas, Offset center, double radius) {
    final ocean = Paint()
      ..shader = ui.Gradient.radial(
        center - Offset(radius * 0.28, radius * 0.28),
        radius * 1.35,
        isDark
            ? [const Color(0xFF17365D), const Color(0xFF0A192E)]
            : [const Color(0xFFD6EAFA), const Color(0xFF9AC2E4)],
      );
    canvas.drawCircle(center, radius, ocean);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = accent.withValues(alpha: 0.45),
    );
  }

  @override
  bool shouldRepaint(covariant _GlobePainter oldDelegate) =>
      oldDelegate.camera.centerLatDeg != camera.centerLatDeg ||
      oldDelegate.camera.centerLonDeg != camera.centerLonDeg ||
      oldDelegate.camera.zoom != camera.zoom ||
      oldDelegate.texture != texture ||
      oldDelegate.shader != shader ||
      !identical(oldDelegate.clusters, clusters) ||
      !identical(oldDelegate.podcastHubs, podcastHubs) ||
      oldDelegate.podcastHubs.length != podcastHubs.length ||
      oldDelegate.activeStation?.uuid != activeStation?.uuid ||
      oldDelegate.selectedClusterId != selectedClusterId ||
      oldDelegate.hoveredClusterId != hoveredClusterId ||
      oldDelegate.pulsePhase != pulsePhase ||
      oldDelegate.isPlaying != isPlaying ||
      oldDelegate.isDark != isDark ||
      oldDelegate.accent != accent;
}

class _HoverTooltip extends StatelessWidget {
  const _HoverTooltip({
    required this.cluster,
    required this.anchor,
    required this.viewport,
  });

  final GlobeCluster cluster;
  final Offset anchor;
  final Size viewport;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    const cardWidth = 230.0;
    final left = (anchor.dx + 16)
        .clamp(12.0, math.max(12.0, viewport.width - cardWidth - 12))
        .toDouble();
    final top = (anchor.dy - 54)
        .clamp(12.0, math.max(12.0, viewport.height - 92))
        .toDouble();

    return Positioned(
      left: left,
      top: top,
      child: IgnorePointer(
        child: Material(
          color: scheme.surfaceContainerHigh,
          elevation: 6,
          borderRadius: BorderRadius.circular(10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: scheme.outlineVariant),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: cardWidth),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.radio, size: 14, color: scheme.primary),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          cluster.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    cluster.count == 1
                        ? (cluster.primary.locationLabel.isNotEmpty
                              ? cluster.primary.locationLabel
                              : cluster.primary.qualityLabel)
                        : trf('{0} stations · {1}', [
                            cluster.count,
                            cluster.primary.displayName,
                          ]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
