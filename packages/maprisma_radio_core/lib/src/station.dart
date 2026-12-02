import 'dart:io';

import 'categories.dart';
import 'continents.dart';
import 'safe_net.dart';

/// A JSON string field or null (never a cast error on hostile data).
String? _jStr(Object? v) => v is String ? v : null;

/// Latest stored timestamp (year 9999, still a valid [DateTime]).
const int maxStoredTimestampMs = 253402300799999;

/// A stored epoch-milliseconds value from JSON: finite numbers clamped to
/// [0, [maxStoredTimestampMs]], 0 for anything else (never throws).
int storedTimestampMs(Object? v) =>
    v is num && v.isFinite ? v.clamp(0, maxStoredTimestampMs).toInt() : 0;

/// Longest station name, nickname or group that is kept (UTF-16 code units).
const int maxStationLabelLength = 256;

final RegExp _controlChars = RegExp(r'[\u0000-\u001f\u007f-\u009f]');
final RegExp _whitespaceRun = RegExp(r'\s+');

/// Text from a directory, an import or a stream for a one-line label (window, menus,
/// MPRIS, bar icon): C0/C1 control characters and line breaks become spaces, whitespace
/// runs collapse, and the result is at most [maxLength] UTF-16 code units, never ending in
/// half a surrogate pair.
String cleanLabelText(String raw, {int maxLength = maxStationLabelLength}) {
  var clean = raw.replaceAll(_controlChars, ' ').replaceAll(_whitespaceRun, ' ').trim();
  if (clean.length > maxLength) {
    var end = maxLength;
    final last = clean.codeUnitAt(end - 1);
    if (last >= 0xd800 && last <= 0xdbff) end--; // keep surrogate pairs whole
    clean = clean.substring(0, end).trimRight();
  }
  return clean;
}

/// Longest country, region or language label that is kept.
const int maxPlaceLabelLength = 80;

/// Longest country code kept (ISO codes have 2 letters; a few sources send 3).
const int maxCountryCodeLength = 8;

/// Longest codec label kept (e.g. "AAC+", "MP3").
const int maxCodecLength = 16;

/// Longest single tag kept.
const int maxTagLength = 100;

/// A country / region / language / codec field: one clean line, capped at [maxLength].
String cleanMetaField(String? raw, int maxLength) =>
    cleanLabelText(raw ?? '', maxLength: maxLength);

/// Tags: each one cleaned and capped, empty ones dropped, at most [maxCount] kept.
List<String> cleanTagList(Iterable<String> raw, {int maxCount = 32}) {
  final out = <String>[];
  for (final t in raw.take(maxCount * 4)) {
    final clean = cleanLabelText(t, maxLength: maxTagLength);
    if (clean.isNotEmpty) out.add(clean);
    if (out.length >= maxCount) break;
  }
  return out;
}

/// A JSON number as a bounded int; 0 for anything else (huge numbers decode to Infinity).
int _jInt(Object? v) =>
    v is num && v.isFinite ? v.clamp(-0x7fffffff, 0x7fffffff).toInt() : 0;

int? _jIntOrNull(Object? v) =>
    v is num && v.isFinite ? v.clamp(-0x7fffffff, 0x7fffffff).toInt() : null;

/// A finite JSON number as double, else null.
double? _jDouble(Object? v) => v is num && v.isFinite ? v.toDouble() : null;

String _safeUrlOrEmpty(String? v) {
  final t = (v ?? '').trim();
  return t.isNotEmpty && isSafeStreamUrl(t) ? t : '';
}

bool _isBlockedHost(String hostname) {
  // same rules as safe_net.dart: local names, odd numeric IPv4 forms and every non-public
  // IP literal (CGNAT, NAT64, 6to4/Teredo, ULA, link-local …) are refused
  final String host;
  try {
    host = bareHost(hostname);
  } on BlockedHostException {
    return true;
  }
  final parsed = InternetAddress.tryParse(host);
  if (parsed != null) return isBlockedAddress(parsed);
  final labels = host.split('.');
  if (labels.every((l) => RegExp(r'^(0x[0-9a-f]*|[0-9]+)$').hasMatch(l))) return true;
  return false;
}

/// Validates that a radio stream URL uses http(s), has a non-local host, and contains
/// no leading dashes, whitespace, or control characters.
bool isSafeStreamUrl(String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty || trimmed.length > 2048 || trimmed.startsWith('-')) {
    return false;
  }
  // printable ASCII only: no C0/C1 controls, spaces, backslashes or look-alike characters
  for (var i = 0; i < trimmed.length; i++) {
    final code = trimmed.codeUnitAt(i);
    if (code <= 0x20 || code >= 0x7f || code == 0x5c) return false;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  if (uri.userInfo.isNotEmpty) return false;
  if (uri.hasPort && (uri.port <= 0 || uri.port > 65535)) return false;
  if (uri.host.isEmpty || _isBlockedHost(uri.host)) return false;
  return true;
}

/// Immutable representation of a radio station (from Radio Browser, seed list, or favorites snapshot).
class RadioStation {
  RadioStation({
    required this.uuid,
    required this.name,
    required this.streamUrl,
    this.homepage = '',
    this.favicon = '',
    this.tags = const [],
    this.country = '',
    this.countryCode = '',
    this.state = '',
    this.language = '',
    this.codec = '',
    this.bitrate = 0,
    this.votes = 0,
    this.clickCount = 0,
    this.lat,
    this.lon,
    this.estimatedGeo = false,
    String? continent,
    int? categoryMask,
    this.customName,
    this.group,
  }) : continent = continent ?? continentForStation(countryCode, lat, lon),
       categoryMask = categoryMask ?? computeCategoryMask(tags, name: name),
       _searchIndex = _buildSearchIndex(
         name: name,
         customName: customName,
         group: group,
         country: country,
         countryCode: countryCode,
         state: state,
         tags: tags,
         language: language,
       );

  final String uuid;
  final String name;
  final String streamUrl;
  final String homepage;
  final String favicon;
  final List<String> tags;
  final String country;
  final String countryCode;
  final String state;
  final String language;
  final String codec;
  final int bitrate;
  final int votes;
  final int clickCount;
  final double? lat;
  final double? lon;
  final bool estimatedGeo;
  final String continent;
  final int categoryMask;
  final String? customName;
  final String? group;
  final String _searchIndex;

  /// Display title (uses user's custom favorite nickname if set).
  String get displayName {
    final custom = customName?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    return name;
  }

  /// Whether this station has trustworthy coordinates for placement on the 3D globe.
  /// Rejects missing, out-of-range, NaN, and Null Island `(0, 0)` coordinates.
  bool get hasValidGeo {
    final la = lat;
    final lo = lon;
    if (la == null || lo == null) return false;
    if (!la.isFinite || !lo.isFinite) return false;
    if (la < -90 || la > 90 || lo < -180 || lo > 180) return false;
    if (la.abs() < 0.0001 && lo.abs() < 0.0001) return false;
    return true;
  }

  /// Human-friendly location string (e.g. "California, United States" or "Germany").
  String get locationLabel {
    final parts = <String>[];
    final st = state.trim();
    final co = country.trim();
    if (st.isNotEmpty && st.toLowerCase() != co.toLowerCase()) parts.add(st);
    if (co.isNotEmpty) parts.add(co);
    if (parts.isEmpty && countryCode.trim().isNotEmpty) {
      return countryCode.trim().toUpperCase();
    }
    return parts.join(', ');
  }

  /// Stream quality label (e.g. "AAC · 320 kbps").
  String get qualityLabel {
    final c = codec.trim().toUpperCase();
    if (c.isNotEmpty && bitrate > 0) return '$c · $bitrate kbps';
    if (c.isNotEmpty) return c;
    if (bitrate > 0) return '$bitrate kbps';
    return '';
  }

  /// Precomputed lowercase, diacritic-folded search haystack.
  String get searchIndex => _searchIndex;

  bool matchesCategory(RadioCategory category) {
    if (category == RadioCategory.all) return true;
    return (categoryMask & category.bit) != 0;
  }

  RadioStation copyWith({
    String? customName,
    bool clearCustomName = false,
    String? group,
    bool clearGroup = false,
  }) => RadioStation(
    uuid: uuid,
    name: name,
    streamUrl: streamUrl,
    homepage: homepage,
    favicon: favicon,
    tags: tags,
    country: country,
    countryCode: countryCode,
    state: state,
    language: language,
    codec: codec,
    bitrate: bitrate,
    votes: votes,
    clickCount: clickCount,
    lat: lat,
    lon: lon,
    estimatedGeo: estimatedGeo,
    continent: continent,
    categoryMask: categoryMask,
    customName: clearCustomName
        ? null
        : (customName == null ? this.customName : cleanLabelText(customName)),
    group: clearGroup ? null : (group == null ? this.group : cleanLabelText(group)),
  );

  /// Parse a station from the Radio Browser API JSON payload.
  /// Returns null if the station has no valid HTTP(S) stream URL or empty name.
  static RadioStation? fromRadioBrowserJson(Map<String, dynamic> json) {
    try {
      return _fromRadioBrowserJson(json);
    } on Object {
      return null; // one hostile entry never aborts a whole list
    }
  }

  static RadioStation? _fromRadioBrowserJson(Map<String, dynamic> json) {
    final uuid = (_jStr(json['stationuuid']) ?? '').trim();
    final name = _cleanName(_jStr(json['name']) ?? '');
    if (uuid.isEmpty || name.isEmpty) return null;

    final resolved = (_jStr(json['url_resolved']) ?? '').trim();
    final rawUrl = (_jStr(json['url']) ?? '').trim();
    final streamUrl = isSafeStreamUrl(resolved)
        ? resolved
        : (isSafeStreamUrl(rawUrl) ? rawUrl : '');
    if (streamUrl.isEmpty) return null;

    final tagText = _jStr(json['tags']) ?? '';
    // only the first 4 KiB of tags are looked at (12 are kept): a huge tag list costs nothing
    final rawTags = cleanTagList(
      (tagText.length > 4096 ? tagText.substring(0, 4096) : tagText).split(','),
      maxCount: 12,
    );

    double? parseCoord(Object? v) {
      if (v is num) return v.toDouble();
      if (v is String) return double.tryParse(v);
      return null;
    }

    final rawLat = parseCoord(json['geo_lat']);
    final rawLon = parseCoord(json['geo_long']);
    final validGeo =
        rawLat != null &&
        rawLon != null &&
        rawLat.isFinite &&
        rawLon.isFinite &&
        rawLat >= -90 &&
        rawLat <= 90 &&
        rawLon >= -180 &&
        rawLon <= 180 &&
        !(rawLat.abs() < 0.0001 && rawLon.abs() < 0.0001);

    final countryCode = cleanMetaField(
      _jStr(json['countrycode']),
      maxCountryCodeLength,
    ).toUpperCase();
    double? finalLat = validGeo ? rawLat : null;
    double? finalLon = validGeo ? rawLon : null;
    var estimatedGeo = false;
    if (!validGeo && countryCode.isNotEmpty) {
      final est = estimatedCoordsForCountry(countryCode, uuid);
      if (est != null) {
        finalLat = est.$1;
        finalLon = est.$2;
        estimatedGeo = true;
      }
    }

    final favicon = (_jStr(json['favicon']) ?? '').trim();
    final homepage = (_jStr(json['homepage']) ?? '').trim();

    return RadioStation(
      uuid: uuid,
      name: name,
      streamUrl: streamUrl,
      homepage: isSafeStreamUrl(homepage) ? homepage : '',
      favicon: isSafeStreamUrl(favicon) ? favicon : '',
      tags: rawTags,
      country: _cleanCountry(cleanMetaField(_jStr(json['country']), maxPlaceLabelLength)),
      countryCode: countryCode,
      state: cleanMetaField(_jStr(json['state']), maxPlaceLabelLength),
      language: cleanMetaField(_jStr(json['language']), maxPlaceLabelLength),
      codec: cleanMetaField(_jStr(json['codec']), maxCodecLength).toUpperCase(),
      bitrate: _jInt(json['bitrate']),
      votes: _jInt(json['votes']),
      clickCount: _jInt(json['clickcount']),
      lat: finalLat,
      lon: finalLon,
      estimatedGeo: estimatedGeo,
    );
  }

  /// Parse a station from our compact cache / favorites JSON format (also accepts Earth Radio Map snake_case).
  static RadioStation? fromJson(Map<String, dynamic> json) {
    try {
      return _fromJson(json);
    } on Object {
      return null;
    }
  }

  static RadioStation? _fromJson(Map<String, dynamic> json) {
    final uuid = (_jStr(json['uuid']) ?? _jStr(json['stationuuid']) ?? '')
        .trim();
    final name = _cleanName(_jStr(json['name']) ?? '');
    final streamUrl =
        (_jStr(json['streamUrl']) ??
                _jStr(json['url_resolved']) ??
                _jStr(json['url']) ??
                '')
            .trim();
    if (uuid.isEmpty || name.isEmpty || !isSafeStreamUrl(streamUrl)) {
      return null;
    }
    final rawTags = json['tags'];
    final tags = rawTags is List
        ? cleanTagList(rawTags.take(128).whereType<String>())
        : const <String>[];
    final cc = cleanMetaField(
      _jStr(json['countryCode']) ?? _jStr(json['country_code']),
      maxCountryCodeLength,
    ).toUpperCase();
    var lat = _jDouble(json['lat']);
    var lon = _jDouble(json['lon']);
    var estimatedGeo =
        json['estimatedGeo'] == true || json['estimated_geo'] == true;
    if ((lat == null || lon == null) && cc.isNotEmpty) {
      final est = estimatedCoordsForCountry(cc, uuid);
      if (est != null) {
        lat = est.$1;
        lon = est.$2;
        estimatedGeo = true;
      }
    }
    final rawCustom = _jStr(json['customName']) ?? _jStr(json['custom_name']);
    final customName = rawCustom == null ? null : _cleanName(rawCustom);
    final rawGroup = _jStr(json['group']);
    final group = rawGroup == null ? null : _cleanName(rawGroup);
    return RadioStation(
      uuid: uuid,
      name: name,
      streamUrl: streamUrl,
      homepage: _safeUrlOrEmpty(_jStr(json['homepage'])),
      favicon: _safeUrlOrEmpty(_jStr(json['favicon'])),
      tags: tags,
      country: cleanMetaField(_jStr(json['country']), maxPlaceLabelLength),
      countryCode: cc,
      state: cleanMetaField(_jStr(json['state']), maxPlaceLabelLength),
      language: cleanMetaField(_jStr(json['language']), maxPlaceLabelLength),
      codec: cleanMetaField(_jStr(json['codec']), maxCodecLength),
      bitrate: _jInt(json['bitrate']),
      votes: _jInt(json['votes']),
      clickCount:
          _jInt(json['clickCount'] ?? json['click_count']),
      lat: lat,
      lon: lon,
      estimatedGeo: estimatedGeo,
      categoryMask: _jIntOrNull(json['categoryMask']),
      customName: (customName != null && customName.isNotEmpty)
          ? customName
          : null,
      group: (group != null && group.isNotEmpty) ? group : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'uuid': uuid,
    'name': name,
    'streamUrl': streamUrl,
    if (homepage.isNotEmpty) 'homepage': homepage,
    if (favicon.isNotEmpty) 'favicon': favicon,
    if (tags.isNotEmpty) 'tags': tags,
    if (country.isNotEmpty) 'country': country,
    if (countryCode.isNotEmpty) 'countryCode': countryCode,
    if (state.isNotEmpty) 'state': state,
    if (language.isNotEmpty) 'language': language,
    if (codec.isNotEmpty) 'codec': codec,
    if (bitrate > 0) 'bitrate': bitrate,
    if (votes > 0) 'votes': votes,
    if (clickCount > 0) 'clickCount': clickCount,
    if (lat != null) 'lat': lat,
    if (lon != null) 'lon': lon,
    if (estimatedGeo) 'estimatedGeo': true,
    'categoryMask': categoryMask,
    if (customName != null && customName!.trim().isNotEmpty)
      'customName': customName!.trim(),
    if (group != null && group!.trim().isNotEmpty) 'group': group!.trim(),
  };

  static String _cleanName(String raw) => cleanLabelText(raw);

  static String _cleanCountry(String raw) {
    final trimmed = raw.trim();
    return switch (trimmed) {
      'The United States Of America' => 'United States',
      'The United Kingdom Of Great Britain And Northern Ireland' =>
        'United Kingdom',
      'The Russian Federation' => 'Russia',
      'The Netherlands' => 'Netherlands',
      _ => trimmed,
    };
  }

  static String _buildSearchIndex({
    required String name,
    required String? customName,
    required String? group,
    required String country,
    required String countryCode,
    required String state,
    required List<String> tags,
    required String language,
  }) {
    final parts = <String>[
      name,
      if (customName != null && customName.isNotEmpty) customName,
      if (group != null && group.isNotEmpty) group,
      country,
      countryCode,
      state,
      language,
      ...tags,
    ];
    return normalizeSearchText(parts.join(' '));
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || (other is RadioStation && other.uuid == uuid);

  @override
  int get hashCode => uuid.hashCode;
}
