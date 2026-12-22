import 'package:maprisma_ui/window.dart';

/// The runner's `maprisma-radio/window` channel (linux/runner/my_application.cc,
/// windows/runner/flutter_window.cpp).
///
/// To the runner: `guard` (the close button asks Dart first), `close`, `hide` (Esc on the main
/// page, the close button while a station plays), `size` (the saved size, rule 5a), `min_size`,
/// `float` (floating/tiled toggle for Widget mode), `position` (`[x, y]`), `topmost` (`bool`),
/// `geometry` (`{width, height, free, x, y}`), `busy` (a station plays: `--toggle` hides instead
/// of quitting), `title` and `titlebar` (dark or light plus the GTK header bar colours).
///
/// From the runner ([AppWindowEvents]): `open` (a second start's words), `control` (the tray's
/// silent `--control <command>`, through `onOther`) and `close-request` (the close button while
/// the guard is on).
final WindowChannelApi appWindow = WindowChannel('maprisma-radio/window');
