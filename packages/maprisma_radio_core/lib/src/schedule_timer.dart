import 'dart:async';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:maprisma_core_kit/process.dart';
import 'package:path/path.dart' as p;

import 'schedule.dart';

/// Unit names (the only ones this app ever writes).
const String scheduleServiceName = 'maprisma-radio-schedule.service';
const String scheduleTimerName = 'maprisma-radio-schedule.timer';

/// Runs `systemctl --user <args>`; returns the exit code (null = could not run).
typedef SystemctlRunner = Future<int?> Function(List<String> args);

final RegExp _safeExecPath = RegExp(r'^/[A-Za-z0-9._/+\-]+$');

/// Whether [path] may go into `ExecStart=`/`ConditionPathExists=`: absolute, only
/// `[A-Za-z0-9._/+-]`, no `..` segment (no quoting or escaping needed in a unit file).
bool isSafeUnitExecPath(String path) =>
    path.length <= 512 && _safeExecPath.hasMatch(path) && !path.split('/').contains('..');

/// The real runner: `systemctl --user …` (argv only, 15 s timeout).
Future<int?> runSystemctlUser(List<String> args) async {
  final systemctl = whichCommand('systemctl');
  if (systemctl == null) return null;
  final (code, _) = await runBounded(
    [systemctl, '--user', ...args],
    timeout: const Duration(seconds: 15),
  );
  return code;
}

/// The canonical path of the running `maprisma-radio` binary, or null when this is not
/// an installed app binary (tests, `dart run`, `flutter_tester`) or the path is unsafe.
String? installedRadioExecutable([String? resolved]) {
  try {
    final exe = File(resolved ?? Platform.resolvedExecutable).resolveSymbolicLinksSync();
    if (p.basename(exe) != 'maprisma-radio') return null;
    return isSafeUnitExecPath(exe) ? exe : null;
  } on Object {
    return null;
  }
}

/// Keeps one systemd user timer armed for the earliest scheduled start, so starts also
/// happen while the app is closed.
///
/// `maprisma-radio-schedule.service` is static (no user data): it runs the canonical app
/// binary with `--control run-scheduled` in the graphical session.
/// `maprisma-radio-schedule.timer` holds only `OnCalendar=<UTC time>` of the earliest
/// start. Nothing enabled (or paused) → the timer is disabled and both files deleted.
/// Every `systemctl` call goes through [runner]; calls are serialized.
class ScheduleTimerSync {
  ScheduleTimerSync({
    required this.unitDir,
    required this.executable,
    SystemctlRunner? runner,
    int Function()? clock,
  }) : runner = runner ?? runSystemctlUser,
       clock = clock ?? epochNow;

  /// `$XDG_CONFIG_HOME/systemd/user`.
  static String defaultUnitDir([Map<String, String>? env]) =>
      p.join(xdgConfigHome(env), 'systemd', 'user');

  final String unitDir;
  final String executable;
  final SystemctlRunner runner;
  final int Function() clock;
  Future<void> _queue = Future.value();

  String get servicePath => p.join(unitDir, scheduleServiceName);
  String get timerPath => p.join(unitDir, scheduleTimerName);

  String serviceText() {
    if (!isSafeUnitExecPath(executable)) {
      throw ArgumentError.value(executable, 'executable', 'unsafe path for a unit file');
    }
    return '[Unit]\n'
        'Description=Maprisma Radio scheduled start\n'
        'Documentation=https://github.com/maprisma/radio\n'
        'ConditionPathExists=$executable\n'
        'Requisite=graphical-session.target\n'
        'After=graphical-session.target\n'
        '\n'
        '[Service]\n'
        'Type=simple\n'
        'ExecStart=$executable --control run-scheduled\n';
  }

  /// `OnCalendar=` for [epochSeconds] (UTC).
  static String calendarFor(int epochSeconds) {
    final iso = formatUtcIso(epochSeconds);
    return '${iso.substring(0, 10)} ${iso.substring(11, 19)} UTC';
  }

  String timerText(int epochSeconds) =>
      '[Unit]\n'
      'Description=Maprisma Radio scheduled start timer\n'
      '\n'
      '[Timer]\n'
      'OnCalendar=${calendarFor(epochSeconds)}\n'
      'AccuracySec=1s\n'
      'Persistent=true\n'
      '\n'
      '[Install]\n'
      'WantedBy=timers.target\n';

  /// Arms, moves or removes the timer for [book]. With [force] the units are rewritten and
  /// the timer re-enabled even when the files did not change (app start).
  Future<void> sync(ScheduleBook book, {bool force = false}) {
    final next = _queue.then((_) => _sync(book, force: force)).catchError((Object _) {});
    _queue = next;
    return next;
  }

  Future<void> _sync(ScheduleBook book, {required bool force}) async {
    var earliest = book.earliestFire;
    if (earliest <= 0) {
      await _remove();
      return;
    }
    // an overdue start runs at once (the dispatcher decides about grace)
    final now = clock();
    if (earliest <= now) earliest = now + 2;
    final service = serviceText();
    final timer = timerText(earliest);
    final changed = _differs(servicePath, service) | _differs(timerPath, timer);
    if (!changed && !force) return;
    makePrivateFolder(unitDir);
    atomicPrivateWrite(servicePath, service);
    atomicPrivateWrite(timerPath, timer);
    await runner(['daemon-reload']);
    await runner(['enable', scheduleTimerName]);
    await runner(['restart', scheduleTimerName]);
  }

  Future<void> _remove() async {
    final exists = _exists(timerPath) || _exists(servicePath);
    if (!exists) return;
    await runner(['disable', '--now', scheduleTimerName]);
    for (final path in [timerPath, servicePath]) {
      try {
        if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound) {
          File(path).deleteSync();
        }
      } on Object {
        // already gone
      }
    }
    await runner(['daemon-reload']);
  }

  static bool _exists(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound;

  static bool _differs(String path, String text) {
    try {
      return readRegularNoFollow(path, maxBytes: 16 * 1024) != text;
    } on Object {
      return true;
    }
  }
}
