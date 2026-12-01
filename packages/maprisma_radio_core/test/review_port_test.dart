// Hostile-input tests for the fixes ported from the Earth Radio Map marketplace review (0.7.1).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:test/test.dart';

void main() {
  group('safe_net', () {
    test('non-public literals and local names are blocked', () {
      for (final a in [
        '10.1.2.3', '100.64.0.1', '127.0.0.1', '169.254.169.254', '192.168.1.1', '0.0.0.0',
        '224.0.0.1', '::1', '::ffff:127.0.0.1', 'fd00::1', 'fe80::1', '64:ff9b::a00:1',
        '2002:c0a8:101::1', '2001::1', '2001:db8::1', 'ff02::1',
      ]) {
        expect(isBlockedAddress(InternetAddress(a)), isTrue, reason: a);
      }
      for (final a in ['93.184.216.34', '2606:2800:220:1::1', '1.1.1.1']) {
        expect(isBlockedAddress(InternetAddress(a)), isFalse, reason: a);
      }
      for (final h in ['localhost', 'nas.lan', 'radio.local', 'box.home.arpa', 'x.internal', '127.0.0.1\\.example.com', 'a%25b']) {
        expect(() => bareHost(h), throwsA(isA<BlockedHostException>()), reason: h);
      }
    });

    test('resolvePublic refuses private or mixed answers and odd numeric forms', () async {
      final saved = resolveHost;
      addTearDown(() => resolveHost = saved);
      resolveHost = (h) async => [InternetAddress('93.184.216.34'), InternetAddress('10.0.0.5')];
      expect(resolvePublic('mixed.example'), throwsA(isA<BlockedHostException>()));
      resolveHost = (h) async => [InternetAddress('192.168.178.1')];
      expect(await hostIsPublic('http://fritz.example:8000/stream'), isFalse);
      resolveHost = (h) async => [InternetAddress('93.184.216.34')];
      expect(await hostIsPublic('https://stream.example/live.mp3'), isTrue);
      expect(await hostIsPublic('http://stream.example:0/live.mp3'), isFalse);
      resolveHost = (h) async => throw StateError('no lookup expected');
      for (final h in ['2130706433', '127.1', '0x7f.0.0.1']) {
        expect(resolvePublic(h), throwsA(isA<BlockedHostException>()), reason: h);
      }
    });

    test('publicHttpClient never connects to loopback, also via a rebinding name', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var hits = 0;
      server.listen((req) {
        hits++;
        req.response.close();
      });
      addTearDown(() => server.close(force: true));
      final saved = resolveHost;
      addTearDown(() => resolveHost = saved);
      resolveHost = (h) async => [InternetAddress.loopbackIPv4];
      final client = publicHttpClient(userAgent: 'test');
      addTearDown(() => client.close(force: true));
      for (final url in ['http://127.0.0.1:${server.port}/', 'http://rebind.example:${server.port}/']) {
        await expectLater(
          () async => (await client.getUrl(Uri.parse(url))).close(),
          throwsA(isA<BlockedHostException>()),
          reason: url,
        );
      }
      expect(hits, 0);
    });
  });

  group('stream URL rules', () {
    test('userinfo, ports, backslashes, non-ASCII and special ranges are refused', () {
      for (final u in [
        'http://user:pw@example.org/s', 'http://example.org:0/s', 'http://example.org:99999/s',
        'https://127.0.0.1\\.example.com/x', 'http://example.org/\u0085s', 'http://[64:ff9b::a00:1]/s',
        'http://100.64.0.1/s', 'http://nas.lan/s', 'http://router.internal/s',
      ]) {
        expect(isSafeStreamUrl(u), isFalse, reason: u);
      }
      expect(isSafeStreamUrl('https://icecast.radiofrance.fr/fip-midfi.mp3'), isTrue);
      expect(isSafeStreamUrl('http://example.org:8000/s'), isTrue);
    });
  });

  group('mpv IPC', () {
    test('BoundedLineSplitter drops oversized lines and keeps the rest', () async {
      final input = Stream<List<int>>.fromIterable([
        utf8.encode('{"a":1}\n'),
        List<int>.filled(300 * 1024, 0x78),
        utf8.encode('xx\n{"b":2}\n'),
      ]);
      final lines = await input.transform(const BoundedLineSplitter(256 * 1024)).toList();
      expect(lines, ['{"a":1}', '{"b":2}']);
    });

    test('media times are clamped and non-finite values ignored', () {
      expect(clampMediaSeconds(1e300), maxMediaSeconds);
      expect(clampMediaSeconds(double.infinity), isNull);
      expect(clampMediaSeconds(double.nan), isNull);
      expect(clampMediaSeconds(-4), 0.0);
      expect(clampMediaSeconds('12'), isNull);
    });

    test('a stream on a private host never reaches mpv', () async {
      final player = MpvRadioPlayer(
        socketPath: '${Directory.systemTemp.createTempSync('mr-test').path}/mpv-test.sock',
        mpvExecutable: '/nonexistent/mpv-must-not-run',
        streamHostCheck: (_) async => false,
      );
      addTearDown(player.dispose);
      final station = RadioStation(uuid: 'x', name: 'Rebind FM', streamUrl: 'http://rebind.example/stream');
      final errors = player.states
          .where((s) => s.status == PlaybackStatus.error)
          .first
          .timeout(const Duration(seconds: 3));
      await player.play(station);
      final snap = await errors;
      expect(snap.errorMessage, contains('private'));
    });
  });

  group('API data caps', () {
    test('a huge iTunes trackTimeMillis does not abort the parse', () {
      final rows = jsonDecode(
        '{"results":[{"trackId":1,"trackName":"Ep","collectionName":"Show",'
        '"episodeUrl":"https://example.org/a.mp3","trackTimeMillis":${'9' * 400}},'
        '{"trackId":2,"trackName":"Ep2","collectionName":"Show",'
        '"episodeUrl":"https://example.org/b.mp3","trackTimeMillis":60000}]}',
      ) as Map<String, dynamic>;
      final out = ItunesPodcastProvider.parseResponse(rows);
      expect(out.length, 2);
    });

    test('ARD/iTunes answers are capped', () {
      final rows = {
        'results': [
          for (var i = 0; i < 500; i++)
            {'trackId': i, 'trackName': 'Ep $i', 'episodeUrl': 'https://example.org/$i.mp3'},
        ],
      };
      expect(ItunesPodcastProvider.parseResponse(rows).length, lessThanOrEqualTo(maxProviderItems));
    });

    test('favorites imports stop at the cap', () {
      final dir = Directory.systemTemp.createTempSync('mr-fav');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = FavoritesStore('${dir.path}/favorites.json');
      final added = store.importStations([
        for (var i = 0; i < maxFavorites + 50; i++)
          RadioStation(uuid: 'u$i', name: 'S$i', streamUrl: 'https://example.org/$i.mp3'),
      ]);
      expect(added, maxFavorites);
    });
  });
}
