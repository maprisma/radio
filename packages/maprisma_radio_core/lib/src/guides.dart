import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

import 'continents.dart';
import 'programme_registry.dart';
import 'programme_service.dart';
import 'radio_browser_client.dart';
import 'schedule.dart';
import 'sshsig.dart';
import 'station.dart';

// Signed per-continent programme-guide lists and per-continent station refresh (SPEC §10).
// Data only: guide addresses and station data, never code.

/// Where the lists are published (the app's public repository, `main`, `guides/`).
const String guidesBaseUrl = 'https://raw.githubusercontent.com/maprisma/radio/main/guides/';

/// The only host contacted for guide lists.
const String guidesHost = 'raw.githubusercontent.com';

const int maxGuideIndexBytes = 64 * 1024;
const int maxGuideFileBytes = 1024 * 1024;
const int maxGuideSigBytes = 4 * 1024;

/// SSHSIG namespace and allowed-signers principal of the lists.
const String guidesNamespace = 'radio-guides';
const String guidesPrincipal = 'guides@radio';

/// The allowed-signers public key (base64 blob of the developer's `ssh-ed25519` key,
/// principal `guides@radio`, fingerprint SHA256:2r1zaEzpkQejNBRNSf4w5KL39N77YfaGpmzvGC1KiOo).
/// A value starting with `PLACEHOLDER` turns updates off ("not set up").
const String guidesPublicKey = 'AAAAC3NzaC1lZDI1NTE5AAAAILvN6j4u9Zt6KjftE5AdoX3KkEvfiaBFfXkkXiWD3Vb3';

bool get guidesKeyConfigured => !guidesPublicKey.startsWith('PLACEHOLDER');

/// Continents with guide lists, in the order of the continent chips.
const List<String> guideContinents = ['europe', 'north_america', 'south_america', 'asia', 'africa', 'oceania'];

/// Most countries asked per continent station refresh, and stations kept per continent.
const int maxRefreshCountries = 60;
const int maxContinentStations = 1500;

/// Stations asked per country (the continent cap keeps the most voted overall).
const int stationsPerCountry = 250;

/// Latest timestamp accepted from `state.json` (1 Jan 2100).
const int maxStateEpoch = 4102444800;

// ---------------------------------------------------------------------------- errors

enum GuideErrorKind { notConfigured, offline, signature, rollback, hash, invalid, cancelled }

class GuideUpdateException implements Exception {
  const GuideUpdateException(this.kind, [this.detail = '']);
  final GuideErrorKind kind;
  final String detail;

  @override
  String toString() => detail.isEmpty ? kind.name : '${kind.name}: $detail';
}

// ---------------------------------------------------------------------------- index

class GuideIndexEntry {
  const GuideIndexEntry({required this.file, required this.sha256, required this.stations, required this.providers});
  final String file;
  final String sha256;
  final int stations;
  final int providers;
}

class GuideIndex {
  const GuideIndex({required this.version, required this.generated, required this.continents});
  final int version;
  final String generated;
  final Map<String, GuideIndexEntry> continents;

  /// Strict parse of `index.json` (format 1). Throws [GuideUpdateException] (invalid).
  factory GuideIndex.parse(String text) {
    Never bad(String why) => throw GuideUpdateException(GuideErrorKind.invalid, 'index: $why');
    final Object? root;
    try {
      root = jsonDecode(text);
    } on FormatException {
      bad('not JSON');
    }
    if (root is! Map) bad('not an object');
    if (root['format'] != 1) bad('unknown format');
    final version = root['version'];
    if (version is! int || version < 1 || version > 0x7fffffff) bad('version');
    final generated = root['generated'];
    if (generated is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(generated)) bad('generated');
    final raw = root['continents'];
    if (raw is! Map || raw.length > guideContinents.length) bad('continents');
    final out = <String, GuideIndexEntry>{};
    for (final e in raw.entries) {
      final id = e.key, v = e.value;
      if (id is! String || !guideContinents.contains(id) || v is! Map) bad('continent $id');
      final file = v['file'], sha = v['sha256'], st = v['stations'], pr = v['providers'];
      if (file != '$id.json') bad('file of $id');
      if (sha is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha)) bad('sha256 of $id');
      if (st is! int || st < 0 || st > maxRegistryUpdateStations) bad('stations of $id');
      if (pr is! int || pr < 0 || pr > maxRegistryUpdateProviders) bad('providers of $id');
      out[id] = GuideIndexEntry(file: file as String, sha256: sha, stations: st, providers: pr);
    }
    return GuideIndex(version: version, generated: generated, continents: out);
  }
}

// ---------------------------------------------------------------------------- state

class GuideContinentState {
  const GuideContinentState({
    this.sha256 = '',
    this.updatedAt = 0,
    this.enabled = true,
    this.stationsUpdatedAt = 0,
    this.stations = 0,
  });

  /// Installed list (empty: none, the bundled entries apply).
  final String sha256;
  final int updatedAt;
  final bool enabled;
  final int stationsUpdatedAt;

  /// Stations kept by the last station refresh.
  final int stations;

  bool get installed => sha256.isNotEmpty;

  GuideContinentState copyWith({String? sha256, int? updatedAt, bool? enabled, int? stationsUpdatedAt, int? stations}) =>
      GuideContinentState(
        sha256: sha256 ?? this.sha256,
        updatedAt: updatedAt ?? this.updatedAt,
        enabled: enabled ?? this.enabled,
        stationsUpdatedAt: stationsUpdatedAt ?? this.stationsUpdatedAt,
        stations: stations ?? this.stations,
      );

  Map<String, Object?> toJson() => {
    'sha256': sha256,
    'updated_at': updatedAt,
    'enabled': enabled,
    'stations_updated_at': stationsUpdatedAt,
    'stations': stations,
  };

  static GuideContinentState fromJson(Object? raw) {
    if (raw is! Map) return const GuideContinentState();
    // epoch seconds up to 2100 (a huge value would break date formatting)
    int n(Object? v) => v is int && v >= 0 && v <= maxStateEpoch ? v : 0;
    final sha = raw['sha256'];
    return GuideContinentState(
      sha256: sha is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(sha) ? sha : '',
      updatedAt: n(raw['updated_at']),
      enabled: raw['enabled'] != false,
      stationsUpdatedAt: n(raw['stations_updated_at']),
      stations: n(raw['stations']),
    );
  }
}

class GuideState {
  const GuideState({this.indexVersion = 0, this.continents = const {}});

  /// Highest index version installed from (rollback protection).
  final int indexVersion;
  final Map<String, GuideContinentState> continents;

  GuideContinentState of(String id) => continents[id] ?? const GuideContinentState();

  GuideState withContinent(String id, GuideContinentState s, {int? indexVersion}) =>
      GuideState(indexVersion: indexVersion ?? this.indexVersion, continents: {...continents, id: s});

  Map<String, Object?> toJson() => {
    'index_version': indexVersion,
    'continents': {for (final e in continents.entries) e.key: e.value.toJson()},
  };

  static GuideState fromJson(Object? raw) {
    if (raw is! Map) return const GuideState();
    final v = raw['index_version'];
    final c = raw['continents'];
    return GuideState(
      indexVersion: v is int && v >= 0 ? v : 0,
      continents: {
        if (c is Map)
          for (final e in c.entries)
            if (e.key is String && guideContinents.contains(e.key)) e.key as String: GuideContinentState.fromJson(e.value),
      },
    );
  }
}

// ---------------------------------------------------------------------------- store + updater

/// Verified lists in `<config>/guides/` (folder 0700, files 0600, atomic writes) and
/// `state.json`; downloads only from [guidesHost], only on request.
class GuideStore {
  GuideStore(
    this.dir, {
    ProgrammeHttpClient Function(int maxBytes)? clientFor,
    this.publicKey = guidesPublicKey,
    this.baseUrl = guidesBaseUrl,
    int Function()? clock,
  }) : clientFor = clientFor ?? ((max) => DefaultProgrammeHttpClient(maxBytes: max, timeout: const Duration(seconds: 20))),
       clock = clock ?? epochNow;

  final String dir;
  final ProgrammeHttpClient Function(int maxBytes) clientFor;
  final String publicKey;
  final String baseUrl;
  final int Function() clock;

  String get statePath => p.join(dir, 'state.json');
  String fileOf(String continent) => p.join(dir, '$continent.json');

  bool get configured => !publicKey.startsWith('PLACEHOLDER');

  GuideState readState() {
    try {
      return GuideState.fromJson(jsonDecode(readRegularNoFollow(statePath, maxBytes: 64 * 1024)));
    } on Object {
      return const GuideState();
    }
  }

  void writeState(GuideState state) {
    makePrivateFolder(dir);
    atomicPrivateWrite(statePath, const JsonEncoder.withIndent(' ').convert(state.toJson()));
  }

  /// Switches the guides of [continent] on or off (off: no guides at all for it).
  GuideState setEnabled(String continent, bool enabled) {
    final s = readState();
    final next = s.withContinent(continent, s.of(continent).copyWith(enabled: enabled));
    writeState(next);
    return next;
  }

  /// The installed lists that still match their recorded sha256, parsed strictly.
  Map<String, ProgrammeRegistry> loadInstalled({GuideState? state}) {
    final s = state ?? readState();
    final out = <String, ProgrammeRegistry>{};
    for (final id in guideContinents) {
      final c = s.of(id);
      if (!c.installed) continue;
      try {
        final text = readRegularNoFollow(fileOf(id), maxBytes: maxGuideFileBytes);
        if (sha256.convert(utf8.encode(text)).toString() != c.sha256) continue;
        out[id] = parseContinentGuide(text, id);
      } on Object {
        continue;
      }
    }
    return out;
  }

  Uri _url(String name) => Uri.parse('$baseUrl$name');

  Future<String> _get(String name, int maxBytes) async {
    final uri = _url(name);
    final ProgrammeHttpResponse res;
    try {
      res = await clientFor(maxBytes).get(uri, allowedHosts: const {guidesHost});
    } on ProgrammeFetchException catch (e) {
      throw GuideUpdateException(GuideErrorKind.offline, e.message);
    }
    if (res.statusCode != 200) throw GuideUpdateException(GuideErrorKind.offline, 'HTTP ${res.statusCode}');
    if (utf8.encode(res.body).length > maxBytes) throw const GuideUpdateException(GuideErrorKind.invalid, 'too large');
    return res.body;
  }

  /// "Check for updates": downloads `index.json` + `.sig` only, verifies the signature and
  /// refuses an older index than the installed one.
  Future<GuideIndex> checkIndex() async {
    if (!configured) throw const GuideUpdateException(GuideErrorKind.notConfigured);
    final text = await _get('index.json', maxGuideIndexBytes);
    final sig = await _get('index.json.sig', maxGuideSigBytes);
    if (!sshSignatureOk(utf8.encode(text), utf8.encode(sig), guidesNamespace, publicKey)) {
      throw const GuideUpdateException(GuideErrorKind.signature);
    }
    final index = GuideIndex.parse(text);
    if (index.version < readState().indexVersion) {
      throw GuideUpdateException(GuideErrorKind.rollback, '${index.version} < ${readState().indexVersion}');
    }
    return index;
  }

  /// Downloads, checks (sha256 from the verified [index], strict validation) and installs
  /// the list of [continent]. A failure keeps the previous list.
  Future<ProgrammeRegistry> installContinent(String continent, GuideIndex index) async {
    final entry = index.continents[continent];
    if (entry == null) throw GuideUpdateException(GuideErrorKind.invalid, 'no list for $continent');
    final state = readState();
    if (index.version < state.indexVersion) throw const GuideUpdateException(GuideErrorKind.rollback);
    final text = await _get(entry.file, maxGuideFileBytes);
    if (sha256.convert(utf8.encode(text)).toString() != entry.sha256) {
      throw const GuideUpdateException(GuideErrorKind.hash);
    }
    final registry = parseContinentGuide(text, continent);
    makePrivateFolder(dir);
    atomicPrivateWrite(fileOf(continent), text);
    final now = clock();
    final latest = readState();
    writeState(latest.withContinent(
      continent,
      latest.of(continent).copyWith(sha256: entry.sha256, updatedAt: now),
      indexVersion: index.version > latest.indexVersion ? index.version : latest.indexVersion,
    ));
    return registry;
  }

  /// Records a station refresh of [continent].
  void recordStations(String continent, int count) {
    final s = readState();
    writeState(s.withContinent(continent, s.of(continent).copyWith(stationsUpdatedAt: clock(), stations: count)));
  }
}

/// Parses a continent file strictly ([ProgrammeRegistry.parseUpdate]) and checks its
/// `continent` field. Throws [GuideUpdateException] (invalid).
ProgrammeRegistry parseContinentGuide(String text, String continent) {
  try {
    final root = jsonDecode(text);
    if (root is! Map || root['continent'] != continent) {
      throw const GuideUpdateException(GuideErrorKind.invalid, 'wrong continent');
    }
    return ProgrammeRegistry.parseUpdate(text);
  } on GuideUpdateException {
    rethrow;
  } on Object catch (e) {
    throw GuideUpdateException(GuideErrorKind.invalid, '$e');
  }
}

/// Continent of a registry station: its `continent` field, else its country.
String? registryContinent(RegistryStation s) {
  if (s.continent.isNotEmpty) return s.continent;
  return s.country.isEmpty ? null : countryToContinent[s.country];
}

/// The registry the app uses: the bundled entries, each installed (and enabled) continent
/// replacing the bundled entries of that continent, and a switched-off continent
/// contributing no guides at all (SPEC §10.1). The providers of an installed list are
/// namespaced (`<continent>:<id>`) and only those its own stations use are kept, so a list
/// can never change the bundled providers (or the AzuraCast probe) or another continent's.
ProgrammeRegistry effectiveProgrammeRegistry(
  ProgrammeRegistry bundled,
  Map<String, ProgrammeRegistry> installed,
  GuideState state,
) {
  final disabled = {for (final id in guideContinents) if (!state.of(id).enabled) id};
  final replaced = {...disabled, ...installed.keys};
  if (replaced.isEmpty) return bundled;
  final providers = {...bundled.providers};
  final stations = <RegistryStation>[
    for (final s in bundled.stations)
      if (!replaced.contains(registryContinent(s))) s,
  ];
  final keys = {for (final s in stations) s.key};
  for (final e in installed.entries) {
    if (disabled.contains(e.key)) continue;
    for (final s in e.value.stations) {
      // a list only speaks for its own continent
      if (registryContinent(s) != e.key || keys.contains(s.key)) continue;
      final provider = e.value.providers[s.providerId];
      if (provider == null) continue;
      final id = '${e.key}:${s.providerId}';
      providers[id] ??= provider.withId(id);
      keys.add(s.key);
      stations.add(s.withProvider(id));
    }
  }
  return ProgrammeRegistry.compose(bundled, providers: providers, stations: stations);
}

// ---------------------------------------------------------------------------- stations

/// Countries of [continent] asked by a station refresh (sorted, at most 60). Russia is
/// asked for Europe and Asia: its stations are split at 60°E ([continentForStation]).
List<String> continentCountries(String continent) {
  final out = [
    for (final e in countryToContinent.entries)
      if (e.value == continent) e.key,
    if (continent == 'asia') 'RU',
  ]..sort();
  return out.take(maxRefreshCountries).toList();
}

class ContinentStationsResult {
  const ContinentStationsResult({required this.stations, required this.countries, required this.failed});

  /// Stations of the continent now in the cache.
  final int stations;
  final int countries;
  final int failed;
}

/// Refreshes the stations of [continent] country by country ([fetchCountry], the app's
/// directory client) and merges them into the station cache: that continent's entries are
/// replaced — except those of countries that failed, which are kept — and the others kept.
/// Nothing is written when every country failed. The cache stays within
/// [maxCachedStations]; when it is full, the largest other continents give way first.
Future<ContinentStationsResult> refreshContinentStations({
  required String continent,
  required RadioBrowserClient client,
  required Future<List<RadioStation>> Function(String countryCode, int limit) fetchCountry,
  void Function(int done, int total)? onProgress,
  bool Function()? cancelled,
}) async {
  final countries = continentCountries(continent);
  final fetched = <String, RadioStation>{};
  final failedCountries = <String>{};
  onProgress?.call(0, countries.length);
  for (var i = 0; i < countries.length; i++) {
    if (cancelled?.call() == true) throw const GuideUpdateException(GuideErrorKind.cancelled);
    try {
      for (final st in (await fetchCountry(countries[i], stationsPerCountry)).take(stationsPerCountry)) {
        // Russia east of 60°E belongs to Asia and the rest to Europe
        if (continentForStation(st.countryCode, st.lat, st.lon) != continent) continue;
        fetched.putIfAbsent(st.uuid, () => st);
      }
    } on Object {
      failedCountries.add(countries[i]);
    }
    onProgress?.call(i + 1, countries.length);
  }
  if (cancelled?.call() == true) throw const GuideUpdateException(GuideErrorKind.cancelled);
  if (countries.isNotEmpty && failedCountries.length == countries.length) {
    throw const GuideUpdateException(GuideErrorKind.offline, 'station directory not reachable');
  }
  final (cached, _) = client.loadCache();
  // a country that failed keeps what the cache had for it
  for (final s in cached) {
    if (failedCountries.contains(s.countryCode.toUpperCase()) &&
        continentForStation(s.countryCode, s.lat, s.lon) == continent) {
      fetched.putIfAbsent(s.uuid, () => s);
    }
  }
  final kept = (fetched.values.toList()..sort((a, b) => b.votes.compareTo(a.votes))).take(maxContinentStations).toList();
  final keptIds = {for (final s in kept) s.uuid};
  final byContinent = <String, List<RadioStation>>{};
  for (final s in cached) {
    final c = continentForStation(s.countryCode, s.lat, s.lon);
    if (c == continent || keptIds.contains(s.uuid)) continue;
    byContinent.putIfAbsent(c, () => []).add(s);
  }
  for (final l in byContinent.values) {
    l.sort((a, b) => b.votes.compareTo(a.votes));
  }
  final room = maxCachedStations - kept.length;
  var total = byContinent.values.fold<int>(0, (n, l) => n + l.length);
  while (total > room) {
    // trim the largest other continent (its least voted station) first
    final largest = byContinent.values.reduce((a, b) => a.length >= b.length ? a : b);
    largest.removeLast();
    total--;
  }
  client.saveCache([...kept, for (final l in byContinent.values) ...l], keepStamp: true);
  return ContinentStationsResult(stations: kept.length, countries: countries.length, failed: failedCountries.length);
}
