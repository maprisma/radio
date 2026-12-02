import 'dart:convert';

import 'iana_zone.dart';
import 'programme_sources_data.dart';
import 'schedule.dart';
import 'station.dart';

/// One provider block of the shared registry (`programme_sources.json → providers`).
class ProgrammeProviderInfo {
  const ProgrammeProviderInfo({
    required this.id,
    required this.type,
    required this.label,
    required this.hosts,
    required this.urlTemplate,
    required this.fileTimezone,
    required this.daysAhead,
    required this.daysBack,
    this.probePathRegex,
  });

  /// The id in the registry (`<continent>:<id>` for an installed list's provider).
  final String id;

  /// The id without a continent prefix (`ard_spi`).
  String get baseId => id.contains(':') ? id.substring(id.indexOf(':') + 1) : id;

  ProgrammeProviderInfo withId(String newId) => ProgrammeProviderInfo(
    id: newId,
    type: type,
    label: label,
    hosts: hosts,
    urlTemplate: urlTemplate,
    fileTimezone: fileTimezone,
    daysAhead: daysAhead,
    daysBack: daysBack,
    probePathRegex: probePathRegex,
  );

  /// One of [programmeProviderTypes].
  final String type;
  final String label;

  /// The only hosts requests may go to (AzuraCast: empty, the station's own host).
  final List<String> hosts;
  final String urlTemplate;

  /// IANA zone of the file dates, or `station` (AzuraCast).
  final String fileTimezone;
  final int daysAhead;
  final int daysBack;

  /// AzuraCast probe: shortcode from the stream path.
  final RegExp? probePathRegex;

  /// The file zone (EU rule, else the system tz database, else UTC).
  LocalZone get fileZone => programmeZoneByName(fileTimezone);
}

/// One registry station (`programme_sources.json → stations[]`).
class RegistryStation {
  const RegistryStation({
    required this.key,
    required this.names,
    required this.country,
    required this.homepageHosts,
    required this.streamHosts,
    required this.streamPathContains,
    required this.providerId,
    required this.params,
    this.continent = '',
  });

  final String key;
  final List<String> names;
  final String country;
  final List<String> homepageHosts;
  final List<String> streamHosts;
  final List<String> streamPathContains;
  final String providerId;
  final Map<String, String> params;

  /// The registry's `continent` field (empty: derive it from the country).
  final String continent;

  RegistryStation withProvider(String id) => RegistryStation(
    key: key,
    names: names,
    country: country,
    homepageHosts: homepageHosts,
    streamHosts: streamHosts,
    streamPathContains: streamPathContains,
    providerId: id,
    params: params,
    continent: continent,
  );

  /// The canonical display name.
  String get displayName => names.isEmpty ? key : names.first;
}

/// The curated programme-guide registry (SPEC §6, NOTES §5).
class ProgrammeRegistry {
  ProgrammeRegistry._(this.providers, this.stations, this.tvaGenres, this.orfRessorts, this.labelKeywords);

  final Map<String, ProgrammeProviderInfo> providers;
  final List<RegistryStation> stations;

  /// `genre_map.tva_content_cs`: code after `ContentCS:<year>:` → genre.
  final Map<String, String> tvaGenres;

  /// `genre_map.orf_ressort`.
  final Map<String, String> orfRessorts;

  /// `genre_map.label_keywords`: genre → folded keywords.
  final Map<String, List<String>> labelKeywords;

  late final Map<String, RegistryStation> byKey = {for (final s in stations) s.key: s};

  static ProgrammeRegistry? _builtIn;

  /// The registry shipped with the app (`data/programme_sources.json`).
  static ProgrammeRegistry get builtIn => _builtIn ??= ProgrammeRegistry.parse(programmeSourcesJson);

  /// The bundled genre maps with other [providers] and [stations] (guide updates).
  factory ProgrammeRegistry.compose(
    ProgrammeRegistry base, {
    required Map<String, ProgrammeProviderInfo> providers,
    required List<RegistryStation> stations,
  }) => ProgrammeRegistry._(providers, stations, base.tvaGenres, base.orfRessorts, base.labelKeywords);

  /// Parses a downloaded guide list strictly (SPEC §10.1): the document is cleaned by
  /// [cleanRegistryUpdate] first (unknown provider types or fields, bad hosts or URLs drop
  /// that provider / station), then parsed like the bundled registry. Throws
  /// [FormatException] for a broken document or one over the caps.
  factory ProgrammeRegistry.parseUpdate(String text) =>
      ProgrammeRegistry.parse(jsonEncode(cleanRegistryUpdate(jsonDecode(text))));

  /// Parses a registry document. Throws [FormatException] for a broken document; entries
  /// with missing fields or unknown providers are skipped.
  factory ProgrammeRegistry.parse(String text) {
    final root = jsonDecode(text);
    if (root is! Map) throw const FormatException('registry: not an object');
    List<String> strList(Object? v) => v is List ? [for (final x in v) if (x is String) x] : const [];

    final providers = <String, ProgrammeProviderInfo>{};
    final rawProviders = root['providers'];
    if (rawProviders is! Map) throw const FormatException('registry: no providers');
    for (final e in rawProviders.entries) {
      final p = e.value;
      if (e.key is! String || p is! Map) continue;
      final type = p['type'];
      if (type is! String || !programmeProviderTypes.contains(type)) {
        continue;
      }
      final probe = p['probe'];
      RegExp? probeRe;
      if (probe is Map && probe['stream_path_regex'] is String) {
        probeRe = RegExp(probe['stream_path_regex'] as String);
      }
      providers[e.key as String] = ProgrammeProviderInfo(
        id: e.key as String,
        type: type,
        label: p['label'] is String ? p['label'] as String : e.key as String,
        hosts: [for (final h in strList(p['hosts'])) h.toLowerCase()],
        urlTemplate: p['url_template'] is String ? p['url_template'] as String : '',
        fileTimezone: p['file_timezone'] is String ? p['file_timezone'] as String : 'UTC',
        daysAhead: p['days_ahead'] is int ? (p['days_ahead'] as int).clamp(0, 14) : 0,
        daysBack: p['days_back'] is int ? (p['days_back'] as int).clamp(0, 30) : 1,
        probePathRegex: probeRe,
      );
    }

    final stations = <RegistryStation>[];
    final rawStations = root['stations'];
    if (rawStations is! List) throw const FormatException('registry: no stations');
    for (final s in rawStations) {
      if (s is! Map) continue;
      final key = s['key'];
      final provider = s['provider'];
      final match = s['match'];
      if (key is! String || provider is! String || !providers.containsKey(provider) || match is! Map) {
        continue;
      }
      final params = <String, String>{};
      final rawParams = s['params'];
      if (rawParams is Map) {
        for (final p in rawParams.entries) {
          if (p.key is String && p.value is String) params[p.key as String] = p.value as String;
        }
      }
      stations.add(RegistryStation(
        key: key,
        names: strList(s['names']),
        country: (s['country'] is String ? s['country'] as String : '').toUpperCase(),
        homepageHosts: [for (final h in strList(match['homepage_hosts'])) h.toLowerCase()],
        streamHosts: [for (final h in strList(match['stream_hosts'])) h.toLowerCase()],
        streamPathContains: [for (final h in strList(match['stream_path_contains'])) h.toLowerCase()],
        providerId: provider,
        params: params,
        continent: _continents.contains(s['continent']) ? s['continent'] as String : '',
      ));
    }

    final genreMap = root['genre_map'] is Map ? root['genre_map'] as Map : const {};
    Map<String, String> strMap(Object? v) => v is Map
        ? {for (final e in v.entries) if (e.key is String && e.value is String) e.key as String: e.value as String}
        : {};
    final labels = <String, List<String>>{};
    final rawLabels = genreMap['label_keywords'];
    if (rawLabels is Map) {
      for (final e in rawLabels.entries) {
        if (e.key is String) labels[e.key as String] = [for (final k in strList(e.value)) foldForMatch(k)];
      }
    }
    return ProgrammeRegistry._(
      providers,
      stations,
      strMap(genreMap['tva_content_cs']),
      strMap(genreMap['orf_ressort']),
      labels,
    );
  }

  // ---- matching (programme_sources.json → matching, implemented literally) ----

  late final Map<(String, String), List<RegistryStation>> _aliases = () {
    final out = <(String, String), List<RegistryStation>>{};
    for (final s in stations) {
      for (final a in s.names) {
        final list = out.putIfAbsent((normalizeStationName(a), s.country), () => []);
        if (!list.contains(s)) list.add(s);
      }
    }
    return out;
  }();

  /// Rule 1: by stream host + path. Null when nothing or a tie matches.
  RegistryStation? matchByStream(Iterable<String> urls) {
    final best = <RegistryStation, int>{};
    for (final u in urls) {
      final uri = Uri.tryParse(u.trim());
      if (uri == null || uri.host.isEmpty) continue;
      final host = uri.host.toLowerCase();
      final path = '${uri.path.toLowerCase()}/';
      for (final s in stations) {
        if (!_hostMatches(host, s.streamHosts)) continue;
        var len = s.streamPathContains.isEmpty ? 0 : -1;
        for (final t in s.streamPathContains) {
          if (path.contains(t) && t.length > len) len = t.length;
        }
        if (len >= 0 && len > (best[s] ?? -1)) best[s] = len;
      }
    }
    if (best.isEmpty) return null;
    final top = best.values.reduce((a, b) => a > b ? a : b);
    final winners = [for (final e in best.entries) if (e.value == top) e.key];
    return winners.length == 1 ? winners.single : null;
  }

  /// Rule 2: exact normalized alias, country must agree when both are set.
  RegistryStation? matchByName(String name, String countryCode) {
    final n = normalizeStationName(name);
    if (n.isEmpty) return null;
    final cc = countryCode.trim().toUpperCase();
    for (final e in _aliases.entries) {
      if (e.key.$1 != n) continue;
      final c = e.key.$2;
      if (c.isEmpty || cc.isEmpty || c == cc) return e.value.first;
    }
    return null;
  }

  /// Rule 3: homepage host (without www./www1.) equals or is a subdomain of exactly one
  /// station's homepage_hosts entry.
  RegistryStation? matchByHomepage(String homepage) {
    final uri = Uri.tryParse(homepage.trim());
    if (uri == null || uri.host.isEmpty) return null;
    var host = uri.host.toLowerCase();
    for (final p in const ['www.', 'www1.']) {
      if (host.startsWith(p)) {
        host = host.substring(p.length);
        break;
      }
    }
    final hits = <RegistryStation>{};
    for (final s in stations) {
      for (final h in s.homepageHosts) {
        if (host == h || host.endsWith('.$h')) hits.add(s);
      }
    }
    return hits.length == 1 ? hits.single : null;
  }

  /// The registry station for a radio-browser station (first rule with one result wins).
  RegistryStation? match(RadioStation st) =>
      matchByStream([st.streamUrl]) ??
      matchByName(st.name, st.countryCode) ??
      (st.customName != null ? matchByName(st.customName!, st.countryCode) : null) ??
      matchByHomepage(st.homepage);

  static bool _hostMatches(String host, List<String> entries) {
    for (final e in entries) {
      if (e.startsWith('.') ? host.endsWith(e) : host == e) return true;
    }
    return false;
  }

  /// Every URL a station's params name (registry test: hosts must be provider hosts).
  static Iterable<Uri> paramUrls(RegistryStation s) sync* {
    for (final v in s.params.values) {
      if (v.startsWith('https://') || v.startsWith('http://')) {
        final u = Uri.tryParse(v.replaceAll('{date}', '20260101').replaceAll('{date_iso}', '2026-01-01'));
        if (u != null) yield u;
      }
    }
  }
}

const Set<String> _noiseTokens = {
  'mp3', 'aac', 'aacp', 'opus', 'ogg', 'flac', 'hls', 'hd', 'hq', 'low', 'mid', 'high', //
  'adaptive', 'stream', 'live', 'https', 'http', //
  '24', '32', '48', '56', '64', '96', '112', '128', '160', '192', '256', '320',
};
final RegExp _bitrateToken = RegExp(r'^\d+(k|kbps|kbit|kbits)$');
final RegExp _nonAlnumRun = RegExp(r'[^a-z0-9]+');

/// Letters that NFKD splits into a base letter plus combining marks (lower-case), mapped to
/// the base letter. Letters without a decomposition (ß, ø, ł, đ, ı) are not in the map and
/// become separators, exactly as NFKD + "drop combining marks" + `[^a-z0-9]` does.
const Map<int, String> _nfkdBase = {
  0xe0: 'a', 0xe1: 'a', 0xe2: 'a', 0xe3: 'a', 0xe4: 'a', 0xe5: 'a', 0x101: 'a', 0x103: 'a', 0x105: 'a',
  0xe7: 'c', 0x107: 'c', 0x109: 'c', 0x10b: 'c', 0x10d: 'c', 0x10f: 'd',
  0xe8: 'e', 0xe9: 'e', 0xea: 'e', 0xeb: 'e', 0x113: 'e', 0x115: 'e', 0x117: 'e', 0x119: 'e', 0x11b: 'e',
  0x11d: 'g', 0x11f: 'g', 0x121: 'g', 0x123: 'g', 0x125: 'h',
  0xec: 'i', 0xed: 'i', 0xee: 'i', 0xef: 'i', 0x129: 'i', 0x12b: 'i', 0x12d: 'i', 0x12f: 'i',
  0x135: 'j', 0x137: 'k', 0x13a: 'l', 0x13c: 'l', 0x13e: 'l',
  0xf1: 'n', 0x144: 'n', 0x146: 'n', 0x148: 'n',
  0xf2: 'o', 0xf3: 'o', 0xf4: 'o', 0xf5: 'o', 0xf6: 'o', 0x14d: 'o', 0x14f: 'o', 0x151: 'o',
  0x155: 'r', 0x157: 'r', 0x159: 'r', 0x15b: 's', 0x15d: 's', 0x15f: 's', 0x161: 's', 0x219: 's',
  0x163: 't', 0x165: 't', 0x21b: 't',
  0xf9: 'u', 0xfa: 'u', 0xfb: 'u', 0xfc: 'u', 0x169: 'u', 0x16b: 'u', 0x16d: 'u', 0x16f: 'u', 0x171: 'u', 0x173: 'u',
  0x175: 'w', 0xfd: 'y', 0xff: 'y', 0x177: 'y', 0x17a: 'z', 0x17c: 'z', 0x17e: 'z',
};

String _nfkdFold(String lower) {
  final out = StringBuffer();
  for (final r in lower.runes) {
    if (r >= 0xff01 && r <= 0xff5e) {
      out.writeCharCode(r - 0xfee0); // full-width ASCII (NFKD compatibility)
    } else {
      final base = _nfkdBase[r];
      if (base != null) {
        out.write(base);
      } else {
        out.writeCharCode(r);
      }
    }
  }
  return out.toString().toLowerCase();
}

/// `matching.2_name`: NFKD, drop combining marks, lower-case, every non-[a-z0-9] run → one
/// space, trim, then drop trailing noise tokens (codecs, "stream", "live", bitrates).
String normalizeStationName(String name) {
  final tokens = _nfkdFold(name.toLowerCase())
      .replaceAll(_nonAlnumRun, ' ')
      .trim()
      .split(' ')
      .where((t) => t.isNotEmpty)
      .toList();
  while (tokens.isNotEmpty && (_noiseTokens.contains(tokens.last) || _bitrateToken.hasMatch(tokens.last))) {
    tokens.removeLast();
  }
  return tokens.join(' ');
}

/// Case- and accent-folded text for keyword matching (ä→a, ß→ss, …).
String foldForMatch(String text) => normalizeSearchTextFolded(text);

/// Lower-case, accents folded (ä→a, ß→ss), whitespace collapsed.
String normalizeSearchTextFolded(String text) {
  final out = StringBuffer();
  for (final r in text.toLowerCase().runes) {
    if (r == 0xdf) {
      out.write('ss');
      continue;
    }
    final base = _nfkdBase[r];
    if (base != null) {
      out.write(base);
    } else {
      out.writeCharCode(r);
    }
  }
  return out.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
}


// ---------------------------------------------------------------------------- strict update

/// Caps of one downloaded guide list.
const int maxRegistryUpdateStations = 2000;
const int maxRegistryUpdateProviders = 50;

/// The provider types the app has parsers for.
const Set<String> programmeProviderTypes = {'spi', 'bbc_rms', 'orf_audioapi', 'azuracast', 'abc_au', 'npr_composer'};
const Set<String> _providerFields = {
  'type', 'label', 'hosts', 'file_timezone', 'days_ahead', 'days_back', 'terms', 'si_url', //
  'url_template', 'host_from', 'probe',
};
const Set<String> _stationFields = {'key', 'names', 'country', 'continent', 'match', 'provider', 'params', 'verified'};
const Set<String> _matchFields = {'homepage_hosts', 'stream_hosts', 'stream_path_contains'};
const Set<String> _continents = {'europe', 'north_america', 'south_america', 'asia', 'africa', 'oceania'};
final RegExp _idPattern = RegExp(r'^[a-z0-9_]{1,64}$');
final RegExp _paramName = RegExp(r'^[a-z_]{1,32}$');
final RegExp _dnsLabel = RegExp(r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$');

/// A plain public DNS name: lower-case labels, at least two, no IP address, no port, no
/// local-only suffix (punycode `xn--` is fine). [allowLeadingDot] for suffix entries.
bool isPlainPublicDnsName(String host, {bool allowLeadingDot = false}) {
  var h = host;
  if (allowLeadingDot && h.startsWith('.')) h = h.substring(1);
  if (h.isEmpty || h.length > 253 || h != h.toLowerCase()) return false;
  final labels = h.split('.');
  if (labels.length < 2 || !labels.every(_dnsLabel.hasMatch)) return false;
  if (RegExp(r'^[0-9]+$').hasMatch(labels.last)) return false; // IPv4 and numeric TLDs
  // other IPv4 spellings (`127.0.0.0x1`, `0x7f.0.0.1`)
  if (labels.every(RegExp(r'^(0x[0-9a-f]*|[0-9]+)$').hasMatch)) return false;
  const local = {'localhost', 'local', 'internal', 'lan', 'home', 'arpa', 'test', 'invalid', 'example', 'onion'};
  return !local.contains(labels.last);
}

final RegExp _placeholder = RegExp(r'\{[a-z_]{1,32}\}');

/// https on [hosts] (or exactly [ownHost]), port 443 at most, no user info. `{name}`
/// placeholders only in the path and query — never in the scheme or the authority, so a
/// filled-in value can never change the host or the port; [azuraTemplate]: the authority is
/// exactly `{host}` (the station's own host, checked when the URL is built).
bool _registryUrlOk(String url, {Set<String> hosts = const {}, String? ownHost, bool azuraTemplate = false}) {
  if (url.length > 400) return false;
  final m = RegExp(r'^https://([^/?#]*)([/?#].*)?$').firstMatch(url);
  if (m == null) return false;
  final authority = m.group(1)!, rest = m.group(2) ?? '';
  if (azuraTemplate ? authority != '{host}' : (authority.contains('{') || authority.contains('}'))) return false;
  if (rest.replaceAll(_placeholder, '').contains(RegExp('[{}]'))) return false;
  final u = Uri.tryParse('https://${azuraTemplate ? 'x.example.org' : authority}${rest.replaceAll(_placeholder, 'x')}');
  if (u == null || u.scheme != 'https' || u.userInfo.isNotEmpty || (u.hasPort && u.port != 443)) return false;
  if (azuraTemplate) return true;
  return ownHost != null ? u.host == ownHost : hosts.contains(u.host);
}

String? _cleanString(Object? v, int max) => v is String && v.length <= max && !v.contains(RegExp(r'[\x00-\x1f\x7f]')) ? v : null;

List<String>? _cleanList(Object? v, int maxItems, int maxLen, {bool Function(String)? ok}) {
  if (v is! List || v.length > maxItems) return null;
  final out = <String>[];
  for (final x in v) {
    final s = _cleanString(x, maxLen);
    if (s == null || (ok != null && !ok(s))) return null;
    out.add(s);
  }
  return out;
}

/// The strict check of a downloaded registry document; returns the cleaned document.
/// Throws [FormatException] when it is broken or over the caps.
Map<String, Object?> cleanRegistryUpdate(Object? root) {
  if (root is! Map) throw const FormatException('registry: not an object');
  final rawProviders = root['providers'];
  final rawStations = root['stations'];
  if (rawProviders is! Map || rawStations is! List) throw const FormatException('registry: no providers or stations');
  if (rawProviders.length > maxRegistryUpdateProviders) throw const FormatException('registry: too many providers');
  if (rawStations.length > maxRegistryUpdateStations) throw const FormatException('registry: too many stations');
  final bundledProbe = ProgrammeRegistry.builtIn.providers.values
      .where((p) => p.type == 'azuracast')
      .map((p) => p.probePathRegex?.pattern)
      .firstOrNull;

  final providers = <String, Object?>{};
  for (final e in rawProviders.entries) {
    final id = e.key, v = e.value;
    if (id is! String || !_idPattern.hasMatch(id) || v is! Map) continue;
    if (!v.keys.every(_providerFields.contains)) continue;
    final type = v['type'];
    if (type is! String || !programmeProviderTypes.contains(type)) continue;
    final hosts = _cleanList(v['hosts'], 20, 253, ok: isPlainPublicDnsName);
    if (hosts == null || (type != 'azuracast' && hosts.isEmpty)) continue;
    final label = _cleanString(v['label'], 100);
    final tz = v['file_timezone'];
    // any IANA name: resolved from the system tz database (UTC when it is missing)
    if (tz is! String || (tz != 'station' && tz != 'UTC' && !isIanaZoneName(tz))) continue;
    final template = v['url_template'];
    if (template != null) {
      if (template is! String) continue;
      // AzuraCast: only the station's own host ({host}); the others: their listed hosts
      if (!_registryUrlOk(template, hosts: hosts.toSet(), azuraTemplate: type == 'azuracast')) continue;
    }
    final si = v['si_url'];
    if (si != null && (si is! String || !_registryUrlOk(si, hosts: hosts.toSet()))) continue;
    final probe = v['probe'];
    if (probe != null) {
      // remote regular expressions are never compiled: only the bundled probe is accepted
      if (type != 'azuracast' || probe is! Map || probe['stream_path_regex'] != bundledProbe) continue;
    }
    bool dayOk(Object? d) => d == null || (d is int && d >= 0 && d <= 30);
    if (!dayOk(v['days_ahead']) || !dayOk(v['days_back'])) continue;
    providers[id] = {
      'type': type,
      'label': ?label,
      'hosts': hosts,
      'file_timezone': tz,
      'days_ahead': ?v['days_ahead'],
      'days_back': ?v['days_back'],
      'url_template': ?template,
      'probe': ?probe,
    };
  }

  final stations = <Object?>[];
  final keys = <String>{};
  for (final s in rawStations) {
    if (s is! Map || !s.keys.every(_stationFields.contains)) continue;
    final key = s['key'], provider = s['provider'], match = s['match'];
    if (key is! String || !_idPattern.hasMatch(key) || !keys.add(key)) continue;
    if (provider is! String || !providers.containsKey(provider) || match is! Map) continue;
    if (!match.keys.every(_matchFields.contains)) continue;
    final names = _cleanList(s['names'], 20, 256);
    if (names == null || names.isEmpty) continue;
    final country = s['country'];
    if (country is! String || !RegExp(r'^([A-Z]{2})?$').hasMatch(country)) continue;
    final homepage = _cleanList(match['homepage_hosts'] ?? const [], 20, 253, ok: isPlainPublicDnsName);
    final stream = _cleanList(match['stream_hosts'] ?? const [], 20, 254, ok: (h) => isPlainPublicDnsName(h, allowLeadingDot: true));
    final paths = _cleanList(match['stream_path_contains'] ?? const [], 20, 100);
    if (homepage == null || stream == null || paths == null) continue;
    final p = providers[provider]! as Map;
    final hosts = (p['hosts']! as List).cast<String>().toSet();
    final rawParams = s['params'] ?? const {};
    if (rawParams is! Map || rawParams.length > 12) continue;
    final params = <String, String>{};
    var ok = true;
    for (final e in rawParams.entries) {
      final name = e.key, value = _cleanString(e.value, 400);
      if (name is! String || !_paramName.hasMatch(name) || value == null) {
        ok = false;
        break;
      }
      params[name] = value;
    }
    if (!ok) continue;
    final tzParam = params['timezone'];
    if (tzParam != null && !isIanaZoneName(tzParam)) continue;
    bool isUrl(String v) => v.contains('://');
    if (p['type'] == 'azuracast') {
      // the station's own host, which must also be one of its stream hosts
      final host = params['host'];
      if (host == null || !isPlainPublicDnsName(host)) continue;
      if (!stream.any((h) => h == host || (h.startsWith('.') && host.endsWith(h)))) continue;
      if (params.containsKey('shortcode') && !RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(params['shortcode']!)) continue;
      if (params.values.any((v) => isUrl(v) && !_registryUrlOk(v, ownHost: host))) continue;
    } else if (params.values.any((v) => isUrl(v) && !_registryUrlOk(v, hosts: hosts))) {
      continue;
    }
    final continent = s['continent'];
    if (continent != null && (continent is! String || !_continents.contains(continent))) continue;
    stations.add({
      'key': key,
      'names': names,
      'country': country,
      'continent': ?continent,
      'match': {'homepage_hosts': homepage, 'stream_hosts': stream, 'stream_path_contains': paths},
      'provider': provider,
      'params': params,
    });
  }
  return {'version': root['version'], 'providers': providers, 'stations': stations};
}
