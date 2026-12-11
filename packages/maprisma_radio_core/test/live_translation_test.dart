import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:test/test.dart';

void main() {
  group('Live translation helpers', () {
    test('isLoopbackRelayUrl accepts only 127.0.0.1 with explicit port', () {
      expect(isLoopbackRelayUrl('http://127.0.0.1:43210/s/token'), isTrue);
      expect(isLoopbackRelayUrl('https://example.com/stream.mp3'), isFalse);
      expect(isLoopbackRelayUrl('http://192.168.1.10:8000/stream'), isFalse);
      expect(isLoopbackRelayUrl('http://127.0.0.1/stream'), isFalse);
    });

    test('cleanWhisperTranscript removes blank markers and formats markdown', () {
      expect(
        cleanWhisperTranscript('[BLANK_AUDIO]  こんにちは  (music)  世界! '),
        'こんにちは 世界!',
      );
      final md = formatTranscriptMarkdown(
        const [
          TranslationCaption(
            id: 'c1',
            timestampIso: '2026-12-11T12:00:00Z',
            sourceLang: 'ja',
            targetLang: 'de',
            originalText: 'こんにちは世界',
            translatedText: 'Hallo Welt',
            engineName: 'Pi',
          ),
        ],
        title: 'NHK Radio',
      );
      expect(md, contains('# NHK Radio'));
      expect(md, contains('Hallo Welt'));
      expect(md, contains('> こんにちは世界'));
    });

    test('bestMultilingualModelPath prefers large-v3-turbo over base and .en', () {
      const status = WhisperSetupStatus(
        binaryPath: '/bin/whisper-server',
        cliPath: '/bin/whisper-cli',
        ffmpegPath: '/usr/bin/ffmpeg',
        modelPaths: [
          '/m/ggml-base.en.bin',
          '/m/ggml-base.bin',
          '/m/ggml-large-v3-turbo-q5_0.bin',
        ],
      );
      expect(status.ready, isTrue);
      expect(status.bestMultilingualModelPath, '/m/ggml-large-v3-turbo-q5_0.bin');
    });
  });

  group('LiveTranslator pipeline', () {
    test('refuses non-loopback URLs and translates ja -> de via selected helper', () async {
      final tmp = Directory.systemTemp.createTempSync('radio_live_trans_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final commands = <(String, List<String>)>[];
      final translator = LiveTranslator(
        tempDir: tmp,
        detectWhisper: () => const WhisperSetupStatus(
          binaryPath: '/bin/whisper-server',
          cliPath: '/bin/whisper-cli',
          ffmpegPath: '/usr/bin/ffmpeg',
          modelPaths: ['/models/ggml-large-v3-turbo-q5_0.bin'],
        ),
        commandRunner: (exe, args, timeout) async {
          commands.add((exe, args));
          if (exe == '/usr/bin/ffmpeg') {
            return const LiveCommandResult(exitCode: 0, stdout: '', stderr: '');
          }
          return const LiveCommandResult(
            exitCode: 0,
            stdout: '東京の天気は晴れです。\n',
            stderr: '',
          );
        },
      );

      const fakeHelper = RadioAiHelper(
        id: 'pi',
        name: 'Pi',
        installed: true,
        ready: true,
        verified: true,
      );
      final fakeRunner = FakeRadioAskRunner(
        helpers: const [fakeHelper],
        onAsk: ({
          required String helperId,
          required String helperName,
          required RadioAiCategory category,
          required String userPrompt,
          required String languageCode,
          PlaybackSnapshot? playback,
        }) async => RadioAiAnswer(
          text: 'Das Wetter in Tokio ist sonnig.',
          helperName: helperName,
        ),
      );

      // Non-loopback URL must be rejected before invoking ffmpeg.
      await expectLater(
        () => translator.captureAndTranslateChunk(
          relayUrl: 'https://evil.example/stream.mp3',
          sourceLang: 'ja',
          targetLang: 'de',
          askRunner: fakeRunner,
          helper: fakeHelper,
        ),
        throwsStateError,
      );
      expect(commands, isEmpty);

      // Loopback StreamRelay URL captures, transcribes, and translates via helper.
      final cap = await translator.captureAndTranslateChunk(
        relayUrl: 'http://127.0.0.1:45678/s/abc',
        sourceLang: 'ja',
        targetLang: 'de',
        askRunner: fakeRunner,
        helper: fakeHelper,
        startAtSec: 120.0,
      );
      expect(cap, isNotNull);
      expect(cap!.originalText, '東京の天気は晴れです。');
      expect(cap.translatedText, 'Das Wetter in Tokio ist sonnig.');
      expect(cap.engineName, 'Pi');
      expect(commands.length, 2);
      expect(commands[0].$1, '/usr/bin/ffmpeg');
      expect(
        commands[0].$2,
        containsAllInOrder([
          '-protocol_whitelist',
          'http,tcp',
          '-format_whitelist',
          mpvFormatWhitelist,
          '-ss',
          '120.0',
        ]),
      );
      expect(commands[1].$1, '/bin/whisper-cli');
      expect(commands[1].$2, containsAllInOrder(['-l', 'ja']));

      // Cancellation during Whisper must prevent sending transcript to AI helper.
      var cancelled = false;
      var askCalled = false;
      final cancelTranslator = LiveTranslator(
        tempDir: tmp,
        detectWhisper: () => const WhisperSetupStatus(
          binaryPath: '/bin/whisper-server',
          cliPath: '/bin/whisper-cli',
          ffmpegPath: '/usr/bin/ffmpeg',
          modelPaths: ['/models/ggml-large-v3-turbo-q5_0.bin'],
        ),
        commandRunner: (exe, args, timeout) async {
          if (exe == '/bin/whisper-cli') cancelled = true;
          return const LiveCommandResult(
            exitCode: 0,
            stdout: 'Secret transcript',
            stderr: '',
          );
        },
      );
      final cancelRunner = FakeRadioAskRunner(
        helpers: const [fakeHelper],
        onAsk: ({
          required String helperId,
          required String helperName,
          required RadioAiCategory category,
          required String userPrompt,
          required String languageCode,
          PlaybackSnapshot? playback,
        }) async {
          askCalled = true;
          return RadioAiAnswer(text: 'Should not run', helperName: helperName);
        },
      );
      final cancelledCap = await cancelTranslator.captureAndTranslateChunk(
        relayUrl: 'http://127.0.0.1:45678/s/abc',
        sourceLang: 'ja',
        targetLang: 'de',
        askRunner: cancelRunner,
        helper: fakeHelper,
        isCancelled: () => cancelled,
      );
      expect(cancelledCap, isNull);
      expect(askCalled, isFalse);

      // Direct Whisper English fallback when helper is null and target is 'en'.
      final capEn = await translator.captureAndTranslateChunk(
        relayUrl: 'http://127.0.0.1:45678/s/abc',
        sourceLang: 'ja',
        targetLang: 'en',
        askRunner: fakeRunner,
        helper: null,
      );
      expect(capEn, isNotNull);
      expect(capEn!.engineName, 'Whisper → EN');
      expect(commands.last.$2, contains('--translate'));
    });

    test('searchTranslationModels filters catalog and validates model IDs', () async {
      expect(isValidTranslationModelId('translategemma:4b'), isTrue);
      expect(isValidTranslationModelId('hf.co/bartowski/gemma-3-4b-GGUF'), isTrue);
      expect(isValidTranslationModelId(''), isFalse);
      expect(isValidTranslationModelId('../evil'), isFalse);
      expect(isValidTranslationModelId('bad model with spaces'), isFalse);

      final all = await searchTranslationModels('', includeHuggingFace: false);
      expect(all.length, translationModelCatalog.length);

      final gemma = await searchTranslationModels(
        'translategemma',
        includeHuggingFace: false,
      );
      expect(gemma.any((m) => m.id == 'translategemma:4b'), isTrue);
      expect(gemma.any((m) => m.id == 'translategemma:12b'), isTrue);

      final custom = await searchTranslationModels(
        'my-org/custom-translator:q4',
        includeHuggingFace: false,
      );
      expect(custom.first.id, 'my-org/custom-translator:q4');
    });

    test('pullOllamaTranslationModel streams NDJSON progress from loopback Ollama', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        expect(req.method, 'POST');
        expect(req.uri.path, '/api/pull');
        req.response.statusCode = 200;
        req.response.write('{"status":"pulling manifest"}\n');
        req.response.write('{"status":"downloading","completed":50,"total":100}\n');
        req.response.write('{"status":"success"}\n');
        await req.response.close();
      });

      final updates = <TranslationModelPullProgress>[];
      await pullOllamaTranslationModel(
        'translategemma:4b',
        ollamaPort: server.port,
        onProgress: updates.add,
      );
      expect(updates.any((u) => u.status == 'downloading' && u.fraction == 0.5), isTrue);
      expect(updates.last.fraction, 1.0);

      await expectLater(
        () => pullOllamaTranslationModel('../bad', ollamaPort: server.port),
        throwsArgumentError,
      );
    });

    test('parseTranslationAdvisorAnswer validates actions and derives deterministic labels', () {
      const ready = [
        RadioAiHelper(
          id: 'ollama:qwen2.5:7b',
          name: 'Ollama · qwen2.5:7b',
          installed: true,
          ready: true,
        ),
      ];
      const raw = '''
Use TranslateGemma 4B for fast local German captions.
```json
{
  "actions": [
    {"type": "select_helper", "value": "ollama:qwen2.5:7b", "label": "Spoofed"},
    {"type": "install_translation_model", "value": "translategemma:4b", "label": "Spoofed 2"},
    {"type": "install_whisper_model", "value": "base", "label": "Spoofed 3"},
    {"type": "select_helper", "value": "unknown:helper"},
    {"type": "install_translation_model", "value": "../evil"},
    {"type": "install_whisper_model", "value": "nonexistent"},
    {"type": "run_shell", "value": "rm -rf /"}
  ]
}
```
''';
      final parsed = parseTranslationAdvisorAnswer(
        raw,
        helperName: 'Pi',
        readyHelpers: ready,
      );
      expect(parsed.text, 'Use TranslateGemma 4B for fast local German captions.');
      expect(parsed.actions.length, 3);
      expect(parsed.actions[0].type, TranslationAdvisorActionType.selectHelper);
      expect(parsed.actions[0].label, 'Use Ollama · qwen2.5:7b');
      expect(parsed.actions[1].type, TranslationAdvisorActionType.installTranslationModel);
      expect(parsed.actions[1].label, 'Install translategemma:4b');
      expect(parsed.actions[2].type, TranslationAdvisorActionType.installWhisperModel);
      expect(parsed.actions[2].label, 'Download Whisper base');
    });

    test('buildLiveTranslationPrompt uses TranslateGemma format and cleanLiveTranslationOutput strips echoes', () {
      final tg = buildLiveTranslationPrompt(
        transcript: 'こんにちは',
        sourceLang: 'ja',
        targetLang: 'de',
        helperId: 'ollama:translategemma:4b',
      );
      expect(tg, contains('Japanese (ja) to German (de)'));
      expect(tg, endsWith('\n\n\nこんにちは'));
      expect(tg, isNot(contains('/no_think')));

      expect(
        cleanLiveTranslationOutput('<think>reasoning</think>\nSome prompt /no_think\n\nHallo Welt.'),
        'Hallo Welt.',
      );
      expect(cleanLiveTranslationOutput('<think>unclosed'), isEmpty);
    });
  });
}
