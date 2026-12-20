// Hostile-input tests for the 0.8.0 stream relay: mpv only talks to 127.0.0.1, and the relay
// applies the public-address policy to every connection, redirect, playlist entry and HLS URI.
// Every upstream is a fake (fake DNS + a local fake server); no real station is contacted and
// no audio is played.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:test/test.dart';

/// One request the fake upstream received.
class FakeRequest {
  FakeRequest(this.method, this.path, this.headers);
  final String method;
  final String path;
  final Map<String, String> headers;
  String get host => (headers['host'] ?? '').split(':').first;
}

typedef FakeHandler = Future<void> Function(FakeRequest req, Socket s);

/// A raw TCP server standing in for every public host (answers are written byte by byte).
class FakeUpstream {
  FakeUpstream._(this.server);
  final ServerSocket server;
  final List<FakeRequest> requests = [];
  final Map<String, FakeHandler> routes = {};
  final List<Socket> sockets = [];
  final Map<Socket, Completer<void>> _gone = {};

  /// Completes when the relay side closed or reset this connection.
  Future<void> peerClosed(Socket s) => (_gone[s] ??= Completer<void>()).future;

  int get port => server.port;

  static Future<FakeUpstream> start() async {
    final up = FakeUpstream._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));
    up.server.listen(up._accept);
    return up;
  }

  void _accept(Socket s) {
    sockets.add(s);
    final gone = _gone[s] ??= Completer<void>();
    void markGone() {
      if (!gone.isCompleted) gone.complete();
    }
    final buf = <int>[];
    var handled = false;
    late StreamSubscription<Uint8List> sub;
    sub = s.listen((data) async {
      if (handled) return;
      buf.addAll(data);
      final text = latin1.decode(buf);
      final end = text.indexOf('\r\n\r\n');
      if (end < 0) return;
      handled = true;
      final lines = text.substring(0, end).split('\r\n');
      final parts = lines.first.split(' ');
      final headers = <String, String>{};
      for (final l in lines.skip(1)) {
        final c = l.indexOf(':');
        if (c > 0) headers[l.substring(0, c).trim().toLowerCase()] = l.substring(c + 1).trim();
      }
      final req = FakeRequest(parts[0], parts.length > 1 ? parts[1] : '', headers);
      requests.add(req);
      final h = routes['${req.host} ${req.path}'];
      try {
        if (h == null) {
          s.add(latin1.encode('HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n'));
          await s.flush();
          s.destroy();
        } else {
          await h(req, s);
        }
      } on Object {
        s.destroy();
      }
    }, onError: (_) => markGone(), onDone: markGone);
    unawaited(s.done.catchError((_) {}).whenComplete(() => sub.cancel()));
  }

  Future<void> close() async {
    for (final s in sockets) {
      s.destroy();
    }
    await server.close();
  }
}

/// Answers with [status] lines and [body] then closes.
FakeHandler reply(String head, List<int> body) => (req, s) async {
  s.add(latin1.encode(head));
  s.add(body);
  await s.flush();
  await s.close();
};

FakeHandler media(List<int> body, {String type = 'audio/mpeg'}) =>
    reply('HTTP/1.1 200 OK\r\nContent-Type: $type\r\nContent-Length: ${body.length}\r\n\r\n', body);

FakeHandler text(String body, {String type = 'text/plain'}) {
  final b = utf8.encode(body);
  return reply('HTTP/1.1 200 OK\r\nContent-Type: $type\r\nContent-Length: ${b.length}\r\n\r\n', b);
}

FakeHandler redirect(String location, {int code = 302}) =>
    reply('HTTP/1.1 $code Found\r\nLocation: $location\r\nContent-Length: 0\r\n\r\n', const []);

/// Binary "audio" (never mistaken for text).
List<int> fakeAudio(int n) => List<int>.generate(n, (i) => i % 7 == 0 ? 0 : 0xff - (i % 200));

/// Fake DNS + connection hook: public names/addresses reach [up]; a blocked address must never
/// get as far as a connect (that would be a policy breach and is recorded).
class FakeNet {
  FakeNet(this.up);
  final FakeUpstream up;
  final Map<String, List<List<InternetAddress>>> dns = {};
  final Map<String, int> _lookups = {};
  final List<String> connects = [];
  final List<String> breaches = [];

  void answer(String host, List<String> addrs) => (dns[host] ??= []).add([for (final a in addrs) InternetAddress(a)]);

  void install() {
    final savedResolve = resolveHost;
    final savedConnect = connectSocket;
    addTearDown(() {
      resolveHost = savedResolve;
      connectSocket = savedConnect;
    });
    resolveHost = (host) async {
      final answers = dns[host];
      if (answers == null) throw const SocketException('no such host');
      final i = _lookups[host] = (_lookups[host] ?? -1) + 1;
      return answers[i < answers.length ? i : answers.length - 1];
    };
    connectSocket = (addr, port, timeout) {
      connects.add(addr.address);
      if (isBlockedAddress(addr)) {
        breaches.add(addr.address);
        throw StateError('policy breach: connect to ${addr.address}');
      }
      return Socket.connect(InternetAddress.loopbackIPv4, up.port, timeout: timeout);
    };
  }
}

Future<FakeNet> fakeNet() async {
  final up = await FakeUpstream.start();
  addTearDown(up.close);
  final net = FakeNet(up)..install();
  net.answer('radio.example', ['93.184.216.34']);
  net.answer('cdn.example', ['2606:2800:220:1::1']);
  net.answer('hls.example', ['93.184.216.35']);
  return net;
}

class Relayed {
  Relayed(this.relay, this.refusals);
  final StreamRelay relay;
  final List<String> refusals;
}

Future<Relayed> relayFor(String url, {UpstreamClient? client}) async {
  final refusals = <String>[];
  final relay = await StreamRelay.start(Uri.parse(url), onRefused: refusals.add, client: client);
  addTearDown(relay.close);
  return Relayed(relay, refusals);
}

class Got {
  Got(this.status, this.headers, this.body);
  final int status;
  final HttpHeaders headers;
  final List<int> body;
  String get text => utf8.decode(body, allowMalformed: true);
}

/// GET from the relay the way mpv would (direct, no proxy).
Future<Got> fetch(Uri url, {Map<String, String> headers = const {}, String method = 'GET'}) async {
  final c = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..autoUncompress = false;
  try {
    final req = await c.openUrl(method, url);
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    final res = await req.close();
    final body = <int>[];
    try {
      await for (final chunk in res) {
        body.addAll(chunk);
      }
    } on Object {
      // connection dropped by the relay: what arrived counts
    }
    return Got(res.statusCode, res.headers, body);
  } finally {
    c.close(force: true);
  }
}

Future<bool> portOpen(int port) async {
  try {
    final s = await Socket.connect(InternetAddress.loopbackIPv4, port, timeout: const Duration(seconds: 1));
    s.destroy();
    return true;
  } on Object {
    return false;
  }
}

void main() {
  group('redirects', () {
    test('a redirect into the local network is refused (literal, DNS, IPv6 ULA, v4-mapped)', () async {
      final net = await fakeNet();
      net.answer('intranet.example', ['192.168.1.10']);
      net.answer('ula.example', ['fd12:3456::5']);
      final targets = [
        'http://127.0.0.1:${net.up.port}/x',
        'http://10.0.0.7/x',
        'http://169.254.169.254/latest/meta-data',
        'http://[fd00::1]/x',
        'http://[::ffff:127.0.0.1]/x',
        'http://[::ffff:7f00:1]/x',
        'http://intranet.example/x',
        'http://ula.example/x',
        'http://router.lan/x',
        'http://localhost:8080/x',
        'file:///etc/passwd',
      ];
      for (var i = 0; i < targets.length; i++) {
        net.up.routes['radio.example /r$i'] = redirect(targets[i]);
        final r = await relayFor('http://radio.example/r$i');
        final got = await fetch(r.relay.playUrl);
        expect(got.status, HttpStatus.badGateway, reason: targets[i]);
        expect(r.refusals, [relayMsgBlocked], reason: targets[i]);
      }
      expect(net.breaches, isEmpty);
      expect(net.connects.where((a) => isBlockedAddress(InternetAddress(a))), isEmpty);
    });

    test('public redirects are followed, at most five hops', () async {
      final net = await fakeNet();
      net.up.routes['radio.example /a'] = redirect('https://cdn.example/b', code: 301);
      net.up.routes['cdn.example /b'] = redirect('/c', code: 307);
      // https hop: the fake upstream speaks plain http, so use an http target for the last hop
      net.up.routes['cdn.example /c'] = redirect('http://radio.example/final', code: 308);
      net.up.routes['radio.example /final'] = media(fakeAudio(1000));
      // the https hop would need TLS: route the chain without it
      net.up.routes['radio.example /a'] = redirect('http://cdn.example/b', code: 301);
      final ok = await relayFor('http://radio.example/a');
      final got = await fetch(ok.relay.playUrl);
      expect(got.status, 200);
      expect(got.body.length, 1000);
      expect(ok.refusals, isEmpty);

      for (var i = 0; i < 10; i++) {
        net.up.routes['radio.example /loop$i'] = redirect('/loop${i + 1}');
      }
      net.up.routes['radio.example /loop10'] = media(fakeAudio(10));
      final before = net.up.requests.length;
      final loop = await relayFor('http://radio.example/loop0');
      final got2 = await fetch(loop.relay.playUrl);
      expect(got2.status, HttpStatus.badGateway);
      expect(loop.refusals, [relayMsgRedirects]);
      expect(net.up.requests.length - before, 6); // the request plus five followed hops
    });
  });

  group('DNS', () {
    test('rebinding: a later answer pointing inside is refused, the pinned IP is never left', () async {
      final net = await fakeNet();
      net.answer('rebind.example', ['93.184.216.40']);
      net.answer('rebind.example', ['10.0.0.1']);
      net.up.routes['rebind.example /live'] = media(fakeAudio(2000));
      final r = await relayFor('http://rebind.example/live');
      final first = await fetch(r.relay.playUrl);
      expect(first.status, 200);
      final second = await fetch(r.relay.playUrl, headers: {'range': 'bytes=1000-'});
      expect(second.status, HttpStatus.badGateway);
      expect(r.refusals, [relayMsgBlocked]);
      expect(net.breaches, isEmpty);
      expect(net.connects, everyElement('93.184.216.40'));
    });

    test('a mixed answer (one public, one private) is refused before any connect', () async {
      final net = await fakeNet();
      net.answer('mixed.example', ['93.184.216.41', '192.168.0.2']);
      net.up.routes['mixed.example /s'] = media(fakeAudio(100));
      final r = await relayFor('http://mixed.example/s');
      expect((await fetch(r.relay.playUrl)).status, HttpStatus.badGateway);
      expect(r.refusals, [relayMsgBlocked]);
      expect(net.connects, isEmpty);
    });
  });

  group('playlists', () {
    test('.pls: private entries are skipped, the first public entry plays', () async {
      final net = await fakeNet();
      net.answer('lan-dns.example', ['10.20.30.40']);
      net.up.routes['radio.example /list.pls'] = text(
        '[playlist]\nNumberOfEntries=4\nFile1=http://192.168.1.1/a\nFile2=http://lan-dns.example/b\n'
        'File3=http://[fe80::1]/c\nFile4=http://radio.example/good\n',
        type: 'audio/x-scpls',
      );
      net.up.routes['radio.example /good'] = media(fakeAudio(3000));
      final r = await relayFor('http://radio.example/list.pls');
      final got = await fetch(r.relay.playUrl);
      expect(got.status, 200);
      expect(got.body.length, 3000);
      expect(r.refusals, isEmpty);
      expect(net.breaches, isEmpty);
      expect(net.up.requests.map((q) => '${q.host}${q.path}'), ['radio.example/list.pls', 'radio.example/good']);
      // later requests (seek, reconnect) go straight to the chosen entry
      net.up.routes['radio.example /good'] = reply(
        'HTTP/1.1 206 Partial Content\r\nContent-Type: audio/mpeg\r\nContent-Range: bytes 2000-2999/3000\r\nContent-Length: 1000\r\n\r\n',
        fakeAudio(1000),
      );
      final seek = await fetch(r.relay.playUrl, headers: {'range': 'bytes=2000-'});
      expect(seek.status, 206);
      expect(net.up.requests.last.path, '/good');
      expect(net.up.requests.last.headers['range'], 'bytes=2000-');
    });

    test('.m3u with only private entries is refused with a clear message', () async {
      final net = await fakeNet();
      net.answer('nas.example', ['172.16.0.9']);
      net.up.routes['radio.example /x.m3u'] = text(
        '#EXTM3U\n#EXTINF:-1,NAS\nhttp://nas.example/stream\nhttp://100.64.1.1/x\nhttp://[::1]/y\n',
        type: 'audio/x-mpegurl',
      );
      final r = await relayFor('http://radio.example/x.m3u');
      expect((await fetch(r.relay.playUrl)).status, HttpStatus.badGateway);
      expect(r.refusals, [relayMsgPlaylist]);
      expect(net.breaches, isEmpty);
    });

    test('a playlist served as audio/mpeg is still resolved by the relay, not mpv', () async {
      final net = await fakeNet();
      net.up.routes['radio.example /disguised'] = text('http://10.0.0.1/x\n', type: 'audio/mpeg');
      final r = await relayFor('http://radio.example/disguised');
      expect((await fetch(r.relay.playUrl)).status, HttpStatus.badGateway);
      expect(r.refusals, [relayMsgPlaylist]);
    });

    test('DASH, XML, HTML and ffconcat manifests are refused', () async {
      final net = await fakeNet();
      final bodies = {
        '/a.mpd': ('<?xml version="1.0"?><MPD><BaseURL>http://10.0.0.1/</BaseURL></MPD>', 'application/dash+xml'),
        '/b': ('<MPD xmlns="urn:mpeg:dash:schema:mpd:2011"></MPD>', 'audio/mpeg'),
        '/c': ('ffconcat version 1.0\nfile http://10.0.0.1/a.mp3\n', 'audio/mpeg'),
        '/d': ('<asx version="3.0"><entry><ref href="http://10.0.0.1/"/></entry></asx>', 'video/x-ms-asf'),
        '/e': ('[Reference]\nRef1=http://10.0.0.1/x\n', 'video/x-ms-asf'),
      };
      for (final e in bodies.entries) {
        net.up.routes['radio.example ${e.key}'] = text(e.value.$1, type: e.value.$2);
        final r = await relayFor('http://radio.example${e.key}');
        expect((await fetch(r.relay.playUrl)).status, HttpStatus.badGateway, reason: e.key);
        expect(r.refusals, [relayMsgManifest], reason: e.key);
      }
    });
  });

  group('HLS', () {
    test('every URI is rewritten to a relay URL (variants, media, keys, maps, relative and absolute)', () {
      const master = '#EXTM3U\n'
          '#EXT-X-SESSION-KEY:METHOD=AES-128,URI="keys/s.key"\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="x",URI="audio/a.m3u8"\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=64000,AUDIO="a"\n'
          'low/index.m3u8\n'
          '# a plain comment http://10.0.0.1/\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=128000\n'
          'https://cdn.example/high/index.m3u8?sig=1\n'
          '#EXT-X-KEY:METHOD=AES-128,URI=/k/1.key,IV=0x0123\n'
          '#EXT-X-MAP:URI="init.mp4",BYTERANGE="100@0"\n'
          '#EXTINF:6.0,Title with URI= and http://inside.example\n'
          'seg1.ts\n';
      final seen = <(Uri, HlsUriKind)>[];
      final out = rewriteHlsPlaylist(master, Uri.parse('http://hls.example/live/master.m3u8'), (u, k) {
        seen.add((u, k));
        return 'http://127.0.0.1:1/T/${seen.length}/x';
      });
      expect(seen.map((e) => e.$1.toString()), [
        'http://hls.example/live/keys/s.key',
        'http://hls.example/live/audio/a.m3u8',
        'http://hls.example/live/low/index.m3u8',
        'https://cdn.example/high/index.m3u8?sig=1',
        'http://hls.example/k/1.key',
        'http://hls.example/live/init.mp4',
        'http://hls.example/live/seg1.ts',
      ]);
      expect(seen.map((e) => e.$2), [
        HlsUriKind.raw,
        HlsUriKind.playlist,
        HlsUriKind.playlist,
        HlsUriKind.playlist,
        HlsUriKind.raw,
        HlsUriKind.raw,
        HlsUriKind.raw,
      ]);
      for (final line in const LineSplitter().convert(out)) {
        if (line.startsWith('#EXTINF') || !line.contains('://')) continue;
        expect(line, contains('http://127.0.0.1:1/T/'), reason: line);
        expect(line, isNot(contains('hls.example')));
        expect(line, isNot(contains('cdn.example')));
      }
      expect(out, isNot(contains('10.0.0.1')));
      expect(out, contains('BYTERANGE="100@0"'));
    });

    test('private, non-http and unknown-tag URIs refuse the stream', () {
      String rw(String body) => rewriteHlsPlaylist('#EXTM3U\n$body', Uri.parse('http://hls.example/p.m3u8'), (u, k) => 'r');
      for (final bad in [
        '#EXT-X-STREAM-INF:BANDWIDTH=1\nhttp://10.1.1.1/v.m3u8\n',
        '#EXTINF:5,\nhttp://192.168.2.2/s.ts\n',
        '#EXT-X-KEY:METHOD=AES-128,URI="http://[fd00::2]/k"\n',
        '#EXT-X-MAP:URI="http://127.0.0.1/init.mp4"\n',
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="file:///etc/passwd"\n',
        '#EXTINF:5,\ndata:audio/mpeg;base64,AAAA\n',
      ]) {
        expect(() => rw(bad), throwsA(isA<RelayRefusal>().having((e) => e.message, 'message', relayMsgBlocked)), reason: bad);
      }
      for (final bad in [
        '#EXT-X-FOO:URI="http://x.example/y"\n',
        '#EXT-X-PREFETCH:http://x.example/next.ts\n',
        '#EXT-X-MAP:URI="a.mp4",X-OTHER-URI="http://10.0.0.1/"\n',
        '#EXT-X-TARGETDURATION:6,URI="http://x.example/"\n',
      ]) {
        expect(() => rw(bad), throwsA(isA<RelayRefusal>().having((e) => e.message, 'message', relayMsgHlsTag)), reason: bad);
      }
    });

    test('a full HLS chain plays through the relay; a private segment, key or variant is refused', () async {
      final net = await fakeNet();
      net.answer('seg-lan.example', ['10.9.9.9']);
      net.up.routes['hls.example /live/master.m3u8'] = text(
        '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=64000\nvariant.m3u8\n',
        type: 'application/vnd.apple.mpegurl',
      );
      net.up.routes['hls.example /live/variant.m3u8'] = redirect('http://cdn.example/v2/index.m3u8');
      net.up.routes['cdn.example /v2/index.m3u8'] = text(
        '#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
        '#EXTINF:6,\nseg1.ts\n#EXTINF:6,\nhttp://seg-lan.example/seg2.ts\n',
        type: 'application/vnd.apple.mpegurl',
      );
      net.up.routes['cdn.example /v2/seg1.ts'] = media(fakeAudio(4000), type: 'video/mp2t');
      net.up.routes['cdn.example /v2/key.bin'] = media(List<int>.generate(16, (i) => i), type: 'application/octet-stream');
      final r = await relayFor('http://hls.example/live/master.m3u8');
      final master = await fetch(r.relay.playUrl);
      expect(master.status, 200);
      expect(master.headers.contentType?.mimeType, 'application/vnd.apple.mpegurl');
      final variantUrl = Uri.parse(const LineSplitter().convert(master.text).last);
      expect(variantUrl.host, '127.0.0.1');
      expect(variantUrl.port, r.relay.port);
      final variant = await fetch(variantUrl);
      expect(variant.status, 200);
      final lines = const LineSplitter().convert(variant.text);
      expect(lines.where((l) => l.contains('example')), isEmpty);
      final seg1 = Uri.parse(lines[lines.indexWhere((l) => l.startsWith('#EXTINF')) + 1]);
      expect(seg1.path, endsWith('/seg1.ts')); // the extension stays for ffmpeg's segment checks
      final got = await fetch(seg1);
      expect(got.status, 200);
      expect(got.body.length, 4000);
      final key = Uri.parse(RegExp(r'URI="([^"]+)"').firstMatch(variant.text)!.group(1)!);
      expect((await fetch(key)).body.length, 16);
      expect(r.refusals, isEmpty);
      // the second segment's host resolves into the LAN: refused when mpv asks for it
      final seg2 = Uri.parse(lines.last);
      expect((await fetch(seg2)).status, HttpStatus.badGateway);
      expect(r.refusals, [relayMsgBlocked]);
      expect(net.breaches, isEmpty);
      expect(net.up.requests.map((q) => '${q.host}${q.path}'), isNot(contains('seg-lan.example/seg2.ts')));
    });

    test('a private variant or key in the first playlist refuses the stream at once', () async {
      final net = await fakeNet();
      net.up.routes['hls.example /bad.m3u8'] = text(
        '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nhttp://10.1.1.1/v.m3u8\n',
        type: 'application/vnd.apple.mpegurl',
      );
      net.up.routes['hls.example /badkey.m3u8'] = text(
        '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="http://169.254.169.254/k"\n#EXTINF:6,\na.ts\n',
        type: 'application/vnd.apple.mpegurl',
      );
      for (final p in ['/bad.m3u8', '/badkey.m3u8']) {
        final r = await relayFor('http://hls.example$p');
        expect((await fetch(r.relay.playUrl)).status, HttpStatus.badGateway, reason: p);
        expect(r.refusals, [relayMsgBlocked], reason: p);
      }
    });

    test('an HLS playlist where a segment was expected is refused', () async {
      final net = await fakeNet();
      net.up.routes['hls.example /p.m3u8'] = text('#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nseg.ts\n', type: 'application/vnd.apple.mpegurl');
      net.up.routes['hls.example /seg.ts'] = text('#EXTM3U\n#EXTINF:6,\nhttp://10.0.0.1/x.ts\n', type: 'video/mp2t');
      final r = await relayFor('http://hls.example/p.m3u8');
      final p = await fetch(r.relay.playUrl);
      final seg = Uri.parse(const LineSplitter().convert(p.text).last);
      expect((await fetch(seg)).status, HttpStatus.badGateway);
      expect(r.refusals, [relayMsgManifest]);
    });
  });

  group('agy round 1', () {
    List<int> id3(int padding) => [
      0x49, 0x44, 0x33, 3, 0, 0,
      (padding >> 21) & 0x7f, (padding >> 14) & 0x7f, (padding >> 7) & 0x7f, padding & 0x7f,
      ...List.filled(padding, 0),
    ];

    test('a body that does not start in time is an error, never passed through unclassified', () async {
      final net = await fakeNet();
      final hls = utf8.encode('#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nhttp://10.0.0.1/x.ts\n#EXT-X-ENDLIST\n');
      net.up.routes['radio.example /slow'] = (req, s) async {
        s.add(latin1.encode('HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: ${hls.length}\r\n\r\n'));
        await s.flush();
        await Future<void>.delayed(const Duration(milliseconds: 900));
        s.add(hls);
        await s.flush();
        await s.close();
      };
      final refusals = <String>[];
      final relay = await StreamRelay.start(Uri.parse('http://radio.example/slow'),
          onRefused: refusals.add, peekTimeout: const Duration(milliseconds: 300));
      addTearDown(relay.close);
      final got = await fetch(relay.playUrl);
      expect(got.status, HttpStatus.badGateway);
      expect(got.text, isNot(contains('#EXTM3U')));
    });

    test('a variant playlist that is not HLS is refused, not streamed raw', () async {
      final net = await fakeNet();
      net.up.routes['hls.example /m.m3u8'] = text('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nv.m3u8\n', type: 'application/vnd.apple.mpegurl');
      net.up.routes['hls.example /v.m3u8'] = media(fakeAudio(2000), type: 'application/octet-stream');
      final r = await relayFor('http://hls.example/m.m3u8');
      final master = await fetch(r.relay.playUrl);
      final variant = Uri.parse(const LineSplitter().convert(master.text).last);
      expect(variant.path, endsWith('/index.m3u8'));
      expect((await fetch(variant)).status, HttpStatus.badGateway);
      expect(r.refusals, [relayMsgManifest]);
    });

    test('#EXTM3U behind an ID3v2 tag is caught (root and segments), also behind a large tag', () async {
      final net = await fakeNet();
      final pl = utf8.encode('#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nhttp://10.0.0.1/secret.ts\n#EXT-X-ENDLIST\n');
      expect(classifyBody(Uint8List.fromList([...id3(100), ...pl]), 'application/octet-stream', '/stream'), RelayContentKind.m3u);
      expect(classifyBody(Uint8List.fromList([...id3(100), ...id3(50), ...pl]), 'audio/mpeg', '/x'), RelayContentKind.m3u);
      expect(classifyBody(Uint8List.fromList([...id3(100), ...fakeAudio(600)]), 'audio/mpeg', '/x'), RelayContentKind.media);
      for (final pad in [10, 300000]) {
        net.up.routes['radio.example /id3-$pad'] = media([...id3(pad), ...pl], type: 'application/octet-stream');
        final r = await relayFor('http://radio.example/id3-$pad');
        final got = await fetch(r.relay.playUrl);
        expect(got.status, HttpStatus.badGateway, reason: '$pad');
        expect(r.refusals, hasLength(1), reason: '$pad');
      }
      // inside HLS: a segment that is an ID3-prefixed playlist
      net.up.routes['hls.example /p.m3u8'] = text('#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nseg.ts\n', type: 'application/vnd.apple.mpegurl');
      net.up.routes['hls.example /seg.ts'] = media([...id3(10), ...pl], type: 'video/mp2t');
      final r = await relayFor('http://hls.example/p.m3u8');
      final seg = Uri.parse(const LineSplitter().convert((await fetch(r.relay.playUrl)).text).last);
      expect((await fetch(seg)).status, HttpStatus.badGateway);
      expect(r.refusals, [relayMsgManifest]);
      // a tag longer than mpv's 1 MiB probe: what follows is invisible to it, served as media
      final huge = [...id3(maxRelayPeekBytes), ...pl];
      expect(id3TagEnds(Uint8List.fromList(huge)).single, maxRelayPeekBytes + 10);
    });

    test('relay names never carry a playlist extension for content it did not rewrite', () async {
      final net = await fakeNet();
      net.up.routes['hls.example /p.m3u8'] = text(
        '#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nevil.m3u8\n#EXTINF:6,\nlist.pls\n#EXTINF:6,\ngood.aac\n',
        type: 'application/vnd.apple.mpegurl',
      );
      final r = await relayFor('http://hls.example/p.m3u8');
      final lines = const LineSplitter().convert((await fetch(r.relay.playUrl)).text).where((l) => !l.startsWith('#')).toList();
      expect(lines.map((l) => Uri.parse(l).pathSegments.last), ['evil.m3u8.bin', 'list.pls.bin', 'good.aac']);
      expect(r.relay.playUrl.pathSegments.last, 'stream');
    });

    test('non-ASCII ICY headers play (cleaned to ASCII), the upstream is always closed', () async {
      final net = await fakeNet();
      final closed = Completer<void>();
      net.up.routes['radio.example /utf8'] = (req, s) async {
        unawaited(net.up.peerClosed(s).whenComplete(() {
          if (!closed.isCompleted) closed.complete();
        }));
        s.add(latin1.encode('HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nContent-Length: 300\r\n'));
        s.add([...latin1.encode('icy-name: Caf'), 0xc3, 0xa9, ...latin1.encode(' Radio '), 0xe2, 0x80, 0x94, ...latin1.encode(' Jazz\r\n')]);
        s.add([...latin1.encode('icy-genre: '), 0xd6, ...latin1.encode('sterreich\r\n\r\n')]);
        s.add(fakeAudio(300));
        await s.flush();
      };
      final r = await relayFor('http://radio.example/utf8');
      final got = await fetch(r.relay.playUrl);
      expect(got.status, 200);
      expect(got.body.length, 300);
      expect(got.headers.value('icy-name'), 'Caf Radio  Jazz');
      expect(got.headers.value('icy-genre'), 'sterreich');
      expect(r.refusals, isEmpty);
      await closed.future.timeout(const Duration(seconds: 3));
    });

    test('an upstream that resets the connection gives 502, no unhandled error', () async {
      final net = await fakeNet();
      net.up.routes['radio.example /reset'] = (req, s) async => s.destroy();
      final r = await relayFor('http://radio.example/reset');
      expect((await fetch(r.relay.playUrl)).status, HttpStatus.badGateway);
      expect(r.refusals, isEmpty);
    });
  });

  group('agy round 2', () {
    test('a long-running live HLS stream keeps its variant playlist (LRU, segments evicted first)', () async {
      final net = await fakeNet();
      var refresh = 0;
      net.up.routes['hls.example /m.m3u8'] = text(
        '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nlive.m3u8\n',
        type: 'application/vnd.apple.mpegurl',
      );
      net.up.routes['hls.example /live.m3u8'] = (req, s) async {
        // every refresh brings 1500 new segments (a long day of radio in a few refreshes)
        final first = refresh++ * 1500;
        final body = StringBuffer('#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXT-X-MEDIA-SEQUENCE:$first\n#EXT-X-MAP:URI="init.mp4"\n');
        for (var i = first; i < first + 1500; i++) {
          body.write('#EXTINF:6,\nseg$i.m4s\n');
        }
        await text(body.toString(), type: 'application/vnd.apple.mpegurl')(req, s);
      };
      net.up.routes['hls.example /init.mp4'] = media(fakeAudio(100), type: 'audio/mp4');
      final r = await relayFor('http://hls.example/m.m3u8');
      final variant = Uri.parse(const LineSplitter().convert((await fetch(r.relay.playUrl)).text).last);
      Uri? init;
      for (var round = 0; round < 8; round++) {
        final got = await fetch(variant);
        expect(got.status, 200, reason: 'refresh $round');
        final lines = const LineSplitter().convert(got.text);
        init = Uri.parse(RegExp(r'URI="([^"]+)"').firstMatch(got.text)!.group(1)!);
        expect((await fetch(init)).status, 200, reason: 'init after refresh $round');
        expect((await fetch(Uri.parse(lines[lines.indexWhere((l) => l.startsWith('#EXTINF')) + 1]))).status, isNot(404));
      }
      expect(r.refusals, isEmpty);
    });

    test('one VOD playlist at the URI cap keeps all of its own entries', () async {
      final net = await fakeNet();
      final body = StringBuffer('#EXTM3U\n#EXT-X-TARGETDURATION:6\n');
      for (var i = 0; i < maxHlsUris; i++) {
        body.write('#EXTINF:6,\ns$i.ts\n');
      }
      body.write('#EXT-X-ENDLIST\n');
      net.up.routes['hls.example /vod.m3u8'] = text(body.toString(), type: 'application/vnd.apple.mpegurl');
      net.up.routes['hls.example /s0.ts'] = media(fakeAudio(500), type: 'video/mp2t');
      final r = await relayFor('http://hls.example/vod.m3u8');
      final lines = const LineSplitter().convert((await fetch(r.relay.playUrl)).text);
      final first = Uri.parse(lines[lines.indexWhere((l) => l.startsWith('#EXTINF')) + 1]);
      expect((await fetch(first)).status, 200);
      expect(maxRelayResources, greaterThan(maxHlsUris + 1));
    });
  });

  group('agy round 3', () {
    List<int> id3(int padding) => [
      0x49, 0x44, 0x33, 3, 0, 0,
      (padding >> 21) & 0x7f, (padding >> 14) & 0x7f, (padding >> 7) & 0x7f, padding & 0x7f,
      ...List.filled(padding, 0),
    ];

    test('attribute lists ffmpeg would read differently are refused (escaped quotes, spaces)', () {
      String rw(String body) => rewriteHlsPlaylist('#EXTM3U\n$body', Uri.parse('http://hls.example/p.m3u8'), (u, k) => 'http://127.0.0.1:1/T/x/y',
          relayPrefix: 'http://127.0.0.1:1/T/');
      for (final tag in ['#EXT-X-KEY:METHOD=AES-128,', '#EXT-X-MAP:', '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="x",']) {
        for (final payload in [
          r'FOO="\",BAR=",URI=http://127.0.0.1:9/k,Z="',
          'FOO=bar URI=http://127.0.0.1:9/k',
          'FOO=bar\tURI=http://127.0.0.1:9/k',
          'FOO="a"URI=http://127.0.0.1:9/k',
          'FOO=a=b,URI="k"',
          'URI="k" ,X=1',
        ]) {
          expect(() => rw('$tag$payload\n#EXTINF:6,\na.ts\n'), throwsA(isA<RelayRefusal>()), reason: '$tag$payload');
        }
      }
      // a quoted value with a URL in a non-URI attribute is refused, too
      expect(() => rw('#EXT-X-KEY:METHOD=AES-128,URI="k",KEYFORMAT="http://10.0.0.1/"\n'), throwsA(isA<RelayRefusal>()));
      // a NUL or other control character anywhere refuses the playlist
      expect(() => rw('#EXTINF:6,\x00\na.ts\n'), throwsA(isA<RelayRefusal>()));
      // canonical output: keys upper-case, values unchanged, titles dropped
      final out = rw('#EXT-X-KEY:method=AES-128, uri="k.bin",IV=0x01\n#EXTINF:6.5,Title http://x\na.ts\n');
      expect(out, '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="http://127.0.0.1:1/T/x/y",IV=0x01\n#EXTINF:6.5,\nhttp://127.0.0.1:1/T/x/y\n');
      // the last check: a register callback that leaks a foreign URL is caught
      expect(
        () => rewriteHlsPlaylist('#EXTM3U\n#EXTINF:6,\na.ts\n', Uri.parse('http://hls.example/p.m3u8'), (u, k) => u.toString(),
            relayPrefix: 'http://127.0.0.1:1/T/'),
        throwsA(isA<RelayRefusal>()),
      );
    });

    test('any number of leading ID3v2 tags is looked behind; floods are refused', () async {
      final net = await fakeNet();
      final pl = utf8.encode('#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nhttp://10.0.0.1/secret.ts\n#EXT-X-ENDLIST\n');
      final five = [for (var i = 0; i < 5; i++) ...id3(0)];
      expect(classifyBody(Uint8List.fromList([...five, ...pl]), 'audio/mpeg', '/stream'), RelayContentKind.m3u);
      final flood = [for (var i = 0; i <= maxLeadingId3Tags; i++) ...id3(0)];
      expect(classifyBody(Uint8List.fromList([...flood, ...fakeAudio(600)]), 'audio/mpeg', '/stream'), RelayContentKind.refused);
      net.up.routes['radio.example /five'] = media([...five, ...pl], type: 'application/octet-stream');
      final r = await relayFor('http://radio.example/five');
      expect((await fetch(r.relay.playUrl)).status, HttpStatus.badGateway);
      expect(r.refusals, hasLength(1));
      // a flood inside HLS (a segment) is refused as well
      net.up.routes['hls.example /p.m3u8'] = text('#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nseg.ts\n', type: 'application/vnd.apple.mpegurl');
      net.up.routes['hls.example /seg.ts'] = media([...flood, ...fakeAudio(600)], type: 'video/mp2t');
      final h = await relayFor('http://hls.example/p.m3u8');
      final seg = Uri.parse(const LineSplitter().convert((await fetch(h.relay.playUrl)).text).last);
      expect((await fetch(seg)).status, HttpStatus.badGateway);
      expect(h.refusals, [relayMsgManifest]);
    });
  });

  group('relay access', () {
    test('requests without or with a wrong token get 404, other methods 405', () async {
      final net = await fakeNet();
      net.up.routes['radio.example /s'] = media(fakeAudio(100));
      final r = await relayFor('http://radio.example/s');
      final play = r.relay.playUrl;
      final parts = play.pathSegments;
      expect(parts[0].length, greaterThanOrEqualTo(22)); // 128-bit token
      final base = 'http://127.0.0.1:${r.relay.port}';
      for (final path in [
        '/',
        '/${parts[1]}/${parts[2]}',
        '/x${parts[0]}/${parts[1]}/${parts[2]}',
        '/${parts[0].substring(1)}/${parts[1]}/${parts[2]}',
        '/${parts[0]}/${parts[1]}x/${parts[2]}',
        '/${parts[0]}/${parts[1]}/${parts[2]}/extra',
        '/${parts[0]}',
      ]) {
        expect((await fetch(Uri.parse('$base$path'))).status, 404, reason: path);
      }
      for (final m in ['POST', 'HEAD', 'PUT', 'DELETE', 'OPTIONS']) {
        expect((await fetch(play, method: m)).status, 405, reason: m);
      }
      expect(net.up.requests, isEmpty);
      final other = await relayFor('http://radio.example/s');
      expect(other.relay.playUrl.pathSegments[0], isNot(parts[0]));
      expect(tokensEqual('abc', 'abc'), isTrue);
      expect(tokensEqual('abd', 'abc'), isFalse);
      expect(tokensEqual('ab', 'abc'), isFalse);
      expect(tokensEqual('abcd', 'abc'), isFalse);
    });

    test('the relay only listens on 127.0.0.1', () async {
      await fakeNet();
      final r = await relayFor('http://radio.example/s');
      expect(r.relay.playUrl.host, '127.0.0.1');
      final addrs = await NetworkInterface.list();
      for (final iface in addrs) {
        for (final a in iface.addresses) {
          if (a.isLoopback || a.type != InternetAddressType.IPv4) continue;
          var open = true;
          try {
            (await Socket.connect(a, r.relay.port, timeout: const Duration(milliseconds: 500))).destroy();
          } on Object {
            open = false;
          }
          expect(open, isFalse, reason: a.address);
        }
      }
    });
  });

  group('headers', () {
    test('ICY status line, CR/control characters and an allowlist for headers back to mpv', () async {
      final net = await fakeNet();
      net.up.routes['radio.example /icy'] = reply(
        'ICY 200 OK\r\nicy-name: Evil\x01Name\rX-Injected: 1\r\nicy-metaint: 8192\r\n'
        'icy-genre: Jazz\r\nicy-description: ${'d' * 1000}\r\ncontent-type: audio/mpeg\r\n'
        'Set-Cookie: session=1\r\nLocation: http://10.0.0.1/\r\nX-Other: y\r\nicy-url: http://10.0.0.1/\r\n\r\n',
        fakeAudio(500),
      );
      final r = await relayFor('http://radio.example/icy');
      final got = await fetch(r.relay.playUrl, headers: {'icy-metadata': '1'});
      expect(got.status, 200);
      expect(net.up.requests.single.headers['icy-metadata'], '1');
      expect(got.headers.value('icy-name'), 'EvilNameX-Injected: 1');
      expect(got.headers.value('x-injected'), isNull);
      expect(got.headers.value('icy-metaint'), '8192');
      expect(got.headers.value('icy-genre'), 'Jazz');
      expect(got.headers.value('icy-description')!.length, maxForwardedHeaderValue);
      for (final h in ['set-cookie', 'location', 'x-other', 'icy-url']) {
        expect(got.headers.value(h), isNull, reason: h);
      }
      expect(got.body.length, 500);
    });

    test('mpv\'s own headers are not forwarded upstream; only Range, Icy-MetaData and our agent', () async {
      final net = await fakeNet();
      net.up.routes['radio.example /h'] = media(fakeAudio(10));
      final r = await relayFor('http://radio.example/h');
      await fetch(r.relay.playUrl, headers: {
        'cookie': 'a=b',
        'authorization': 'Basic eA==',
        'x-forwarded-for': '10.0.0.1',
        'icy-metadata': '1',
        'user-agent': 'mpv',
      });
      final h = net.up.requests.single.headers;
      expect(h.keys.toSet(), {'host', 'user-agent', 'accept', 'accept-encoding', 'connection', 'icy-metadata'});
      expect(h['user-agent'], relayUserAgent);
      expect(h['host'], 'radio.example');
    });

    test('oversized or endless response headers are refused', () async {
      final net = await fakeNet();
      net.up.routes['radio.example /big'] = reply('HTTP/1.1 200 OK\r\nX-Pad: ${'a' * 40000}\r\n\r\n', fakeAudio(10));
      net.up.routes['radio.example /many'] = reply(
        'HTTP/1.1 200 OK\r\n${List.generate(200, (i) => 'X-$i: 1\r\n').join()}\r\n',
        fakeAudio(10),
      );
      net.up.routes['radio.example /cl'] = reply(
        'HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Length: 6\r\n\r\n',
        fakeAudio(6),
      );
      for (final p in ['/big', '/many', '/cl']) {
        final r = await relayFor('http://radio.example$p');
        expect((await fetch(r.relay.playUrl)).status, HttpStatus.badGateway, reason: p);
        expect(r.refusals, [relayMsgHeaders], reason: p);
      }
    });

    test('Range passes through for seeking; odd Range headers are dropped', () async {
      final net = await fakeNet();
      net.up.routes['radio.example /ep.mp3'] = (req, s) async {
        final range = req.headers['range'];
        if (range == 'bytes=100-') {
          s.add(latin1.encode('HTTP/1.1 206 Partial Content\r\nContent-Type: audio/mpeg\r\nAccept-Ranges: bytes\r\n'
              'Content-Range: bytes 100-999/1000\r\nContent-Length: 900\r\n\r\n'));
          s.add(fakeAudio(900));
        } else {
          s.add(latin1.encode('HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nAccept-Ranges: bytes\r\nContent-Length: 1000\r\n\r\n'));
          s.add(fakeAudio(1000));
        }
        await s.flush();
        await s.close();
      };
      final r = await relayFor('http://radio.example/ep.mp3');
      final full = await fetch(r.relay.playUrl);
      expect(full.status, 200);
      expect(full.headers.value('accept-ranges'), 'bytes');
      final part = await fetch(r.relay.playUrl, headers: {'range': 'bytes=100-'});
      expect(part.status, 206);
      expect(part.headers.value('content-range'), 'bytes 100-999/1000');
      expect(part.headers.contentLength, 900);
      expect(part.body.length, 900);
      expect(net.up.requests.last.headers['range'], 'bytes=100-');
      expect(cleanRangeHeader('bytes=0-10,20-30'), isNull);
      expect(cleanRangeHeader('bytes=-'), isNull);
      expect(cleanRangeHeader('items=1-2'), isNull);
      expect(cleanRangeHeader('bytes=5-'), 'bytes=5-');
    });

    test('ICY metadata blocks pass through unchanged, chunked bodies are decoded', () async {
      final net = await fakeNet();
      final meta = utf8.encode("StreamTitle='Song';");
      final block = [((meta.length + 15) ~/ 16), ...meta, ...List.filled(((meta.length + 15) ~/ 16) * 16 - meta.length, 0)];
      final body = [...fakeAudio(16), ...block, ...fakeAudio(16)];
      net.up.routes['radio.example /meta'] = (req, s) async {
        s.add(latin1.encode('HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nicy-metaint: 16\r\nTransfer-Encoding: chunked\r\n\r\n'));
        s.add(latin1.encode('${body.length.toRadixString(16)};ext=1\r\n'));
        s.add(body);
        s.add(latin1.encode('\r\n0\r\nX-Trailer: 1\r\n\r\n'));
        await s.flush();
        await s.close();
      };
      final r = await relayFor('http://radio.example/meta');
      final got = await fetch(r.relay.playUrl, headers: {'icy-metadata': '1'});
      expect(got.headers.value('icy-metaint'), '16');
      expect(got.body, body);
    });
  });

  group('timeouts and buffering', () {
    test('slow-drip headers hit the header deadline', () async {
      final net = await fakeNet();
      net.up.routes['radio.example /drip'] = (req, s) async {
        final head = utf8.encode('HTTP/1.1 200 OK\r\nX-Slow: ${'a' * 100}\r\n\r\n');
        for (final b in head) {
          s.add([b]);
          await s.flush();
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      };
      final r = await relayFor('http://radio.example/drip', client: UpstreamClient(headerTimeout: const Duration(milliseconds: 600)));
      final sw = Stopwatch()..start();
      expect((await fetch(r.relay.playUrl)).status, HttpStatus.badGateway);
      expect(sw.elapsed, lessThan(const Duration(seconds: 4)));
    });

    test('a stalled upstream ends the relayed stream after the idle timeout', () async {
      final net = await fakeNet();
      net.up.routes['radio.example /stall'] = (req, s) async {
        s.add(latin1.encode('HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\n\r\n'));
        s.add(fakeAudio(2000));
        await s.flush();
        // then nothing, connection left open
      };
      final r = await relayFor('http://radio.example/stall', client: UpstreamClient(idleTimeout: const Duration(milliseconds: 400)));
      final sw = Stopwatch()..start();
      final got = await fetch(r.relay.playUrl).timeout(const Duration(seconds: 5));
      expect(got.body.length, 2000);
      expect(sw.elapsed, lessThan(const Duration(seconds: 4)));
    });

    test('a reader that stops reading pauses the upstream (bounded buffering)', () async {
      final net = await fakeNet();
      var written = 0;
      final chunk = fakeAudio(64 * 1024);
      net.up.routes['radio.example /flood'] = (req, s) async {
        s.add(latin1.encode('HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\n\r\n'));
        try {
          while (written < 512 * 1024 * 1024) {
            s.add(chunk);
            await s.flush();
            written += chunk.length;
          }
        } on Object {
          // relay went away
        }
      };
      final r = await relayFor('http://radio.example/flood');
      final c = HttpClient()..findProxy = ((_) => 'DIRECT');
      addTearDown(() => c.close(force: true));
      final res = await (await c.getUrl(r.relay.playUrl)).close();
      final sub = res.listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 300));
      sub.pause();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final settled = written;
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(written - settled, lessThan(8 * 1024 * 1024), reason: 'upstream kept writing while the reader was paused');
      await sub.cancel();
      await r.relay.close();
    });

    test('mpv dropping a paused connection closes the upstream one too', () async {
      final net = await fakeNet();
      final gone = Completer<void>();
      net.up.routes['radio.example /paused'] = (req, s) async {
        unawaited(net.up.peerClosed(s).whenComplete(() {
          if (!gone.isCompleted) gone.complete();
        }));
        s.add(latin1.encode('HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\n\r\n'));
        try {
          while (!gone.isCompleted) {
            s.add(fakeAudio(64 * 1024));
            await s.flush();
          }
        } on Object {
          if (!gone.isCompleted) gone.complete();
        }
      };
      final r = await relayFor('http://radio.example/paused');
      final sock = await Socket.connect(InternetAddress.loopbackIPv4, r.relay.port);
      sock.write('GET ${r.relay.playUrl.path} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n');
      final sub = sock.listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 300));
      sub.pause(); // mpv's cache is full: the relay and the upstream get paused
      await Future<void>.delayed(const Duration(milliseconds: 800));
      sock.destroy(); // then mpv gives the connection up
      await gone.future.timeout(const Duration(seconds: 5));
    });

    test('closing the relay stops serving and closes upstream connections', () async {
      final net = await fakeNet();
      final closed = Completer<void>();
      net.up.routes['radio.example /endless'] = (req, s) async {
        s.add(latin1.encode('HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\n\r\n'));
        unawaited(net.up.peerClosed(s).whenComplete(() {
          if (!closed.isCompleted) closed.complete();
        }));
        try {
          while (!closed.isCompleted) {
            s.add(fakeAudio(4096));
            await s.flush();
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
        } on Object {
          if (!closed.isCompleted) closed.complete();
        }
      };
      final r = await relayFor('http://radio.example/endless');
      final c = HttpClient()..findProxy = ((_) => 'DIRECT');
      addTearDown(() => c.close(force: true));
      final res = await (await c.getUrl(r.relay.playUrl)).close();
      final sub = res.listen((_) {}, onError: (_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final port = r.relay.port;
      await r.relay.close();
      await closed.future.timeout(const Duration(seconds: 3));
      expect(await portOpen(port), isFalse);
    });
  });

  group('mpv', () {
    test('mpv\'s command line has no URL, only options that keep it on the relay', () {
      final args = mpvArguments(socketPath: '/run/x/mpv.sock', volume: 50, muted: false);
      expect(args.where((a) => a.contains('://')), isEmpty);
      expect(args.where((a) => !a.startsWith('--')), isEmpty);
      for (final o in [
        '--ytdl=no',
        '--load-scripts=no',
        '--load-unsafe-playlists=no',
        '--demuxer=lavf',
        '--curl-max-redirects=0',
        '--no-config',
      ]) {
        expect(args, contains(o));
      }
      final streamOpts = args.firstWhere((a) => a.startsWith('--stream-lavf-o='));
      expect(streamOpts, contains('max_redirects=0'));
      expect(streamOpts, contains('protocol_whitelist=[http,tcp]'));
      final demuxOpts = args.firstWhere((a) => a.startsWith('--demuxer-lavf-o='));
      expect(demuxOpts, contains('protocol_whitelist=[http,tcp,crypto]'));
      expect(demuxOpts, contains('format_whitelist=['));
      for (final f in mpvFormatWhitelist.split(',')) {
        expect(['dash', 'concat', 'imf', 'hds', 'rtsp', 'sdp', 'rtp'], isNot(contains(f)));
      }
      final env = mpvEnvironment({'PATH': '/usr/bin', 'http_proxy': 'http://10.0.0.1:3128', 'HTTPS_PROXY': 'x', 'ALL_PROXY': 'y', 'no_proxy': '*'});
      expect(env.keys.toSet(), {'PATH'});
    });

    group('player with a fake mpv', () {
      late Directory tmp;
      late File log;
      late String fakeMpv;
      setUp(() {
        tmp = Directory.systemTemp.createTempSync('mr-relay');
        Process.runSync('chmod', ['700', tmp.path]);
        log = File('${tmp.path}/log.jsonl');
        fakeMpv = '${tmp.path}/fake-mpv';
        // records argv and IPC commands; on loadfile it fetches the URL like mpv would
        File(fakeMpv).writeAsStringSync('''#!/usr/bin/env python3
import json, os, socket, sys, threading, urllib.request
LOG = ${jsonEncode(log.path)}
def rec(o):
    with open(LOG, 'a') as f: f.write(json.dumps(o) + "\\n")
rec({'argv': sys.argv[1:], 'proxy_env': sorted(k for k in os.environ if k.lower().endswith('_proxy'))})
path = [a.split('=', 1)[1] for a in sys.argv if a.startswith('--input-ipc-server=')][0]
srv = socket.socket(socket.AF_UNIX); srv.bind(path); srv.listen(1)
conn, _ = srv.accept()
def fetch(url):
    try:
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        r = opener.open(url, timeout=5); data = r.read(65536); rec({'fetched': url, 'status': r.status, 'bytes': len(data)})
    except Exception as e:
        rec({'fetched': url, 'error': str(e)})
buf = b''
while True:
    d = conn.recv(65536)
    if not d: break
    buf += d
    while b'\\n' in buf:
        line, buf = buf.split(b'\\n', 1)
        try: cmd = json.loads(line)['command']
        except Exception: continue
        rec({'cmd': cmd})
        try: conn.sendall((json.dumps({'error': 'success', 'request_id': json.loads(line).get('request_id')}) + '\\n').encode())
        except Exception: pass
        if cmd[0] == 'loadfile': threading.Thread(target=fetch, args=(cmd[1],), daemon=True).start()
        if cmd[0] == 'quit': sys.exit(0)
''');
        Process.runSync('chmod', ['755', fakeMpv]);
        addTearDown(() => tmp.deleteSync(recursive: true));
      });

      List<Map<String, dynamic>> entries() => log.existsSync()
          ? [for (final l in log.readAsLinesSync()) jsonDecode(l) as Map<String, dynamic>]
          : [];

      Future<void> waitFor(bool Function() cond) async {
        for (var i = 0; i < 100 && !cond(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(cond(), isTrue);
      }

      test('mpv only gets the relay URL; the relay stops on stop and on the next station', () async {
        final net = await fakeNet();
        net.up.routes['radio.example /one'] = media(fakeAudio(5000));
        net.up.routes['radio.example /two'] = media(fakeAudio(5000));
        final player = MpvRadioPlayer(socketPath: '${tmp.path}/mpv-1.sock', mpvExecutable: fakeMpv);
        addTearDown(player.dispose);
        await player.play(RadioStation(uuid: 'a', name: 'One', streamUrl: 'http://radio.example/one'));
        final first = player.currentRelay!;
        final firstPort = first.port;
        await waitFor(() => entries().any((e) => e['fetched'] != null));
        expect(await portOpen(firstPort), isTrue);
        await player.play(RadioStation(uuid: 'b', name: 'Two', streamUrl: 'http://radio.example/two'));
        final second = player.currentRelay!;
        expect(identical(first, second), isFalse);
        await waitFor(() => first.isClosed);
        expect(await portOpen(firstPort), isFalse);
        expect(await portOpen(second.port), isTrue);
        await player.stop();
        expect(player.currentRelay, isNull);
        await waitFor(() => second.isClosed);
        expect(await portOpen(second.port), isFalse);

        final all = entries();
        final argv = (all.firstWhere((e) => e['argv'] != null)['argv'] as List).cast<String>();
        expect(argv, mpvArguments(socketPath: '${tmp.path}/mpv-1.sock', volume: 80, muted: false));
        expect(argv.where((a) => a.contains('example')), isEmpty);
        expect(all.firstWhere((e) => e['argv'] != null)['proxy_env'], isEmpty);
        final loads = [for (final e in all) if (e['cmd'] is List && (e['cmd'] as List).first == 'loadfile') (e['cmd'] as List)[1] as String];
        expect(loads, hasLength(2));
        for (final u in loads) {
          final uri = Uri.parse(u);
          expect(uri.scheme, 'http');
          expect(uri.host, '127.0.0.1');
          expect(u, isNot(contains('example')));
        }
        expect(Uri.parse(loads[0]).port, firstPort);
        expect(Uri.parse(loads[1]).port, second.port);
        final fetched = all.where((e) => e['fetched'] == loads[0]).first;
        expect(fetched['status'], 200);
      });

      test('a station redirecting into the LAN ends in a clear error, the relay stops', () async {
        final net = await fakeNet();
        net.up.routes['radio.example /evil'] = redirect('http://192.168.178.1/admin');
        final player = MpvRadioPlayer(socketPath: '${tmp.path}/mpv-2.sock', mpvExecutable: fakeMpv);
        addTearDown(player.dispose);
        final error = player.states.firstWhere((s) => s.status == PlaybackStatus.error).timeout(const Duration(seconds: 8));
        await player.play(RadioStation(uuid: 'e', name: 'Evil', streamUrl: 'http://radio.example/evil'));
        final relay = player.currentRelay!;
        final snap = await error;
        expect(snap.errorMessage, relayMsgBlocked);
        expect(player.currentRelay, isNull);
        await waitFor(() => relay.isClosed);
        expect(net.breaches, isEmpty);
        expect(net.up.requests.map((r) => r.host), everyElement('radio.example'));
      });

      test('episodes go through the relay too', () async {
        final net = await fakeNet();
        net.up.routes['cdn.example /ep.mp3'] = media(fakeAudio(5000));
        final player = MpvRadioPlayer(socketPath: '${tmp.path}/mpv-3.sock', mpvExecutable: fakeMpv);
        addTearDown(player.dispose);
        await player.playContribution(const AudioContribution(
          id: 'ep1',
          title: 'Episode',
          showTitle: 'Show',
          broadcaster: 'B',
          audioUrl: 'http://cdn.example/ep.mp3',
          durationSec: 60,
          providerId: 'itunes',
        ));
        await waitFor(() => entries().any((e) => e['fetched'] != null));
        final load = entries().firstWhere((e) => e['cmd'] is List && (e['cmd'] as List).first == 'loadfile')['cmd'] as List;
        expect(Uri.parse(load[1] as String).host, '127.0.0.1');
        expect(net.up.requests.single.path, '/ep.mp3');
      });
    });
  });

  group('Linux peer UID binding', () {
    test('allows same-UID loopback connection via real /proc/net/tcp', () async {
      if (!Platform.isLinux) return;
      final net = await fakeNet();
      final body = fakeAudio(2048);
      net.up.routes['radio.example /audio.mp3'] = media(body);
      final r = await relayFor('http://radio.example/audio.mp3');
      final res = await fetch(r.relay.playUrl);
      expect(res.status, HttpStatus.ok);
      expect(res.body, body);
    });

    test('rejects missing, unreadable, or foreign-UID peer with 403', () async {
      if (!Platform.isLinux) return;
      final net = await fakeNet();
      net.up.routes['radio.example /audio.mp3'] = media(fakeAudio(1024));
      final tmp = Directory.systemTemp.createTempSync('relay-uid-test-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final fakeProc = File('${tmp.path}/tcp');
      fakeProc.writeAsStringSync(
        '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n',
      );
      final r = await StreamRelay.start(
        Uri.parse('http://radio.example/audio.mp3'),
        procNetTcpPath: fakeProc.path,
        localUidOverride: 1000,
      );
      addTearDown(r.close);

      // Missing row -> 403
      expect((await fetch(r.playUrl)).status, HttpStatus.forbidden);

      // Foreign UID -> 403 even with valid bearer token
      final srvHex = StreamRelay.procTcpAddr(InternetAddress.loopbackIPv4, r.port)!;
      final sock = await Socket.connect(InternetAddress.loopbackIPv4, r.port);
      addTearDown(sock.destroy);
      final cliHex = StreamRelay.procTcpAddr(InternetAddress.loopbackIPv4, sock.port)!;
      fakeProc.writeAsStringSync(
        '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n'
        '   0: $cliHex $srvHex 01 00000000:00000000 00:00000000 00000000  1001 0 1 1 0\n',
      );
      sock.write('GET ${r.playUrl.path} HTTP/1.1\r\nHost: 127.0.0.1:${r.port}\r\n\r\n');
      await sock.flush();
      final resp = utf8.decode(await sock.first);
      expect(resp, startsWith('HTTP/1.1 403 Forbidden'));

      // Matching UID in fake file -> 200 OK
      final okSock = await Socket.connect(InternetAddress.loopbackIPv4, r.port);
      addTearDown(okSock.destroy);
      final okCliHex = StreamRelay.procTcpAddr(InternetAddress.loopbackIPv4, okSock.port)!;
      fakeProc.writeAsStringSync(
        '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n'
        '   0: $okCliHex $srvHex 01 00000000:00000000 00:00000000 00000000  1000 0 1 1 0\n',
      );
      okSock.write('GET ${r.playUrl.path} HTTP/1.1\r\nHost: 127.0.0.1:${r.port}\r\n\r\n');
      await okSock.flush();
      final okResp = utf8.decode(await okSock.first, allowMalformed: true);
      expect(okResp, startsWith('HTTP/1.1 200 OK'));

      // Unreadable /proc/net/tcp -> 403
      final rMissing = await StreamRelay.start(
        Uri.parse('http://radio.example/audio.mp3'),
        procNetTcpPath: '${tmp.path}/does-not-exist',
        localUidOverride: 1000,
      );
      addTearDown(rMissing.close);
      expect((await fetch(rMissing.playUrl)).status, HttpStatus.forbidden);
    });
  });
}
