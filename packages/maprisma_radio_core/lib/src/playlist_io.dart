import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

import 'favorites_store.dart' show maxFavorites;
import 'song_log_store.dart';
import 'station.dart';

const int maxPlaylistEntries = 500;

/// Read cap for imported playlist/favorites files: the favorites file's own cap, so a
/// full favorites export ([maxFavorites] stations) can be imported again.
const int maxPlaylistFileBytes = 4 * 1024 * 1024;

String _stableCustomUuid(String streamUrl) {
  // Deterministic FNV-1a 64-bit hash so re-importing the same custom URL deduplicates cleanly.
  var h = 0xcbf29ce484222325;
  for (final byte in utf8.encode(streamUrl.trim())) {
    h ^= byte;
    h = (h * 0x100000001b3) & 0x7fffffffffffffff;
  }
  return 'custom-${h.toRadixString(16).padLeft(16, '0')}';
}

/// Creates a validated custom [RadioStation] from user-supplied fields.
RadioStation? createCustomStation({
  required String name,
  required String streamUrl,
  String homepage = '',
  String country = '',
  String countryCode = '',
  String state = '',
  List<String> tags = const [],
  String? group,
}) {
  final url = streamUrl.trim();
  if (!isSafeStreamUrl(url)) return null;
  final cleanName = cleanLabelText(name);
  final cleanGroup = group == null ? null : cleanLabelText(group);
  return RadioStation(
    uuid: _stableCustomUuid(url),
    name: cleanName.isEmpty ? cleanLabelText(url) : cleanName,
    streamUrl: url,
    homepage: isSafeStreamUrl(homepage) ? homepage.trim() : '',
    country: cleanMetaField(country, maxPlaceLabelLength),
    countryCode: cleanMetaField(countryCode, maxCountryCodeLength).toUpperCase(),
    state: cleanMetaField(state, maxPlaceLabelLength),
    tags: cleanTagList(tags),
    group: (cleanGroup != null && cleanGroup.isNotEmpty) ? cleanGroup : null,
  );
}

List<RadioStation> parseM3uPlaylist(String text) {
  final out = <RadioStation>[];
  final seenUrls = <String>{};
  var pendingName = '';
  for (final rawLine in const LineSplitter().convert(text)) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXTINF:')) {
      final comma = line.indexOf(',');
      if (comma >= 0) {
        pendingName = line.substring(comma + 1).trim();
      }
      continue;
    }
    if (line.startsWith('#')) continue;
    if (isSafeStreamUrl(line) && seenUrls.add(line)) {
      final st = createCustomStation(
        name: pendingName.isNotEmpty ? pendingName : line,
        streamUrl: line,
      );
      if (st != null) {
        out.add(st);
        if (out.length >= maxPlaylistEntries) break;
      }
    }
    pendingName = '';
  }
  return out;
}

List<RadioStation> parsePlsPlaylist(String text) {
  final files = <String, String>{};
  final titles = <String, String>{};
  for (final rawLine in const LineSplitter().convert(text)) {
    final line = rawLine.trim();
    if (line.isEmpty ||
        line.startsWith('[') ||
        line.startsWith('#') ||
        line.startsWith(';')) {
      continue;
    }
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    final key = line.substring(0, eq).trim().toLowerCase();
    final val = line.substring(eq + 1).trim();
    if (key.startsWith('file')) {
      files[key.substring(4)] = val;
    } else if (key.startsWith('title')) {
      titles[key.substring(5)] = val;
    }
  }
  final keys = files.keys.toList()
    ..sort((a, b) {
      final ia = int.tryParse(a) ?? 999999;
      final ib = int.tryParse(b) ?? 999999;
      final c = ia.compareTo(ib);
      return c != 0 ? c : a.compareTo(b);
    });
  final out = <RadioStation>[];
  final seenUrls = <String>{};
  for (final k in keys) {
    final url = files[k] ?? '';
    if (!isSafeStreamUrl(url) || !seenUrls.add(url)) continue;
    final st = createCustomStation(name: titles[k] ?? url, streamUrl: url);
    if (st != null) {
      out.add(st);
      if (out.length >= maxPlaylistEntries) break;
    }
  }
  return out;
}

List<RadioStation> parseJsonFavorites(String text) {
  try {
    final decoded = jsonDecode(text);
    final list = decoded is Map ? decoded['favorites'] : decoded;
    if (list is! List) return const [];
    final out = <RadioStation>[];
    final seen = <String>{};
    for (final item in list) {
      if (item is! Map) continue;
      final RadioStation? st;
      try {
        st = RadioStation.fromJson(Map<String, dynamic>.from(item));
      } on Object {
        continue; // one bad entry never discards the others
      }
      if (st != null && seen.add(st.uuid)) {
        out.add(st);
        // a JSON favorites export holds up to maxFavorites stations: import all of them
        if (out.length >= maxFavorites) break;
      }
    }
    return out;
  } on Object {
    return const [];
  }
}

List<RadioStation> parsePlaylistText(String text, {String filename = ''}) {
  final stripped = text.trimLeft();
  final ext = p.extension(filename).toLowerCase();
  if (ext == '.json' || stripped.startsWith('[') || stripped.startsWith('{')) {
    final parsed = parseJsonFavorites(text);
    if (parsed.isNotEmpty) return parsed;
  }
  if (ext == '.pls' || stripped.toLowerCase().startsWith('[playlist]')) {
    return parsePlsPlaylist(text);
  }
  return parseM3uPlaylist(text);
}

List<RadioStation> importPlaylistFile(String filePath) {
  try {
    final raw = readRegularNoFollow(filePath, maxBytes: maxPlaylistFileBytes);
    if (raw.trim().isEmpty) return const [];
    return parsePlaylistText(raw, filename: p.basename(filePath));
  } on Object {
    return const [];
  }
}

String formatM3uPlaylist(Iterable<RadioStation> stations) {
  final buf = StringBuffer('#EXTM3U\n');
  for (final st in stations) {
    if (!isSafeStreamUrl(st.streamUrl)) continue;
    final title = st.displayName.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    buf.writeln('#EXTINF:-1,$title');
    buf.writeln(st.streamUrl);
  }
  return buf.toString();
}

void exportM3uFile(String filePath, Iterable<RadioStation> stations) {
  makePrivateFolder(File(filePath).parent.path);
  atomicPrivateWrite(filePath, formatM3uPlaylist(stations));
}

void exportJsonFavoritesFile(String filePath, Iterable<RadioStation> stations) {
  makePrivateFolder(File(filePath).parent.path);
  final payload = const JsonEncoder.withIndent('  ').convert({
    'version': 1,
    'favorites': [for (final s in stations) s.toJson()],
  });
  atomicPrivateWrite(filePath, '$payload\n');
}

String _csvCell(String raw) {
  var cleaned = raw.replaceAll(RegExp(r'[\x00-\x1f\x7f]+'), ' ').trim();
  if (cleaned.isNotEmpty &&
      const ['=', '+', '-', '@', '\t', '\r'].contains(cleaned[0])) {
    cleaned = "'$cleaned";
  }
  if (cleaned.contains(',') || cleaned.contains('"') || cleaned.contains('\n')) {
    return '"${cleaned.replaceAll('"', '""')}"';
  }
  return cleaned;
}

void exportSongsCsvFile(String filePath, Iterable<SongLogEntry> entries) {
  makePrivateFolder(File(filePath).parent.path);
  final buf = StringBuffer('Time (UTC),Song,Station\n');
  for (final e in entries) {
    final ts = e.heardAtMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(
            e.heardAtMs,
            isUtc: true,
          ).toIso8601String().replaceFirst('T', ' ').substring(0, 19)
        : '';
    buf.writeln(
      '${_csvCell(ts)},${_csvCell(e.title)},${_csvCell(e.stationName)}',
    );
  }
  atomicPrivateWrite(filePath, buf.toString());
}

/// Strictly allowlisted HTTPS search URL for looking up a heard track.
String lookupSongUrl(String provider, String query) {
  final trimmed = query.replaceAll(RegExp(r'[\x00-\x1f\x7f]+'), ' ').trim();
  if (trimmed.isEmpty) return '';
  final q = Uri.encodeComponent(trimmed);
  return switch (provider) {
    'musicbrainz' => 'https://musicbrainz.org/search?type=recording&query=$q',
    'youtube_music' => 'https://music.youtube.com/search?q=$q',
    'spotify' => 'https://open.spotify.com/search/$q',
    _ => '',
  };
}

String earthRadioMapFavoritesPath([Map<String, String>? env]) {
  return p.join(
    xdgConfigHome(env ?? Platform.environment),
    'omarchy',
    'earth-radio-map',
    'favorites.json',
  );
}

List<RadioStation> loadEarthRadioMapFavorites([String? overridePath]) {
  return importPlaylistFile(overridePath ?? earthRadioMapFavoritesPath());
}
