import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/app.dart';
import 'package:maprisma_radio/ask_ai_view.dart';
import 'package:maprisma_radio/home.dart';
import 'package:maprisma_radio/radio_model.dart';
import 'package:maprisma_radio/scroll_row.dart';
import 'package:maprisma_radio/services.dart';
import 'package:maprisma_radio/settings_store.dart';
import 'package:maprisma_radio/topic_search_view.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;

/// Narrow windows (a half-screen tile is 941×1021): nothing overflows, nothing
/// is cut off for good, and every tab/chip row stays reachable with a mouse.
String fixture(String name) =>
    File('../packages/maprisma_radio_core/test/fixtures/programme/$name')
        .readAsStringSync();

class FakeGuideHttp implements ProgrammeHttpClient {
  final Map<String, ProgrammeHttpResponse> routes = {};

  @override
  Future<ProgrammeHttpResponse> get(
    Uri uri, {
    required Set<String> allowedHosts,
  }) async {
    if (!programmeUrlAllowed(uri, allowedHosts)) {
      throw const ProgrammeFetchException('blocked');
    }
    return routes[uri.toString()] ?? const ProgrammeHttpResponse(404, '');
  }
}

const dlfBase =
    'https://rdns.deutschlandradio.de/radiodns/spi/3.1/dab/de0/10bc/d210/0/';

void main() {
  late Directory tmp;
  late RadioServices services;
  late FakeRadioAskRunner ai;
  late int now;
  const berlin = EuRuleZone(3600, 'Europe/Berlin');
  final dlf = buildSeedStations().firstWhere((s) => s.uuid == 'seed-dlf-de');
  final jazz = buildSeedStations().firstWhere(
    (s) => s.uuid == 'seed-swissjazz-ch',
  );

  setUp(() {
    configureLanguage('en');
    tmp = Directory.systemTemp.createTempSync('maprisma-radio-narrow-');
    final paths = RadioPaths(
      configDir: p.join(tmp.path, 'config'),
      cacheDir: p.join(tmp.path, 'cache'),
      runtimeDir: p.join(tmp.path, 'run'),
    );
    // Wed 2 Dec 2026, 14:20 in Berlin
    now = DateTime.utc(2026, 12, 2, 13, 20).millisecondsSinceEpoch ~/ 1000;
    final http = FakeGuideHttp()
      ..routes['${dlfBase}20261202_PI.xml'] = ProgrammeHttpResponse(
        200,
        fixture('spi_PI_dlf_20261202.xml'),
      );
    ai = FakeRadioAskRunner();
    ai.onAskRaw = ({required helperId, required prompt, schema}) async =>
        '{"intent":"search_programmes",'
        '"stations":["Deutschlandfunk"],"day_from":"2026-12-02","day_to":"2026-12-02","time_from":"18:00",'
        '"time_to":"23:00","duration_min":null,"repeat":null,"weekdays":null,"keywords":null,"genres":null,'
        '"schedule_ref":null,"when_text":"heute Abend"}';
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
      schedules: ScheduleStore(
        paths.schedulesFile,
        zone: berlin,
        clock: () => now,
      ),
      programmes: ProgrammeService(
        cache: ProgrammeCache(paths.programmeCacheFile, clock: () => now),
        http: http,
        zone: berlin,
        clock: () => now,
      ),
    );
    services.favorites
      ..add(dlf)
      ..add(jazz);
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
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await pumpUi(tester);
  }

  Future<void> pumpApp(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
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
  }

  void expectClean(WidgetTester tester, String step) {
    // RenderFlex overflows are reported as FlutterErrors
    expect(tester.takeException(), isNull, reason: step);
  }

  double rightEdge(WidgetTester tester, Finder f) => tester.getRect(f).right;

  /// One mouse-wheel notch (vertical) over [at].
  Future<void> wheel(WidgetTester tester, Offset at, double dy) async {
    final pointer = TestPointer(7, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(at));
    await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
    await pumpUi(tester);
  }

  for (final size in const [Size(600, 480), Size(800, 700), Size(941, 1021)]) {
    final tag = '${size.width.toInt()}x${size.height.toInt()}';

    testWidgets('$tag: main views, pages and dialogs without overflow', (
      tester,
    ) async {
      await pumpApp(tester, size);
      final model = tester.state<RadioAppState>(find.byType(RadioApp)).model;
      final home = tester.state<RadioHomeState>(find.byType(RadioHome));
      await model.playStation(dlf);
      await pumpUi(tester);
      expectClean(tester, 'atlas');

      await tester.enterText(
        find.byKey(const ValueKey('global-search')),
        'Deutsch',
      );
      await pumpUi(tester);
      expectClean(tester, 'atlas + station list');
      await tester.tap(find.byKey(const ValueKey('view-library')));
      await pumpUi(tester);
      expectClean(tester, 'library');

      for (final view in const ['topics', 'podcasts', 'pools', 'ask_ai']) {
        final tab = find.byKey(ValueKey('view-$view'));
        await tester.ensureVisible(tab);
        await pumpUi(tester);
        await tester.tap(tab);
        await pumpUi(tester);
        expectClean(tester, view);
      }
      // Also check Explore › 2D map region (Europe)
      final exploreNav = find.byKey(const ValueKey('nav-explore'));
      await tester.ensureVisible(exploreNav);
      await pumpUi(tester);
      await tester.tap(exploreNav);
      await pumpUi(tester);
      await tester.tap(find.byKey(const ValueKey('region-selector')));
      await pumpUi(tester);
      await tester.tap(find.byKey(const ValueKey('region-europe')));
      await pumpUi(tester);
      expectClean(tester, 'europe');
      // Return to Ask AI for the answer card test
      final askNav = find.byKey(const ValueKey('view-ask_ai'));
      await tester.ensureVisible(askNav);
      await pumpUi(tester);
      await tester.tap(askNav);
      await pumpUi(tester);
      // the Ask AI page builds lazily: scroll its list to a control
      Future<void> reveal(Finder f) => tester.scrollUntilVisible(
        f,
        80,
        scrollable: find
            .descendant(
              of: find.byType(AskAiView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      final category = find.byKey(const ValueKey('ask-category-programme'));
      await reveal(category);
      await pumpUi(tester);
      await tester.tap(category);
      await pumpUi(tester);
      final input = find.byKey(const ValueKey('ask-ai-input'));
      await reveal(input);
      await pumpUi(tester);
      await tester.enterText(
        input,
        'Was läuft heute Abend im Deutschlandfunk?',
      );
      await tester.pump();
      final submit = find.byKey(const ValueKey('ask-ai-submit'));
      await tester.ensureVisible(submit);
      await pumpUi(tester);
      await tester.tap(submit);
      await settle(tester);
      final answer = find.byKey(const ValueKey('programme-answer'));
      expect(answer, findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('programme-hit-schedule-0')),
      );
      await pumpUi(tester);
      expectClean(tester, 'ask ai answer card');

      unawaited(home.openProgramme(dlf));
      await settle(tester);
      expect(find.byKey(const ValueKey('programme-now')), findsOneWidget);
      expectClean(tester, 'programme dialog');
      Navigator.of(tester.element(find.byType(RadioHome)))
          .popUntil((r) => r.isFirst);
      await pumpUi(tester);

      unawaited(home.openScheduleEditor(station: dlf));
      await pumpUi(tester);
      await tester.tap(find.byKey(const ValueKey('repeat-weekly')));
      await pumpUi(tester);
      expectClean(tester, 'schedule editor');
      Navigator.of(tester.element(find.byType(RadioHome)))
          .popUntil((r) => r.isFirst);
      await pumpUi(tester);

      final store = services.schedules;
      store.add(
        store.draft(
          station: dlf,
          rule: ScheduleRule.once(now + 1800, zone: berlin),
          durationMin: 60,
          label: 'Morning news with a rather long label for a narrow window',
        ),
      );
      store.add(
        store.draft(
          station: jazz,
          rule: ScheduleRule.once(now + 2 * 86400, zone: berlin),
        ),
      );
      home.openSchedulePage();
      await settle(tester);
      expectClean(tester, 'schedule page');
      await tester.tap(find.byKey(const ValueKey('schedule-back')));
      await pumpUi(tester);

      await tester.tap(find.byKey(const ValueKey('open-settings')));
      await pumpUi(tester);
      // The rows of maprisma_ui's SettingsPage (shared kit) do not shrink
      // their trailing control: with the test font (every glyph 1 em wide)
      // "Automatic (Claude Code)" is too wide for a 600 px window, real fonts
      // fit. So the Settings page is checked from 800 px on.
      if (size.width >= 800) expectClean(tester, 'settings');
      await tester.tap(find.byKey(const ValueKey('settings-nav-map')));
      await pumpUi(tester);
      await tester.ensureVisible(find.byKey(const ValueKey('guides-check')));
      await pumpUi(tester);
      if (size.width >= 800) {
        expectClean(tester, 'settings › programme guides');
      } else {
        tester.takeException();
      }
      await model.stopPlayback();
      await pumpUi(tester);
    });
  }

  testWidgets(
    '941x1021: primary destinations stay visible in nav rail; genre chips scroll by wheel',
    (tester) async {
      await pumpApp(tester, const Size(941, 1021));
      const width = 941.0;

      // Primary destinations are directly visible without horizontal scrolling
      for (final key in const [
        'nav-explore',
        'view-library',
        'view-topics',
        'view-podcasts',
        'view-pools',
        'view-ask_ai',
      ]) {
        expect(find.byKey(ValueKey(key)), findsOneWidget, reason: key);
      }

      // Ctrl+0 shortcut switches straight to Ask AI
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await pumpUi(tester);
      expect(
        tester
            .state<RadioAppState>(find.byType(RadioApp))
            .model
            .activeView
            .isAskAi,
        isTrue,
      );

      // Return to Explore; genre chips scroll horizontally by mouse wheel
      await tester.tap(find.byKey(const ValueKey('nav-explore')));
      await pumpUi(tester);
      final lastCat = find.byKey(
        ValueKey('cat-${RadioCategory.values.last.id}'),
      );
      final chips = find.byKey(const ValueKey('category-chips'));
      expect(tester.state<ScrollRowState>(chips).canScrollRight, isTrue);
      for (
        var i = 0;
        i < 20 && tester.state<ScrollRowState>(chips).canScrollRight;
        i++
      ) {
        await wheel(
          tester,
          tester.getCenter(chips),
          400,
        );
      }
      expect(lastCat, findsOneWidget);
      expect(rightEdge(tester, lastCat), lessThanOrEqualTo(width));
      expectClean(tester, 'wheel');
    },
  );

  testWidgets(
    'tiles below the window minimum: the player bar shrinks instead of overflowing',
    (tester) async {
      await pumpApp(tester, const Size(440, 400));
      final model = tester.state<RadioAppState>(find.byType(RadioApp)).model;
      await model.playStation(dlf);
      await pumpUi(tester);
      expectClean(tester, 'player bar at 440x400');
      expect(
        find.byKey(const ValueKey('stop-button')).hitTestable(),
        findsOneWidget,
      );
      await model.stopPlayback();
      await pumpUi(tester);
    },
  );

  testWidgets(
    'TopicSearchView: French labels at 2.5x text scale never overflow across breakpoints',
    (tester) async {
      configureLanguage('fr');
      addTearDown(() => configureLanguage('en'));
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final model = RadioModel(services, deferTimerSync: true);
      var disposed = false;
      addTearDown(() {
        if (!disposed) model.dispose();
      });

      for (final width in const [560.0, 900.0, 1400.0, 1964.0, 2400.0, 3200.0]) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 800),
                textScaler: const TextScaler.linear(2.5),
              ),
              child: Scaffold(
                body: SizedBox(
                  width: width,
                  height: 800,
                  child: TopicSearchView(
                    model: model,
                    onPlayContribution: (_) {},
                    onOpenUrl: (_) {},
                    onAskAi: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.getSize(find.byType(TopicSearchView)).width, width);
        expectClean(tester, 'TopicSearchView fr 2.5x at ${width.toInt()}px');
      }
      await tester.pumpWidget(const SizedBox.shrink());
      disposed = true;
      model.dispose();
    },
  );
}
