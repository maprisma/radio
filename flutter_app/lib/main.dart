import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/errors.dart' show installMaprismaErrorHandlers;
import 'package:maprisma_ui/window.dart' show WindowSizeController, parseWindowPosition;

import 'app.dart';
import 'services.dart';
import 'window.dart';

String? _startupMode(List<String> args, Map<String, dynamic> settings) {
  String? explicit;
  for (var i = 0; i < args.length; i++) {
    final w = args[i];
    if (w == '--widget') {
      explicit = 'widget';
    } else if (w == '--full') {
      explicit = 'full';
    } else if (w == '--view' && i + 1 < args.length) {
      final v = args[i + 1].trim().toLowerCase();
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

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  installMaprismaErrorHandlers(appId: 'maprisma-radio');
  final services = RadioServices.start();

  // Cleanly stop mpv, cancel any running Ask AI helper, and remove playback.json on SIGTERM/SIGINT.
  void handleSignal(ProcessSignal _) {
    services.playbackPublisher.clear();
    unawaited(
      Future.wait([
        services.askAi.cancelAndWait(),
        services.player.dispose(),
      ]).whenComplete(() => exit(0)),
    );
  }

  if (!Platform.isWindows) {
    ProcessSignal.sigterm.watch().listen(handleSignal);
  }
  ProcessSignal.sigint.watch().listen(handleSignal);

  final settings = services.settings.read();
  configureLanguage(settings['language'] as String?);
  privateFilesMessageFormatter = trf;
  final startMode = _startupMode(args, settings);
  if (startMode == 'widget' || startMode == 'small') {
    final isSmall = startMode == 'small';
    final minW = isSmall ? 320 : 300;
    final minH = isSmall ? 360 : 110;
    await appWindow.call('float', true).catchError((_) {});
    await appWindow.call('min_size', [minW, minH]).catchError((_) {});
    final rawSize = settings['widget_size'];
    final w = rawSize is List && rawSize.length == 2 && rawSize[0] is num
        ? (rawSize[0] as num).round()
        : 380;
    final h = rawSize is List && rawSize.length == 2 && rawSize[1] is num
        ? (rawSize[1] as num).round()
        : 520;
    await appWindow
        .resize(w.clamp(minW, 4000), h.clamp(minH, 4000))
        .catchError((_) {});
    final pos = parseWindowPosition(settings['widget_position']);
    if (pos != null) {
      await appWindow.call('position', [pos.$1, pos.$2]).catchError((_) {});
    }
    if (settings['widget_always_on_top'] == true) {
      await appWindow.call('topmost', true).catchError((_) {});
    }
  } else {
    unawaited(WindowSizeController.restore(appWindow, settings['window_size']));
  }
  final look = await readDesktopLook(
    desktop: detectDesktop(Platform.environment, 'MAPRISMA_RADIO_DESKTOP'),
  ).catchError((_) => <String, dynamic>{});
  runApp(RadioApp(services: services, look: look, words: args, startUpdater: true));
}
