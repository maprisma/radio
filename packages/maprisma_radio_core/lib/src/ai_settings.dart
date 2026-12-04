/// Shared Ask AI settings rules across the Maprisma app family.
///
/// - `ai_enabled`: `null` (or absent) = automatic (Ask AI is enabled whenever at
///   least one CLI AI agent or model server (llama-server, LM Studio, Ollama) is
///   ready); `true` = always on; `false` = always off (Ask AI UI hidden, nothing is ever sent).
/// - `ai_helper`: `''` (or absent / `'auto'`) = follow Maprisma shared AI
///   settings (`~/.config/maprisma-ai/settings.json`; a helper chosen there that is not
///   ready is an error, never replaced) or, when that is automatic too, the first ready
///   helper in Automatic's order; otherwise an explicit helper id (e.g. `'claude'`,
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
  'ai_share_favorites': false,
  'ai_share_favorites_helper': '',
  'ai_typed_only': false,
};

/// Whether [value] is valid for an AI setting [key].
bool validAiSetting(String key, Object? value) => switch (key) {
  'ai_enabled' => value == null || value is bool,
  'ai_helper' =>
    value == null ||
        (value is String && value.length <= 160 && !value.contains('\x00')),
  'ai_token_hint' => value is bool,
  'ai_share_favorites' => value is bool,
  'ai_share_favorites_helper' =>
    value == null ||
        (value is String && value.length <= 180 && !value.contains('\x00')),
  'ai_typed_only' => value is bool,
  _ => false,
};

/// Whether [helperId] is a local model server that Maprisma Radio itself talks to over
/// loopback HTTP and that runs every model on this PC: llama-server (`llama:`) and
/// LM Studio (`lmstudio:`), decided by the id alone.
///
/// Ollama (`ollama:`) is never local (0.9.8): its daemon can forward a question to a cloud
/// model, and its `/api/chat` takes a bare model name with no local-only switch, so no
/// check before the send can hold for the send itself. AI agents (Claude Code, Codex,
/// Hermes, pi and every other CLI) are never local either, whatever model they are set up
/// with: their final endpoint is theirs to choose. Saved favorites and private station
/// names never go to Ollama or an agent.
bool radioHelperIsLocal(String helperId) {
  for (final prefix in const ['llama:', 'lmstudio:']) {
    if (helperId.startsWith(prefix) && helperId.length > prefix.length) return true;
  }
  return false;
}

/// Whether [helperId] is an Ollama model (`ollama:<model>`): its own tier, never local.
bool radioHelperIsOllama(String helperId) =>
    helperId.startsWith('ollama:') && helperId.length > 'ollama:'.length;

/// 0 a local model server (llama-server / LM Studio), 1 Ollama, 2 an AI agent: by id alone.
int radioHelperTier(String helperId) =>
    radioHelperIsLocal(helperId) ? 0 : (radioHelperIsOllama(helperId) ? 1 : 2);

/// [helpers] in Automatic's order, local first: llama-server / LM Studio, then Ollama, AI
/// agents last (stable within a tier; the same order as maprisma-kit's `resolveSharedHelper`). Every list and every pick goes through it, so the helper lists,
/// the shown helper, Automatic and the helper that is asked always agree.
List<RadioAiHelper> radioAutomaticOrder(Iterable<RadioAiHelper> helpers) {
  final tiers = [<RadioAiHelper>[], <RadioAiHelper>[], <RadioAiHelper>[]];
  for (final h in helpers) {
    tiers[radioHelperTier(h.id)].add(h);
  }
  return [...tiers[0], ...tiers[1], ...tiers[2]];
}

/// Consent key for saved favorites sharing with [helper]: only local model servers
/// (llama-server, LM Studio) have one (`'<id>|local'`); Ollama and agents get `''`
/// (there is nothing to consent to). Switching helpers needs fresh confirmation;
/// consents saved for agents or Ollama by older versions (`'pi|local'`,
/// `'claude|cloud'`, `'ollama:…|local'` …) never match again and are cleared.
String aiHelperConsentKey(RadioAiHelper? helper) {
  final id = helper?.id.trim() ?? '';
  return id.isNotEmpty && radioHelperIsLocal(id) ? '$id|local' : '';
}

/// Whether saved favorites sharing was confirmed for [activeHelper], a local model
/// server (always false for Ollama and agents).
bool aiShareFavoritesMatchesHelper(
  Map<String, dynamic> settings,
  RadioAiHelper? activeHelper,
) {
  if (settings['ai_share_favorites'] != true) return false;
  final key = aiHelperConsentKey(activeHelper);
  if (key.isEmpty) return false;
  final raw = settings['ai_share_favorites_helper'];
  return raw is String && raw.trim() == key;
}

/// Whether saved favorites sharing is effectively active for [activeHelper].
bool effectiveAiShareFavorites(
  Map<String, dynamic> settings,
  RadioAiHelper? activeHelper,
) =>
    settings['ai_typed_only'] != true &&
    aiShareFavoritesMatchesHelper(settings, activeHelper);

/// Whether Ask AI is effectively active given the persisted `ai_enabled`
/// [setting] and currently [readyHelpers].
bool aiEffective(Object? setting, Iterable<Object?> readyHelpers) =>
    setting is bool ? setting : readyHelpers.isNotEmpty;

/// Descriptor of a discovered CLI AI agent or loopback model-server model.
class RadioAiHelper {
  const RadioAiHelper({
    required this.id,
    required this.name,
    this.installed = false,
    this.ready = false,
    this.note = '',
    this.verified = false,
  });

  final String id;
  final String name;
  final bool installed;
  final bool ready;
  final String note;

  /// A local model server (by id only, [radioHelperIsLocal]); Ollama and agents never are.
  bool get local => radioHelperIsLocal(id);
  final bool verified;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is RadioAiHelper &&
          other.id == id &&
          other.name == name &&
          other.installed == installed &&
          other.ready == ready &&
          other.note == note &&
          other.verified == verified);

  @override
  int get hashCode => Object.hash(id, name, installed, ready, note, verified);
}

/// Returns only helpers that are ready to answer right now, in Automatic's order
/// ([radioAutomaticOrder]).
List<RadioAiHelper> readyRadioHelpers(Iterable<RadioAiHelper> helpers) => [
  for (final h in radioAutomaticOrder(helpers))
    if (h.ready) h,
];

/// Returns the ids of all ready helpers in Automatic's order ([radioAutomaticOrder]).
List<String> readyHelperIds(Iterable<RadioAiHelper> helpers) => [
  for (final h in readyRadioHelpers(helpers)) h.id,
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

/// The helper the user chose (the app's [appHelper], else Maprisma Settings'
/// [sharedHelper]), or `''` for automatic.
String chosenRadioAiHelperId({Object? appHelper, Object? sharedHelper}) {
  final app = normalizeAiHelperSetting(appHelper);
  if (app.isNotEmpty) return app;
  return normalizeAiHelperSetting(sharedHelper);
}

/// Resolves the active ready [RadioAiHelper]:
/// 1. A chosen helper ([chosenRadioAiHelperId]: the app's [appHelper], else Maprisma
///    Settings' [sharedHelper] from `~/.config/maprisma-ai/settings.json`) is used only
///    when it is ready; otherwise the result is `null` (Ask AI stops with "… is not
///    available"), never another helper in its place.
/// 2. Automatic: the first ready helper in Automatic's order ([radioAutomaticOrder]:
///    llama-server / LM Studio, else Ollama, else an AI agent).
/// Returns `null` when no helper is ready.
RadioAiHelper? resolveRadioAiHelper({
  Object? appHelper,
  Object? sharedHelper,
  required List<RadioAiHelper> helpers,
}) {
  final ready = readyRadioHelpers(helpers);
  final chosen = chosenRadioAiHelperId(appHelper: appHelper, sharedHelper: sharedHelper);
  if (chosen.isNotEmpty) {
    for (final h in ready) {
      if (h.id == chosen) return h;
    }
    return null;
  }
  return ready.firstOrNull;
}
