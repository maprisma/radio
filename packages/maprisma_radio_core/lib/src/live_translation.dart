import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

import 'ai_settings.dart';
import 'ask_ai.dart';
import 'mpv_player.dart' show mpvFormatWhitelist;
import 'tools_detect.dart';

const int maxTranscriptCaptions = 80;
const int maxWhisperStdoutBytes = 16 * 1024;

/// Supported translation language codes and English names (for LLM prompts).
const Map<String, String> translationLanguageNames = {
  'auto': 'Auto-detect',
  'en': 'English',
  'de': 'German',
  'fr': 'French',
  'es': 'Spanish',
  'it': 'Italian',
  'pt': 'Portuguese',
  'nl': 'Dutch',
  'pl': 'Polish',
  'ja': 'Japanese',
  'ko': 'Korean',
  'zh': 'Chinese',
};

String translationLanguageLabel(String code) =>
    translationLanguageNames[code.trim().toLowerCase()] ?? code.toUpperCase();

/// A single transcribed + translated live caption line.
class TranslationCaption {
  const TranslationCaption({
    required this.id,
    required this.timestampIso,
    required this.sourceLang,
    required this.targetLang,
    required this.originalText,
    required this.translatedText,
    required this.engineName,
  });

  final String id;
  final String timestampIso;
  final String sourceLang;
  final String targetLang;
  final String originalText;
  final String translatedText;
  final String engineName;
}

/// Formats a list of [captions] as clean Markdown for clipboard export.
String formatTranscriptMarkdown(
  List<TranslationCaption> captions, {
  String title = '',
}) {
  final buf = StringBuffer();
  if (title.trim().isNotEmpty) {
    buf.writeln('# ${title.trim()}');
    buf.writeln();
  }
  for (final c in captions) {
    final dt = DateTime.tryParse(c.timestampIso)?.toLocal();
    final ts = dt != null
        ? '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}:${dt.second.toString().padLeft(2, '0')}'
        : '';
    final prefix = ts.isNotEmpty ? '**[$ts]** ' : '';
    if (c.translatedText.isNotEmpty && c.translatedText != c.originalText) {
      buf.writeln('$prefix${c.translatedText}');
      buf.writeln('  > ${c.originalText}');
    } else {
      buf.writeln('$prefix${c.originalText}');
    }
  }
  return buf.toString().trimRight();
}

/// Builds a concise, deterministic translation prompt for any local LLM or
/// online/CLI AI agent.
String buildLiveTranslationPrompt({
  required String transcript,
  required String sourceLang,
  required String targetLang,
}) {
  final targetName = translationLanguageLabel(targetLang);
  final fromClause = sourceLang == 'auto' || sourceLang.isEmpty
      ? ''
      : ' from ${translationLanguageLabel(sourceLang)}';
  return 'Translate the following live audio transcript$fromClause into $targetName. '
      'Output ONLY the natural translation, with no quotes, labels, markdown, or explanations.\n\n'
      '${transcript.trim()}';
}

/// Cleans raw `whisper-cli` stdout (removes `[BLANK_AUDIO]`, bracketed noise
/// tags, and collapses whitespace).
String cleanWhisperTranscript(String raw) {
  final withoutMarkers = raw
      .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
      .replaceAll(RegExp(r'\([^)]*music[^)]*\)', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (withoutMarkers.length <= 800) return withoutMarkers;
  return withoutMarkers.substring(0, 800).trimRight();
}

/// Returns `true` only for our own loopback `StreamRelay` URLs
/// (`http://127.0.0.1:<port>/...`), ensuring `ffmpeg` never connects directly
/// to untrusted remote or LAN hosts.
bool isLoopbackRelayUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  return uri.scheme == 'http' &&
      uri.host == '127.0.0.1' &&
      uri.hasPort &&
      uri.port > 0;
}

class LiveCommandResult {
  const LiveCommandResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
}

typedef LiveCommandRunner = Future<LiveCommandResult> Function(
  String executable,
  List<String> args,
  Duration timeout,
);

/// Default bounded subprocess runner (no shell, strict timeout & output cap).
Future<LiveCommandResult> runBoundedLiveCommand(
  String executable,
  List<String> args,
  Duration timeout,
) async {
  final proc = await Process.start(executable, args, runInShell: false);
  final outBuf = BytesBuilder(copy: false);
  final errBuf = BytesBuilder(copy: false);

  final outDone = Completer<void>();
  final errDone = Completer<void>();

  proc.stdout.listen(
    (chunk) {
      if (outBuf.length < maxWhisperStdoutBytes) {
        final take = (maxWhisperStdoutBytes - outBuf.length).clamp(0, chunk.length);
        if (take > 0) outBuf.add(chunk.sublist(0, take));
      }
    },
    onDone: () {
      if (!outDone.isCompleted) outDone.complete();
    },
    onError: (_) {
      if (!outDone.isCompleted) outDone.complete();
    },
    cancelOnError: true,
  );

  proc.stderr.listen(
    (chunk) {
      if (errBuf.length < maxWhisperStdoutBytes) {
        final take = (maxWhisperStdoutBytes - errBuf.length).clamp(0, chunk.length);
        if (take > 0) errBuf.add(chunk.sublist(0, take));
      }
    },
    onDone: () {
      if (!errDone.isCompleted) errDone.complete();
    },
    onError: (_) {
      if (!errDone.isCompleted) errDone.complete();
    },
    cancelOnError: true,
  );

  int code;
  try {
    code = await proc.exitCode.timeout(timeout);
  } on TimeoutException {
    proc.kill(ProcessSignal.sigkill);
    return const LiveCommandResult(exitCode: -1, stdout: '', stderr: 'timeout');
  }
  await Future.wait([outDone.future, errDone.future]);
  return LiveCommandResult(
    exitCode: code,
    stdout: utf8.decode(outBuf.takeBytes(), allowMalformed: true),
    stderr: utf8.decode(errBuf.takeBytes(), allowMalformed: true),
  );
}

/// Curated multilingual Whisper GGML models offered for 1-click guided download
/// into `~/.local/share/maprisma/whisper/models/` (shared with Maprisma Dictation).
class WhisperModelSpec {
  const WhisperModelSpec({
    required this.id,
    required this.filename,
    required this.label,
    required this.sizeLabel,
    required this.downloadUrl,
  });

  final String id;
  final String filename;
  final String label;
  final String sizeLabel;
  final String downloadUrl;
}

const List<WhisperModelSpec> whisperModelCatalog = [
  WhisperModelSpec(
    id: 'base',
    filename: 'ggml-base.bin',
    label: 'Whisper Base (fast, multilingual)',
    sizeLabel: '148 MB',
    downloadUrl:
        'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin',
  ),
  WhisperModelSpec(
    id: 'small',
    filename: 'ggml-small.bin',
    label: 'Whisper Small (balanced, 99+ languages)',
    sizeLabel: '488 MB',
    downloadUrl:
        'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin',
  ),
  WhisperModelSpec(
    id: 'large-v3-turbo-q5_0',
    filename: 'ggml-large-v3-turbo-q5_0.bin',
    label: 'Whisper Large v3 Turbo (best quality, recommended)',
    sizeLabel: '574 MB',
    downloadUrl:
        'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin',
  ),
];

/// Orchestrates opt-in live audio capture from [StreamRelay], local Whisper
/// speech-to-text, and translation via any selected local LLM or CLI/online agent.
class LiveTranslator {
  LiveTranslator({
    LiveCommandRunner? commandRunner,
    WhisperSetupStatus Function()? detectWhisper,
    Directory? tempDir,
  }) : _runCommand = commandRunner ?? runBoundedLiveCommand,
       _detectWhisper = detectWhisper ?? detectWhisperSetup,
       _tempDirOverride = tempDir;

  final LiveCommandRunner _runCommand;
  final WhisperSetupStatus Function() _detectWhisper;
  final Directory? _tempDirOverride;

  /// Captures a [chunkSeconds]-second 16 kHz mono WAV chunk from [relayUrl]
  /// (strictly loopback `127.0.0.1`), transcribes it with local `whisper-cli`,
  /// and translates it into [targetLang] using [helper] (or Whisper's built-in
  /// English translation when [targetLang] == `'en'` and [helper] is `null`).
  Future<TranslationCaption?> captureAndTranslateChunk({
    required String relayUrl,
    required String sourceLang,
    required String targetLang,
    required RadioAskRunner askRunner,
    RadioAiHelper? helper,
    int chunkSeconds = 6,
    double? startAtSec,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) return null;
    if (!isLoopbackRelayUrl(relayUrl)) {
      throw StateError('Live translation only captures from loopback StreamRelay.');
    }
    final whisper = _detectWhisper();
    if (!whisper.hasFfmpeg) {
      throw StateError('ffmpeg is required on PATH for live audio capture.');
    }
    final cliPath = whisper.cliPath;
    if (cliPath == null || cliPath.isEmpty) {
      throw StateError(
        'whisper-cli not found. Install Maprisma Dictation or whisper.cpp.',
      );
    }
    final modelPath = whisper.bestMultilingualModelPath;
    if (modelPath == null || modelPath.isEmpty) {
      throw StateError(
        'No local Whisper GGML model found. Download one in Settings → Live & Podcast Translation.',
      );
    }

    final cleanSource = sourceLang.trim().toLowerCase();
    final cleanTarget = targetLang.trim().toLowerCase();
    final useWhisperDirectEnglish =
        helper == null && cleanTarget == 'en' && cleanSource != 'en';

    final tempDir =
        _tempDirOverride ??
        createPrivateTempDirectory(prefix: 'maprisma-radio-stt-');
    final wavPath = p.join(
      tempDir.path,
      'chunk_${DateTime.now().microsecondsSinceEpoch}.wav',
    );

    try {
      // 1. Capture chunkSeconds-second 16 kHz mono WAV from loopback StreamRelay,
      // confined strictly to http/tcp protocols and audio-safe demuxers.
      final seekSec = (startAtSec != null && startAtSec > 0.5)
          ? startAtSec.toStringAsFixed(1)
          : null;
      final capRes = await _runCommand(
        whisper.ffmpegPath!,
        [
          '-nostdin',
          '-loglevel',
          'error',
          '-y',
          '-protocol_whitelist',
          'http,tcp',
          '-format_whitelist',
          mpvFormatWhitelist,
          if (seekSec != null) ...['-ss', seekSec],
          '-i',
          relayUrl,
          '-t',
          '$chunkSeconds',
          '-ac',
          '1',
          '-ar',
          '16000',
          '-f',
          'wav',
          wavPath,
        ],
        Duration(seconds: chunkSeconds + 8),
      );
      if (isCancelled?.call() == true || capRes.exitCode != 0) {
        return null;
      }

      // 2. Transcribe locally with whisper-cli.
      final whisperArgs = <String>[
        '-m',
        modelPath,
        '-f',
        wavPath,
        '--no-timestamps',
        '-nt',
        if (cleanSource.isNotEmpty && cleanSource != 'auto') ...[
          '-l',
          cleanSource,
        ] else ...[
          '-l',
          'auto',
        ],
        if (useWhisperDirectEnglish) '--translate',
      ];
      final sttRes = await _runCommand(
        cliPath,
        whisperArgs,
        const Duration(seconds: 25),
      );
      if (isCancelled?.call() == true || sttRes.exitCode != 0) {
        return null;
      }
      final transcript = cleanWhisperTranscript(sttRes.stdout);
      if (transcript.isEmpty) return null;

      // 3. Translate via selected local LLM or CLI/online agent (or skip if same language).
      String translated = transcript;
      String engineName = 'Whisper (${p.basename(modelPath)})';

      if (useWhisperDirectEnglish) {
        engineName = 'Whisper → EN';
      } else if (cleanTarget.isNotEmpty && cleanTarget != cleanSource) {
        if (helper != null) {
          if (isCancelled?.call() == true) return null;
          final prompt = buildLiveTranslationPrompt(
            transcript: transcript,
            sourceLang: cleanSource,
            targetLang: cleanTarget,
          );
          final ans = await askRunner.ask(
            helperId: helper.id,
            helperName: helper.name,
            category: RadioAiCategory.nowPlaying,
            userPrompt: prompt,
            languageCode: cleanTarget,
            typedOnly: true,
          );
          if (isCancelled?.call() == true) return null;
          final cleaned = ans.text.trim();
          if (cleaned.isNotEmpty) {
            translated = cleaned;
            engineName = helper.name;
          }
        }
      }

      final now = DateTime.now().toUtc();
      return TranslationCaption(
        id: 'cap_${now.microsecondsSinceEpoch}',
        timestampIso: now.toIso8601String(),
        sourceLang: cleanSource.isEmpty ? 'auto' : cleanSource,
        targetLang: cleanTarget.isEmpty ? 'en' : cleanTarget,
        originalText: transcript,
        translatedText: translated,
        engineName: engineName,
      );
    } finally {
      try {
        final f = File(wavPath);
        if (f.existsSync()) f.deleteSync();
        if (_tempDirOverride == null && tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    }
  }
}

/// Downloads a curated [WhisperModelSpec] from Hugging Face with progress
/// reporting and atomic private installation into
/// `~/.local/share/maprisma/whisper/models/<filename>`.
Future<String> downloadWhisperModel(
  WhisperModelSpec spec, {
  Map<String, String>? env,
  void Function(double progress)? onProgress,
  bool Function()? isCancelled,
}) async {
  final e = env ?? Platform.environment;
  final home = e['HOME'] ?? '';
  final xdgData = (e['XDG_DATA_HOME']?.isNotEmpty == true)
      ? e['XDG_DATA_HOME']!
      : p.join(home, '.local', 'share');
  final modelsDir = p.join(xdgData, 'maprisma', 'whisper', 'models');
  makePrivateFolder(modelsDir);

  final targetPath = p.join(modelsDir, spec.filename);
  final tmpPath = '$targetPath.part';

  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15);
  try {
    final req = await client.getUrl(Uri.parse(spec.downloadUrl));
    final res = await req.close();
    if (res.statusCode != 200) {
      throw HttpException('Download failed (HTTP ${res.statusCode}).');
    }
    final total = res.contentLength;
    var received = 0;
    final sink = File(tmpPath).openWrite();
    try {
      await for (final chunk in res) {
        if (isCancelled?.call() == true) {
          throw StateError('Download cancelled.');
        }
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          onProgress?.call((received / total).clamp(0.0, 1.0));
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    File(tmpPath).renameSync(targetPath);
    try {
      await Process.run('chmod', ['600', targetPath]);
    } catch (_) {}
    onProgress?.call(1.0);
    return targetPath;
  } catch (_) {
    try {
      final part = File(tmpPath);
      if (part.existsSync()) part.deleteSync();
    } catch (_) {}
    rethrow;
  } finally {
    client.close(force: true);
  }
}
