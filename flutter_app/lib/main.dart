import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/errors.dart' show installMaprismaErrorHandlers;
import 'package:maprisma_ui/window.dart' show WindowSizeController;

import 'app.dart';
import 'services.dart';
import 'window.dart';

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
  if (settings['default_view'] == 'widget') {
    await appWindow.call('min_size', const [340, 420]).catchError((_) {});
  }
  unawaited(WindowSizeController.restore(appWindow, settings['window_size']));
  final look = await readDesktopLook(
    desktop: detectDesktop(Platform.environment, 'MAPRISMA_RADIO_DESKTOP'),
  ).catchError((_) => <String, dynamic>{});
  runApp(RadioApp(services: services, look: look, words: args, startUpdater: true));
}
