// maprisma-kit v0.3.4: a catalog helper gets the question only on stdin (never in
// argv), and stream-json helpers (like agy) receive one NDJSON user message on stdin
// and answer with their final result event.
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/ai.dart' show parseHelpersCatalog;
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _question = 'Which stations play SECRET-QUESTION-42?';

void main() {
  late Directory tmp;
  late Directory bin;
  late SystemRadioAskRunner runner;

  /// A helper script that records its argv and stdin, then prints [reply].
  void fake(String name, String reply) {
    final cat = whichCommand('cat')!;
    final script = File(p.join(bin.path, name))
      ..writeAsStringSync(
        '#!/bin/sh\n'
        'printf "%s\\n" "\$@" > "${tmp.path}/$name.argv"\n'
        '"$cat" > "${tmp.path}/$name.stdin"\n'
        "printf '%s' '$reply'\n",
      );
    chmodPath(script.path, 0x1ed);
  }

  Future<String> ask(String helperId) => runner.askRaw(
    helperId: helperId,
    helperName: helperId,
    prompt: _question,
  );

  Matcher aiError(String message) =>
      throwsA(isA<RadioAiError>().having((e) => e.message, 'message', message));

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('radio-kit034-');
    bin = Directory(p.join(tmp.path, 'bin'))..createSync();
    final catalog = parseHelpersCatalog(
      jsonEncode({
        'version': 999,
        'helpers': [
          {
            'id': 'omp',
            'command': 'omp',
            'ask': {
              'argv': ['omp', '-p', '--no-tools', '--no-extensions'],
              'stdin': true,
            },
          },
          {
            'id': 'fakeagy',
            'command': 'fakeagy',
            'ask': {
              'argv': [
                'fakeagy',
                '--input-format',
                'stream-json',
                '--output-format',
                'stream-json',
              ],
              'stdin': true,
            },
          },
          // an old (v3) entry with the prompt in argv is dropped by the kit
          {
            'id': 'fakeargv',
            'command': 'fakeargv',
            'ask': {
              'argv': ['fakeargv', '-p', '{prompt}'],
            },
          },
        ],
      }),
    )!;
    runner = SystemRadioAskRunner(
      home: tmp.path,
      environment: {'HOME': tmp.path, 'PATH': '${bin.path}:/usr/bin:/bin'},
      probeLocalServers: false,
      catalogOverride: catalog,
    );
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('a catalog helper never gets the question in argv, only on stdin', () async {
    fake('fakeargv', 'should never run');
    await expectLater(ask('fakeargv'), aiError('Unknown AI helper.'));
    expect(File(p.join(tmp.path, 'fakeargv.argv')).existsSync(), isFalse);

    fake('omp', 'Try jazz.');
    expect(await ask('omp'), 'Try jazz.');
    final argv = File(p.join(tmp.path, 'omp.argv')).readAsStringSync();
    expect(argv, isNot(contains('SECRET-QUESTION-42')));
    expect(argv.trim().split('\n'), ['-p', '--no-tools', '--no-extensions']);
    expect(
      File(p.join(tmp.path, 'omp.stdin')).readAsStringSync(),
      _question,
    );
  });

  test('an agy-format helper gets one NDJSON message on stdin and answers with its result event', () async {
    final result = jsonEncode({
      'event': 'result',
      'result': {'status': 'SUCCESS', 'response': 'Try Swiss Jazz.'},
    });
    fake('fakeagy', '{"event":"start"}\n$result\n');
    expect(await ask('fakeagy'), 'Try Swiss Jazz.');
    expect(
      File(p.join(tmp.path, 'fakeagy.argv')).readAsStringSync(),
      isNot(contains('SECRET-QUESTION-42')),
    );
    final stdinText = File(p.join(tmp.path, 'fakeagy.stdin')).readAsStringSync();
    final msg = jsonDecode(stdinText.trim()) as Map<String, dynamic>;
    expect(msg['event'], 'user');
    final content = ((msg['message'] as Map)['content'] as List).single as Map;
    expect(content['text'], _question);

    final failed = jsonEncode({
      'event': 'result',
      'result': {'status': 'ERROR', 'error': 'not signed in'},
    });
    fake('fakeagy', '$failed\n');
    await expectLater(ask('fakeagy'), aiError('not signed in'));

    fake('fakeagy', 'plain text, no events');
    await expectLater(ask('fakeagy'), aiError('The AI helper gave no answer.'));
  });
}
