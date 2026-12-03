import 'dart:async';

import 'package:maprisma_core_kit/files.dart';
import 'package:maprisma_core_kit/process.dart';

import 'station.dart';

/// Desktop notifications (scheduled starts while the window is hidden).
abstract class DesktopNotifier {
  Future<void> notify(String summary, String body);
}

/// Sends nothing (tests, or no notification daemon).
class SilentNotifier implements DesktopNotifier {
  const SilentNotifier();
  @override
  Future<void> notify(String summary, String body) async {}
}

/// Records notifications (tests).
class RecordingNotifier implements DesktopNotifier {
  final List<(String, String)> sent = [];
  @override
  Future<void> notify(String summary, String body) async => sent.add((summary, body));
}

/// `& < >` escaped for a notification body (daemons may render simple markup).
String escapeNotificationMarkup(String text) =>
    text.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

/// `notify-send` (argv only, cleaned one-line texts, 5 s timeout).
class NotifySendNotifier implements DesktopNotifier {
  const NotifySendNotifier({this.appName = 'Maprisma Radio', this.icon = 'com.maprisma.Radio'});

  final String appName;
  final String icon;

  @override
  Future<void> notify(String summary, String body) async {
    final tool = whichCommand('notify-send');
    if (tool == null) return;
    // summary and body may be rendered as markup by the notification daemon: escape both
    final s = escapeNotificationMarkup(cleanLabelText(summary, maxLength: 200));
    final b = escapeNotificationMarkup(cleanLabelText(body, maxLength: 400));
    if (s.isEmpty) return;
    await runBounded(
      [tool, '--app-name=$appName', '--icon=$icon', '--', s, if (b.isNotEmpty) b],
      timeout: const Duration(seconds: 5),
    );
  }
}
