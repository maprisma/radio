import 'package:maprisma_ui/window.dart';

/// The Linux runner's `maprisma-radio/window` channel (linux/runner/my_application.cc).
///
/// To the runner: `guard` (the close button asks Dart first), `close`, `hide` (Esc on the main
/// page, the close button while a station plays), `size` (the saved size, rule 5a), `geometry`
/// ({width, height, free}), `busy` (a station plays: `--toggle` hides instead of quitting),
/// `title` and `titlebar` (dark or light plus the GTK header bar colours).
///
/// From the runner ([AppWindowEvents]): `open` (a second start's words), `control` (the tray's
/// silent `--control <command>`, through `onOther`) and `close-request` (the close button while
/// the guard is on).
final WindowChannelApi appWindow = WindowChannel('maprisma-radio/window');
