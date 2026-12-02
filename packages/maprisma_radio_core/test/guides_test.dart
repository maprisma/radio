import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_radio_core/src/programme_sources_data.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Serves files under [guidesBaseUrl]; records every request.
class FakeGuideHttp implements ProgrammeHttpClient {
  FakeGuideHttp(this.files, this.maxBytes, this.log);
  final Map<String, String> files;
  final int maxBytes;
  final List<(Uri, int)> log;

  @override
  Future<ProgrammeHttpResponse> get(Uri uri, {required Set<String> allowedHosts}) async {
    if (!programmeUrlAllowed(uri, allowedHosts)) throw const ProgrammeFetchException('blocked');
    log.add((uri, maxBytes));
    final name = uri.toString().substring(guidesBaseUrl.length);
    final body = files[name];
    if (body == null) return const ProgrammeHttpResponse(404, '');
    if (utf8.encode(body).length > maxBytes) throw const ProgrammeFetchException('response too large');
    return ProgrammeHttpResponse(200, body);
  }
}

/// A throwaway Ed25519 key in [dir] (never committed, never ~/.ssh) and a signer.
class TestSigner {
  TestSigner(this.dir) {
    final r = Process.runSync('ssh-keygen', ['-q', '-t', 'ed25519', '-N', '', '-C', 'guides@radio', '-f', p.join(dir, 'key')],
        environment: _env, includeParentEnvironment: false);
    if (r.exitCode != 0) throw StateError('ssh-keygen: ${r.stderr}');
    publicKey = File(p.join(dir, 'key.pub')).readAsStringSync().split(' ')[1];
  }

  final String dir;
  late final String publicKey;
  Map<String, String> get _env => {'HOME': dir, 'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin'};

  String sign(String text, {String namespace = guidesNamespace}) {
    final f = File(p.join(dir, 'msg-${DateTime.now().microsecondsSinceEpoch}'))..writeAsStringSync(text);
    final r = Process.runSync('ssh-keygen', ['-Y', 'sign', '-f', p.join(dir, 'key'), '-n', namespace, f.path],
        environment: _env, includeParentEnvironment: false);
    if (r.exitCode != 0) throw StateError('ssh-keygen -Y sign: ${r.stderr}');
    return File('${f.path}.sig').readAsStringSync();
  }
}

String sha(String text) => sha256.convert(utf8.encode(text)).toString();

/// A continent list made from the bundled registry (stations of [countries]).
String continentFile(String continent, Set<String> countries, {void Function(Map<String, dynamic> doc)? edit}) {
  final src = jsonDecode(programmeSourcesJson) as Map<String, dynamic>;
  final stations = [
    for (final s in src['stations'] as List)
      if (countries.contains((s as Map)['country'])) s,
  ];
  final used = {for (final s in stations) s['provider']};
  final doc = <String, dynamic>{
    'version': 2,
    'continent': continent,
    'providers': {
      for (final e in (src['providers'] as Map).entries)
        if (used.contains(e.key)) e.key: e.value,
    },
    'stations': stations,
  };
  edit?.call(doc);
  return jsonEncode(doc);
}

String indexFor(int version, Map<String, String> files) => jsonEncode({
  'format': 1,
  'version': version,
  'generated': '2026-12-02',
  'continents': {
    for (final e in files.entries)
      e.key: {'file': '${e.key}.json', 'sha256': sha(e.value), 'stations': 1, 'providers': 1},
  },
});

void main() {
  group('SSHSIG verifier (copied from Maprisma)', () {
    test('the Asterism add-on test vector verifies; changes do not', () {
      const signature =
          '-----BEGIN SSH SIGNATURE-----\nU1NIU0lHAAAAAQAAADMAAAALc3NoLWVkMjU1MTkAAAAgQg9md88iTLL4hfUnSN8HmD9TxT\nmOMlNqk6iDOUqvGWgAAAAOYXN0ZXJpc20tYWRkb24AAAAAAAAABnNoYTUxMgAAAFMAAAAL\nc3NoLWVkMjU1MTkAAABAhy0rQkm79ETRzf1aQS9PpEPb1zYziAnKE8MGAv4zzKPCf+RNz/\nh8smZ7CTiLRa0eXvw7zckgsFzGIwmoEIy9DQ==\n-----END SSH SIGNATURE-----\n';
      final manifest = base64.decode(
        'ZGYwNWU2ZTViODYwNzM5ODc0NTFiMDIwMzkzZDZmZjY0ZTg3MWUyNmEzMjgzYzRlMzU0MzA0N2ZkZDI2ZjRjOSAgYWRkb24uanNvbgoyMTMyOWQ4MjMzZDc1N2RhZmYwMWZmOWM0ZjQ1NGJhMTM1YWQyODM0ZWZhOTU2ZWNiYjkzZTAyY2Q0OThlZTdiICBhZ2VudC50b21sCg==',
      );
      const key = 'AAAAC3NzaC1lZDI1NTE5AAAAIEIPZnfPIkyy+IX1J0jfB5g/U8U5jjJTapOogzlKrxlo';
      final good = utf8.encode(signature);
      expect(sshSignatureOk(manifest, good, 'asterism-addon', key), isTrue);
      expect(sshSignatureOk([...manifest, 10], good, 'asterism-addon', key), isFalse);
      expect(sshSignatureOk(manifest, good, 'other-namespace', key), isFalse);
      expect(sshSignatureOk(manifest, good, 'asterism-addon', key.replaceFirst('E', 'F')), isFalse);
      expect(sshSignatureOk(manifest, utf8.encode('garbage'), 'asterism-addon', key), isFalse);
    });

    test('a signature made by ssh-keygen -Y sign -n radio-guides verifies', () {
      final tmp = Directory.systemTemp.createTempSync('radio-guides-key-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final signer = TestSigner(tmp.path);
      const text = '{"format":1}\n';
      final sig = signer.sign(text);
      expect(sshSignatureOk(utf8.encode(text), utf8.encode(sig), guidesNamespace, signer.publicKey), isTrue);
      expect(sshSignatureOk(utf8.encode('$text '), utf8.encode(sig), guidesNamespace, signer.publicKey), isFalse);
      expect(sshSignatureOk(utf8.encode(text), utf8.encode(signer.sign(text, namespace: 'other')), guidesNamespace,
          signer.publicKey), isFalse);
      // the embedded developer key is not the test key
      expect(sshSignatureOk(utf8.encode(text), utf8.encode(sig), guidesNamespace, guidesPublicKey), isFalse);
      expect(guidesKeyConfigured, isTrue);
    });
  });

  group('strict list validation', () {
    test('the bundled registry passes unchanged', () {
      final src = jsonDecode(programmeSourcesJson);
      final cleaned = cleanRegistryUpdate(src);
      expect((cleaned['stations']! as List).length, ProgrammeRegistry.builtIn.stations.length);
      expect((cleaned['providers']! as Map).length, ProgrammeRegistry.builtIn.providers.length);
    });

    test('bad hosts, URLs, types, fields and caps drop entries or the file', () {
      String withStation(Map<String, dynamic> Function(Map<String, dynamic>) change) =>
          continentFile('europe', {'DE'}, edit: (doc) {
            final list = doc['stations'] as List;
            list[0] = change(Map<String, dynamic>.from(list[0] as Map));
          });
      int count(String text) => parseContinentGuide(text, 'europe').stations.length;
      final base = count(continentFile('europe', {'DE'}));
      expect(base, greaterThan(50));

      Map<String, dynamic> params(Map<String, dynamic> s, String k, String v) =>
          s..['params'] = {...(s['params'] as Map), k: v};
      expect(count(withStation((s) => params(s, 'pi_url', 'http://rdns.deutschlandradio.de/x/{date}_PI.xml'))), base - 1);
      expect(count(withStation((s) => params(s, 'pi_url', 'https://evil.example.com/{date}_PI.xml'))), base - 1);
      expect(count(withStation((s) => params(s, 'pi_url', 'https://rdns.deutschlandradio.de:8443/x'))), base - 1);
      expect(count(withStation((s) => params(s, 'pi_url', 'https://u:p@rdns.deutschlandradio.de/x'))), base - 1);
      expect(count(withStation((s) => s..['extra'] = 1)), base - 1);
      expect(count(withStation((s) => s..['match'] = {'stream_hosts': ['10.0.0.1'], 'homepage_hosts': [], 'stream_path_contains': []})),
          base - 1);
      expect(count(withStation((s) => s..['match'] = {'stream_hosts': ['radio.local'], 'homepage_hosts': [], 'stream_path_contains': []})),
          base - 1);
      expect(count(withStation((s) => s..['names'] = ['a\u0000b'])), base - 1);

      String withProvider(String id, void Function(Map<String, dynamic>) change) =>
          continentFile('europe', {'DE'}, edit: (doc) {
            final p = Map<String, dynamic>.from((doc['providers'] as Map)[id] as Map);
            change(p);
            (doc['providers'] as Map)[id] = p;
          });
      // an unknown type or a host that is an IP drops the provider and its stations
      final ard = ProgrammeRegistry.builtIn.stations.where((s) => s.providerId == 'ard_spi' && s.country == 'DE').length;
      expect(count(withProvider('ard_spi', (p) => p['type'] = 'xmltv')), base - ard);
      expect(count(withProvider('ard_spi', (p) => p['hosts'] = [...(p['hosts'] as List), '192.168.1.1'])), base - ard);
      expect(count(withProvider('ard_spi', (p) => p['code'] = 'print(1)')), base - ard);

      // caps and a wrong continent refuse the file
      expect(
        () => parseContinentGuide(continentFile('europe', {'DE'}, edit: (d) => d['stations'] = List.filled(2001, d['stations'][0])), 'europe'),
        throwsA(isA<GuideUpdateException>()),
      );
      expect(() => parseContinentGuide(continentFile('asia', {'DE'}), 'europe'), throwsA(isA<GuideUpdateException>()));
      expect(() => parseContinentGuide('not json', 'europe'), throwsA(isA<GuideUpdateException>()));
    });

    test('AzuraCast: only the bundled probe and the station\'s own host', () {
      final az = continentFile('europe', {'DE'}, edit: (doc) {
        (doc['providers'] as Map)['azuracast'] =
            (jsonDecode(programmeSourcesJson)['providers'] as Map)['azuracast'];
        (doc['stations'] as List).add({
          'key': 'az_test', 'names': ['Az Test'], 'country': 'DE', 'provider': 'azuracast', //
          'match': {'homepage_hosts': [], 'stream_hosts': ['radio.example.org'], 'stream_path_contains': []},
          'params': {'host': 'radio.example.org', 'shortcode': 'az', 'url': 'https://radio.example.org/api/station/az/schedule'},
        });
      });
      expect(parseContinentGuide(az, 'europe').byKey['az_test'], isNotNull);
      final other = az.replaceFirst('https://radio.example.org/api', 'https://elsewhere.example.org/api');
      expect(parseContinentGuide(other, 'europe').byKey['az_test'], isNull);
      final regex = az.replaceFirst('{1,64}', '{1,64}(a+)+');
      expect(parseContinentGuide(regex, 'europe').providers['azuracast'], isNull);
    });

    test('index: format, version, files and hashes are checked', () {
      final good = indexFor(3, {'europe': 'x'});
      expect(GuideIndex.parse(good).version, 3);
      for (final bad in [
        good.replaceFirst('"format":1', '"format":2'),
        good.replaceFirst('"version":3', '"version":"3"'),
        good.replaceFirst('europe.json', '../state.json'),
        good.replaceFirst('"europe"', '"antarctica"'),
        good.replaceFirst(RegExp('"sha256":"[0-9a-f]+"'), '"sha256":"zz"'),
        '[]',
      ]) {
        expect(() => GuideIndex.parse(bad), throwsA(isA<GuideUpdateException>()), reason: bad);
      }
    });
  });

  group('updates', () {
    late Directory tmp;
    late TestSigner signer;
    late Map<String, String> files;
    late List<(Uri, int)> log;
    late GuideStore store;

    GuideStore makeStore({String? key}) => GuideStore(
      p.join(tmp.path, 'config', 'guides'),
      clientFor: (max) => FakeGuideHttp(files, max, log),
      publicKey: key ?? signer.publicKey,
      clock: () => 1764680000,
    );

    void publish(int version, Map<String, String> lists) {
      files
        ..clear()
        ..addAll({for (final e in lists.entries) '${e.key}.json': e.value});
      final index = indexFor(version, lists);
      files['index.json'] = index;
      files['index.json.sig'] = signer.sign(index);
    }

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('radio-guides-');
      signer = TestSigner(tmp.path);
      files = {};
      log = [];
      store = makeStore();
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('check + install: only the guide host, caps per file, private files, state', () async {
      final europe = continentFile('europe', {'DE', 'AT'});
      publish(5, {'europe': europe});
      final index = await store.checkIndex();
      expect(index.version, 5);
      expect(log.map((e) => (e.$1.path.split('/').last, e.$2)), [('index.json', 64 * 1024), ('index.json.sig', 4096)]);
      final reg = await store.installContinent('europe', index);
      expect(reg.byKey['dlf'], isNotNull);
      expect(log.last.$2, 1024 * 1024);
      expect(log.every((e) => e.$1.host == guidesHost && e.$1.scheme == 'https'), isTrue);
      final state = store.readState();
      expect(state.indexVersion, 5);
      expect(state.of('europe').sha256, sha(europe));
      expect(state.of('europe').updatedAt, 1764680000);
      expect(File(store.fileOf('europe')).statSync().mode & 0x1ff, 0x180); // 0600
      expect(Directory(store.dir).statSync().mode & 0x1ff, 0x1c0); // 0700
      expect(store.loadInstalled().keys, ['europe']);
    });

    test('bad signature, rollback, hash mismatch and the placeholder key are refused', () async {
      final europe = continentFile('europe', {'DE'});
      publish(5, {'europe': europe});
      await store.installContinent('europe', await store.checkIndex());

      // signature of another text
      files['index.json.sig'] = signer.sign('${files['index.json']} ');
      await expectLater(store.checkIndex(), throwsA(isA<GuideUpdateException>().having((e) => e.kind, 'kind', GuideErrorKind.signature)));

      // an older (validly signed) index
      publish(4, {'europe': europe});
      await expectLater(store.checkIndex(), throwsA(isA<GuideUpdateException>().having((e) => e.kind, 'kind', GuideErrorKind.rollback)));

      // the file does not match its hash: the previous list stays
      publish(6, {'europe': continentFile('europe', {'DE', 'AT'})});
      final index = await store.checkIndex();
      files['europe.json'] = continentFile('europe', {'AT'});
      await expectLater(store.installContinent('europe', index),
          throwsA(isA<GuideUpdateException>().having((e) => e.kind, 'kind', GuideErrorKind.hash)));
      expect(store.readState().of('europe').sha256, sha(europe));
      expect(store.loadInstalled()['europe']!.byKey['dlf'], isNotNull);

      // tampering with the installed file after the fact: it is ignored
      File(store.fileOf('europe')).writeAsStringSync(continentFile('europe', {'AT'}));
      expect(store.loadInstalled(), isEmpty);

      final unset = makeStore(key: 'PLACEHOLDER-x');
      await expectLater(unset.checkIndex(), throwsA(isA<GuideUpdateException>().having((e) => e.kind, 'kind', GuideErrorKind.notConfigured)));
    });

    test('offline and oversized answers', () async {
      await expectLater(store.checkIndex(), throwsA(isA<GuideUpdateException>().having((e) => e.kind, 'kind', GuideErrorKind.offline)));
      publish(1, {'europe': continentFile('europe', {'DE'})});
      files['index.json.sig'] = 'x' * 5000;
      await expectLater(store.checkIndex(), throwsA(isA<GuideUpdateException>().having((e) => e.kind, 'kind', GuideErrorKind.offline)));
    });

    test('effective registry: installed continents replace, disabled ones contribute nothing', () async {
      // a Europe list with only the Austrian stations
      publish(1, {'europe': continentFile('europe', {'AT'})});
      await store.installContinent('europe', await store.checkIndex());
      final bundled = ProgrammeRegistry.builtIn;
      var eff = effectiveProgrammeRegistry(bundled, store.loadInstalled(), store.readState());
      expect(eff.byKey['orf_oe1'], isNotNull);
      expect(eff.byKey['dlf'], isNull); // the installed Europe list replaces the bundled one
      expect(eff.stations.where((s) => s.country == 'GB'), isEmpty);

      store.setEnabled('europe', false);
      eff = effectiveProgrammeRegistry(bundled, store.loadInstalled(), store.readState());
      expect(eff.stations.where((s) => registryContinent(s) == 'europe'), isEmpty);
      expect(eff.stations, isNotEmpty); // AzuraCast entries without a country stay

      expect(identical(effectiveProgrammeRegistry(bundled, const {}, const GuideState()), bundled), isTrue);

      // the service: no source for a station of a switched-off continent, not even a probe
      final svc = ProgrammeService(cache: ProgrammeCache(null), http: FakeGuideHttp({}, 1, []))
        ..disabledContinents = {'europe'};
      final az = RadioStation(uuid: 'a', name: 'Az', streamUrl: 'https://az.example.org/listen/x/radio.mp3', countryCode: 'DE');
      expect(svc.sourceFor(az), isNull);
      svc.disabledContinents = const {};
      expect(svc.sourceFor(az)?.isProbe, isTrue);
    });

    test('a list only speaks for its own continent', () async {
      final mixed = continentFile('asia', {'DE'});
      publish(1, {'asia': mixed});
      await store.installContinent('asia', await store.checkIndex());
      final eff = effectiveProgrammeRegistry(ProgrammeRegistry.builtIn, store.loadInstalled(), store.readState());
      // the German stations of the "asia" file are ignored; Europe keeps the bundled ones
      expect(eff.byKey['dlf']!.providerId, 'dlr_spi');
      expect(eff.stations.where((s) => s.country == 'DE').length,
          ProgrammeRegistry.builtIn.stations.where((s) => s.country == 'DE').length);
    });
  });

  test('lists made by tools/guides/mkguides.py install with every station', () async {
    final mk = File('../../tools/guides/mkguides.py');
    final py = Process.runSync('python3', ['--version']);
    if (!mk.existsSync() || py.exitCode != 0) {
      markTestSkipped('python3 or mkguides.py missing');
      return;
    }
    final tmp = Directory.systemTemp.createTempSync('radio-mkguides-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final out = p.join(tmp.path, 'guides');
    final r = Process.runSync('python3', ['-I', mk.path, '../../data/programme_sources.json', out, '--version', '7', '--date', '2026-12-02']);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final signer = TestSigner(tmp.path);
    final files = <String, String>{
      for (final f in Directory(out).listSync().whereType<File>()) p.basename(f.path): f.readAsStringSync(),
    };
    files['index.json.sig'] = signer.sign(files['index.json']!);
    final store = GuideStore(p.join(tmp.path, 'installed'),
        clientFor: (max) => FakeGuideHttp(files, max, []), publicKey: signer.publicKey);
    final index = await store.checkIndex();
    expect(index.version, 7);
    var total = 0;
    for (final id in guideContinents) {
      final reg = await store.installContinent(id, index);
      expect(reg.stations.length, index.continents[id]!.stations, reason: id);
      total += reg.stations.length;
    }
    final bundled = ProgrammeRegistry.builtIn;
    expect(total, bundled.stations.where((s) => registryContinent(s) != null).length);
    final eff = effectiveProgrammeRegistry(bundled, store.loadInstalled(), store.readState());
    expect(eff.stations.map((s) => s.key).toSet(), bundled.stations.map((s) => s.key).toSet());
  });

  group('continent station refresh', () {
    late Directory tmp;
    late RadioBrowserClient client;

    RadioStation st(String id, String cc, int votes) =>
        RadioStation(uuid: id, name: id, streamUrl: 'https://s.example.org/$id', countryCode: cc, votes: votes);

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('radio-continent-');
      client = RadioBrowserClient(cacheFilePath: p.join(tmp.path, 'stations_cache.json'));
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('replaces that continent in the cache, keeps the others and the cache age', () async {
      client.saveCache([st('old-de', 'DE', 5), st('us-1', 'US', 9), st('jp-1', 'JP', 1)]);
      final stamp = (jsonDecode(File(client.cacheFilePath).readAsStringSync()) as Map)['fetchedAtMs'];
      final asked = <(String, int)>[];
      final progress = <(int, int)>[];
      final r = await refreshContinentStations(
        continent: 'europe',
        client: client,
        fetchCountry: (cc, limit) async {
          asked.add((cc, limit));
          if (cc == 'FR') throw const SocketException('down');
          return cc == 'DE' ? [st('new-de', 'DE', 50)] : cc == 'AT' ? [st('at-1', 'AT', 3)] : const [];
        },
        onProgress: (d, t) => progress.add((d, t)),
      );
      expect(asked.length, continentCountries('europe').length);
      expect(asked.length, lessThanOrEqualTo(maxRefreshCountries));
      expect(asked.every((a) => a.$2 >= 10 && a.$2 <= 200), isTrue);
      expect(progress.last, (asked.length, asked.length));
      expect(r.failed, 1);
      expect(r.stations, 2);
      final (cached, _) = client.loadCache();
      expect(cached.map((s) => s.uuid).toSet(), {'new-de', 'at-1', 'us-1', 'jp-1'});
      expect((jsonDecode(File(client.cacheFilePath).readAsStringSync()) as Map)['fetchedAtMs'], stamp);
    });

    test('all countries failing writes nothing; Cancel stops', () async {
      client.saveCache([st('old-de', 'DE', 5)]);
      await expectLater(
        refreshContinentStations(continent: 'oceania', client: client, fetchCountry: (cc, l) async => throw const SocketException('x')),
        throwsA(isA<GuideUpdateException>().having((e) => e.kind, 'kind', GuideErrorKind.offline)),
      );
      expect(client.loadCache().$1.single.uuid, 'old-de');
      var calls = 0;
      await expectLater(
        refreshContinentStations(
          continent: 'europe',
          client: client,
          fetchCountry: (cc, l) async {
            calls++;
            return const [];
          },
          cancelled: () => calls >= 3,
        ),
        throwsA(isA<GuideUpdateException>().having((e) => e.kind, 'kind', GuideErrorKind.cancelled)),
      );
      expect(calls, 3);
      expect(client.loadCache().$1.single.uuid, 'old-de');
    });
  });
}
