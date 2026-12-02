// Silent end-to-end checks with the installed mpv (null audio output, no window, no terminal
// input): media, HLS, ICY titles and seeking work through the relay, and mpv's own options keep
// it from following redirects or manifests to other servers. Skipped without mpv and ffmpeg.
@Tags(['mpv'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:test/test.dart';

import 'relay_0_8_0_test.dart' show fakeNet, media, text;

String? _which(String cmd) {
  final r = Process.runSync('sh', ['-c', 'command -v $cmd']);
  final out = (r.stdout as String).trim();
  return r.exitCode == 0 && out.isNotEmpty ? out : null;
}

final String? _mpv = _which('mpv');
final String? _ffmpeg = _which('ffmpeg');

/// mpv as the app starts it, but silent and for a short run of [url].
Future<ProcessResult> runMpv(String url, {List<String> extra = const [], Duration timeout = const Duration(seconds: 30)}) async {
  final args = [
    for (final a in mpvArguments(socketPath: '/nonexistent', volume: 0, muted: true))
      if (!a.startsWith('--input-ipc-server') && a != '--idle=yes' && a != '--no-terminal') a,
    '--idle=no',
    '--ao=null',
    '--vo=null',
    '--no-input-terminal',
    '--msg-level=all=info',
    ...extra,
    url,
  ];
  final p = await Process.start(_mpv!, args, environment: mpvEnvironment(Platform.environment), includeParentEnvironment: false);
  final out = StringBuffer();
  final a = p.stdout.transform(utf8.decoder).listen(out.write);
  final b = p.stderr.transform(utf8.decoder).listen(out.write);
  final code = await p.exitCode.timeout(timeout, onTimeout: () {
    p.kill(ProcessSignal.sigkill);
    return -1;
  });
  await a.cancel();
  await b.cancel();
  return ProcessResult(p.pid, code, out.toString(), '');
}

void main() {
  final skip = _mpv == null || _ffmpeg == null ? 'mpv or ffmpeg not installed' : null;
  late Directory tmp;
  setUpAll(() {
    if (skip != null) return;
    tmp = Directory.systemTemp.createTempSync('mr-mpv');
    Process.runSync(_ffmpeg!, ['-v', 'error', '-f', 'lavfi', '-i', 'sine=frequency=440:duration=4', '-c:a', 'libmp3lame', '-b:a', '64k', '${tmp.path}/a.mp3']);
    Process.runSync(_ffmpeg!, ['-v', 'error', '-f', 'lavfi', '-i', 'sine=frequency=220:duration=900', '-c:a', 'libmp3lame', '-b:a', '128k', '${tmp.path}/long.mp3']);
    Directory('${tmp.path}/hls').createSync();
    Process.runSync(_ffmpeg!, [
      '-v', 'error', '-f', 'lavfi', '-i', 'sine=frequency=330:duration=4', '-c:a', 'aac', '-b:a', '64k',
      '-f', 'hls', '-hls_time', '1', '-hls_list_size', '0', '-hls_segment_filename', '${tmp.path}/hls/seg%d.ts', '${tmp.path}/hls/index.m3u8',
    ]);
  });
  tearDownAll(() {
    if (skip == null) tmp.deleteSync(recursive: true);
  });

  test('an mp3 stream with ICY titles plays through the relay', () async {
    final net = await fakeNet();
    final audio = File('${tmp.path}/a.mp3').readAsBytesSync();
    const metaint = 4096;
    final meta = utf8.encode("StreamTitle='Relay Test Song';");
    final blocks = (meta.length + 15) ~/ 16;
    final metaBlock = [blocks, ...meta, ...List.filled(blocks * 16 - meta.length, 0)];
    net.up.routes['radio.example /live'] = (req, s) async {
      final icy = req.headers['icy-metadata'] == '1';
      s.add(latin1.encode('ICY 200 OK\r\nicy-name: Relay FM\r\ncontent-type: audio/mpeg\r\n${icy ? 'icy-metaint: $metaint\r\n' : ''}\r\n'));
      for (var i = 0; i < audio.length; i += metaint) {
        s.add(audio.sublist(i, i + metaint > audio.length ? audio.length : i + metaint));
        if (icy) s.add(metaBlock);
      }
      await s.flush();
      await s.close();
    };
    final refusals = <String>[];
    final relay = await StreamRelay.start(Uri.parse('http://radio.example/live'), onRefused: refusals.add);
    addTearDown(relay.close);
    final r = await runMpv(relay.playUrl.toString(), extra: ['--length=2']);
    expect(r.exitCode, 0, reason: r.stdout as String);
    expect(r.stdout as String, contains('Relay Test Song'));
    expect(net.up.requests.first.headers['icy-metadata'], '1');
    expect(refusals, isEmpty);
    expect(net.breaches, isEmpty);
  }, skip: skip);

  test('HLS (master, variant, segments) plays through the relay', () async {
    final net = await fakeNet();
    final dir = '${tmp.path}/hls';
    net.up.routes['hls.example /live/master.m3u8'] = text(
      '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=64000,CODECS="mp4a.40.2"\nhttps://cdn.example/v/index.m3u8\n',
      type: 'application/vnd.apple.mpegurl',
    );
    // the variant URL is https upstream: route it via plain http for the fake (TLS is not faked)
    net.up.routes['hls.example /live/master.m3u8'] = text(
      '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=64000,CODECS="mp4a.40.2"\nhttp://cdn.example/v/index.m3u8\n',
      type: 'application/vnd.apple.mpegurl',
    );
    net.up.routes['cdn.example /v/index.m3u8'] = text(File('$dir/index.m3u8').readAsStringSync(), type: 'application/vnd.apple.mpegurl');
    for (final f in Directory(dir).listSync().whereType<File>().where((f) => f.path.endsWith('.ts'))) {
      net.up.routes['cdn.example /v/${f.uri.pathSegments.last}'] = media(f.readAsBytesSync(), type: 'video/mp2t');
    }
    final refusals = <String>[];
    final relay = await StreamRelay.start(Uri.parse('http://hls.example/live/master.m3u8'), onRefused: refusals.add);
    addTearDown(relay.close);
    final r = await runMpv(relay.playUrl.toString(), extra: ['--length=2.5']);
    expect(r.exitCode, 0, reason: r.stdout as String);
    expect(refusals, isEmpty);
    expect(net.up.requests.where((q) => q.path.endsWith('.ts')), isNotEmpty);
    expect(net.breaches, isEmpty);
  }, skip: skip);

  test('an episode starts mid-file through the relay; mpv\'s Range header reaches upstream', () async {
    final net = await fakeNet();
    final audio = File('${tmp.path}/long.mp3').readAsBytesSync();
    net.up.routes['cdn.example /ep.mp3'] = (req, s) async {
      final m = RegExp(r'^bytes=(\d+)-').firstMatch(req.headers['range'] ?? '');
      final start = m == null ? 0 : int.parse(m.group(1)!);
      final body = audio.sublist(start);
      s.add(latin1.encode(m == null
          ? 'HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nAccept-Ranges: bytes\r\nContent-Length: ${body.length}\r\n\r\n'
          : 'HTTP/1.1 206 Partial Content\r\nContent-Type: audio/mpeg\r\nAccept-Ranges: bytes\r\n'
              'Content-Range: bytes $start-${audio.length - 1}/${audio.length}\r\nContent-Length: ${body.length}\r\n\r\n'));
      s.add(body);
      try {
        await s.flush();
        await s.close();
      } on Object {
        s.destroy();
      }
    };
    final relay = await StreamRelay.start(Uri.parse('http://cdn.example/ep.mp3'));
    addTearDown(relay.close);
    final r = await runMpv(relay.playUrl.toString(), extra: ['--start=850', '--length=0.5']);
    expect(r.exitCode, 0, reason: r.stdout as String);
    expect(net.up.requests.map((q) => q.headers['range']), contains('bytes=0-'));
    expect(net.breaches, isEmpty);
  }, skip: skip);

  test('an ID3-prefixed playlist through the relay never makes mpv connect elsewhere', () async {
    final net = await fakeNet();
    final second = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var hits = 0;
    second.listen((req) {
      hits++;
      req.response.close();
    });
    addTearDown(() => second.close(force: true));
    final pl = utf8.encode('#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nhttp://127.0.0.1:${second.port}/a.ts\n#EXT-X-ENDLIST\n');
    final tag = [0x49, 0x44, 0x33, 3, 0, 0, 0, 0, 0x07, 0x68, ...List.filled(1000, 0)];
    net.up.routes['radio.example /x.m3u8'] = media([...tag, ...pl], type: 'application/octet-stream');
    final refusals = <String>[];
    final relay = await StreamRelay.start(Uri.parse('http://radio.example/x.m3u8'), onRefused: refusals.add);
    addTearDown(relay.close);
    await runMpv(relay.playUrl.toString(), extra: ['--length=1'], timeout: const Duration(seconds: 20));
    expect(hits, 0);
    expect(refusals, isNotEmpty);
  }, skip: skip);

  test('HLS attribute tricks through the relay never make mpv connect elsewhere', () async {
    final net = await fakeNet();
    final second = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var hits = 0;
    second.listen((req) {
      hits++;
      req.response.close();
    });
    addTearDown(() => second.close(force: true));
    final dir = '${tmp.path}/hls';
    final segs = File('$dir/index.m3u8').readAsStringSync();
    final evil = 'http://127.0.0.1:${second.port}/k';
    for (final line in [
      '#EXT-X-KEY:METHOD=AES-128,FOO="\\",BAR=",URI=$evil,Z="',
      '#EXT-X-KEY:METHOD=AES-128,FOO=bar URI=$evil',
      '#EXT-X-MAP:FOO=bar URI=$evil',
    ]) {
      final body = segs.replaceFirst('#EXTM3U\n', '#EXTM3U\n$line\n');
      net.up.routes['cdn.example /v/index.m3u8'] = text(body, type: 'application/vnd.apple.mpegurl');
      for (final f in Directory(dir).listSync().whereType<File>().where((f) => f.path.endsWith('.ts'))) {
        net.up.routes['cdn.example /v/${f.uri.pathSegments.last}'] = media(f.readAsBytesSync(), type: 'video/mp2t');
      }
      final refusals = <String>[];
      final relay = await StreamRelay.start(Uri.parse('http://cdn.example/v/index.m3u8'), onRefused: refusals.add);
      addTearDown(relay.close);
      await runMpv(relay.playUrl.toString(), extra: ['--length=1'], timeout: const Duration(seconds: 20));
      expect(hits, 0, reason: line);
      expect(refusals, [relayMsgHlsTag], reason: line);
    }
  }, skip: skip);

  group('mpv options alone (defence in depth, no relay)', () {
    late HttpServer first;
    late HttpServer second;
    var secondHits = 0;
    late String Function(int port) body;
    late String contentType;
    late int status;
    setUp(() async {
      secondHits = 0;
      second = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      second.listen((req) {
        secondHits++;
        req.response.close();
      });
      first = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      first.listen((req) {
        req.response.statusCode = status;
        if (status == 302) {
          req.response.headers.set('location', 'http://127.0.0.1:${second.port}/x.mp3');
        } else {
          req.response.headers.contentType = ContentType.parse(contentType);
          req.response.write(body(second.port));
        }
        req.response.close();
      });
      addTearDown(() async {
        await first.close(force: true);
        await second.close(force: true);
      });
    });

    final cases = <String, (int, String, String Function(int))>{
      'redirect': (302, 'audio/mpeg', (p) => ''),
      'pls': (200, 'audio/x-scpls', (p) => '[playlist]\nNumberOfEntries=1\nFile1=http://127.0.0.1:$p/x.mp3\n'),
      'm3u': (200, 'audio/mpegurl', (p) => 'http://127.0.0.1:$p/x.mp3\n'),
      'dash': (200, 'audio/mpeg', (p) => '<?xml version="1.0"?><MPD xmlns="urn:mpeg:dash:schema:mpd:2011" profiles="urn:mpeg:dash:profile:isoff-on-demand:2011" type="static" mediaPresentationDuration="PT10S"><Period><AdaptationSet mimeType="audio/mp4"><Representation id="a" bandwidth="1000"><BaseURL>http://127.0.0.1:$p/a.mp4</BaseURL></Representation></AdaptationSet></Period></MPD>'),
      'concat': (200, 'audio/mpeg', (p) => 'ffconcat version 1.0\nfile http://127.0.0.1:$p/a.mp3\n'),
    };
    for (final c in cases.entries) {
      test('${c.key}: mpv never contacts the second server', () async {
        status = c.value.$1;
        contentType = c.value.$2;
        body = c.value.$3;
        await runMpv('http://127.0.0.1:${first.port}/stream', extra: ['--length=1'], timeout: const Duration(seconds: 20));
        expect(secondHits, 0);
      }, skip: skip);
    }
  });
}
