import 'dart:io';
import 'dart:typed_data';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

Uint8List _fakePng(int width, int height) {
  final out = Uint8List(24);
  const sig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  out.setRange(0, 8, sig);
  // IHDR length = 13
  out[11] = 13;
  // "IHDR"
  out[12] = 0x49;
  out[13] = 0x48;
  out[14] = 0x44;
  out[15] = 0x52;
  final bd = ByteData.sublistView(out, 16, 24);
  bd.setUint32(0, width);
  bd.setUint32(4, height);
  return out;
}

Uint8List _fakeJpeg(int width, int height, {int sofMarker = 0xC0}) {
  // SOI (2) + APP0 (18) + SOF (11) + EOI (2) = 33 bytes (>= 24)
  final out = Uint8List(33);
  var i = 0;
  // SOI
  out[i++] = 0xFF;
  out[i++] = 0xD8;
  // APP0 segment (length = 16 bytes including length field)
  out[i++] = 0xFF;
  out[i++] = 0xE0;
  out[i++] = 0x00;
  out[i++] = 0x10;
  i += 14; // zero-padded APP0 payload
  // SOF marker (length = 9 bytes including length field)
  out[i++] = 0xFF;
  out[i++] = sofMarker;
  out[i++] = 0x00;
  out[i++] = 0x09;
  out[i++] = 8; // precision
  out[i++] = (height >> 8) & 0xFF;
  out[i++] = height & 0xFF;
  out[i++] = (width >> 8) & 0xFF;
  out[i++] = width & 0xFF;
  out[i++] = 3; // components
  out[i++] = 0;
  // EOI
  out[i++] = 0xFF;
  out[i++] = 0xD9;
  return out;
}

void main() {
  group('URL safety', () {
    test('allows valid http and https URLs', () {
      expect(
        isSafeStreamUrl('https://stream.radioparadise.com/aac-320'),
        isTrue,
      );
      expect(
        isSafeStreamUrl('http://ice1.somafm.com:80/groovesalad-128-mp3'),
        isTrue,
      );
      expect(isSafeStreamUrl('https://1.1.1.1/stream.mp3'), isTrue);
      expect(
        isSafeStreamUrl('https://[2606:4700:4700::1111]/stream.mp3'),
        isTrue,
      );
    });

    test('blocks non-http schemes, empty hosts, and control characters', () {
      expect(isSafeStreamUrl('file:///etc/passwd'), isFalse);
      expect(isSafeStreamUrl('avdevice://alsa'), isFalse);
      expect(isSafeStreamUrl('javascript:alert(1)'), isFalse);
      expect(isSafeStreamUrl('https://'), isFalse);
      expect(isSafeStreamUrl('https://example.com/a\nb'), isFalse);
      expect(isSafeStreamUrl('https://example.com/a b'), isFalse);
      expect(isSafeStreamUrl(''), isFalse);
    });

    test('blocks loopback, LAN, localhost, .local, IPv4-mapped IPv6, and leading dash', () {
      const blocked = [
        // Leading dash (argument injection guard)
        '-https://example.com/stream',
        '--idle=yes',
        '-o',
        // Localhost & mDNS .local
        'http://localhost/stream',
        'http://localhost:8000/live.mp3',
        'http://localhost./stream',
        'http://radio.localhost/stream',
        'http://nas.local/stream.mp3',
        'https://SPEAKER.LOCAL./stream',
        // Loopback & unspecified IPv4/IPv6
        'http://127.0.0.1/stream',
        'http://127.255.255.254:8080/live',
        'http://0.0.0.0/stream',
        'http://[::1]/stream',
        'http://[::]/stream',
        // RFC1918 LAN, CGNAT, link-local / cloud metadata, multicast
        'http://10.0.0.1/stream',
        'http://172.16.0.1/stream',
        'http://172.31.255.254/stream',
        'http://192.168.1.42/stream',
        'http://100.64.0.1/stream',
        'http://169.254.169.254/latest/meta-data/',
        'http://224.0.0.1/stream',
        // IPv6 ULA & link-local
        'http://[fc00::1]/stream',
        'http://[fd12:3456:789a::1]/stream',
        'http://[fe80::1]/stream',
        // IPv4-mapped IPv6 targeting loopback/LAN/metadata
        'http://[::ffff:127.0.0.1]/stream',
        'http://2130706433/stream',
        'http://127.1/stream',
        'http://0x7f.0.0.1/stream',
        'http://0177.0.0.1/stream',
        'http://[::ffff:10.0.0.1]/stream',
        'http://[::ffff:192.168.1.1]/stream',
        'http://[::ffff:169.254.169.254]/latest/meta-data/',
      ];
      for (final url in blocked) {
        expect(isSafeStreamUrl(url), isFalse, reason: 'Expected blocked: $url');
      }
    });
  });

  group('Categories & search normalization', () {
    test('normalizes tags into bitmasks without false positives', () {
      final jazzMask = computeCategoryMask(['Smooth Jazz', 'Bossa Nova']);
      expect(jazzMask & RadioCategory.jazz.bit, isNonZero);

      final classicRockMask = computeCategoryMask(['classic rock', '70s']);
      expect(classicRockMask & RadioCategory.rock.bit, isNonZero);
      expect(classicRockMask & RadioCategory.classical.bit, isZero);

      final newsMask = computeCategoryMask(['Nachrichten', 'Public Radio']);
      expect(newsMask & RadioCategory.news.bit, isNonZero);
    });

    test('folds European diacritics for search', () {
      expect(normalizeSearchText('Zürich'), 'zurich');
      expect(normalizeSearchText('São Paulo'), 'sao paulo');
      expect(normalizeSearchText('München Straße'), 'munchen strasse');
      expect(normalizeSearchText('Łódź'), 'lodz');
    });

    test('filters by category and multi-token accent-folded query', () {
      final stations = buildSeedStations();
      final jazz = filterStations(
        stations,
        const StationFilterState(category: RadioCategory.jazz),
      );
      expect(jazz, isNotEmpty);
      expect(jazz.every((s) => s.matchesCategory(RadioCategory.jazz)), isTrue);

      final swiss = filterStations(
        stations,
        const StationFilterState(
          category: RadioCategory.jazz,
          query: 'swiss basel',
        ),
      );
      expect(swiss.map((s) => s.uuid), contains('seed-swissjazz-ch'));
    });
  });

  group('GlobeCamera math', () {
    test(
      'round-trips project -> unproject across continents and camera angles',
      () {
        final cameras = [
          const GlobeCamera(centerLatDeg: 0, centerLonDeg: 0, zoom: 1.0),
          const GlobeCamera(centerLatDeg: 48.0, centerLonDeg: 11.0, zoom: 1.8),
          const GlobeCamera(
            centerLatDeg: -33.0,
            centerLonDeg: 151.0,
            zoom: 2.5,
          ),
          const GlobeCamera(
            centerLatDeg: 35.0,
            centerLonDeg: -120.0,
            zoom: 1.2,
          ),
          const GlobeCamera(centerLatDeg: 10.0, centerLonDeg: 175.0, zoom: 1.5),
        ];
        final points = [
          (48.1351, 11.5820), // Munich
          (40.7128, -74.0060), // New York
          (-33.8688, 151.2093), // Sydney
          (35.6762, 139.6503), // Tokyo
          (-22.9068, -43.1729), // Rio
          (0.0, 0.0), // Equator / Prime Meridian
          (10.0, -179.0), // Near dateline
        ];

        for (final cam in cameras) {
          const cx = 400.0, cy = 300.0, r = 240.0;
          for (final (lat, lon) in points) {
            final projected = cam.project(lat, lon, cx: cx, cy: cy, radius: r);
            if (!projected.visible) continue;
            final back = cam.unproject(
              projected.dx,
              projected.dy,
              cx: cx,
              cy: cy,
              radius: r,
            );
            expect(back, isNotNull);
            expect(back!.$1, closeTo(lat, 1e-5));
            expect(
              GlobeCamera.shortestLonDelta(lon, back.$2).abs(),
              lessThan(1e-5),
            );
          }
        }
      },
    );

    test('unproject returns null outside sphere disk', () {
      const cam = GlobeCamera();
      expect(cam.unproject(0, 0, cx: 300, cy: 300, radius: 100), isNull);
    });

    test(
      'clusters nearby stations and resolves finer clusters at higher zoom',
      () {
        final stations = buildSeedStations();
        final zoomedOut = clusterStations(stations, zoom: 1.0);
        final zoomedIn = clusterStations(stations, zoom: 5.0);
        expect(zoomedOut.length, lessThanOrEqualTo(zoomedIn.length));
        final totalOut = zoomedOut.fold<int>(0, (sum, c) => sum + c.count);
        final totalIn = zoomedIn.fold<int>(0, (sum, c) => sum + c.count);
        expect(totalOut, stations.where((s) => s.hasValidGeo).length);
        expect(totalIn, totalOut);
      },
    );
  });

  group('FavoritesStore', () {
    late Directory tmp;
    late FavoritesStore store;
    final seeds = buildSeedStations();

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('maprisma-radio-test-');
      store = FavoritesStore(p.join(tmp.path, 'favorites.json'));
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('persists add, reorder, rename, search, remove, and undo', () {
      expect(store.add(seeds[0]), isTrue);
      expect(store.add(seeds[1]), isTrue);
      expect(store.add(seeds[2]), isTrue);
      expect(store.add(seeds[0]), isFalse); // no duplicates

      store.reorder(0, 3); // move item 0 to end
      expect(store.items.map((s) => s.uuid).toList(), [
        seeds[1].uuid,
        seeds[2].uuid,
        seeds[0].uuid,
      ]);

      store.rename(seeds[0].uuid, 'Morning News');
      expect(store.byUuid(seeds[0].uuid)?.displayName, 'Morning News');
      expect(store.search('morning').map((s) => s.uuid), [seeds[0].uuid]);

      // Reload from disk into a fresh instance
      final reloaded = FavoritesStore(store.filePath)..load();
      expect(reloaded.length, 3);
      expect(reloaded.items.last.displayName, 'Morning News');

      final removed = reloaded.remove(seeds[2].uuid);
      expect(removed, isNotNull);
      expect(reloaded.length, 2);

      reloaded.restoreAt(removed!.$1, removed.$2);
      expect(reloaded.length, 3);
      expect(reloaded.items[1].uuid, seeds[2].uuid);
    });
  });

  group('MpvRadioPlayer safety', () {
    test('rejects unsafe stream URLs without launching mpv', () async {
      final tmp = Directory.systemTemp.createTempSync('maprisma-radio-mpv-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final player = MpvRadioPlayer(socketPath: p.join(tmp.path, 'mpv.sock'));
      addTearDown(player.dispose);

      final bad = RadioStation(
        uuid: 'bad',
        name: 'Bad',
        streamUrl: 'file:///etc/passwd',
      );
      await player.play(bad);
      expect(player.snapshot.status, PlaybackStatus.error);
      expect(player.snapshot.errorMessage, contains('unsafe'));
    });
  });

  group('Continents & country estimation', () {
    test(
      'maps ISO country codes, splits Russia at 60°E, and handles Oceania',
      () {
        expect(continentForStation('DE', 52.5, 13.4), 'europe');
        expect(continentForStation(' ch ', null, null), 'europe');
        expect(continentForStation('US', 40.7, -74.0), 'north_america');
        expect(continentForStation('BR', -22.9, -43.2), 'south_america');
        expect(continentForStation('JP', 35.7, 139.7), 'asia');
        expect(continentForStation('ZA', -33.9, 18.4), 'africa');
        expect(continentForStation('AU', -33.9, 151.2), 'oceania');
        expect(continentForStation('NZ', -41.3, 174.8), 'oceania');
        expect(continentForStation('FJ', -17.8, 178.1), 'oceania');

        // Transcontinental Russia split around the Ural Mountains (60°E)
        expect(continentForStation('RU', 55.75, 37.62), 'europe'); // Moscow
        expect(continentForStation('RU', 56.84, 60.0), 'europe'); // Boundary
        expect(continentForStation('RU', 56.84, 60.1), 'asia'); // East of Urals
        expect(continentForStation('RU', 43.12, 131.89), 'asia'); // Vladivostok
        expect(continentForStation('RU', null, null), 'europe');
      },
    );

    test('falls back to coordinates when ISO code is missing or unknown', () {
      expect(continentForStation('', -33.86, 151.21), 'oceania'); // Sydney
      expect(continentForStation('', -17.7, -149.4), 'oceania'); // Tahiti
      expect(continentForStation('ZZ', 40.7, -74.0), 'north_america');
      expect(continentForStation('ZZ', -22.9, -43.2), 'south_america');
      expect(continentForStation('', 48.1, 11.6), 'europe');
      expect(continentForStation('', -1.3, 36.8), 'africa');
      expect(continentForStation('', 35.7, 139.7), 'asia');
      expect(continentForStation('', null, null), 'world');
    });

    test('estimatedCoordsForCountry is deterministic and bounded', () {
      final a1 = estimatedCoordsForCountry('DE', 'station-uuid-1');
      final a2 = estimatedCoordsForCountry('de', 'station-uuid-1');
      final b = estimatedCoordsForCountry('DE', 'station-uuid-2');
      expect(a1, isNotNull);
      expect(a1, equals(a2));
      expect(b, isNotNull);
      expect(a1, isNot(equals(b)));

      // Check bounds including antimeridian-adjacent countries
      for (final cc in const ['DE', 'US', 'AU', 'FJ', 'WS', 'TO']) {
        final est = estimatedCoordsForCountry(cc, 'seed-check-$cc');
        expect(est, isNotNull);
        expect(est!.$1, inInclusiveRange(-80.0, 80.0));
        expect(est.$2, inInclusiveRange(-180.0, 180.0));
      }
      expect(estimatedCoordsForCountry('ZZ', 'station-uuid-1'), isNull);
    });

    test(
      'filterStations scopes by continentId and lets global search override it',
      () {
        final stations = buildSeedStations();

        const europeFilter = StationFilterState(continentId: 'europe');
        expect(europeFilter.isActive, isTrue);
        final europe = filterStations(stations, europeFilter);
        expect(europe, isNotEmpty);
        expect(europe.every((s) => s.continent == 'europe'), isTrue);

        final oceania = filterStations(
          stations,
          const StationFilterState(continentId: 'oceania'),
        );
        expect(
          oceania.map((s) => s.uuid),
          containsAll([
            'seed-abc-classic-au',
            'seed-abc-jazz-au',
            'seed-rnz-nz',
          ]),
        );
        expect(oceania.every((s) => s.continent == 'oceania'), isTrue);

        // Global search must override continent scope so cross-continent results appear
        final globalSearch = filterStations(
          stations,
          const StationFilterState(continentId: 'europe', query: 'shonan'),
        );
        expect(globalSearch.map((s) => s.uuid), contains('seed-shonan-jp'));

        // Non-continent view ids do not activate continent filtering
        expect(
          const StationFilterState(continentId: 'world').isActive,
          isFalse,
        );
        expect(
          filterStations(
            stations,
            const StationFilterState(continentId: 'world'),
          ).length,
          stations.length,
        );
      },
    );
  });

  group('Web Mercator & OSM clustering', () {
    test('round-trips lonToNormX/latToNormY and normXToLon/normYToLat', () {
      const samples = [
        (0.0, 0.0),
        (48.1351, 11.5820),
        (40.7128, -74.0060),
        (-33.8688, 151.2093),
        (35.6762, 139.6503),
        (-22.9068, -43.1729),
        (80.0, 179.5),
        (-80.0, -179.5),
      ];
      for (final (lat, lon) in samples) {
        final nx = lonToNormX(lon);
        final ny = latToNormY(lat);
        expect(nx, inInclusiveRange(0.0, 1.0));
        expect(ny, inInclusiveRange(0.0, 1.0));
        expect(normYToLat(ny), closeTo(lat, 1e-6));
        expect(
          GlobeCamera.shortestLonDelta(lon, normXToLon(nx)).abs(),
          lessThan(1e-6),
        );
      }
      // Polar clamping
      expect(latToNormY(90.0), closeTo(0.0, 1e-12));
      expect(latToNormY(-90.0), closeTo(1.0, 1e-12));
    });

    test('clusterStationsForOsm preserves counts and splits at finer zoom', () {
      final stations = buildSeedStations();
      final validGeoCount = stations.where((s) => s.hasValidGeo).length;

      final coarse = clusterStationsForOsm(stations, zoom: 2.0);
      final mid = clusterStationsForOsm(stations, zoom: 5.0);
      final fine = clusterStationsForOsm(stations, zoom: 11.0);

      expect(coarse.fold<int>(0, (s, c) => s + c.count), validGeoCount);
      expect(mid.fold<int>(0, (s, c) => s + c.count), validGeoCount);
      expect(fine.fold<int>(0, (s, c) => s + c.count), validGeoCount);
      expect(coarse.length, lessThanOrEqualTo(mid.length));
      expect(mid.length, lessThanOrEqualTo(fine.length));

      // Single-station clusters retain exact station coordinates
      for (final cl in fine.where((c) => c.count == 1)) {
        expect(cl.lat, cl.primary.lat);
        expect(cl.lon, cl.primary.lon);
      }
    });
  });

  group('Map skins & tile cache security', () {
    test(
      'mapSkinFromId resolves allowlisted skins and theme-aware defaults',
      () {
        for (final skin in radioMapSkins) {
          expect(mapSkinFromId(skin.id, preferDark: true).id, skin.id);
          expect(mapSkinFromId(skin.id, preferDark: false).id, skin.id);
        }
        expect(mapSkinFromId(null, preferDark: true).id, 'dark');
        expect(mapSkinFromId(null, preferDark: false).id, 'light');
        expect(mapSkinFromId('nonexistent', preferDark: true).id, 'dark');
        expect(mapSkinFromId('../etc/passwd', preferDark: false).id, 'light');
      },
    );

    test('formatTileUrl wraps x and enforces z/y bounds', () {
      final osm = mapSkinById['osm']!;
      expect(
        formatTileUrl(osm.tileUrl, 3, 2, 5),
        'https://tile.openstreetmap.org/3/2/5.png',
      );
      // Wraps x modulo 2^z (both negative and >= 2^z)
      expect(
        formatTileUrl(osm.tileUrl, 3, -1, 4),
        'https://tile.openstreetmap.org/3/7/4.png',
      );
      expect(
        formatTileUrl(osm.tileUrl, 3, 10, 4),
        'https://tile.openstreetmap.org/3/2/4.png',
      );
      // Esri satellite uses {z}/{y}/{x} order
      final sat = mapSkinById['satellite']!;
      expect(
        formatTileUrl(sat.tileUrl, 4, 3, 6),
        'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/4/6/3',
      );

      expect(() => formatTileUrl(osm.tileUrl, -1, 0, 0), throwsRangeError);
      expect(() => formatTileUrl(osm.tileUrl, 20, 0, 0), throwsRangeError);
      expect(() => formatTileUrl(osm.tileUrl, 3, 0, -1), throwsRangeError);
      expect(() => formatTileUrl(osm.tileUrl, 3, 0, 8), throwsRangeError);
    });

    test('isValidTileImageBytes accepts normal PNG/JPEG and blocks decompression bombs', () {
      final okPng = _fakePng(256, 256);
      final maxPng = _fakePng(512, 512);
      final okJpeg = _fakeJpeg(256, 256);
      final progJpeg = _fakeJpeg(512, 512, sofMarker: 0xC2);

      expect(parseTileImageDimensions(okPng), (256, 256));
      expect(isValidTileImageBytes(okPng), isTrue);
      expect(isValidTileImageBytes(maxPng), isTrue);
      expect(parseTileImageDimensions(okJpeg), (256, 256));
      expect(isValidTileImageBytes(okJpeg), isTrue);
      expect(isValidTileImageBytes(progJpeg), isTrue);

      // PNG decompression bombs & zero dimensions
      expect(isValidTileImageBytes(_fakePng(513, 256)), isFalse);
      expect(isValidTileImageBytes(_fakePng(10000, 10000)), isFalse);
      expect(isValidTileImageBytes(_fakePng(0, 256)), isFalse);

      // JPEG decompression bombs & zero dimensions
      expect(isValidTileImageBytes(_fakeJpeg(513, 513)), isFalse);
      expect(isValidTileImageBytes(_fakeJpeg(65535, 65535)), isFalse);
      expect(isValidTileImageBytes(_fakeJpeg(256, 0)), isFalse);

      // Non-image, truncated, and oversized payloads
      expect(isValidTileImageBytes(Uint8List(10)), isFalse);
      expect(
        isValidTileImageBytes(
          Uint8List.fromList('<html><body>not a tile</body></html>'.codeUnits),
        ),
        isFalse,
      );
      final oversized = Uint8List(maxTileBytes + 1)..setRange(0, 24, okPng);
      expect(isValidTileImageBytes(oversized), isFalse);
    });

    test('MapTileCache rejects path traversal, invalid skins, symlinks, and corrupt tiles', () async {
      final tmp = Directory.systemTemp.createTempSync('maprisma-radio-tiles-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final cache = MapTileCache(cacheDir: tmp.path, allowNetwork: false);
      addTearDown(cache.dispose);

      // Rejects traversal and invalid skins/layers
      expect(
        () => cache.tilePath('../etc', 'base', 2, 1, 1),
        throwsArgumentError,
      );
      expect(
        () => cache.tilePath('dark/../../evil', 'base', 2, 1, 1),
        throwsArgumentError,
      );
      expect(() => cache.tilePath('', 'base', 2, 1, 1), throwsArgumentError);
      expect(
        () => cache.tilePath('osm', '../overlay', 2, 1, 1),
        throwsArgumentError,
      );
      expect(() => cache.tilePath('osm', 'base', 25, 0, 0), throwsRangeError);
      expect(() => cache.tilePath('osm', 'base', 2, 0, 4), throwsRangeError);

      // Hybrid shares satellite base cache and isolates label overlay
      final hybridBase = cache.tilePath('hybrid', 'base', 3, 2, 1);
      final satBase = cache.tilePath('satellite', 'base', 3, 2, 1);
      final hybridOverlay = cache.tilePath('hybrid', 'overlay', 3, 2, 1);
      expect(hybridBase, satBase);
      expect(hybridOverlay, contains('esri_places'));
      expect(
        cache.tilePath('light', 'overlay', 3, 2, 1),
        contains('esri_light_labels'),
      );
      expect(p.isWithin(tmp.path, hybridBase), isTrue);

      // Invalid skin via readCachedSync / fetchTile returns null cleanly
      expect(cache.readCachedSync('../etc', 'base', 2, 1, 1), isNull);
      expect(await cache.fetchTile('../etc', 'base', 2, 1, 1), isNull);

      // Valid cached PNG tile is served
      final validPath = cache.tilePath('dark', 'base', 2, 1, 1);
      Directory(p.dirname(validPath)).createSync(recursive: true);
      final validBytes = _fakePng(256, 256);
      File(validPath).writeAsBytesSync(validBytes);
      expect(cache.readCachedSync('dark', 'base', 2, 1, 1), equals(validBytes));
      expect(
        await cache.fetchTile('dark', 'base', 2, 1, 1),
        equals(validBytes),
      );

      // Decompression bomb on disk is rejected
      final bombPath = cache.tilePath('dark', 'base', 2, 2, 1);
      Directory(p.dirname(bombPath)).createSync(recursive: true);
      File(bombPath).writeAsBytesSync(_fakePng(4096, 4096));
      expect(cache.readCachedSync('dark', 'base', 2, 2, 1), isNull);

      // Symlink in tile cache is rejected
      final linkPath = cache.tilePath('dark', 'base', 2, 3, 1);
      Directory(p.dirname(linkPath)).createSync(recursive: true);
      Link(linkPath).createSync(validPath);
      expect(cache.readCachedSync('dark', 'base', 2, 3, 1), isNull);
    });

    test(
      'MapTileCache removes old CARTO tile folders, never via symlinks',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'maprisma-radio-legacy-',
        );
        addTearDown(() => tmp.deleteSync(recursive: true));
        final old = Directory(p.join(tmp.path, 'voyager', '2', '1'))
          ..createSync(recursive: true);
        File(p.join(old.path, '0.tile')).writeAsBytesSync([1]);
        final keep = Directory(p.join(tmp.path, 'osm', '2', '1'))
          ..createSync(recursive: true);
        File(p.join(keep.path, '0.tile')).writeAsBytesSync([1]);
        final outside = Directory(p.join(tmp.path, 'elsewhere'))..createSync();
        File(p.join(outside.path, '1.tile')).writeAsBytesSync([1]);
        Link(p.join(tmp.path, 'light')).createSync(outside.path);

        final cache = MapTileCache(cacheDir: tmp.path, allowNetwork: false);
        addTearDown(cache.dispose);
        await cache.removeLegacyCacheDirs();

        expect(Directory(p.join(tmp.path, 'voyager')).existsSync(), isFalse);
        expect(File(p.join(keep.path, '0.tile')).existsSync(), isTrue);
        expect(File(p.join(outside.path, '1.tile')).existsSync(), isTrue);
      },
    );

    test('dark and light Esri canvas skins enable hidpiBase', () {
      expect(mapSkinById['dark']?.hidpiBase, isTrue);
      expect(mapSkinById['light']?.hidpiBase, isTrue);
    });
  });

  group('HistoryStore', () {
    test(
      'records, deduplicates, updates track, renames, caps, and persists',
      () {
        final tmp = Directory.systemTemp.createTempSync('maprisma-radio-hist-');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final path = p.join(tmp.path, 'history.json');
        final store = HistoryStore(path, maxItems: 3);
        final seeds = buildSeedStations();

        store.record(seeds[0]);
        store.updateTrack(seeds[0].uuid, 'Miles Davis – So What');
        store.record(seeds[1]);
        store.record(seeds[2]);
        // Re-playing seeds[0] bumps it to top while preserving lastTitle
        store.record(seeds[0]);
        expect(
          store.items.map((e) => e.station.uuid).toList(),
          equals([seeds[0].uuid, seeds[2].uuid, seeds[1].uuid]),
        );
        expect(store.items.first.lastTitle, 'Miles Davis – So What');

        // Adding 4th trims oldest
        store.record(seeds[3]);
        expect(store.items.length, 3);
        expect(store.items.first.station.uuid, seeds[3].uuid);

        // Rename persists across reload
        expect(store.renameStation(seeds[0].uuid, 'Jazz Classic'), isTrue);
        final reloaded = HistoryStore(path, maxItems: 3)..load();
        expect(reloaded.items[1].station.displayName, 'Jazz Classic');

        reloaded.clear();
        expect(reloaded.isEmpty, isTrue);
      },
    );
  });
}
