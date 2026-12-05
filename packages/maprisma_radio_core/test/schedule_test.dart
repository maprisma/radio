import 'dart:convert';
import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Central European time with the EU rule (last Sunday of March/October, 01:00 UTC).
class BerlinZone extends LocalZone {
  const BerlinZone();

  static int _lastSunday(int year, int month) {
    final last = DateTime.utc(year, month + 1, 0);
    return last.day - (last.weekday % 7);
  }

  @override
  int offsetSeconds(int epochSeconds) {
    final t = DateTime.fromMillisecondsSinceEpoch(epochSeconds * 1000, isUtc: true);
    final start = DateTime.utc(t.year, 3, _lastSunday(t.year, 3), 1);
    final end = DateTime.utc(t.year, 10, _lastSunday(t.year, 10), 1);
    return !t.isBefore(start) && t.isBefore(end) ? 7200 : 3600;
  }

  @override
  String get name => 'Europe/Berlin';
}

int utc(int y, int m, int d, [int h = 0, int mi = 0, int s = 0]) =>
    DateTime.utc(y, m, d, h, mi, s).millisecondsSinceEpoch ~/ 1000;

RadioStation station(String uuid, {String name = 'Deutschlandfunk'}) => RadioStation(
  uuid: uuid,
  name: name,
  streamUrl: 'https://st01.sslstream.dlf.de/dlf/01/high/aac/stream.aac',
  homepage: 'https://www.deutschlandfunk.de/',
);

void main() {
  const berlin = BerlinZone();

  group('time zone engine', () {
    test('berlin zone switches on the EU dates', () {
      expect(berlin.offsetSeconds(utc(2026, 3, 29, 0, 59)), 3600);
      expect(berlin.offsetSeconds(utc(2026, 3, 29, 1, 0)), 7200);
      expect(berlin.offsetSeconds(utc(2026, 10, 25, 0, 59)), 7200);
      expect(berlin.offsetSeconds(utc(2026, 10, 25, 1, 0)), 3600);
    });

    test('plain wall times', () {
      expect(localWallToEpoch(2026, 12, 3, 16, 35, berlin), utc(2026, 12, 3, 15, 35));
      expect(localWallToEpoch(2026, 7, 1, 7, 0, berlin), utc(2026, 7, 1, 5, 0));
      expect(formatLocalHm(utc(2026, 7, 1, 5, 0), berlin), '07:00');
    });

    test('spring-forward gap gives the first valid minute after', () {
      // 02:30 does not exist on 29 Mar 2026 → 03:00 CEST = 01:00 UTC
      final t = localWallToEpoch(2026, 3, 29, 2, 30, berlin);
      expect(t, utc(2026, 3, 29, 1, 0));
      expect(formatLocalHm(t, berlin), '03:00');
      expect(localWallToEpoch(2026, 3, 29, 2, 0, berlin), utc(2026, 3, 29, 1, 0));
      expect(localWallToEpoch(2026, 3, 29, 3, 0, berlin), utc(2026, 3, 29, 1, 0));
    });

    test('fall-back fold gives the first occurrence', () {
      // 02:30 happens twice on 25 Oct 2026: 00:30 UTC (CEST) and 01:30 UTC (CET)
      expect(localWallToEpoch(2026, 10, 25, 2, 30, berlin), utc(2026, 10, 25, 0, 30));
    });

    test('iso helpers are strict', () {
      expect(formatUtcIso(utc(2026, 12, 3, 15, 35)), '2026-12-03T15:35:00Z');
      expect(parseUtcIso('2026-12-03T15:35:00Z'), utc(2026, 12, 3, 15, 35));
      expect(parseUtcIso('2026-12-03T15:35Z'), utc(2026, 12, 3, 15, 35));
      for (final bad in ['2026-12-03T15:35:00+01:00', '2026-02-31T00:00:00Z', '2026-13-01T00:00:00Z', 'x', 5, null, '1990-01-01T00:00:00Z']) {
        expect(parseUtcIso(bad), isNull, reason: '$bad');
      }
    });
  });

  group('recurrence', () {
    test('daily picks today when still ahead, else tomorrow', () {
      final rule = ScheduleRule.repeating(ScheduleRepeat.daily, 7, 0, zone: berlin);
      expect(rule.nextAfter(utc(2026, 12, 3, 5, 0), berlin), utc(2026, 12, 3, 6, 0));
      expect(rule.nextAfter(utc(2026, 12, 3, 6, 0), berlin), utc(2026, 12, 4, 6, 0));
    });

    test('weekdays, weekends, weekly', () {
      // 2026-12-04 is a Friday
      final weekdays = ScheduleRule.repeating(ScheduleRepeat.weekdays, 6, 30, zone: berlin);
      expect(weekdays.nextAfter(utc(2026, 12, 4, 6, 0), berlin), utc(2026, 12, 7, 5, 30));
      final weekends = ScheduleRule.repeating(ScheduleRepeat.weekends, 9, 0, zone: berlin);
      expect(weekends.nextAfter(utc(2026, 12, 4, 6, 0), berlin), utc(2026, 12, 5, 8, 0));
      final weekly = ScheduleRule.repeating(ScheduleRepeat.weekly, 20, 0, daysOfWeek: [3, 3, 9, 0], zone: berlin);
      expect(weekly.daysOfWeek, [3]);
      expect(weekly.nextAfter(utc(2026, 12, 3, 19, 0), berlin), utc(2026, 12, 9, 19, 0));
      final none = ScheduleRule.repeating(ScheduleRepeat.weekly, 20, 0, zone: berlin);
      expect(none.isValid, isFalse);
      expect(none.nextAfter(utc(2026, 12, 3), berlin), 0);
    });

    test('repeats across DST keep the wall time', () {
      final rule = ScheduleRule.repeating(ScheduleRepeat.daily, 7, 0, zone: berlin);
      expect(rule.nextAfter(utc(2026, 3, 28, 6, 0), berlin), utc(2026, 3, 29, 5, 0));
      expect(rule.nextAfter(utc(2026, 10, 24, 5, 0), berlin), utc(2026, 10, 25, 6, 0));
    });

    test('a repeat inside the gap fires at 03:00, in the fold only once', () {
      final gap = ScheduleRule.repeating(ScheduleRepeat.daily, 2, 30, zone: berlin);
      expect(gap.nextAfter(utc(2026, 3, 28, 12), berlin), utc(2026, 3, 29, 1, 0));
      final fold = ScheduleRule.repeating(ScheduleRepeat.daily, 2, 30, zone: berlin);
      final first = fold.nextAfter(utc(2026, 10, 24, 12), berlin);
      expect(first, utc(2026, 10, 25, 0, 30));
      // after firing the first occurrence the next one is the next day, not the second 02:30
      expect(fold.nextAfter(first, berlin), utc(2026, 10, 26, 1, 30));
    });

    test('once returns its instant', () {
      final rule = ScheduleRule.once(utc(2026, 12, 3, 15, 35), zone: berlin);
      expect(rule.localTime, '16:35');
      expect(rule.nextAfter(utc(2030, 1, 1), berlin), utc(2026, 12, 3, 15, 35));
    });
  });

  group('json', () {
    test('entry round trip matches the shared schema', () {
      final entry = ScheduleEntry(
        id: 'sched-a1b2c3d4e5f6',
        station: station('dlf'),
        rule: ScheduleRule.once(utc(2026, 12, 3, 15, 35), zone: berlin),
        source: ScheduleSource.programme,
        label: 'Forschung aktuell',
        durationMin: 25,
        programme: ProgrammeRef(provider: 'spi', id: 'p1', title: 'Forschung aktuell', startAt: utc(2026, 12, 3, 15, 35), endAt: utc(2026, 12, 3, 16)),
        nextFireEpoch: utc(2026, 12, 3, 15, 35),
        createdAt: 1796212700,
      );
      final json = jsonDecode(jsonEncode(entry.toJson())) as Map<String, dynamic>;
      expect(json['schedule'], {
        'kind': 'once',
        'start_at': '2026-12-03T15:35:00Z',
        'local_time': '16:35',
        'days_of_week': <int>[],
        'timezone': 'Europe/Berlin',
      });
      expect(json['programme']['end_at'], '2026-12-03T16:00:00Z');
      expect(json['last_status'], '');
      final back = ScheduleEntry.fromJson(json)!;
      expect(back.toJson(), entry.toJson());
    });

    test('hostile entries are dropped one by one', () {
      final good = ScheduleEntry(
        id: 'sched-000000000001',
        station: station('a'),
        rule: ScheduleRule.repeating(ScheduleRepeat.daily, 7, 0, zone: berlin),
      ).toJson();
      Map<String, dynamic> mutate(void Function(Map<String, dynamic>) f) {
        final copy = jsonDecode(jsonEncode(good)) as Map<String, dynamic>;
        f(copy);
        return copy;
      }

      final book = ScheduleBook.fromJson({
        'entries': [
          good,
          good, // duplicate id
          mutate((m) => m['id'] = '../../etc'),
          mutate((m) => m['station']['streamUrl'] = 'file:///etc/passwd'),
          mutate((m) => m['station']['streamUrl'] = 'http://127.0.0.1/x'),
          mutate((m) => m['schedule']['kind'] = 'hourly'),
          mutate((m) => m['schedule']['local_time'] = '25:00'),
          mutate((m) => (m..['id'] = 'sched-000000000002')['schedule'] = {'kind': 'weekly', 'local_time': '07:00', 'days_of_week': []}),
          mutate((m) => m['station'] = 'x'),
          mutate((m) => (m..['id'] = 'sched-000000000003')['label'] = 'A\u0000B\n${'x' * 500}'),
          mutate((m) => (m..['id'] = 'sched-000000000004')['duration_min'] = 1e309),
          'garbage',
        ],
      });
      expect(book.entries.map((e) => e.id), ['sched-000000000001', 'sched-000000000003', 'sched-000000000004']);
      expect(book.entries[1].label.length, maxScheduleLabelLength);
      expect(book.entries[1].label.startsWith('A B'), isTrue);
      expect(book.entries[2].durationMin, 0);
    });

    test('caps entries at 100', () {
      final entries = [
        for (var i = 0; i < 150; i++)
          ScheduleEntry(
            id: 'sched-${i.toRadixString(16).padLeft(12, '0')}',
            station: station('s$i'),
            rule: ScheduleRule.repeating(ScheduleRepeat.daily, 7, 0, zone: berlin),
          ).toJson(),
      ];
      expect(ScheduleBook.fromJson({'entries': entries}).entries.length, maxScheduleEntries);
    });
  });

  group('store', () {
    late Directory tmp;
    late int now;
    late ScheduleStore store;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('radio-schedules-');
      now = utc(2026, 12, 3, 12);
      store = ScheduleStore(p.join(tmp.path, 'cfg', 'schedules.json'), zone: berlin, clock: () => now);
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('add, edit, enable, delete with undo; private file', () {
      final daily = store.add(store.draft(station: station('a'), rule: ScheduleRule.repeating(ScheduleRepeat.daily, 7, 0, zone: berlin)));
      expect(daily.nextFireEpoch, utc(2026, 12, 4, 6, 0));
      expect(daily.createdAt, now);
      expect(File(store.filePath).statSync().mode & 0x1ff, 0x180);
      final raw = jsonDecode(File(store.filePath).readAsStringSync()) as Map;
      expect(raw['version'], 1);
      expect(raw['entries'][0]['next_fire_epoch'], utc(2026, 12, 4, 6, 0));

      final edited = store.replace(daily.copyWith(rule: ScheduleRule.repeating(ScheduleRepeat.daily, 13, 0, zone: berlin)))!;
      expect(edited.nextFireEpoch, utc(2026, 12, 4, 12, 0));
      expect(store.setEnabled(daily.id, false)!.nextFireEpoch, 0);
      expect(store.read().pendingAt(now), isEmpty);
      expect(store.setEnabled(daily.id, true)!.nextFireEpoch, greaterThan(now));

      final removed = store.remove(daily.id)!;
      expect(store.read().entries, isEmpty);
      store.restore(removed.$1, removed.$2);
      expect(store.read().entries.single.id, daily.id);
    });

    test('pending, pause and resume', () {
      final once = store.add(store.draft(station: station('a'), rule: ScheduleRule.once(now + 3600, zone: berlin)));
      final daily = store.add(store.draft(station: station('b'), rule: ScheduleRule.repeating(ScheduleRepeat.daily, 14, 0, zone: berlin)));
      expect(store.read().nextPending(now)!.id, once.id);
      expect(store.read().pendingAt(now).length, 2);
      store.setPaused(true);
      expect(store.read().pendingAt(now), isEmpty);
      expect(store.read().earliestFire, 0);
      now += 7200; // both overdue while paused
      store.setPaused(false);
      final book = store.read();
      expect(book.byId(once.id)!.enabled, isFalse);
      expect(book.byId(once.id)!.lastStatus, ScheduleStatus.missed);
      expect(book.byId(daily.id)!.nextFireEpoch, utc(2026, 12, 4, 13, 0));
    });

    test('limits', () {
      for (var i = 0; i < maxScheduleEntries; i++) {
        store.add(store.draft(station: station('s$i'), rule: ScheduleRule.repeating(ScheduleRepeat.daily, 7, 0, zone: berlin)));
      }
      expect(
        () => store.add(store.draft(station: station('x'), rule: ScheduleRule.repeating(ScheduleRepeat.daily, 7, 0, zone: berlin))),
        throwsA(isA<ScheduleLimitException>()),
      );
    });

    test('unsafe files are not read', () {
      Directory(p.dirname(store.filePath)).createSync(recursive: true);
      final real = File(p.join(tmp.path, 'real.json'))
        ..writeAsStringSync(jsonEncode(ScheduleBook(entries: [store.draft(station: station('a'), rule: ScheduleRule.once(now + 60))]).toJson()));
      Link(store.filePath).createSync(real.path);
      expect(store.read().entries, isEmpty);
      Link(store.filePath).deleteSync();
      File(store.filePath).writeAsStringSync('{"entries": [${List.filled(3000, '"${'x' * 100}"').join(',')}]}');
      expect(store.read().entries, isEmpty);
      File(store.filePath).writeAsStringSync('not json');
      expect(store.read(), isA<ScheduleBook>());
    });

    test('conflicts and programme lookup', () {
      final a = store.add(store.draft(station: station('a'), rule: ScheduleRule.once(utc(2026, 12, 3, 15, 0, 10)), programme: ProgrammeRef(provider: 'spi', id: 'x1', title: 'T', startAt: utc(2026, 12, 3, 15), endAt: utc(2026, 12, 3, 16))));
      final b = store.draft(station: station('b'), rule: ScheduleRule.once(utc(2026, 12, 3, 15, 0, 50)));
      expect(store.conflictsWith(b).single.id, a.id);
      expect(store.byProgramme('spi', 'x1')!.id, a.id);
      expect(store.byProgramme('spi', 'x2'), isNull);
      // a switched-off start no longer counts as "scheduled" for its programme
      store.setEnabled(a.id, false);
      expect(store.byProgramme('spi', 'x1'), isNull);
    });

    test('changes "if unchanged" write only what was shown, else nothing (stale)', () {
      final a = store.add(store.draft(station: station('a'), rule: ScheduleRule.repeating(ScheduleRepeat.daily, 7, 0, zone: berlin)));
      final b = store.add(store.draft(station: station('b'), rule: ScheduleRule.repeating(ScheduleRepeat.daily, 9, 0, zone: berlin)));
      final shownA = store.read().byId(a.id)!;
      final later = shownA.copyWith(rule: ScheduleRule.repeating(ScheduleRepeat.daily, 8, 30, zone: berlin));
      expect(store.replaceIfUnchanged(shownA, later).nextFireEpoch, utc(2026, 12, 4, 7, 30));

      // shownA is no longer what is stored: nothing written
      final before = File(store.filePath).readAsStringSync();
      expect(() => store.replaceIfUnchanged(shownA, later.copyWith(durationMin: 5)), throwsA(isA<ScheduleStaleException>()));
      expect(() => store.removeAllIfUnchanged([store.read().byId(b.id)!, shownA]), throwsA(isA<ScheduleStaleException>()));
      expect(File(store.filePath).readAsStringSync(), before);
      expect(store.read().entries, hasLength(2));

      // all as shown: removed in one write, Undo puts them back in order
      final shown = store.read().entries;
      final removed = store.removeAllIfUnchanged(shown);
      expect(store.read().entries, isEmpty);
      for (final x in removed.reversed) {
        store.restore(x.$1, x.$2);
      }
      expect(store.read().entries.map((e) => e.id), [a.id, b.id]);
      // a start that is gone is stale too
      store.remove(b.id);
      expect(() => store.removeAllIfUnchanged(shown), throwsA(isA<ScheduleStaleException>()));
      expect(store.read().entries.single.id, a.id);
    });

    test('compare-and-undo never erases a later edit (HANCORE #16741 port)', () {
      final daily = ScheduleRule.repeating(ScheduleRepeat.daily, 7, 0, zone: berlin);
      String file() => File(store.filePath).readAsStringSync();

      // Undo of an add: deleted only while still exactly as saved
      final added = store.add(store.draft(station: station('a'), rule: daily));
      store.replace(added.copyWith(label: 'user edit', durationMin: 30));
      var before = file();
      expect(() => store.removeAllIfUnchanged([added]), throwsA(isA<ScheduleStaleException>()));
      expect(file(), before);
      expect(store.read().byId(added.id)!.label, 'user edit');

      // Undo of a change: reverted only while still the committed start
      final shown = store.read().byId(added.id)!;
      final committed = store.replaceIfUnchanged(shown, shown.copyWith(durationMin: 45));
      store.replace(committed.copyWith(label: 'later edit'));
      before = file();
      expect(() => store.revertIfUnchanged(shown, committed), throwsA(isA<ScheduleStaleException>()));
      expect(file(), before);
      expect((store.read().byId(added.id)!.label, store.read().byId(added.id)!.durationMin), ('later edit', 45));
      // a mismatched id is stale too
      final other = store.add(store.draft(station: station('b', name: 'WDR 5'), rule: daily));
      expect(() => store.revertIfUnchanged(shown, other), throwsA(isA<ScheduleStaleException>()));
      // unchanged since: the start before the change comes back at its place
      final current = store.read().byId(added.id)!;
      final changed = store.replaceIfUnchanged(current, current.copyWith(durationMin: 5));
      expect(store.revertIfUnchanged(current, changed).durationMin, 45);
      expect(store.read().entries.map((e) => e.id), [added.id, other.id]);
      // deleted since: stale, nothing written
      final gone = store.read().byId(other.id)!;
      final goneChanged = store.replaceIfUnchanged(gone, gone.copyWith(durationMin: 10));
      store.remove(other.id);
      before = file();
      expect(() => store.revertIfUnchanged(gone, goneChanged), throwsA(isA<ScheduleStaleException>()));
      expect(file(), before);
      store.restore(1, gone);

      // Undo of a deletion: all or nothing, an id stored again is never overwritten
      final removed = store.removeAllIfUnchanged(store.read().entries);
      expect(store.read().entries, isEmpty);
      final recreated = store.add(
        removed.first.$2.copyWith(station: station('c', name: 'SWR 2'), label: 'recreated'),
      );
      before = file();
      expect(() => store.restoreAllIfAbsent(removed), throwsA(isA<ScheduleStaleException>()));
      expect(file(), before);
      expect(store.read().entries.single.label, 'recreated');
      // absent again: the whole batch comes back in order
      store.remove(recreated.id);
      store.restoreAllIfAbsent(removed);
      expect(store.read().entries.map((e) => e.id), [added.id, other.id]);
      // duplicate ids in one batch are refused
      expect(
        () => store.restoreAllIfAbsent([removed.first, removed.first]),
        throwsA(isA<ScheduleStaleException>()),
      );
    });
  });

  group('dispatcher', () {
    ScheduleEntry entry(String id, int next, {ScheduleRule? rule, int created = 1, int duration = 0, ProgrammeRef? programme, int lastFired = 0}) => ScheduleEntry(
      id: id,
      station: station('st-$id'),
      rule: rule ?? ScheduleRule.once(next),
      nextFireEpoch: next,
      createdAt: created,
      durationMin: duration,
      programme: programme,
      lastFiredAt: lastFired,
    );

    final t0 = utc(2026, 12, 3, 6, 0);

    test('fires within grace and switches one-shots off', () {
      final book = ScheduleBook(entries: [entry('sched-00000000000a', t0)]);
      final (next, d) = planScheduleDispatch(book, t0 + 599, berlin);
      expect(d.fire!.entry.id, 'sched-00000000000a');
      expect(d.fire!.scheduledAt, t0);
      expect(next.entries.single.enabled, isFalse);
      expect(next.entries.single.nextFireEpoch, 0);
      expect(next.entries.single.lastStatus, ScheduleStatus.played);
      expect(next.entries.single.lastFiredAt, t0 + 599);
    });

    test('nothing due, look-ahead and paused', () {
      final book = ScheduleBook(entries: [entry('sched-00000000000a', t0)]);
      expect(planScheduleDispatch(book, t0 - 31, berlin).$2.isEmpty, isTrue);
      expect(planScheduleDispatch(book, t0 - 30, berlin).$2.fire, isNotNull);
      expect(planScheduleDispatch(book.copyWith(paused: true), t0, berlin).$2.isEmpty, isTrue);
    });

    test('missed after grace unless a programme or a stop-after still runs', () {
      final late = t0 + 601;
      expect(planScheduleDispatch(ScheduleBook(entries: [entry('sched-00000000000a', t0)]), late, berlin).$2.missed.single.lastStatus, ScheduleStatus.missed);
      final prog = ProgrammeRef(provider: 'spi', id: '1', title: 'Show', startAt: t0, endAt: t0 + 3600);
      expect(planScheduleDispatch(ScheduleBook(entries: [entry('sched-00000000000a', t0, programme: prog)]), t0 + 3539, berlin).$2.fire, isNotNull);
      expect(planScheduleDispatch(ScheduleBook(entries: [entry('sched-00000000000a', t0, programme: prog)]), t0 + 3541, berlin).$2.missed, hasLength(1));
      final dur = planScheduleDispatch(ScheduleBook(entries: [entry('sched-00000000000a', t0, duration: 60)]), t0 + 1800, berlin).$2;
      expect(dur.fire!.stopAfterSeconds, 1800);
      expect(planScheduleDispatch(ScheduleBook(entries: [entry('sched-00000000000a', t0, duration: 60)]), t0 + 3541, berlin).$2.missed, hasLength(1));
    });

    test('same minute: earliest created wins, the other is skipped', () {
      final book = ScheduleBook(entries: [
        entry('sched-00000000000a', t0 + 20, created: 50),
        entry('sched-00000000000b', t0 + 10, created: 10),
      ]);
      final d = planScheduleDispatch(book, t0 + 25, berlin).$2;
      expect(d.fire!.entry.id, 'sched-00000000000b');
      expect(d.skipped.single.id, 'sched-00000000000a');
      expect(d.skipped.single.lastStatus, ScheduleStatus.skipped);
    });

    test('repeats advance; recent fire is not repeated', () {
      final daily = ScheduleRule.repeating(ScheduleRepeat.daily, 7, 0, zone: berlin);
      final book = ScheduleBook(entries: [entry('sched-00000000000a', t0, rule: daily)]);
      final (next, d) = planScheduleDispatch(book, t0 + 5, berlin);
      expect(d.fire, isNotNull);
      expect(next.entries.single.enabled, isTrue);
      expect(next.entries.single.nextFireEpoch, t0 + 86400);
      final again = ScheduleBook(entries: [entry('sched-00000000000a', t0, rule: daily, lastFired: t0 - 30)]);
      final (n2, d2) = planScheduleDispatch(again, t0 + 5, berlin);
      expect(d2.isEmpty, isTrue);
      expect(n2.entries.single.nextFireEpoch, t0 + 86400);
    });

    test('a repeat fired inside the 30 s lookahead advances to the next day', () {
      final daily = ScheduleRule.repeating(ScheduleRepeat.daily, 7, 0, zone: berlin);
      final book = ScheduleBook(entries: [entry('sched-00000000000a', t0, rule: daily)]);
      final (next, d) = planScheduleDispatch(book, t0 - 15, berlin);
      expect(d.fire, isNotNull);
      expect(next.entries.single.nextFireEpoch, t0 + 86400);
      // and the next run, after the start time, has nothing to do
      expect(planScheduleDispatch(next, t0 + 100, berlin).$2.isEmpty, isTrue);
    });

    test('runs against the store under the lock', () {
      final tmp = Directory.systemTemp.createTempSync('radio-dispatch-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      var now = t0 - 3600;
      final store = ScheduleStore(p.join(tmp.path, 'schedules.json'), zone: berlin, clock: () => now);
      final e = store.add(store.draft(station: station('a'), rule: ScheduleRule.once(t0)));
      expect(runScheduleDispatch(store).isEmpty, isTrue);
      now = t0 + 3;
      final d = runScheduleDispatch(store);
      expect(d.fire!.entry.id, e.id);
      expect(runScheduleDispatch(store).isEmpty, isTrue);
      markScheduleOutcome(store, e.id, ScheduleStatus.error);
      expect(store.read().byId(e.id)!.lastStatus, ScheduleStatus.error);
    });
  });

  group('systemd timer', () {
    late Directory tmp;
    late List<List<String>> calls;
    late ScheduleTimerSync sync;
    final now = utc(2026, 12, 3, 12);

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('radio-units-');
      calls = [];
      sync = ScheduleTimerSync(
        unitDir: p.join(tmp.path, 'systemd', 'user'),
        executable: '/opt/maprisma-radio/maprisma-radio',
        runner: (args) async {
          calls.add(args);
          return 0;
        },
        clock: () => now,
      );
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    ScheduleBook bookWith(int next, {bool enabled = true, bool paused = false}) => ScheduleBook(
      paused: paused,
      entries: [
        ScheduleEntry(id: 'sched-00000000000a', station: station('a'), rule: ScheduleRule.once(next), nextFireEpoch: enabled ? next : 0, enabled: enabled),
      ],
    );

    test('writes static service and earliest timer, then removes them', () async {
      await sync.sync(bookWith(utc(2026, 12, 3, 15, 35)));
      final service = File(sync.servicePath).readAsStringSync();
      expect(service, contains('ExecStart=/opt/maprisma-radio/maprisma-radio --control run-scheduled\n'));
      expect(service, contains('ConditionPathExists=/opt/maprisma-radio/maprisma-radio\n'));
      expect(service, contains('Requisite=graphical-session.target\n'));
      expect(service, contains('Type=simple\n'));
      expect(service, isNot(contains('Deutschlandfunk')));
      final timer = File(sync.timerPath).readAsStringSync();
      expect(timer, contains('OnCalendar=2026-12-03 15:35:00 UTC\n'));
      expect(timer, contains('Persistent=true\n'));
      expect(timer, contains('AccuracySec=1s\n'));
      expect(timer, contains('WantedBy=timers.target\n'));
      expect(File(sync.timerPath).statSync().mode & 0x1ff, 0x180);
      expect(calls, [
        ['daemon-reload'],
        ['enable', scheduleTimerName],
        ['restart', scheduleTimerName],
      ]);

      calls.clear();
      await sync.sync(bookWith(utc(2026, 12, 3, 15, 35)));
      // 0.9.11: unchanged units only check that the timer is enabled and active
      expect(calls, [
        ['is-enabled', '--quiet', scheduleTimerName],
        ['is-active', '--quiet', scheduleTimerName],
      ], reason: 'unchanged units are not activated again while the timer runs');
      calls.clear();
      await sync.sync(bookWith(utc(2026, 12, 3, 15, 35)), force: true);
      expect(calls, hasLength(3));

      calls.clear();
      await sync.sync(bookWith(utc(2026, 12, 3, 15, 35), paused: true));
      expect(calls, [
        ['disable', '--now', scheduleTimerName],
        ['daemon-reload'],
      ]);
      expect(File(sync.timerPath).existsSync(), isFalse);
      expect(File(sync.servicePath).existsSync(), isFalse);
      calls.clear();
      await sync.sync(ScheduleBook.empty);
      expect(calls, isEmpty);
    });

    test('overdue start is armed right away', () async {
      await sync.sync(bookWith(now - 100));
      expect(File(sync.timerPath).readAsStringSync(), contains('OnCalendar=${ScheduleTimerSync.calendarFor(now + 2)}'));
    });

    test('refuses unsafe executable paths', () async {
      for (final bad in ['relative/maprisma-radio', '/a b/maprisma-radio', '/x/../maprisma-radio', '/x/"y"', '/x/\$HOME', '/x/%h', '/x\nExecStart=/bin/sh']) {
        expect(isSafeUnitExecPath(bad), isFalse, reason: bad);
      }
      expect(isSafeUnitExecPath('/home/u/.local/share/maprisma-radio/app/maprisma-radio'), isTrue);
      final unsafe = ScheduleTimerSync(unitDir: sync.unitDir, executable: '/a b/maprisma-radio', runner: (a) async => 0);
      await unsafe.sync(bookWith(utc(2026, 12, 3, 15, 35)));
      expect(File(sync.servicePath).existsSync(), isFalse);
      expect(installedRadioExecutable('/usr/bin/dart'), isNull);
    });

    test('confirms ownership before modifying or removing unit files', () async {
      Directory(sync.unitDir).createSync(recursive: true);
      final target = bookWith(utc(2026, 12, 3, 15, 35));

      // Foreign regular service unit is never overwritten or removed
      File(sync.servicePath).writeAsStringSync('[Unit]\nDescription=User custom service\n');
      expect(await sync.sync(target), ScheduleTimerSyncOutcome.conflict);
      expect(await sync.sync(ScheduleBook.empty), ScheduleTimerSyncOutcome.conflict);
      expect(File(sync.servicePath).readAsStringSync(), '[Unit]\nDescription=User custom service\n');
      expect(File(sync.timerPath).existsSync(), isFalse);
      expect(calls, isEmpty);

      // Symlink at timer path is never followed, unlinked, or overwritten
      File(sync.servicePath).deleteSync();
      final victim = File('${tmp.path}/victim.txt')..writeAsStringSync('keep');
      Link(sync.timerPath).createSync(victim.path);
      expect(await sync.sync(target), ScheduleTimerSyncOutcome.conflict);
      expect(await sync.sync(ScheduleBook.empty), ScheduleTimerSyncOutcome.conflict);
      expect(Link(sync.timerPath).existsSync(), isTrue);
      expect(victim.readAsStringSync(), 'keep');
      expect(File(sync.servicePath).existsSync(), isFalse);
      expect(calls, isEmpty);
      Link(sync.timerPath).deleteSync();

      // Directory at timer path is refused safely
      Directory(sync.timerPath).createSync();
      expect(await sync.sync(target), ScheduleTimerSyncOutcome.conflict);
      expect(await sync.sync(ScheduleBook.empty), ScheduleTimerSyncOutcome.conflict);
      expect(Directory(sync.timerPath).existsSync(), isTrue);
      expect(calls, isEmpty);
      Directory(sync.timerPath).deleteSync();

      // Legacy 0.9.0-0.9.3 unit files are recognized as owned, upgraded, and cleanly removed
      File(sync.servicePath).writeAsStringSync(
        '[Unit]\n'
        'Description=Maprisma Radio scheduled start\n'
        'Documentation=https://github.com/maprisma/radio\n'
        'ConditionPathExists=/home/u/.local/share/maprisma-radio/app/maprisma-radio\n'
        '\n'
        '[Service]\n'
        'Type=simple\n'
        'ExecStart=/home/u/.local/share/maprisma-radio/app/maprisma-radio --control run-scheduled\n',
      );
      File(sync.timerPath).writeAsStringSync(
        '[Unit]\n'
        'Description=Maprisma Radio scheduled start timer\n'
        '\n'
        '[Timer]\n'
        'OnCalendar=2026-12-03 15:00:00 UTC\n'
        'AccuracySec=1s\n'
        'Persistent=true\n'
        '\n'
        '[Install]\n'
        'WantedBy=timers.target\n',
      );
      expect(await sync.sync(target), ScheduleTimerSyncOutcome.armed);
      expect(File(sync.servicePath).readAsStringSync(), startsWith(scheduleServiceMarker));
      expect(File(sync.timerPath).readAsStringSync(), startsWith(scheduleTimerMarker));
      calls.clear();
      expect(await sync.sync(ScheduleBook.empty), ScheduleTimerSyncOutcome.removed);
      expect(File(sync.servicePath).existsSync(), isFalse);
      expect(File(sync.timerPath).existsSync(), isFalse);
    });
  });

  test('notification body is escaped', () {
    expect(escapeNotificationMarkup('<b>A & B</b>'), '&lt;b&gt;A &amp; B&lt;/b&gt;');
  });
}
