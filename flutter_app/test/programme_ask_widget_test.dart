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

  testWidgets('0.9.11: a chosen agent that keeps tools is never used, and says why', (tester) async {
    ai.helpers = const [
      RadioAiHelper(id: 'claude', name: 'Claude Code', installed: true, ready: true),
      RadioAiHelper(id: 'copilot', name: 'GitHub Copilot', installed: true, hasTools: true, note: radioAiToolsError),
    ];
    ai.sharedHelper = 'copilot';
    final model = await pumpAskAi(tester);
    final cfg = services.settings.read();
    expect(model.activeAiHelper(cfg), isNull);
    await tester.runAsync(() => model.askAi(RadioAiCategory.topics, 'Jazz', settings: cfg));
    await pumpUi(tester);
    const why =
        'GitHub Copilot keeps tools (file reads, MCP servers) that Maprisma Radio cannot switch off, and every question carries station and programme data from the web: it is not used. Choose another AI helper in Settings › AI.';
    expect(model.aiError, why);
    expect(find.text(why), findsWidgets);
    expect(ai.calls, isEmpty);
    expect(ai.rawCalls, isEmpty);
    // Automatic never picks it
    ai.sharedHelper = '';
    await tester.runAsync(model.refreshAiHelpers);
    expect(model.activeAiHelper(services.settings.read())?.id, 'claude');
  });

  testWidgets('a helper chosen in Maprisma Settings that is not ready is an error, never replaced', (tester) async {
    ai.helpers = const [
      RadioAiHelper(id: 'claude', name: 'Claude Code', installed: true, ready: true),
      RadioAiHelper(id: 'ollama:llama3.2', name: 'Ollama · llama3.2', installed: true, ready: true),
    ];
    ai.sharedHelper = 'llama:gone';
    final model = await pumpAskAi(tester);
    final cfg = services.settings.read();
    expect(model.activeAiHelper(cfg), isNull);
    expect(model.missingAiHelper(cfg), 'llama:gone');
    await tester.runAsync(() => model.askAi(RadioAiCategory.topics, 'Jazz', settings: cfg));
    await pumpUi(tester);
    expect(model.aiError, 'llama:gone is not available. Start it or choose another AI helper in Settings › AI, then refresh.');
    expect(ai.calls, isEmpty);
    expect(ai.rawCalls, isEmpty);
    // the Ask AI page says so before anything is typed (and the selector names it)
    expect(find.byKey(const ValueKey('ask-ai-missing-helper')), findsOneWidget);
    expect(
      find.text('llama:gone is not available. Start it or choose another AI helper in Settings › AI, then refresh.'),
      findsWidgets,
    );
    expect(find.text('llama:gone (not available)'), findsWidgets);
    expect(find.byKey(const ValueKey('ask-ai-destination')), findsNothing);
    // automatic (nothing chosen), local first: no llama-server / LM Studio here, so Ollama before
    // the agent
    ai.sharedHelper = '';
    await tester.runAsync(model.refreshAiHelpers);
    expect(model.activeAiHelper(services.settings.read())?.id, 'ollama:llama3.2');
    expect(model.missingAiHelper(services.settings.read()), isNull);
  });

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

  testWidgets('schedule_start: a proposal, saved only on Confirm (once), assumed mark, Undo; local servers get the schema', (tester) async {
    ai.helpers = const [
      RadioAiHelper(id: 'llama:qwen', name: 'llama.cpp · qwen', installed: true, ready: true, verified: true),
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
    // nothing saved yet: the proposal shows the action and the start
    expect(model.scheduleEntries, isEmpty);
    expect(model.programmeAnswer, isA<ProgrammeConfirmAnswer>());
    expect(find.text('Create this scheduled start?'), findsOneWidget);
    expect(find.byKey(const ValueKey('programme-confirm-line-0')), findsOneWidget);
    expect(find.textContaining('Stops after 60 min'), findsOneWidget);
    expect(find.text('Nothing is saved until you click Confirm.'), findsOneWidget);
    expect(find.byKey(const ValueKey('programme-answer-assumed')), findsOneWidget);
    final proposal = model.programmeAnswer! as ProgrammeConfirmAnswer;
    await tester.tap(find.byKey(const ValueKey('programme-answer-confirm')));
    await pumpUi(tester);
    final e = model.scheduleEntries.single;
    expect(e.source, ScheduleSource.ai);
    expect(e.durationMin, 60);
    expect(e.nextFireEpoch, DateTime.utc(2026, 12, 4, 6).millisecondsSinceEpoch ~/ 1000);
    expect(find.byKey(const ValueKey('programme-answer-scheduled')), findsOneWidget);
    expect(find.byKey(const ValueKey('programme-answer-assumed')), findsOneWidget);
    // applied at most once: a second confirm of the same proposal writes nothing
    expect(proposal.applied, isTrue);
    expect(() => model.programmeAsk!.confirm(proposal), throwsStateError);
    expect(model.scheduleEntries, hasLength(1));

    await tester.tap(find.byKey(const ValueKey('programme-answer-undo')));
    await pumpUi(tester);
    expect(model.scheduleEntries, isEmpty);
    expect(model.programmeAnswer, isNull);
  });

  testWidgets('a proposal: Cancel saves nothing; a time gone by before Confirm saves nothing', (tester) async {
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'schedule_start',
      'stations': ['Deutschlandfunk'],
      'day_from': '2026-12-02',
      'day_to': '2026-12-02',
      'time_from': '15:00',
      'repeat': 'once',
    });
    final model = await pumpAskAi(tester);
    await ask(tester, 'Start Deutschlandfunk today at 15:00');
    expect(model.programmeAnswer, isA<ProgrammeConfirmAnswer>());
    await tester.tap(find.byKey(const ValueKey('programme-answer-cancel')));
    await pumpUi(tester);
    expect(model.programmeAnswer, isA<ProgrammeCancelledAnswer>());
    expect(find.text('Cancelled. Nothing was saved.'), findsOneWidget);
    expect(model.scheduleEntries, isEmpty);
    expect(services.schedules.read().entries, isEmpty);

    await ask(tester, 'Start Deutschlandfunk today at 15:00');
    expect(model.programmeAnswer, isA<ProgrammeConfirmAnswer>());
    now += 3600; // 15:20: the start went by while the proposal was shown
    await tester.tap(find.byKey(const ValueKey('programme-answer-confirm')));
    await pumpUi(tester);
    expect(model.programmeAnswer, isA<ProgrammeInvalidAnswer>());
    expect(find.text('That time has already passed.'), findsOneWidget);
    expect(model.scheduleEntries, isEmpty);
  });

  testWidgets('a start changed after the proposal was shown is left alone (stale)', (tester) async {
    final model = await pumpAskAi(tester);
    final seven = model.addSchedule(
      model.draftSchedule(station: dlf, rule: ScheduleRule.repeating(ScheduleRepeat.daily, 7, 0, zone: berlin)),
    )!;
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'modify_schedule',
      'stations': ['Deutschlandfunk'],
      'time_from': '08:30',
    });
    await ask(tester, 'Move the Deutschlandfunk start to 8:30');
    expect(model.programmeAnswer, isA<ProgrammeConfirmAnswer>());
    expect(find.text('Change this scheduled start?'), findsOneWidget);
    expect(find.textContaining('Now: '), findsOneWidget);
    expect(find.textContaining('New: '), findsOneWidget);
    // edited elsewhere (Schedule page, another window) before Confirm
    model.updateSchedule(seven.copyWith(durationMin: 30));
    await tester.tap(find.byKey(const ValueKey('programme-answer-confirm')));
    await pumpUi(tester);
    expect(model.programmeAnswer, isA<ProgrammeStaleAnswer>());
    expect(find.byKey(const ValueKey('programme-answer-stale')), findsOneWidget);
    final kept = model.scheduleEntries.single;
    expect('${kept.rule.hour}:${kept.rule.minute}', '7:0');
    expect(kept.durationMin, 30);

    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'delete_schedule',
      'stations': ['Deutschlandfunk'],
    });
    await ask(tester, 'Delete the Deutschlandfunk start');
    expect(find.text('Delete these scheduled starts?'), findsOneWidget);
    model.removeSchedule(kept.id);
    await tester.tap(find.byKey(const ValueKey('programme-answer-confirm')));
    await pumpUi(tester);
    expect(model.programmeAnswer, isA<ProgrammeStaleAnswer>());
    expect(model.scheduleEntries, isEmpty);
  });

  testWidgets('invalid replies: re-asked once, then the rule parser takes over', (tester) async {
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => 'Sure! I will start it.';
    final model = await pumpAskAi(tester);
    await ask(tester, 'Starte Deutschlandfunk morgen um 7');

    expect(ai.rawCalls, hasLength(2));
    expect(ai.rawCalls.last.prompt, contains('previous reply was rejected'));
    expect(find.byKey(const ValueKey('programme-rule-parser')), findsOneWidget);
    // the rule parser's start is a proposal too
    expect(model.scheduleEntries, isEmpty);
    await tester.tap(find.byKey(const ValueKey('programme-answer-confirm')));
    await pumpUi(tester);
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

  testWidgets('delete: several matches → pick or delete all, Confirm, Undo restores; list; modify', (tester) async {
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
    // a proposal listing both starts; nothing deleted before Confirm
    expect(model.programmeAnswer, isA<ProgrammeConfirmAnswer>());
    expect(find.text('Delete these scheduled starts?'), findsOneWidget);
    expect(find.byKey(const ValueKey('programme-confirm-line-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('programme-confirm-line-1')), findsOneWidget);
    expect(model.scheduleEntries, hasLength(2));
    await tester.tap(find.byKey(const ValueKey('programme-answer-confirm')));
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
    expect(model.programmeAnswer, isA<ProgrammeConfirmAnswer>());
    expect(model.scheduleEntries.map((e) => '${e.rule.hour}:${e.rule.minute}').toSet(), {'7:0', '9:0'});
    await tester.tap(find.byKey(const ValueKey('programme-answer-confirm')));
    await pumpUi(tester);
    expect(model.programmeAnswer, isA<ProgrammeModifiedAnswer>());
    expect(model.scheduleEntries.map((e) => '${e.rule.hour}:${e.rule.minute}').toSet(), {'8:30', '9:0'});
    await tester.tap(find.byKey(const ValueKey('programme-answer-undo')));
    await pumpUi(tester);
    expect(model.scheduleEntries.map((e) => '${e.rule.hour}:${e.rule.minute}').toSet(), {'7:0', '9:0'});
  });

  testWidgets('Undo after Confirm is compare-and-undo: a start changed since is never undone (stale)', (tester) async {
    final model = await pumpAskAi(tester);
    const staleText = 'Cannot undo: this scheduled start was changed in the meantime.';
    Future<void> undoIsStale() async {
      await tester.tap(find.byKey(const ValueKey('programme-answer-undo')));
      await pumpUi(tester);
      expect(model.programmeAnswer, isA<ProgrammeUndoStaleAnswer>());
      expect(find.byKey(const ValueKey('programme-answer-undo-stale')), findsOneWidget);
      expect(find.text(staleText), findsOneWidget);
      expect(find.byKey(const ValueKey('programme-answer-undo')), findsNothing);
    }

    void clear() {
      for (final e in [...model.scheduleEntries]) {
        model.removeSchedule(e.id);
      }
    }

    // 1. created, then edited elsewhere: Undo leaves the edit alone
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'schedule_start',
      'stations': ['Deutschlandfunk'],
      'day_from': '2026-12-03',
      'day_to': '2026-12-03',
      'time_from': '07:00',
      'repeat': 'once',
    });
    await ask(tester, 'Start Deutschlandfunk tomorrow at 7');
    await tester.tap(find.byKey(const ValueKey('programme-answer-confirm')));
    await pumpUi(tester);
    expect(model.programmeAnswer, isA<ProgrammeScheduledAnswer>());
    final created = model.scheduleEntries.single;
    model.updateSchedule(created.copyWith(durationMin: 45));
    var file = File(paths.schedulesFile).readAsStringSync();
    await undoIsStale();
    expect(File(paths.schedulesFile).readAsStringSync(), file);
    expect(model.scheduleEntries.single.durationMin, 45);

    // 2. changed, then edited elsewhere: Undo does not put the old start back
    clear();
    model.addSchedule(
      model.draftSchedule(station: dlf, rule: ScheduleRule.repeating(ScheduleRepeat.daily, 7, 0, zone: berlin)),
    );
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'modify_schedule',
      'stations': ['Deutschlandfunk'],
      'time_from': '08:30',
    });
    await ask(tester, 'Move the Deutschlandfunk start to 8:30');
    await tester.tap(find.byKey(const ValueKey('programme-answer-confirm')));
    await pumpUi(tester);
    expect(model.programmeAnswer, isA<ProgrammeModifiedAnswer>());
    model.updateSchedule(model.scheduleEntries.single.copyWith(label: 'manual edit'));
    file = File(paths.schedulesFile).readAsStringSync();
    await undoIsStale();
    expect(File(paths.schedulesFile).readAsStringSync(), file);
    final kept = model.scheduleEntries.single;
    expect(('${kept.rule.hour}:${kept.rule.minute}', kept.label), ('8:30', 'manual edit'));

    // 3. deleted, then a start with the same id stored again: never overwritten
    clear();
    model.addSchedule(
      model.draftSchedule(station: dlf, rule: ScheduleRule.repeating(ScheduleRepeat.daily, 7, 0, zone: berlin)),
    );
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'delete_schedule',
      'stations': ['Deutschlandfunk'],
    });
    await ask(tester, 'Delete the Deutschlandfunk start');
    await tester.tap(find.byKey(const ValueKey('programme-answer-confirm')));
    await pumpUi(tester);
    final deleted = model.programmeAnswer! as ProgrammeDeletedAnswer;
    expect(model.scheduleEntries, isEmpty);
    model.addSchedule(deleted.removed.single.$2.copyWith(label: 'recreated'));
    file = File(paths.schedulesFile).readAsStringSync();
    await undoIsStale();
    expect(File(paths.schedulesFile).readAsStringSync(), file);
    expect(model.scheduleEntries.single.label, 'recreated');
  });

  testWidgets('Undo of a programme hit scheduled from the card leaves a later edit alone', (tester) async {
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'search_programmes',
      'stations': ['Deutschlandfunk'],
      'day_from': '2026-12-02',
      'day_to': '2026-12-02',
      'time_from': '18:00',
      'time_to': '23:00',
    });
    final model = await pumpAskAi(tester);
    await ask(tester, 'Was läuft heute Abend im Deutschlandfunk?');
    await tester.ensureVisible(find.byKey(const ValueKey('programme-hit-schedule-0')));
    await tester.tap(find.byKey(const ValueKey('programme-hit-schedule-0')));
    await pumpUi(tester);
    final entry = model.scheduleEntries.single;
    model.updateSchedule(entry.copyWith(durationMin: 90));
    await tester.tap(find.text('Undo'));
    await pumpUi(tester);
    expect(model.scheduleEntries.single.durationMin, 90);
    expect(find.text('Cannot undo: this scheduled start was changed in the meantime.'), findsOneWidget);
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

  testWidgets('favorites go only to a helper the user approved: per helper, destination named, old consents re-asked, typed-only', (tester) async {
    final prompts = <String>[];
    ai.helpers = const [
      RadioAiHelper(id: 'claude', name: 'Claude Code', installed: true, ready: true),
      RadioAiHelper(id: 'ollama:llama3.2', name: 'Ollama · llama3.2', installed: true, ready: true),
      RadioAiHelper(id: 'llama:qwen3', name: 'llama-server · qwen3', installed: true, ready: true),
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
    // a consent an older version saved never counts again (re-asked)
    // Claude Code chosen (Automatic would take llama-server first)
    services.settings.setMany({'ai_helper': 'claude', 'ai_share_favorites': true, 'ai_share_favorites_helper': 'claude|cloud'});
    final model = await pumpAskAi(tester);
    model.toggleFavorite(dlf);
    model.renameFavorite(dlf.uuid, 'Mom Kitchen Radio');
    await pumpUi(tester);

    // the destination and the forwarding warning are named before anything is sent
    expect(find.text('Your question goes to Claude Code.'), findsOneWidget);
    expect(
      find.text('Claude Code may pass your question on to other services (for example a cloud model); Maprisma Radio cannot check this.'),
      findsOneWidget,
    );

    // 1. Claude Code without an approval: favorites are not sent, and a nickname never resolves
    //    a station (stations resolve through the public registry alone)
    await ask(tester, 'What is on Mom Kitchen Radio today?');
    expect(prompts, hasLength(1));
    expect(prompts.single, isNot(contains('1. Mom Kitchen Radio')));
    expect(ai.rawCalls.first.withFavorites, isFalse);
    expect(model.programmeAnswer, isA<ProgrammeNoStationAnswer>());
    expect(services.settings.read()['ai_share_favorites'], isNot(true));

    // 2. Any helper can be approved (no locality test): the approval names Claude Code and
    //    carries the forwarding warning; favorites then go to Claude Code only
    final favChk = find.byKey(const ValueKey('ask-ai-share-favorites'));
    await tester.ensureVisible(favChk);
    expect(tester.widget<Checkbox>(favChk).onChanged, isNotNull);
    await tester.tap(favChk);
    await pumpUi(tester);
    expect(find.byKey(const ValueKey('ask-ai-fav-confirm')), findsOneWidget);
    expect(find.text('Send saved favorites to Claude Code?'), findsOneWidget);
    expect(find.byKey(const ValueKey('ask-ai-fav-warning')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ask-ai-fav-accept')));
    await pumpUi(tester);
    expect(services.settings.read()['ai_share_favorites_helper'], 'claude|agent|approved');
    prompts.clear();
    ai.rawCalls.clear();
    await ask(tester, 'What is on today?');
    expect(prompts.first, contains('Mom Kitchen Radio'));
    expect(ai.rawCalls.every((c) => c.withFavorites && c.favoritesApprovedFor == 'claude' && c.helperId == 'claude'), isTrue);

    // 3. Another helper (Ollama) needs its own approval: switching revokes Claude's; an Ollama
    //    consent of <= 0.9.7 ("|local") never counts; its questions carry no favorites
    await tester.tap(find.byKey(const ValueKey('ask-ai-helper-selector')));
    await pumpUi(tester);
    expect(find.text('Ollama · llama3.2 · Local'), findsNothing);
    await tester.tap(find.text('Ollama · llama3.2').last);
    await pumpUi(tester);
    expect(services.settings.read()['ai_helper'], 'ollama:llama3.2');
    expect(services.settings.read()['ai_share_favorites'], isNot(true));
    expect(find.text('Your question goes to Ollama · llama3.2 at 127.0.0.1:11434.'), findsOneWidget);
    expect(
      find.text('Ollama may pass your question on to other services (for example a cloud model); Maprisma Radio cannot check this.'),
      findsOneWidget,
    );
    services.settings.setMany({'ai_share_favorites': true, 'ai_share_favorites_helper': 'ollama:llama3.2|local'});
    expect(effectiveAiShareFavorites(services.settings.read(), model.activeAiHelper(services.settings.read())), isFalse);
    prompts.clear();
    ai.rawCalls.clear();
    await ask(tester, 'What is on Mom Kitchen Radio today?');
    expect(ai.rawCalls, isNotEmpty);
    expect(ai.rawCalls.every((c) => !c.withFavorites && c.helperId == 'ollama:llama3.2'), isTrue);
    expect(prompts, everyElement(isNot(contains('1. Mom Kitchen Radio'))));
    expect(model.programmeAnswer, isA<ProgrammeNoStationAnswer>());
    services.settings.setMany({'ai_share_favorites': false, 'ai_share_favorites_helper': ''});
    await pumpUi(tester);

    // 4. llama-server: no "Local" label; 0.9.11: a model server never gets saved favorites —
    // the box is off and its tooltip says why, a stored approval (0.9.10) is ignored
    await tester.tap(find.byKey(const ValueKey('ask-ai-helper-selector')));
    await pumpUi(tester);
    expect(find.textContaining('· Local'), findsNothing);
    await tester.tap(find.text('llama-server · qwen3').last);
    await pumpUi(tester);
    expect(services.settings.read()['ai_helper'], 'llama:qwen3');
    await tester.ensureVisible(favChk);
    expect(tester.widget<Checkbox>(favChk).onChanged, isNull);
    expect(
      tester.widget<Tooltip>(find.byKey(const ValueKey('ask-ai-share-favorites-tip'))).message,
      'Saved favorites are never sent to a model server: what answers at its address cannot be identified.',
    );
    await tester.tap(favChk, warnIfMissed: false);
    await pumpUi(tester);
    expect(find.byKey(const ValueKey('ask-ai-fav-confirm')), findsNothing);
    services.settings.setMany({
      'ai_share_favorites': true,
      'ai_share_favorites_helper': 'llama:qwen3|127.0.0.1:8080|approved',
    });
    await pumpUi(tester);
    prompts.clear();
    ai.rawCalls.clear();
    await ask(tester, 'What is on today?');
    expect(prompts.first, isNot(contains('Mom Kitchen Radio')));
    expect(ai.rawCalls, isNotEmpty);
    expect(ai.rawCalls.every((c) => !c.withFavorites && c.helperId == 'llama:qwen3'), isTrue);
    expect(approvedFavoritesHelperId(services.settings.read()), isEmpty);
    // the stored server approval is cleared when the helper is (re)chosen and reconciled
    tester.state<RadioAppState>(find.byType(RadioApp)).setSetting('ai_helper', 'llama:qwen3');
    await pumpUi(tester);
    expect(services.settings.read()['ai_share_favorites'], isNot(true));
    expect(services.settings.read()['ai_share_favorites_helper'], '');

    // 5. "Only send what I typed" omits KNOWN STATIONS completely
    final typedChk = find.byKey(const ValueKey('ask-ai-typed-only'));
    await tester.ensureVisible(typedChk);
    await tester.tap(typedChk);
    await pumpUi(tester);
    expect(services.settings.read()['ai_typed_only'], isTrue);
    prompts.clear();
    await ask(tester, 'What is on Mom Kitchen Radio today?');
    expect(prompts.first, isNot(contains('KNOWN STATIONS:')));
    // favorites are not shared in this mode: the nickname resolves nothing
    expect(model.programmeAnswer, isA<ProgrammeNoStationAnswer>());
  });

  testWidgets('a programme ask carries favorites only for the helper they were approved for', (tester) async {
    ai.helpers = const [RadioAiHelper(id: 'pi', name: 'pi · gemma3-4b', installed: true, ready: true)];
    final model = await pumpAskAi(tester);
    model.toggleFavorite(dlf);
    model.renameFavorite(dlf.uuid, 'Mom Kitchen Radio');
    await pumpUi(tester);
    // no approval, or an approval for another helper: favorites take no part at all
    for (final approved in ['', 'llama:qwen3']) {
      ai.rawCalls.clear();
      final request = ProgrammeAsk(
        model,
        helper: ai.helpers.single,
        prompt: 'What is on DLF today?',
        language: 'en',
        current: () => true,
        includeFavorites: true,
        favoritesApprovedFor: approved,
      );
      expect(request.withFavorites, isFalse, reason: approved);
      await tester.runAsync(request.run);
      expect(ai.rawCalls.single.helperId, 'pi');
      expect(ai.rawCalls.single.withFavorites, isFalse);
      expect(ai.rawCalls.single.prompt, isNot(contains('Mom Kitchen Radio')));
    }
    // approved for pi itself (an agent): no locality test, the favorites go with it
    ai.rawCalls.clear();
    final approvedAsk = ProgrammeAsk(
      model,
      helper: ai.helpers.single,
      prompt: 'What is on DLF today?',
      language: 'en',
      current: () => true,
      includeFavorites: true,
      favoritesApprovedFor: 'pi',
    );
    expect(approvedAsk.withFavorites, isTrue);
    await tester.runAsync(approvedAsk.run);
    expect(ai.rawCalls.first.withFavorites, isTrue);
    expect(ai.rawCalls.first.favoritesApprovedFor, 'pi');
    expect(ai.rawCalls.first.prompt, contains('Mom Kitchen Radio'));
  });

  testWidgets('agent + more than 30 hits: a nickname (typed or substring) never names a station via favorites', (tester) async {
    // 60 ten-minute DLF programmes this afternoon, so Pass 2 would run (> 30 hits)
    final buf = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln('<epg xmlns="http://www.worlddab.org/schemas/spi/31"><schedule originator="DLR">')
      ..writeln('<scope startTime="2026-12-02T00:00:00+01:00" stopTime="2026-12-03T00:00:00+01:00">'
          '<serviceScope id="dab:de0.10bc.d210.0"/></scope>');
    for (var i = 0; i < 60; i++) {
      final m = 14 * 60 + 30 + i * 10;
      final hh = (m ~/ 60).toString().padLeft(2, '0');
      final mm = (m % 60).toString().padLeft(2, '0');
      buf.writeln('<programme id="crid://dradio.de/dlf/t$i" shortId="$i">'
          '<mediumName xml:lang="de"><![CDATA[Sendung $i]]></mediumName>'
          '<location><time time="2026-12-02T$hh:$mm:00+01:00" duration="PT10M"/></location></programme>');
    }
    buf.writeln('</schedule></epg>');
    http.routes['${dlfBase}20261202_PI.xml'] = ProgrammeHttpResponse(200, buf.toString());

    var named = 'Mom Kitchen Radio';
    // Claude Code chosen (Automatic would take llama-server first)
    services.settings.setMany({'ai_helper': 'claude'});
    ai.helpers = const [
      RadioAiHelper(id: 'claude', name: 'Claude Code', installed: true, ready: true),
      RadioAiHelper(id: 'ollama:llama3.2', name: 'Ollama · llama3.2', installed: true, ready: true),
      RadioAiHelper(id: 'llama:qwen3', name: 'llama-server · qwen3', installed: true, ready: true),
    ];
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => prompt.contains('<epg_data>')
        ? jsonEncode({'ids': ['p1'], 'reasons': <String, String>{}})
        : intentJson({
            'intent': 'search_programmes',
            'stations': [named],
            'day_from': '2026-12-02',
            'day_to': '2026-12-02',
          });
    final model = await pumpAskAi(tester);
    model.toggleFavorite(dlf);
    model.renameFavorite(dlf.uuid, 'Mom Kitchen Radio');
    await pumpUi(tester);

    // the agent path without an approval: neither the typed nickname nor a generic word inside it resolves DLF
    for (final (question, reply) in [
      ('What is on Mom Kitchen Radio today?', 'Mom Kitchen Radio'),
      ('What is on in the kitchen today?', 'kitchen'),
    ]) {
      named = reply;
      ai.rawCalls.clear();
      await ask(tester, question);
      expect(ai.rawCalls, hasLength(1), reason: 'no Pass 2 for "$reply"');
      expect(ai.rawCalls.single.helperId, 'claude');
      expect(model.programmeAnswer, isNot(isA<ProgrammeSearchAnswer>()), reason: reply);
    }
    final agentAsk = ProgrammeAsk(
      model,
      helper: ai.helpers.first,
      prompt: 'x',
      language: 'en',
      current: () => true,
    );
    expect(agentAsk.index.lookup('Mom Kitchen Radio'), isEmpty);
    expect(agentAsk.index.lookup('kitchen'), isEmpty);
    expect(agentAsk.known.any((k) => k.station != null || k.key.startsWith('fav:')), isFalse);

    // Ollama asked with favorites but no approval for it: the registry alone
    final ollamaAsk = ProgrammeAsk(
      model,
      helper: ai.helpers[1],
      prompt: 'x',
      language: 'en',
      current: () => true,
      includeFavorites: true,
    );
    expect(ollamaAsk.withFavorites, isFalse);
    expect(ollamaAsk.index.lookup('Mom Kitchen Radio'), isEmpty);
    expect(ollamaAsk.known.any((k) => k.station != null || k.key.startsWith('fav:')), isFalse);

    // llama-server with a stored approval (0.9.10): 0.9.11 never sends favorites to a model
    // server, so the nickname does not resolve and favorites take no part
    named = 'Mom Kitchen Radio';
    services.settings.setMany({
      'ai_helper': 'llama:qwen3',
      'ai_share_favorites': true,
      'ai_share_favorites_helper': 'llama:qwen3|127.0.0.1:8080|approved',
    });
    final localAsk = ProgrammeAsk(
      model,
      helper: ai.helpers.last,
      prompt: 'What is on Mom Kitchen Radio today?',
      language: 'en',
      current: () => true,
      includeFavorites: true,
      favoritesApprovedFor: approvedFavoritesHelperId(services.settings.read()),
    );
    expect(localAsk.withFavorites, isFalse);
    expect(localAsk.index.lookup('Mom Kitchen Radio'), isEmpty);
    expect(localAsk.known.any((k) => k.station != null || k.key.startsWith('fav:')), isFalse);
    ai.rawCalls.clear();
    await tester.runAsync(localAsk.run);
    expect(ai.rawCalls, isNotEmpty);
    expect(ai.rawCalls.every((c) => !c.withFavorites && c.helperId == 'llama:qwen3'), isTrue);
  });

  testWidgets('Pass-1 RadioAiError (503) or invalid reply fallback never runs Pass-2 ranking on >30 hits', (tester) async {
    final buf = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln('<epg xmlns="http://www.worlddab.org/schemas/spi/31"><schedule originator="DLR">')
      ..writeln('<scope startTime="2026-12-02T00:00:00+01:00" stopTime="2026-12-03T00:00:00+01:00">'
          '<serviceScope id="dab:de0.10bc.d210.0"/></scope>');
    for (var i = 0; i < 60; i++) {
      final m = 14 * 60 + 30 + i * 10;
      final hh = (m ~/ 60).toString().padLeft(2, '0');
      final mm = (m % 60).toString().padLeft(2, '0');
      buf.writeln('<programme id="crid://dradio.de/dlf/s$i" shortId="$i">'
          '<mediumName xml:lang="de"><![CDATA[Sendung $i]]></mediumName>'
          '<location><time time="2026-12-02T$hh:$mm:00+01:00" duration="PT10M"/></location></programme>');
    }
    buf.writeln('</schedule></epg>');
    http.routes['${dlfBase}20261202_PI.xml'] = ProgrammeHttpResponse(200, buf.toString());

    ai.helpers = const [
      RadioAiHelper(id: 'llama:qwen3', name: 'llama-server · qwen3', installed: true, ready: true),
    ];
    ai.onAskRaw = ({required helperId, required prompt, schema}) async =>
        throw RadioAiError('llama-server returned HTTP 503.');
    final model = await pumpAskAi(tester);
    await ask(tester, 'Was läuft heute im Deutschlandfunk?');

    // One Pass-1 try, fell back to rule parser; >30 hits must NOT trigger a Pass-2 resend
    expect(ai.rawCalls, hasLength(1));
    expect(model.programmeAnswer, isA<ProgrammeSearchAnswer>());
    final ans503 = model.programmeAnswer! as ProgrammeSearchAnswer;
    expect(ans503.ruleParser, isTrue);
    expect(ans503.result.totalMatches, greaterThan(30));
    expect(ans503.ranked, isEmpty);

    // Invalid replies twice -> rule parser fallback: also no Pass-2 ranking call
    ai.rawCalls.clear();
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => 'not json at all';
    await ask(tester, 'Was läuft heute im Deutschlandfunk?');
    expect(ai.rawCalls, hasLength(2));
    expect(model.programmeAnswer, isA<ProgrammeSearchAnswer>());
    final ansBad = model.programmeAnswer! as ProgrammeSearchAnswer;
    expect(ansBad.ruleParser, isTrue);
    expect(ansBad.result.totalMatches, greaterThan(30));
    expect(ansBad.ranked, isEmpty);
  });

  testWidgets('station pick chip makes no Pass-2 AI call on >30 hits, and AI setting changes clear pending programme answers', (tester) async {
    const rbbRadio3Pi =
        'https://derbb.radiodns.ard.de/radiodns/spi/3.1/id/derbb.radiodns.ard.de/ebu450derbb/20261202_PI.xml';
    final buf = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln('<epg xmlns="http://www.worlddab.org/schemas/spi/31"><schedule originator="rbb">')
      ..writeln('<scope startTime="2026-12-02T00:00:00+01:00" stopTime="2026-12-03T00:00:00+01:00">'
          '<serviceScope id="id:derbb.radiodns.ard.de/ebu450derbb"/></scope>');
    for (var i = 0; i < 60; i++) {
      final m = 14 * 60 + 30 + i * 10;
      final hh = (m ~/ 60).toString().padLeft(2, '0');
      final mm = (m % 60).toString().padLeft(2, '0');
      buf.writeln('<programme id="crid://rbb/r3/s$i" shortId="$i">'
          '<mediumName xml:lang="de"><![CDATA[Konzert $i]]></mediumName>'
          '<location><time time="2026-12-02T$hh:$mm:00+01:00" duration="PT10M"/></location></programme>');
    }
    buf.writeln('</schedule></epg>');
    http.routes[rbbRadio3Pi] = ProgrammeHttpResponse(200, buf.toString());

    ai.helpers = const [
      RadioAiHelper(id: 'claude', name: 'Claude Code', installed: true, ready: true),
      RadioAiHelper(id: 'ollama:llama3.2', name: 'Ollama · llama3.2', installed: true, ready: true),
    ];
    services.settings.setMany({
      'ai_helper': 'claude',
      'ai_share_favorites': true,
      'ai_share_favorites_helper': 'claude|agent|approved',
    });
    ai.onAskRaw = ({required helperId, required prompt, schema}) async => intentJson({
      'intent': 'search_programmes',
      'stations': ['Radio 3'],
      'day_from': '2026-12-02',
      'day_to': '2026-12-02',
    });
    final model = await pumpAskAi(tester);

    // 1. Ambiguous station -> pick chip with >30 hits must NOT run Pass-2 AI ranking
    await ask(tester, "What's on Radio 3 today?");
    expect(model.programmeAnswer, isA<ProgrammeChooseStationAnswer>());
    final pickAnswer = model.programmeAnswer! as ProgrammeChooseStationAnswer;
    final rbbIndex = pickAnswer.candidates.indexWhere((c) => c.key == 'rbb_radio3');
    expect(rbbIndex, isNonNegative);
    await tester.tap(find.byKey(ValueKey('programme-pick-station-$rbbIndex')));
    await settle(tester);
    expect(ai.rawCalls, hasLength(1));
    expect(model.programmeAnswer, isA<ProgrammeSearchAnswer>());
    final pickedResult = model.programmeAnswer! as ProgrammeSearchAnswer;
    expect(pickedResult.result.totalMatches, greaterThan(30));
    expect(pickedResult.ranked, isEmpty);

    // 2. Revoking "Include saved favorites" clears pending _programmeAsk / _programmeAnswer
    ai.rawCalls.clear();
    await ask(tester, "What's on Radio 3 today?");
    expect(model.programmeAnswer, isA<ProgrammeChooseStationAnswer>());
    expect(model.programmeAsk, isNotNull);
    final favChk = find.byKey(const ValueKey('ask-ai-share-favorites'));
    await tester.ensureVisible(favChk);
    await tester.tap(favChk);
    await pumpUi(tester);
    expect(model.programmeAnswer, isNull);
    expect(model.programmeAsk, isNull);
    expect(find.byKey(const ValueKey('programme-pick-station-0')), findsNothing);

    // 3. Switching AI helper clears pending _programmeAsk / _programmeAnswer
    await ask(tester, "What's on Radio 3 today?");
    expect(model.programmeAnswer, isA<ProgrammeChooseStationAnswer>());
    expect(model.programmeAsk, isNotNull);
    await tester.ensureVisible(find.byKey(const ValueKey('ask-ai-helper-selector')));
    await tester.tap(find.byKey(const ValueKey('ask-ai-helper-selector')));
    await pumpUi(tester);
    await tester.tap(find.text('Ollama · llama3.2').last);
    await pumpUi(tester);
    expect(services.settings.read()['ai_helper'], 'ollama:llama3.2');
    expect(model.programmeAnswer, isNull);
    expect(model.programmeAsk, isNull);

    // 4. Enabling "Only send what I typed" clears pending _programmeAsk / _programmeAnswer
    await ask(tester, "What's on Radio 3 today?");
    expect(model.programmeAnswer, isA<ProgrammeChooseStationAnswer>());
    expect(model.programmeAsk, isNotNull);
    final typedChk = find.byKey(const ValueKey('ask-ai-typed-only'));
    await tester.ensureVisible(typedChk);
    await tester.tap(typedChk);
    await pumpUi(tester);
    expect(services.settings.read()['ai_typed_only'], isTrue);
    expect(model.programmeAnswer, isNull);
    expect(model.programmeAsk, isNull);
  });
}
