# Deterministic DE + EN rule parser (fallback for the AI intent pass)

Shared by Earth Radio Map and Maprisma Radio (SPEC §7). The parser turns a request into the
same object as `intent_schema.json`, then the resolver turns relative words into absolute
local dates/times. `intent_corpus.json` is the test corpus for both steps: every case must
resolve to `expect` (see the corpus `_doc` for the comparison rules).

Inputs: `text`, `now` (aware datetime), `tz` (IANA zone). Everything is computed in `tz`
wall-clock time except relative offsets ("in 20 minutes"), which are added in UTC.

## 0. Normalisation

1. Lower-case, Unicode NFC. Keep a copy with umlauts folded (ä→ae, ö→oe, ü→ue, ß→ss) and
   match every German word below in both spellings (`übermorgen` / `uebermorgen`).
2. Replace `‑ – —` with `-`; collapse whitespace; strip `? ! , ;` (keep `:` `.` inside numbers).
3. Number words → digits before matching (both languages, 0–24; also 30, 40, 45, 50, 60, 90):
   - DE: null 0, ein/eins/eine/einer/einem/einen 1, zwei 2, drei 3, vier 4, fünf 5, sechs 6,
     sieben 7, acht 8, neun 9, zehn 10, elf 11, zwölf 12, dreizehn 13, vierzehn 14,
     fünfzehn 15, sechzehn 16, siebzehn 17, achtzehn 18, neunzehn 19, zwanzig 20,
     einundzwanzig 21, zweiundzwanzig 22, dreiundzwanzig 23, vierundzwanzig 24,
     dreißig/dreissig 30, vierzig 40, fünfundvierzig 45, fünfzig 50, sechzig 60, neunzig 90.
   - EN: zero 0, one/a/an 1 (only before a unit: "an hour", "a minute"), two … twelve,
     thirteen … nineteen, twenty, twenty-one … twenty-four, thirty, forty, forty-five, fifty,
     sixty, ninety.
   - `einer Stunde`, `eine Stunde`, `an hour`, `one hour` → 1 Stunde/hour.
   - `halbe Stunde` / `half an hour` / `half hour` → 30 min; `anderthalb` / `eineinhalb` /
     `one and a half` + Stunden/hours → 90 min; `dreiviertel Stunde` → 45 min;
     `viertel Stunde` / `quarter of an hour` → 15 min.

## 1. Intent (first rule that fires)

| intent | DE triggers | EN triggers |
|---|---|---|
| list_schedules | zeig/zeige/liste … (meine) (geplanten) starts/termine/zeitpläne; welche starts; was ist geplant | show/list my (scheduled) starts/schedules; what's scheduled |
| delete_schedule | lösch/lösche/entfern/entferne/streich/streiche … start/termin | delete/remove/cancel … start/schedule |
| modify_schedule | änder/ändere/verschieb/verschiebe/mach … start … (auf/zu); start … stoppen nach | change/move/reschedule/make … start … (to); let … start stop after |
| schedule_start | starte/start/spiel/spiele/einschalten/schalte … ein/weck mich/plane/nimm … auf (with a time or repeat word, §3–§6) ; a time + a station and no question word | start/play/wake me/schedule/turn on (with a time or repeat word) |
| search_programmes | was läuft/kommt; was gibt es; gibt es …; programm; sendung(en); sendet; wann kommt | what's on; programme(s)/program(s); show(s) about; any …; when is |
| unclear | everything else (weather, jokes, facts, station discovery) | |

A request that names a station and a time/repeat but no verb is `schedule_start`
("Viertel nach acht Bayern 2 starten", "Dreiviertel acht morgen Deutschlandfunk").
Genre or topic words alone with a day/range ("Jazz am Wochenende") are `search_programmes`.
A search trigger only counts when the text also has a known station, a day/time word or a
genre word (§8); otherwise the result is `unclear` ("Welche Radiosender gibt es in Kanada?").

## 2. Stations

Match the longest known station alias (favorites + registry names, normalized as in
`programme_sources.json` → `matching.2_name`) that occurs as a whole-word span in the text.
Several different stations for the same span (e.g. "Radio 3" → BBC Radio 3, rbb radio3) →
ambiguous: return all candidates, the UI shows chips. Unknown names after "start/spiel/play"
(capitalised span up to the next time word) are returned as plain text (`station_keys: []`).

## 3. Days

| words | resolves to |
|---|---|
| heute, today | today |
| morgen (not "morgens"; not "morgen früh" → see day parts), tomorrow | today + 1 |
| übermorgen, day after tomorrow | today + 2 |
| Montag … Sonntag, am Montag, montags*, (on) Monday … Sunday, Mondays* | next occurrence of that weekday; today counts only while the asked time (or the end of the asked window) is still ahead, else today + 7 |
| nächsten Montag, next Monday, nächste Woche Montag | same as the bare weekday, except "nächste Woche <Tag>" = that weekday inside next week |
| diese Woche, this week | today .. Sunday of this week |
| nächste Woche, next week | next Monday .. the Sunday after (Mon–Sun) |
| am Wochenende, dieses Wochenende, this weekend, at the weekend, on the weekend | Saturday .. Sunday of this week (if today is Sat/Sun: today .. Sunday) |
| nächstes Wochenende, next weekend | the weekend after "this weekend" |
| in den nächsten N Tagen, (in) the next N days | today .. today + N − 1 |
| in N Tagen, in N days | today + N |
| (no day word) search | day_from = day_to = null (app: today for a station listing, cached range for topic search) |
| (no day word) start | from the time rule (§4: next future occurrence) |

`*` plural weekday forms (montags, Mondays, samstags und sonntags) are repeat words (§6).

Single day: `day_from = day_to`. Range: first and last day. A night window (§5) ends on the
next day: `day_to = day_from + 1`.

## 4. Clock times

Recognise, in this order (minutes default to 00):

1. `H:MM`, `H.MM` (with or without "Uhr"), `HhMM`, `H Uhr MM` ("19 Uhr 30"), `H Uhr` → H:MM.
2. German half/quarter (H = the next full hour as said):
   - `halb H` → (H−1):30 ("halb sieben" = 06:30)
   - `viertel nach H` → H:15; `viertel H` (east German) → (H−1):15
   - `viertel vor H` → (H−1):45; `dreiviertel H` → (H−1):45
   - `H Uhr dreißig` → H:30
3. English: `half past H` → H:30; `quarter past H` → H:15; `quarter to H` → (H−1):45;
   `H o'clock` → H:00.
4. am/pm: `H am` → H (12 am = 00); `H pm` → H+12 (12 pm = 12).
   Day-part qualifiers act like pm for H 1–11: abends, nachmittags, heute Abend, in the
   evening, tonight, nachts (H 8–11 only) → H+12. morgens, früh, vormittags, in the morning
   → H stays.
5. mittags / noon / midday → 12:00; Mitternacht / midnight → 00:00 (next day if no day word).
6. `um H` / `at H` without minutes and without qualifier → H:00 in 24-hour reading (7 → 07:00,
   19 → 19:00).

Resolution of a start time (schedule_start, delete/modify use the value as said):

- No day word: the next future occurrence of that wall-clock time (if today's has passed or
  is less than 1 minute ahead → tomorrow). "um 7" at 14:10 → tomorrow 07:00.
- Explicit "heute/today" and a bare H (1–11, no am/pm/qualifier) that has passed → H+12 if
  that is still ahead, and mark `time_from` as **assumed**. Still past → validation error
  ("time is in the past"), open the editor.
- Explicit future day word → that day at that time.
- Relative: `in N Minuten/min/minutes`, `in N Stunden/hours`, `in einer Stunde`, `in an hour`,
  `in einer halben Stunde` → now + delta computed in UTC, then converted to local
  `day_from/time_from` (this crosses DST correctly).

## 5. Day parts (search windows)

| words | time_from | time_to |
|---|---|---|
| morgens, früh, morgen früh (= tomorrow + morning), vormittags, morning | 05:00 | 12:00 |
| mittags, noon, midday | 12:00 | 14:00 |
| nachmittags, heute Nachmittag, afternoon | 12:00 | 18:00 |
| abends, heute Abend, Abend, evening, tonight | 18:00 | 23:00 |
| nachts, heute Nacht, in der Nacht, night, overnight | 22:00 | 05:00 (next day) |
| zwischen A und B, between A and B, von A bis B, from A to B | A | B (B after A, see §7) |

"tonight" is the evening window (18–23); use the night window only for night/Nacht words.

## 6. Repeats

| words | repeat | weekdays | first occurrence (day_from) |
|---|---|---|---|
| täglich, jeden Tag, every day, daily | daily | null | next future occurrence of the time |
| werktags, jeden Werktag, Montag bis Freitag, every weekday, weekdays, Monday to Friday | weekdays | null | next Mon–Fri date whose time is still ahead |
| am Wochenende jeweils/jedes Wochenende/samstags und sonntags/every weekend/weekends/Saturdays and Sundays | weekends | null | next Sat/Sun |
| jeden Montag (und Mittwoch), montags, every Monday (and Wednesday), on Mondays | weekly | ["mon", "wed"] in Mon→Sun order | earliest next listed day whose time is ahead |
| (nothing) | once | null | — |

Repeating starts: `day_from` = first occurrence, `day_to` = null, `time_from` = the wall-clock
time that is stored as `local_time` (it stays e.g. "02:30" even when the first fire is moved
by a DST gap). Once: `day_from = day_to`.

## 7. Duration and stop time

| words | duration_min |
|---|---|
| für/for N Minuten/min/minutes | N |
| für/for N Stunden/hours, N Stunden lang, eine Stunde lang | 60·N |
| für eine halbe Stunde / for half an hour | 30 |
| für anderthalb/eineinhalb Stunden / for an hour and a half | 90 |
| bis H, bis H:MM, until H, till H | end time; duration = end − start |
| (nothing) | null = keep playing (`duration_min` 0 in schedules.json) |

- Stop time with a bare hour 1–12: the first of H:MM and (H+12):MM that is after the start.
- Stop time earlier than start → next day (adds 24 h). Duration > 720 → validation error.
- When duration and start are known, `time_to` = start + duration (wall clock, mod 24 h).
- Search windows never set `duration_min`.

## 8. Keywords and genres (search_programmes only)

Keywords: content words left after removing station names, time/day words, verbs and stop
words (DE: was, läuft, kommt, gibt, es, im, auf, am, zum, der, die, das, ein, eine, mit,
über, von, und, oder, sendung(en), programm(e), heute, …; EN: what, on, is, are, any, the,
a, about, show(s), programme(s), program(s), …). Compound German nouns ending in
-sendung(en)/-programm(e)/-sendungen are cut to the stem ("Wissenschaftssendungen" →
"Wissenschaft"). Add the other language's equivalent when known (Wissenschaft ↔ science).
At most 8.

Genres: map keywords with `programme_sources.json` → `genre_map.label_keywords`
(stem match, accent-folded). "Klassik" → classical, "Hörspiel"/"Krimi" → drama,
"Kinder…" → children, "football"/"Fußball" → sport, "Konzert" → classical.

## 9. Defaults and validation

- Every field not said → null. Never invent stations, programmes or dates.
- `unclear` → every other field null (even if a day word occurs: "Wie wird das Wetter morgen?").
- Range sanity: `day_to` ≥ `day_from`; ranges longer than 14 days are clamped to 14 (search
  data reaches at most 7 days anyway).
- Times: HH 00–23, MM 00–59. "24 Uhr" = 00:00 of the next day.
- DST (SPEC §2): a start in the spring-forward gap fires at the first valid minute after it
  (02:30 on 2027-03-28 Europe/Berlin → 03:00 CEST = 01:00Z); a start in the fall-back fold
  uses the first occurrence (02:30 on 2026-10-25 → +02:00 = 00:30Z).
- Cross-check: run the rule parser on the AI's `when_text`; if its resolved
  day_from/time_from differ from the AI result, keep the AI result and mark the card
  field "assumed".
