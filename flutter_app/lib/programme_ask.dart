import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'radio_model.dart';

/// What the "Programme & schedule" category answered (shown as a card in Ask AI).
sealed class ProgrammeAskResult {
  const ProgrammeAskResult({this.assumed = const {}, this.ruleParser = false});

  /// Fields the app had to guess (the card marks them "assumed").
  final Set<String> assumed;

  /// The built-in parser understood the request (the AI reply was unusable).
  final bool ruleParser;
}

/// Programme search rows (grouped by day in the card).
class ProgrammeSearchAnswer extends ProgrammeAskResult {
  const ProgrammeSearchAnswer({
    required this.result,
    this.ranked = const [],
    this.podcastHits = const [],
    super.assumed,
    super.ruleParser,
  });

  final ProgrammeSearchResult result;

  /// Pass-2 picks (with reasons), empty when not ranked.
  final List<ProgrammeHit> ranked;

  /// Planned/upcoming/trailer podcast items matching the topic (where available).
  final List<PlannedPodcastItem> podcastHits;
}

/// The kind of schedule change a [ProgrammeConfirmAnswer] proposes.
enum ProgrammeConfirmAction { create, modify, delete }

/// A start, change or deletion the Ask understood: NOTHING is saved yet. The card shows
/// the action and every affected start with Confirm / Cancel; only the Confirm click
/// ([RadioModel.confirmProgrammeAnswer] → [ProgrammeAsk.confirm]) writes it, at most once.
class ProgrammeConfirmAnswer extends ProgrammeAskResult {
  ProgrammeConfirmAnswer.create({required ScheduleEntry this.entry, super.assumed, super.ruleParser})
    : action = ProgrammeConfirmAction.create,
      before = null,
      after = null,
      entries = const [];

  ProgrammeConfirmAnswer.modify({
    required ScheduleEntry this.before,
    required ScheduleEntry this.after,
    super.assumed,
    super.ruleParser,
  }) : action = ProgrammeConfirmAction.modify,
       entry = null,
       entries = const [];

  ProgrammeConfirmAnswer.delete({required List<ScheduleEntry> entries, super.ruleParser})
    : action = ProgrammeConfirmAction.delete,
      entry = null,
      before = null,
      after = null,
      entries = List.unmodifiable(entries);

  final ProgrammeConfirmAction action;

  /// create: the start to add (a draft, not stored).
  final ScheduleEntry? entry;

  /// modify: the start as shown (stored) and as it would be.
  final ScheduleEntry? before;
  final ScheduleEntry? after;

  /// delete: the starts to delete, as shown.
  final List<ScheduleEntry> entries;

  /// Set once Confirm or Cancel was clicked: a proposal is applied at most once.
  bool applied = false;
}

/// A confirmed change found a start changed (or gone) since it was shown: nothing saved.
class ProgrammeStaleAnswer extends ProgrammeAskResult {
  const ProgrammeStaleAnswer({super.ruleParser});
}

/// Cancel on a proposal: nothing saved.
class ProgrammeCancelledAnswer extends ProgrammeAskResult {
  const ProgrammeCancelledAnswer({super.ruleParser});
}

/// Undo after Confirm found a start changed, deleted or created again since Confirm
/// saved it: nothing was undone (a later edit is never thrown away).
class ProgrammeUndoStaleAnswer extends ProgrammeAskResult {
  const ProgrammeUndoStaleAnswer({super.ruleParser});
}

/// What an Undo of a confirmed answer did.
enum ProgrammeUndo { undone, stale, failed }

/// A start was created after Confirm (Undo / Edit / Open schedule).
class ProgrammeScheduledAnswer extends ProgrammeAskResult {
  const ProgrammeScheduledAnswer({required this.entry, super.assumed, super.ruleParser});
  final ScheduleEntry entry;
}

/// Several stations match a name: pick one (then the request goes on).
class ProgrammeChooseStationAnswer extends ProgrammeAskResult {
  const ProgrammeChooseStationAnswer({
    required this.name,
    required this.candidates,
    required this.request,
    super.assumed,
    super.ruleParser,
  });

  final String name;
  final List<KnownStation> candidates;
  final ResolvedProgrammeRequest request;
}

/// No station found for the name (or none named): message + "Schedule a start…".
class ProgrammeNoStationAnswer extends ProgrammeAskResult {
  const ProgrammeNoStationAnswer({required this.name, this.unplayable = false, super.ruleParser});

  /// The name as said ('' when no station was named).
  final String name;

  /// The station is known (it has a guide) but not in the station list with a stream.
  final bool unplayable;
}

/// The request could not be turned into a start ("time is in the past"): the editor opens
/// prefilled ([prefill], a new start) or on the start to change ([edit]).
class ProgrammeInvalidAnswer extends ProgrammeAskResult {
  const ProgrammeInvalidAnswer({required this.message, this.prefill, this.edit, super.ruleParser});
  final String message;
  final ScheduleEntry? prefill;
  final ScheduleEntry? edit;
}

/// The schedule (optionally for some days).
class ProgrammeListAnswer extends ProgrammeAskResult {
  const ProgrammeListAnswer({required this.entries, super.ruleParser});
  final List<ScheduleEntry> entries;
}

/// Starts deleted after Confirm (Undo restores them).
class ProgrammeDeletedAnswer extends ProgrammeAskResult {
  const ProgrammeDeletedAnswer({required this.removed, super.ruleParser});
  final List<(int, ScheduleEntry)> removed;
}

/// A start changed after Confirm (Undo puts the old one back).
class ProgrammeModifiedAnswer extends ProgrammeAskResult {
  const ProgrammeModifiedAnswer({required this.before, required this.after, super.assumed, super.ruleParser});
  final ScheduleEntry before;
  final ScheduleEntry after;
}

/// Several starts match: pick the one to delete / change.
class ProgrammeChooseScheduleAnswer extends ProgrammeAskResult {
  const ProgrammeChooseScheduleAnswer({required this.candidates, required this.request, super.ruleParser});
  final List<ScheduleEntry> candidates;
  final ResolvedProgrammeRequest request;
}

/// No matching start for delete / change.
class ProgrammeNoScheduleAnswer extends ProgrammeAskResult {
  const ProgrammeNoScheduleAnswer({super.ruleParser});
}

/// Not about programmes or scheduled starts.
class ProgrammeUnclearAnswer extends ProgrammeAskResult {
  const ProgrammeUnclearAnswer({super.ruleParser});
}

/// Country code of the session locale ("de_DE.UTF-8" → "DE"), '' when unknown.
String localeCountry([String? localeName]) {
  final name = localeName ?? Platform.localeName;
  final m = RegExp(r'^[a-zA-Z]{2,3}[_-]([A-Za-z]{2})').firstMatch(name);
  return m == null ? '' : m.group(1)!.toUpperCase();
}

/// Starts matching a delete / change request: by station (keys or names), and for delete
/// by the day / time said.
List<ScheduleEntry> matchSchedulesForRequest(
  List<ScheduleEntry> entries,
  ResolvedProgrammeRequest r, {
  required ProgrammeRegistry registry,
  required LocalZone zone,
  required bool useTime,
}) {
  final keys = {for (final m in r.stationMatches) for (final s in m) s.key};
  final names = [for (final n in r.stationNames) normalizeSearchTextFolded(n)];
  final out = <ScheduleEntry>[];
  for (final e in entries) {
    if (keys.isNotEmpty || names.isNotEmpty) {
      final regKey = registry.match(e.station)?.key;
      final favKey = 'fav:${e.station.uuid}';
      final entryName = normalizeSearchTextFolded('${e.station.displayName} ${e.station.name} ${e.label}');
      final byKey = keys.contains(regKey) || keys.contains(favKey);
      final byName = names.any((n) => n.isNotEmpty && entryName.contains(n));
      if (!byKey && !byName) continue;
    }
    if (useTime && e.nextFireEpoch > 0) {
      final w = localWall(e.nextFireEpoch, zone);
      if (r.dayFrom != null) {
        final d = r.dayFrom!;
        if (w.year != d.year || w.month != d.month || w.day != d.day) continue;
      }
      if (r.timeFrom != null && w.hour * 60 + w.minute != r.timeFrom) continue;
    } else if (useTime && (r.dayFrom != null || r.timeFrom != null)) {
      continue;
    }
    out.add(e);
  }
  return out;
}

/// Internal resolver messages → translated card text.
String programmeErrorText(String? error) => switch (error) {
  'time is in the past' => tr('That time has already passed.'),
  'longer than 12 hours' => tr('A start can stop after at most 12 hours.'),
  'no repeat day' => tr('Please name the days the start should repeat on.'),
  _ => tr('Please say when the start should be.'),
};

/// One "Programme & schedule" request: AI pass 1 (or the rule parser), station and time
/// resolution, then the answer. A create / change / delete is only ever a
/// [ProgrammeConfirmAnswer]; [confirm] (the Confirm click) is the only schedule write.
/// Kept by the model for the pick chips, Confirm and Undo.
class ProgrammeAsk {
  ProgrammeAsk(
    this.model, {
    required this.helper,
    required this.prompt,
    required this.language,
    required this.current,
    this.typedOnly = false,
    this.includeFavorites = false,
    this.favoritesApprovedFor = '',
  }) : registry = model.programmes.registry {
    // Saved favorites (names, nicknames, their stations) only take part when the user
    // approved this very helper for them (an AI agent, never a model server); otherwise stations resolve
    // through the public registry alone, so nothing an AI call carries is derived from
    // favorites.
    final h = helper;
    withFavorites =
        includeFavorites && h != null && radioPrivateDataApproved(h.id, favoritesApprovedFor);
    known = buildKnownStations(registry, favorites: withFavorites ? model.favorites : const []);
    index = ProgrammeStationIndex(known);
    parser = ProgrammeRuleParser(index, registry: registry);
  }

  final RadioModel model;
  final RadioAiHelper? helper;
  final String prompt;
  final String language;
  final bool typedOnly;

  /// Saved favorites sharing is on ("Include saved favorites" and its approval).
  final bool includeFavorites;

  /// The helper id the user approved for saved favorites ([approvedFavoritesHelperId]).
  final String favoritesApprovedFor;

  /// [includeFavorites] and [favoritesApprovedFor] names [helper]: only then do saved
  /// favorites take part (station index, search scope, prompts, Pass-2 ranking), and every
  /// AI call says so (`withFavorites`), so the runner refuses any other helper before it runs.
  late final bool withFavorites;

  /// False once the request was cancelled or replaced; renewed for every follow-up step
  /// (pick chips) by the model.
  bool Function() current;
  final ProgrammeRegistry registry;
  late final List<KnownStation> known;
  late final ProgrammeStationIndex index;
  late final ProgrammeRuleParser parser;

  /// True only once Pass 1 returned a usable AI intent (never after a [RadioAiError]
  /// or rule-parser fallback).
  bool _pass1Succeeded = false;

  LocalZone get zone => model.scheduleZone;
  int get now => model.scheduleNow;
  RadioAskRunner get runner => model.services.askAi;

  /// Pass 1 with the helper (re-asked once on an invalid reply), the rule parser when the
  /// helper fails or the reply stays invalid; then [act].
  Future<ProgrammeAskResult> run() async {
    _pass1Succeeded = false;
    ProgrammeIntent? aiIntent;
    final h = helper;
    if (h != null) {
      final takesSchema = radioHelperTakesSchema(h.id);
      final promptStations = promptProgrammeStationNames(
        registry: registry,
        favorites: model.favorites,
        localeCountry: localeCountry(),
        includeFavorites: withFavorites,
        typedOnly: typedOnly,
      );
      String? previousError;
      for (var attempt = 0; attempt < 2 && aiIntent == null; attempt++) {
        try {
          final reply = await runner.askRaw(
            helperId: h.id,
            helperName: h.name,
            prompt: buildProgrammeIntentPrompt(
              userPrompt: prompt,
              now: now,
              zone: zone,
              stationNames: promptStations,
              languageCode: language,
              schemaInPrompt: !takesSchema,
              previousError: previousError,
            ),
            schema: takesSchema ? programmeIntentSchemaForLocalServers() : null,
            withFavorites: withFavorites,
            favoritesApprovedFor: favoritesApprovedFor,
          );
          if (!current()) return const ProgrammeUnclearAnswer();
          aiIntent = parseProgrammeIntentReply(reply);
        } on ProgrammeIntentError catch (e) {
          previousError = e.message;
        } on RadioAiError {
          // helper failed (not a bad reply): no second token-spending try
          break;
        }
        if (!current()) return const ProgrammeUnclearAnswer();
      }
    }
    final parsed = parser.parse(prompt, now: now, zone: zone);
    if (aiIntent != null &&
        !(aiIntent.intent == ProgrammeIntentKind.unclear && parsed.intent.intent != ProgrammeIntentKind.unclear)) {
      _pass1Succeeded = true;
      final r = resolveProgrammeIntent(aiIntent, now: now, zone: zone, index: index, crossCheck: parser);
      return act(r, ruleParser: false);
    }
    final r = resolveProgrammeIntent(parsed.intent, now: now, zone: zone, index: index, parsed: parsed);
    return act(r, ruleParser: true, allowRank: false);
  }

  Future<ProgrammeAskResult> act(
    ResolvedProgrammeRequest r, {
    required bool ruleParser,
    bool allowRank = true,
  }) async {
    switch (r.intent) {
      case ProgrammeIntentKind.unclear:
        return ProgrammeUnclearAnswer(ruleParser: ruleParser);
      case ProgrammeIntentKind.listSchedules:
        return ProgrammeListAnswer(entries: _listFor(r), ruleParser: ruleParser);
      case ProgrammeIntentKind.deleteSchedule:
        final matches = _schedulesFor(r, useTime: true);
        if (!_hasSelector(r, useTime: true) && matches.isNotEmpty) {
          // nothing said about which start: never delete at once, let the user pick
          return ProgrammeChooseScheduleAnswer(candidates: matches, request: r, ruleParser: ruleParser);
        }
        if (matches.isEmpty) return ProgrammeNoScheduleAnswer(ruleParser: ruleParser);
        if (matches.length > 1) {
          return ProgrammeChooseScheduleAnswer(candidates: matches, request: r, ruleParser: ruleParser);
        }
        return proposeDelete(matches, ruleParser: ruleParser);
      case ProgrammeIntentKind.modifySchedule:
        final matches = _schedulesFor(r, useTime: false);
        if (!_hasSelector(r, useTime: false) && matches.isNotEmpty) {
          return ProgrammeChooseScheduleAnswer(candidates: matches, request: r, ruleParser: ruleParser);
        }
        if (matches.isEmpty) return ProgrammeNoScheduleAnswer(ruleParser: ruleParser);
        if (matches.length > 1) {
          return ProgrammeChooseScheduleAnswer(candidates: matches, request: r, ruleParser: ruleParser);
        }
        return modifyEntry(matches.single, r, ruleParser: ruleParser);
      case ProgrammeIntentKind.searchProgrammes:
        return _stationProblem(r, ruleParser) ??
            await _search(r, ruleParser, allowRank: allowRank);
      case ProgrammeIntentKind.scheduleStart:
        return _stationProblem(r, ruleParser) ?? _schedule(r, ruleParser);
    }
  }

  /// Goes on with [k] picked for the ambiguous name of [a] (no new AI call).
  Future<ProgrammeAskResult> chooseStation(ProgrammeChooseStationAnswer a, KnownStation k) {
    final r = a.request;
    final matches = [
      for (final m in r.stationMatches)
        if (m.length > 1 && identical(m, a.candidates)) [k] else m,
    ];
    return act(_withMatches(r, matches), ruleParser: a.ruleParser, allowRank: false);
  }

  /// Goes on with one start picked for a delete / change.
  Future<ProgrammeAskResult> chooseSchedule(ProgrammeChooseScheduleAnswer a, ScheduleEntry e) async =>
      a.request.intent == ProgrammeIntentKind.modifySchedule
          ? modifyEntry(e, a.request, ruleParser: a.ruleParser)
          : proposeDelete([e], ruleParser: a.ruleParser);

  ProgrammeAskResult? _stationProblem(ResolvedProgrammeRequest r, bool ruleParser) {
    for (var i = 0; i < r.stationMatches.length; i++) {
      final m = r.stationMatches[i];
      final name = i < r.stationNames.length ? r.stationNames[i] : '';
      if (m.isEmpty) return ProgrammeNoStationAnswer(name: name, ruleParser: ruleParser);
      if (m.length > 1) {
        return ProgrammeChooseStationAnswer(
          name: name.isEmpty ? m.first.name : name,
          candidates: m,
          request: r,
          assumed: r.assumed,
          ruleParser: ruleParser,
        );
      }
    }
    return null;
  }

  RadioStation? playable(KnownStation k) => model.playableForKnown(k);

  ProgrammeAskResult _schedule(ResolvedProgrammeRequest r, bool ruleParser) {
    if (r.stationMatches.isEmpty) return ProgrammeNoStationAnswer(name: '', ruleParser: ruleParser);
    final k = r.stationMatches.first.single;
    final st = playable(k);
    if (st == null) return ProgrammeNoStationAnswer(name: k.name, unplayable: true, ruleParser: ruleParser);
    final draft = _draft(r, st);
    if (r.error != null || r.startUtc == null || draft == null) {
      return ProgrammeInvalidAnswer(message: programmeErrorText(r.error), prefill: draft, ruleParser: ruleParser);
    }
    final problem = _ruleProblem(draft.rule);
    if (problem != null) {
      return ProgrammeInvalidAnswer(message: programmeErrorText(problem), prefill: draft, ruleParser: ruleParser);
    }
    // a proposal only: nothing is saved before the user clicks Confirm ([confirm])
    return ProgrammeConfirmAnswer.create(entry: draft, assumed: r.assumed, ruleParser: ruleParser);
  }

  /// Why [rule] cannot be saved now (a [programmeErrorText] key), null when it can.
  String? _ruleProblem(ScheduleRule rule) {
    if (rule.kind == ScheduleRepeat.weekly && rule.daysOfWeek.isEmpty) return 'no repeat day';
    if (!rule.isValid) return 'no time';
    if (rule.kind == ScheduleRepeat.once && rule.startAt <= now) return 'time is in the past';
    return null;
  }

  ScheduleEntry? _draft(ResolvedProgrammeRequest r, RadioStation st) {
    final repeat = r.repeat ?? ScheduleRepeat.once;
    ScheduleRule rule;
    if (repeat == ScheduleRepeat.once) {
      var at = r.startUtc;
      if (at == null && r.dayFrom != null && r.timeFrom != null) {
        final d = r.dayFrom!;
        at = localWallToEpoch(d.year, d.month, d.day, r.timeFrom! ~/ 60, r.timeFrom! % 60, zone);
      }
      if (at == null) return null;
      rule = ScheduleRule.once(at, zone: zone);
    } else {
      final tf = r.timeFrom;
      if (tf == null) return null;
      rule = ScheduleRule.repeating(repeat, tf ~/ 60, tf % 60, daysOfWeek: r.weekdays, zone: zone);
    }
    final d = r.durationMin ?? 0;
    return model.draftSchedule(
      station: st,
      rule: rule,
      source: ScheduleSource.ai,
      durationMin: d.clamp(0, maxScheduleDurationMin),
    );
  }

  Future<ProgrammeAskResult> _search(
    ResolvedProgrammeRequest r,
    bool ruleParser, {
    required bool allowRank,
  }) async {
    final scope = programmeSearchScope(r, known, userCountry: localeCountry());
    final resFuture = searchProgrammes(
      request: r,
      service: model.programmes,
      scope: scope,
      onProgress: model.setProgrammeProgress,
      cancelled: () => !current(),
    );
    final wantsPodcasts = r.stationMatches.isEmpty &&
        prompt.toLowerCase().contains('podcast');
    final podFuture = wantsPodcasts
        ? searchPlannedTopics(
            query: r.keywords.isNotEmpty ? r.keywords.join(' ') : prompt,
            programmeService: null,
            knownStations: const [],
            userCountry: localeCountry(),
            podcastClient: model.services.podcasts,
            subscribedShows: model.podcastSubscriptions,
            language: language,
            includeRadio: false,
            cancelled: () => !current(),
          ).then((v) {
            final dFrom = r.dayFrom;
            final dTo = r.dayTo ?? dFrom;
            if (dFrom == null) return v.podcastHits;
            return [
              for (final ph in v.podcastHits)
                if (ph.kind == PlannedPodcastKind.live ||
                    ph.kind == PlannedPodcastKind.trailer ||
                    (() {
                      final dt = ph.scheduledDate;
                      if (dt == null) return false;
                      final d = localDayOf(dt.millisecondsSinceEpoch ~/ 1000, zone);
                      return !d.isBefore(dFrom) && !(dTo != null && d.isAfter(dTo));
                    })())
                  ph,
            ];
          }).catchError((_) => const <PlannedPodcastItem>[])
        : Future.value(const <PlannedPodcastItem>[]);
    final res = await resFuture;
    final podHits = await podFuture;
    var ranked = const <ProgrammeHit>[];
    final h = helper;
    if (_pass1Succeeded &&
        allowRank &&
        !ruleParser &&
        !typedOnly &&
        res.totalMatches > 30 &&
        h != null &&
        current()) {
      // without saved favorites (no approval for this helper): public registry stations only, by their
      // registry name; no station named and no locale country: ranked locally
      final rankPool = programmeRankPool(
        res.hits,
        withFavorites: withFavorites,
        stationsNamed: r.stationMatches.isNotEmpty,
        localeCountry: localeCountry(),
      );
      if (rankPool.length > 30) {
        final cands = rankPool.take(40).toList();
        final byId = {for (var i = 0; i < cands.length; i++) 'p$i': cands[i]};
        try {
          final reply = await runner.askRaw(
            helperId: h.id,
            helperName: h.name,
            prompt: buildProgrammeRankPrompt(
              userPrompt: prompt,
              candidates: [for (final e in byId.entries) (id: e.key, line: programmeRankLine(e.value, zone))],
              languageCode: language,
            ),
            withFavorites: withFavorites,
            favoritesApprovedFor: favoritesApprovedFor,
          );
          final pick = parseProgrammeRankReply(reply, byId.keys.toSet());
          ranked = [for (final id in pick.ids) byId[id]!.withReason(pick.reasons[id])];
        } on Object {
          // unranked results are fine
        }
      }
    }
    return ProgrammeSearchAnswer(
      result: res,
      ranked: ranked,
      podcastHits: podHits,
      assumed: r.assumed,
      ruleParser: ruleParser,
    );
  }

  List<ScheduleEntry> _listFor(ResolvedProgrammeRequest r) {
    var list = matchSchedulesForRequest(model.scheduleEntries, r, registry: registry, zone: zone, useTime: false);
    final from = r.dayFrom;
    if (from != null) {
      final to = r.dayTo ?? from;
      list = [
        for (final e in list)
          if (e.nextFireEpoch > 0)
            if (_inDays(localDayOf(e.nextFireEpoch, zone), from, to)) e,
      ];
    }
    list.sort((a, b) {
      if (a.nextFireEpoch == 0 || b.nextFireEpoch == 0) return (a.nextFireEpoch == 0 ? 1 : 0) - (b.nextFireEpoch == 0 ? 1 : 0);
      return a.nextFireEpoch.compareTo(b.nextFireEpoch);
    });
    return list;
  }

  static bool _inDays(DateTime d, DateTime from, DateTime to) => !d.isBefore(from) && !d.isAfter(to);

  /// Whether the request names a station, or (for delete) a day or time.
  static bool _hasSelector(ResolvedProgrammeRequest r, {required bool useTime}) =>
      r.stationMatches.isNotEmpty ||
      r.stationNames.isNotEmpty ||
      (r.scheduleRef?.trim().isNotEmpty ?? false) ||
      (useTime && (r.dayFrom != null || r.timeFrom != null));

  List<ScheduleEntry> _schedulesFor(ResolvedProgrammeRequest r, {required bool useTime}) {
    var list = matchSchedulesForRequest(model.scheduleEntries, r, registry: registry, zone: zone, useTime: useTime);
    final ref = r.scheduleRef;
    if (ref != null && ref.trim().isNotEmpty) {
      final f = normalizeSearchTextFolded(ref);
      final narrowed = [
        for (final e in list)
          if (normalizeSearchTextFolded(
            '${e.label} ${e.station.displayName} ${e.programme?.title ?? ''} ${_localTime(e)}',
          ).contains(f))
            e,
      ];
      // a reference that matches nothing only falls back to what a station / day / time
      // already picked; on its own it never selects every start
      final otherSelector = r.stationMatches.isNotEmpty ||
          r.stationNames.isNotEmpty ||
          (useTime && (r.dayFrom != null || r.timeFrom != null));
      if (narrowed.isNotEmpty || !otherSelector) list = narrowed;
    }
    return list;
  }

  /// "07:00" of an entry (its next start, else its rule time).
  String _localTime(ScheduleEntry e) {
    if (e.nextFireEpoch > 0) return formatLocalHm(e.nextFireEpoch, zone);
    final h = e.rule.hour.toString().padLeft(2, '0');
    final m = e.rule.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  /// Proposes deleting [entries] (nothing is deleted before Confirm).
  ProgrammeAskResult proposeDelete(List<ScheduleEntry> entries, {required bool ruleParser}) {
    if (entries.isEmpty) return ProgrammeNoScheduleAnswer(ruleParser: ruleParser);
    return ProgrammeConfirmAnswer.delete(entries: entries, ruleParser: ruleParser);
  }

  /// Proposes the new day / time / repeat / duration of [r] for [e] (nothing is changed
  /// before Confirm).
  ProgrammeAskResult modifyEntry(ScheduleEntry e, ResolvedProgrammeRequest r, {required bool ruleParser}) {
    final rule = e.rule;
    final tf = r.timeFrom ?? rule.hour * 60 + rule.minute;
    final repeat = r.repeat ?? rule.kind;
    final today = localDayOf(now, zone);
    ScheduleRule next;
    if (repeat == ScheduleRepeat.once) {
      DateTime day;
      if (r.dayFrom != null) {
        day = r.dayFrom!;
      } else if (rule.kind == ScheduleRepeat.once && rule.startAt > 0) {
        day = localDayOf(rule.startAt, zone);
      } else {
        day = today;
      }
      var at = localWallToEpoch(day.year, day.month, day.day, tf ~/ 60, tf % 60, zone);
      if (r.dayFrom == null && at <= now) {
        final d2 = day.isBefore(today) ? today : day;
        at = localWallToEpoch(d2.year, d2.month, d2.day, tf ~/ 60, tf % 60, zone);
        if (at <= now) {
          final d3 = d2.add(const Duration(days: 1));
          at = localWallToEpoch(d3.year, d3.month, d3.day, tf ~/ 60, tf % 60, zone);
        }
      }
      if (at <= now) {
        return ProgrammeInvalidAnswer(message: programmeErrorText('time is in the past'), edit: e, ruleParser: ruleParser);
      }
      next = ScheduleRule.once(at, zone: zone);
    } else {
      var days = r.weekdays.isNotEmpty ? r.weekdays : rule.daysOfWeek;
      if (repeat == ScheduleRepeat.weekly && days.isEmpty) days = [(r.dayFrom ?? today).weekday];
      next = ScheduleRule.repeating(repeat, tf ~/ 60, tf % 60, daysOfWeek: days, zone: zone);
    }
    final duration = r.durationMin ?? e.durationMin;
    if (duration > maxScheduleDurationMin) {
      return ProgrammeInvalidAnswer(message: programmeErrorText('longer than 12 hours'), edit: e, ruleParser: ruleParser);
    }
    final moved = next.kind != rule.kind ||
        next.startAt != rule.startAt ||
        next.hour != rule.hour ||
        next.minute != rule.minute;
    final after = e.copyWith(
      rule: next,
      durationMin: duration,
      clearProgramme: moved,
      enabled: true,
      nextFireEpoch: next.nextAfter(now, zone),
    );
    return ProgrammeConfirmAnswer.modify(before: e, after: after, assumed: r.assumed, ruleParser: ruleParser);
  }

  /// The user's Confirm click on [a]: the ONLY place a programme Ask writes the schedule.
  /// Applied at most once. A start changed or gone since it was shown is left alone
  /// ([ProgrammeStaleAnswer]); a time that went by in the meantime or a failed write
  /// gives [ProgrammeInvalidAnswer] (nothing saved). Afterwards Undo works as before.
  ProgrammeAskResult confirm(ProgrammeConfirmAnswer a) {
    if (a.applied) throw StateError('this proposal was already confirmed or cancelled');
    a.applied = true;
    final ruleParser = a.ruleParser;
    String failed() => model.scheduleError ?? tr('Could not save the schedule.');
    try {
      switch (a.action) {
        case ProgrammeConfirmAction.create:
          final draft = a.entry!;
          final problem = _ruleProblem(draft.rule);
          if (problem != null) {
            return ProgrammeInvalidAnswer(message: programmeErrorText(problem), prefill: draft, ruleParser: ruleParser);
          }
          // createdAt 0: stamped by the store at the Confirm click
          final saved = model.addSchedule(draft.copyWith(createdAt: 0));
          if (saved == null) return ProgrammeInvalidAnswer(message: failed(), prefill: draft, ruleParser: ruleParser);
          return ProgrammeScheduledAnswer(entry: saved, assumed: a.assumed, ruleParser: ruleParser);
        case ProgrammeConfirmAction.modify:
          final before = a.before!;
          final after = a.after!;
          final problem = _ruleProblem(after.rule);
          if (problem != null) {
            return ProgrammeInvalidAnswer(message: programmeErrorText(problem), edit: before, ruleParser: ruleParser);
          }
          final saved = model.updateScheduleIfUnchanged(before, after);
          if (saved == null) return ProgrammeInvalidAnswer(message: failed(), edit: before, ruleParser: ruleParser);
          return ProgrammeModifiedAnswer(before: before, after: saved, assumed: a.assumed, ruleParser: ruleParser);
        case ProgrammeConfirmAction.delete:
          final removed = model.removeSchedulesIfUnchanged(a.entries);
          if (removed == null) return ProgrammeInvalidAnswer(message: failed(), ruleParser: ruleParser);
          return ProgrammeDeletedAnswer(removed: removed, ruleParser: ruleParser);
      }
    } on ScheduleStaleException {
      return ProgrammeStaleAnswer(ruleParser: ruleParser);
    }
  }

  /// Reverts what [a] committed, as one compare-and-undo under the schedule lock against
  /// the exact starts Confirm saved (never by id alone): a created start is deleted and a
  /// changed one reverted only while it is still exactly as saved; deleted starts come
  /// back only while none of their ids exists again (all or nothing). Anything changed in
  /// the meantime gives [ProgrammeUndo.stale] and writes nothing; [ProgrammeUndo.failed]
  /// when there was nothing to undo or the write failed.
  ProgrammeUndo undo(ProgrammeAskResult a) {
    try {
      final done = switch (a) {
        ProgrammeScheduledAnswer(:final entry) => model.removeSchedulesIfUnchanged([entry]) != null,
        ProgrammeDeletedAnswer(:final removed) => model.restoreSchedulesIfAbsent(removed),
        ProgrammeModifiedAnswer(:final before, :final after) =>
          model.revertScheduleIfUnchanged(before, after) != null,
        _ => false,
      };
      return done ? ProgrammeUndo.undone : ProgrammeUndo.failed;
    } on ScheduleStaleException {
      return ProgrammeUndo.stale;
    }
  }
}

ResolvedProgrammeRequest _withMatches(ResolvedProgrammeRequest r, List<List<KnownStation>> matches) =>
    ResolvedProgrammeRequest(
      intent: r.intent,
      stationNames: r.stationNames,
      stationMatches: matches,
      dayFrom: r.dayFrom,
      dayTo: r.dayTo,
      timeFrom: r.timeFrom,
      timeTo: r.timeTo,
      durationMin: r.durationMin,
      repeat: r.repeat,
      weekdays: r.weekdays,
      keywords: r.keywords,
      genres: r.genres,
      scheduleRef: r.scheduleRef,
      whenText: r.whenText,
      startUtc: r.startUtc,
      assumed: {...r.assumed},
      error: r.error,
    );
