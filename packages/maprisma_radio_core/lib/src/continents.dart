import 'dart:math' as math;

/// View tabs combining the animated 3D Earth Atlas with World and per-continent
/// OpenStreetMap presets.
class ContinentView {
  const ContinentView({
    required this.id,
    required this.labelKey,
    required this.shortLabel,
    required this.centerLat,
    required this.centerLon,
    required this.osmZoom,
    this.isGlobe = false,
    this.isTopics = false,
    this.isPodcasts = false,
    this.isPools = false,
    this.isAskAi = false,
    this.isLibrary = false,
    this.isMusic = false,
    required this.shortcutIndex,
  });

  final String id;
  final String labelKey;
  final String shortLabel;
  final double centerLat;
  final double centerLon;
  final double osmZoom;
  final bool isGlobe;
  final bool isTopics;
  final bool isPodcasts;
  final bool isPools;
  final bool isAskAi;
  final bool isLibrary;
  final bool isMusic;
  final int shortcutIndex;

  bool get isNonMap =>
      isTopics || isPodcasts || isPools || isAskAi || isLibrary || isMusic;
}

const List<ContinentView> radioViewTabs = [
  ContinentView(
    id: 'atlas',
    labelKey: 'Atlas 3D',
    shortLabel: '3D',
    centerLat: 30.0,
    centerLon: 10.0,
    osmZoom: 2.2,
    isGlobe: true,
    shortcutIndex: 1,
  ),
  ContinentView(
    id: 'world',
    labelKey: 'World',
    shortLabel: 'World',
    centerLat: 20.0,
    centerLon: 10.0,
    osmZoom: 2.3,
    shortcutIndex: 2,
  ),
  ContinentView(
    id: 'europe',
    labelKey: 'Europe',
    shortLabel: 'EU',
    centerLat: 51.0,
    centerLon: 11.0,
    osmZoom: 4.3,
    shortcutIndex: 3,
  ),
  ContinentView(
    id: 'north_america',
    labelKey: 'North America',
    shortLabel: 'NA',
    centerLat: 40.0,
    centerLon: -98.0,
    osmZoom: 3.6,
    shortcutIndex: 4,
  ),
  ContinentView(
    id: 'south_america',
    labelKey: 'South America',
    shortLabel: 'SA',
    centerLat: -18.0,
    centerLon: -60.0,
    osmZoom: 3.6,
    shortcutIndex: 5,
  ),
  ContinentView(
    id: 'asia',
    labelKey: 'Asia',
    shortLabel: 'AS',
    centerLat: 32.0,
    centerLon: 96.0,
    osmZoom: 3.5,
    shortcutIndex: 6,
  ),
  ContinentView(
    id: 'africa',
    labelKey: 'Africa',
    shortLabel: 'AF',
    centerLat: 2.0,
    centerLon: 20.0,
    osmZoom: 3.5,
    shortcutIndex: 7,
  ),
  // Centered around 158E so Australia, NZ, Fiji, and Pacific islands stay unified
  // across the ±180° antimeridian.
  ContinentView(
    id: 'oceania',
    labelKey: 'Oceania',
    shortLabel: 'OC',
    centerLat: -23.0,
    centerLon: 158.0,
    osmZoom: 3.9,
    shortcutIndex: 8,
  ),
  ContinentView(
    id: 'topics',
    labelKey: 'Topics',
    shortLabel: 'Topics',
    centerLat: 0.0,
    centerLon: 0.0,
    osmZoom: 2.0,
    isTopics: true,
    shortcutIndex: 9,
  ),
  ContinentView(
    id: 'podcasts',
    labelKey: 'Podcasts',
    shortLabel: 'Podcasts',
    centerLat: 0.0,
    centerLon: 0.0,
    osmZoom: 2.0,
    isPodcasts: true,
    shortcutIndex: 10,
  ),
  ContinentView(
    id: 'pools',
    labelKey: 'Pools',
    shortLabel: 'Pools',
    centerLat: 0.0,
    centerLon: 0.0,
    osmZoom: 2.0,
    isPools: true,
    shortcutIndex: 11,
  ),
  ContinentView(
    id: 'library',
    labelKey: 'Library',
    shortLabel: 'Library',
    centerLat: 0.0,
    centerLon: 0.0,
    osmZoom: 2.0,
    isLibrary: true,
    shortcutIndex: 12,
  ),
  ContinentView(
    id: 'music',
    labelKey: 'Music',
    shortLabel: 'Music',
    centerLat: 0.0,
    centerLon: 0.0,
    osmZoom: 2.0,
    isMusic: true,
    shortcutIndex: 13,
  ),
  ContinentView(
    id: 'ask_ai',
    labelKey: 'Ask AI',
    shortLabel: 'AI',
    centerLat: 0.0,
    centerLon: 0.0,
    osmZoom: 2.0,
    isAskAi: true,
    shortcutIndex: 0,
  ),
];

const Set<String> continentViewIds = {
  'europe',
  'north_america',
  'south_america',
  'asia',
  'africa',
  'oceania',
};

ContinentView viewTabFromId(String? id) {
  for (final v in radioViewTabs) {
    if (v.id == id) return v;
  }
  return radioViewTabs.first;
}

/// ISO-3166-1 alpha-2 country code -> continent id lookup table.
const Map<String, String> countryToContinent = {
  // Europe
  'AD': 'europe', 'AL': 'europe', 'AT': 'europe', 'AX': 'europe',
  'BA': 'europe', 'BE': 'europe', 'BG': 'europe', 'BY': 'europe',
  'CH': 'europe', 'CY': 'europe', 'CZ': 'europe', 'DE': 'europe',
  'DK': 'europe', 'EE': 'europe', 'ES': 'europe', 'FI': 'europe',
  'FO': 'europe', 'FR': 'europe', 'GB': 'europe', 'GG': 'europe',
  'GI': 'europe', 'GR': 'europe', 'HR': 'europe', 'HU': 'europe',
  'IE': 'europe', 'IM': 'europe', 'IS': 'europe', 'IT': 'europe',
  'JE': 'europe', 'LI': 'europe', 'LT': 'europe', 'LU': 'europe',
  'LV': 'europe', 'MC': 'europe', 'MD': 'europe', 'ME': 'europe',
  'MK': 'europe', 'MT': 'europe', 'NL': 'europe', 'NO': 'europe',
  'PL': 'europe', 'PT': 'europe', 'RO': 'europe', 'RS': 'europe',
  'RU': 'europe', 'SE': 'europe', 'SI': 'europe', 'SJ': 'europe',
  'SK': 'europe', 'SM': 'europe', 'UA': 'europe', 'VA': 'europe',
  'XK': 'europe',
  // North America
  'AG': 'north_america', 'AI': 'north_america', 'AW': 'north_america',
  'BB': 'north_america', 'BL': 'north_america', 'BM': 'north_america',
  'BQ': 'north_america', 'BS': 'north_america', 'BZ': 'north_america',
  'CA': 'north_america', 'CR': 'north_america', 'CU': 'north_america',
  'CW': 'north_america', 'DM': 'north_america', 'DO': 'north_america',
  'GD': 'north_america', 'GL': 'north_america', 'GP': 'north_america',
  'GT': 'north_america', 'HN': 'north_america', 'HT': 'north_america',
  'JM': 'north_america', 'KN': 'north_america', 'KY': 'north_america',
  'LC': 'north_america', 'MF': 'north_america', 'MQ': 'north_america',
  'MS': 'north_america', 'MX': 'north_america', 'NI': 'north_america',
  'PA': 'north_america', 'PM': 'north_america', 'PR': 'north_america',
  'SV': 'north_america', 'SX': 'north_america', 'TC': 'north_america',
  'TT': 'north_america', 'US': 'north_america', 'VC': 'north_america',
  'VG': 'north_america', 'VI': 'north_america',
  // South America
  'AR': 'south_america', 'BO': 'south_america', 'BR': 'south_america',
  'CL': 'south_america', 'CO': 'south_america', 'EC': 'south_america',
  'FK': 'south_america', 'GF': 'south_america', 'GY': 'south_america',
  'PE': 'south_america', 'PY': 'south_america', 'SR': 'south_america',
  'UY': 'south_america', 'VE': 'south_america',
  // Asia
  'AE': 'asia', 'AF': 'asia', 'AM': 'asia', 'AZ': 'asia', 'BD': 'asia',
  'BH': 'asia', 'BN': 'asia', 'BT': 'asia', 'CC': 'asia', 'CN': 'asia',
  'CX': 'asia', 'GE': 'asia', 'HK': 'asia', 'ID': 'asia', 'IL': 'asia',
  'IN': 'asia', 'IO': 'asia', 'IQ': 'asia', 'IR': 'asia', 'JO': 'asia',
  'JP': 'asia', 'KG': 'asia', 'KH': 'asia', 'KP': 'asia', 'KR': 'asia',
  'KW': 'asia', 'KZ': 'asia', 'LA': 'asia', 'LB': 'asia', 'LK': 'asia',
  'MM': 'asia', 'MN': 'asia', 'MO': 'asia', 'MV': 'asia', 'MY': 'asia',
  'NP': 'asia', 'OM': 'asia', 'PH': 'asia', 'PK': 'asia', 'PS': 'asia',
  'QA': 'asia', 'SA': 'asia', 'SG': 'asia', 'SY': 'asia', 'TH': 'asia',
  'TJ': 'asia', 'TL': 'asia', 'TM': 'asia', 'TR': 'asia', 'TW': 'asia',
  'UZ': 'asia', 'VN': 'asia', 'YE': 'asia',
  // Africa
  'AO': 'africa', 'BF': 'africa', 'BI': 'africa', 'BJ': 'africa',
  'BW': 'africa', 'CD': 'africa', 'CF': 'africa', 'CG': 'africa',
  'CI': 'africa', 'CM': 'africa', 'CV': 'africa', 'DJ': 'africa',
  'DZ': 'africa', 'EG': 'africa', 'EH': 'africa', 'ER': 'africa',
  'ET': 'africa', 'GA': 'africa', 'GH': 'africa', 'GM': 'africa',
  'GN': 'africa', 'GQ': 'africa', 'GW': 'africa', 'KE': 'africa',
  'KM': 'africa', 'LR': 'africa', 'LS': 'africa', 'LY': 'africa',
  'MA': 'africa', 'MG': 'africa', 'ML': 'africa', 'MR': 'africa',
  'MU': 'africa', 'MW': 'africa', 'MZ': 'africa', 'NA': 'africa',
  'NE': 'africa', 'NG': 'africa', 'RE': 'africa', 'RW': 'africa',
  'SC': 'africa', 'SD': 'africa', 'SH': 'africa', 'SL': 'africa',
  'SN': 'africa', 'SO': 'africa', 'SS': 'africa', 'ST': 'africa',
  'SZ': 'africa', 'TD': 'africa', 'TG': 'africa', 'TN': 'africa',
  'TZ': 'africa', 'UG': 'africa', 'YT': 'africa', 'ZA': 'africa',
  'ZM': 'africa', 'ZW': 'africa',
  // Oceania
  'AS': 'oceania', 'AU': 'oceania', 'CK': 'oceania', 'FJ': 'oceania',
  'FM': 'oceania', 'GU': 'oceania', 'KI': 'oceania', 'MH': 'oceania',
  'MP': 'oceania', 'NC': 'oceania', 'NF': 'oceania', 'NR': 'oceania',
  'NU': 'oceania', 'NZ': 'oceania', 'PF': 'oceania', 'PG': 'oceania',
  'PN': 'oceania', 'PW': 'oceania', 'SB': 'oceania', 'TK': 'oceania',
  'TO': 'oceania', 'TV': 'oceania', 'UM': 'oceania', 'VU': 'oceania',
  'WF': 'oceania', 'WS': 'oceania',
};

/// Representative country centroids `(lat, lon)` for stations lacking GPS coordinates.
const Map<String, (double lat, double lon)> countryCentroids = {
  'US': (39.8, -98.6),
  'CA': (56.1, -106.3),
  'MX': (23.6, -102.5),
  'CU': (21.5, -77.8),
  'CR': (9.7, -83.8),
  'PA': (8.5, -80.8),
  'JM': (18.1, -77.3),
  'DO': (18.7, -70.2),
  'PR': (18.2, -66.6),
  'GT': (15.8, -90.2),
  'HN': (15.2, -86.2),
  'SV': (13.8, -88.9),
  'NI': (12.9, -85.2),
  'TT': (10.7, -61.2),
  'BS': (25.0, -77.4),
  'BB': (13.2, -59.5),
  'BR': (-14.2, -51.9),
  'AR': (-38.4, -63.6),
  'CL': (-35.7, -71.5),
  'CO': (4.6, -74.3),
  'PE': (-9.2, -75.0),
  'VE': (6.4, -66.6),
  'EC': (-1.8, -78.2),
  'UY': (-32.5, -55.8),
  'PY': (-23.4, -58.4),
  'BO': (-16.3, -63.6),
  'GY': (4.9, -58.9),
  'SR': (3.9, -56.0),
  'DE': (51.2, 10.4),
  'FR': (46.2, 2.2),
  'GB': (54.0, -2.0),
  'IT': (42.5, 12.6),
  'ES': (40.5, -3.7),
  'PT': (39.4, -8.2),
  'NL': (52.1, 5.3),
  'BE': (50.5, 4.5),
  'CH': (46.8, 8.2),
  'AT': (47.5, 14.5),
  'PL': (51.9, 19.1),
  'CZ': (49.8, 15.5),
  'SK': (48.7, 19.7),
  'HU': (47.2, 19.5),
  'RO': (45.9, 25.0),
  'BG': (42.7, 25.5),
  'GR': (39.1, 21.8),
  'SE': (60.1, 18.6),
  'NO': (60.5, 8.5),
  'FI': (61.9, 25.7),
  'DK': (56.3, 9.5),
  'IE': (53.4, -8.2),
  'IS': (64.9, -19.0),
  'UA': (48.4, 31.2),
  'RU': (58.0, 56.0),
  'BY': (53.7, 27.9),
  'LT': (55.2, 23.9),
  'LV': (56.9, 24.6),
  'EE': (58.6, 25.0),
  'HR': (45.1, 15.2),
  'RS': (44.0, 21.0),
  'SI': (46.2, 15.0),
  'BA': (43.9, 17.7),
  'AL': (41.2, 20.2),
  'MK': (41.6, 21.7),
  'ME': (42.7, 19.4),
  'LU': (49.8, 6.1),
  'MT': (35.9, 14.4),
  'CY': (35.1, 33.4),
  'MD': (47.4, 28.4),
  'TR': (39.0, 35.2),
  'JP': (36.2, 138.3),
  'KR': (35.9, 127.8),
  'CN': (35.9, 104.2),
  'TW': (23.7, 121.0),
  'HK': (22.3, 114.2),
  'IN': (20.6, 79.0),
  'ID': (-0.8, 113.9),
  'TH': (15.9, 100.9),
  'VN': (14.1, 108.3),
  'PH': (12.9, 121.8),
  'MY': (4.2, 101.9),
  'SG': (1.35, 103.8),
  'PK': (30.4, 69.3),
  'BD': (23.7, 90.4),
  'LK': (7.9, 80.8),
  'NP': (28.4, 84.1),
  'IR': (32.4, 53.7),
  'IQ': (33.2, 43.7),
  'SA': (23.9, 45.1),
  'AE': (23.4, 53.8),
  'IL': (31.0, 34.8),
  'JO': (30.6, 36.2),
  'LB': (33.9, 35.9),
  'KZ': (48.0, 66.9),
  'UZ': (41.4, 64.6),
  'GE': (42.3, 43.4),
  'AM': (40.1, 45.0),
  'AZ': (40.1, 47.6),
  'MN': (46.9, 103.8),
  'MM': (21.9, 95.9),
  'KH': (12.6, 104.9),
  'QA': (25.4, 51.2),
  'KW': (29.3, 47.5),
  'OM': (21.5, 55.9),
  'BH': (26.0, 50.6),
  'ZA': (-30.6, 22.9),
  'EG': (26.8, 30.8),
  'NG': (9.1, 8.7),
  'KE': (-0.0, 37.9),
  'MA': (31.8, -7.1),
  'DZ': (28.0, 1.7),
  'TN': (33.9, 9.5),
  'GH': (7.9, -1.0),
  'ET': (9.1, 40.5),
  'TZ': (-6.4, 34.9),
  'UG': (1.4, 32.3),
  'SN': (14.5, -14.5),
  'CI': (7.5, -5.5),
  'CM': (7.4, 12.4),
  'AO': (-11.2, 17.9),
  'MZ': (-18.7, 35.5),
  'ZW': (-19.0, 29.2),
  'ZM': (-13.1, 27.8),
  'NA': (-22.9, 18.5),
  'BW': (-22.3, 24.7),
  'MG': (-18.8, 46.9),
  'MU': (-20.3, 57.6),
  'RW': (-1.9, 29.9),
  'SD': (12.9, 30.2),
  'LY': (26.3, 17.2),
  'CD': (-4.0, 21.8),
  'ML': (17.6, -4.0),
  'BF': (12.2, -1.6),
  'AU': (-25.3, 133.8),
  'NZ': (-40.9, 174.9),
  'FJ': (-17.7, 178.1),
  'PG': (-6.3, 143.9),
  'NC': (-20.9, 165.6),
  'PF': (-17.7, -149.4),
  'WS': (-13.8, -172.1),
  'TO': (-21.2, -175.2),
  'VU': (-15.4, 166.9),
  'SB': (-9.6, 160.2),
  'GU': (13.4, 144.8),
  'KI': (1.4, 173.0),
};

/// Resolves the continent id for a station from ISO country code first, then coordinates.
String continentForStation(String countryCode, double? lat, double? lon) {
  final cc = countryCode.trim().toUpperCase();
  final mapped = countryToContinent[cc];
  if (mapped != null) {
    // Split transcontinental Russia around the Ural Mountains (~60°E).
    if (cc == 'RU' && lon != null && lon > 60.0) return 'asia';
    return mapped;
  }
  if (lat == null || lon == null) return 'world';
  if (lon >= 110.0 && lat <= -8.0) return 'oceania';
  if (lon <= -135.0 && lat <= 25.0) return 'oceania';
  if (lon < -25.0) return lat >= 12.0 ? 'north_america' : 'south_america';
  if (lat >= 35.0 && lon >= -25.0 && lon <= 60.0) return 'europe';
  if (lat < 35.0 && lon >= -20.0 && lon <= 52.0) return 'africa';
  return 'asia';
}

/// Deterministic jittered country-centroid coordinates for stations without GPS tags.
(double lat, double lon)? estimatedCoordsForCountry(
  String countryCode,
  String seedKey,
) {
  final cc = countryCode.trim().toUpperCase();
  final center = countryCentroids[cc];
  if (center == null) return null;

  // FNV-1a 32-bit hash for deterministic angle and radius.
  var h1 = 0x811c9dc5;
  var h2 = 0x9e3779b9;
  for (var i = 0; i < seedKey.length; i++) {
    final c = seedKey.codeUnitAt(i);
    h1 = ((h1 ^ c) * 0x01000193) & 0xffffffff;
    h2 = ((h2 ^ (c + i)) * 0x01000193) & 0xffffffff;
  }
  final angle = (h1 / 0xffffffff) * 2.0 * math.pi;
  final radius = 0.25 + (h2 / 0xffffffff) * 1.45;
  final lat = (center.$1 + math.sin(angle) * radius * 0.7).clamp(-80.0, 80.0);
  var lon = center.$2 + math.cos(angle) * radius;
  if (lon > 180.0) {
    lon -= 360.0;
  } else if (lon < -180.0) {
    lon += 360.0;
  }
  return (lat, lon);
}
