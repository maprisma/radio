/// Shared Ask AI settings rules across the Maprisma app family.
///
/// - `ai_enabled`: `null` (or absent) = automatic (Ask AI is enabled whenever at
///   least one CLI AI agent or local LLM server is ready); `true` = always on;
///   `false` = always off (Ask AI UI hidden, nothing is ever sent).
/// - `ai_helper`: `''` (or absent / `'auto'`) = follow Maprisma shared AI
///   settings (`~/.config/maprisma-ai/settings.json`) or fall back to the first
///   ready helper; otherwise an explicit helper id (e.g. `'claude'`,
///   `'ollama:llama3.2'`).
/// - `ai_token_hint`: `true` by default; controls the closable cost/token hint
///   banner on the Ask AI screen.
library;

import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/ai.dart'
    show sharedAiSettingsFile, sharedHelperAuto, validSharedHelperId;
import 'package:maprisma_core_kit/files.dart'
    show readRegularNoFollow, xdgConfigHome;

/// Default AI settings for Maprisma Radio (`ai_enabled: null` = automatic).
const aiSettingDefaults = <String, Object?>{
  'ai_enabled': null,
  'ai_helper': '',
  'ai_token_hint': true,
};

/// Whether [value] is valid for an AI setting [key].
bool validAiSetting(String key, Object? value) => switch (key) {
  'ai_enabled' => value == null || value is bool,
  'ai_helper' =>
    value == null ||
        (value is String && value.length <= 160 && !value.contains('\x00')),
  'ai_token_hint' => value is bool,
  _ => false,
};

/// Whether Ask AI is effectively active given the persisted `ai_enabled`
/// [setting] and currently [readyHelpers].
bool aiEffective(Object? setting, Iterable<Object?> readyHelpers) =>
    setting is bool ? setting : readyHelpers.isNotEmpty;

/// Descriptor of a discovered CLI AI agent or local loopback LLM model.
class RadioAiHelper {
  const RadioAiHelper({
    required this.id,
    required this.name,
    this.installed = false,
    this.ready = false,
    this.local = false,
    this.note = '',
    this.verified = false,
  });

  final String id;
  final String name;
  final bool installed;
  final bool ready;
  final bool local;
  final String note;
  final bool verified;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is RadioAiHelper &&
          other.id == id &&
          other.name == name &&
          other.installed == installed &&
          other.ready == ready &&
          other.local == local &&
          other.note == note &&
          other.verified == verified);

  @override
  int get hashCode => Object.hash(id, name, installed, ready, local, note, verified);
}

/// Returns only helpers that are ready to answer right now.
List<RadioAiHelper> readyRadioHelpers(Iterable<RadioAiHelper> helpers) => [
  for (final h in helpers)
    if (h.ready) h,
];

/// Returns the ids of all ready helpers in discovery order.
List<String> readyHelperIds(Iterable<RadioAiHelper> helpers) => [
  for (final h in helpers)
    if (h.ready) h.id,
];

/// Reads the shared Maprisma default AI helper from
/// `~/.config/maprisma-ai/settings.json` using `O_NOFOLLOW` bounded read.
///
/// Returns `''` when absent, unreadable, symlinked, or set to `'auto'`.
String readSharedAiHelper({
  Map<String, String>? environment,
  String? configHome,
}) {
  final env = environment ?? Platform.environment;
  final cfg = configHome ?? xdgConfigHome(env);
  final path = sharedAiSettingsFile(cfg);
  final raw = readRegularNoFollow(path, maxBytes: 65536);
  if (raw.trim().isEmpty) return '';
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return '';
    final value = decoded['helper'];
    if (validSharedHelperId(value)) return value as String;
  } on FormatException {
    // Malformed shared AI settings file falls back cleanly to automatic.
  }
  return '';
}

/// Safely extracts a string `ai_helper` setting (returns `''` for non-strings).
String normalizeAiHelperSetting(Object? raw) {
  if (raw is! String || !validAiSetting('ai_helper', raw)) return '';
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed == sharedHelperAuto || trimmed == 'shared') {
    return '';
  }
  return trimmed;
}

/// Resolves the active ready [RadioAiHelper] using:
/// 1. Explicit app-level [appHelper]: if set (non-empty and not `'auto'`/`'shared'`),
///    returns that exact ready helper or `null` if unavailable (never silently falls
///    back to a cloud agent when the user explicitly selected a local LLM).
/// 2. Shared Maprisma default [sharedHelper] (from `~/.config/maprisma-ai/settings.json`).
/// 3. First ready helper in discovery order.
/// Returns `null` when no helper is ready.
RadioAiHelper? resolveRadioAiHelper({
  Object? appHelper,
  Object? sharedHelper,
  required List<RadioAiHelper> helpers,
}) {
  final ready = readyRadioHelpers(helpers);
  if (ready.isEmpty) return null;

  final app = normalizeAiHelperSetting(appHelper);
  if (app.isNotEmpty) {
    for (final h in ready) {
      if (h.id == app) return h;
    }
    return null;
  }

  final shared = normalizeAiHelperSetting(sharedHelper);
  if (shared.isNotEmpty) {
    for (final h in ready) {
      if (h.id == shared) return h;
    }
  }

  return ready.first;
}
