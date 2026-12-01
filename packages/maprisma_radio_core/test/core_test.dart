import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('URL safety', () {
    test('allows valid http and https URLs', () {
      expect(isSafeStreamUrl('https://stream.radioparadise.com/aac-320'), isTrue);
      expect(isSafeStreamUrl('http://ice1.somafm.com:80/groovesalad-128-mp3'), isTrue);
    });

    test('blocks non-http schemes, empty hosts, and control characters', () {
      expect(isSafeStreamUrl('file:///etc/passwd'), isFalse);
      expect(isSafeStreamUrl('avdevice://alsa'), isFalse);
      expect(isSafeStreamUrl('javascript:alert(1)'), isFalse);
      expect(isSafeStreamUrl('https://'), isFalse);
      expect(isSafeStreamUrl('https://example.com/a\nb'), isFalse);
      expect(isSafeStreamUrl(''), isFalse);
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
    test('round-trips project -> unproject across continents and camera angles', () {
      final cameras = [
        const GlobeCamera(centerLatDeg: 0, centerLonDeg: 0, zoom: 1.0),
        const GlobeCamera(centerLatDeg: 48.0, centerLonDeg: 11.0, zoom: 1.8),
        const GlobeCamera(centerLatDeg: -33.0, centerLonDeg: 151.0, zoom: 2.5),
        const GlobeCamera(centerLatDeg: 35.0, centerLonDeg: -120.0, zoom: 1.2),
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
          final back = cam.unproject(projected.dx, projected.dy, cx: cx, cy: cy, radius: r);
          expect(back, isNotNull);
          expect(back!.$1, closeTo(lat, 1e-5));
          expect(GlobeCamera.shortestLonDelta(lon, back.$2).abs(), lessThan(1e-5));
        }
      }
    });

    test('unproject returns null outside sphere disk', () {
      const cam = GlobeCamera();
      expect(cam.unproject(0, 0, cx: 300, cy: 300, radius: 100), isNull);
    });

    test('clusters nearby stations and resolves finer clusters at higher zoom', () {
      final stations = buildSeedStations();
      final zoomedOut = clusterStations(stations, zoom: 1.0);
      final zoomedIn = clusterStations(stations, zoom: 5.0);
      expect(zoomedOut.length, lessThanOrEqualTo(zoomedIn.length));
      final totalOut = zoomedOut.fold<int>(0, (sum, c) => sum + c.count);
      final totalIn = zoomedIn.fold<int>(0, (sum, c) => sum + c.count);
      expect(totalOut, stations.where((s) => s.hasValidGeo).length);
      expect(totalIn, totalOut);
    });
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
}
