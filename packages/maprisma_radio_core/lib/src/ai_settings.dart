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
        (value is String && value.length <= 200 && !value.contains('\x00')),
  'ai_typed_only' => value is bool,
  _ => false,
};

/// Whether [helperId] is a llama-server (`llama:`) or LM Studio (`lmstudio:`) model: the
/// first tier of Automatic's order, decided by the id alone.
///
/// A tier for the order only, never a promise (0.9.8): a model server on this PC can still
/// pass a question on (a local proxy, a cloud model behind it), so no text, consent or
/// data rule depends on it. Saved favorites and private station names go only to a helper
/// the user approved for them ([aiHelperConsentKey]).
bool radioHelperIsModelServer(String helperId) {
  for (final prefix in const ['llama:', 'lmstudio:']) {
    if (helperId.startsWith(prefix) && helperId.length > prefix.length) return true;
  }
  return false;
}

/// Whether [helperId] is an Ollama model (`ollama:<model>`): Automatic's second tier.
bool radioHelperIsOllama(String helperId) =>
    helperId.startsWith('ollama:') && helperId.length > 'ollama:'.length;

/// 0 llama-server / LM Studio, 1 Ollama, 2 an AI agent: by id alone (the order only).
int radioHelperTier(String helperId) =>
    radioHelperIsModelServer(helperId) ? 0 : (radioHelperIsOllama(helperId) ? 1 : 2);

/// Whether private data (saved favorites, custom nicknames) may go to [helperId] at all,
/// after the user's consent: an AI agent, yes; a model server (llama-server, LM Studio,
/// Ollama), never. What answers on a loopback port (the server, an ssh -L or container
/// forward, a proxy to a cloud model) cannot be identified beyond its account, so a
/// consent for it could only ever name the address (0.9.11).
bool radioHelperTakesPrivateData(String helperId) =>
    helperId.trim().isNotEmpty && radioHelperServerName(helperId) == null;

/// Default loopback ports of the model servers Maprisma Radio talks to.
const radioLlamaPort = 8080;
const radioLmStudioPort = 1234;
const radioOllamaPort = 11434;

/// The server behind a model-server helper id (`llama-server`, `LM Studio`, `Ollama`), or
/// null for an AI agent.
String? radioHelperServerName(String helperId) {
  if (helperId.startsWith('llama:') && helperId.length > 'llama:'.length) {
    return 'llama-server';
  }
  if (helperId.startsWith('lmstudio:') &&
      helperId.length > 'lmstudio:'.length) {
    return 'LM Studio';
  }
  if (radioHelperIsOllama(helperId)) return 'Ollama';
  return null;
}

/// [helpers] in Automatic's order: llama-server / LM Studio, then Ollama, AI agents last
/// (stable within a tier; the same order as maprisma-kit's `resolveSharedHelper`). Every
/// list and every pick goes through it, so the helper lists, the shown helper, Automatic
/// and the helper that is asked always agree.
List<RadioAiHelper> radioAutomaticOrder(Iterable<RadioAiHelper> helpers) {
  final tiers = [<RadioAiHelper>[], <RadioAiHelper>[], <RadioAiHelper>[]];
  for (final h in helpers) {
    tiers[radioHelperTier(h.id)].add(h);
  }
  return [...tiers[0], ...tiers[1], ...tiers[2]];
}

/// Suffix of a saved-favorites approval (0.9.8). Approvals of older versions (`'<id>|local'`,
/// `'<id>|cloud'`, and `'<id>|approved'` of 0.9.8 to 0.9.x, not bound to an endpoint) never
/// match again and are cleared, so the user is asked again.
const radioFavoritesApprovalSuffix = '|approved';

/// The one endpoint a send to [helper] reaches: a model server's loopback address
/// ([RadioAiHelper.destinationAddress], `127.0.0.1:<port>`, the address the approval names and
/// every request uses), `'agent'` for an AI agent, `''` without a helper.
String radioHelperEndpoint(RadioAiHelper? helper) {
  if (helper == null || helper.id.trim().isEmpty) return '';
  final address = helper.destinationAddress;
  return address.isEmpty ? 'agent' : address;
}

final _endpointPattern = RegExp(r'^(agent|127\.0\.0\.1:([1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5]))$');

/// Approval key for sending saved favorites to [helper]: `'<id>|<endpoint>|approved'`
/// ([radioHelperEndpoint], `agent` for an AI agent), `''` without one. The approval names its
/// helper, so another helper needs a fresh approval.
///
/// A model server never gets one ([radioHelperTakesPrivateData], 0.9.11): `''`, so its
/// favorites switch stays off and a stored server approval no longer matches (it is cleared).
String aiHelperConsentKey(RadioAiHelper? helper) {
  final id = helper?.id.trim() ?? '';
  if (id.isEmpty || !radioHelperTakesPrivateData(id)) return '';
  return '$id|${radioHelperEndpoint(helper)}$radioFavoritesApprovalSuffix';
}

/// The helper id the user approved for saved favorites, or `''` (none, an approval of an
/// older version, or "Only send what I typed" on).
String approvedFavoritesHelperId(Map<String, dynamic> settings) {
  if (settings['ai_share_favorites'] != true || settings['ai_typed_only'] == true) {
    return '';
  }
  final raw = settings['ai_share_favorites_helper'];
  if (raw is! String) return '';
  final key = raw.trim();
  if (!key.endsWith(radioFavoritesApprovalSuffix)) return '';
  final rest = key.substring(0, key.length - radioFavoritesApprovalSuffix.length);
  final cut = rest.lastIndexOf('|');
  // an approval without an endpoint (older versions) counts as none
  if (cut <= 0 || !_endpointPattern.hasMatch(rest.substring(cut + 1))) return '';
  final id = rest.substring(0, cut);
  // an approval stored for a model server (0.9.10) does not carry over: never one for a server
  return radioHelperTakesPrivateData(id) ? id : '';
}

/// Whether saved favorites sharing was approved for [activeHelper] itself.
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
    this.address = '',
    this.hasTools = false,
  });

  final String id;
  final String name;
  final bool installed;
  final bool ready;
  final String note;

  /// A llama-server, LM Studio or Ollama model ([radioHelperServerName]); the kind only,
  /// never a promise about where a question goes next.
  bool get modelServer => radioHelperServerName(id) != null;
  final bool verified;

  /// `host:port` of a model server's model (`127.0.0.1:8080`), `''` for an AI agent.
  final String address;

  /// An AI agent that keeps tools Maprisma Radio cannot switch off (file reads, MCP
  /// servers): never ready, never chosen, refused before anything is sent, because every
  /// prompt carries station and programme data from the web ([radioHelperSealed]).
  final bool hasTools;

  /// Where a question to this helper is sent: the model server's loopback address (its
  /// default port when discovery left none), `''` for an AI agent.
  String get destinationAddress {
    if (address.isNotEmpty) return address;
    final port = switch (radioHelperServerName(id)) {
      'llama-server' => radioLlamaPort,
      'LM Studio' => radioLmStudioPort,
      'Ollama' => radioOllamaPort,
      _ => 0,
    };
    return port == 0 ? '' : '127.0.0.1:$port';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is RadioAiHelper &&
          other.id == id &&
          other.name == name &&
          other.installed == installed &&
          other.ready == ready &&
          other.note == note &&
          other.verified == verified &&
          other.address == address &&
          other.hasTools == hasTools);

  @override
  int get hashCode =>
      Object.hash(id, name, installed, ready, note, verified, address, hasTools);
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
