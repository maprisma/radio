// 0.9.11 (port of Earth Radio Map 0.7.15, marketplace review #16741 round 3):
// 1. A model server's owner is checked on the connection itself (checkLoopbackPeer, after
//    connecting, before the first byte). Saved favorites never go to a model server at all
//    (agy r1: a consent could only follow the address); they go only to tool-less agents.
// 2. A failed timer activation is "failed" (shown, retried), never "armed"; matching unit
//    files do not suppress the retry: only an activation this object completed counts.
// 3. Every prompt carries web data (stations, guides): agents that keep tools (Copilot,
//    Codex, agy …) are never ready and are refused before anything is sent.
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/ai.dart' show parseHelpersCatalog, shippedHelpersCatalog;
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// `/proc/net/tcp` hex of an IPv4 address and port (host byte order: little endian here).
String _hex4(InternetAddress a, int port) {
  final b = a.rawAddress;
  final word = [b[3], b[2], b[1], b[0]].map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${word.toUpperCase()}:${port.toRadixString(16).toUpperCase().padLeft(4, '0')}';
}

String _line(String local, String remote, String state, int uid) =>
    '   0: $local $remote $state 00000000:00000000 00:00000000 00000000  $uid        0 1 1 0000000000000000 20 4 0 10 -1';

const _header =
    '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode';

Matcher _aiError(String message) =>
    throwsA(isA<RadioAiError>().having((e) => e.message, 'message', message));

void main() {
  final lo = InternetAddress.loopbackIPv4;

  group('owner of the accepting socket', () {
    late Directory proc;
    setUp(() => proc = Directory.systemTemp.createTempSync('radio-proc-'));
    tearDown(() => proc.deleteSync(recursive: true));

    test('only the server side of exactly this connection counts', () {
      File(p.join(proc.path, 'tcp')).writeAsStringSync([
        _header,
        _line(_hex4(lo, 8080), '00000000:0000', '0A', 1000), // the listener seen earlier
        _line(_hex4(lo, 8080), _hex4(lo, 40001), '01', 1234), // accepted our connection
        _line(_hex4(lo, 40001), _hex4(lo, 8080), '01', 1000), // our own (client) side
        _line(_hex4(lo, 8080), _hex4(lo, 40002), '06', 0), // TIME_WAIT of another one
        _line(_hex4(lo, 8080), _hex4(lo, 40003), '01', 1000), // another connection
      ].join('\n'));
      expect(acceptingOwners(8080, lo, 40001, procNet: proc.path), [1234]);
      expect(acceptingOwners(8080, lo, 40002, procNet: proc.path), isEmpty);
      // tcp6 is optional; tcp missing: cannot tell
      File(p.join(proc.path, 'tcp')).deleteSync();
      expect(acceptingOwners(8080, lo, 40001, procNet: proc.path), isNull);
    });

    test('a dual-stack listener (IPv4-mapped in tcp6) is found too', () {
      File(p.join(proc.path, 'tcp')).writeAsStringSync('$_header\n');
      // ::ffff:127.0.0.1 in host-order words: 00000000 00000000 FFFF0000 0100007F
      const mapped = '0000000000000000FFFF00000100007F';
      File(p.join(proc.path, 'tcp6')).writeAsStringSync([
        _header,
        _line('$mapped:1F90', '$mapped:9C41', '01', 4321),
      ].join('\n'));
      expect(acceptingOwners(8080, lo, 0x9C41, procNet: proc.path), [4321]);
    });

    test('a real loopback connection: own account passes, anybody else is refused', () async {
      final server = await ServerSocket.bind(lo, 0);
      addTearDown(server.close);
      final accepted = <Socket>[];
      server.listen(accepted.add); // kept open: the server side stays ESTABLISHED
      addTearDown(() {
        for (final s in accepted) {
          s.destroy();
        }
      });
      final socket = await Socket.connect(lo, server.port);
      addTearDown(socket.destroy);
      final me = acceptingOwners(server.port, socket.address, socket.port)!.single;
      await checkLoopbackPeer(socket, server.port, uid: me);
      // the same connection seen from another account: not its own listener
      if (me > systemUidMax) {
        await expectLater(
          checkLoopbackPeer(socket, server.port, uid: me + 1),
          throwsA(isA<LoopbackPeerRefused>()),
        );
      }
      // a port this socket is not connected to: cannot tell
      await expectLater(
        checkLoopbackPeer(socket, server.port + 1, uid: me, tries: 1),
        throwsA(isA<LoopbackPeerRefused>()),
      );
    });
  });

  group('runner: nothing is written before the connection check', () {
    late ServerSocket server;
    late List<int> received;
    late Directory tmp;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('radio-peer-');
      received = [];
      server = await ServerSocket.bind(lo, 0);
      server.listen((c) {
        c.listen((data) {
          received.addAll(data);
          final body = jsonEncode({
            'choices': [
              {'message': {'content': 'ok'}},
            ],
          });
          c.write('HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n'
              'Content-Length: ${utf8.encode(body).length}\r\nConnection: close\r\n\r\n$body');
          c.close();
        }, onError: (_) {});
      });
    });
    tearDown(() async {
      await server.close();
      tmp.deleteSync(recursive: true);
    });

    SystemRadioAskRunner runner({bool refuse = false}) => SystemRadioAskRunner(
      home: tmp.path,
      environment: {'HOME': tmp.path, 'PATH': '/usr/bin:/bin'},
      llamaPort: server.port,
      probeLocalServers: false,
      // the listener looked fine before connecting (a replacement takes the port after it)
      trustPort: (_) => true,
      // refuse: the accepting socket belongs to another account
      checkPeer: refuse
          ? (socket, port) async => throw LoopbackPeerRefused('Port $port is not your model server.')
          : null,
    );

    test('a question reaches the server only after the check on this connection', () async {
      // real check: this test's own listener
      expect(await runner().askRaw(helperId: 'llama:m', helperName: 'm', prompt: 'jazz?'), 'ok');
      expect(utf8.decode(received, allowMalformed: true), contains('jazz?'));
      // the accepting socket is someone else's: nothing is sent
      received.clear();
      await expectLater(
        runner(refuse: true).askRaw(helperId: 'llama:m', helperName: 'm', prompt: 'jazz?'),
        _aiError('Port ${server.port} is not your model server.'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(received, isEmpty, reason: 'not one byte before the check');
    });

    test('saved favorites never go to a model server, even with a stored approval', () async {
      for (final id in ['llama:m', 'lmstudio:m', 'ollama:m']) {
        await expectLater(
          runner().askRaw(
            helperId: id,
            helperName: 'm',
            prompt: 'Favorites: Secret Kitchen Radio',
            withFavorites: true,
            favoritesApprovedFor: id,
          ),
          _aiError(radioAiNotApprovedError),
          reason: id,
        );
        await expectLater(
          runner().ask(
            helperId: id,
            helperName: 'm',
            category: RadioAiCategory.values.first,
            userPrompt: 'jazz?',
            languageCode: 'en',
            includeFavorites: true,
            favoritesApprovedFor: id,
          ),
          _aiError(radioAiNotApprovedError),
          reason: id,
        );
        expect(radioHelperTakesPrivateData(id), isFalse);
        expect(radioPrivateDataApproved(id, id), isFalse);
        // no consent key for a server, and a stored one (0.9.10) does not carry over
        expect(aiHelperConsentKey(RadioAiHelper(id: id, name: id)), '');
        expect(
          approvedFavoritesHelperId({
            'ai_share_favorites': true,
            'ai_share_favorites_helper': '$id|127.0.0.1:8080|approved',
          }),
          '',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(received, isEmpty);
      // the tool-less agents keep the per-helper consent
      for (final id in ['claude', 'pi', 'hermes', 'omp']) {
        expect(radioHelperTakesPrivateData(id), isTrue);
        expect(aiHelperConsentKey(RadioAiHelper(id: id, name: id)), '$id|agent|approved');
        expect(
          approvedFavoritesHelperId({
            'ai_share_favorites': true,
            'ai_share_favorites_helper': '$id|agent|approved',
          }),
          id,
        );
      }
    });
  });

  group('agents that keep tools', () {
    late Directory tmp;
    late Directory bin;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('radio-tools-');
      bin = Directory(p.join(tmp.path, 'bin'))..createSync();
      for (final name in ['copilot', 'codex', 'agy', 'cursor-agent', 'grok', 'openclaw', 'claude', 'omp']) {
        final f = File(p.join(bin.path, name))
          ..writeAsStringSync('#!/bin/sh\ntouch "${tmp.path}/$name.ran"\nprintf ok\n');
        chmodPath(f.path, 0x1ed);
      }
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    SystemRadioAskRunner runner() => SystemRadioAskRunner(
      home: tmp.path,
      environment: {'HOME': tmp.path, 'PATH': '${bin.path}:/usr/bin:/bin', 'ANTHROPIC_API_KEY': 'x'},
      probeLocalServers: false,
      catalogOverride: shippedHelpersCatalog,
    );

    test('are refused before anything runs, in both send paths', () async {
      final r = runner();
      for (final id in ['copilot', 'codex', 'agy', 'cursor-agent', 'grok', 'openclaw']) {
        await expectLater(
          r.askRaw(helperId: id, helperName: id, prompt: 'guide: <programme description>'),
          _aiError(radioAiToolsError),
          reason: id,
        );
        await expectLater(
          r.ask(
            helperId: id,
            helperName: id,
            category: RadioAiCategory.values.first,
            userPrompt: 'jazz?',
            languageCode: 'en',
          ),
          _aiError(radioAiToolsError),
          reason: id,
        );
        expect(File(p.join(tmp.path, '$id.ran')).existsSync(), isFalse, reason: id);
      }
      expect(r.busy, isFalse);
    });

    test('are listed as not usable, never ready or chosen', () async {
      final found = await runner().discoverHelpers();
      final byId = {for (final h in found) h.id: h};
      for (final id in ['copilot', 'codex', 'agy', 'cursor-agent', 'grok', 'openclaw']) {
        expect(byId[id]!.installed, isTrue, reason: id);
        expect(byId[id]!.hasTools, isTrue, reason: id);
        expect(byId[id]!.ready, isFalse, reason: id);
        expect(byId[id]!.note, radioAiToolsError);
      }
      expect(byId['claude']!.ready, isTrue);
      expect(byId['claude']!.hasTools, isFalse);
      expect(byId['omp']!.ready, isTrue);
      expect(readyHelperIds(found), isNot(contains('copilot')));
      expect(resolveRadioAiHelper(appHelper: 'copilot', helpers: found), isNull);
      expect(resolveRadioAiHelper(helpers: found)?.id, 'claude');
    });

    test('sealed: model servers and the agents whose argv switches every tool off', () {
      for (final id in ['claude', 'pi', 'hermes', 'omp', 'llama:m', 'lmstudio:m', 'ollama:m']) {
        expect(radioHelperSealed(id), isTrue, reason: id);
      }
      for (final id in ['copilot', 'codex', 'agy', 'cursor-agent', 'grok', 'openclaw', 'gemini', 'nope']) {
        expect(radioHelperSealed(id), isFalse, reason: id);
      }
      // omp only with exactly its tool-less argv
      final changed = parseHelpersCatalog(jsonEncode({
        'version': 999,
        'helpers': [
          {
            'id': 'omp',
            'command': 'omp',
            'ask': {
              'argv': ['omp', '-p', '--no-extensions'],
              'stdin': true,
            },
          },
        ],
      }))!;
      expect(radioHelperSealed('omp', catalog: changed), isFalse);
    });
  });

  group('systemd timer failures', () {
    late Directory tmp;
    late List<List<String>> calls;
    late Set<String> failing;
    late ScheduleTimerSync sync;
    final now = DateTime.utc(2026, 12, 3, 12).millisecondsSinceEpoch ~/ 1000;
    final book = ScheduleBook(
      paused: false,
      entries: [
        ScheduleEntry(
          id: 'sched-00000000000a',
          station: RadioStation(uuid: 'a', name: 'A', streamUrl: 'https://a.example/live.mp3'),
          rule: ScheduleRule.once(now + 3600),
          nextFireEpoch: now + 3600,
          enabled: true,
        ),
      ],
    );

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('radio-units-');
      calls = [];
      failing = {};
      sync = ScheduleTimerSync(
        unitDir: p.join(tmp.path, 'systemd', 'user'),
        executable: '/opt/maprisma-radio/maprisma-radio',
        runner: (args) async {
          calls.add(args);
          return failing.contains(args.first) ? 1 : 0;
        },
        clock: () => now,
      );
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('a failed step is "failed", and matching files do not suppress the retry', () async {
      for (final step in ['daemon-reload', 'enable', 'restart']) {
        failing = {step, 'is-enabled', 'is-active'}; // the timer is not running (yet)
        calls.clear();
        expect(await sync.sync(book), ScheduleTimerSyncOutcome.failed, reason: step);
        expect(scheduleTimerNotArmed(ScheduleTimerSyncOutcome.failed), isTrue);
        // the unit files are in place now; the next sync still sees the timer not running
        calls.clear();
        expect(await sync.sync(book), ScheduleTimerSyncOutcome.failed, reason: step);
        expect(calls.map((c) => c.first), contains(step));
      }
      failing = {'is-active'}; // files match, timer not active: activated again
      calls.clear();
      expect(await sync.sync(book), ScheduleTimerSyncOutcome.armed);
      expect(calls, anyElement(equals(['restart', scheduleTimerName])));
      failing = {};
      calls.clear();
      expect(await sync.sync(book), ScheduleTimerSyncOutcome.unchanged);
      expect(calls, [
        ['is-enabled', '--quiet', scheduleTimerName],
        ['is-active', '--quiet', scheduleTimerName],
      ]);
    });

    test('after a failed daemon-reload an old timer that is still active is not trusted', () async {
      expect(await sync.sync(book), ScheduleTimerSyncOutcome.armed);
      // a new start time is written, daemon-reload fails: systemd still runs the OLD timer,
      // so is-enabled / is-active succeed
      final later = ScheduleBook(
        paused: false,
        entries: [
          for (final e in book.entries)
            ScheduleEntry(
              id: e.id,
              station: e.station,
              rule: ScheduleRule.once(now + 7200),
              nextFireEpoch: now + 7200,
              enabled: true,
            ),
        ],
      );
      failing = {'daemon-reload'};
      expect(await sync.sync(later), ScheduleTimerSyncOutcome.failed);
      failing = {};
      calls.clear();
      // the files match now, the old timer looks active: activated again all the same
      expect(await sync.sync(later), ScheduleTimerSyncOutcome.armed);
      expect(calls, anyElement(equals(['daemon-reload'])));
      expect(calls, anyElement(equals(['restart', scheduleTimerName])));
      calls.clear();
      expect(await sync.sync(later), ScheduleTimerSyncOutcome.unchanged);
    });

    test('a new process (a new object) activates once even when files match and the timer runs', () async {
      expect(await sync.sync(book), ScheduleTimerSyncOutcome.armed);
      final fresh = ScheduleTimerSync(
        unitDir: sync.unitDir,
        executable: sync.executable,
        runner: (args) async {
          calls.add(args);
          return 0;
        },
        clock: () => now,
      );
      calls.clear();
      expect(await fresh.sync(book), ScheduleTimerSyncOutcome.armed);
      expect(calls, anyElement(equals(['restart', scheduleTimerName])));
      calls.clear();
      expect(await fresh.sync(book), ScheduleTimerSyncOutcome.unchanged);
      expect(calls, hasLength(2));
    });

    test('a systemctl that cannot run (null) is a failure too', () async {
      final none = ScheduleTimerSync(
        unitDir: sync.unitDir,
        executable: sync.executable,
        runner: (args) async => null,
        clock: () => now,
      );
      expect(await none.sync(book), ScheduleTimerSyncOutcome.failed);
      expect(await none.sync(book), ScheduleTimerSyncOutcome.failed);
    });

    test('outcomes that leave no timer', () {
      for (final o in ScheduleTimerSyncOutcome.values) {
        expect(
          scheduleTimerNotArmed(o),
          o == ScheduleTimerSyncOutcome.failed || o == ScheduleTimerSyncOutcome.conflict,
          reason: o.name,
        );
      }
      expect(scheduleTimerNotArmed(null), isFalse);
    });
  });
}
