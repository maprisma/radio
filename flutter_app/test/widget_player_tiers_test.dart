import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/process.dart' show RunOutput;
import 'package:maprisma_core_kit/testing.dart' show FakeProcessRunner;
import 'package:maprisma_radio/app.dart';
import 'package:maprisma_radio/services.dart';
import 'package:maprisma_radio/settings_store.dart';
import 'package:maprisma_radio/widget_background.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/testing.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late FakeRadioPlayer player;
  late RadioServices services;
  final dlf = buildSeedStations().firstWhere((s) => s.uuid == 'seed-dlf-de');
  final jazz = buildSeedStations().firstWhere(
    (s) => s.uuid == 'seed-swissjazz-ch',
  );

  setUp(() {
    configureLanguage('en');
    tmp = Directory.systemTemp.createTempSync('maprisma-radio-widget-tiers-');
    final paths = RadioPaths(
      configDir: p.join(tmp.path, 'config'),
      cacheDir: p.join(tmp.path, 'cache'),
      runtimeDir: p.join(tmp.path, 'run'),
    );
    player = FakeRadioPlayer();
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
    );
    services.favorites
      ..add(dlf)
      ..add(jazz);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Map<String, String> privateDesktop(String desktop, {String? kwinrc}) {
    final home = '${tmp.path}/desktop-$desktop';
    final env = {
      'HOME': home,
      'XDG_CONFIG_HOME': '$home/.config',
      'XDG_DATA_HOME': '$home/.local/share',
      'XDG_STATE_HOME': '$home/.local/state',
      'XDG_CURRENT_DESKTOP': desktop,
      'FLUTTER_TEST': 'true',
    };
    Directory(env['XDG_CONFIG_HOME']!).createSync(recursive: true);
    Directory(env['XDG_DATA_HOME']!).createSync(recursive: true);
    if (kwinrc != null) {
      File('${env['XDG_CONFIG_HOME']}/kwinrc').writeAsStringSync(kwinrc);
    }
    return env;
  }

  Future<RadioAppState> openApp(
    WidgetTester tester,
    FakeWindowChannel window, {
    Size size = const Size(400, 560),
    List<String> words = const ['--widget'],
    Map<String, String>? environment,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      RadioApp(
        services: services,
        relook: null,
        words: words,
        window: window,
        windowEnvironment: environment ?? privateDesktop('COSMIC'),
        windowProcessRunner: FakeProcessRunner(
          fallback: const RunOutput(exitCode: 0, stdout: '', stderr: ''),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    return tester.state<RadioAppState>(find.byType(RadioApp));
  }

  testWidgets('adaptive 3-tier WidgetPlayerView: Strip (320x120), Card (380x320), Drawer (400x560)', (tester) async {
    final window = FakeWindowChannel();
    await openApp(tester, window, size: const Size(320, 120));

    // Tier 1: Horizontal Strip
    expect(find.byKey(const ValueKey('widget-tier-strip')), findsOneWidget);
    expect(find.byKey(const ValueKey('widget-tier-card')), findsNothing);
    expect(find.byKey(const ValueKey('widget-tier-drawer')), findsNothing);
    expect(find.byKey(const ValueKey('widget-play-pause')), findsOneWidget);
    expect(find.byKey(const ValueKey('widget-pin-topmost')), findsOneWidget);
    expect(find.byKey(const ValueKey('widget-open-full-app')), findsOneWidget);
    final playSize = tester.getSize(find.byKey(const ValueKey('widget-play-pause')));
    final pinSize = tester.getSize(find.byKey(const ValueKey('widget-pin-topmost')));
    expect(playSize.width, greaterThanOrEqualTo(28));
    expect(playSize.height, greaterThanOrEqualTo(28));
    expect(pinSize.width, greaterThanOrEqualTo(28));
    expect(pinSize.height, greaterThanOrEqualTo(28));
    expect(tester.takeException(), isNull);

    // Tier 2: Compact Card
    tester.view.physicalSize = const Size(380, 320);
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byKey(const ValueKey('widget-tier-card')), findsOneWidget);
    expect(find.byKey(const ValueKey('widget-quick-presets')), findsOneWidget);
    expect(find.byKey(const ValueKey('widget-tier-strip')), findsNothing);
    expect(find.byKey(const ValueKey('widget-tier-drawer')), findsNothing);
    expect(tester.takeException(), isNull);

    // Resizing Card slightly taller stays in Card instead of jumping to Drawer
    tester.view.physicalSize = const Size(380, 480);
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byKey(const ValueKey('widget-tier-card')), findsOneWidget);
    expect(find.byKey(const ValueKey('widget-tier-drawer')), findsNothing);
    expect(tester.takeException(), isNull);

    // Tier 3: Full Widget Drawer
    tester.view.physicalSize = const Size(400, 560);
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byKey(const ValueKey('widget-tier-drawer')), findsOneWidget);
    expect(find.byKey(const ValueKey('widget-search')), findsOneWidget);
    expect(find.byKey(const ValueKey('widget-tier-strip')), findsNothing);
    expect(find.byKey(const ValueKey('widget-tier-card')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('widget_animations off vs on gates AnimatedSize and hero glow', (tester) async {
    services.settings.set('widget_animations', false);
    final window = FakeWindowChannel();
    final state = await openApp(tester, window, size: const Size(400, 560));

    await state.model.playStation(dlf);
    await tester.pump(const Duration(milliseconds: 60));

    // When widget_animations is false, _maybeAnimatedSize omits AnimatedSize and hero has no glow shadow.
    expect(find.byType(AnimatedSize), findsNothing);
    final card = tester.widget<AnimatedContainer>(
      find.byKey(const ValueKey('widget-now-playing-card')),
    );
    final dec = card.decoration! as BoxDecoration;
    expect(dec.boxShadow, isEmpty);
    expect(card.duration, Duration.zero);

    // Enable widget_animations: hero card gets active glow shadow and non-zero duration.
    state.setSetting('widget_animations', true);
    await tester.pump(const Duration(milliseconds: 60));
    final cardOn = tester.widget<AnimatedContainer>(
      find.byKey(const ValueKey('widget-now-playing-card')),
    );
    final decOn = cardOn.decoration! as BoxDecoration;
    expect(decOn.boxShadow, isNotEmpty);
    expect(cardOn.duration, isNot(Duration.zero));
  });

  testWidgets('separate widget_size vs window_size persistence and KDE tiling exemption', (tester) async {
    services.settings.set('window_size', [1100, 740]);
    services.settings.set('widget_size', [380, 320]);
    final window = FakeWindowChannel(
      geometryAnswer: {'width': 320, 'height': 120, 'free': true},
    );
    // Even with KDE Maprisma Tiling enabled, widget_size must still be saved.
    final state = await openApp(
      tester,
      window,
      size: const Size(400, 560),
      words: const ['--widget'],
      environment: privateDesktop(
        'KDE',
        kwinrc: '[Plugins]\nmaprisma-tilingEnabled=true\n',
      ),
    );

    expect(window.argumentsOf('min_size'), [
      [300, 110],
    ]);
    expect(window.argumentsOf('float'), [true]);
    expect(window.argumentsOf('size'), [
      [380, 320],
    ]);
    expect(services.settings.read()['window_size'], [1100, 740]);

    // Resize while in widget mode -> saved into widget_size, window_size untouched.
    tester.view.physicalSize = const Size(320, 120);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(services.settings.read()['widget_size'], [320, 120]);
    expect(services.settings.read()['window_size'], [1100, 740]);

    // Toggle Always-on-Top -> sends topmost(true).
    state.setSetting('widget_always_on_top', true);
    await tester.pump();
    expect(window.argumentsOf('topmost'), [true]);

    // Switch Widget -> Full: topmost(false), min_size [600, 540], float(false), restores window_size [1100, 740].
    window.clear();
    await tester.tap(find.byKey(const ValueKey('widget-open-full-app')));
    tester.view.physicalSize = const Size(1100, 740);
    await tester.pump(const Duration(milliseconds: 80));
    expect(window.argumentsOf('topmost'), [false]);
    expect(window.argumentsOf('min_size'), [
      [600, 540],
    ]);
    expect(window.argumentsOf('float'), [false]);
    expect(window.argumentsOf('size'), [
      [1100, 740],
    ]);
    expect(services.settings.read()['widget_size'], [320, 120]);
  });

  testWidgets('widget_background styles render across all 3 tiers and stop AnimationController when widget_animations is false', (tester) async {
    final window = FakeWindowChannel();
    final state = await openApp(tester, window, size: const Size(400, 560));

    for (final style in widgetBackgroundStyles) {
      state.setSetting('widget_background', style);
      for (final size in const [
        Size(320, 120),
        Size(380, 320),
        Size(400, 560),
      ]) {
        tester.view.physicalSize = size;
        await tester.pump(const Duration(milliseconds: 50));
        if (style == 'none') {
          expect(find.byKey(const ValueKey('widget-background-none')), findsNothing);
        } else {
          expect(find.byKey(ValueKey('widget-background-$style')), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      }
    }

    // Verify AnimationController runs when widget_animations is true, and stops when false.
    state.setSetting('widget_background', 'aurora');
    state.setSetting('widget_animations', true);
    await tester.pump(const Duration(milliseconds: 50));
    final bgFinder = find.byType(WidgetAnimatedBackground);
    expect(bgFinder, findsOneWidget);
    final animBuilderOn = tester.widget<AnimatedBuilder>(
      find.descendant(of: bgFinder, matching: find.byType(AnimatedBuilder)),
    );
    final ctrlOn = animBuilderOn.listenable as AnimationController;
    expect(ctrlOn.isAnimating, isTrue);

    state.setSetting('widget_animations', false);
    await tester.pump(const Duration(milliseconds: 50));
    final animBuilderOff = tester.widget<AnimatedBuilder>(
      find.descendant(of: bgFinder, matching: find.byType(AnimatedBuilder)),
    );
    final ctrlOff = animBuilderOff.listenable as AnimationController;
    expect(ctrlOff.isAnimating, isFalse);
  });

  testWidgets('Drawer renders cleanly when both schedules and streaming favorites exist', (tester) async {
    services.streamingFavorites.add(
      const StreamingItem(
        id: 'spotify:playlist:mix1',
        provider: StreamingProvider.spotify,
        kind: StreamingItemKind.playlist,
        title: 'Focus Mix',
        subtitle: 'Spotify',
        uri: 'spotify:playlist:mix1',
      ),
    );
    final added = services.schedules.add(
      ScheduleEntry(
        id: newScheduleId(),
        station: dlf,
        rule: ScheduleRule.repeating(ScheduleRepeat.daily, 8, 0),
        enabled: true,
      ),
    );
    expect(added.id, isNotEmpty);
    final window = FakeWindowChannel();
    await openApp(tester, window, size: const Size(400, 620));
    expect(find.byKey(const ValueKey('widget-tier-drawer')), findsOneWidget);
    expect(find.byKey(const ValueKey('widget-schedule-strip')), findsOneWidget);
    expect(find.byKey(const ValueKey('widget-filter-music')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
