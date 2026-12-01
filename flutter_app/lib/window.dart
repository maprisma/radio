import 'package:maprisma_ui/window.dart';

/// Thin wrapper around the Linux runner's `maprisma-radio/window` channel.
abstract final class AppWindow {
  static final _channel = WindowChannel('maprisma-radio/window');

  static void listen({
    void Function(List<String> words)? onOpen,
    void Function(String command)? onControl,
    Future<void> Function()? onCloseRequest,
  }) {
    _channel.setHandler((call) async {
      if (call.method == 'open' && call.arguments is List) {
        onOpen?.call([for (final w in call.arguments as List) '$w']);
      }
      if (call.method == 'control' && call.arguments is String) {
        onControl?.call(call.arguments as String);
      }
      if (call.method == 'close-request') {
        final handler = onCloseRequest;
        if (handler == null) {
          await close();
        } else {
          await handler();
        }
      }
      return null;
    });
  }

  static Future<void> guard(bool value) => _channel.guard(value);
  static Future<void> close() => _channel.close();
  static Future<void> hide() => _channel.hide();
  static Future<void> resize(int width, int height) =>
      _channel.resize(width, height);
  static Future<Object?> geometry() => _channel.geometry();
  static Future<void> busy(bool value) => _channel.busy(value);
  static Future<void> title(String text) => _channel.title(text);
  static Future<void> titlebar(
    bool dark, {
    String? background,
    String? foreground,
    String? border,
  }) =>
      _channel.titlebar(
        dark,
        background: background,
        foreground: foreground,
        border: border,
      );
}
