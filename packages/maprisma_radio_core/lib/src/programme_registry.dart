import 'dart:convert';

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

  final String id;

  /// `spi`, `bbc_rms`, `orf_audioapi` or `azuracast`.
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

  LocalZone get fileZone => euZoneByName(fileTimezone) ?? const FixedOffsetZone(0);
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
  });

  final String key;
  final List<String> names;
  final String country;
  final List<String> homepageHosts;
  final List<String> streamHosts;
  final List<String> streamPathContains;
  final String providerId;
  final Map<String, String> params;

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
      if (type is! String || !const {'spi', 'bbc_rms', 'orf_audioapi', 'azuracast'}.contains(type)) {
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
