import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:maprisma_core_kit/files.dart';

import 'station.dart';
import 'safe_net.dart';

/// Most stations read back from the directory cache.
const int maxCachedStations = 6000;

final RegExp _mirrorName = RegExp(r'^[a-z0-9-]{1,63}\.api\.radio-browser\.info$');

final RegExp _stationUuid = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

/// Client for the community-run Radio Browser directory (`radio-browser.info`).
///
/// Features mirror discovery & failover, custom App User-Agent, atomic local disk cache,
/// remote search fallback, and fire-and-forget station click reporting.
class RadioBrowserClient {
  RadioBrowserClient({
    required this.cacheFilePath,
    this.userAgent = 'MaprismaRadio/0.9.17 (https://maprisma.com)',
    List<String>? fallbackMirrors,
    this.cacheTtl = const Duration(hours: 24),
  }) : _mirrors = List<String>.from(
         fallbackMirrors ??
             const [
               'de1.api.radio-browser.info',
               'fi1.api.radio-browser.info',
               'at1.api.radio-browser.info',
             ],
       );

  final String cacheFilePath;
  final String userAgent;
  final Duration cacheTtl;
  final List<String> _mirrors;
  String? _activeMirror;

  /// Loads cached stations from disk if available. Returns `(stations, isFresh)`.
  (List<RadioStation> stations, bool isFresh) loadCache() {
    try {
      final raw = readRegularNoFollow(cacheFilePath, maxBytes: 16 * 1024 * 1024);
      if (raw.trim().isEmpty) return (const [], false);
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return (const [], false);
      final tsMs = (decoded['fetchedAtMs'] as num?)?.toInt() ?? 0;
      final age = DateTime.now().millisecondsSinceEpoch - tsMs;
      final fresh = tsMs > 0 && age >= 0 && age < cacheTtl.inMilliseconds;
      final rawList = decoded['stations'];
      if (rawList is! List) return (const [], false);
      final out = <RadioStation>[];
      for (final item in rawList.take(maxCachedStations)) {
        if (item is Map) {
          final st = RadioStation.fromJson(Map<String, dynamic>.from(item));
          if (st != null) out.add(st);
        }
      }
      return (out, fresh);
    } on Object {
      return (const [], false);
    }
  }

  /// Atomically writes [stations] to the disk cache. [keepStamp]: keep the age of the
  /// cache (a continent refresh must not make the whole catalog look fresh).
  void saveCache(List<RadioStation> stations, {bool keepStamp = false}) {
    try {
      final parent = File(cacheFilePath).parent.path;
      makePrivateFolder(parent);
      var stamp = DateTime.now().millisecondsSinceEpoch;
      if (keepStamp) {
        try {
          final old = jsonDecode(readRegularNoFollow(cacheFilePath, maxBytes: 16 * 1024 * 1024));
          final ts = old is Map ? old['fetchedAtMs'] : null;
          stamp = ts is int ? ts : 0;
        } on Object {
          stamp = 0;
        }
      }
      final payload = jsonEncode({
        'version': 1,
        'fetchedAtMs': stamp,
        'stations': [for (final s in stations) s.toJson()],
      });
      atomicPrivateWrite(cacheFilePath, payload);
    } on Object {
      // Cache write errors must not interrupt listening.
    }
  }

  /// Discovers available Radio Browser servers (best effort) and shuffles the mirror pool.
  Future<List<String>> _orderedMirrors() async {
    final pool = <String>[?_activeMirror, ..._mirrors];
    try {
      final ips = await InternetAddress.lookup('all.api.radio-browser.info')
          .timeout(const Duration(seconds: 3));
      for (final ip in ips.take(4)) {
        try {
          final rev = await ip.reverse().timeout(const Duration(seconds: 2));
          // a PTR answer is only a name: accept plain Radio Browser server names only
          final name = rev.host.toLowerCase();
          if (_mirrorName.hasMatch(name) && !pool.contains(name)) {
            pool.add(name);
          }
        } on Object {
          // Ignore reverse DNS failure.
        }
      }
    } on Object {
      // Use fallback mirrors.
    }
    if (_activeMirror == null && pool.length > 1) {
      pool.shuffle(Random());
    }
    return pool;
  }

  Future<dynamic> _getJson(
    String pathAndQuery, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final mirrors = await _orderedMirrors();
    Object? lastError;
    for (final host in mirrors) {
      final client = publicHttpClient(userAgent: userAgent);
      try {
        if (!_mirrorName.hasMatch(host)) continue;
        final parsed = Uri.parse(pathAndQuery);
        final uri = Uri(scheme: 'https', host: host, path: parsed.path, query: parsed.hasQuery ? parsed.query : null);
        final deadline = DateTime.now().add(timeout);
        var currentUri = uri;
        HttpClientResponse? res;
        for (var hops = 0; hops < 3; hops++) {
          final remaining = deadline.difference(DateTime.now());
          if (remaining <= Duration.zero) {
            throw TimeoutException('Radio Browser request timed out');
          }
          final req = await client.getUrl(currentUri).timeout(remaining);
          req.followRedirects = false;
          req.headers.set(HttpHeaders.userAgentHeader, userAgent);
          req.headers.set(HttpHeaders.acceptHeader, 'application/json');
          final r = await req.close().timeout(remaining);
          if (r.isRedirect) {
            final loc = r.headers.value(HttpHeaders.locationHeader);
            if (loc == null) {
              res = null;
              break;
            }
            final next = currentUri.resolve(loc);
            if (next.scheme.toLowerCase() != 'https' ||
                !_mirrorName.hasMatch(next.host.toLowerCase())) {
              res = null;
              break;
            }
            try {
              await r.drain<void>().timeout(const Duration(seconds: 2));
            } on Object {
              // Connection will be closed cleanly if redirect body hangs.
            }
            currentUri = next;
            continue;
          }
          res = r;
          break;
        }
        if (res == null || res.statusCode < 200 || res.statusCode >= 300) {
          lastError = HttpException(
            'HTTP ${res?.statusCode ?? 0} from $host',
            uri: currentUri,
          );
          continue;
        }
        const maxApiBytes = 12 * 1024 * 1024;
        final builder = BytesBuilder(copy: false);
        var tooLarge = false;
        final bodyRemaining = deadline.difference(DateTime.now());
        if (bodyRemaining <= Duration.zero) {
          throw TimeoutException('Radio Browser body timed out');
        }
        // one overall deadline for the whole body (a per-chunk timeout lets a drip run longer)
        final stream = res;
        await () async {
          await for (final chunk in stream) {
            builder.add(chunk);
            if (builder.length > maxApiBytes) {
              tooLarge = true;
              break;
            }
          }
        }().timeout(bodyRemaining);
        if (tooLarge) {
          lastError = HttpException(
            'Response exceeded 12 MiB from $host',
            uri: currentUri,
          );
          continue;
        }
        final body = utf8.decode(builder.takeBytes());
        _activeMirror = host;
        return jsonDecode(body);
      } on Object catch (e) {
        lastError = e;
      } finally {
        client.close(force: true);
      }
    }
    throw lastError ?? StateError('No Radio Browser mirrors reachable');
  }

  /// Fetches the primary world catalog: top working stations with geo coordinates
  /// plus top popular global stations (including those without coordinates) for rich search.
  Future<List<RadioStation>> fetchWorldCatalog({int geoLimit = 4500}) async {
    final byUuid = <String, RadioStation>{};

    // 1. Geo-tagged working stations sorted by votes (powers the 3D Earth globe).
    final geoRaw = await _getJson(
      '/json/stations/search?has_geo_info=true&hidebroken=true&order=votes&reverse=true&limit=$geoLimit',
      timeout: const Duration(seconds: 22),
    );
    if (geoRaw is List) {
      // a mirror that ignores limit= must not flood memory: take at most what was asked for
      for (final item in geoRaw.take(geoLimit)) {
        if (item is Map) {
          final st = RadioStation.fromRadioBrowserJson(
            Map<String, dynamic>.from(item),
          );
          if (st != null) byUuid[st.uuid] = st;
        }
      }
    }

    // 2. Also pull top global stations by clickcount so hugely popular streams
    //    without geo tags remain searchable in the drawer.
    try {
      final topRaw = await _getJson(
        '/json/stations/search?hidebroken=true&order=clickcount&reverse=true&limit=1000',
        timeout: const Duration(seconds: 12),
      );
      if (topRaw is List) {
        for (final item in topRaw.take(1000)) {
          if (item is Map) {
            final st = RadioStation.fromRadioBrowserJson(
              Map<String, dynamic>.from(item),
            );
            if (st != null) byUuid.putIfAbsent(st.uuid, () => st);
          }
        }
      }
    } on Object {
      // Geo catalog alone is still completely usable.
    }

    final stations = byUuid.values.toList()
      ..sort((a, b) => b.votes.compareTo(a.votes));
    if (stations.isNotEmpty) {
      saveCache(stations);
    }
    return stations;
  }

  /// The working stations of one country (ISO code), most voted first (continent refresh).
  Future<List<RadioStation>> fetchCountryStations(String countryCode, {int limit = 100}) async {
    final cc = countryCode.trim().toUpperCase();
    if (!RegExp(r'^[A-Z]{2}$').hasMatch(cc)) return const [];
    final n = limit.clamp(1, 500);
    final raw = await _getJson(
      '/json/stations/bycountrycodeexact/$cc?hidebroken=true&order=votes&reverse=true&limit=$n',
      timeout: const Duration(seconds: 15),
    );
    final out = <RadioStation>[];
    if (raw is List) {
      for (final item in raw.take(n)) {
        if (item is Map) {
          final st = RadioStation.fromRadioBrowserJson(Map<String, dynamic>.from(item));
          if (st != null) out.add(st);
        }
      }
    }
    return out;
  }

  /// Live remote search against Radio Browser for obscure stations not in the local cache.
  Future<List<RadioStation>> searchRemote(
    String query, {
    String? tag,
    int limit = 60,
  }) async {
    final trimmed = query.trim();
    final params = <String, String>{
      'hidebroken': 'true',
      'order': 'votes',
      'reverse': 'true',
      'limit': '$limit',
      if (trimmed.isNotEmpty) 'name': trimmed,
      if (tag != null && tag.trim().isNotEmpty) 'tag': tag.trim(),
    };
    final qs = Uri(queryParameters: params).query;
    final raw = await _getJson(
      '/json/stations/search?$qs',
      timeout: const Duration(seconds: 10),
    );
    final out = <RadioStation>[];
    final seen = <String>{};
    if (raw is List) {
      for (final item in raw.take(limit.clamp(1, 100))) {
        if (item is Map) {
          final st = RadioStation.fromRadioBrowserJson(
            Map<String, dynamic>.from(item),
          );
          if (st != null && seen.add(st.uuid)) out.add(st);
        }
      }
    }

    // Fallback tag search when name lookup returns few hits (finds genres, styles, cities).
    if (out.length < 10 &&
        trimmed.isNotEmpty &&
        (tag == null || tag.trim().isEmpty)) {
      try {
        final tagParams = <String, String>{
          'hidebroken': 'true',
          'order': 'votes',
          'reverse': 'true',
          'limit': '${max(10, limit - out.length)}',
          'tag': trimmed.toLowerCase(),
        };
        final tagRaw = await _getJson(
          '/json/stations/search?${Uri(queryParameters: tagParams).query}',
          timeout: const Duration(seconds: 8),
        );
        if (tagRaw is List) {
          for (final item in tagRaw.take(max(10, limit - out.length).clamp(1, 100))) {
            if (item is Map) {
              final st = RadioStation.fromRadioBrowserJson(
                Map<String, dynamic>.from(item),
              );
              if (st != null && seen.add(st.uuid)) out.add(st);
            }
          }
        }
      } on Object {
        // Keep primary name matches even if tag fallback fails.
      }
    }
    return out;
  }

  /// Reports a station click/play to Radio Browser (best practice; never throws).
  Future<void> reportClick(String stationUuid) async {
    // only real Radio Browser station UUIDs (never custom, starter, topic or imported ids)
    if (!_stationUuid.hasMatch(stationUuid)) return;
    try {
      final encoded = Uri.encodeComponent(stationUuid);
      await _getJson('/json/url/$encoded', timeout: const Duration(seconds: 5));
    } on Object {
      // Fire-and-forget.
    }
  }
}
