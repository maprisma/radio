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

/// Header markers confirming ownership of Maprisma Radio's own systemd user units.
const String scheduleServiceMarker =
    '# Written by Maprisma Radio (com.maprisma.Radio): starts scheduled radio starts.\n';
const String scheduleTimerMarker =
    '# Written by Maprisma Radio (com.maprisma.Radio): '
    'the earliest scheduled start (rewritten after every change).\n';

/// Result of one [ScheduleTimerSync.sync] run. `armed` only when `daemon-reload`, `enable`
/// and `restart` of the timer all exited 0; any failing step is `failed`.
enum ScheduleTimerSyncOutcome { armed, unchanged, removed, absent, conflict, failed }

/// Whether a [ScheduleTimerSync.sync] outcome means no timer will start the app while it is
/// closed (the Schedule page says so; the app tries again every [scheduleTimerRetry]).
bool scheduleTimerNotArmed(ScheduleTimerSyncOutcome? outcome) =>
    outcome == ScheduleTimerSyncOutcome.failed || outcome == ScheduleTimerSyncOutcome.conflict;

/// How often the app tries again to arm a timer that could not be armed.
const Duration scheduleTimerRetry = Duration(seconds: 60);

enum _UnitOwnership { absent, owned, foreign }

/// Keeps one systemd user timer armed for the earliest scheduled start, so starts also
/// happen while the app is closed.
///
/// `maprisma-radio-schedule.service` is static (no user data): it runs the canonical app
/// binary with `--control run-scheduled` in the graphical session.
/// `maprisma-radio-schedule.timer` holds only `OnCalendar=<UTC time>` of the earliest
/// start. Nothing enabled (or paused) → the owned timer is disabled and both owned files
/// deleted. Ownership of both unit paths is verified before changing or removing either
/// file; foreign local units or symlinks are never overwritten, disabled, or deleted.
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
  Future<ScheduleTimerSyncOutcome> _queue = Future.value(ScheduleTimerSyncOutcome.absent);

  /// The (service, timer) texts this object itself loaded and started with every step exiting
  /// 0; null until then, after any failed step, before unit files are written and after a
  /// removal. Unit files on disk alone never prove that systemd loaded them: a failed
  /// `daemon-reload` leaves the old timer enabled and active on its old time. A new process
  /// (a new object) therefore activates once.
  (String, String)? _armed;

  String get servicePath => p.join(unitDir, scheduleServiceName);
  String get timerPath => p.join(unitDir, scheduleTimerName);

  String serviceText() {
    if (!isSafeUnitExecPath(executable)) {
      throw ArgumentError.value(executable, 'executable', 'unsafe path for a unit file');
    }
    return '$scheduleServiceMarker'
        '[Unit]\n'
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
      '$scheduleTimerMarker'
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
  /// the timer re-enabled even when the files did not change (app start). Unit files that
  /// already match count as `unchanged` only when this object itself armed exactly these
  /// texts ([_armed]) and the timer is still enabled and active (`is-enabled --quiet`,
  /// `is-active --quiet`); otherwise it is activated again, so a failed activation is
  /// retried instead of being taken for armed.
  Future<ScheduleTimerSyncOutcome> sync(ScheduleBook book, {bool force = false}) {
    final next = _queue
        .then((_) => _sync(book, force: force))
        .catchError((Object _) => ScheduleTimerSyncOutcome.conflict);
    _queue = next;
    return next;
  }

  Future<ScheduleTimerSyncOutcome> _sync(ScheduleBook book, {required bool force}) async {
    final (svcState, svcCur) = _classifyUnit(servicePath, isTimer: false);
    final (tmrState, tmrCur) = _classifyUnit(timerPath, isTimer: true);
    if (svcState == _UnitOwnership.foreign || tmrState == _UnitOwnership.foreign) {
      _armed = null;
      return ScheduleTimerSyncOutcome.conflict;
    }

    var earliest = book.earliestFire;
    if (earliest <= 0) {
      _armed = null;
      return _remove(svcState: svcState, tmrState: tmrState);
    }
    // an overdue start runs at once (the dispatcher decides about grace)
    final now = clock();
    if (earliest <= now) earliest = now + 2;
    final service = serviceText();
    final timer = timerText(earliest);
    final wanted = (service, timer);
    final changed = svcCur != service || tmrCur != timer;
    if (!changed && !force) {
      if (_armed == wanted && await _timerActive()) return ScheduleTimerSyncOutcome.unchanged;
      return _activate(wanted);
    }
    _armed = null;
    makePrivateFolder(unitDir);
    var createdSvc = false;
    if (svcCur != service) {
      if (svcState == _UnitOwnership.absent) {
        if (!_createUnitExclusively(servicePath, service)) {
          return ScheduleTimerSyncOutcome.conflict;
        }
        createdSvc = true;
      } else {
        atomicPrivateWrite(servicePath, service);
      }
    }
    if (tmrCur != timer) {
      if (tmrState == _UnitOwnership.absent) {
        if (!_createUnitExclusively(timerPath, timer)) {
          if (createdSvc) {
            try {
              File(servicePath).deleteSync();
            } on Object {
              // ignore cleanup failure
            }
          }
          return ScheduleTimerSyncOutcome.conflict;
        }
      } else {
        atomicPrivateWrite(timerPath, timer);
      }
    }
    return _activate(wanted);
  }

  /// The timer is enabled and active (one whose start has passed stays "active (elapsed)").
  Future<bool> _timerActive() async =>
      await runner(['is-enabled', '--quiet', scheduleTimerName]) == 0 &&
      await runner(['is-active', '--quiet', scheduleTimerName]) == 0;

  /// `daemon-reload`, `enable` and `restart` of the timer: `armed` only when every step
  /// exited 0 (a step that could not run, `null`, is a failure too); only then are [wanted]
  /// remembered as loaded, so matching files on a later sync are trusted.
  Future<ScheduleTimerSyncOutcome> _activate((String, String) wanted) async {
    _armed = null;
    for (final args in [
      ['daemon-reload'],
      ['enable', scheduleTimerName],
      ['restart', scheduleTimerName],
    ]) {
      if (await runner(args) != 0) return ScheduleTimerSyncOutcome.failed;
    }
    _armed = wanted;
    return ScheduleTimerSyncOutcome.armed;
  }

  Future<ScheduleTimerSyncOutcome> _remove({
    required _UnitOwnership svcState,
    required _UnitOwnership tmrState,
  }) async {
    if (svcState == _UnitOwnership.absent && tmrState == _UnitOwnership.absent) {
      return ScheduleTimerSyncOutcome.absent;
    }
    if (tmrState == _UnitOwnership.owned) {
      await runner(['disable', '--now', scheduleTimerName]);
    }
    for (final (path, state) in [(timerPath, tmrState), (servicePath, svcState)]) {
      if (state != _UnitOwnership.owned) continue;
      try {
        if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.file) {
          File(path).deleteSync();
        }
      } on Object {
        // already gone
      }
    }
    await runner(['daemon-reload']);
    return ScheduleTimerSyncOutcome.removed;
  }

  static (_UnitOwnership, String?) _classifyUnit(String path, {required bool isTimer}) {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return (_UnitOwnership.absent, null);
    if (type != FileSystemEntityType.file) return (_UnitOwnership.foreign, null);
    final String text;
    try {
      text = readRegularNoFollow(path, maxBytes: 16 * 1024);
    } on Object {
      return (_UnitOwnership.foreign, null);
    }
    if (text.isEmpty) return (_UnitOwnership.foreign, null);
    final lines = text.split('\n');
    if (isTimer) {
      final hasNewMarker = text.startsWith(scheduleTimerMarker) &&
          lines.contains('Description=Maprisma Radio scheduled start timer');
      final hasLegacySig = text.startsWith('[Unit]\nDescription=Maprisma Radio scheduled start timer\n') &&
          lines.contains('Persistent=true') &&
          lines.contains('WantedBy=timers.target');
      return (hasNewMarker || hasLegacySig) ? (_UnitOwnership.owned, text) : (_UnitOwnership.foreign, null);
    } else {
      final hasNewMarker = text.startsWith(scheduleServiceMarker) &&
          lines.contains('Description=Maprisma Radio scheduled start');
      final hasLegacySig = text.startsWith('[Unit]\nDescription=Maprisma Radio scheduled start\n') &&
          lines.contains('Documentation=https://github.com/maprisma/radio') &&
          lines.any((l) => l.startsWith('ExecStart=') && l.endsWith(' --control run-scheduled'));
      return (hasNewMarker || hasLegacySig) ? (_UnitOwnership.owned, text) : (_UnitOwnership.foreign, null);
    }
  }

  /// Creates an absent unit file exclusively (`O_CREAT|O_EXCL`) so a concurrent local
  /// unit or symlink is never overwritten, then replaces it atomically with [text].
  static bool _createUnitExclusively(String path, String text) {
    try {
      File(path).createSync(exclusive: true);
    } on FileSystemException {
      return false;
    }
    atomicPrivateWrite(path, text);
    return true;
  }
}
