import 'dart:async';

import 'programme.dart';
import 'programme_intent.dart';
import 'programme_registry.dart';
import 'programme_rules.dart';
import 'programme_service.dart';
import 'schedule.dart';
import 'station.dart';

/// Most rows of a programme search (SPEC §7).
const int maxProgrammeSearchHits = 200;

/// Stations loaded at once by a search (each load is further limited per host).
const int maxProgrammeSearchParallel = 6;

/// One search row.
class ProgrammeHit {
  const ProgrammeHit({required this.item, required this.station, required this.sourceLabel, this.reason});

  final ProgrammeItem item;
  final KnownStation station;
  final String sourceLabel;

  /// Pass-2 reason (≤ 12 words), never programme data.
  final String? reason;

  ProgrammeHit withReason(String? r) => ProgrammeHit(item: item, station: station, sourceLabel: sourceLabel, reason: r);
}

class ProgrammeSearchResult {
  const ProgrammeSearchResult({
    required this.hits,
    required this.stationCount,
    required this.dayFrom,
    required this.dayTo,
    this.incomplete = false,
    this.totalMatches = 0,
  });

  final List<ProgrammeHit> hits;
  final int stationCount;
  final DateTime dayFrom;
  final DateTime dayTo;

  /// Some guides could not be loaded (fetch budget, errors).
  final bool incomplete;

  /// Matches before the 200 cap.
  final int totalMatches;
}

/// The stations a search looks at (SPEC §9): the named ones; otherwise favorites and the
/// registry stations of the user's country and of the favorites' countries.
List<KnownStation> programmeSearchScope(
  ResolvedProgrammeRequest request,
  List<KnownStation> known, {
  required String userCountry,
}) {
  final seen = <String>{};
  final named = [
    for (final m in request.stationMatches)
      for (final k in m)
        if (seen.add(k.key)) k,
  ];
  if (named.isNotEmpty) return named;
  final countries = <String>{
    if (userCountry.isNotEmpty) userCountry.toUpperCase(),
    for (final k in known)
      if (k.station != null && k.station!.countryCode.isNotEmpty) k.station!.countryCode.toUpperCase(),
  };
  return [
    for (final k in known)
      if (k.station != null || (k.registry != null && countries.contains(k.registry!.country))) k,
  ];
}

/// Accent-folded, lower-case, light stemming (plural/inflection endings) for keywords.
String programmeKeywordStem(String word) {
  var f = foldForMatch(word);
  for (final e in const ['ungen', 'en', 'er', 'es', 'e', 's', 'n']) {
    if (f.length > e.length + 3 && f.endsWith(e)) {
      f = f.substring(0, f.length - e.length);
      break;
    }
  }
  return f;
}

/// True when [item] matches the keywords or genres (either), or when none are given.
bool programmeMatchesTopic(ProgrammeItem item, List<String> keywords, List<String> genres) {
  if (keywords.isEmpty && genres.isEmpty) return true;
  if (genres.any(item.genres.contains)) return true;
  if (keywords.isEmpty) return false;
  final hay = foldForMatch('${item.title} ${item.subtitle ?? ''} ${item.description ?? ''}');
  for (final k in keywords) {
    final s = programmeKeywordStem(k);
    if (s.length >= 3 && hay.contains(s)) return true;
  }
  return false;
}

/// The local time intervals [from, to) a request asks about.
List<(int, int)> programmeSearchIntervals(ResolvedProgrammeRequest r, {required DateTime dayFrom, required DateTime dayTo, required LocalZone zone}) {
  final out = <(int, int)>[];
  DateTime add(DateTime d, int n) => DateTime.utc(d.year, d.month, d.day + n);
  final tf = r.timeFrom, tt = r.timeTo;
  if (tf == null) {
    out.add((localDayStart(dayFrom, zone), localDayStart(add(dayTo, 1), zone)));
    return out;
  }
  final crosses = tt != null && tt <= tf;
  final last = crosses && dayTo.isAfter(dayFrom) ? add(dayTo, -1) : dayTo;
  for (var d = dayFrom; !d.isAfter(last); d = add(d, 1)) {
    final s = localWallToEpoch(d.year, d.month, d.day, tf ~/ 60, tf % 60, zone);
    int e;
    if (tt == null) {
      e = s + 60; // "at 20:00": what is on at that minute
    } else {
      final ed = crosses ? add(d, 1) : d;
      e = localWallToEpoch(ed.year, ed.month, ed.day, tt ~/ 60, tt % 60, zone);
    }
    if (e > s) out.add((s, e));
    if (out.length > 14) break;
  }
  return out;
}

/// Loads the guides of [scope] for the request's days (bounded, cached, with a fetch
/// budget) and returns the matching programmes sorted by start (≤ 200).
Future<ProgrammeSearchResult> searchProgrammes({
  required ResolvedProgrammeRequest request,
  required ProgrammeService service,
  required List<KnownStation> scope,
  void Function(int done, int total)? onProgress,
  ProgrammeFetchBudget? budget,
  bool Function()? cancelled,
}) async {
  final zone = service.zone;
  final now = service.clock();
  final today = localDayOf(now, zone);
  final topic = request.keywords.isNotEmpty || request.genres.isNotEmpty;
  var from = request.dayFrom ?? today;
  var to = request.dayTo ?? (request.dayFrom ?? (topic ? today.add(const Duration(days: 6)) : today));
  if (from.isBefore(today)) from = today;
  if (to.isBefore(from)) to = from;
  if (to.difference(from).inDays > 6) to = from.add(const Duration(days: 6));
  final intervals = programmeSearchIntervals(request, dayFrom: from, dayTo: to, zone: zone);
  final loadTo = request.timeTo != null && request.timeFrom != null && request.timeTo! <= request.timeFrom!
      ? to.add(const Duration(days: 1))
      : to;
  final b = budget ?? ProgrammeFetchBudget();
  final stations = [for (final s in scope) if (_sourceOf(service, s) != null) s];
  final hits = <ProgrammeHit>[];
  var done = 0;
  var incomplete = false;
  onProgress?.call(0, stations.length);

  var next = 0;
  Future<void> worker() async {
    while (next < stations.length) {
      if (cancelled?.call() == true) return;
      final k = stations[next++];
      final src = _sourceOf(service, k)!;
      final st = k.station ?? RadioStation(uuid: 'registry:${k.key}', name: k.name, streamUrl: '');
      try {
        final g = await service.load(st, from: from, to: loadTo, budget: b, source: src);
        if (g.incomplete || g.state == ProgrammeGuideState.error) incomplete = true;
        for (final it in g.items) {
          if (it.endUtc <= now) continue;
          if (!intervals.any((iv) => it.startUtc < iv.$2 && it.endUtc > iv.$1)) continue;
          if (!programmeMatchesTopic(it, request.keywords, request.genres)) continue;
          hits.add(ProgrammeHit(item: it, station: k, sourceLabel: src.label));
        }
      } on Object {
        incomplete = true;
      }
      done++;
      onProgress?.call(done, stations.length);
    }
  }

  await Future.wait([for (var i = 0; i < maxProgrammeSearchParallel; i++) worker()]);
  hits.sort((a, c) {
    final s = a.item.startUtc.compareTo(c.item.startUtc);
    return s != 0 ? s : a.station.name.compareTo(c.station.name);
  });
  return ProgrammeSearchResult(
    hits: hits.take(maxProgrammeSearchHits).toList(),
    stationCount: stations.length,
    dayFrom: from,
    dayTo: to,
    incomplete: incomplete,
    totalMatches: hits.length,
  );
}

ProgrammeSource? _sourceOf(ProgrammeService service, KnownStation k) {
  final reg = k.registry;
  if (reg != null) {
    final p = service.registry.providers[reg.providerId];
    return p == null ? null : ProgrammeSource.registry(reg, p);
  }
  final st = k.station;
  return st == null ? null : service.sourceFor(st);
}

/// The hits Pass 2 may send to the helper for ranking.
///
/// [withFavorites] (saved favorites confirmed for a local model server): every hit. Otherwise
/// (always for an AI agent) only public registry stations, never a favorite's own entry
/// (`fav:<uuid>`, e.g. an AzuraCast stream); with no station named ([stationsNamed] false),
/// only those of [localeCountry] — none when it is unknown, so nothing derived from the
/// favorites' countries is sent (the hits stay in their own order instead).
List<ProgrammeHit> programmeRankPool(
  List<ProgrammeHit> hits, {
  required bool withFavorites,
  required bool stationsNamed,
  required String localeCountry,
}) {
  if (withFavorites) return hits;
  final loc = localeCountry.trim().toUpperCase();
  return [
    for (final hit in hits)
      if (hit.station.registry != null &&
          (stationsNamed || (loc.isNotEmpty && hit.station.registry!.country.toUpperCase() == loc)))
        hit,
  ];
}

/// Pass-2 candidate line: `station|Wed 19:05-20:00|title|genre|desc≤160`.
/// A registry station is named by its public registry name, never by a favorite's nickname.
String programmeRankLine(ProgrammeHit h, LocalZone zone) {
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final w = localWall(h.item.startUtc, zone);
  final desc = (h.item.description ?? '').replaceAll('\n', ' ');
  return '${h.station.registry?.displayName ?? h.station.name}|${days[w.weekday - 1]} ${formatLocalHm(h.item.startUtc, zone)}-'
      '${formatLocalHm(h.item.endUtc, zone)}|${h.item.title}|${h.item.genres.join(',')}|'
      '${desc.length > 160 ? desc.substring(0, 160) : desc}';
}

/// The registry station a catalog station plays (to start a registry station by name).
RegistryStation? registryStationOf(ProgrammeRegistry registry, RadioStation st) => registry.match(st);
