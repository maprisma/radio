import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/guide_updates_section.dart';
import 'package:maprisma_radio/radio_model.dart';
import 'package:maprisma_radio/services.dart';
import 'package:maprisma_radio/settings_store.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_radio_core/src/programme_sources_data.dart';
import 'package:path/path.dart' as p;

/// Serves the published guide files; no real downloads.
/// When set, the index download waits for it.
Completer<void>? indexGate;

class FakeGuideFiles implements ProgrammeHttpClient {
  FakeGuideFiles(this.files, this.log);
  final Map<String, String> files;
  final List<Uri> log;

  @override
  Future<ProgrammeHttpResponse> get(Uri uri, {required Set<String> allowedHosts}) async {
    if (!programmeUrlAllowed(uri, allowedHosts)) throw const ProgrammeFetchException('blocked');
    log.add(uri);
    if (uri.pathSegments.last == 'index.json') await indexGate?.future;
    final body = files[uri.toString().substring(guidesBaseUrl.length)];
    return body == null ? const ProgrammeHttpResponse(404, '') : ProgrammeHttpResponse(200, body);
  }
}

/// Throwaway Ed25519 key in a temp dir (never ~/.ssh, never committed).
class TestSigner {
  TestSigner(this.dir) {
    _run(['-q', '-t', 'ed25519', '-N', '', '-C', 'guides@radio', '-f', p.join(dir, 'key')]);
    publicKey = File(p.join(dir, 'key.pub')).readAsStringSync().split(' ')[1];
  }
  final String dir;
  late final String publicKey;

  Map<String, String> _env() {
    if (!Platform.isWindows) {
      return {'HOME': dir, 'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin'};
    }
    return {
      for (final e in Platform.environment.entries)
        if (!const {'HOME', 'USERPROFILE', 'SSH_AUTH_SOCK', 'SSH_AGENT_PID'}
            .contains(e.key.toUpperCase()))
          e.key: e.value,
      'HOME': dir,
      'USERPROFILE': dir,
    };
  }

  void _run(List<String> args) {
    final r = Process.runSync('ssh-keygen', args,
        environment: _env(),
        includeParentEnvironment: false);
    if (r.exitCode != 0) {
      throw StateError('ssh-keygen (exit ${r.exitCode}): ${r.stderr} ${r.stdout}');
    }
  }

  String sign(String text) {
    final f = File(p.join(dir, 'msg-${DateTime.now().microsecondsSinceEpoch}'))..writeAsStringSync(text);
    _run(['-Y', 'sign', '-f', p.join(dir, 'key'), '-n', guidesNamespace, f.path]);
    return File('${f.path}.sig').readAsStringSync();
  }
}

String europeAustriaOnly() {
  final src = jsonDecode(programmeSourcesJson) as Map<String, dynamic>;
  final stations = [
    for (final s in src['stations'] as List)
      if ((s as Map)['country'] == 'AT') s,
  ];
  final used = {for (final s in stations) s['provider']};
  return jsonEncode({
    'version': 2,
    'continent': 'europe',
    'providers': {
      for (final e in (src['providers'] as Map).entries)
        if (used.contains(e.key)) e.key: e.value,
    },
    'stations': stations,
  });
}

void main() {
  late Directory tmp;
  late RadioPaths paths;
  late TestSigner signer;
  late Map<String, String> files;
  late List<Uri> log;
  late List<String> askedCountries;
  late Future<List<RadioStation>> Function(String cc, int limit) fetchCountry;
  late RadioModel model;
  final now = DateTime.utc(2026, 12, 2, 10).millisecondsSinceEpoch ~/ 1000;

  RadioServices makeServices() => RadioServices(
    paths: paths,
    settings: SettingsStore(paths.settingsFile),
    favorites: FavoritesStore(paths.favoritesFile),
    lastStation: LastStationStore(paths.lastStationFile),
    playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
    client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
    player: FakeRadioPlayer(),
    readLook: () async => const {},
    autoLoadCatalog: false,
    programmes: ProgrammeService(cache: ProgrammeCache(null), http: const OfflineProgrammeHttpClient()),
    guides: GuideStore(
      paths.guidesDir,
      clientFor: (_) => FakeGuideFiles(files, log),
      publicKey: signer.publicKey,
      clock: () => now,
    ),
    fetchCountryStations: (cc, limit) {
      askedCountries.add(cc);
      return fetchCountry(cc, limit);
    },
  );

  void publish(int version, String europe) {
    final index = jsonEncode({
      'format': 1,
      'version': version,
      'generated': '2026-12-02',
      'continents': {
        'europe': {'file': 'europe.json', 'sha256': sha256.convert(utf8.encode(europe)).toString(), 'stations': 1, 'providers': 1},
      },
    });
    files
      ..clear()
      ..['index.json'] = index
      ..['index.json.sig'] = signer.sign(index)
      ..['europe.json'] = europe;
  }

  setUpAll(() {
    configureLanguage('en');
  });

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('maprisma-radio-guides-');
    paths = RadioPaths(
      configDir: p.join(tmp.path, 'config'),
      cacheDir: p.join(tmp.path, 'cache'),
      runtimeDir: p.join(tmp.path, 'run'),
    );
    signer = TestSigner(tmp.path);
    files = {};
    log = [];
    askedCountries = [];
    fetchCountry = (cc, limit) async => cc == 'AT'
        ? [RadioStation(uuid: 'at-new', name: 'Neu AT', streamUrl: 'https://s.example.org/at', countryCode: 'AT', votes: 7)]
        : const [];
    model = RadioModel(makeServices());
  });

  tearDown(() {
    model.dispose();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpSection(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: GuideUpdatesSection(guides: model.guides))),
    ));
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  String rowText(WidgetTester tester, String id) => tester
      .widgetList<Text>(find.descendant(of: find.byKey(ValueKey('guides-row-$id')), matching: find.byType(Text)))
      .map((t) => t.data ?? '')
      .join(' | ');

  testWidgets('rows, check, update: signed list installed, stations merged', (tester) async {
    await pumpSection(tester);
    for (final id in guideContinents) {
      expect(find.byKey(ValueKey('guides-row-$id')), findsOneWidget);
    }
    expect(rowText(tester, 'europe'), contains('Never updated'));
    final bundledEurope = model.guides.guideCount('europe');
    expect(rowText(tester, 'europe'), contains('stations in your list · programme guides for $bundledEurope stations'));
    expect(bundledEurope, greaterThan(100));
    expect(log, isEmpty, reason: 'nothing is downloaded before a click');

    publish(3, europeAustriaOnly());
    await tester.tap(find.byKey(const ValueKey('guides-check')));
    await settle(tester);
    expect(log.map((u) => u.pathSegments.last), ['index.json', 'index.json.sig']);
    expect(rowText(tester, 'europe'), contains('Update available'));
    expect(rowText(tester, 'asia'), contains('Never updated'));

    await tester.tap(find.byKey(const ValueKey('guides-update-europe')));
    await settle(tester);
    expect(find.byKey(const ValueKey('guides-error-europe')), findsNothing);
    expect(rowText(tester, 'europe'), contains('Updated Dec 2, 2026'));
    expect(model.programmes.registry.byKey['orf_oe1'], isNotNull);
    expect(model.programmes.registry.byKey['dlf'], isNull);
    expect(model.guides.guideCount('europe'), lessThan(bundledEurope));
    expect(askedCountries, containsAll(['AT', 'DE']));
    expect(askedCountries, isNot(contains('US')));
    expect(model.allStations.any((s) => s.uuid == 'at-new'), isTrue);
    expect(log.every((u) => u.host == guidesHost), isTrue);

    // a new model (app restart) applies the installed list without any download
    final before = log.length;
    final again = RadioModel(makeServices());
    expect(again.programmes.registry.byKey['dlf'], isNull);
    expect(log.length, before);
    again.dispose();
  });

  testWidgets('switching a continent off removes its guides', (tester) async {
    await pumpSection(tester);
    final dlf = buildSeedStations().firstWhere((s) => s.uuid == 'seed-dlf-de');
    expect(model.programmes.sourceFor(dlf), isNotNull);
    await tester.tap(find.byKey(const ValueKey('guides-switch-europe')));
    await settle(tester);
    expect(model.programmes.sourceFor(dlf), isNull);
    expect(rowText(tester, 'europe'), contains('· programme guides for 0 stations'));
    expect(model.services.guides.readState().of('europe').enabled, isFalse);
    final again = RadioModel(makeServices());
    expect(again.programmes.sourceFor(dlf), isNull);
    again.dispose();
  });

  testWidgets('bad signature and an unreachable list host show translated errors', (tester) async {
    await pumpSection(tester);
    publish(3, europeAustriaOnly());
    files['index.json.sig'] = signer.sign('other');
    await tester.tap(find.byKey(const ValueKey('guides-check')));
    await settle(tester);
    expect(find.text('The list signature is invalid. Nothing was changed.'), findsOneWidget);
    expect(model.services.guides.readState().indexVersion, 0);

    // the list host answers 404: reported, but the stations are still refreshed
    files.clear();
    await tester.tap(find.byKey(const ValueKey('guides-update-asia')));
    await settle(tester);
    expect(find.text('Could not reach the update server. Check the connection and try again.'), findsOneWidget);
    expect(askedCountries, contains('JP'));
    expect(model.services.guides.readState().of('asia').stationsUpdatedAt, now);
  });

  testWidgets('Cancel stops a station refresh; the cache stays', (tester) async {
    model.services.client.saveCache([
      RadioStation(uuid: 'old-de', name: 'Alt', streamUrl: 'https://s.example.org/old', countryCode: 'DE'),
    ]);
    final gate = Completer<void>();
    fetchCountry = (cc, limit) async {
      await gate.future;
      return [RadioStation(uuid: 'x-$cc', name: cc, streamUrl: 'https://s.example.org/$cc', countryCode: cc)];
    };
    await pumpSection(tester);
    await tester.tap(find.byKey(const ValueKey('guides-update-europe')));
    await settle(tester);
    expect(rowText(tester, 'europe'), contains('Europe: stations 0/'));
    await tester.tap(find.byKey(const ValueKey('guides-cancel-europe')));
    gate.complete();
    await settle(tester);
    expect(find.text('Cancelled.'), findsOneWidget);
    expect(askedCountries.length, 1);
    expect(model.services.client.loadCache().$1.map((s) => s.uuid), ['old-de']);
    expect(model.services.guides.readState().of('europe').stationsUpdatedAt, 0);
  });

  testWidgets('agy r2 #5: a successful update clears the old check error', (tester) async {
    await pumpSection(tester);
    publish(3, europeAustriaOnly());
    files['index.json.sig'] = signer.sign('other');
    await tester.tap(find.byKey(const ValueKey('guides-check')));
    await settle(tester);
    expect(find.text('The list signature is invalid. Nothing was changed.'), findsOneWidget);
    publish(3, europeAustriaOnly());
    await tester.tap(find.byKey(const ValueKey('guides-update-europe')));
    await settle(tester);
    expect(model.guides.checkError, isNull);
    expect(find.text('The list signature is invalid. Nothing was changed.'), findsNothing);
  });

  testWidgets('ERM #7: Update all reads the index once and stops when the directory is offline', (tester) async {
    publish(3, europeAustriaOnly());
    fetchCountry = (cc, limit) async => throw const SocketException('offline');
    await pumpSection(tester);
    await tester.tap(find.byKey(const ValueKey('guides-update-all')));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(log.where((u) => u.pathSegments.last == 'index.json').length, 1);
    // Europe tried every country once; the other continents were not tried
    expect(askedCountries.toSet(), continentCountries('europe').toSet());
    for (final id in guideContinents) {
      expect(find.byKey(ValueKey('guides-error-$id')), findsOneWidget, reason: id);
    }
    expect(model.guides.updatingAll, isFalse);
  });

  testWidgets('agy r3 #4: the row buttons are off while Update all fetches the index', (tester) async {
    publish(3, europeAustriaOnly());
    indexGate = Completer<void>();
    addTearDown(() => indexGate = null);
    await pumpSection(tester);
    await tester.tap(find.byKey(const ValueKey('guides-update-all')));
    await tester.pump();
    expect(model.guides.busy, isTrue);
    expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('guides-update-asia'))).onPressed, isNull);
    expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('guides-check'))).onPressed, isNull);
    indexGate!.complete();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(model.guides.updatingAll, isFalse);
  });
}
