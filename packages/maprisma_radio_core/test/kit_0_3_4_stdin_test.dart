// maprisma-kit v0.3.4: a catalog helper gets the question only on stdin (never in
// argv). 0.9.11: only a catalog agent without tools (Oh My Pi with its tool-less argv) is
// asked at all; agy (stream-json) and any other catalog agent are refused before they run.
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

  test('an agy-format helper keeps tools: refused before it runs (0.9.11)', () async {
    fake('fakeagy', '{"event":"start"}\n');
    await expectLater(ask('fakeagy'), aiError(radioAiToolsError));
    expect(File(p.join(tmp.path, 'fakeagy.argv')).existsSync(), isFalse);
    expect(File(p.join(tmp.path, 'fakeagy.stdin')).existsSync(), isFalse);
  });
}
