import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/process.dart' show RunOutput;
import 'package:maprisma_core_kit/testing.dart' show FakeProcessRunner;
import 'package:maprisma_radio/app.dart';
import 'package:maprisma_radio/home.dart';
import 'package:maprisma_radio/services.dart';
import 'package:maprisma_radio/settings_store.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/testing.dart';
import 'package:path/path.dart' as p;

const tilingOn = '[Plugins]\nmaprisma-tilingEnabled=true\n';
const tilingOff = '[Plugins]\nmaprisma-tilingEnabled=false\n';

/// `hyprctl -j clients` / `-j monitors` for this process's window at (300, 200), [floating] or tiled.
FakeProcessRunner fakeHyprctl({bool floating = true}) {
  final clients =
      '[{"pid": $pid, "floating": $floating, "fullscreen": 0, "at": [300, 200], "size": [1200, 760]}]';
  const monitors =
      '[{"x": 0, "y": 0, "width": 2560, "height": 1440, "scale": 1.0}]';
  return FakeProcessRunner(
    fallback: const RunOutput(exitCode: 0, stdout: '', stderr: ''),
  )
    ..on(
      ['hyprctl', '-j', 'clients'],
      RunOutput(exitCode: 0, stdout: clients, stderr: ''),
    )
    ..on(
      ['hyprctl', '-j', 'monitors'],
      const RunOutput(exitCode: 0, stdout: monitors, stderr: ''),
    );
}

/// A private desktop environment under [dir] (never the real config): [desktop] as
/// XDG_CURRENT_DESKTOP, its own XDG folders, optionally a kwinrc; FLUTTER_TEST unless [live]
/// (then a Hyprland place keeper is active).
Map<String, String> privateDesktop(
  Directory dir,
  String desktop, {
  String? kwinrc,
  bool live = false,
}) {
  final home = '${dir.path}/desktop-$desktop';
  final env = {
    'HOME': home,
    'XDG_CONFIG_HOME': '$home/.config',
    'XDG_DATA_HOME': '$home/.local/share',
    'XDG_STATE_HOME': '$home/.local/state',
    'XDG_CURRENT_DESKTOP': desktop,
    if (!live) 'FLUTTER_TEST': 'true',
  };
  Directory(env['XDG_CONFIG_HOME']!).createSync(recursive: true);
  Directory(env['XDG_DATA_HOME']!).createSync(recursive: true);
  if (kwinrc != null) {
    File('${env['XDG_CONFIG_HOME']}/kwinrc').writeAsStringSync(kwinrc);
  }
  return env;
}

/// Resizes the view (didChangeMetrics → the size controller samples geometry at once).
Future<void> resizeView(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  await tester.pump();
}

Map<String, Object?> lastTitlebar(FakeWindowChannel window) =>
    Map<String, Object?>.from(window.argumentsOf('titlebar').last! as Map);

/// The window's wiring to the runner over the kit's AppWindowEvents and window controllers
/// (kit 0.6.0), with an in-memory channel and a private desktop (never the real config).
void main() {
  late Directory tmp;
  late FakeRadioPlayer player;
  late RadioServices services;
  Map<String, dynamic> look = const {};

  setUp(() {
    configureLanguage('en');
    tmp = Directory.systemTemp.createTempSync('maprisma-radio-window-');
    final paths = RadioPaths(
      configDir: p.join(tmp.path, 'config'),
      cacheDir: p.join(tmp.path, 'cache'),
      runtimeDir: p.join(tmp.path, 'run'),
    );
    player = FakeRadioPlayer();
    look = const {};
    services = RadioServices(
      paths: paths,
      settings: SettingsStore(paths.settingsFile),
      favorites: FavoritesStore(paths.favoritesFile),
      lastStation: LastStationStore(paths.lastStationFile),
      playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
      client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
      player: player,
      readLook: () async => look,
      autoLoadCatalog: false,
    );
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<RadioAppState> open(
    WidgetTester tester,
    FakeWindowChannel window, {
    List<String> words = const [],
    String? screenshots,
    Map<String, String>? environment,
    FakeProcessRunner? runner,
  }) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // never the real desktop: a private COSMIC home (no Maprisma Tiling, no Hyprland) and no hyprctl
    await tester.pumpWidget(
      RadioApp(
        services: services,
        relook: null,
        screenshots: screenshots,
        words: words,
        window: window,
        windowEnvironment: environment ?? privateDesktop(tmp, 'COSMIC'),
        windowProcessRunner: runner ?? FakeProcessRunner(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));
    return tester.state<RadioAppState>(find.byType(RadioApp));
  }

  testWidgets('start: the close button is guarded and the title bar gets the header colours', (tester) async {
    final window = FakeWindowChannel();
    await open(tester, window);
    expect(window.hasHandler, isTrue);
    expect(window.argumentsOf('guard'), [true]);
    final s = Theme.of(tester.element(find.byType(RadioHome))).colorScheme;
    String hex(Color c) =>
        '#${(c.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0')}';
    expect(lastTitlebar(window), {
      'dark': Theme.of(tester.element(find.byType(RadioHome))).brightness ==
          Brightness.dark,
      'background': hex(s.surface),
      'foreground': hex(s.onSurface),
      'border': hex(s.outlineVariant),
    });
  });

  testWidgets('a new appearance and a new desktop look send the title bar again', (tester) async {
    final window = FakeWindowChannel();
    final state = await open(tester, window);
    window.clear();
    state.setSetting('appearance', 'light');
    await tester.pump();
    expect(window.argumentsOf('titlebar'), hasLength(1));
    expect(lastTitlebar(window)['dark'], isFalse);
    window.clear();
    look = const {
      'colors': {
        'background': '#231a13',
        'foreground': '#e8d5b7',
        'accent': '#e78a4e',
      },
    };
    tester.binding.handlePlatformBrightnessChanged();
    await tester.pump();
    await tester.pump();
    // On Windows, didChangePlatformBrightness also refreshes the titlebar immediately
    // while look colors are still empty, followed by the LookRefresher update.
    expect(window.argumentsOf('titlebar'), hasLength(Platform.isWindows ? 2 : 1));
    expect(state.look, look);
  });

  testWidgets('control (through onOther): the tray\'s silent play and stop; the answer is null', (tester) async {
    final window = FakeWindowChannel();
    final seed = buildSeedStations().first;
    services.lastStation.save(seed);
    await open(tester, window);
    window.clear();
    expect(await window.send('control', 'play'), isNull);
    await tester.pump(const Duration(milliseconds: 50));
    expect(player.playedStations.map((s) => s.uuid), [seed.uuid]);
    expect(player.snapshot.status, PlaybackStatus.playing);
    expect(window.argumentsOf('busy'), [true]);
    // not a word: ignored as before
    expect(await window.send('control', 7), isNull);
    expect(await window.send('control', 'stop'), isNull);
    await tester.pump(const Duration(milliseconds: 50));
    expect(player.snapshot.status, PlaybackStatus.stopped);
    expect(window.argumentsOf('busy'), [true, false]);
  });

  testWidgets('unknown runner methods are not swallowed', (tester) async {
    final window = FakeWindowChannel();
    await open(tester, window);
    await expectLater(
      window.send('check'),
      throwsA(isA<MissingPluginException>()),
    );
  });

  testWidgets('open: a second start\'s words go to the window (--page settings)', (tester) async {
    final window = FakeWindowChannel();
    await open(tester, window);
    expect(find.byKey(const ValueKey('settings-default-view')), findsNothing);
    expect(await window.send('open', ['--page', 'settings']), isNull);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('settings-default-view')), findsOneWidget);
  });

  testWidgets('close-request while a station plays: the window only hides, playback goes on', (tester) async {
    final window = FakeWindowChannel(
      geometryAnswer: {'width': 1111, 'height': 777, 'free': true},
    );
    services.lastStation.save(buildSeedStations().first);
    await open(tester, window);
    await window.send('control', 'play');
    await tester.pump(const Duration(milliseconds: 50));
    expect(player.snapshot.status, PlaybackStatus.playing);
    window.clear();
    await resizeView(tester, const Size(1300, 820));
    await window.send('close-request');
    expect(services.settings.read()['window_size'], [1111, 777],
        reason: 'a resize right before closing is saved first');
    if (Platform.isWindows) {
      // On Windows there is no tray icon yet, so close-request quits cleanly
      // and disposes the player.
      expect(window.methods, ['geometry', 'busy', 'close']);
      expect(window.argumentsOf('busy'), [false]);
      await expectLater(player.states, emitsDone);
    } else {
      expect(window.methods, ['geometry', 'hide']);
      expect(player.snapshot.status, PlaybackStatus.playing);
    }
    await tester.pump(const Duration(milliseconds: 600));
  });

  testWidgets('close-request with nothing playing: busy(false), then close', (tester) async {
    final window = FakeWindowChannel();
    await open(tester, window);
    window.clear();
    await tester.runAsync(() => window.send('close-request'));
    expect(window.methods, ['busy', 'close']);
    expect(window.argumentsOf('busy'), [false]);
  });

  testWidgets('Esc on the main page hides the window', (tester) async {
    final window = FakeWindowChannel();
    await open(tester, window);
    window.clear();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 50));
    expect(window.methods, [Platform.isWindows ? 'minimize' : 'hide']);
  });

  testWidgets('a cold `--control play` with nothing saved closes the window', (tester) async {
    final window = FakeWindowChannel();
    await open(tester, window, words: const ['--control', 'play']);
    await tester.pump(const Duration(milliseconds: 50));
    expect(window.methods, contains('close'));
  });

  testWidgets('a resize is saved as window_size 500 ms later, a size that is not free never', (tester) async {
    final window = FakeWindowChannel(
      geometryAnswer: {'width': 1200, 'height': 760, 'free': true},
    );
    await open(tester, window);
    await resizeView(tester, const Size(1200, 760));
    await tester.pump(const Duration(milliseconds: 400));
    expect(services.settings.read()['window_size'], isNull);
    await tester.pump(const Duration(milliseconds: 150));
    expect(services.settings.read()['window_size'], [1200, 760]);
    window.geometryAnswer = {'width': 2560, 'height': 1440, 'free': false};
    await resizeView(tester, const Size(1400, 900));
    await tester.pump(const Duration(milliseconds: 600));
    expect(services.settings.read()['window_size'], [1200, 760]);
  });

  for (final (name, desktop, kwinrc, floating, saves) in [
    ('KDE, Maprisma Tiling off: saved', 'KDE', tilingOff, true, true),
    ('KDE, Maprisma Tiling on: not saved (the script sizes the window)', 'KDE', tilingOn, true, false),
    ('COSMIC: saved', 'COSMIC', tilingOn, true, true),
    ('Hyprland, floating: saved', 'Hyprland', null, true, true),
    ('Hyprland, tiled: not saved', 'Hyprland', null, false, false),
  ]) {
    testWidgets('size per desktop — $name', (tester) async {
      final runner = fakeHyprctl(floating: floating);
      final window = FakeWindowChannel(
        geometryAnswer: {'width': 1200, 'height': 760, 'free': true},
      );
      await open(
        tester,
        window,
        environment: privateDesktop(tmp, desktop, kwinrc: kwinrc),
        runner: runner,
      );
      await resizeView(tester, const Size(1200, 760));
      await tester.pump(const Duration(milliseconds: 600));
      expect(services.settings.read()['window_size'], saves ? [1200, 760] : isNull);
      final asked = runner.argvs.any((a) => a.join(' ') == 'hyprctl -j clients');
      expect(asked, desktop == 'Hyprland', reason: 'hyprctl (faked) only on Hyprland');
    });
  }

  testWidgets('Hyprland: the saved place is restored on start and the place is kept on hiding', (tester) async {
    final runner = fakeHyprctl();
    services.settings.set('window_position', [10, 20]);
    await open(
      tester,
      FakeWindowChannel(),
      environment: privateDesktop(tmp, 'Hyprland', live: true),
      runner: runner,
    );
    final moves = [
      for (final a in runner.argvs)
        if (a.length == 3 && a[1] == 'eval') a[2],
    ];
    expect(moves, hasLength(1));
    expect(moves.single, contains('x = 10, y = 20'));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(services.settings.read()['window_position'], [300, 200]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('F12 saves a screenshot and shows the note dialog to save a .txt note', (tester) async {
    final shotsDir = p.join(tmp.path, 'shots');
    services.settings.set('auto_rotate', false);
    final window = FakeWindowChannel();
    await open(tester, window, screenshots: shotsDir);
    await tester.sendKeyEvent(LogicalKeyboardKey.f12);
    await tester.runAsync(() async {
      for (var i = 0; i < 100 && find.text('Screenshot saved').evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        tester.binding.scheduleFrame();
        await tester.pump();
      }
    });
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Screenshot saved'), findsOneWidget);
    expect(find.byKey(const ValueKey('screenshot-note')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('screenshot-note')), 'globe label clipped');
    await tester.tap(find.text('Done'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Screenshot saved'), findsNothing);
    final files = Directory(shotsDir).listSync().map((e) => e.path).toList();
    final pngs = files.where((f) => f.endsWith('.png')).toList();
    final txts = files.where((f) => f.endsWith('.txt')).toList();
    expect(pngs, hasLength(1));
    expect(p.basename(pngs.single), startsWith('maprisma-radio-'));
    expect(txts, hasLength(1));
    expect(File(txts.single).readAsStringSync(), contains('globe label clipped'));
  });

  testWidgets('the app gone: the handler is removed', (tester) async {
    final window = FakeWindowChannel();
    await open(tester, window);
    await tester.pumpWidget(const SizedBox());
    expect(window.hasHandler, isFalse);
  });
}
