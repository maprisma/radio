import 'schedule.dart';

/// What a dispatcher run decided for one due entry.
enum ScheduleVerdict { fire, missed, skipped }

/// The entry a dispatcher run starts playing.
class ScheduledFire {
  const ScheduledFire({required this.entry, required this.scheduledAt, required this.stopAfterSeconds});

  /// The entry as saved after the run (one-shots already switched off).
  final ScheduleEntry entry;

  /// The start time it was due at (UTC seconds).
  final int scheduledAt;

  /// Seconds until the automatic stop (0 = keep playing).
  final int stopAfterSeconds;
}

/// Result of one dispatcher run.
class ScheduleDispatch {
  const ScheduleDispatch({this.fire, this.missed = const [], this.skipped = const [], this.book});

  static const nothing = ScheduleDispatch();

  final ScheduledFire? fire;

  /// Entries that were too late (one notification per run).
  final List<ScheduleEntry> missed;

  /// Entries that lost against another start in the same run.
  final List<ScheduleEntry> skipped;

  /// The saved book after the run (null when nothing changed).
  final ScheduleBook? book;

  bool get isEmpty => fire == null && missed.isEmpty && skipped.isEmpty;
}

/// Whether [entry], due at its `next_fire_epoch`, still plays at [now] (shared rules):
/// within 10 min grace, or a programme that is still on air, or a "stop after" that has
/// more than a minute left.
bool scheduleStillWorthFiring(ScheduleEntry entry, int now) {
  final due = entry.nextFireEpoch;
  if (now - due <= scheduleGraceSeconds) return true;
  final p = entry.programme;
  if (p != null && now < p.endAt - 60) return true;
  if (entry.durationMin > 0 && now < due + entry.durationMin * 60 - 60) return true;
  return false;
}

/// Pure decision for a dispatcher run at [now] (no file access).
///
/// Due = enabled with `next_fire_epoch <= now + 30`. At most one entry fires: the one with
/// the latest due time (the most recent intended start), ties within the same minute go to
/// the earliest created; the other due entries that could fire are "skipped". Entries fired
/// within the last 90 s are only advanced (idempotency). One-shots are switched off,
/// repeats advance to their next start after [now].
(ScheduleBook, ScheduleDispatch) planScheduleDispatch(ScheduleBook book, int now, LocalZone zone) {
  if (book.paused) return (book, ScheduleDispatch.nothing);
  final due = [
    for (final e in book.entries)
      if (e.enabled && e.nextFireEpoch > 0 && e.nextFireEpoch <= now + scheduleLookaheadSeconds) e,
  ];
  if (due.isEmpty) return (book, ScheduleDispatch.nothing);

  final verdicts = <String, ScheduleVerdict?>{};
  final candidates = <ScheduleEntry>[];
  for (final e in due) {
    if (e.lastFiredAt > 0 && now - e.lastFiredAt < scheduleRefireGuardSeconds) {
      verdicts[e.id] = null; // just fired: only advance
    } else if (scheduleStillWorthFiring(e, now)) {
      candidates.add(e);
    } else {
      verdicts[e.id] = ScheduleVerdict.missed;
    }
  }
  ScheduleEntry? winner;
  for (final c in candidates) {
    if (winner == null) {
      winner = c;
      continue;
    }
    final cMin = c.nextFireEpoch ~/ 60;
    final wMin = winner.nextFireEpoch ~/ 60;
    if (cMin > wMin || (cMin == wMin && c.createdAt < winner.createdAt)) winner = c;
  }
  for (final c in candidates) {
    verdicts[c.id] = identical(c, winner) ? ScheduleVerdict.fire : ScheduleVerdict.skipped;
  }

  ScheduledFire? fire;
  final missed = <ScheduleEntry>[];
  final skipped = <ScheduleEntry>[];
  final entries = <ScheduleEntry>[];
  for (final e in book.entries) {
    if (!verdicts.containsKey(e.id)) {
      entries.add(e);
      continue;
    }
    final verdict = verdicts[e.id];
    final repeats = e.rule.kind.repeats;
    // from the due time when it lies ahead (fired inside the 30 s lookahead), else from now
    final advanced = repeats ? e.rule.nextAfter(now >= e.nextFireEpoch ? now : e.nextFireEpoch, zone) : 0;
    var updated = e.copyWith(
      enabled: repeats && advanced > 0 ? true : false,
      nextFireEpoch: advanced,
    );
    switch (verdict) {
      case ScheduleVerdict.fire:
        updated = updated.copyWith(lastFiredAt: now, lastStatus: ScheduleStatus.played);
        final stopAt = e.durationMin > 0 ? e.nextFireEpoch + e.durationMin * 60 : 0;
        fire = ScheduledFire(
          entry: updated,
          scheduledAt: e.nextFireEpoch,
          stopAfterSeconds: stopAt > now ? stopAt - now : 0,
        );
      case ScheduleVerdict.missed:
        updated = updated.copyWith(lastStatus: ScheduleStatus.missed);
        missed.add(updated);
      case ScheduleVerdict.skipped:
        updated = updated.copyWith(lastStatus: ScheduleStatus.skipped);
        skipped.add(updated);
      case null:
        break;
    }
    entries.add(updated);
  }
  final next = book.copyWith(entries: entries);
  return (next, ScheduleDispatch(fire: fire, missed: missed, skipped: skipped, book: next));
}

/// One dispatcher run on [store] under its lock: decide, save, return what to do.
/// Cheap when nothing is due (no lock, no write).
ScheduleDispatch runScheduleDispatch(ScheduleStore store) {
  final now = store.clock();
  final peek = store.read();
  if (peek.paused || !peek.entries.any((e) => e.enabled && e.nextFireEpoch > 0 && e.nextFireEpoch <= now + scheduleLookaheadSeconds)) {
    return ScheduleDispatch.nothing;
  }
  var result = ScheduleDispatch.nothing;
  store.update((book) {
    final (next, dispatch) = planScheduleDispatch(book, store.clock(), store.zone);
    result = dispatch;
    return dispatch.book == null ? book : next;
  });
  return result;
}

/// Records the outcome of a fired entry after the stream start (`played` or `error`).
void markScheduleOutcome(ScheduleStore store, String id, ScheduleStatus status) {
  store.update((book) {
    final idx = book.entries.indexWhere((e) => e.id == id);
    if (idx < 0 || book.entries[idx].lastStatus == status) return book;
    return book.copyWith(entries: [...book.entries]..[idx] = book.entries[idx].copyWith(lastStatus: status));
  });
}
