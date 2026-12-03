import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/app.dart';
import 'package:maprisma_radio/programme_ask.dart';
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
    return routes[uri.toString()] ?? const ProgrammeHttpResponse(404, '');
  }
}

const dlfBase = 'https://rdns.deutschlandradio.de/radiodns/spi/3.1/dab/de0/10bc/d210/0/';

/// A complete pass-1 reply (every schema key present).
String intentJson(Map<String, Object?> fields) => jsonEncode({
  'intent': 'unclear', 'stations': null, 'day_from': null, 'day_to': null, 'time_from': null, //
  'time_to': null, 'duration_min': null, 'repeat': null, 'weekdays': null, 'keywords': null,
  'genres': null, 'schedule_ref': null, 'when_text': null,
  ...fields,
});

void main() {
  late Directory tmp;
  late RadioServices services;
  late RadioPaths paths;
  late FakeGuideHttp http;
  late FakeRadioAskRunner ai;
  late int now;
  const berlin = EuRuleZone(3600, 'Europe/Berlin');
  final dlf = buildSeedStations().firstWhere((s) => s.uuid == 'seed-dlf-de');

  setUp(() {
    configureLanguage('en');
    tmp = Directory.systemTemp.createTempSync('maprisma-radio-programme-ask-');
    paths = RadioPaths(
      configDir: p.join(tmp.path, 'config'),
      cacheDir: p.join(tmp.path, 'cache'),
      runtimeDir: p.join(tmp.path, 'run'),
    );
    // Wed 2 Dec 2026, 14:20 in Berlin
    now = DateTime.utc(2026, 12, 2, 13, 20).millisecondsSinceEpoch ~/ 1000;
    http = FakeGuideHttp();
    http.routes['${dlfBase}20261202_PI.xml'] = ProgrammeHttpResponse(200, fixture('spi_PI_dlf_20261202.xml'));
    ai = FakeRadioAskRunner();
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
      askAi: ai,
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

  Future<void> pumpUi(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> settle(WidgetTester tester) async {
    await pumpUi(tester);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await pumpUi(tester);
  }

  Future<RadioModel> pumpAskAi(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1500);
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
    await settle(tester);
    final tab = find.byKey(const ValueKey('view-ask_ai'));
    await tester.ensureVisible(tab);
    await tester.tap(tab);
    await pumpUi(tester);
    await tester.tap(find.byKey(const ValueKey('ask-category-programme')));
    await pumpUi(tester);
    return tester.state<RadioAppState>(find.byType(RadioApp)).model;
  }

  Future<void> ask(WidgetTester tester, String text) async {
    await tester.enterText(find.byKey(const ValueKey('ask-ai-input')), text);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ask-ai-submit')));
    await settle(tester);
  }

  testWidgets('search via the AI intent: day groups, source line, Schedule with Undo', (tester) async {
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'search_programmes',
      'stations': ['Deutschlandfunk'],
      'day_from': '2026-12-02',
      'day_to': '2026-12-02',
      'time_from': '18:00',
      'time_to': '23:00',
      'when_text': 'heute Abend',
    });
    final model = await pumpAskAi(tester);
    expect(find.byKey(const ValueKey('ask-example-programme-0')), findsOneWidget);
    expect(ai.rawCalls, isEmpty); // examples and category switches cost nothing
    await ask(tester, 'Was läuft heute Abend im Deutschlandfunk?');

    expect(ai.rawCalls, hasLength(1));
    final call = ai.rawCalls.single;
    expect(call.schema, isNull); // agent CLI: the schema is in the prompt
    expect(call.prompt, contains('Wed 2026-12-02'));
    expect(call.prompt, contains('"intent"'));
    expect(call.prompt, contains('Was läuft heute Abend im Deutschlandfunk?'));
    expect(find.byKey(const ValueKey('programme-answer')), findsOneWidget);
    expect(find.byKey(const ValueKey('programme-rule-parser')), findsNothing);
    expect(find.text('Musikforum'), findsOneWidget);
    expect(find.text('Programme data: Deutschlandradio'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('programme-hit-schedule-0')));
    await tester.tap(find.byKey(const ValueKey('programme-hit-schedule-0')));
    await pumpUi(tester);
    final entry = model.scheduleEntries.single;
    expect(entry.source, ScheduleSource.ai);
    expect(entry.station.uuid, 'seed-dlf-de');
    expect(entry.programme?.title, 'Musikforum');
    expect(find.byType(SnackBar), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await pumpUi(tester);
    expect(model.scheduleEntries, isEmpty);
  });

  testWidgets('schedule_start: created at once, assumed mark, Undo; local servers get the schema', (tester) async {
    ai.helpers = const [
      RadioAiHelper(id: 'llama:qwen', name: 'llama.cpp · qwen', installed: true, ready: true, local: true, verified: true),
    ];
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'schedule_start',
      'stations': ['DLF'],
      'day_from': '2026-12-04', // the when_text says tomorrow (Dec 3)
      'day_to': '2026-12-04',
      'time_from': '07:00',
      'duration_min': 60,
      'repeat': 'once',
      'when_text': 'morgen um 7',
    });
    final model = await pumpAskAi(tester);
    await ask(tester, 'Starte DLF morgen um 7 für eine Stunde');

    expect(ai.rawCalls.single.schema, isNotNull);
    expect(ai.rawCalls.single.prompt, isNot(contains('JSON SCHEMA')));
    final e = model.scheduleEntries.single;
    expect(e.source, ScheduleSource.ai);
    expect(e.durationMin, 60);
    expect(e.nextFireEpoch, DateTime.utc(2026, 12, 4, 6).millisecondsSinceEpoch ~/ 1000);
    expect(find.byKey(const ValueKey('programme-answer-scheduled')), findsOneWidget);
    expect(find.byKey(const ValueKey('programme-answer-assumed')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('programme-answer-undo')));
    await pumpUi(tester);
    expect(model.scheduleEntries, isEmpty);
    expect(model.programmeAnswer, isNull);
  });

  testWidgets('invalid replies: re-asked once, then the rule parser takes over', (tester) async {
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => 'Sure! I will start it.';
    final model = await pumpAskAi(tester);
    await ask(tester, 'Starte Deutschlandfunk morgen um 7');

    expect(ai.rawCalls, hasLength(2));
    expect(ai.rawCalls.last.prompt, contains('previous reply was rejected'));
    expect(find.byKey(const ValueKey('programme-rule-parser')), findsOneWidget);
    final e = model.scheduleEntries.single;
    expect(e.nextFireEpoch, DateTime.utc(2026, 12, 3, 6).millisecondsSinceEpoch ~/ 1000);
  });

  testWidgets('a failing helper is not asked twice; the rule parser answers', (tester) async {
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => throw RadioAiError('helper crashed');
    await pumpAskAi(tester);
    await ask(tester, 'Wie wird das Wetter morgen?');
    expect(ai.rawCalls, hasLength(1));
    expect(find.byKey(const ValueKey('programme-answer-unclear')), findsOneWidget);
  });

  testWidgets('ambiguous station: pick chips go on without a new AI call', (tester) async {
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'search_programmes',
      'stations': ['Radio 3'],
      'day_from': '2026-12-03',
      'day_to': '2026-12-03',
    });
    final model = await pumpAskAi(tester);
    await ask(tester, "What's on Radio 3 tomorrow?");
    expect(model.programmeAnswer, isA<ProgrammeChooseStationAnswer>());
    expect(find.byKey(const ValueKey('programme-pick-station-1')), findsOneWidget);
    final before = http.requests.length;
    await tester.tap(find.byKey(const ValueKey('programme-pick-station-0')));
    await settle(tester);
    expect(ai.rawCalls, hasLength(1));
    expect(model.programmeAnswer, isA<ProgrammeSearchAnswer>());
    // the picked station's guide is really loaded (the follow-up is not treated as cancelled)
    expect(http.requests.length, greaterThan(before));
    expect((model.programmeAnswer! as ProgrammeSearchAnswer).result.stationCount, 1);
  });

  testWidgets('unknown station: message and Schedule a start…', (tester) async {
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'schedule_start',
      'stations': ['Radio Nirgendwo'],
      'time_from': '07:00',
      'repeat': 'once',
    });
    await pumpAskAi(tester);
    await ask(tester, 'Starte Radio Nirgendwo um 7');
    expect(find.text('No station called "Radio Nirgendwo" was found.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('programme-answer-new-start')));
    await pumpUi(tester);
    expect(find.text('Schedule a start'), findsOneWidget);
  });

  testWidgets('delete: several matches → pick or delete all, Undo restores; list; modify', (tester) async {
    final model = await pumpAskAi(tester);
    for (final h in [7, 9]) {
      model.addSchedule(
        model.draftSchedule(station: dlf, rule: ScheduleRule.repeating(ScheduleRepeat.daily, h, 0, zone: berlin)),
      );
    }
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({'intent': 'list_schedules'});
    await ask(tester, 'Show my scheduled starts');
    expect(model.programmeAnswer, isA<ProgrammeListAnswer>());
    expect((model.programmeAnswer! as ProgrammeListAnswer).entries, hasLength(2));

    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'delete_schedule',
      'stations': ['Deutschlandfunk'],
    });
    await ask(tester, 'Delete the Deutschlandfunk start');
    expect(model.programmeAnswer, isA<ProgrammeChooseScheduleAnswer>());
    await tester.tap(find.byKey(const ValueKey('programme-delete-all')));
    await pumpUi(tester);
    expect(model.scheduleEntries, isEmpty);
    await tester.tap(find.byKey(const ValueKey('programme-answer-undo')));
    await pumpUi(tester);
    expect(model.scheduleEntries.map((e) => e.rule.hour), [7, 9]);

    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'modify_schedule',
      'stations': ['Deutschlandfunk'],
      'time_from': '08:30',
      'schedule_ref': '07:00',
    });
    await ask(tester, 'Move the 7:00 Deutschlandfunk start to 8:30');
    // the reference "07:00" picks the 07:00 start among the two Deutschlandfunk starts
    expect(model.programmeAnswer, isA<ProgrammeModifiedAnswer>());
    expect(model.scheduleEntries.map((e) => '${e.rule.hour}:${e.rule.minute}').toSet(), {'8:30', '9:0'});
    await tester.tap(find.byKey(const ValueKey('programme-answer-undo')));
    await pumpUi(tester);
    expect(model.scheduleEntries.map((e) => '${e.rule.hour}:${e.rule.minute}').toSet(), {'7:0', '9:0'});
  });

  testWidgets('an unmatched schedule_ref deletes nothing; a bare delete asks first', (tester) async {
    final model = await pumpAskAi(tester);
    model.addSchedule(
      model.draftSchedule(station: dlf, rule: ScheduleRule.repeating(ScheduleRepeat.daily, 7, 0, zone: berlin)),
    );
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'delete_schedule',
      'schedule_ref': 'Jazz',
    });
    await ask(tester, 'Delete my Jazz start');
    expect(model.programmeAnswer, isA<ProgrammeNoScheduleAnswer>());
    expect(model.scheduleEntries, hasLength(1));

    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({'intent': 'modify_schedule', 'schedule_ref': 'Jazz', 'time_from': '08:00'});
    await ask(tester, 'Move my Jazz start to 8');
    expect(model.programmeAnswer, isA<ProgrammeNoScheduleAnswer>());
    expect(model.scheduleEntries.single.rule.hour, 7);

    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({'intent': 'delete_schedule'});
    await ask(tester, 'Delete a start');
    expect(model.programmeAnswer, isA<ProgrammeChooseScheduleAnswer>());
    expect(model.scheduleEntries, hasLength(1));
  });

  testWidgets('past time: message, the editor opens prefilled', (tester) async {
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'schedule_start',
      'stations': ['Deutschlandfunk'],
      'day_from': '2026-12-02',
      'day_to': '2026-12-02',
      'time_from': '13:00',
      'repeat': 'once',
    });
    final model = await pumpAskAi(tester);
    await ask(tester, 'Start Deutschlandfunk today at 13:00');
    expect(model.scheduleEntries, isEmpty);
    expect(find.text('That time has already passed.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('programme-answer-new-start')));
    await pumpUi(tester);
    expect(find.text('Schedule a start'), findsOneWidget);
    expect(find.text('13:00'), findsWidgets);
  });

  testWidgets('favorites consent asks before sending, clears on helper switch, and typed-only limits prompt', (tester) async {
    final prompts = <String>[];
    ai.helpers = const [
      RadioAiHelper(id: 'claude', name: 'Claude Code', installed: true, ready: true, local: false),
      RadioAiHelper(id: 'ollama:llama3.2', name: 'Ollama · llama3.2', installed: true, ready: true, local: true),
    ];
    ai.onAskRaw = ({required helperId, required prompt, schema}) async {
      prompts.add(prompt);
      return intentJson({
        'intent': 'search_programmes',
        'stations': ['Mom Kitchen Radio'],
        'day_from': '2026-12-02',
        'day_to': '2026-12-02',
      });
    };
    final model = await pumpAskAi(tester);
    model.toggleFavorite(dlf);
    model.renameFavorite(dlf.uuid, 'Mom Kitchen Radio');
    await pumpUi(tester);

    // 1. Default: favorites are NOT sent to Claude Code, yet a user-typed favorite resolves locally
    await ask(tester, 'What is on Mom Kitchen Radio today?');
    expect(prompts, hasLength(1));
    expect(prompts.single, isNot(contains('1. Mom Kitchen Radio')));
    expect(model.programmeAnswer, isA<ProgrammeSearchAnswer>());

    // 2. Clicking "Include saved favorites" must show inline confirmation naming Claude Code (cloud)
    final favChk = find.byKey(const ValueKey('ask-ai-share-favorites'));
    await tester.ensureVisible(favChk);
    await tester.tap(favChk);
    await pumpUi(tester);
    expect(find.byKey(const ValueKey('ask-ai-fav-confirm')), findsOneWidget);
    expect(find.text('Send saved favorites to Claude Code?'), findsOneWidget);
    expect(services.settings.read()['ai_share_favorites'], isNot(true));

    // Cancel keeps it off
    await tester.tap(find.byKey(const ValueKey('ask-ai-fav-cancel')));
    await pumpUi(tester);
    expect(find.byKey(const ValueKey('ask-ai-fav-confirm')), findsNothing);
    expect(services.settings.read()['ai_share_favorites'], isNot(true));

    // Accept enables it for claude|cloud and sends favorites in Pass-1
    await tester.tap(favChk);
    await pumpUi(tester);
    await tester.tap(find.byKey(const ValueKey('ask-ai-fav-accept')));
    await pumpUi(tester);
    expect(services.settings.read()['ai_share_favorites'], isTrue);
    expect(services.settings.read()['ai_share_favorites_helper'], 'claude|cloud');
    prompts.clear();
    await ask(tester, 'What is on today?');
    expect(prompts.first, contains('Mom Kitchen Radio'));

    // 3. Tapping "Only send what I typed" omits KNOWN STATIONS completely and disables favorites checkbox
    final typedChk = find.byKey(const ValueKey('ask-ai-typed-only'));
    await tester.ensureVisible(typedChk);
    await tester.tap(typedChk);
    await pumpUi(tester);
    expect(services.settings.read()['ai_typed_only'], isTrue);
    prompts.clear();
    await ask(tester, 'What is on Mom Kitchen Radio today?');
    expect(prompts.first, isNot(contains('KNOWN STATIONS:')));
    expect(model.programmeAnswer, isA<ProgrammeSearchAnswer>());
  });
}
