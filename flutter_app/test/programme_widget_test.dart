import 'dart:async';
import 'dart:io';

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

String fixture(String name) =>
    File('../packages/maprisma_radio_core/test/fixtures/programme/$name').readAsStringSync();

class FakeGuideHttp implements ProgrammeHttpClient {
  final Map<String, ProgrammeHttpResponse> routes = {};
  final List<Uri> requests = [];

  @override
  Future<ProgrammeHttpResponse> get(Uri uri, {required Set<String> allowedHosts}) async {
    if (!programmeUrlAllowed(uri, allowedHosts)) throw const ProgrammeFetchException('blocked');
    requests.add(uri);
    return routes[uri.toString()] ?? const ProgrammeHttpResponse(404, '<!DOCTYPE html><p>404</p>');
  }
}

const dlfBase = 'https://rdns.deutschlandradio.de/radiodns/spi/3.1/dab/de0/10bc/d210/0/';

void main() {
  late Directory tmp;
  late RadioServices services;
  late RadioPaths paths;
  late FakeGuideHttp http;
  late int now;
  const berlin = EuRuleZone(3600, 'Europe/Berlin');

  final dlf = buildSeedStations().firstWhere((s) => s.uuid == 'seed-dlf-de');

  setUp(() {
    configureLanguage('en');
    tmp = Directory.systemTemp.createTempSync('maprisma-radio-programme-');
    paths = RadioPaths(
      configDir: p.join(tmp.path, 'config'),
      cacheDir: p.join(tmp.path, 'cache'),
      runtimeDir: p.join(tmp.path, 'run'),
    );
    // Wed 2 Dec 2026, 14:20 in Berlin: "Wissen aktuell" (14:10-15:00) is on air
    now = DateTime.utc(2026, 12, 2, 13, 20).millisecondsSinceEpoch ~/ 1000;
    http = FakeGuideHttp();
    http.routes['${dlfBase}20261202_PI.xml'] = ProgrammeHttpResponse(200, fixture('spi_PI_dlf_20261202.xml'));
    services = RadioServices(
      paths: paths,
      settings: SettingsStore(paths.settingsFile),
      favorites: FavoritesStore(paths.favoritesFile),
      lastStation: LastStationStore(paths.lastStationFile),
      playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
      client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
      player: FakeRadioPlayer(),
      readLook: () async => const {},
      autoLoadCatalog: false,
      schedules: ScheduleStore(paths.schedulesFile, zone: berlin, clock: () => now),
      programmes: ProgrammeService(
        cache: ProgrammeCache(paths.programmeCacheFile, clock: () => now),
        http: http,
        zone: berlin,
        clock: () => now,
      ),
    );
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('maprisma-radio/window'),
      (call) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('maprisma-radio/window'),
        null,
      ),
    );
    await tester.pumpWidget(RadioApp(services: services, relook: null));
    await tester.pump(const Duration(milliseconds: 50));
  }

  Future<void> pumpUi(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> openProgramme(WidgetTester tester, RadioStation st) async {
    unawaited(tester.state<RadioHomeState>(find.byType(RadioHome)).openProgramme(st));
    await pumpUi(tester);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await pumpUi(tester);
  }

  RadioModel modelOf(WidgetTester tester) => tester.state<RadioAppState>(find.byType(RadioApp)).model;

  testWidgets('guide: Now card, upcoming list, source line, toggle creates a programme start', (tester) async {
    await pumpApp(tester);
    await openProgramme(tester, dlf);

    expect(find.byKey(const ValueKey('programme-now')), findsOneWidget);
    expect(find.text('Wissen aktuell'), findsOneWidget);
    expect(find.text('Hintergrund Wissen und Bildung'), findsWidgets);
    expect(find.text('Programme data: Deutschlandradio'), findsOneWidget);
    expect(find.byKey(const ValueKey('programme-day-0')), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Tomorrow'), findsOneWidget);
    expect(http.requests.map((u) => u.toString()), contains('${dlfBase}20261202_PI.xml'));

    // stop at the end, then the clock of the first upcoming item (16:30-17:00)
    await tester.tap(find.byKey(const ValueKey('programme-stop-at-end')));
    await pumpUi(tester);
    expect(services.settings.read()['programme_stop_at_end'], isTrue);
    await tester.tap(find.byKey(const ValueKey('programme-clock-0')));
    await pumpUi(tester);
    final entry = services.schedules.read().entries.single;
    expect(entry.source, ScheduleSource.programme);
    expect(entry.station.uuid, 'seed-dlf-de');
    expect(entry.rule.kind, ScheduleRepeat.once);
    expect(entry.nextFireEpoch, DateTime.utc(2026, 12, 2, 15, 30).millisecondsSinceEpoch ~/ 1000);
    expect(entry.durationMin, 30);
    expect(entry.programme?.provider, 'dlr_spi');
    expect(modelOf(tester).scheduleForProgramme('dlr_spi', entry.programme!.id), isNotNull);
    final clock = tester.widget<IconButton>(find.byKey(const ValueKey('programme-clock-0')));
    expect(clock.isSelected, isTrue);

    // toggling again removes it
    await tester.tap(find.byKey(const ValueKey('programme-clock-0')));
    await pumpUi(tester);
    expect(services.schedules.read().entries, isEmpty);

    // Open schedule closes the dialog and opens the page
    await tester.tap(find.byKey(const ValueKey('programme-open-schedule')));
    await pumpUi(tester);
    expect(find.byKey(const ValueKey('programme-title')), findsNothing);
    expect(find.byKey(const ValueKey('schedule-add')), findsOneWidget);
  });

  testWidgets('day switcher: a day without data shows the empty state; cache reused', (tester) async {
    await pumpApp(tester);
    await openProgramme(tester, dlf);
    final before = http.requests.length;
    await tester.tap(find.byKey(const ValueKey('programme-day-1')));
    await pumpUi(tester);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await pumpUi(tester);
    expect(find.byKey(const ValueKey('programme-empty')), findsOneWidget);
    // 20261202 came from the cache, only 20261203 was asked for
    expect(http.requests.skip(before).map((u) => u.toString()), ['${dlfBase}20261203_PI.xml']);
  });

  testWidgets('errors show Retry; Retry loads again', (tester) async {
    http.routes['${dlfBase}20261202_PI.xml'] = const ProgrammeHttpResponse(500, 'down');
    http.routes['${dlfBase}20261201_PI.xml'] = const ProgrammeHttpResponse(500, 'down');
    await pumpApp(tester);
    await openProgramme(tester, dlf);
    expect(find.byKey(const ValueKey('programme-error')), findsOneWidget);
    http.routes['${dlfBase}20261202_PI.xml'] = ProgrammeHttpResponse(200, fixture('spi_PI_dlf_20261202.xml'));
    await tester.tap(find.byKey(const ValueKey('programme-retry')));
    await pumpUi(tester);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await pumpUi(tester);
    expect(find.byKey(const ValueKey('programme-now')), findsOneWidget);
  });

  testWidgets('no guide: message, Schedule a start… opens the editor', (tester) async {
    final jazz = buildSeedStations().firstWhere((s) => s.uuid == 'seed-swissjazz-ch');
    await pumpApp(tester);
    await openProgramme(tester, jazz);
    expect(find.byKey(const ValueKey('programme-none')), findsOneWidget);
    expect(find.byKey(const ValueKey('programme-source')), findsNothing);
    expect(http.requests, isEmpty);
    await tester.tap(find.byKey(const ValueKey('programme-schedule')));
    await pumpUi(tester);
    expect(find.text('Schedule a start'), findsOneWidget);
  });

  testWidgets('multiline DLF descriptions collapse newlines until tapped', (tester) async {
    // 02:00 Berlin: "Deutschlandfunk Radionacht" (00:05-06:00) is on air with a multiline description
    now = DateTime.utc(2026, 12, 2, 1, 0).millisecondsSinceEpoch ~/ 1000;
    await pumpApp(tester);
    await openProgramme(tester, dlf);

    final nowCard = find.byKey(const ValueKey('programme-now'));
    Text findDescIn(Finder scope) => tester
        .widgetList<Text>(find.descendant(of: scope, matching: find.byType(Text)))
        .firstWhere((t) => (t.data ?? '').contains('Fazit'));

    final collapsed = findDescIn(nowCard);
    expect(collapsed.data, isNot(contains('\n')));
    expect(collapsed.data, contains(' · '));
    expect(collapsed.maxLines, 2);

    await tester.tap(nowCard);
    await pumpUi(tester);
    final expanded = findDescIn(nowCard);
    expect(expanded.data, contains('\n'));
    expect(expanded.maxLines, 30);
  });
}
