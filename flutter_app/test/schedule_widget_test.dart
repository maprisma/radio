import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/app.dart';
import 'package:maprisma_radio/home.dart';
import 'package:maprisma_radio/radio_model.dart';
import 'package:maprisma_radio/services.dart';
import 'package:maprisma_radio/settings_store.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;

/// A player whose first [failures] stream starts end in an error.
class _FlakyPlayer extends FakeRadioPlayer {
  _FlakyPlayer(this.failures);
  int failures;

  @override
  Future<void> play(RadioStation station) async {
    if (failures > 0) {
      failures--;
      playedStations.add(station);
      emitForTest(
        snapshot.copyWith(
          status: PlaybackStatus.error,
          station: station,
          isOnDemand: false,
          errorMessage: 'down',
        ),
      );
      return;
    }
    await super.play(station);
  }
}

/// A player whose first [stalls] stream starts never leave "connecting".
class _StallingPlayer extends FakeRadioPlayer {
  _StallingPlayer(this.stalls);
  int stalls;
  int stops = 0;

  @override
  Future<void> play(RadioStation station) async {
    if (stalls > 0) {
      stalls--;
      playedStations.add(station);
      emitForTest(snapshot.copyWith(status: PlaybackStatus.connecting, station: station, isOnDemand: false));
      return;
    }
    await super.play(station);
  }

  @override
  Future<void> stop() async {
    stops++;
    await super.stop();
  }
}

void main() {
  late Directory tmp;
  late FakeRadioPlayer player;
  late RadioServices services;
  late RecordingNotifier notifier;
  late int now;
  late List<String> windowCalls;
  late RadioPaths paths;

  final jazz = buildSeedStations().firstWhere((s) => s.uuid == 'seed-swissjazz-ch');
  final dlf = buildSeedStations().firstWhere((s) => s.uuid == 'seed-dlf-de');

  RadioServices makeServices(FakeRadioPlayer fake) => RadioServices(
    paths: paths,
    settings: SettingsStore(paths.settingsFile),
    favorites: FavoritesStore(paths.favoritesFile),
    lastStation: LastStationStore(paths.lastStationFile),
    playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
    client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
    player: fake,
    readLook: () async => const {},
    autoLoadCatalog: false,
    schedules: ScheduleStore(
      paths.schedulesFile,
      zone: const FixedOffsetZone(0),
      clock: () => now,
    ),
    notifier: notifier,
    scheduleRetryDelay: Duration.zero,
    scheduleStartTimeout: const Duration(seconds: 2),
  );

  setUp(() {
    configureLanguage('en');
    tmp = Directory.systemTemp.createTempSync('maprisma-radio-schedule-');
    paths = RadioPaths(
      configDir: p.join(tmp.path, 'config'),
      cacheDir: p.join(tmp.path, 'cache'),
      runtimeDir: p.join(tmp.path, 'run'),
    );
    now = DateTime.utc(2026, 12, 3, 12).millisecondsSinceEpoch ~/ 1000;
    notifier = RecordingNotifier();
    player = FakeRadioPlayer();
    services = makeServices(player);
    windowCalls = [];
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpApp(WidgetTester tester, {List<String> words = const []}) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('maprisma-radio/window'),
      (call) async {
        windowCalls.add(call.method);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('maprisma-radio/window'),
        null,
      ),
    );
    await tester.pumpWidget(RadioApp(services: services, relook: null, words: words));
    await tester.pump(const Duration(milliseconds: 50));
  }

  // the globe animates, so pumpAndSettle never settles
  Future<void> pumpUi(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  RadioModel modelOf(WidgetTester tester) =>
      tester.state<RadioAppState>(find.byType(RadioApp)).model;

  Future<T> settle<T>(WidgetTester tester, Future<T> future) async {
    var done = false;
    late T value;
    unawaited(future.then((v) {
      value = v;
      done = true;
    }));
    for (var i = 0; i < 100 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(done, isTrue, reason: 'future did not finish');
    return value;
  }

  ScheduleEntry addDue(RadioStation st, {int at = 0, int duration = 0}) {
    final store = services.schedules;
    return store.add(
      store.draft(
        station: st,
        rule: ScheduleRule.once(at == 0 ? now + 60 : at, zone: store.zone),
        durationMin: duration,
      ),
    );
  }

  Future<void> openDrawerWithJazz(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('cat-jazz')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byKey(const ValueKey('toggle-drawer')));
    await tester.pump(const Duration(milliseconds: 50));
  }

  List<String> menuTexts(WidgetTester tester) => [
    for (final item in tester.widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>)))
      item.value ?? '',
  ];

  testWidgets('unified station menu: order, favorites entries, right click', (tester) async {
    await pumpApp(tester);
    await openDrawerWithJazz(tester);

    await tester.tap(find.byKey(const ValueKey('station-menu-seed-swissjazz-ch')));
    await pumpUi(tester);
    expect(menuTexts(tester), ['play', 'programme', 'schedule', 'fly', 'website', 'copy_url', 'favorite']);
    expect(find.text('Add to favorites'), findsWidgets);
    expect(find.text('Show on map'), findsOneWidget);
    await tester.tap(find.text('Add to favorites').last);
    await pumpUi(tester);
    expect(services.favorites.contains('seed-swissjazz-ch'), isTrue);

    // now a favorite: management entries in every list, Remove last
    await tester.tap(find.byKey(const ValueKey('station-menu-seed-swissjazz-ch')).last);
    await pumpUi(tester);
    expect(menuTexts(tester), ['play', 'programme', 'schedule', 'fly', 'website', 'copy_url', 'rename', 'group', 'favorite']);
    expect(find.text('Remove from favorites'), findsOneWidget);
    await tester.tap(find.text('Remove from favorites'));
    await pumpUi(tester);
    expect(services.favorites.contains('seed-swissjazz-ch'), isFalse);
    expect(find.text('Undo'), findsOneWidget);

    // right click opens the same menu
    await tester.tapAt(
      tester.getCenter(find.text('Radio Swiss Jazz').last),
      buttons: kSecondaryMouseButton,
    );
    await pumpUi(tester);
    expect(menuTexts(tester).first, 'play');
    await tester.tap(find.text('Play').last);
    await pumpUi(tester);
    expect(player.playedStations.last.uuid, 'seed-swissjazz-ch');
  });

  testWidgets('station without coordinates: Show on map greyed out', (tester) async {
    services.favorites.add(
      RadioStation(uuid: 'nogeo', name: 'No Geo FM', streamUrl: 'https://example.com/live'),
    );
    await pumpApp(tester);
    await tester.tap(find.byKey(const ValueKey('view-library')));
    await pumpUi(tester);
    await tester.tap(find.byKey(const ValueKey('station-menu-nogeo')));
    await pumpUi(tester);
    final fly = tester.widget<PopupMenuItem<String>>(
      find.byWidgetPredicate((w) => w is PopupMenuItem<String> && w.value == 'fly'),
    );
    expect(fly.enabled, isFalse);
    expect(menuTexts(tester).contains('website'), isFalse);
  });

  testWidgets('Programme… without a guide offers a manual start', (tester) async {
    await pumpApp(tester);
    await openDrawerWithJazz(tester);
    await tester.tap(find.byKey(const ValueKey('station-menu-seed-swissjazz-ch')));
    await pumpUi(tester);
    await tester.tap(find.text('Programme…'));
    await pumpUi(tester);
    expect(find.text('No programme guide found for this station.'), findsOneWidget);
    expect(find.byKey(const ValueKey('programme-website')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('programme-schedule')));
    await pumpUi(tester);
    expect(find.text('Schedule a start'), findsOneWidget);
    expect(find.text('Radio Swiss Jazz'), findsWidgets);
    // default: once, the next full hour → 13:00 UTC
    expect(find.textContaining('Starts '), findsOneWidget);
    expect(find.textContaining('in 1 h 0 min'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('schedule-save')));
    await pumpUi(tester);
    final saved = services.schedules.read().entries.single;
    expect(saved.station.uuid, 'seed-swissjazz-ch');
    expect(saved.rule.kind, ScheduleRepeat.once);
    expect(saved.nextFireEpoch, now + 3600);
    expect(find.byKey(const ValueKey('open-schedule')), findsOneWidget);
    expect(find.text('1'), findsWidgets); // header badge
  });

  testWidgets('editor: keeping the time keeps the programme, another rule clears it', (tester) async {
    final store = services.schedules;
    final at = now + 3600;
    final e = store.add(
      store.draft(
        station: dlf,
        rule: ScheduleRule.once(at, zone: const FixedOffsetZone(0)),
        source: ScheduleSource.programme,
        programme: ProgrammeRef(provider: 'dlr_spi', id: 'crid://x@1', title: 'Musikforum', startAt: at, endAt: at + 3300),
      ),
    );
    await pumpApp(tester);
    final home = tester.state<RadioHomeState>(find.byType(RadioHome));
    unawaited(home.openScheduleEditor(entry: e));
    await pumpUi(tester);
    await tester.tap(find.byKey(const ValueKey('schedule-save')));
    await pumpUi(tester);
    expect(store.read().byId(e.id)!.programme?.title, 'Musikforum');

    unawaited(home.openScheduleEditor(entry: store.read().byId(e.id)));
    await pumpUi(tester);
    await tester.tap(find.byKey(const ValueKey('repeat-daily')));
    await pumpUi(tester);
    await tester.tap(find.byKey(const ValueKey('schedule-save')));
    await pumpUi(tester);
    final saved = store.read().byId(e.id)!;
    expect(saved.rule.kind, ScheduleRepeat.daily);
    expect(saved.programme, isNull);
    expect(modelOf(tester).scheduleForProgramme('dlr_spi', 'crid://x@1'), isNull);
  });

  testWidgets('editor: weekly needs a day, stop after, label, conflict warning', (tester) async {
    addDue(dlf, at: now + 3600);
    await pumpApp(tester);
    await openDrawerWithJazz(tester);
    await tester.tap(find.byKey(const ValueKey('station-menu-seed-swissjazz-ch')));
    await pumpUi(tester);
    await tester.tap(find.text('Schedule start…'));
    await pumpUi(tester);
    expect(find.textContaining('Another start at the same minute: Deutschlandfunk'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('repeat-weekly')));
    await pumpUi(tester);
    // today (Thursday) is preselected; switch it off → error
    await tester.tap(find.byKey(const ValueKey('day-4')));
    await pumpUi(tester);
    expect(find.text('Pick at least one day.'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('schedule-save'))).onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('day-1')));
    await pumpUi(tester);
    await tester.enterText(find.byKey(const ValueKey('schedule-label')), 'Jazz Monday');
    await tester.tap(find.byKey(const ValueKey('schedule-stop')));
    await pumpUi(tester);
    await tester.tap(find.text('60 min').last);
    await pumpUi(tester);
    await tester.tap(find.byKey(const ValueKey('schedule-save')));
    await pumpUi(tester);
    final saved = services.schedules.read().entries.firstWhere((e) => e.station.uuid == 'seed-swissjazz-ch');
    expect(saved.rule.kind, ScheduleRepeat.weekly);
    expect(saved.rule.daysOfWeek, [1]);
    expect(saved.label, 'Jazz Monday');
    expect(saved.durationMin, 60);
    // Monday 7 Dec 2026, 13:00 UTC
    expect(saved.nextFireEpoch, DateTime.utc(2026, 12, 7, 13).millisecondsSinceEpoch ~/ 1000);
  });

  testWidgets('schedule page: --page schedule, groups, switch, delete with undo, pause', (tester) async {
    final a = addDue(jazz, at: now + 1800);
    final b = addDue(dlf, at: now + 2 * 86400);
    await pumpApp(tester, words: const ['--page', 'schedule']);
    await pumpUi(tester);
    expect(find.text('Schedule'), findsWidgets);
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Later'), findsOneWidget);
    expect(find.textContaining('in 30 min'), findsOneWidget);
    expect(find.text('Starts also work while the app is closed. A sleeping PC is not woken.'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('schedule-enabled-${a.id}')));
    await pumpUi(tester);
    expect(services.schedules.read().byId(a.id)!.enabled, isFalse);
    expect(find.text('Off & past'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('schedule-delete-${b.id}')));
    await pumpUi(tester);
    expect(services.schedules.read().byId(b.id), isNull);
    await tester.tap(find.text('Undo'));
    await pumpUi(tester);
    expect(services.schedules.read().byId(b.id), isNotNull);

    await tester.tap(find.text('Pause all'));
    await pumpUi(tester);
    expect(services.schedules.read().paused, isTrue);
    expect(modelOf(tester).pendingSchedules, isEmpty);

    // Esc-style back closes the page
    await tester.tap(find.byKey(const ValueKey('schedule-back')));
    await pumpUi(tester);
    expect(find.byKey(const ValueKey('open-schedule')), findsOneWidget);
  });

  testWidgets('in-app check fires a due start with a toast and auto-stop', (tester) async {
    await pumpApp(tester);
    final model = modelOf(tester);
    addDue(jazz, duration: 1);
    now += 60;
    final outcome = await settle(tester, model.runScheduled());
    expect(outcome, ScheduleRunOutcome.fired);
    expect(player.playedStations.single.uuid, jazz.uuid);
    expect(find.text('Scheduled start: Radio Swiss Jazz'), findsOneWidget);
    expect(notifier.sent, isEmpty);
    expect(model.scheduledStopArmed, isTrue);
    expect(services.schedules.read().entries.single.enabled, isFalse);
    expect(services.schedules.read().entries.single.lastStatus, ScheduleStatus.played);
    // a second run in the same minute does nothing
    expect(await settle(tester, model.runScheduled()), ScheduleRunOutcome.nothing);
    await tester.pump(const Duration(seconds: 61));
    expect(player.snapshot.status, PlaybackStatus.stopped);
    expect(model.scheduledStopArmed, isFalse);
  });

  testWidgets('a user station switch cancels the scheduled stop', (tester) async {
    await pumpApp(tester);
    final model = modelOf(tester);
    addDue(jazz, duration: 30);
    now += 60;
    await settle(tester, model.runScheduled());
    expect(model.scheduledStopArmed, isTrue);
    await settle(tester, model.playStation(dlf));
    expect(model.scheduledStopArmed, isFalse);
    expect(model.sleepSecondsLeft, 0);
  });

  testWidgets('stream errors retry 3 times, then error + message', (tester) async {
    player = _FlakyPlayer(5);
    services = makeServices(player);
    await pumpApp(tester);
    final model = modelOf(tester);
    final e = addDue(jazz);
    now += 60;
    expect(await settle(tester, model.runScheduled()), ScheduleRunOutcome.failed);
    expect(player.playedStations.length, 3);
    expect(services.schedules.read().byId(e.id)!.lastStatus, ScheduleStatus.error);
    expect(find.text('Scheduled start failed: Radio Swiss Jazz'), findsOneWidget);
  });

  testWidgets('a stream still connecting at the timeout is a failed attempt and is stopped', (tester) async {
    final stalling = _StallingPlayer(3);
    player = stalling;
    services = makeServices(player);
    await pumpApp(tester);
    final e = addDue(jazz);
    now += 60;
    var done = false;
    ScheduleRunOutcome? outcome;
    unawaited(modelOf(tester).runScheduled().then((o) {
      outcome = o;
      done = true;
    }));
    for (var i = 0; i < 40 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(outcome, ScheduleRunOutcome.failed);
    expect(player.playedStations, hasLength(3));
    expect(stalling.stops, greaterThanOrEqualTo(3));
    expect(player.snapshot.status, isNot(PlaybackStatus.connecting));
    expect(services.schedules.read().byId(e.id)!.lastStatus, ScheduleStatus.error);
    expect(find.text('Scheduled start: Radio Swiss Jazz'), findsNothing);
  });

  testWidgets('second attempt succeeds', (tester) async {
    player = _FlakyPlayer(1);
    services = makeServices(player);
    await pumpApp(tester);
    addDue(jazz);
    now += 60;
    expect(await settle(tester, modelOf(tester).runScheduled()), ScheduleRunOutcome.fired);
    expect(player.playedStations.length, 2);
  });

  testWidgets('missed start: one notification-style message, nothing plays', (tester) async {
    await pumpApp(tester);
    addDue(jazz, at: now + 60);
    addDue(dlf, at: now + 120);
    now += 3600;
    expect(await settle(tester, modelOf(tester).runScheduled()), ScheduleRunOutcome.missed);
    expect(player.playedStations, isEmpty);
    expect(find.textContaining('Missed scheduled start: '), findsOneWidget);
    expect(find.textContaining('(+1)'), findsOneWidget);
  });

  testWidgets('cold --control run-scheduled: hidden start notifies; nothing due quits', (tester) async {
    addDue(jazz);
    now += 60;
    await pumpApp(tester, words: const ['--control', 'run-scheduled']);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(player.playedStations.single.uuid, jazz.uuid);
    expect(notifier.sent.single.$1, 'Scheduled start: Radio Swiss Jazz');
    expect(windowCalls.contains('close'), isFalse);
    expect(windowCalls.contains('show'), isFalse);
  });

  testWidgets('cold --control run-scheduled with nothing due closes the app', (tester) async {
    await pumpApp(tester, words: const ['--control', 'run-scheduled']);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(player.playedStations, isEmpty);
    expect(windowCalls, contains('close'));
  });

  testWidgets('cold start ends with the scheduled stop', (tester) async {
    addDue(jazz, duration: 1);
    now += 60;
    await pumpApp(tester, words: const ['--control', 'run-scheduled']);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(windowCalls.contains('close'), isFalse);
    await tester.pump(const Duration(seconds: 61));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(windowCalls, contains('close'));
  });

  testWidgets('cold run-scheduled: no forced sync for the stale due entry; quits after the timer sync', (tester) async {
    final log = <String>[];
    final armed = <String>[];
    final unitDir = p.join(tmp.path, 'systemd', 'user');
    services = RadioServices(
      paths: paths,
      settings: SettingsStore(paths.settingsFile),
      favorites: FavoritesStore(paths.favoritesFile),
      lastStation: LastStationStore(paths.lastStationFile),
      playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
      client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
      player: player,
      readLook: () async => const {},
      autoLoadCatalog: false,
      notifier: notifier,
      schedules: ScheduleStore(paths.schedulesFile, zone: const FixedOffsetZone(0), clock: () => now),
      scheduleTimer: ScheduleTimerSync(
        unitDir: unitDir,
        executable: '/opt/maprisma-radio/maprisma-radio',
        runner: (args) async {
          await Future<void>.delayed(const Duration(milliseconds: 100)); // systemctl is slow
          log.add('systemctl ${args.join(' ')}');
          if (args.first == 'restart') {
            armed.add(
              File(p.join(unitDir, scheduleTimerName)).readAsLinesSync().firstWhere((l) => l.startsWith('OnCalendar=')),
            );
          }
          return 0;
        },
        clock: () => now,
      ),
    );
    // daily 12:30 UTC; the PC slept until 15:00 → missed, next is tomorrow 12:30
    final store = services.schedules;
    store.add(store.draft(station: jazz, rule: ScheduleRule.repeating(ScheduleRepeat.daily, 12, 30, zone: const FixedOffsetZone(0))));
    now += 3 * 3600;
    await pumpApp(tester, words: const ['--control', 'run-scheduled']);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('maprisma-radio/window'),
      (call) async {
        log.add('window ${call.method}');
        return null;
      },
    );
    for (var i = 0; i < 40 && !log.contains('window close'); i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(player.playedStations, isEmpty);
    expect(armed, isNotEmpty);
    expect(armed, everyElement('OnCalendar=2026-12-04 12:30:00 UTC'));
    expect(log, contains('window close'));
    expect(log.lastIndexOf('systemctl restart $scheduleTimerName'), lessThan(log.indexOf('window close')));
  });

  testWidgets('timer sync uses the injected runner only', (tester) async {
    final calls = <List<String>>[];
    final unitDir = p.join(tmp.path, 'systemd', 'user');
    services = RadioServices(
      paths: paths,
      settings: SettingsStore(paths.settingsFile),
      favorites: FavoritesStore(paths.favoritesFile),
      lastStation: LastStationStore(paths.lastStationFile),
      playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
      client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
      player: player,
      readLook: () async => const {},
      autoLoadCatalog: false,
      schedules: ScheduleStore(paths.schedulesFile, zone: const FixedOffsetZone(0), clock: () => now),
      scheduleTimer: ScheduleTimerSync(
        unitDir: unitDir,
        executable: '/opt/maprisma-radio/maprisma-radio',
        runner: (args) async {
          calls.add(args);
          return 0;
        },
        clock: () => now,
      ),
    );
    await pumpApp(tester);
    final model = modelOf(tester);
    final entry = model.addSchedule(
      model.draftSchedule(station: jazz, rule: ScheduleRule.once(now + 600, zone: model.scheduleZone)),
    );
    await pumpUi(tester);
    expect(File(p.join(unitDir, scheduleTimerName)).readAsStringSync(), contains('OnCalendar=2026-12-03 12:10:00 UTC'));
    expect(calls, contains(equals(['enable', scheduleTimerName])));
    model.removeSchedule(entry!.id);
    await pumpUi(tester);
    expect(File(p.join(unitDir, scheduleTimerName)).existsSync(), isFalse);
    expect(calls.last, ['daemon-reload']);
  });

  testWidgets('0.9.11: a timer that could not be armed is shown, retried every minute, and noted at quit', (tester) async {
    final calls = <List<String>>[];
    var restartFails = true;
    var active = false; // systemd's view: a failed restart leaves the timer inactive
    final unitDir = p.join(tmp.path, 'systemd', 'user');
    services = RadioServices(
      paths: paths,
      settings: SettingsStore(paths.settingsFile),
      favorites: FavoritesStore(paths.favoritesFile),
      lastStation: LastStationStore(paths.lastStationFile),
      playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
      client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
      player: player,
      readLook: () async => const {},
      autoLoadCatalog: false,
      schedules: ScheduleStore(paths.schedulesFile, zone: const FixedOffsetZone(0), clock: () => now),
      notifier: notifier,
      scheduleTimer: ScheduleTimerSync(
        unitDir: unitDir,
        executable: '/opt/maprisma-radio/maprisma-radio',
        runner: (args) async {
          calls.add(args);
          if (args.first == 'restart') {
            if (restartFails) return 1;
            active = true;
          }
          if (args.first == 'is-active') return active ? 0 : 3;
          return 0;
        },
        clock: () => now,
      ),
    );
    const failedText =
        'The system timer for scheduled starts could not be set up: starts happen only while Maprisma Radio is running. It is tried again every minute.';
    addDue(jazz, at: now + 1800);
    await pumpApp(tester, words: const ['--page', 'schedule']);
    await pumpUi(tester);
    final model = modelOf(tester);
    expect(model.scheduleTimerFailed, isTrue);
    expect(find.text(failedText), findsOneWidget);

    // a normal (failed) sync never notifies
    expect(notifier.sent, isEmpty);

    // a minute later it is tried again: still failing, still shown, no notification
    calls.clear();
    await tester.pump(const Duration(seconds: 61));
    await pumpUi(tester);
    expect(calls, contains(equals(['restart', scheduleTimerName])));
    expect(model.scheduleTimerFailed, isTrue);
    expect(notifier.sent, isEmpty);

    // the next minute it works (the files already match: still activated)
    restartFails = false;
    calls.clear();
    await tester.pump(const Duration(seconds: 61));
    await pumpUi(tester);
    expect(calls, contains(equals(['restart', scheduleTimerName])));
    expect(model.scheduleTimerFailed, isFalse);
    expect(find.text(failedText), findsNothing);

    // quitting right after a failed sync (retry pending): one more sync, then one notification
    restartFails = true;
    active = false;
    model.addSchedule(
      model.draftSchedule(station: dlf, rule: ScheduleRule.once(now + 3600, zone: model.scheduleZone)),
    );
    await pumpUi(tester);
    expect(model.scheduleTimerFailed, isTrue);
    calls.clear();
    await settle(tester, model.settleScheduleTimer(atQuit: true));
    expect(calls, contains(equals(['restart', scheduleTimerName])), reason: 'the final try at quit');
    expect(notifier.sent, hasLength(1));
    expect(notifier.sent.single.$1, startsWith('Scheduled starts will not happen while Maprisma Radio is closed'));
    // no retry is left armed after the quit sync
    calls.clear();
    await tester.pump(const Duration(seconds: 61));
    await pumpUi(tester);
    expect(calls, isEmpty);
  });
}
