import 'dart:io';

import 'categories.dart';
import 'continents.dart';

bool _isPrivateOrLocalIp(InternetAddress addr) {
  if (addr.isLoopback || addr.isLinkLocal || addr.isMulticast) return true;
  final raw = addr.rawAddress;
  if (addr.type == InternetAddressType.IPv4 && raw.length == 4) {
    final a = raw[0], b = raw[1];
    if (a == 0 || a == 10 || a == 127) return true;
    if (a == 100 && b >= 64 && b <= 127) return true; // CGNAT
    if (a == 169 && b == 254) return true; // Link-local / metadata
    if (a == 172 && b >= 16 && b <= 31) return true; // RFC1918
    if (a == 192 && b == 168) return true; // RFC1918
    if (a >= 224) return true; // Multicast / reserved
    return false;
  }
  if (addr.type == InternetAddressType.IPv6 && raw.length == 16) {
    // Check unspecified ::
    if (raw.every((byte) => byte == 0)) return true;
    // Unique local fc00::/7
    if ((raw[0] & 0xfe) == 0xfc) return true;
    // IPv4-mapped ::ffff:a.b.c.d
    var isV4Mapped = true;
    for (var i = 0; i < 10; i++) {
      if (raw[i] != 0) {
        isV4Mapped = false;
        break;
      }
    }
    if (isV4Mapped && raw[10] == 0xff && raw[11] == 0xff) {
      final v4 = InternetAddress.fromRawAddress(
        raw.sublist(12, 16),
        type: InternetAddressType.IPv4,
      );
      return _isPrivateOrLocalIp(v4);
    }
  }
  return false;
}

bool _isBlockedHost(String hostname) {
  var host = hostname.trim().toLowerCase();
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  if (host.isEmpty ||
      host == 'localhost' ||
      host.endsWith('.localhost') ||
      host.endsWith('.local')) {
    return true;
  }
  // Strip IPv6 brackets if present
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  final parsed = InternetAddress.tryParse(host);
  if (parsed != null) {
    return _isPrivateOrLocalIp(parsed);
  }
  // Reject non-standard integer/octal/hex IPv4 literals (e.g. 2130706433, 127.1, 0x7f.0.0.1)
  // that InternetAddress.tryParse rejects but getaddrinfo still resolves to loopback.
  if (RegExp(r'^[0-9a-fx.]+$').hasMatch(host)) {
    final labels = host.split('.');
    if (labels.every((l) => RegExp(r'^(0x[0-9a-f]+|[0-9]+)$').hasMatch(l))) {
      return true;
    }
  }
  return false;
}

/// Validates that a radio stream URL uses http(s), has a non-local host, and contains
/// no leading dashes, whitespace, or control characters.
bool isSafeStreamUrl(String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty || trimmed.length > 2048 || trimmed.startsWith('-')) {
    return false;
  }
  for (var i = 0; i < trimmed.length; i++) {
    final code = trimmed.codeUnitAt(i);
    if (code <= 0x20 || code == 0x7f) return false;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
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
    customName: clearCustomName ? null : (customName ?? this.customName),
    group: clearGroup ? null : (group ?? this.group),
  );

  /// Parse a station from the Radio Browser API JSON payload.
  /// Returns null if the station has no valid HTTP(S) stream URL or empty name.
  static RadioStation? fromRadioBrowserJson(Map<String, dynamic> json) {
    final uuid = (json['stationuuid'] as String? ?? '').trim();
    final name = _cleanName(json['name'] as String? ?? '');
    if (uuid.isEmpty || name.isEmpty) return null;

    final resolved = (json['url_resolved'] as String? ?? '').trim();
    final rawUrl = (json['url'] as String? ?? '').trim();
    final streamUrl = isSafeStreamUrl(resolved)
        ? resolved
        : (isSafeStreamUrl(rawUrl) ? rawUrl : '');
    if (streamUrl.isEmpty) return null;

    final rawTags = (json['tags'] as String? ?? '')
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .take(12)
        .toList();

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

    final countryCode = (json['countrycode'] as String? ?? '')
        .trim()
        .toUpperCase();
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

    final favicon = (json['favicon'] as String? ?? '').trim();
    final homepage = (json['homepage'] as String? ?? '').trim();

    return RadioStation(
      uuid: uuid,
      name: name,
      streamUrl: streamUrl,
      homepage: isSafeStreamUrl(homepage) ? homepage : '',
      favicon: isSafeStreamUrl(favicon) ? favicon : '',
      tags: rawTags,
      country: _cleanCountry(json['country'] as String? ?? ''),
      countryCode: countryCode,
      state: (json['state'] as String? ?? '').trim(),
      language: (json['language'] as String? ?? '').trim(),
      codec: (json['codec'] as String? ?? '').trim().toUpperCase(),
      bitrate: (json['bitrate'] as num?)?.toInt() ?? 0,
      votes: (json['votes'] as num?)?.toInt() ?? 0,
      clickCount: (json['clickcount'] as num?)?.toInt() ?? 0,
      lat: finalLat,
      lon: finalLon,
      estimatedGeo: estimatedGeo,
    );
  }

  /// Parse a station from our compact cache / favorites JSON format (also accepts Earth Radio Map snake_case).
  static RadioStation? fromJson(Map<String, dynamic> json) {
    final uuid = (json['uuid'] as String? ?? json['stationuuid'] as String? ?? '')
        .trim();
    final name = (json['name'] as String? ?? '').trim();
    final streamUrl =
        (json['streamUrl'] as String? ??
                json['url_resolved'] as String? ??
                json['url'] as String? ??
                '')
            .trim();
    if (uuid.isEmpty || name.isEmpty || !isSafeStreamUrl(streamUrl)) {
      return null;
    }
    final rawTags = json['tags'];
    final tags = rawTags is List
        ? rawTags.whereType<String>().toList()
        : const <String>[];
    final cc =
        (json['countryCode'] as String? ?? json['country_code'] as String? ?? '')
            .trim()
            .toUpperCase();
    var lat = (json['lat'] as num?)?.toDouble();
    var lon = (json['lon'] as num?)?.toDouble();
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
    final customName =
        (json['customName'] as String? ?? json['custom_name'] as String?)
            ?.trim();
    final group = (json['group'] as String?)?.trim();
    return RadioStation(
      uuid: uuid,
      name: name,
      streamUrl: streamUrl,
      homepage: json['homepage'] as String? ?? '',
      favicon: json['favicon'] as String? ?? '',
      tags: tags,
      country: json['country'] as String? ?? '',
      countryCode: cc,
      state: json['state'] as String? ?? '',
      language: json['language'] as String? ?? '',
      codec: json['codec'] as String? ?? '',
      bitrate: (json['bitrate'] as num?)?.toInt() ?? 0,
      votes: (json['votes'] as num?)?.toInt() ?? 0,
      clickCount:
          ((json['clickCount'] ?? json['click_count']) as num?)?.toInt() ?? 0,
      lat: lat,
      lon: lon,
      estimatedGeo: estimatedGeo,
      categoryMask: (json['categoryMask'] as num?)?.toInt(),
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

  static String _cleanName(String raw) =>
      raw.replaceAll(RegExp(r'\s+'), ' ').trim();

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
