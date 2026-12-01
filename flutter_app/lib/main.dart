import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'app.dart';
import 'services.dart';
import 'window.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final services = RadioServices.start();

  // Cleanly stop mpv and remove playback.json if terminated via SIGTERM/SIGINT.
  void handleSignal(ProcessSignal _) {
    services.playbackPublisher.clear();
    unawaited(services.player.dispose().whenComplete(() => exit(0)));
  }

  ProcessSignal.sigterm.watch().listen(handleSignal);
  ProcessSignal.sigint.watch().listen(handleSignal);

  final settings = services.settings.read();
  configureLanguage(settings['language'] as String?);
  privateFilesMessageFormatter = trf;
  final size = parseWindowSize(settings['window_size']);
  if (size != null) unawaited(AppWindow.resize(size.$1, size.$2));
  final look = await readDesktopLook(
    desktop: detectDesktop(Platform.environment, 'MAPRISMA_RADIO_DESKTOP'),
  ).catchError((_) => <String, dynamic>{});
  runApp(RadioApp(services: services, look: look, words: args));
}
