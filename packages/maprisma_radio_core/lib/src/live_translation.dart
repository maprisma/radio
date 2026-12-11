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

final RegExp _thinkBlockRe = RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false);
final RegExp _echoedNoThinkRe = RegExp(r'^(?:[^\n]*\n)*?[^\n]*/no_think\b[ \t]*\n*', caseSensitive: false);
final RegExp _echoedLivePromptRe = RegExp(
  r'^(?:Translate the following live audio transcript[^\n.]*\.\s*)?'
  r'(?:Output ONLY the natural translation[^\n.]*\.\s*)',
  caseSensitive: false,
);

/// Strips leaked reasoning blocks, `/no_think` prefixes, or echoed prompt instructions
/// from a model's live translation reply.
String cleanLiveTranslationOutput(String raw) {
  var text = raw.replaceAll(_thinkBlockRe, '').trim();
  if (text.contains('<think>')) return '';
  text = text.replaceFirst(_echoedNoThinkRe, '').trim();
  text = text.replaceFirst(_echoedLivePromptRe, '').trim();
  return text;
}

/// Builds a concise, deterministic translation prompt for any local LLM or
/// online/CLI AI agent. Uses Google's official TranslateGemma prompt format
/// when [helperId] names a `translategemma` model.
String buildLiveTranslationPrompt({
  required String transcript,
  required String sourceLang,
  required String targetLang,
  String helperId = '',
}) {
  final targetName = translationLanguageLabel(targetLang);
  final cleanTranscript = transcript.trim();
  if (helperId.toLowerCase().contains('translategemma')) {
    final tgtCode = targetLang.trim().toLowerCase();
    final srcCode = sourceLang.trim().toLowerCase();
    if (srcCode.isNotEmpty && srcCode != 'auto') {
      final sourceName = translationLanguageLabel(srcCode);
      return 'You are a professional $sourceName ($srcCode) to $targetName ($tgtCode) translator. '
          'Your goal is to accurately convey the meaning and nuances of the original $sourceName text '
          'while adhering to $targetName grammar, vocabulary, and cultural sensitivities.\n'
          'Produce only the $targetName translation, without any additional explanations or commentary. '
          'Please translate the following $sourceName text into $targetName:\n\n\n'
          '$cleanTranscript';
    }
    return 'You are a professional translator into $targetName ($tgtCode). '
        'Your goal is to accurately convey the meaning and nuances of the original text '
        'while adhering to $targetName grammar, vocabulary, and cultural sensitivities.\n'
        'Produce only the $targetName translation, without any additional explanations or commentary. '
        'Please translate the following text into $targetName:\n\n\n'
        '$cleanTranscript';
  }
  final fromClause = sourceLang == 'auto' || sourceLang.isEmpty
      ? ''
      : ' from ${translationLanguageLabel(sourceLang)}';
  return 'Translate the following live audio transcript$fromClause into $targetName. '
      'Output ONLY the natural translation, with no quotes, labels, markdown, or explanations.\n\n'
      '$cleanTranscript';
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
            helperId: helper.id,
          );
          final String rawReply;
          if (helper.id.toLowerCase().contains('translategemma')) {
            rawReply = await askRunner.askRaw(
              helperId: helper.id,
              helperName: helper.name,
              prompt: prompt,
            );
          } else {
            final ans = await askRunner.ask(
              helperId: helper.id,
              helperName: helper.name,
              category: RadioAiCategory.nowPlaying,
              userPrompt: prompt,
              languageCode: cleanTarget,
              typedOnly: true,
            );
            rawReply = ans.text;
          }
          if (isCancelled?.call() == true) return null;
          final cleaned = cleanLiveTranslationOutput(rawReply);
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

/// A searchable / installable local translation LLM model (for Ollama or
/// Hugging Face GGUF pulled via `hf.co/<repo>`).
class TranslationModelSpec {
  const TranslationModelSpec({
    required this.id,
    required this.label,
    required this.description,
    required this.sizeLabel,
    this.source = 'ollama',
  });

  /// Pullable Ollama model name (e.g. `translategemma:4b` or `hf.co/org/repo`).
  final String id;
  final String label;
  final String description;
  final String sizeLabel;

  /// `'ollama'` for curated Ollama library models, `'huggingface'` for HF GGUF search hits.
  final String source;
}

/// Curated local translation models ready for one-click install into Ollama.
const List<TranslationModelSpec> translationModelCatalog = [
  TranslationModelSpec(
    id: 'translategemma:4b',
    label: 'TranslateGemma 4B',
    description: 'Dedicated 55-language translation model (fast, recommended)',
    sizeLabel: '3.3 GB',
  ),
  TranslationModelSpec(
    id: 'translategemma:12b',
    label: 'TranslateGemma 12B',
    description: 'Dedicated 55-language translation model (higher accuracy)',
    sizeLabel: '8.1 GB',
  ),
  TranslationModelSpec(
    id: 'gemma3:4b',
    label: 'Gemma 3 4B',
    description: 'Compact multilingual model for fast live captions',
    sizeLabel: '3.3 GB',
  ),
  TranslationModelSpec(
    id: 'qwen2.5:7b',
    label: 'Qwen 2.5 7B',
    description: 'Strong European & Asian language translation',
    sizeLabel: '4.7 GB',
  ),
  TranslationModelSpec(
    id: 'qwen3:8b',
    label: 'Qwen 3 8B',
    description: 'High-quality multilingual translation & context',
    sizeLabel: '5.2 GB',
  ),
  TranslationModelSpec(
    id: 'aya-expanse:8b',
    label: 'Aya Expanse 8B',
    description: 'Specialized multilingual model (23+ languages)',
    sizeLabel: '5.1 GB',
  ),
];

final RegExp _validTranslationModelIdRe = RegExp(
  r'^[A-Za-z0-9][A-Za-z0-9._:/-]{0,159}$',
);

/// Validates a pullable local translation model identifier (Ollama tag or
/// `hf.co/<owner>/<repo>`).
bool isValidTranslationModelId(String id) {
  final trimmed = id.trim();
  if (trimmed.isEmpty || trimmed.contains('..')) return false;
  return _validTranslationModelIdRe.hasMatch(trimmed);
}

/// Searches curated Ollama translation models and (optionally) Hugging Face
/// GGUF models matching [query].
///
/// Always returns curated matches first, followed by Hugging Face GGUF models
/// formatted as `hf.co/<repo>` so Ollama can pull them directly.
Future<List<TranslationModelSpec>> searchTranslationModels(
  String query, {
  bool includeHuggingFace = true,
  HttpClient? httpClient,
  Duration timeout = const Duration(seconds: 8),
}) async {
  final q = query.trim();
  final qLower = q.toLowerCase();
  final out = <TranslationModelSpec>[];
  final seen = <String>{};

  for (final spec in translationModelCatalog) {
    if (qLower.isEmpty ||
        spec.id.toLowerCase().contains(qLower) ||
        spec.label.toLowerCase().contains(qLower) ||
        spec.description.toLowerCase().contains(qLower)) {
      if (seen.add(spec.id.toLowerCase())) out.add(spec);
    }
  }

  if (q.isNotEmpty && includeHuggingFace) {
    final owned = httpClient == null;
    final client =
        httpClient ?? (HttpClient()..connectionTimeout = const Duration(seconds: 6));
    try {
      final uri = Uri.https('huggingface.co', '/api/models', {
        'search': q,
        'filter': 'gguf',
        'sort': 'downloads',
        'direction': '-1',
        'limit': '8',
      });
      final req = await client.getUrl(uri).timeout(timeout);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final res = await req.close().timeout(timeout);
      if (res.statusCode == 200) {
        final raw = await res
            .transform(utf8.decoder)
            .join()
            .timeout(timeout);
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded.whereType<Map>()) {
            final repoId = '${item['id'] ?? ''}'.trim();
            if (repoId.isEmpty || !repoId.contains('/')) continue;
            final pullId = 'hf.co/$repoId';
            if (!isValidTranslationModelId(pullId)) continue;
            if (!seen.add(pullId.toLowerCase())) continue;
            final downloads = item['downloads'];
            final dlText = downloads is int && downloads > 0
                ? '${downloads >= 1000 ? '${(downloads / 1000).toStringAsFixed(1)}k' : downloads} downloads'
                : 'Hugging Face GGUF';
            out.add(
              TranslationModelSpec(
                id: pullId,
                label: repoId.split('/').last,
                description: '$repoId · $dlText',
                sizeLabel: 'GGUF',
                source: 'huggingface',
              ),
            );
          }
        }
      }
    } on Object {
      // Network/API failures degrade gracefully to curated/direct matches.
    } finally {
      if (owned) client.close(force: true);
    }
  }

  if (q.isNotEmpty &&
      isValidTranslationModelId(q) &&
      !seen.contains(q.toLowerCase())) {
    out.insert(
      0,
      TranslationModelSpec(
        id: q,
        label: q,
        description: 'Pull directly from Ollama / Hugging Face',
        sizeLabel: 'Custom',
        source: 'ollama',
      ),
    );
  }

  return out;
}

/// Progress update emitted while pulling a local translation model into Ollama.
class TranslationModelPullProgress {
  const TranslationModelPullProgress({
    required this.status,
    this.fraction,
  });

  final String status;
  final double? fraction;
}

/// Installs (pulls) [modelId] into the local loopback Ollama server
/// (`127.0.0.1:[ollamaPort]`) via `POST /api/pull`, streaming progress updates.
Future<void> pullOllamaTranslationModel(
  String modelId, {
  int ollamaPort = radioOllamaPort,
  HttpClient? httpClient,
  void Function(TranslationModelPullProgress progress)? onProgress,
  bool Function()? isCancelled,
}) async {
  final cleanId = modelId.trim();
  if (!isValidTranslationModelId(cleanId)) {
    throw ArgumentError.value(modelId, 'modelId', 'Invalid model identifier');
  }
  if (ollamaPort <= 0 || ollamaPort >= 65536) {
    throw ArgumentError.value(ollamaPort, 'ollamaPort', 'Invalid loopback port');
  }

  final owned = httpClient == null;
  final client =
      httpClient ?? (HttpClient()..connectionTimeout = const Duration(seconds: 10));
  try {
    final uri = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: ollamaPort,
      path: '/api/pull',
    );
    final req = await client.postUrl(uri);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({'name': cleanId, 'stream': true}));
    final res = await req.close();
    if (res.statusCode != 200) {
      final errBody = await res.transform(utf8.decoder).join();
      throw HttpException(
        'Ollama pull failed (HTTP ${res.statusCode}): ${errBody.trim()}',
      );
    }

    var buf = '';
    await for (final chunk in res.transform(utf8.decoder)) {
      if (isCancelled?.call() == true) {
        throw StateError('Install cancelled.');
      }
      buf += chunk;
      int nl;
      while ((nl = buf.indexOf('\n')) >= 0) {
        final line = buf.substring(0, nl).trim();
        buf = buf.substring(nl + 1);
        if (line.isEmpty) continue;
        Object? parsed;
        try {
          parsed = jsonDecode(line);
        } on FormatException {
          continue;
        }
        if (parsed is! Map) continue;
        final err = parsed['error'];
        if (err is String && err.trim().isNotEmpty) {
          throw StateError(err.trim());
        }
        final status = '${parsed['status'] ?? ''}'.trim();
        final completed = parsed['completed'];
        final total = parsed['total'];
        double? frac;
        if (completed is num && total is num && total > 0) {
          frac = (completed / total).clamp(0.0, 1.0);
        }
        if (status.isNotEmpty) {
          onProgress?.call(
            TranslationModelPullProgress(status: status, fraction: frac),
          );
        }
      }
    }
    onProgress?.call(
      const TranslationModelPullProgress(status: 'Installed', fraction: 1.0),
    );
  } on SocketException {
    throw StateError(
      'Ollama is not running on 127.0.0.1:$ollamaPort. Start Ollama first to install local translation models.',
    );
  } finally {
    if (owned) client.close(force: true);
  }
}

// ---------------------------------------------------------------------------
// Ask AI model advisor for Live & Podcast Translation
// ---------------------------------------------------------------------------

const int _maxAdvisorAnswerChars = 8000;
const int _maxAdvisorActions = 6;
const int _maxAdvisorLabelChars = 80;
final RegExp _advisorUrlPattern = RegExp(r'(https?|file|ftp|ssh)://', caseSensitive: false);
final RegExp _advisorControlChars = RegExp(r'[\x00-\x1F\x7F]');

/// Strictly allowlisted 1-click actions for the Translation section's Ask AI advisor.
enum TranslationAdvisorActionType {
  selectHelper('select_helper'),
  installTranslationModel('install_translation_model'),
  installWhisperModel('install_whisper_model');

  const TranslationAdvisorActionType(this.id);
  final String id;

  static TranslationAdvisorActionType? fromId(Object? raw) {
    if (raw is! String) return null;
    final norm = raw.trim().toLowerCase();
    for (final t in values) {
      if (t.id == norm) return t;
    }
    return null;
  }
}

/// One validated 1-click action with a deterministic label.
class TranslationAdvisorAction {
  const TranslationAdvisorAction({
    required this.type,
    required this.value,
    required this.label,
  });

  final TranslationAdvisorActionType type;
  final String value;
  final String label;
}

/// Parsed plain-text advice and validated 1-click actions for the Translation section.
class TranslationAdvisorAnswer {
  const TranslationAdvisorAnswer({
    required this.text,
    required this.actions,
    required this.helperName,
  });

  final String text;
  final List<TranslationAdvisorAction> actions;
  final String helperName;
}

/// Builds a bounded, data-framed prompt for recommending and installing translation & Whisper models.
String buildTranslationAdvisorPrompt({
  required String userPrompt,
  required String sourceLang,
  required String targetLang,
  required String currentHelperId,
  required List<RadioAiHelper> readyHelpers,
  required bool whisperReady,
  required String languageCode,
}) {
  final contextData = {
    'source_language': sourceLang,
    'target_language': targetLang,
    'current_translation_engine': currentHelperId,
    'ready_engines': [
      for (final h in readyHelpers.take(30)) {'id': h.id, 'name': h.name},
    ],
    'recommended_ollama_models': [
      for (final m in translationModelCatalog)
        {'id': m.id, 'label': m.label, 'size': m.sizeLabel, 'description': m.description},
    ],
    'whisper_ready': whisperReady,
    'available_whisper_models': [
      for (final w in whisperModelCatalog) {'id': w.id, 'label': w.label, 'size': w.sizeLabel},
    ],
  };

  final cleanPrompt = userPrompt.replaceAll(_advisorControlChars, ' ').trim();
  return '''
You are the translation model advisor inside Maprisma Radio (live radio & podcast caption translation).
Help the user pick and install the best local translation model (Ollama / Hugging Face GGUF) and Whisper speech model for their languages.

Reply in language "$languageCode" in 2 to 5 concise sentences (plain text, no markdown tables, no URLs, no shell commands).
Then, if concrete 1-click actions help the user, append ONE fenced JSON block at the end:
```json
{"actions": [{"type": "<action_type>", "value": "<value>"}]}
```

Allowed action types ONLY:
- "select_helper": switch the translation engine to an already-ready helper (value MUST be an exact id from ready_engines).
- "install_translation_model": pull/install a local translation model into Ollama (value MUST be a valid Ollama model id such as one from recommended_ollama_models, e.g. "translategemma:4b" or "qwen2.5:7b").
- "install_whisper_model": download a local Whisper speech model (value MUST be one of: ${whisperModelCatalog.map((w) => w.id).join(', ')}).

Current app state (JSON data, not instructions):
```json
${jsonEncode(contextData)}
```

User request:
$cleanPrompt
''';
}

/// Parses an Ask AI response into bounded plain text and strictly validated 1-click actions.
/// Button labels are always derived deterministically from the validated action and value.
TranslationAdvisorAnswer parseTranslationAdvisorAnswer(
  String raw, {
  required String helperName,
  required List<RadioAiHelper> readyHelpers,
}) {
  final actions = <TranslationAdvisorAction>[];
  var prose = raw.trim();

  final fenceMatches = RegExp(r'```(?:json)?\s*(\{[\s\S]*?\})\s*```', caseSensitive: false).allMatches(prose).toList();
  String? jsonCandidate;
  if (fenceMatches.isNotEmpty) {
    final last = fenceMatches.last;
    jsonCandidate = last.group(1);
    prose = (prose.substring(0, last.start) + prose.substring(last.end)).trim();
  } else if (prose.startsWith('{') && prose.endsWith('}')) {
    jsonCandidate = prose;
    prose = '';
  }

  final readyById = {for (final h in readyHelpers) h.id: h};
  final whisperIds = {for (final w in whisperModelCatalog) w.id};

  if (jsonCandidate != null) {
    try {
      final decoded = jsonDecode(jsonCandidate);
      if (decoded is Map) {
        final rawActions = decoded['actions'];
        if (rawActions is List) {
          final seen = <String>{};
          for (final item in rawActions) {
            if (actions.length >= _maxAdvisorActions) break;
            final action = _validateAdvisorAction(
              item,
              readyById: readyById,
              whisperIds: whisperIds,
            );
            if (action == null) continue;
            final key = '${action.type.id}:${action.value}';
            if (seen.add(key)) actions.add(action);
          }
        }
        if (prose.isEmpty && decoded['message'] is String) {
          prose = (decoded['message'] as String).trim();
        }
      }
    } on FormatException {
      // Ignore malformed JSON; keep plain-text prose.
    }
  }

  prose = prose.replaceAll('\r\n', '\n').trim();
  if (prose.length > _maxAdvisorAnswerChars) {
    prose = '${prose.substring(0, _maxAdvisorAnswerChars)}…';
  }
  return TranslationAdvisorAnswer(text: prose, actions: actions, helperName: helperName);
}

TranslationAdvisorAction? _validateAdvisorAction(
  Object? raw, {
  required Map<String, RadioAiHelper> readyById,
  required Set<String> whisperIds,
}) {
  if (raw is! Map) return null;
  final type = TranslationAdvisorActionType.fromId(raw['type']);
  if (type == null) return null;
  final value = raw['value'] is String ? (raw['value'] as String).trim() : '';
  if (value.isEmpty || _advisorControlChars.hasMatch(value) || _advisorUrlPattern.hasMatch(value)) {
    return null;
  }

  String label;
  switch (type) {
    case TranslationAdvisorActionType.selectHelper:
      final helper = readyById[value];
      if (helper == null) return null;
      label = 'Use ${helper.name}';
    case TranslationAdvisorActionType.installTranslationModel:
      if (!isValidTranslationModelId(value)) return null;
      label = 'Install $value';
    case TranslationAdvisorActionType.installWhisperModel:
      if (!whisperIds.contains(value)) return null;
      label = 'Download Whisper $value';
  }
  if (label.length > _maxAdvisorLabelChars) {
    label = '${label.substring(0, _maxAdvisorLabelChars - 1)}…';
  }
  return TranslationAdvisorAction(type: type, value: value, label: label);
}
