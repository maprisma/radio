import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/update.dart';
import 'package:maprisma_ui/window.dart';
import 'package:maprisma_ui/window_style.dart';

import 'appearance.dart';
import 'home.dart';
import 'mpris_bridge.dart';
import 'radio_model.dart';
import 'services.dart';
import 'theme.dart';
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
  });

  final RadioServices services;
  final Map<String, dynamic> look;
  final Duration? relook;
  final String? screenshots;
  final List<String> words;
  final Updater? updater;

  @override
  State<RadioApp> createState() => RadioAppState();
}

class RadioAppState extends State<RadioApp> with WidgetsBindingObserver {
  late Map<String, dynamic> settings = widget.services.settings.read();
  late Map<String, dynamic> look = widget.look;
  late final RadioModel model = RadioModel(
    widget.services,
    deferTimerSync: _extractControlArg(widget.words)?.trim().toLowerCase() == 'run-scheduled',
  );
  final _navigator = GlobalKey<NavigatorState>();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  final home = GlobalKey<RadioHomeState>();
  late final Updater _updater;
  late final bool _ownsUpdater;
  Timer? _relook, _lookCooling;
  WindowStyleWatcher? _windowStyle;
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
      unawaited(AppWindow.hide());
    },
    sidePage: () => home.currentState?.hasSidePage ?? false,
    onBack: () => home.currentState?.back(),
  );

  late final _windowSize = WindowSizeKeeper(
    saved: parseWindowSize(settings['window_size']),
    geometry: AppWindow.geometry,
    save: (w, h) async => widget.services.settings.set('window_size', [w, h]),
    tiled: () => tiledByMaprismaTiling('com.maprisma.Radio'),
  );

  late final _windowPlace = WindowPlaceKeeper(
    saved: parseWindowPosition(settings['window_position']),
    save: (x, y) async =>
        widget.services.settings.set('window_position', [x, y]),
  );

  @override
  void initState() {
    super.initState();
    configureLanguage(settings['language'] as String?);
    _ownsUpdater = widget.updater == null;
    _updater = widget.updater ??
        Updater(
          UpdateApp(
            id: 'radio',
            repo: 'maprisma/radio',
            assetPrefix: 'Maprisma-Radio',
            version: '0.9.14',
          ),
          language: currentLanguage,
        );
    WidgetsBinding.instance.addObserver(this);
    esc.attach();
    _mpris = MprisBridge(
      onPlay: () => unawaited(model.resumePlayback()),
      onPause: () => unawaited(model.pausePlayback()),
      onPlayPause: () => unawaited(model.togglePlayPause()),
      onStop: () => unawaited(model.stopPlayback()),
      onNext: () => unawaited(
        model.stepStation(1).then((st) {
          if (st != null) home.currentState?.flyToStation(st);
        }),
      ),
      onPrevious: () => unawaited(
        model.stepStation(-1).then((st) {
          if (st != null) home.currentState?.flyToStation(st);
        }),
      ),
      onVolume: (v) => unawaited(model.setVolume(v)),
      onQuit: () => unawaited(_quitCleanly()),
    );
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

    AppWindow.listen(
      onOpen: _secondStart,
      onControl: (cmd) => unawaited(model.handleControlCommand(cmd)),
      onCloseRequest: () async {
        await _windowSize.flush();
        home.currentState?.resetForClose();
        // Keep playing smoothly in the background when the window is closed while a station
        // is playing; only quit cleanly once playback is stopped in the app.
        if (model.playback.isActive) {
          await AppWindow.hide();
          return;
        }
        await model.cancelAndCleanupAskAi();
        await model.settleScheduleTimer(atQuit: true);
        await AppWindow.busy(false);
        widget.services.playbackPublisher.clear();
        await model.player.dispose();
        await AppWindow.close();
      },
    );
    unawaited(AppWindow.guard(true));
    HardwareKeyboard.instance.addHandler(_f12);
    _windowPlace.start();
    if (widget.relook case final every?) {
      _relook = Timer.periodic(every, (_) => _reloadLook());
      _windowStyle = WindowStyleWatcher();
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
          model.settleScheduleTimer(atQuit: true).then((_) => AppWindow.close()),
        );
      } else {
        unawaited(model.handleControlCommand(coldControl));
      }
    } else if (widget.words.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => home.currentState?.openWords(widget.words),
      );
    }
    if (coldControl == null &&
        _ownsUpdater &&
        widget.relook != null &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      unawaited(_updater.start());
    }
    _titlebar();
  }

  /// Cold start from the schedule timer: fire what is due; quit at once when nothing
  /// plays (nothing due, missed, or the stream failed) and the window was never shown.
  Future<void> _runColdSchedule() async {
    final outcome = await model.runScheduled();
    // the timer sync skipped at start-up, now with the advanced entries; awaited, so the
    // next start is armed (or the units removed) before the app quits
    await model.settleScheduleTimer(force: true);
    if (outcome != ScheduleRunOutcome.fired && !_everShown && mounted) {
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
    await _windowSize.flush();
    await model.cancelAndCleanupAskAi();
    await model.stopPlayback();
    await model.settleScheduleTimer(atQuit: true);
    await AppWindow.busy(false);
    widget.services.playbackPublisher.clear();
    await model.player.dispose();
    await AppWindow.close();
  }

  bool _syncBusyInitialized = false;

  void _syncBusy() {
    _mpris?.update(model.playback);
    if (_syncBusyInitialized && model.aiHelpersLoaded && !model.aiHelpersLoading) {
      _reconcileFavoritesConsent();
    }
    final active = model.playback.isActive;
    if (active != _busy) {
      _busy = active;
      unawaited(AppWindow.busy(_busy));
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
    HardwareKeyboard.instance.removeHandler(_f12);
    _mpris?.dispose();
    model.removeListener(_syncBusy);
    model.dispose();
    if (_ownsUpdater) _updater.dispose();
    _windowSize.dispose();
    _windowPlace.dispose();
    _relook?.cancel();
    _windowStyle?.dispose();
    _lookCooling?.cancel();
    super.dispose();
  }

  @override
  void didChangeMetrics() => _windowSize.resized();

  @override
  void didChangePlatformBrightness() => _reloadLook();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _windowPlace.lifecycle(AppLifecycleStateName.values.byName(state.name));
    final visible = state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    if (visible) _everShown = true;
    if (visible != _windowVisible) {
      setState(() => _windowVisible = visible);
    }
    if (state == AppLifecycleState.resumed && _lookCooling?.isActive != true) {
      _reloadLook();
    }
  }

  Future<void> _reloadLook() async {
    _lookCooling?.cancel();
    _lookCooling = Timer(const Duration(seconds: 2), () {});
    try {
      final fresh = await widget.services.readLook();
      if (!mounted || jsonEncode(fresh) == jsonEncode(look)) return;
      setState(() => look = fresh);
      _titlebar();
    } on Object {
      // Keep previous look on transient read errors.
    }
  }

  ThemeData theme(Brightness platform, double radius) => appearanceTheme(
        platform,
        look['colors'] as Map? ?? {},
        radius,
        settings['appearance'] as String? ?? 'desktop',
        fonts: look['fonts'] as Map?,
      );

  void _titlebar() {
    final platform =
        WidgetsBinding.instance.platformDispatcher.platformBrightness;
    final t = theme(platform, 12);
    final s = t.colorScheme;
    AppWindow.titlebar(
      t.brightness == Brightness.dark,
      background: colorToHex(s.surface),
      foreground: colorToHex(s.onSurface),
      border: colorToHex(s.outlineVariant),
    );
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
    if (key == 'appearance') _titlebar();
  }

  bool _shooting = false;

  bool _f12(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.f12) {
      return false;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed ||
        keys.isShiftPressed ||
        keys.isAltPressed ||
        keys.isMetaPressed) {
      return false;
    }
    if (settings['screenshot_key'] == false) return false;
    unawaited(takeScreenshot());
    return true;
  }

  void _toast(String text) =>
      _messenger.currentState?.showSnackBar(SnackBar(content: Text(text)));

  static String _why(Object error) => switch (error) {
        FileSystemException(:final osError?) => osError.message,
        FileSystemException(:final message) => message,
        _ => '$error',
      };

  Future<void> takeScreenshot() async {
    if (_shooting) return;
    _shooting = true;
    try {
      final boundary = windowShot.currentContext?.findRenderObject();
      if (boundary is! RenderRepaintBoundary ||
          !boundary.hasSize ||
          boundary.size.isEmpty) {
        throw StateError(tr('The window drew nothing.'));
      }
      final image = await boundary.toImage(
        pixelRatio: View.of(context).devicePixelRatio,
      );
      final ByteData? png;
      try {
        png = await image.toByteData(format: ui.ImageByteFormat.png);
      } finally {
        image.dispose();
      }
      if (png == null) throw StateError(tr('The window drew nothing.'));
      final path = saveScreenshot(
        widget.screenshots ?? screenshotFolder(appName: 'Maprisma Radio'),
        png.buffer.asUint8List(),
        filePrefix: 'maprisma-radio',
      );
      if (mounted) {
        _toast(trf('Screenshot saved as {0}', [homeShort(path)]));
      }
    } on Object catch (e) {
      if (mounted) {
        _toast(trf('The screenshot could not be saved: {0}', [_why(e)]));
      }
    } finally {
      _shooting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final radius = cornerRadius(
      settings['corners'] as String? ?? 'desktop',
      look['rounding'] as int?,
    );
    final style = _windowStyle;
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
        updater: _updater,
      ),
    );
  }
}
