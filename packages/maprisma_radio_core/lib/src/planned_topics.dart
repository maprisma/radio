/// Planned & upcoming topic search across radio programme guides and podcasts.
library;

import 'dart:async';

import 'podcasts.dart';
import 'programme_intent.dart';
import 'programme_registry.dart';
import 'programme_rules.dart';
import 'programme_search.dart';
import 'programme_service.dart';
import 'schedule.dart';

const int maxPlannedSubscribedFeeds = 10;
const int maxPlannedDiscoveredFeeds = 6;
const int maxPlannedFeedConcurrency = 3;
const int defaultTrailerMaxAgeDays = 30;

/// Extracts normalized search keywords from a free-text topic query.
List<String> extractPlannedTopicKeywords(String query) {
  final folded = foldForMatch(query);
  if (folded.isEmpty) return const [];
  final out = <String>[];
  final seen = <String>{};
  for (final token in folded.split(RegExp(r'\s+'))) {
    final t = token.trim();
    if (t.length >= 2 && seen.add(t)) {
      out.add(t);
    }
    if (out.length >= 8) break;
  }
  return out;
}

/// Returns true if [item] is still current/relevant at [now] and matches [keywords].
bool matchesPlannedPodcastItem(
  PlannedPodcastItem item,
  List<String> keywords, {
  String language = '',
  int trailerMaxAgeDays = defaultTrailerMaxAgeDays,
  DateTime? now,
}) {
  final nowUtc = (now ?? DateTime.now()).toUtc();
  final langFilter = language.trim().toLowerCase();
  if (langFilter.isNotEmpty &&
      item.language.isNotEmpty &&
      item.language.toLowerCase() != langFilter) {
    return false;
  }

  // Re-evaluate time validity on cached items.
  final sched = item.scheduledDate?.toUtc();
  final end = item.endDate?.toUtc();
  switch (item.kind) {
    case PlannedPodcastKind.live:
    case PlannedPodcastKind.pending:
      if (end != null && end.isBefore(nowUtc.subtract(const Duration(hours: 2)))) {
        return false;
      }
      if (end == null &&
          sched != null &&
          sched.isBefore(nowUtc.subtract(const Duration(hours: 24)))) {
        return false;
      }
    case PlannedPodcastKind.scheduled:
      if (sched != null && sched.isBefore(nowUtc.subtract(const Duration(minutes: 5)))) {
        return false;
      }
    case PlannedPodcastKind.trailer:
      if (sched != null &&
          sched.isBefore(nowUtc.subtract(Duration(days: trailerMaxAgeDays)))) {
        return false;
      }
  }

  if (keywords.isEmpty) return true;
  final hay = foldForMatch('${item.title} ${item.showTitle} ${item.summary}');
  for (final kw in keywords) {
    final stem = programmeKeywordStem(kw);
    if (stem.length >= 2 && hay.contains(stem)) return true;
  }
  return false;
}

/// Sorts planned podcast items: live -> pending -> scheduled (soonest first) -> trailer (newest first).
List<PlannedPodcastItem> sortPlannedPodcastItems(List<PlannedPodcastItem> items) {
  int rank(PlannedPodcastKind kind) => switch (kind) {
    PlannedPodcastKind.live => 0,
    PlannedPodcastKind.pending => 1,
    PlannedPodcastKind.scheduled => 2,
    PlannedPodcastKind.trailer => 3,
  };
  final copy = List<PlannedPodcastItem>.of(items);
  copy.sort((a, b) {
    final ra = rank(a.kind);
    final rb = rank(b.kind);
    if (ra != rb) return ra.compareTo(rb);
    final da = a.scheduledDate?.millisecondsSinceEpoch ?? 0;
    final db = b.scheduledDate?.millisecondsSinceEpoch ?? 0;
    if (a.kind == PlannedPodcastKind.trailer) {
      return db.compareTo(da);
    }
    if (da == 0 && db != 0) return 1;
    if (db == 0 && da != 0) return -1;
    return da.compareTo(db);
  });
  return copy;
}

bool _stationMatchesBroadcaster(KnownStation k, String broadcaster) {
  if (broadcaster.isEmpty) return true;
  final b = broadcaster.trim().toLowerCase();
  final hay = '${k.name} ${k.registry?.names.join(' ') ?? ''} ${k.registry?.providerId ?? ''}'.toLowerCase();
  return switch (b) {
    'ard' => RegExp(r'\b(ard|wdr|ndr|swr|br|hr|mdr|rbb|sr)\b').hasMatch(hay),
    'dlf' => hay.contains('deutschlandfunk') || hay.contains('dlf') || hay.contains('deutschlandradio'),
    'bbc' => hay.contains('bbc'),
    'npr' => hay.contains('npr'),
    'radio france' => hay.contains('france') || hay.contains('fip') || hay.contains('mouv'),
    'orf' => hay.contains('orf') || hay.contains('ö1') || hay.contains('fm4'),
    'srf' => hay.contains('srf'),
    'cbc' => hay.contains('cbc'),
    _ => hay.contains(b),
  };
}

/// Combined result of searching planned/upcoming radio programmes and podcasts.
class PlannedTopicSearchResult {
  const PlannedTopicSearchResult({
    this.radioHits = const [],
    this.podcastHits = const [],
    this.radioIncomplete = false,
    this.podcastFeedsChecked = 0,
    this.podcastHadError = false,
    this.elapsedMs = 0,
  });

  final List<ProgrammeHit> radioHits;
  final List<PlannedPodcastItem> podcastHits;
  final bool radioIncomplete;
  final int podcastFeedsChecked;
  final bool podcastHadError;
  final int elapsedMs;

  bool get isEmpty => radioHits.isEmpty && podcastHits.isEmpty;
}

/// Searches upcoming radio programmes (via [programmeService]) and planned/live/trailer
/// podcast items (via [podcastClient] across [subscribedShows] and iTunes discovery).
Future<PlannedTopicSearchResult> searchPlannedTopics({
  required String query,
  required ProgrammeService? programmeService,
  required List<KnownStation> knownStations,
  required String userCountry,
  required PodcastClient podcastClient,
  List<PodcastShow> subscribedShows = const [],
  String language = '',
  String broadcaster = '',
  int daysAhead = 6,
  bool includeRadio = true,
  bool includePodcasts = true,
  bool Function()? cancelled,
  DateTime? now,
}) async {
  final sw = Stopwatch()..start();
  final keywords = extractPlannedTopicKeywords(query);
  if (keywords.isEmpty) {
    return const PlannedTopicSearchResult();
  }

  final bcNorm = broadcaster.trim();
  final wantRadio = includeRadio && bcNorm.toLowerCase() != 'podcasts' && programmeService != null;
  final wantPodcasts = includePodcasts && (bcNorm.isEmpty || bcNorm.toLowerCase() == 'podcasts');

  final nowUtc = (now ?? DateTime.now()).toUtc();
  final nowEpoch = nowUtc.millisecondsSinceEpoch ~/ 1000;

  Future<ProgrammeSearchResult?> radioFuture() async {
    if (!wantRadio) return null;
    final today = localDayOf(nowEpoch, programmeService.zone);
    final req = ResolvedProgrammeRequest(
      intent: ProgrammeIntentKind.searchProgrammes,
      dayFrom: today,
      dayTo: today.add(Duration(days: daysAhead.clamp(0, 6))),
      keywords: keywords,
    );
    var scope = bcNorm.isNotEmpty
        ? [for (final k in knownStations) if (_stationMatchesBroadcaster(k, bcNorm)) k]
        : programmeSearchScope(req, knownStations, userCountry: userCountry);
    if (scope.isEmpty) return null;
    return searchProgrammes(
      request: req,
      service: programmeService,
      scope: scope,
      cancelled: cancelled,
    );
  }

  Future<(List<PlannedPodcastItem>, int, bool)> podcastFuture() async {
    if (!wantPodcasts) return (const <PlannedPodcastItem>[], 0, false);
    final feedsToCheck = <PodcastShow>[];
    final seenFeeds = <String>{};

    for (final show in subscribedShows.take(maxPlannedSubscribedFeeds)) {
      if (seenFeeds.add(show.feedUrl)) {
        feedsToCheck.add(show);
      }
    }

    var hadError = false;
    if (cancelled?.call() != true) {
      try {
        final discovered = await podcastClient.searchShows(
          query.trim(),
          language: language,
          limit: maxPlannedDiscoveredFeeds,
        );
        for (final show in discovered) {
          if (feedsToCheck.length >= maxPlannedSubscribedFeeds + maxPlannedDiscoveredFeeds) {
            break;
          }
          if (seenFeeds.add(show.feedUrl)) {
            feedsToCheck.add(show);
          }
        }
      } on Object {
        hadError = true;
      }
    }

    if (feedsToCheck.isEmpty || cancelled?.call() == true) {
      return (const <PlannedPodcastItem>[], 0, hadError);
    }

    final found = <PlannedPodcastItem>[];
    final seenIds = <String>{};
    var next = 0;
    Future<void> worker() async {
      while (next < feedsToCheck.length) {
        if (cancelled?.call() == true) return;
        final show = feedsToCheck[next++];
        try {
          final feed = await podcastClient.loadFeed(
            show.feedUrl,
            fallbackShow: show,
          );
          for (final item in feed.plannedItems) {
            if (!matchesPlannedPodcastItem(
              item,
              keywords,
              language: language,
              now: nowUtc,
            )) {
              continue;
            }
            if (seenIds.add(item.id)) {
              found.add(item);
            }
          }
        } on Object {
          hadError = true;
        }
      }
    }

    final workers = feedsToCheck.length < maxPlannedFeedConcurrency
        ? feedsToCheck.length
        : maxPlannedFeedConcurrency;
    await Future.wait([for (var i = 0; i < workers; i++) worker()]);
    return (sortPlannedPodcastItems(found), feedsToCheck.length, hadError);
  }

  final radioResFuture = radioFuture();
  final podResFuture = podcastFuture();
  final radioRes = await radioResFuture;
  final (podHits, podChecked, podErr) = await podResFuture;

  final upcomingRadio = <ProgrammeHit>[
    if (radioRes != null)
      for (final hit in radioRes.hits)
        if (hit.item.endUtc > nowEpoch) hit,
  ];

  sw.stop();
  return PlannedTopicSearchResult(
    radioHits: upcomingRadio,
    podcastHits: podHits,
    radioIncomplete: radioRes?.incomplete ?? false,
    podcastFeedsChecked: podChecked,
    podcastHadError: podErr,
    elapsedMs: sw.elapsedMilliseconds,
  );
}
