/// Allowlisted OpenStreetMap & Earth map skins with attribution and matching 3D globe palettes.
class MapSkin {
  const MapSkin({
    required this.id,
    required this.labelKey,
    required this.tileUrl,
    this.overlayUrl,
    required this.attribution,
    required this.maxZoom,
    required this.isDark,
    required this.borderColorArgb,
    required this.globeOceanPoleArgb,
    required this.globeOceanEqArgb,
    required this.globeLandTopArgb,
    required this.globeLandBotArgb,
    required this.globeCoastArgb,
    required this.globeBorderArgb,
    required this.globeGridArgb,
  });

  final String id;
  final String labelKey;
  final String tileUrl;
  final String? overlayUrl;
  final String attribution;
  final int maxZoom;
  final bool isDark;
  final int borderColorArgb;
  final int globeOceanPoleArgb;
  final int globeOceanEqArgb;
  final int globeLandTopArgb;
  final int globeLandBotArgb;
  final int globeCoastArgb;
  final int globeBorderArgb;
  final int globeGridArgb;
}

const List<MapSkin> radioMapSkins = [
  MapSkin(
    id: 'dark',
    labelKey: 'Dark Matter',
    tileUrl: 'https://a.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}.png',
    attribution: '© OpenStreetMap contributors · © CARTO',
    maxZoom: 18,
    isDark: true,
    borderColorArgb: 0x738FC2FA,
    globeOceanPoleArgb: 0xFF060E1A,
    globeOceanEqArgb: 0xFF0D1F36,
    globeLandTopArgb: 0xFF203044,
    globeLandBotArgb: 0xFF162231,
    globeCoastArgb: 0xFF4E78A8,
    globeBorderArgb: 0xFF6FA4DC,
    globeGridArgb: 0xFF294362,
  ),
  MapSkin(
    id: 'voyager',
    labelKey: 'Voyager',
    tileUrl:
        'https://a.basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}.png',
    attribution: '© OpenStreetMap contributors · © CARTO',
    maxZoom: 18,
    isDark: false,
    borderColorArgb: 0x7A385780,
    globeOceanPoleArgb: 0xFF8AB8DD,
    globeOceanEqArgb: 0xFFBFE0F6,
    globeLandTopArgb: 0xFFEBE7DB,
    globeLandBotArgb: 0xFFD8E3CD,
    globeCoastArgb: 0xFF5F86A3,
    globeBorderArgb: 0xFF6A7F91,
    globeGridArgb: 0xFF8FB4CF,
  ),
  MapSkin(
    id: 'osm',
    labelKey: 'Standard OSM',
    tileUrl: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
    attribution: '© OpenStreetMap contributors',
    maxZoom: 18,
    isDark: false,
    borderColorArgb: 0x8559388C,
    globeOceanPoleArgb: 0xFF84BADC,
    globeOceanEqArgb: 0xFFAAD3DF,
    globeLandTopArgb: 0xFFF2EFE9,
    globeLandBotArgb: 0xFFDCE8CB,
    globeCoastArgb: 0xFF4B83A8,
    globeBorderArgb: 0xFF7C5B9E,
    globeGridArgb: 0xFF7AA9C4,
  ),
  MapSkin(
    id: 'light',
    labelKey: 'Positron Light',
    tileUrl: 'https://a.basemaps.cartocdn.com/light_all/{z}/{x}/{y}.png',
    attribution: '© OpenStreetMap contributors · © CARTO',
    maxZoom: 18,
    isDark: false,
    borderColorArgb: 0x6B404D61,
    globeOceanPoleArgb: 0xFFCFDCE6,
    globeOceanEqArgb: 0xFFE3EBF1,
    globeLandTopArgb: 0xFFF7F7F6,
    globeLandBotArgb: 0xFFE9ECEF,
    globeCoastArgb: 0xFF8798A8,
    globeBorderArgb: 0xFF6E7F90,
    globeGridArgb: 0xFFBAC8D4,
  ),
  MapSkin(
    id: 'satellite',
    labelKey: 'Satellite',
    tileUrl: 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
    attribution: '© Esri, Maxar, Earthstar Geographics',
    maxZoom: 17,
    isDark: true,
    borderColorArgb: 0xA6FFEB73,
    globeOceanPoleArgb: 0xFF041529,
    globeOceanEqArgb: 0xFF0A2E52,
    globeLandTopArgb: 0xFF2F5233,
    globeLandBotArgb: 0xFF4D683B,
    globeCoastArgb: 0xFF68A885,
    globeBorderArgb: 0xFFFACC15,
    globeGridArgb: 0xFF1C4A73,
  ),
  MapSkin(
    id: 'hybrid',
    labelKey: 'Hybrid',
    tileUrl: 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
    overlayUrl:
        'https://a.basemaps.cartocdn.com/dark_only_labels/{z}/{x}/{y}.png',
    attribution: '© Esri · © OpenStreetMap contributors · © CARTO',
    maxZoom: 17,
    isDark: true,
    borderColorArgb: 0xB8FFE661,
    globeOceanPoleArgb: 0xFF051326,
    globeOceanEqArgb: 0xFF0C2A4D,
    globeLandTopArgb: 0xFF294C38,
    globeLandBotArgb: 0xFF3E6242,
    globeCoastArgb: 0xFF7EC8A0,
    globeBorderArgb: 0xFFFDE047,
    globeGridArgb: 0xFF1E4970,
  ),
  MapSkin(
    id: 'terrain',
    labelKey: 'Terrain',
    tileUrl: 'https://a.tile.opentopomap.org/{z}/{x}/{y}.png',
    attribution: '© OpenTopoMap (CC-BY-SA) · © OpenStreetMap contributors',
    maxZoom: 16,
    isDark: false,
    borderColorArgb: 0x8C8C382E,
    globeOceanPoleArgb: 0xFF6B9EC2,
    globeOceanEqArgb: 0xFF9EC6DE,
    globeLandTopArgb: 0xFFC4D69C,
    globeLandBotArgb: 0xFFD8C392,
    globeCoastArgb: 0xFF587B64,
    globeBorderArgb: 0xFF8B3A2B,
    globeGridArgb: 0xFF7AA0B8,
  ),
];

final Map<String, MapSkin> mapSkinById = {
  for (final s in radioMapSkins) s.id: s,
};

MapSkin mapSkinFromId(String? skinId, {required bool preferDark}) {
  if (skinId != null) {
    final found = mapSkinById[skinId];
    if (found != null) return found;
  }
  return mapSkinById[preferDark ? 'dark' : 'voyager']!;
}

/// Safely formats an allowlisted tile URL template using strictly bounded integer coordinates.
String formatTileUrl(String template, int z, int x, int y) {
  if (z < 0 || z > 19) {
    throw RangeError.range(z, 0, 19, 'z');
  }
  final n = 1 << z;
  if (y < 0 || y >= n) {
    throw RangeError.range(y, 0, n - 1, 'y');
  }
  final wx = ((x % n) + n) % n;
  return template
      .replaceAll('{z}', '$z')
      .replaceAll('{x}', '$wx')
      .replaceAll('{y}', '$y');
}
