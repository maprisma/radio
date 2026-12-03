import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:test/test.dart';

String fixture(String name) => File('test/fixtures/programme/$name').readAsStringSync();

class RouteHttp implements ProgrammeHttpClient {
  RouteHttp(this.routes);
  final Map<String, String> routes;
  final List<Uri> requests = [];

  @override
  Future<ProgrammeHttpResponse> get(Uri uri, {required Set<String> allowedHosts}) async {
    if (!programmeUrlAllowed(uri, allowedHosts)) throw const ProgrammeFetchException('blocked');
    requests.add(uri);
    final body = routes[uri.toString()];
    return body == null ? const ProgrammeHttpResponse(404, '') : ProgrammeHttpResponse(200, body);
  }
}

void main() {
  const berlin = EuRuleZone(3600, 'Europe/Berlin');
  final registry = ProgrammeRegistry.builtIn;
  final known = buildKnownStations(registry);
  final index = ProgrammeStationIndex(known);
  final parser = ProgrammeRuleParser(index);
  // Wed 2 Dec 2026 12:00 Berlin
  final now = DateTime.utc(2026, 12, 2, 11).millisecondsSinceEpoch ~/ 1000;
  const dlf = 'https://rdns.deutschlandradio.de/radiodns/spi/3.1/dab/de0/10bc/d210/0/';
  const wdr5 = 'https://dewdr.radiodns.ard.de/radiodns/spi/3.1/id/dewdr.radiodns.ard.de/ebu410dewdr/';

  ProgrammeService service(RouteHttp http) =>
      ProgrammeService(cache: ProgrammeCache(null, clock: () => now), http: http, zone: berlin, clock: () => now);

  ResolvedProgrammeRequest req(String text) {
    final p = parser.parse(text, now: now, zone: berlin);
    return resolveProgrammeIntent(p.intent, now: now, zone: berlin, index: index, parsed: p);
  }

  test('named station, evening window: only programmes overlapping 18-23', () async {
    final http = RouteHttp({'${dlf}20261202_PI.xml': fixture('spi_PI_dlf_20261202.xml')});
    final r = req('Was läuft heute Abend im Deutschlandfunk?');
    final scope = programmeSearchScope(r, known, userCountry: 'DE');
    expect(scope.map((k) => k.key), ['dlf']);
    final res = await searchProgrammes(request: r, service: service(http), scope: scope);
    expect(res.hits.map((h) => h.item.title), ['Musikforum']); // 23:57 is after the window
    expect(res.hits.first.sourceLabel, 'Deutschlandradio');
  });

  test('topic search: keywords or genres, finished programmes skipped', () async {
    final http = RouteHttp({
      '${dlf}20261202_PI.xml': fixture('spi_PI_dlf_20261202.xml'),
      '${wdr5}20261202_PI.xml': fixture('spi_PI_ard_wdr5_20261202.xml'),
    });
    final r = req('Wissenschaftssendungen heute');
    expect(r.genres, contains('science'));
    final scope = [for (final k in known) if (k.key == 'dlf' || k.key == 'wdr_5') k];
    final progress = <(int, int)>[];
    final res = await searchProgrammes(request: r, service: service(http), scope: scope, onProgress: (d, t) => progress.add((d, t)));
    final titles = res.hits.map((h) => h.item.title).toList();
    expect(titles, contains('WDR 5 Quarks - Wissenschaft und mehr'));
    expect(titles, contains('Wissen aktuell'));
    expect(titles, isNot(contains('Deutschlandfunk Radionacht'))); // over at 06:00
    expect(progress.last, (2, 2));
  });

  test('scope without names: favorites + registry stations of the user country', () {
    final r = req('Jazz am Wochenende');
    final fav = RadioStation(uuid: 'f', name: 'Ö1', streamUrl: 'https://orf-live.ors-shoutcast.at/oe1-q2a', countryCode: 'AT');
    final ks = buildKnownStations(registry, favorites: [fav]);
    final scope = programmeSearchScope(r, ks, userCountry: 'NL');
    final countries = scope.map((k) => k.registry?.country).toSet();
    expect(countries, containsAll(['NL', 'AT']));
    expect(countries, isNot(contains('GB')));
    expect(scope.first.key, 'orf_oe1');
  });

  test('the fetch budget caps an Ask at 60 files', () async {
    final http = RouteHttp({});
    final r = req('Jazz in den nächsten 7 Tagen');
    final scope = programmeSearchScope(r, known, userCountry: 'DE');
    expect(scope.length, greaterThan(60));
    final res = await searchProgrammes(request: r, service: service(http), scope: scope);
    expect(http.requests.length, lessThanOrEqualTo(maxProgrammeFetchesPerAsk));
    expect(res.incomplete, isTrue);
  });

  test('7-day search keeps the last days of a station with 80 programmes a day', () async {
    // 18-minute programmes all day, D−1 .. D+6 (8 files, 640 items)
    String day(int y, int m, int d) {
      final b = StringBuffer('<?xml version="1.0" encoding="UTF-8"?><epg xmlns="http://www.worlddab.org/schemas/spi/31"><schedule>');
      final start = DateTime.utc(y, m, d).subtract(const Duration(hours: 1));
      for (var i = 0; i < 80; i++) {
        final t = start.add(Duration(minutes: 18 * i));
        final iso = '${t.toIso8601String().substring(0, 19)}Z';
        b.write('<programme id="crid://x/$y$m$d-$i" shortId="$i"><mediumName><![CDATA[Jazz $d.$m. $i]]></mediumName>'
            '<location><time time="$iso" duration="PT18M"/></location></programme>');
      }
      b.write('</schedule></epg>');
      return b.toString();
    }

    final routes = <String, String>{};
    for (var i = -1; i <= 6; i++) {
      final d = DateTime.utc(2026, 12, 2 + i);
      final key = '${d.year}${d.month.toString().padLeft(2, '0')}${d.day.toString().padLeft(2, '0')}';
      routes['$dlf${key}_PI.xml'] = day(d.year, d.month, d.day);
    }
    final http = RouteHttp(routes);
    final st = buildSeedStations().firstWhere((s) => s.uuid == 'seed-dlf-de');
    final g = await service(http).load(st, from: DateTime.utc(2026, 12, 2), to: DateTime.utc(2026, 12, 8));
    // Deutschlandradio publishes 5 days ahead: D−1 .. D+5 = 7 files, 560 programmes
    expect(http.requests, hasLength(7));
    expect(g.items.length, greaterThan(maxProgrammesPerFile));
    expect(localDayOf(g.items.last.startUtc, berlin), DateTime.utc(2026, 12, 7));
    expect(g.items.first.endUtc, greaterThan(localDayStart(DateTime.utc(2026, 12, 2), berlin)));
  });

  test('a station named twice is searched once', () {
    final r = req('Was läuft heute Abend im Deutschlandfunk oder im DLF?');
    final twice = ResolvedProgrammeRequest(intent: r.intent, stationMatches: [
      for (final k in known)
        if (k.key == 'dlf') [k],
      for (final k in known)
        if (k.key == 'dlf') [k],
    ]);
    expect(programmeSearchScope(twice, known, userCountry: 'DE').map((k) => k.key), ['dlf']);
  });

  test('night window crosses midnight once', () {
    final r = req('Was läuft heute Nacht im Deutschlandfunk?');
    final iv = programmeSearchIntervals(r, dayFrom: r.dayFrom!, dayTo: r.dayTo!, zone: berlin);
    expect(iv, hasLength(1));
    expect(iv.single.$2 - iv.single.$1, 7 * 3600);
  });

  group('Pass-2 rank pool: no favorites for agents', () {
    final dlfSeed = buildSeedStations().firstWhere((s) => s.uuid == 'seed-dlf-de');
    // a registry station played from a favorite with a private nickname
    final dlfFav = RadioStation(
      uuid: dlfSeed.uuid,
      name: dlfSeed.name,
      streamUrl: dlfSeed.streamUrl,
      homepage: dlfSeed.homepage,
      countryCode: 'DE',
      customName: 'Mom Kitchen Radio',
    );
    // an AzuraCast stream saved as a favorite (no registry entry), with a private nickname
    final azura = RadioStation(
      uuid: 'fav-azura-1',
      name: 'Hilltop Community FM',
      streamUrl: 'https://radio.hilltop.example/listen/hilltop/radio.mp3',
      countryCode: 'NL',
      customName: 'Grandma Garden Stream',
    );
    final ks = buildKnownStations(registry, favorites: [dlfFav, azura]);
    final dlfKnown = ks.firstWhere((k) => k.registry != null && k.station?.uuid == dlfSeed.uuid);
    final azuraKnown = ks.firstWhere((k) => k.key == 'fav:fav-azura-1');
    final foreign = ks.firstWhere((k) => k.registry != null && k.registry!.country.toUpperCase() != 'DE');
    ProgrammeHit hit(KnownStation k, int i) => ProgrammeHit(
      item: ProgrammeItem(
        id: '${k.key}-$i',
        stationUuid: k.station?.uuid ?? 'registry:${k.key}',
        startUtc: 1796220000 + i * 1800,
        endUtc: 1796221800 + i * 1800,
        title: 'Show $i',
        provider: 'test',
      ),
      station: k,
      sourceLabel: 'test',
    );
    final hits = [
      for (var i = 0; i < 20; i++) hit(azuraKnown, i),
      for (var i = 0; i < 20; i++) hit(dlfKnown, i),
      for (var i = 0; i < 20; i++) hit(foreign, i),
    ];

    test('an AzuraCast favorite with a nickname never reaches an agent, even when named', () {
      expect(azuraKnown.registry, isNull);
      final pool = programmeRankPool(hits, withFavorites: false, stationsNamed: true, localeCountry: 'DE');
      expect(pool.any((h) => h.station.key.startsWith('fav:')), isFalse);
      expect(pool, hasLength(40));
      final lines = [for (final h in pool) programmeRankLine(h, berlin)].join('\n');
      expect(lines, isNot(contains('Grandma Garden Stream')));
      expect(lines, isNot(contains('Hilltop Community FM')));
      expect(lines, isNot(contains('Mom Kitchen Radio')));
      expect(lines, contains(dlfKnown.registry!.displayName));
      // a local model server with confirmed favorites gets every hit
      expect(programmeRankPool(hits, withFavorites: true, stationsNamed: true, localeCountry: 'DE'), hasLength(60));
    });

    test('no station named: locale-country registry stations only; unknown locale: nothing (ranked locally)', () {
      final de = programmeRankPool(hits, withFavorites: false, stationsNamed: false, localeCountry: 'de');
      expect(de, hasLength(20));
      expect(de.every((h) => h.station.registry?.country.toUpperCase() == 'DE'), isTrue);
      expect(programmeRankPool(hits, withFavorites: false, stationsNamed: false, localeCountry: ''), isEmpty);
    });
  });
}
