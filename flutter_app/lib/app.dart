import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:maprisma_core_kit/process.dart' as kit show ProcessRunner;
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/screenshot.dart';
import 'package:maprisma_ui/settings.dart' show TrayStrings, WindowsTrayClient;
import 'package:maprisma_ui/skin.dart';
import 'package:maprisma_ui/update.dart';
import 'package:maprisma_ui/window.dart';
import 'package:maprisma_ui/window_style.dart' show withWindowAlpha;

import 'appearance.dart';
import 'home.dart';
import 'mpris_bridge.dart';
import 'radio_model.dart';
import 'services.dart';
import 'theme.dart';
import 'widget_background.dart';
import 'window.dart';

/// Captures the whole window (including dialogs) for F12 screenshots.
final windowShot = GlobalKey(debugLabel: 'window');

/// Maprisma Radio application shell: desktop look polling, see-through window support,
/// background audio playback on close, silent tray `--control` commands, EscFallback,
/// remembered window size/position, F12 screenshots, and 8 languages.
class RadioApp extends StatefulWidget {
  const RadioApp({
    super.key,
    required this.services,
    this.look = const {},
    this.relook = const Duration(seconds: 5),
    this.screenshots,
    this.words = const [],
    this.updater,
    this.startUpdater = false,
    this.window,
    this.windowEnvironment,
    this.windowProcessRunner,
  });

  final RadioServices services;
  final Map<String, dynamic> look;
  final Duration? relook;
  final String? screenshots;
  final List<String> words;
  final Updater? updater;

  /// Whether the app's own updater checks for updates (main: true; tests: false); never on a
  /// silent `--control` start.
  final bool startUpdater;

  /// The runner's window channel (tests: a FakeWindowChannel); null: [appWindow].
  final WindowChannelApi? window;

  /// The desktop the window's size and place follow (Maprisma Tiling's kwinrc, Hyprland) and
  /// how hyprctl runs; null: this process's environment and the real hyprctl (tests: a
  /// private home and a fake).
  final Map<String, String>? windowEnvironment;
  final kit.ProcessRunner? windowProcessRunner;

  @override
  State<RadioApp> createState() => RadioAppState();
}

class RadioAppState extends State<RadioApp> with WidgetsBindingObserver {
  late final WindowChannelApi window = widget.window ?? appWindow;
  late Map<String, dynamic> settings = widget.services.settings.read();
  late final RadioModel model = RadioModel(
    widget.services,
    deferTimerSync: _extractControlArg(widget.words)?.trim().toLowerCase() == 'run-scheduled',
  );
  final _navigator = GlobalKey<NavigatorState>();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  final home = GlobalKey<RadioHomeState>();
  late final UpdaterStarter _updates;
  late final AppWindowEvents _events;

  /// The desktop's look (colours, fonts, corners), read again while the app runs, and
  /// Maprisma Settings › App windows (see-through windows for all Maprisma apps).
  late final _looks = LookRefresher(
    read: widget.services.readLook,
    initial: widget.look,
    every: widget.relook,
    onChanged: (_) {
      if (!mounted) return;
      setState(() {});
      _titlebar();
    },
  );
  Map<String, dynamic> get look => _looks.look;
  GlobalSkinWatcher? _globalSkin;
  MprisBridge? _mpris;
  bool _busy = false;
  bool _windowVisible = true;

  /// Started hidden by the schedule timer (`--control run-scheduled`).
  bool _coldScheduled = false;

  /// The window was shown at least once in this process.
  bool _everShown = false;

  late final esc = EscFallback(
    onClose: () {
      home.currentState?.resetForClose();
      if (Platform.isWindows) {
        unawaited(window.call('minimize').catchError((_) {}));
      } else {
        unawaited(window.hide());
      }
    },
    sidePage: () => home.currentState?.hasSidePage ?? false,
    onBack: () => home.currentState?.back(),
  );

  static const List<int> defaultWidgetSize = [380, 520];
  static const List<int> widgetMinSize = [300, 110];
  static const List<int> smallMinSize = [320, 360];
  static const List<int> fullMinSize = [600, 540];

  bool _isWidgetMode = false;
  bool _isSmallMode = false;
  Future<void> _modeSwitchChain = Future<void>.value();

  void _writeWindowSetting(String key, Object? value) {
    widget.services.settings.set(key, value);
    settings[key] = value;
  }

  WindowSizeController _createFullSizeController() => WindowSizeController(
        window: window,
        read: (key) => settings[key],
        write: _writeWindowSetting,
        key: 'window_size',
        tilingAppId: 'com.maprisma.Radio',
        environment: widget.windowEnvironment,
        processRunner: widget.windowProcessRunner,
      );

  WindowPlaceController _createPlaceController(bool widgetMode) =>
      WindowPlaceController(
        read: (key) => settings[key],
        write: _writeWindowSetting,
        key: widgetMode ? 'widget_position' : 'window_position',
        environment: widget.windowEnvironment,
        processRunner: widget.windowProcessRunner,
      );

  Timer? _widgetResizeTimer;

  Future<void> _saveWidgetSizeNow() async {
    _widgetResizeTimer?.cancel();
    _widgetResizeTimer = null;
    if (!_isWidgetMode) return;
    try {
      final geo = await window.geometry();
      if (geo is! Map || geo['free'] != true) return;
      final w = geo['width'];
      final h = geo['height'];
      if (w is! num || h is! num) return;
      final iw = w.round();
      final ih = h.round();
      if (iw < widgetMinSize[0] || ih < widgetMinSize[1]) return;
      if (await hyprlandSizeNotUsers(
        environment: widget.windowEnvironment,
        processRunner: widget.windowProcessRunner,
      )) {
        return;
      }
      _writeWindowSetting('widget_size', [iw, ih]);
    } on Object {
      // Ignore if runner geometry is unavailable.
    }
  }

  /// The window's size (rule 5a) in settings.json's window_size (full/small mode).
  late WindowSizeController _windowSize;

  /// Hyprland: the window's place (window_position / widget_position), kept and put back each time it shows.
  late WindowPlaceController _windowPlace;

  /// The title bar follows the palette (dark or light, plus the GTK header bar colours).
  late final _titlebarSync = TitlebarSync(
    window: window,
    theme: (platform) => theme(platform, 12),
    colors: true,
  );

  static String _initialViewMode(
    List<String> words,
    Map<String, dynamic> settings,
  ) {
    String? explicit;
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      if (w == '--widget') {
        explicit = 'widget';
      } else if (w == '--full') {
        explicit = 'full';
      } else if (w == '--view' && i + 1 < words.length) {
        final v = words[i + 1].trim().toLowerCase();
        if (v == 'widget' || v == 'small' || v == 'full') {
          explicit = v;
        }
        i++;
      }
    }
    if (explicit != null) return explicit;
    final def = settings['default_view'] as String?;
    if (def != null) return def;
    if (settings['start_small_view'] == true) return 'small';
    return 'full';
  }

  @override
  void initState() {
    super.initState();
    final initMode = _initialViewMode(widget.words, settings);
    _isSmallMode = initMode == 'small';
    _isWidgetMode = initMode == 'widget' || initMode == 'small';
    _windowSize = _createFullSizeController();
    _windowPlace = _createPlaceController(_isWidgetMode);
    configureLanguage(settings['language'] as String?);
    if (Platform.isWindows) {
      final ts = TrayStrings(currentLanguage);
      unawaited(
        WindowsTrayClient.defaultClient.setLabels(
          open: '${ts.tr('Open')} – Maprisma Audio Atlas',
          quit: ts.tr('Quit'),
        ),
      );
    }
    WidgetsBinding.instance.addObserver(this);
    esc.attach();
    if (Platform.isLinux) {
      _mpris = MprisBridge(
        onPlay: () => unawaited(model.resumePlayback()),
        onPause: () => unawaited(model.pausePlayback()),
        onPlayPause: () => unawaited(model.togglePlayPause()),
        onStop: () => unawaited(model.stopPlayback()),
        onNext: () {
          if (model.playback.isOnDemand) {
            unawaited(model.stepQueue(1));
            return;
          }
          unawaited(
            model.stepStation(1).then((st) {
              if (st != null) home.currentState?.flyToStationIfOnMap(st);
            }),
          );
        },
        onPrevious: () {
          if (model.playback.isOnDemand) {
            unawaited(model.stepQueue(-1));
            return;
          }
          unawaited(
            model.stepStation(-1).then((st) {
              if (st != null) home.currentState?.flyToStationIfOnMap(st);
            }),
          );
        },
        onVolume: (v) => unawaited(model.setVolume(v)),
        onQuit: () => unawaited(_quitCleanly()),
      );
    }
    model.addListener(_syncBusy);
    _syncBusy();
    _syncBusyInitialized = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && model.aiHelpersLoaded && !model.aiHelpersLoading) {
        _reconcileFavoritesConsent();
      }
    });
    model.onScheduleNotice = _scheduleNotice;
    model.onScheduledStopDone = () {
      // a hidden start by the schedule ends with its "stop after"
      if (_coldScheduled && !_everShown) unawaited(_quitCleanly());
    };

    _events = AppWindowEvents(
      window,
      onCloseRequest: () async {
        await (_isWidgetMode ? _saveWidgetSizeNow() : _windowSize.flush());
        await _windowPlace.flush();
        if (_isWidgetMode) {
          await _saveFallbackPosition('widget_position');
        }
        home.currentState?.resetForClose();
        // Keep playing smoothly in the background on Linux when the window is closed while
        // a station is playing or a Spotify auto-stop timer is pending (the tray can reopen it).
        // On Windows there is no tray icon yet, so always quit cleanly and dispose child audio processes.
        if (!Platform.isWindows &&
            (model.playback.isActive || model.hasActiveStreamingAutoStop)) {
          await window.hide();
          return;
        }
        await model.cancelAndCleanupAskAi();
        await model.settleScheduleTimer(atQuit: true);
        await window.busy(false);
        widget.services.playbackPublisher.clear();
        await model.player.dispose();
        await window.close();
      },
      // the tray's silent `--control <command>` while the app runs
      onOther: (call) {
        if (call.method != 'control') {
          throw MissingPluginException('No handler for ${call.method}');
        }
        if (call.arguments case final String cmd) {
          unawaited(model.handleControlCommand(cmd));
        }
        return null;
      },
    );
    _events.open.listen(_secondStart);
    unawaited(window.guard(true));
    _shots.attach();
    _windowPlace.start();
    if (!_isWidgetMode) _windowSize.start();
    _looks.start();
    if (widget.relook != null) {
      _globalSkin = GlobalSkinWatcher(env: widget.windowEnvironment)
        ..addListener(_onGlobalSkinChanged);
    }

    // Handle cold-start `--control play` immediately (do not wait for a visible frame!).
    final coldControl = _extractControlArg(widget.words);
    if (coldControl != null) {
      _windowVisible = false;
      if (coldControl.trim().toLowerCase() == 'run-scheduled') {
        _coldScheduled = true;
        unawaited(_runColdSchedule());
      } else if (coldControl.trim().toLowerCase() == 'play' &&
          model.playback.station == null &&
          widget.services.lastStation.load() == null) {
        // Nothing saved to play: exit cleanly instead of sitting invisible and idle (the
        // timer gets its final sync first, like every other quit path).
        unawaited(
          model.settleScheduleTimer(atQuit: true).then((_) => window.close()),
        );
      } else {
        final lower = coldControl.trim().toLowerCase();
        if (lower.startsWith('play-fav:') ||
            lower.startsWith('play-podcast:')) {
          unawaited(
            model.handleControlCommand(coldControl).then((_) {
              if (!model.playback.isActive && !_everShown) {
                return model
                    .settleScheduleTimer(atQuit: true)
                    .then((_) => window.close());
              }
            }),
          );
        } else {
          unawaited(model.handleControlCommand(coldControl));
        }
      }
    } else if (widget.words.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => home.currentState?.openWords(widget.words),
      );
    }
    if (_isWidgetMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _isWidgetMode) {
          unawaited(_applyWidgetWindowHints());
        }
      });
    }
    _updates = UpdaterStarter(
      given: widget.updater,
      create: () => Updater(
        UpdateApp(
          id: 'radio',
          repo: 'maprisma/radio',
          assetPrefix: 'Maprisma-Radio',
          version: _readInstalledAppVersion(),
        ),
        language: currentLanguage,
      ),
      // a silent `--control` start never checks for updates
      startUpdater: widget.startUpdater && coldControl == null,
    )..start();
    _titlebar();
  }

  static String _readInstalledAppVersion({String fallback = '0.10.3'}) {
    if (Platform.isLinux) return readInstalledAppVersion(fallback: '0.0.0-dev');
    try {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      final file = File('$exeDir/data/flutter_assets/version.json');
      if (file.existsSync()) {
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is Map) {
          final raw = decoded['version'];
          if (raw is String && raw.trim().isNotEmpty) {
            return raw.trim().split('+').first;
          }
        }
      }
    } on Object {
      // Fall back to compile-time fallback (e.g. under flutter_tester).
    }
    return fallback;
  }

  /// Cold start from the schedule timer: fire what is due; quit at once when nothing
  /// plays (nothing due, missed, or the stream failed) and the window was never shown.
  Future<void> _runColdSchedule() async {
    final outcome = await model.runScheduled();
    // the timer sync skipped at start-up, now with the advanced entries; awaited, so the
    // next start is armed (or the units removed) before the app quits
    await model.settleScheduleTimer(force: true);
    final shouldQuit =
        outcome != ScheduleRunOutcome.fired ||
        (!model.playback.isActive && !model.hasActiveStreamingAutoStop);
    if (shouldQuit && !_everShown && mounted) {
      await _quitCleanly();
    }
  }

  /// Toast when the window is shown, desktop notification when hidden.
  Future<void> _scheduleNotice(ScheduleNotice notice) async {
    if (_windowVisible && mounted && _messenger.currentState != null) {
      _toast(notice.message);
      return;
    }
    await widget.services.notifier.notify(notice.message, tr('Maprisma Radio'));
  }

  static String? _extractControlArg(List<String> words) {
    for (var i = 0; i < words.length - 1; i++) {
      if (words[i] == '--control') return words[i + 1];
    }
    return null;
  }

  Future<void> _quitCleanly() async {
    await (_isWidgetMode ? _saveWidgetSizeNow() : _windowSize.flush());
    await _windowPlace.flush();
    if (_isWidgetMode) {
      await _saveFallbackPosition('widget_position');
    }
    await model.cancelAndCleanupAskAi();
    await model.stopPlayback();
    await model.settleScheduleTimer(atQuit: true);
    await window.busy(false);
    widget.services.playbackPublisher.clear();
    await model.player.dispose();
    await window.close();
  }

  bool _syncBusyInitialized = false;

  void _syncBusy() {
    final isOnDemand = model.playback.isOnDemand;
    _mpris?.update(
      model.playback,
      canGoNext: isOnDemand ? model.nextQueuedEpisode != null : true,
      canGoPrevious: isOnDemand ? model.prevQueuedEpisode != null : true,
    );
    if (_syncBusyInitialized && model.aiHelpersLoaded && !model.aiHelpersLoading) {
      _reconcileFavoritesConsent();
    }
    final active = model.playback.isActive || model.hasActiveStreamingAutoStop;
    if (active != _busy) {
      _busy = active;
      unawaited(window.busy(_busy));
    }
  }

  void _reconcileFavoritesConsent() {
    if (settings['ai_share_favorites'] != true) return;
    if (aiShareFavoritesMatchesHelper(settings, model.activeAiHelper(settings))) {
      return;
    }
    try {
      widget.services.settings.setMany({
        'ai_share_favorites': false,
        'ai_share_favorites_helper': '',
      });
    } on Object {
      return;
    }
    model.clearProgrammeAnswer();
    if (!mounted) return;
    setState(() {
      settings = widget.services.settings.read();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    esc.detach();
    _shots.detach();
    _mpris?.dispose();
    model.removeListener(_syncBusy);
    model.dispose();
    _updates.dispose();
    _widgetResizeTimer?.cancel();
    _windowSize.dispose();
    _windowPlace.dispose();
    _looks.dispose();
    _globalSkin?.removeListener(_onGlobalSkinChanged);
    _globalSkin?.dispose();
    _events.dispose();
    super.dispose();
  }

  // The window's size, place and look follow metrics, lifecycle and brightness themselves
  // (WindowSizeController, WindowPlaceController, LookRefresher).
  @override
  void didChangeMetrics() {
    if (_isWidgetMode) {
      _widgetResizeTimer?.cancel();
      _widgetResizeTimer = Timer(
        const Duration(milliseconds: 500),
        () => unawaited(_saveWidgetSizeNow()),
      );
    }
  }

  @override
  void didChangePlatformBrightness() {
    if (!mounted) return;
    setState(() {});
    if (Platform.isWindows && ((look['colors'] as Map?)?.isEmpty ?? true)) _titlebar();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    if (visible) _everShown = true;
    if (visible != _windowVisible) {
      setState(() => _windowVisible = visible);
    }
  }

  String get _effectiveSkin => resolveAppSkin(
        settings[skinKey] as String?,
        globalSkin: _globalSkin?.value ??
            (widget.relook == null && widget.windowEnvironment == null
                ? 'native'
                : null),
        env: widget.windowEnvironment,
      );

  String get _effectivePlayerSkin {
    final override = settings['widget_skin'] as String?;
    if (override == null ||
        override.isEmpty ||
        override == 'follow_app' ||
        override == 'follow') {
      return _effectiveSkin;
    }
    return resolveAppSkin(
      override,
      globalSkin: _globalSkin?.value ??
          (widget.relook == null && widget.windowEnvironment == null
              ? 'native'
              : null),
      env: widget.windowEnvironment,
    );
  }

  ThemeData _buildSkinnedTheme(
    Brightness platform,
    double radius,
    String skinId,
  ) {
    final base = appearanceTheme(
      platform,
      look['colors'] as Map? ?? {},
      radius,
      settings['appearance'] as String? ?? 'desktop',
      fonts: look['fonts'] as Map?,
    );
    final skinned = applySkin(
      base,
      skinId,
      radius: radius,
      tweaks: const SkinTweaks(readableAccent: true),
    );
    if (skinId == 'native') return skinned;
    final s = skinned.colorScheme;
    final pt = readableAccent(
      s.primary,
      [s.surface, s.surfaceContainerLow, s.surfaceContainerHigh],
      s.onSurface,
    );
    return skinned.copyWith(
      extensions: [...skinned.extensions.values, AccentText(pt)],
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: skinned.outlinedButtonTheme.style?.copyWith(
          foregroundColor: WidgetStatePropertyAll(pt),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: skinned.textButtonTheme.style?.copyWith(
          foregroundColor: WidgetStatePropertyAll(pt),
        ),
      ),
    );
  }

  ThemeData theme(Brightness platform, double radius) =>
      _buildSkinnedTheme(platform, radius, _effectiveSkin);

  ThemeData playerTheme(Brightness platform, double appRadius) {
    final pRadius = playerCornerRadius(
      settings['widget_corners'] as String?,
      appRadius,
    );
    return _buildSkinnedTheme(platform, pRadius, _effectivePlayerSkin);
  }

  void _onGlobalSkinChanged() {
    if (!mounted) return;
    setState(() {});
    _titlebar();
  }

  void _titlebar() => unawaited(_titlebarSync.sync());

  Future<void> _safeWindowCall(String method, [Object? arguments]) async {
    try {
      await window.call(method, arguments);
    } on MissingPluginException {
      // Older runner or test fake without support for this method.
    } on PlatformException {
      // Ignore unsupported window hints on this platform.
    }
  }

  Future<void> _saveFallbackPosition(String key) async {
    // GTK3 always returns (0, 0) on Wayland; Hyprland positions are saved by WindowPlaceController.
    if (Platform.isLinux) {
      final env = widget.windowEnvironment ?? Platform.environment;
      if ((env['WAYLAND_DISPLAY']?.isNotEmpty ?? false) ||
          (env['HYPRLAND_INSTANCE_SIGNATURE']?.isNotEmpty ?? false)) {
        return;
      }
    }
    try {
      final geo = await window.geometry();
      if (geo is! Map || geo['free'] == false) return;
      final x = geo['x'];
      final y = geo['y'];
      if (x is int && y is int) {
        _writeWindowSetting(key, [x, y]);
      }
    } on Object {
      // Ignore if runner doesn't provide x/y.
    }
  }

  Future<void> _restorePosition(String key) async {
    final pos = parseWindowPosition(settings[key]);
    if (pos != null) {
      await _safeWindowCall('position', [pos.$1, pos.$2]);
    }
  }

  void _onViewModeChanged(String mode) {
    _modeSwitchChain = _modeSwitchChain.then((_) => _applyViewModeWindow(mode));
  }

  Future<void> _restoreWidgetSize(Object? value, {bool small = false}) async {
    var w = defaultWidgetSize[0];
    var h = defaultWidgetSize[1];
    final minSz = small ? smallMinSize : widgetMinSize;
    if (value is List &&
        value.length == 2 &&
        value[0] is num &&
        value[1] is num) {
      final pw = (value[0] as num).round().clamp(minSz[0], 4000);
      final ph = (value[1] as num).round().clamp(minSz[1], 4000);
      w = pw;
      h = ph;
    }
    try {
      await window.resize(w, h);
    } on MissingPluginException {
      // Ignore in tests.
    } on PlatformException {
      // Ignore unsupported resize.
    }
  }

  Future<void> _applyWidgetWindowHints() async {
    await _safeWindowCall('min_size', _isSmallMode ? smallMinSize : widgetMinSize);
    await _safeWindowCall('float', true);
    await _restoreWidgetSize(settings['widget_size'], small: _isSmallMode);
    await _restorePosition('widget_position');
    if (settings['widget_always_on_top'] == true) {
      await _safeWindowCall('topmost', true);
    }
  }

  Future<void> _applyViewModeWindow(String mode) async {
    final nextIsSmall = mode == 'small';
    final nextIsWidget = mode == 'widget' || nextIsSmall;
    final wasWidget = _isWidgetMode;
    final wasSmall = _isSmallMode;

    if (wasWidget == nextIsWidget) {
      if (nextIsWidget && wasSmall != nextIsSmall) {
        _isSmallMode = nextIsSmall;
        await _safeWindowCall(
          'min_size',
          nextIsSmall ? smallMinSize : widgetMinSize,
        );
        await _restoreWidgetSize(settings['widget_size'], small: nextIsSmall);
      }
      return;
    }

    await (wasWidget ? _saveWidgetSizeNow() : _windowSize.flush());
    await _windowPlace.flush();
    await _saveFallbackPosition(
      wasWidget ? 'widget_position' : 'window_position',
    );
    _windowSize.dispose();
    _windowPlace.dispose();
    _isWidgetMode = nextIsWidget;
    _isSmallMode = nextIsSmall;
    _windowSize = _createFullSizeController();
    if (!nextIsWidget) _windowSize.start();
    _windowPlace = _createPlaceController(nextIsWidget)..start();

    if (nextIsWidget) {
      await _safeWindowCall(
        'min_size',
        nextIsSmall ? smallMinSize : widgetMinSize,
      );
      await _safeWindowCall('float', true);
      await _restoreWidgetSize(settings['widget_size'], small: nextIsSmall);
      await _restorePosition('widget_position');
      if (settings['widget_always_on_top'] == true) {
        await _safeWindowCall('topmost', true);
      }
    } else {
      await _safeWindowCall('topmost', false);
      await _safeWindowCall('min_size', fullMinSize);
      await _safeWindowCall('float', false);
      await WindowSizeController.restore(window, settings['window_size']);
      await _restorePosition('window_position');
    }
  }

  Future<void> _snapWidgetSize(int width, int height) async {
    _writeWindowSetting('widget_size', [width, height]);
    try {
      await window.resize(width, height);
    } on MissingPluginException {
      // Ignore in tests.
    } on PlatformException {
      // Ignore unsupported resize.
    }
  }

  void _secondStart(List<String> words) {
    _everShown = true;
    if (!_windowVisible) setState(() => _windowVisible = true);
    home.currentState?.openWords(words);
  }

  void setSetting(String key, Object? value) {
    try {
      if (key == 'ai_share_favorites') {
        // the approval names the AI agent it was given for (never a model server, 0.9.11)
        final consent = value == true
            ? aiHelperConsentKey(model.activeAiHelper(settings))
            : '';
        if (consent.isNotEmpty) {
          widget.services.settings.setMany({
            'ai_share_favorites': true,
            'ai_share_favorites_helper': consent,
          });
        } else {
          widget.services.settings.setMany({
            'ai_share_favorites': false,
            'ai_share_favorites_helper': '',
          });
        }
      } else {
        widget.services.settings.set(key, value);
      }
    } on Object {
      _toast(tr('Could not save the setting.'));
      return;
    }
    setState(() {
      settings = widget.services.settings.read();
      if (key == 'youtube_enabled' && value != true) {
        model.onYouTubeEnabledChanged(false);
      }
      if (key == 'language') {
        configureLanguage(settings['language'] as String?);
      }
    });
    if (key == 'ai_helper' && model.aiHelpersLoaded && !model.aiHelpersLoading) {
      _reconcileFavoritesConsent();
    }
    if (key == 'ai_helper' ||
        key == 'ai_share_favorites' ||
        key == 'ai_typed_only') {
      model.clearProgrammeAnswer();
    }
    if (key == 'ai_token_hint' && value != false) {
      model.resetTokenHintDismissed();
    }
    if (key == 'appearance' || key == skinKey) _titlebar();
    if (key == 'widget_always_on_top' && _isWidgetMode) {
      unawaited(_safeWindowCall('topmost', value == true));
    }
  }

  // --- F12 ------------------------------------------------------------------
  late final _shots = F12Screenshots(
    windowShot: windowShot,
    navigator: _navigator,
    messenger: _messenger,
    appName: 'Maprisma Radio',
    filePrefix: 'maprisma-radio',
    folder: () => widget.screenshots,
    enabled: () => settings['screenshot_key'] != false,
    language: () => currentLanguage,
  );

  /// F12's picture of the whole window with the note dialog (the kit's [F12Screenshots]).
  Future<void> takeScreenshot() => _shots.take();

  void _toast(String text) =>
      _messenger.currentState?.showSnackBar(SnackBar(content: Text(text)));

  @override
  Widget build(BuildContext context) {
    final radius = cornerRadius(
      settings['corners'] as String? ?? 'desktop',
      look['rounding'] as int?,
    );
    final style = _looks.windowStyle;
    if (style == null) return _buildApp(context, radius, 1);
    return ValueListenableBuilder<double>(
      valueListenable: style,
      builder: (context, alpha, _) => _buildApp(context, radius, alpha),
    );
  }

  Widget _buildApp(BuildContext context, double radius, double alpha) {
    return MaterialApp(
      title: tr('Maprisma Radio'),
      navigatorKey: _navigator,
      scaffoldMessengerKey: _messenger,
      navigatorObservers: [esc],
      builder: (context, child) =>
          RepaintBoundary(key: windowShot, child: esc.wrap(child!)),
      locale: Locale(currentLanguage),
      supportedLocales: [for (final code in languageNames.keys) Locale(code)],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      debugShowCheckedModeBanner: false,
      theme: withWindowAlpha(
        theme(MediaQuery.platformBrightnessOf(context), radius),
        alpha,
      ),
      home: RadioHome(
        key: home,
        model: model,
        settings: settings,
        onSetting: setSetting,
        windowVisible: _windowVisible,
        playerTheme: withWindowAlpha(
          playerTheme(MediaQuery.platformBrightnessOf(context), radius),
          alpha,
        ),
        updater: _updates.updater,
        onViewModeChanged: _onViewModeChanged,
        onSnapWidgetSize: (w, h) => unawaited(_snapWidgetSize(w, h)),
        words: widget.words,
      ),
    );
  }
}
