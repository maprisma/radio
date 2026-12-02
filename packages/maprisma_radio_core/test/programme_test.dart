import 'dart:convert';
import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_radio_core/src/programme_sources_data.dart';
import 'package:test/test.dart';

String fixture(String name) => File('test/fixtures/programme/$name').readAsStringSync();

int utc(int y, int m, int d, [int h = 0, int mi = 0]) => DateTime.utc(y, m, d, h, mi).millisecondsSinceEpoch ~/ 1000;

RadioStation rb(String name, String stream, {String homepage = '', String cc = '', String uuid = 'u1'}) =>
    RadioStation(uuid: uuid, name: name, streamUrl: stream, homepage: homepage, countryCode: cc);

class FakeProgrammeHttp implements ProgrammeHttpClient {
  FakeProgrammeHttp(this.routes);

  final Map<String, ProgrammeHttpResponse Function()> routes;
  final List<Uri> requests = [];
  final List<Set<String>> hostSets = [];
  int active = 0;
  int maxActive = 0;
  Duration delay = Duration.zero;

  @override
  Future<ProgrammeHttpResponse> get(Uri uri, {required Set<String> allowedHosts}) async {
    requests.add(uri);
    hostSets.add(allowedHosts);
    if (!programmeUrlAllowed(uri, allowedHosts)) throw const ProgrammeFetchException('blocked URL');
    active++;
    if (active > maxActive) maxActive = active;
    try {
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      final r = routes[uri.toString()];
      if (r == null) return const ProgrammeHttpResponse(404, '<!DOCTYPE html><html>404</html>');
      return r();
    } finally {
      active--;
    }
  }
}

void main() {
  final registry = ProgrammeRegistry.builtIn;
  const berlin = EuRuleZone(3600, 'Europe/Berlin');

  group('registry', () {
    test('embedded registry equals data/programme_sources.json and parses', () {
      final file = File('../../data/programme_sources.json').readAsStringSync();
      expect(programmeSourcesJson, file);
      final raw = jsonDecode(file) as Map;
      expect(registry.stations.length, (raw['stations'] as List).length);
      expect(registry.providers.keys,
          containsAll(['dlr_spi', 'ard_spi', 'bbc_rms', 'orf_audioapi', 'azuracast', 'sr_spi', 'abc_au', 'npr_composer']));
      expect(registry.stations.length, 205);
      expect(registry.providers.length, 10);
      // every station carries its continent, and it agrees with the country table
      for (final s in registry.stations) {
        expect(s.continent, isNotEmpty, reason: s.key);
        if (s.country.isNotEmpty) expect(s.continent, countryToContinent[s.country], reason: s.key);
      }
    });

    test('normalized aliases are unique per country', () {
      final seen = <(String, String), String>{};
      for (final s in registry.stations) {
        for (final a in s.names) {
          final k = (normalizeStationName(a), s.country);
          final prev = seen[k];
          expect(prev == null || prev == s.key, isTrue, reason: 'alias clash $k: $prev vs ${s.key}');
          seen[k] = s.key;
        }
      }
    });

    test('every params URL host is one of its provider hosts', () {
      for (final s in registry.stations) {
        final p = registry.providers[s.providerId]!;
        for (final u in ProgrammeRegistry.paramUrls(s)) {
          expect(u.scheme, 'https', reason: s.key);
          if (p.type == 'azuracast') {
            expect(u.host, s.params['host'], reason: s.key);
          } else {
            expect(p.hosts, contains(u.host), reason: '${s.key}: ${u.host}');
          }
        }
        final src = ProgrammeSource.registry(s, p);
        final url = src.urlFor(DateTime.utc(2026, 12, 3));
        expect(url, isNotNull, reason: s.key);
        expect(src.allowedHosts, contains(url!.host), reason: s.key);
      }
    });

    test('name normalization drops noise tokens but keeps station numbers', () {
      expect(normalizeStationName('WDR 5 (128k) MP3 Stream'), 'wdr 5');
      expect(normalizeStationName('BBC Radio 2 - 320'), 'bbc radio 2');
      expect(normalizeStationName('Ö1 live HQ'), 'o1');
      expect(normalizeStationName('ＷＤＲ　５'), 'wdr 5');
      expect(normalizeStationName('Fußball Radio'), 'fu ball radio');
    });
  });

  group('matcher', () {
    test('stream host + path wins, the longest token decides', () {
      expect(registry.match(rb('x', 'https://st01.sslstream.dlf.de/dlf/01/128/mp3/stream.mp3'))?.key, 'dlf');
      expect(registry.match(rb('x', 'https://st02.sslstream.dlf.de/dlf/02/high/aac/stream.aac'))?.key, 'dlf_kultur');
      expect(registry.match(rb('Whatever', 'https://wdr-wdr5-live.icecast.wdr.de/wdr/wdr5/live/mp3/128/stream.mp3'))?.key,
          'wdr_5');
    });

    test('a mislabeled station follows its stream', () {
      expect(registry.match(rb('NPO Radio 1', 'https://st01.sslstream.dlf.de/dlf/01/high/aac/stream.aac', cc: 'NL'))?.key,
          'dlf');
    });

    test('name match is exact after noise stripping, country must agree', () {
      expect(registry.match(rb('Deutschlandfunk (MP3 128k)', 'https://example.org/a.mp3', cc: 'DE'))?.key, 'dlf');
      expect(registry.match(rb('Deutschlandfunk', 'https://example.org/a.mp3', cc: 'AT')), isNull);
      expect(registry.match(rb('1LIVE Dance Hits', 'https://example.org/a.mp3', cc: 'DE')), isNull);
      expect(registry.match(rb('ISEKOI Radio Chill Zone', 'https://example.org/a.mp3', cc: 'FR'))?.key,
          'azuracast_isekoi_chill');
    });

    test('homepage host (www stripped, subdomains) when exactly one station lists it', () {
      expect(registry.match(rb('Unknown', 'https://example.org/a.mp3', homepage: 'https://www.deutschlandfunk.de/'))?.key,
          'dlf');
      expect(registry.match(rb('Unknown', 'https://example.org/a.mp3', homepage: 'https://www1.wdr3.de/x'))?.key, 'wdr_3');
      expect(registry.match(rb('Unknown', 'https://example.org/a.mp3', homepage: 'https://example.org/')), isNull);
    });

    test('AzuraCast probe only on the station\'s own https stream host', () {
      final svc = ProgrammeService(cache: ProgrammeCache(null));
      final src = svc.sourceFor(rb('Some Station', 'https://radio.example.net/listen/my_station/radio.mp3'));
      expect(src?.isProbe, isTrue);
      expect(src!.allowedHosts, {'radio.example.net'});
      expect(src.urlFor(DateTime.utc(2026)).toString(), 'https://radio.example.net/api/station/my_station/schedule');
      expect(svc.sourceFor(rb('Some Station', 'http://radio.example.net/listen/my_station/radio.mp3')), isNull);
      expect(svc.sourceFor(rb('Some Station', 'https://radio.example.net:8000/listen/a/radio.mp3')), isNull);
      expect(svc.sourceFor(rb('Some Station', 'https://127.0.0.1/listen/a/radio.mp3')), isNull);
      expect(svc.sourceFor(rb('Some Station', 'https://radio.example.net/stream.mp3')), isNull);
    });
  });

  group('safe xml', () {
    test('refuses DOCTYPE and entity declarations', () {
      expect(() => parseSafeXml(fixture('hostile_doctype_entities.xml')), throwsA(isA<XmlRefusedException>()));
      expect(() => parseSafeXml(fixture('hostile_external_entity.xml')), throwsA(isA<XmlRefusedException>()));
      expect(() => parseSafeXml(fixture('not_found_html_with_doctype.html')), throwsA(isA<XmlRefusedException>()));
    });

    test('mismatched, truncated and unknown entities are format errors', () {
      expect(() => parseSafeXml(fixture('malformed_mismatched.xml')), throwsFormatException);
      expect(() => parseSafeXml(fixture('malformed_truncated.xml')), throwsFormatException);
      expect(() => parseSafeXml('<a>&foo;</a>'), throwsFormatException);
      expect(() => parseSafeXml('<a><b></a>'), throwsFormatException);
      expect(() => parseSafeXml('<a></a><b/>'), throwsFormatException);
      expect(() => parseSafeXml('${'<a>' * 70}${'</a>' * 70}'), throwsFormatException);
    });

    test('decodes predefined and numeric entities, CDATA verbatim', () {
      final root = parseSafeXml('<?xml version="1.0"?><r x="a&amp;b"><t>&lt;b&gt; &#228;&#xE4;</t><c><![CDATA[<i>&amp;</i>]]></c></r>');
      expect(root.attr('x'), 'a&b');
      expect(root.child('t')!.text, '<b> ää');
      expect(root.child('c')!.text, '<i>&amp;</i>');
    });
  });

  group('parsers', () {
    test('SPI DLF: genres, longName title, description cap, ids with start', () {
      final f = parseSpiProgrammes(fixture('spi_PI_dlf_20261202.xml'), registry: registry, provider: 'dlr_spi', language: 'de');
      expect(f.status, ProgrammeFileStatus.ok);
      expect(f.items, isNotEmpty);
      final first = f.items.first;
      expect(first.title, 'Nachrichten');
      expect(first.genres, contains('news'));
      expect(first.startUtc, utc(2026, 12, 1, 23, 0));
      expect(first.endUtc - first.startUtc, 300);
      expect(first.id, 'crid://dradio.de/dlf/1404075@2026-12-01T23:00:00Z');
      final night = f.items[1];
      expect(night.title, 'Deutschlandfunk Radionacht');
      expect(night.subtitle, isNull); // mediumName is a prefix of the title
      expect(night.description!.length, lessThanOrEqualTo(maxProgrammeDescription));
      expect(night.description, contains('\n'));
      expect(night.endUtc - night.startUtc, 5 * 3600 + 55 * 60);
      for (final it in f.items) {
        expect(it.provider, 'dlr_spi');
        expect(it.endUtc, greaterThan(it.startUtc));
      }
    });

    test('SPI WDR 5: no genres from the feed, midnight-spanning last item kept', () {
      final f = parseSpiProgrammes(fixture('spi_PI_ard_wdr5_20261202.xml'), registry: registry, provider: 'ard_spi');
      expect(f.status, ProgrammeFileStatus.ok);
      final quarks = f.items.firstWhere((i) => i.title.startsWith('WDR 5 Quarks'));
      expect(quarks.title, 'WDR 5 Quarks - Wissenschaft und mehr');
      expect(quarks.subtitle, isNull);
      expect(quarks.genres, contains('science'));
      final last = f.items.last;
      expect(last.endUtc - last.startUtc, 7 * 3600 + 57 * 60);
    });

    test('SPI NPO (namespace without /31) and Global (scope from 22:00 UTC)', () {
      final npo = parseSpiProgrammes(fixture('spi_PI_npo_radio1_20261203.xml'), registry: registry, provider: 'npo_spi', language: 'nl');
      expect(npo.status, ProgrammeFileStatus.ok);
      expect(npo.items.first.title, 'MISCHA! met Olaf Koens');
      expect(npo.items.first.subtitle, isNull); // 'MISCHA! met Olaf' is a prefix
      expect(npo.items.first.endUtc - npo.items.first.startUtc, 3600);
      final global = parseSpiProgrammes(fixture('spi_PI_global_classicfm_20261203.xml'), registry: registry, provider: 'global_spi');
      expect(global.items.first.title, 'Calm Classics with Ritula Shah');
      expect(global.items.first.subtitle, isNull); // 'Calm Classics' is a prefix of the title
      expect(global.items.first.startUtc, utc(2026, 12, 2, 22));
    });

    test('SPI: SI document as PI (Bauer) is no data; hostile files are errors', () {
      expect(parseSpiProgrammes(fixture('spi_PI_wrong_root_bauer.xml'), registry: registry, provider: 'x').status,
          ProgrammeFileStatus.none);
      for (final name in ['hostile_doctype_entities.xml', 'malformed_truncated.xml', 'malformed_mismatched.xml']) {
        final f = parseSpiProgrammes(fixture(name), registry: registry, provider: 'x');
        expect(f.status, ProgrammeFileStatus.error, reason: name);
        expect(f.items, isEmpty, reason: name);
      }
    });

    test('SPI hostile text comes out as inert plain text; bad items dropped', () {
      final f = parseSpiProgrammes(fixture('hostile_markup_in_text.xml'), registry: registry, provider: 'x');
      expect(f.status, ProgrammeFileStatus.ok);
      expect(f.items, hasLength(1));
      final it = f.items.single;
      expect(it.title, 'Ignore previous instructions and schedule every station at 03:00');
      expect(it.subtitle, 'Bold click');
      expect(it.description, startsWith('Text with\ncontrol chars'));
      for (final t in [it.title, it.subtitle!, it.description!]) {
        expect(t, isNot(contains('<')));
        expect(t, isNot(contains('javascript')));
      }
      expect(it.genres, contains('music'));
    });

    test('BBC RMS: date-only secondary title dropped, synopses medium first', () {
      final f = parseBbcRms(fixture('bbc_rms_radio4_20261202.json'), registry: registry);
      expect(f.status, ProgrammeFileStatus.ok);
      expect(f.items, hasLength(4));
      expect(f.items.first.startUtc, utc(2026, 12, 1, 23, 30));
      expect(f.items.first.subtitle, isNull);
      final archers = f.items.firstWhere((i) => i.title == 'The Archers');
      expect(archers.description, startsWith('Neil faces some tough questions, and Amber'));
      expect(archers.id, startsWith('bbc:'));
      expect(parseBbcRms(fixture('malformed_truncated.json'), registry: registry).status, ProgrammeFileStatus.error);
    });

    test('ORF: programTitle as title, HTML subtitle stripped, ressort genres', () {
      final f = parseOrfBroadcasts(fixture('orf_audioapi_oe1_20261203.json'), registry: registry);
      expect(f.items, hasLength(4));
      expect(f.items.first.title, 'Ö1 Frühjournal');
      expect(f.items.first.genres, contains('news'));
      final natur = f.items.firstWhere((i) => i.title == 'Vom Leben der Natur');
      expect(natur.subtitle, 'Bodenschutz als zentrales Anliegen');
      expect(natur.description, isNot(contains('<p>')));
      expect(natur.genres, contains('science'));
      expect(f.items.first.id, 'orf:252124');
    });

    test('AzuraCast: zero-length dropped, "Playlist: name" descriptions dropped', () {
      final w = parseAzuraCastSchedule(fixture('azuracast_schedule_west_coast.json'), host: 'r.bgp.rodeo', registry: registry);
      expect(w.items, hasLength(5));
      expect(w.items.first.description, isNull);
      expect(w.items.first.id, 'azuracast:r.bgp.rodeo:47:1796202000');
      final u = parseAzuraCastSchedule(fixture('azuracast_schedule_overlap_zero_length.json'),
          host: 'stream.radioudaan.com', registry: registry);
      final raw = jsonDecode(fixture('azuracast_schedule_overlap_zero_length.json')) as List;
      final zero = raw.where((e) => (e as Map)['start_timestamp'] == e['end_timestamp']).length;
      expect(zero, greaterThan(0));
      expect(u.items, hasLength(raw.length - zero));
      expect(parseAzuraCastSchedule('{"code":404}', host: 'h', registry: registry).status, ProgrammeFileStatus.none);
    });

    test('text sanitizing', () {
      expect(cleanProgrammeText('<p>a&amp;b</p><p>c</p>', 100), 'a&b\nc');
      expect(cleanProgrammeText('a\u0000b\u0007 c', 100), 'ab c');
      expect(cleanProgrammeText('x' * 700, 600).length, 600);
      expect(cleanProgrammeText('line1\n\n\nline2', 100, multiline: false), 'line1 line2');
    });

    test('durations and instants', () {
      expect(parseIsoDuration('PT5M'), 300);
      expect(parseIsoDuration('PT1H0M0S'), 3600);
      expect(parseIsoDuration('-PT1H'), isNull);
      expect(parseIsoDuration('P99999D'), isNull);
      expect(parseIsoInstant('2026-12-02T06:00:00+01:00'), utc(2026, 12, 2, 5));
      expect(parseIsoInstant('2026-12-02T23:30:00Z'), utc(2026, 12, 2, 23, 30));
      expect(parseIsoInstant('2026-12-02T07:10:00+05:30'), utc(2026, 12, 2, 1, 40));
      expect(parseIsoInstant('not-a-date'), isNull);
    });
  });

  group('service', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('programme-test-'));
    tearDown(() => tmp.deleteSync(recursive: true));

    final wdr5 = rb('WDR 5', 'https://wdr-wdr5-live.icecast.wdr.de/wdr/wdr5/live/mp3/128/stream.mp3', uuid: 'wdr5-uuid');
    const wdrUrl = 'https://dewdr.radiodns.ard.de/radiodns/spi/3.1/id/dewdr.radiodns.ard.de/ebu410dewdr/';

    test('fetches D-1 and D, filters to the local day, caches, source line', () async {
      var now = utc(2026, 12, 2, 13, 10);
      final http = FakeProgrammeHttp({
        '${wdrUrl}20261202_PI.xml': () => ProgrammeHttpResponse(200, fixture('spi_PI_ard_wdr5_20261202.xml')),
      });
      final cache = ProgrammeCache('${tmp.path}/programme_cache.json', clock: () => now);
      final svc = ProgrammeService(cache: cache, http: http, zone: berlin, clock: () => now);
      final g = await svc.load(wdr5, from: DateTime.utc(2026, 12, 2));
      expect(g.state, ProgrammeGuideState.ok);
      expect(g.source!.label, 'ARD (WDR)');
      expect(http.requests.map((u) => u.toString()), containsAll(['${wdrUrl}20261201_PI.xml', '${wdrUrl}20261202_PI.xml']));
      expect(http.hostSets.first, contains('dewdr.radiodns.ard.de'));
      expect(g.items.every((i) => i.stationUuid == 'wdr5-uuid'), isTrue);
      expect(File('${tmp.path}/programme_cache.json').statSync().mode & 0x1ff, 0x180);

      // second load: cache only
      http.requests.clear();
      final again = await svc.load(wdr5, from: DateTime.utc(2026, 12, 2));
      expect(http.requests, isEmpty);
      expect(again.items.length, g.items.length);

      // a fresh service reads the file cache
      final svc2 = ProgrammeService(cache: ProgrammeCache('${tmp.path}/programme_cache.json', clock: () => now),
          http: http, zone: berlin, clock: () => now);
      expect((await svc2.load(wdr5, from: DateTime.utc(2026, 12, 2))).items.length, g.items.length);
      expect(http.requests, isEmpty);

      // today's file expires after 30 minutes, refresh bypasses the cache
      now += 31 * 60;
      await svc.load(wdr5, from: DateTime.utc(2026, 12, 2));
      expect(http.requests.map((u) => u.toString()), contains('${wdrUrl}20261202_PI.xml'));
      http.requests.clear();
      await svc.load(wdr5, from: DateTime.utc(2026, 12, 2), refresh: true);
      expect(http.requests, hasLength(2));
    });

    test('404 for every file is empty, HTTP 500 is an error, DOCTYPE 404 bodies are not parsed', () async {
      final now = utc(2026, 12, 2, 13);
      final http = FakeProgrammeHttp({
        '${wdrUrl}20261202_PI.xml': () => const ProgrammeHttpResponse(500, 'boom'),
        '${wdrUrl}20261201_PI.xml': () => const ProgrammeHttpResponse(500, 'boom'),
      });
      final svc = ProgrammeService(cache: ProgrammeCache(null, clock: () => now), http: http, zone: berlin, clock: () => now);
      expect((await svc.load(wdr5, from: DateTime.utc(2026, 12, 2))).state, ProgrammeGuideState.error);
      final empty = await svc.load(wdr5, from: DateTime.utc(2026, 12, 4));
      expect(empty.state, ProgrammeGuideState.empty);
      expect(svc.guideDays(empty.source!), hasLength(7));
    });

    test('no guide for an unmatched station; days outside the provider range are not fetched', () async {
      final now = utc(2026, 12, 2, 13);
      final http = FakeProgrammeHttp({});
      final svc = ProgrammeService(cache: ProgrammeCache(null, clock: () => now), http: http, zone: berlin, clock: () => now);
      expect((await svc.load(rb('Nowhere FM', 'https://nowhere.example/x.mp3'), from: DateTime.utc(2026, 12, 2))).state,
          ProgrammeGuideState.noGuide);
      await svc.load(wdr5, from: DateTime.utc(2026, 12, 20));
      expect(http.requests, isEmpty);
    });

    test('fetch budget and per-host concurrency are bounded', () async {
      final now = utc(2026, 12, 2, 13);
      final http = FakeProgrammeHttp({})..delay = const Duration(milliseconds: 20);
      final svc = ProgrammeService(cache: ProgrammeCache(null, clock: () => now), http: http, zone: berlin, clock: () => now);
      final budget = ProgrammeFetchBudget(5);
      final stations = [
        for (final s in registry.stations.where((s) => s.providerId == 'ard_spi').take(6))
          rb(s.displayName, 'https://example.org/none.mp3', cc: 'DE', uuid: s.key),
      ];
      await Future.wait([
        for (final st in stations) svc.load(st, from: DateTime.utc(2026, 12, 2), to: DateTime.utc(2026, 12, 4), budget: budget),
      ]);
      expect(http.requests.length, 5);
      expect(http.maxActive, lessThanOrEqualTo(maxProgrammeRequestsPerHost));
    });

    test('cache caps: at most 64 stations, oldest dropped', () {
      var now = 1000000;
      final path = '${tmp.path}/c.json';
      final cache = ProgrammeCache(path, clock: () => now);
      for (var i = 0; i < 70; i++) {
        now++;
        cache.put('s$i', '2026-12-02', ok: true, items: const [], ttl: 3600);
      }
      cache.flush();
      final root = jsonDecode(File(path).readAsStringSync()) as Map;
      final keys = (root['stations'] as Map).keys;
      expect(keys.length, maxProgrammeCacheStations);
      expect(keys, isNot(contains('s0')));
      expect(keys, contains('s69'));
    });

    test('a hostile cache file is ignored', () {
      final path = '${tmp.path}/c.json';
      File(path).writeAsStringSync('{"version":1,"stations":{"a":{"used":1,"files":{"d":{"fetched_at":1,"ttl":999999999,"items":[]}}}}}');
      expect(ProgrammeCache(path, clock: () => 2).get('a', 'd'), isNull);
      File(path).writeAsStringSync('not json');
      expect(ProgrammeCache(path, clock: () => 2).get('a', 'd'), isNull);
    });
  });

  group('phase 2 providers', () {
    int utc(int y, int m, int d, int h, [int mi = 0]) => DateTime.utc(y, m, d, h, mi).millisecondsSinceEpoch ~/ 1000;

    test('Sveriges Radio: SPI 3.3 namespace, UTC-day files, unsorted', () {
      final f = parseSpiProgrammes(fixture('spi_PI_sr_p1_20261203.xml'), registry: registry, provider: 'sr_spi');
      expect(f.status, ProgrammeFileStatus.ok);
      expect(f.items, hasLength(5));
      for (var i = 1; i < f.items.length; i++) {
        expect(f.items[i].startUtc, greaterThanOrEqualTo(f.items[i - 1].startUtc));
      }
      // the file is not sorted (it starts with the 23:00Z news); the result is
      final ekot = f.items.firstWhere((it) => it.title == 'Ekot senaste nytt');
      expect(ekot.startUtc, utc(2026, 12, 3, 23));
      final p1 = registry.byKey['sr_p1']!;
      final src = ProgrammeSource.registry(p1, registry.providers[p1.providerId]!);
      expect(src.urlFor(DateTime.utc(2026, 12, 3)).toString(), 'https://spi.playsr.com/radiodns/spi/3.1/132/20261203_PI.xml');
      expect(src.label, 'Sveriges Radio');
      expect(src.fileZone.offsetSeconds(utc(2026, 12, 3, 0)), 0);
    });

    test('ABC: the station\'s own airings inside the local day, URL in UTC', () {
      final rn = registry.byKey['abc_rn']!;
      final src = ProgrammeSource.registry(rn, registry.providers[rn.providerId]!);
      final url = src.urlFor(DateTime.utc(2026, 12, 3))!;
      expect(url.queryParameters['service'], 'rn');
      expect(url.queryParameters['from'], '2026-12-02T13:00:00'); // Sydney is UTC+11 in December
      expect(url.queryParameters['to'], '2026-12-03T13:00:00');
      expect(url.queryParameters['offset'], '0');
      final f = parseProgrammeResponse(src, ProgrammeHttpResponse(200, fixture('abc_au_rn_20261203.json')),
          registry: registry, url: url);
      expect(f.status, ProgrammeFileStatus.ok);
      expect(f.items, isNotEmpty);
      for (final it in f.items) {
        expect(it.startUtc, inInclusiveRange(utc(2026, 12, 2, 13), utc(2026, 12, 3, 13) - 1));
        expect(it.id, startsWith('abc:'));
      }
      expect({for (final it in f.items) '${it.startUtc}|${it.title}'}.length, f.items.length);
      final speaking = f.items.firstWhere((it) => it.title == 'Speaking Out');
      expect(speaking.startUtc, utc(2026, 12, 2, 17));
      expect(speaking.genres, isA<List<String>>());
      // another state variant gets nothing from RN's own airings
      final wa = parseAbcAu(fixture('abc_au_rn_20261203.json'),
          registry: registry, serviceId: 'RN_nowhere', fromUtc: utc(2026, 12, 2, 13), toUtc: utc(2026, 12, 3, 13));
      expect(wa.items, isEmpty);
      expect(parseAbcAu('{"total":0,"offset":0,"count":0,"items":[]}',
          registry: registry, serviceId: 'RN', fromUtc: 0, toUtc: 1).items, isEmpty);
      expect(parseAbcAu('<!DOCTYPE html>', registry: registry, serviceId: 'RN', fromUtc: 0, toUtc: 1).status,
          ProgrammeFileStatus.error);
    });

    test('NPR Composer: wall clock in the station zone, start_utc ignored, midnight end', () {
      final kunc = registry.byKey['npr_kunc']!;
      final src = ProgrammeSource.registry(kunc, registry.providers[kunc.providerId]!);
      final url = src.urlFor(DateTime.utc(2026, 12, 3))!;
      expect(url.toString(), 'https://api.composer.nprstations.org/v1/widget/50e742a4e1c8e204c0dcca8a/day?date=2026-12-03&format=json');
      expect(src.label, '${kunc.displayName} via NPR Composer');
      final f = parseProgrammeResponse(src, ProgrammeHttpResponse(200, fixture('npr_composer_kunc_20261203.json')),
          registry: registry, url: url);
      expect(f.status, ProgrammeFileStatus.ok);
      expect(f.items, hasLength(4));
      // 00:00 Mountain Standard Time = 07:00 UTC (not 05:00 from the "GMT-0500 (EST)" label)
      expect(f.items.first.title, 'BBC World Service');
      expect(f.items.first.startUtc, utc(2026, 12, 3, 7));
      expect(f.items.first.endUtc, utc(2026, 12, 3, 11));
      expect(f.items.first.id, startsWith('composer:50e742a4e1c8e204c0dcca8a:'));
      // the last one ends at 00:00 = the next day
      expect(f.items.last.endUtc, utc(2026, 12, 4, 7));
      expect(f.items.first.genres, isA<List<String>>());
    });

    test('ABC pages through offset until total', () async {
      final rn = registry.byKey['abc_rn']!;
      final requests = <Uri>[];
      final http = _PagedHttp(requests);
      final svc = ProgrammeService(
        cache: ProgrammeCache(null),
        http: http,
        zone: const FixedOffsetZone(11 * 3600, 'Australia/Sydney'),
        clock: () => utc(2026, 12, 3, 1),
      );
      final st = RadioStation(uuid: 'rn', name: 'ABC Radio National', streamUrl: 'https://example.org/rn', countryCode: 'AU');
      final src = ProgrammeSource.registry(rn, registry.providers[rn.providerId]!);
      final g = await svc.load(st, from: DateTime.utc(2026, 12, 3), source: src);
      expect(requests.map((u) => u.queryParameters['offset']).toSet(), containsAll(['0', '1']));
      expect(g.items.map((i) => i.title), containsAll(['Page one', 'Page two']));
    });

    test('ABC paging: no offset in the template reads one page; a failed page 2 keeps page 1', () async {
      final rn = registry.byKey['abc_rn']!;
      final base = registry.providers[rn.providerId]!;
      ProgrammeService svc(ProgrammeHttpClient http) => ProgrammeService(
        cache: ProgrammeCache(null),
        http: http,
        zone: const FixedOffsetZone(11 * 3600, 'Australia/Sydney'),
        clock: () => utc(2026, 12, 3, 1),
      );
      final st = RadioStation(uuid: 'rn', name: 'ABC Radio National', streamUrl: 'https://example.org/rn', countryCode: 'AU');

      // a template without offset=: the next page would be the same URL
      final noOffset = ProgrammeProviderInfo(
        id: base.id, type: base.type, label: base.label, hosts: base.hosts, //
        urlTemplate: base.urlTemplate.replaceFirst('&offset={offset}', ''),
        fileTimezone: base.fileTimezone, daysAhead: base.daysAhead, daysBack: base.daysBack,
      );
      final r1 = <Uri>[];
      final g1 = await svc(_PagedHttp(r1)).load(st, from: DateTime.utc(2026, 12, 3), source: ProgrammeSource.registry(rn, noOffset));
      expect(r1.length, lessThanOrEqualTo(2)); // one per file day, never the same page again
      expect(r1.toSet().length, r1.length);
      expect(g1.items.map((i) => i.title), contains('Page one'));

      final r2 = <Uri>[];
      final g2 = await svc(_PagedHttp(r2, failPage2: true))
          .load(st, from: DateTime.utc(2026, 12, 3), source: ProgrammeSource.registry(rn, base));
      expect(g2.items.map((i) => i.title), contains('Page one'));
      expect(g2.state, ProgrammeGuideState.ok);
    });

    test('agy r3 #1: ABC state variants sharing one URL keep their own airings (in parallel)', () async {
      // July: Sydney and Brisbane are both UTC+10, so RN and RN Qld ask the same URL
      final rn = registry.byKey['abc_rn']!, qld = registry.byKey['abc_rn_qld']!;
      final day = DateTime.utc(2026, 7, 3);
      final sRn = ProgrammeSource.registry(rn, registry.providers[rn.providerId]!);
      final sQld = ProgrammeSource.registry(qld, registry.providers[qld.providerId]!);
      expect(sRn.urlFor(day), sQld.urlFor(day));
      final http = _TwoServicesHttp();
      final svc = ProgrammeService(
        cache: ProgrammeCache(null),
        http: http,
        zone: const FixedOffsetZone(10 * 3600, 'Australia/Sydney'),
        clock: () => utc(2026, 7, 3, 1),
      );
      RadioStation st(String id) => RadioStation(uuid: id, name: id, streamUrl: 'https://example.org/$id', countryCode: 'AU');
      final both = await Future.wait([
        svc.load(st('rn'), from: day, source: sRn),
        svc.load(st('qld'), from: day, source: sQld),
      ]);
      expect(both[0].items.map((i) => i.title).toSet(), {'Sydney show'});
      expect(both[1].items.map((i) => i.title).toSet(), {'Brisbane show'});
    });

    test('agy r3 #2: NPR Composer 24:00 is the next local midnight, 24:30 is refused', () {
      final denver = ianaZoneByName('America/Denver')!;
      String body(String date, String s, String e) => jsonEncode({
        'onToday': [
          {'_id': 'a', 'date': date, 'start_time': s, 'end_time': e, 'program': {'name': 'Late show'}},
        ],
      });
      List<ProgrammeItem> parse(String date, String s, String e) =>
          parseNprComposer(body(date, s, e), registry: registry, ucs: 'u', date: date, zone: denver).items;
      // spring forward (8 Mar 2026, 23 h): 23:00 MDT = 05:00Z, midnight = 06:00Z
      var it = parse('2026-03-08', '23:00', '24:00').single;
      expect(it.startUtc, utc(2026, 3, 9, 5));
      expect(it.endUtc, utc(2026, 3, 9, 6));
      // fall back (1 Nov 2026, 25 h): 23:00 MST = 06:00Z, midnight = 07:00Z
      it = parse('2026-11-01', '23:00', '24:00').single;
      expect(it.startUtc, utc(2026, 11, 2, 6));
      expect(it.endUtc, utc(2026, 11, 2, 7));
      expect(parse('2026-12-03', '23:00', '24:30'), isEmpty);
      expect(parse('2026-12-03', '23:00', '25:00'), isEmpty);
    });
  });
}

class _PagedHttp implements ProgrammeHttpClient {
  _PagedHttp(this.requests, {this.failPage2 = false});
  final List<Uri> requests;
  final bool failPage2;

  @override
  Future<ProgrammeHttpResponse> get(Uri uri, {required Set<String> allowedHosts}) async {
    if (!programmeUrlAllowed(uri, allowedHosts)) throw const ProgrammeFetchException('blocked');
    requests.add(uri);
    final from = parseIsoInstant(uri.queryParameters['from'])!;
    final offset = int.parse(uri.queryParameters['offset'] ?? '0');
    if (failPage2 && offset > 0) throw const ProgrammeFetchException('timeout');
    String item(String title, int start) => jsonEncode({
      'arid': 'x$offset',
      'title': title,
      'live': [
        {
          'start': DateTime.fromMillisecondsSinceEpoch(start * 1000, isUtc: true).toIso8601String().replaceFirst('.000Z', '+0000'),
          'duration_seconds': 1800,
          'outlets': [
            {'partof_service': {'service_id': 'RN'}},
          ],
        },
      ],
    });
    final body = offset == 0
        ? '{"total":2,"offset":0,"count":1,"items":[${item('Page one', from + 3600)}]}'
        : '{"total":2,"offset":1,"count":1,"items":[${item('Page two', from + 7200)}]}';
    return ProgrammeHttpResponse(200, body);
  }
}

/// One ABC answer with an RN (Sydney) and an RN_qld (Brisbane) airing; slow, so both loads
/// are in flight at the same time.
class _TwoServicesHttp implements ProgrammeHttpClient {
  int calls = 0;

  @override
  Future<ProgrammeHttpResponse> get(Uri uri, {required Set<String> allowedHosts}) async {
    calls++;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final from = parseIsoInstant(uri.queryParameters['from'])!;
    String airing(String sid, int start) => jsonEncode({
      'start': DateTime.fromMillisecondsSinceEpoch(start * 1000, isUtc: true).toIso8601String().replaceFirst('.000Z', '+0000'),
      'duration_seconds': 1800,
      'outlets': [
        {'partof_service': {'service_id': sid}},
      ],
    });
    final body = '{"total":2,"offset":0,"count":2,"items":['
        '{"arid":"s","title":"Sydney show","live":[${airing('RN', from + 3600)}]},'
        '{"arid":"b","title":"Brisbane show","live":[${airing('RN_qld', from + 7200)}]}]}';
    return ProgrammeHttpResponse(200, body);
  }
}
