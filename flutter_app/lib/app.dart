import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:maprisma_core_kit/process.dart' as kit show ProcessRunner;
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/screenshot.dart';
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

  /// The window's size (rule 5a) in settings.json's window_size; Maprisma Tiling on KDE sizes
  /// the window without GTK knowing.
  late final _windowSize = WindowSizeController(
    window: window,
    read: (key) => settings[key],
    write: widget.services.settings.set,
    tilingAppId: 'com.maprisma.Radio',
    environment: widget.windowEnvironment,
    processRunner: widget.windowProcessRunner,
  );

  /// Hyprland: the window's place (window_position), kept and put back each time it shows.
  late final _windowPlace = WindowPlaceController(
    read: (key) => settings[key],
    write: widget.services.settings.set,
    environment: widget.windowEnvironment,
    processRunner: widget.windowProcessRunner,
  );

  /// The title bar follows the palette (dark or light, plus the GTK header bar colours).
  late final _titlebarSync = TitlebarSync(
    window: window,
    theme: (platform) => theme(platform, 12),
    colors: true,
  );

  @override
  void initState() {
    super.initState();
    configureLanguage(settings['language'] as String?);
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
        await _windowSize.flush();
        home.currentState?.resetForClose();
        // Keep playing smoothly in the background on Linux when the window is closed while
        // a station is playing (the tray can reopen it). On Windows there is no tray icon yet,
        // so always quit cleanly and dispose child audio processes.
        if (!Platform.isWindows && model.playback.isActive) {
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
    _windowSize.start();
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
    final active = model.playback.isActive;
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

  ThemeData theme(Brightness platform, double radius) => applySkin(
        appearanceTheme(
          platform,
          look['colors'] as Map? ?? {},
          radius,
          settings['appearance'] as String? ?? 'desktop',
          fonts: look['fonts'] as Map?,
        ),
        _effectiveSkin,
        radius: radius,
      );

  void _onGlobalSkinChanged() {
    if (!mounted) return;
    setState(() {});
    _titlebar();
  }

  void _titlebar() => unawaited(_titlebarSync.sync());

  Future<void> _syncWindowMinSize(String mode) async {
    try {
      await window.call(
        'min_size',
        mode == 'widget' ? const [340, 420] : const [600, 540],
      );
    } on MissingPluginException {
      // Older runner or test fake without min_size support.
    } on PlatformException {
      // Ignore unsupported window hints on this platform.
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
        updater: _updates.updater,
        onViewModeChanged: (mode) => unawaited(_syncWindowMinSize(mode)),
      ),
    );
  }
}
