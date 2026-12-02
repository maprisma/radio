import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:maprisma_core_kit/files.dart';

import 'continents.dart';
import 'iana_zone.dart';
import 'programme.dart';
import 'programme_registry.dart';
import 'safe_net.dart';
import 'schedule.dart';
import 'station.dart';
import 'topic_search.dart' show isSafeHttpsUrl;

/// Per-response byte cap for guide files (NOTES §5.7).
const int maxProgrammeResponseBytes = 1024 * 1024;

/// Neutral user agent for guide requests (SPEC §9).
const String programmeUserAgent = 'MaprismaRadio/0.9 (programme guide)';

/// Cache file caps (SPEC §6).
const int maxProgrammeCacheBytes = 4 * 1024 * 1024;
const int maxProgrammeCacheStations = 64;

/// Cache lifetimes (SPEC §6).
const int programmeTtlTodaySeconds = 30 * 60;
const int programmeTtlOtherDaySeconds = 6 * 3600;
const int programmeTtlNegativeSeconds = 6 * 3600;
const int programmeTtlProbeNegativeSeconds = 7 * 86400;

/// Concurrent requests per host (SPEC §9).
const int maxProgrammeRequestsPerHost = 4;

/// Most guide files fetched for one Ask (SPEC §9).
const int maxProgrammeFetchesPerAsk = 60;

/// Most days the dialog offers (SPEC §6).
const int maxProgrammeDialogDays = 7;

class ProgrammeHttpResponse {
  const ProgrammeHttpResponse(this.statusCode, this.body);
  final int statusCode;
  final String body;
}

class ProgrammeFetchException implements Exception {
  const ProgrammeFetchException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// True for an https URL on one of [allowedHosts] (exact host, default port, no user info,
/// public host rules of [isSafeHttpsUrl]).
bool programmeUrlAllowed(Uri uri, Set<String> allowedHosts) =>
    uri.scheme == 'https' &&
    uri.userInfo.isEmpty &&
    (!uri.hasPort || uri.port == 443) &&
    allowedHosts.contains(uri.host.toLowerCase()) &&
    isSafeHttpsUrl(uri.toString());

/// HTTPS client for guide files (injectable for tests).
abstract class ProgrammeHttpClient {
  /// GETs [uri]. Every hop must stay on an allowed host; redirects only to the same host.
  Future<ProgrammeHttpResponse> get(Uri uri, {required Set<String> allowedHosts});
}

/// Default client: public IPs only ([publicHttpClient]), https only, allowed hosts only,
/// same-host redirects only (ARD 301 → /storage/…), 1 MiB cap, one overall deadline.
class DefaultProgrammeHttpClient implements ProgrammeHttpClient {
  const DefaultProgrammeHttpClient({
    this.timeout = const Duration(seconds: 10),
    this.maxBytes = maxProgrammeResponseBytes,
  });

  final Duration timeout;
  final int maxBytes;

  @override
  Future<ProgrammeHttpResponse> get(Uri uri, {required Set<String> allowedHosts}) async {
    if (!programmeUrlAllowed(uri, allowedHosts)) {
      throw const ProgrammeFetchException('blocked URL');
    }
    final client = publicHttpClient(userAgent: programmeUserAgent);
    try {
      final deadline = DateTime.now().add(timeout);
      var current = uri;
      for (var hop = 0; hop < 4; hop++) {
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) throw const ProgrammeFetchException('timed out');
        final req = await client.getUrl(current).timeout(remaining);
        req.followRedirects = false;
        req.headers.set(HttpHeaders.userAgentHeader, programmeUserAgent);
        req.headers.set(HttpHeaders.acceptHeader, 'application/xml, application/json;q=0.9, */*;q=0.1');
        final res = await req.close().timeout(remaining);
        if (res.isRedirect) {
          final loc = res.headers.value(HttpHeaders.locationHeader);
          try {
            await res.drain<void>().timeout(const Duration(seconds: 2));
          } on Object {
            // closed below
          }
          if (loc == null) throw const ProgrammeFetchException('redirect without target');
          final next = current.resolve(loc);
          if (next.host.toLowerCase() != current.host.toLowerCase() || !programmeUrlAllowed(next, allowedHosts)) {
            throw const ProgrammeFetchException('redirect to another host refused');
          }
          current = next;
          continue;
        }
        final builder = BytesBuilder(copy: false);
        final bodyLeft = deadline.difference(DateTime.now());
        if (bodyLeft <= Duration.zero) throw const ProgrammeFetchException('timed out');
        await () async {
          await for (final chunk in res) {
            builder.add(chunk);
            if (builder.length > maxBytes) throw const ProgrammeFetchException('response too large');
          }
        }().timeout(bodyLeft);
        return ProgrammeHttpResponse(res.statusCode, utf8.decode(builder.takeBytes(), allowMalformed: true));
      }
      throw const ProgrammeFetchException('too many redirects');
    } on TimeoutException {
      throw const ProgrammeFetchException('timed out');
    } on ProgrammeFetchException {
      rethrow;
    } on BlockedHostException {
      throw const ProgrammeFetchException('blocked host');
    } on Object catch (e) {
      throw ProgrammeFetchException('network error: ${e.runtimeType}');
    } finally {
      client.close(force: true);
    }
  }
}

/// A client that never connects (headless tests, offline mode).
class OfflineProgrammeHttpClient implements ProgrammeHttpClient {
  const OfflineProgrammeHttpClient();

  @override
  Future<ProgrammeHttpResponse> get(Uri uri, {required Set<String> allowedHosts}) async =>
      throw const ProgrammeFetchException('offline');
}

// ---------------------------------------------------------------- sources

const Map<String, String> _ardBroadcasters = {
  'dewdr': 'WDR', 'deswr': 'SWR', 'debr': 'BR', 'dehr': 'hr', 'demdr': 'MDR', //
  'derbb': 'rbb', 'desr': 'SR', 'derb': 'Radio Bremen',
};

final RegExp _safeParam = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

/// Where a station's guide comes from: a registry entry, or the AzuraCast probe on the
/// station's own https stream host.
class ProgrammeSource {
  const ProgrammeSource._({
    required this.key,
    required this.provider,
    this.station,
    this.probeHost,
    this.probeShortcode,
  });

  factory ProgrammeSource.registry(RegistryStation station, ProgrammeProviderInfo provider) =>
      ProgrammeSource._(key: station.key, provider: provider, station: station);

  factory ProgrammeSource.azuraProbe(ProgrammeProviderInfo provider, String host, String shortcode) =>
      ProgrammeSource._(
        key: 'azuracast:$host/$shortcode',
        provider: provider,
        probeHost: host,
        probeShortcode: shortcode,
      );

  /// Cache key (registry key or `azuracast:<host>/<shortcode>`).
  final String key;
  final ProgrammeProviderInfo provider;
  final RegistryStation? station;
  final String? probeHost;
  final String? probeShortcode;

  /// Registry-less probe (7-day negative cache).
  bool get isProbe => station == null;

  /// Files are per calendar day (false for AzuraCast's single schedule).
  bool get dated => provider.type != 'azuracast';

  /// The provider id stamped on programmes and scheduled programme starts: the base id
  /// (`dlr_spi`), the same with the bundled registry and an installed list.
  String get providerId => provider.baseId;

  /// The zone the files are dated in: the provider's `file_timezone`, or for `station`
  /// the station's own `timezone` (tz database; UTC when unknown).
  LocalZone get fileZone {
    final tz = station?.params['timezone'];
    if (provider.fileTimezone == 'station' && tz != null) return programmeZoneByName(tz);
    return provider.fileZone;
  }

  /// For the source line: "ARD (WDR)", "BBC", "AzuraCast (radio.example)".
  String get label {
    if (provider.baseId == 'ard_spi') {
      final host = Uri.tryParse(station?.params['pi_url'] ?? '')?.host ?? '';
      final b = _ardBroadcasters[host.split('.').first];
      if (b != null) return '${provider.label} ($b)';
    }
    if (provider.type == 'npr_composer' && station != null) {
      return '${station!.displayName} via NPR Composer';
    }
    if (provider.type == 'azuracast') {
      final host = probeHost ?? station?.params['host'] ?? '';
      return host.isEmpty ? provider.label : '${provider.label} ($host)';
    }
    return provider.label;
  }

  Set<String> get allowedHosts {
    if (provider.type == 'azuracast') {
      final h = (probeHost ?? station?.params['host'] ?? '').toLowerCase();
      return h.isEmpty ? const {} : {h};
    }
    return provider.hosts.toSet();
  }

  /// The file URL for a file-zone calendar day (ignored for AzuraCast), or null when the
  /// registry entry is incomplete or would leave the allowed hosts.
  Uri? urlFor(DateTime fileDay) {
    String two(int v) => v.toString().padLeft(2, '0');
    final ymd = '${fileDay.year.toString().padLeft(4, '0')}${two(fileDay.month)}${two(fileDay.day)}';
    final iso = '${fileDay.year.toString().padLeft(4, '0')}-${two(fileDay.month)}-${two(fileDay.day)}';
    String? url;
    final params = station?.params ?? const <String, String>{};
    switch (provider.type) {
      case 'spi':
        url = params['pi_url']?.replaceAll('{date}', ymd).replaceAll('{date_iso}', iso);
      case 'bbc_rms':
        final service = params['service'];
        if (service == null || !_safeParam.hasMatch(service)) return null;
        url = provider.urlTemplate.replaceAll('{service}', service).replaceAll('{date_iso}', iso).replaceAll('{date}', ymd);
      case 'orf_audioapi':
        final channel = params['channel'];
        if (channel == null || !_safeParam.hasMatch(channel)) return null;
        url = provider.urlTemplate.replaceAll('{channel}', channel).replaceAll('{date}', ymd).replaceAll('{date_iso}', iso);
      case 'abc_au':
        final network = params['network'], serviceId = params['service_id'];
        if (network == null || !_safeParam.hasMatch(network) || serviceId == null || !_safeParam.hasMatch(serviceId)) {
          return null;
        }
        // the station's local day as UTC instants (YYYY-MM-DDTHH:MM:SS, no zone)
        final z = fileZone;
        String utc(int e) => DateTime.fromMillisecondsSinceEpoch(e * 1000, isUtc: true).toIso8601String().substring(0, 19);
        final from = localDayStart(fileDay, z);
        final to = localDayStart(DateTime.utc(fileDay.year, fileDay.month, fileDay.day + 1), z);
        url = provider.urlTemplate
            .replaceAll('{network}', network)
            .replaceAll('{from_utc}', utc(from))
            .replaceAll('{to_utc}', utc(to))
            .replaceAll('{offset}', '0');
      case 'npr_composer':
        final ucs = params['ucs'];
        if (ucs == null || !_safeParam.hasMatch(ucs)) return null;
        url = provider.urlTemplate.replaceAll('{ucs}', ucs).replaceAll('{date_iso}', iso).replaceAll('{date}', ymd);
      case 'azuracast':
        if (station != null) {
          url = params['url'];
        } else {
          final sc = probeShortcode ?? '';
          if (!_safeParam.hasMatch(sc)) return null;
          url = provider.urlTemplate.replaceAll('{host}', probeHost ?? '').replaceAll('{shortcode}', sc);
        }
    }
    if (url == null || url.contains('{') || url.contains('}')) return null;
    final uri = Uri.tryParse(url);
    if (uri == null || !programmeUrlAllowed(uri, allowedHosts)) return null;
    return uri;
  }
}

// ---------------------------------------------------------------- cache

class _CachedFile {
  _CachedFile(this.fetchedAt, this.ttl, this.ok, this.items);

  final int fetchedAt;
  final int ttl;
  final bool ok;
  final List<ProgrammeItem> items;
}

/// `programme_cache.json` in the cache dir: private (0600), atomic, ≤ 4 MiB, ≤ 64 stations
/// (least recently used dropped first). Only parsed, sanitized items are stored.
class ProgrammeCache {
  ProgrammeCache(this.filePath, {int Function()? clock}) : clock = clock ?? epochNow;

  final String? filePath;
  final int Function() clock;

  Map<String, ({int used, Map<String, _CachedFile> files})>? _data;
  bool _dirty = false;

  Map<String, ({int used, Map<String, _CachedFile> files})> get _stations => _data ??= _load();

  Map<String, ({int used, Map<String, _CachedFile> files})> _load() {
    final out = <String, ({int used, Map<String, _CachedFile> files})>{};
    final path = filePath;
    if (path == null) return out;
    try {
      final raw = readRegularNoFollow(path, maxBytes: maxProgrammeCacheBytes);
      if (raw.trim().isEmpty) return out;
      final root = jsonDecode(raw);
      if (root is! Map || root['version'] != 1 || root['stations'] is! Map) return out;
      for (final s in (root['stations'] as Map).entries.take(maxProgrammeCacheStations * 2)) {
        final v = s.value;
        if (s.key is! String || v is! Map || v['files'] is! Map) continue;
        final files = <String, _CachedFile>{};
        for (final f in (v['files'] as Map).entries.take(40)) {
          final fv = f.value;
          if (f.key is! String || fv is! Map) continue;
          final at = fv['fetched_at'], ttl = fv['ttl'], items = fv['items'];
          if (at is! int || ttl is! int || ttl <= 0 || ttl > programmeTtlProbeNegativeSeconds) continue;
          files[f.key as String] = _CachedFile(
            at,
            ttl,
            fv['status'] == 'ok',
            [
              if (items is List)
                for (final it in items.take(maxProgrammesPerFile)) ?ProgrammeItem.fromJson(it),
            ],
          );
        }
        out[s.key as String] = (used: v['used'] is int ? v['used'] as int : 0, files: files);
      }
    } on Object {
      return {};
    }
    return out;
  }

  /// A fresh cached file (null when missing or expired).
  ({bool ok, List<ProgrammeItem> items})? get(String sourceKey, String fileKey) {
    final st = _stations[sourceKey];
    final f = st?.files[fileKey];
    if (st == null || f == null) return null;
    final now = clock();
    if (now < f.fetchedAt || now - f.fetchedAt >= f.ttl) return null;
    _stations[sourceKey] = (used: now, files: st.files);
    return (ok: f.ok, items: f.items);
  }

  void put(String sourceKey, String fileKey, {required bool ok, required List<ProgrammeItem> items, required int ttl}) {
    final now = clock();
    final st = _stations[sourceKey];
    final files = st?.files ?? <String, _CachedFile>{};
    files[fileKey] = _CachedFile(now, ttl, ok, [for (final it in items) it.withStation('')]);
    // drop expired files of this station
    files.removeWhere((_, f) => now - f.fetchedAt >= f.ttl || now < f.fetchedAt);
    _stations[sourceKey] = (used: now, files: files);
    _dirty = true;
  }

  /// Drops everything cached for [sourceKey] (Refresh).
  void forget(String sourceKey) {
    if (_stations.remove(sourceKey) != null) _dirty = true;
  }

  Map<String, Object?> _encodeStation(({int used, Map<String, _CachedFile> files}) s) => {
    'used': s.used,
    'files': {
      for (final f in s.files.entries)
        f.key: {
          'fetched_at': f.value.fetchedAt,
          'ttl': f.value.ttl,
          'status': f.value.ok ? 'ok' : 'none',
          'items': [for (final it in f.value.items) it.toJson()],
        },
    },
  };

  /// Writes the cache when it changed, evicting least-recently-used stations to stay
  /// within 64 stations and 4 MiB.
  void flush() {
    final path = filePath;
    if (!_dirty || path == null) return;
    _dirty = false;
    final entries = _stations.entries.toList()..sort((a, b) => b.value.used.compareTo(a.value.used));
    while (entries.length > maxProgrammeCacheStations) {
      entries.removeLast();
    }
    String encode() => jsonEncode({
      'version': 1,
      'stations': {for (final e in entries) e.key: _encodeStation(e.value)},
    });
    var payload = encode();
    while (utf8.encode(payload).length > maxProgrammeCacheBytes && entries.isNotEmpty) {
      entries.removeLast();
      payload = encode();
    }
    _data = {for (final e in entries) e.key: e.value};
    try {
      makePrivateFolder(File(path).parent.path);
      atomicPrivateWrite(path, payload);
    } on Object {
      // a cache that cannot be written is just a cache
    }
  }
}

// ---------------------------------------------------------------- service

enum ProgrammeGuideState {
  /// No source for this station (normal case).
  noGuide,

  /// Programmes found (maybe only some of the files).
  ok,

  /// Source known but nothing for the requested days.
  empty,

  /// Every file failed (network, HTTP error, refused or broken data).
  error,
}

class ProgrammeGuide {
  const ProgrammeGuide({
    required this.state,
    this.source,
    this.items = const [],
    this.error,
    this.incomplete = false,
  });

  final ProgrammeGuideState state;
  final ProgrammeSource? source;
  final List<ProgrammeItem> items;
  final String? error;

  /// Some files were skipped (fetch budget) or failed.
  final bool incomplete;
}

/// Shared budget of network fetches for one Ask (SPEC §9: at most ~60).
class ProgrammeFetchBudget {
  ProgrammeFetchBudget([this.remaining = maxProgrammeFetchesPerAsk]);
  int remaining;
  int fetched = 0;

  bool take() {
    if (remaining <= 0) return false;
    remaining--;
    fetched++;
    return true;
  }
}

class _HostGate {
  int active = 0;
  final List<Completer<void>> waiting = [];
}

/// The calendar day (`DateTime.utc(y, m, d)`) of [epoch] in [zone].
DateTime localDayOf(int epoch, LocalZone zone) {
  final w = localWall(epoch, zone);
  return DateTime.utc(w.year, w.month, w.day);
}

/// Local midnight of [day] in [zone] as epoch seconds.
int localDayStart(DateTime day, LocalZone zone) => localWallToEpoch(day.year, day.month, day.day, 0, 0, zone);

/// Programme guides: source resolution, bounded fetches, cache, day filtering.
class ProgrammeService {
  ProgrammeService({
    ProgrammeRegistry? registry,
    required this.cache,
    ProgrammeHttpClient? http,
    this.zone = const SystemLocalZone(),
    int Function()? clock,
    this.language = 'en',
  }) : registry = registry ?? ProgrammeRegistry.builtIn,
       http = http ?? const DefaultProgrammeHttpClient(),
       clock = clock ?? epochNow;

  /// The bundled registry, or the effective one after guide updates (SPEC §10.1).
  ProgrammeRegistry registry;

  /// Continents switched off in Settings: no guides at all there (not even AzuraCast).
  Set<String> disabledContinents = const {};
  final ProgrammeCache cache;
  final ProgrammeHttpClient http;
  final LocalZone zone;
  final int Function() clock;
  String language;

  final Map<String, _HostGate> _gates = {};
  final Map<String, Future<ProgrammeFile>> _inFlight = {};

  /// The station's source: registry match, else the AzuraCast probe on its own https
  /// stream host (`/listen/<shortcode>/…`), else null (no guide).
  ProgrammeSource? sourceFor(RadioStation st) {
    if (disabledContinents.isNotEmpty &&
        disabledContinents.contains(continentForStation(st.countryCode, st.lat, st.lon))) {
      return null;
    }
    final hit = registry.match(st);
    if (hit != null) {
      final p = registry.providers[hit.providerId];
      if (p != null) return ProgrammeSource.registry(hit, p);
    }
    final az = registry.providers['azuracast'];
    final re = az?.probePathRegex;
    if (az == null || re == null) return null;
    final uri = Uri.tryParse(st.streamUrl.trim());
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty || (uri.hasPort && uri.port != 443)) return null;
    final m = re.firstMatch(uri.path);
    if (m == null || m.groupCount < 1) return null;
    final host = uri.host.toLowerCase();
    if (!isSafeHttpsUrl('https://$host/')) return null;
    return ProgrammeSource.azuraProbe(az, host, m.group(1)!);
  }

  /// Local days the dialog offers for [source]: today … today + min(days_ahead, 6).
  List<DateTime> guideDays(ProgrammeSource source) {
    final today = localDayOf(clock(), zone);
    final n = source.provider.daysAhead.clamp(0, maxProgrammeDialogDays - 1);
    return [for (var i = 0; i <= n; i++) DateTime.utc(today.year, today.month, today.day + i)];
  }

  /// The guide of [st] for the local days [from]..[to] (inclusive). [refresh] bypasses the
  /// cache. [budget] limits network fetches (AI search).
  Future<ProgrammeGuide> load(
    RadioStation st, {
    required DateTime from,
    DateTime? to,
    bool refresh = false,
    ProgrammeFetchBudget? budget,
    ProgrammeSource? source,
  }) async {
    final src = source ?? sourceFor(st);
    if (src == null) return const ProgrammeGuide(state: ProgrammeGuideState.noGuide);
    final last = to ?? from;
    final startEpoch = localDayStart(from, zone);
    final endEpoch = localDayStart(DateTime.utc(last.year, last.month, last.day + 1), zone);
    if (refresh) cache.forget(src.key);

    final files = <(String, Uri, bool)>[]; // file key, url, is-today
    if (src.dated) {
      final fz = src.fileZone;
      final todayFile = localDayOf(clock(), fz);
      final first = localDayOf(startEpoch, fz).subtract(const Duration(days: 1));
      final lastFile = localDayOf(endEpoch - 1, fz);
      final minDay = todayFile.subtract(Duration(days: src.provider.daysBack.clamp(1, 30)));
      final maxDay = todayFile.add(Duration(days: src.provider.daysAhead));
      for (var d = first; !d.isAfter(lastFile); d = d.add(const Duration(days: 1))) {
        if (d.isBefore(minDay) || d.isAfter(maxDay)) continue;
        final url = src.urlFor(d);
        if (url == null) continue;
        files.add((_dayKey(d), url, d == todayFile));
        if (files.length > 20) break;
      }
    } else {
      final url = src.urlFor(DateTime.utc(1970));
      if (url != null) files.add(('current', url, true));
    }
    if (files.isEmpty) return ProgrammeGuide(state: ProgrammeGuideState.empty, source: src);

    var errors = 0;
    var skipped = 0;
    String? lastError;
    final all = <ProgrammeItem>[];
    await Future.wait([
      for (final f in files)
        () async {
          final cached = cache.get(src.key, f.$1);
          if (cached != null) {
            all.addAll(cached.items);
            return;
          }
          if (budget != null && !budget.take()) {
            skipped++;
            return;
          }
          final result = await _fetch(src, f.$2);
          switch (result.status) {
            case ProgrammeFileStatus.ok:
              all.addAll(result.items);
              cache.put(src.key, f.$1,
                  ok: true, items: result.items, ttl: f.$3 ? programmeTtlTodaySeconds : programmeTtlOtherDaySeconds);
            case ProgrammeFileStatus.none:
              cache.put(src.key, f.$1,
                  ok: false,
                  items: const [],
                  ttl: src.isProbe ? programmeTtlProbeNegativeSeconds : programmeTtlNegativeSeconds);
            case ProgrammeFileStatus.error:
              errors++;
              lastError = result.error;
          }
        }(),
    ]);
    cache.flush();

    // the asked range first, then the cap (one file's worth per day): a cap over all days
    // from D−1 on would drop the last days of busy stations
    final items = [
      for (final it in finalizeProgrammes(
        all.where((it) => it.endUtc > startEpoch && it.startUtc < endEpoch),
        maxItems: files.length * maxProgrammesPerFile,
      ))
        it.withStation(st.uuid),
    ];
    if (items.isEmpty && errors > 0 && errors + skipped >= files.length) {
      return ProgrammeGuide(state: ProgrammeGuideState.error, source: src, error: lastError ?? 'error');
    }
    return ProgrammeGuide(
      state: items.isEmpty ? ProgrammeGuideState.empty : ProgrammeGuideState.ok,
      source: src,
      items: items,
      incomplete: errors > 0 || skipped > 0,
      error: errors > 0 ? lastError : null,
    );
  }

  static String _dayKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<ProgrammeFile> _fetch(ProgrammeSource src, Uri url) {
    // keyed by source too: the response is parsed for that source (ABC state variants
    // share one URL while their zones agree, but keep only their own airings)
    final key = '${src.key}|$url';
    final running = _inFlight[key];
    if (running != null) return running;
    // a block body: returning the removed future from whenComplete would wait on itself
    final f = _fetchGated(src, url).whenComplete(() {
      _inFlight.remove(key);
    });
    _inFlight[key] = f;
    return f;
  }

  Future<ProgrammeFile> _fetchGated(ProgrammeSource src, Uri url) async {
    final gate = _gates.putIfAbsent(url.host, _HostGate.new);
    while (gate.active >= maxProgrammeRequestsPerHost) {
      final c = Completer<void>();
      gate.waiting.add(c);
      await c.future;
    }
    gate.active++;
    try {
      var res = await http.get(url, allowedHosts: src.allowedHosts);
      var file = parseProgrammeResponse(src, res, registry: registry, language: language, url: url);
      if (src.provider.type == 'abc_au') {
        // ABC pages with offset while offset + count < total (a few pages at most)
        var offset = 0;
        for (var page = 1; page < maxAbcPages && file.status == ProgrammeFileStatus.ok; page++) {
          final meta = _abcPageMeta(res.body);
          if (meta == null || meta.count <= 0) break;
          offset += meta.count;
          if (offset >= meta.total) break;
          final next = Uri.parse(url.toString().replaceFirstMapped(RegExp(r'([?&]offset=)\d+'), (m) => '${m[1]}$offset'));
          if (next == url || !programmeUrlAllowed(next, src.allowedHosts)) break;
          try {
            res = await http.get(next, allowedHosts: src.allowedHosts);
          } on Object {
            break; // keep the pages already read
          }
          final more = parseProgrammeResponse(src, res, registry: registry, language: language, url: url);
          if (more.status != ProgrammeFileStatus.ok) break;
          file = ProgrammeFile(ProgrammeFileStatus.ok, finalizeProgrammes([...file.items, ...more.items]));
        }
      }
      return file;
    } on ProgrammeFetchException catch (e) {
      return ProgrammeFile(ProgrammeFileStatus.error, const [], e.message);
    } on Object catch (e) {
      return ProgrammeFile(ProgrammeFileStatus.error, const [], 'error: ${e.runtimeType}');
    } finally {
      gate.active--;
      if (gate.waiting.isNotEmpty) gate.waiting.removeAt(0).complete();
    }
  }
}

/// Classifies by HTTP status first (404 bodies are HTML with a DOCTYPE or S3 XML errors),
/// then parses by provider type.
ProgrammeFile parseProgrammeResponse(
  ProgrammeSource src,
  ProgrammeHttpResponse res, {
  required ProgrammeRegistry registry,
  String language = 'en',
  Uri? url,
}) {
  final s = res.statusCode;
  if (s == 400 || s == 404 || s == 410 || s == 204) return const ProgrammeFile(ProgrammeFileStatus.none);
  if (s < 200 || s >= 300) return ProgrammeFile(ProgrammeFileStatus.error, const [], 'HTTP $s');
  switch (src.provider.type) {
    case 'spi':
      return parseSpiProgrammes(res.body, registry: registry, provider: src.providerId, language: language);
    case 'bbc_rms':
      return parseBbcRms(res.body, registry: registry, provider: src.providerId);
    case 'orf_audioapi':
      return parseOrfBroadcasts(res.body, registry: registry, provider: src.providerId);
    case 'abc_au':
      final q = url?.queryParameters ?? const {};
      final from = parseIsoInstant(q['from']), to = parseIsoInstant(q['to']);
      final sid = src.station?.params['service_id'];
      if (from == null || to == null || sid == null) return const ProgrammeFile(ProgrammeFileStatus.none);
      return parseAbcAu(res.body, registry: registry, serviceId: sid, fromUtc: from, toUtc: to, provider: src.providerId);
    case 'npr_composer':
      final date = url?.queryParameters['date'];
      final ucs = src.station?.params['ucs'];
      if (date == null || ucs == null) return const ProgrammeFile(ProgrammeFileStatus.none);
      return parseNprComposer(res.body, registry: registry, ucs: ucs, date: date, zone: src.fileZone, provider: src.providerId);
    case 'azuracast':
      final host = src.allowedHosts.isEmpty ? '' : src.allowedHosts.first;
      return parseAzuraCastSchedule(res.body, host: host, registry: registry);
  }
  return const ProgrammeFile(ProgrammeFileStatus.none);
}

/// Most ABC result pages read for one day.
const int maxAbcPages = 4;

({int total, int count})? _abcPageMeta(String body) {
  try {
    final root = jsonDecode(body);
    if (root is Map && root['total'] is int && root['count'] is int) {
      return (total: root['total'] as int, count: root['count'] as int);
    }
  } on FormatException {
    return null;
  }
  return null;
}
