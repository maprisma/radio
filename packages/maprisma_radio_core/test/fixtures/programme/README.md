# Programme-guide fixtures

All "real" fixtures were fetched on **2026-12-02** (12:15–13:30 UTC; the Phase 2 files
`spi_PI_sr_*`, `abc_au_*`, `npr_composer_*` 14:00–15:15 UTC) with a generic user agent
(`RadioApp/1.0 (programme guide)`), no key, no login. They are trimmed copies: whole
`<programme>` / `<service>` elements or JSON array items were removed, everything that is
left is byte-for-byte as served (namespaces, CDATA, attribute order, whitespace, HTML inside
text fields). Use them for parser/mapper tests; never for network tests.

Target type (SPEC §6):
`ProgrammeItem {id, station_uuid, start_utc, end_utc, title, subtitle, description(≤600), genres[], provider}`
(`station_uuid` = the radio-browser station the guide was resolved for; `provider` = the
registry provider id, e.g. `ard_spi`, `bbc_rms`).

General rules for every provider:

- Convert every instant to UTC at parse time (`start_utc`, `end_utc` as aware UTC); display in
  the user's zone. Never compute from the file date alone.
- Remote text is plain text: strip tags, decode entities once, collapse whitespace but keep
  single line breaks, drop control characters, cap description at 600 chars, title/subtitle
  at 200. Never render it as markup.
- Drop items with an unparsable start, `end <= start`, or a duration > 24 h.
- Sort by start; dedupe by `id` (several providers return overlapping files).
- Items spanning midnight belong to the file of the day they start on. To show a local
  calendar day D, fetch D−1 and D (and D+1 for the late evening of providers whose file
  day is not the local day) and filter by overlap with [D 00:00, D+1 00:00) local.
- Missing end: use the next item's start; for the last item use the file's scope end
  (SPI `scope@stopTime`) or drop it.

## 1. RadioDNS SPI (ETSI TS 102 818) — `spi_*`

| file | source URL | notes |
|---|---|---|
| `spi_SI_dlr.xml` | https://rdns.deutschlandradio.de/radiodns/spi/3.1/SI.xml | 2 of 4 services kept (Dlf, Dlf Kultur). Namespace `http://www.worlddab.org/schemas/spi/31`. **No `terms` attribute.** |
| `spi_SI_ard_wdr.xml` | https://dewdr.radiodns.ard.de/radiodns/spi/3.1/SI.xml | 1LIVE + WDR 5 kept. `serviceIdentifier="ebu410dewdr"`, http (not https) bearers. **No `terms`.** |
| `spi_SI_npo.xml` | https://npo.radiodns.metadata.radio/radiodns/spi/3.1/SI.xml | single-line XML, namespace `http://www.worlddab.org/schemas/spi` (v3.4, **no `/31`**). Kept NPO Radio 1, Soul & Jazz, Politiek & Nieuws — the last two share the same stream bearers (radio6-bb-*). |
| `spi_PI_dlf_20261202.xml` | https://rdns.deutschlandradio.de/radiodns/spi/3.1/dab/de0/10bc/d210/0/20261202_PI.xml | 6 of 34 programmes. TVA genres (`ContentCS:2002`) with German labels in CDATA, rundown text with line breaks in the night item, truncated `mediumName` ("Informationen am") → use `longName`. Day ends 23:59 (1-min gap to the next file). |
| `spi_PI_ard_wdr5_20261202.xml` | https://dewdr.radiodns.ard.de/radiodns/spi/3.1/id/dewdr.radiodns.ard.de/ebu410dewdr/20261202_PI.xml | answered **301 → https://dewdr.radiodns.ard.de/storage/dewdr_ebu410dewdr_2026-12-02_PI.xml** (same host). 5 of 27 programmes. `actualTime`/`actualDuration` beside `time`/`duration`; last item 22:03 `PT7H57M` spans midnight, the next file starts at 06:00. `scope` lists DAB and http `serviceScope`. No genres. |
| `spi_PI_npo_radio1_20261203.xml` | https://npo.radiodns.metadata.radio/radiodns/spi/3.1/id/npo.radiodns.metadata.radio/nporadio1/20261203_PI.xml | 4 of 16. Single-line XML; `scope` 01:00–01:00 local; last item starts exactly at `stopTime` (belongs to the next file too → dedupe); `duration="PT1H0M0S"` form; `recommendation`/`broadcast` attributes; `credits`. |
| `spi_PI_global_classicfm_20261203.xml` | https://epg.musicradio.com/radiodns/spi/3.1/id/rdns.musicradio.com/classicfm/20261203_PI.xml | 3 of 11. `scope` 22:00 UTC the day before → 01:00 UTC the day after (overlaps neighbour files); `memberOf`, `link`, `multimedia` with http URLs (ignore). |
| `spi_PI_sr_p1_20261203.xml` | https://spi.playsr.com/radiodns/spi/3.1/132/20261203_PI.xml | Sveriges Radio P1, 5 of 97. **Non-standard PI path** `/<serviceIdentifier>/<date>_PI.xml` (comes from the registry's `pi_url`, never build it). Namespace `http://www.worlddab.org/schemas/spi/33` (third variant). `scope` is the **UTC** day 00:00Z–23:59Z, programmes are **not sorted** (file starts with 23:00Z, then 00:00Z of the next day). `time` in `Z`. Images via http `multimedia`. No genres. |
| `spi_PI_wrong_root_bauer.xml` | https://listenapi.planetradio.co.uk/radiodns/spi/3.1/dab/ce1/c181/c1c0/0/20261203_PI.xml (the `id/planetradio.co.uk/abr/…` and `abr/…` forms gave the identical body) | Bauer answers **every** PI URL with HTTP 200 and its SI document (root `serviceInformation`). Trimmed to one service. Parser must require root local name `epg` and otherwise return "no data". |

Mapping (SPI PI → ProgrammeItem):

| ProgrammeItem | SPI source |
|---|---|
| id | `programme/@id` (crid) + `@` + start_utc (crids are reused by some providers across days); fallback `@shortId` |
| start_utc | `programme/location/time/@time` (ISO 8601 with offset; use the first `<time>`; prefer `time` over `actualTime` for the guide) |
| end_utc | start + `@duration` (ISO 8601 duration: `PT5M`, `PT3H45M`, `PT1H0M0S`); missing → next start / scope stopTime |
| title | `longName` → `mediumName` → `shortName` (prefer `xml:lang` = UI language, else first) |
| subtitle | `mediumName` when it differs from the chosen title and is not a prefix of it; else null |
| description | `mediaDescription/longDescription` → `shortDescription` (CDATA, may contain line breaks and "[...]" truncation) |
| genres | each `genre/@href` `urn:tva:metadata:cs:ContentCS:<year>:<code>` → `genre_map.tva_content_cs` (longest prefix); plus the element text via `genre_map.label_keywords` |
| provider | registry provider id (`dlr_spi`, `ard_spi`, `global_spi`, `npo_spi`, `sr_spi`) |

SPI quirks: match elements by local name (three namespaces in the wild: `…/spi/31`, `…/spi` and `…/spi/33`);
expect CDATA; `xml:lang` on names; `programme` without `genre` is normal; empty schedule (NPO
Soul & Jazz returned `<epg>` with 0 programmes) = "no guide today"; 404 bodies are HTML **with a
DOCTYPE** (see `not_found_html_with_doctype.html`, DLR) or S3 XML errors (ARD/Global) — check
the HTTP status before parsing, because the safe XML parser refuses DOCTYPE.

## 2. BBC RMS — `bbc_rms_radio4_20261202.json`

Source: https://rms.api.bbc.co.uk/v2/broadcasts/schedules/bbc_radio_fourfm/2026-12-02 (4 of 39
items kept: first item that starts the evening before, one with `playable_item: null`, one evening
item, the last item). The `{date}` is the UK calendar day; dates outside −30…+7 days answer HTTP 400
with an `ErrorResponse` JSON.

| ProgrammeItem | RMS source |
|---|---|
| id | `data[].id` (broadcast pid, e.g. `p0pm4cfn`) |
| start_utc / end_utc | `start` / `end` (UTC, `Z`) — or `start` + `duration` seconds |
| title | `titles.primary` |
| subtitle | `titles.secondary` unless it is just a date (`^\d{2}/\d{2}/\d{4}( \d{2}:\d{2} \w+)?$`, e.g. "01/12/2026", "03/12/2026 01:30 GMT"); then `titles.tertiary` if non-empty; else null |
| description | `synopses.medium` → `synopses.short` → `synopses.long` (often null) |
| genres | none in the payload → derive from title/description keywords only |
| provider | `bbc_rms` |

Quirks: the first item of a day starts on the previous day (23:30Z here); `playable_item` and
`container` may be null; `image_url` has `{recipe}` placeholders (ignore); large payloads
(Radio 4 ≈ 130 KB/day, World Service ≈ 150 KB) — keep a 1 MiB cap.

## 3. ORF audioapi — `orf_audioapi_oe1_20261203.json`

Source: https://audioapi.orf.at/oe1/api/json/4.0/broadcasts/20261203 (5 of 52 items). The
path `…/oe1/json/4.0/broadcasts` (no `/api/`) is an alias; `…/broadcasts` without a date returns
the **past** 8 days grouped by day; the per-day path returns a flat array and works for future
days (verified to +9 days). One file = one ORF broadcast day: Ö1 06:00 → 06:00, Ö3/FM4/regional
05:00 → 05:00 local.

| ProgrammeItem | ORF source |
|---|---|
| id | `"orf:" + id` (numeric broadcast id; `programKey` + `broadcastDay` is also unique) |
| start_utc / end_utc | `start` / `end` (epoch **milliseconds**, actual plan) or `startISO` / `endISO` (offset +01:00/+02:00). `scheduledStart*` = original plan |
| title | `programTitle` when non-null (show name), else `title` |
| subtitle | `title` when `programTitle` is non-null and differs |
| description | `subtitle` (**contains HTML** `<p>…</p>`: strip tags) |
| genres | `ressort` → `genre_map.orf_ressort` (Ö1 only; Ö3/FM4/regional have null) |
| provider | `orf_audioapi` |

Quirks: `state` "C" = done, "S" = scheduled; `href` points to a detail endpoint (not needed);
`isGeoProtected` concerns on-demand audio only.

## 4. AzuraCast — `azuracast_schedule_*.json`

| file | source URL |
|---|---|
| `azuracast_schedule_west_coast.json` | https://r.bgp.rodeo/api/station/west_coast/schedule (complete answer, 5 items) |
| `azuracast_schedule_overlap_zero_length.json` | https://stream.radioudaan.com/api/station/radio_udaan/schedule (first 4 items) |

| ProgrammeItem | AzuraCast source |
|---|---|
| id | `"azuracast:" + host + ":" + id + ":" + start_timestamp` (`id` is the playlist/streamer id and repeats) |
| start_utc / end_utc | `start_timestamp` / `end_timestamp` (epoch seconds) or `start` / `end` (ISO with the **station's** offset, e.g. +05:30) |
| title | `title` (= `name`) |
| subtitle | null |
| description | `description` unless it is just `"Playlist: " + name` |
| genres | none |
| provider | `azuracast` |

Quirks: zero-length entries (`start == end`, see the Udaan file) → drop; overlapping entries
(several playlists at 18:00) → keep, sort; `is_now` flag; `type` is `playlist` or `streamer`
(live show); an empty array `[]` is the common answer (kontrafunk, miku.fm, newageradio checked);
installs that do not know the shortcode answer 404 JSON `{"code":404,…}`.

## 5. Hostile and malformed inputs (hand-written)

| file | expectation |
|---|---|
| `hostile_doctype_entities.xml` | billion-laughs entity expansion inside a PI → parser refuses (DOCTYPE/ENTITY), result "error", no partial items |
| `hostile_external_entity.xml` | SYSTEM entities to `file:///etc/passwd` and a metadata IP inside an SI → refused, nothing fetched |
| `hostile_markup_in_text.xml` | parses; tags/`javascript:` must come out as inert plain text; prompt-injection text stays data; item with bad time and item with negative duration are dropped |
| `malformed_truncated.xml` | truncated mid-CDATA → parse error, "error" state with Retry |
| `malformed_mismatched.xml` | mismatched tag → parse error |
| `malformed_truncated.json` | truncated RMS JSON → parse error |
| `not_found_html_with_doctype.html` | the real DLR 404 body: must be classified by HTTP status (404 → "no guide for that day"), not fed to the XML parser |

## 6. Genre vocabulary

TVA content codes seen live (DLF, Radio Bremen): `urn:tva:metadata:cs:ContentCS:2002:3.1.1`
(Nachrichten), `3.1.1.16` (Zeitgeschehen), `3.1.2.1` (Kirche/Religion), `3.1.3.1` (Politik),
`3.1.3.3` (Wirtschaft), `3.1.5.3` (Geschichte), `3.1.5.4` (Kultur), `3.1.6` (Wissenschaft),
`3.1.7.2` (Gesellschaft), `3.5` (Unterhaltung), `3.5.3.1` (Comedy/Kabarett), `3.6` (Musik),
`2.1.2` (Magazin), `2.1.5` (Gespräch/Diskussion), `2.1.6` (Literatur/Lesung), `2.2.3`
(Reportage), `1.3` (Bildung). Some `<genre>` elements have no text (code only). The year part
varies (2002 here; 2005/2011 elsewhere) — match on the code after the year. The mapping to the
app genre enum is in `programme_sources.json` → `genre_map`.

## 7. ABC Australia — `abc_au_rn_20261203.json` (provider type `abc_au`, NEW)

Source: https://program.abcradio.net.au/api/v1/programitems/search.json?service=rn&from=2026-12-02T13:00:00&to=2026-12-03T13:00:00&order_by=ppe_date&order=asc&limit=100&offset=0
(= the Sydney day 2026-12-03 as UTC). Trimmed: 4 of 31 items, each `live[]` cut to one older
repeat, one airing inside the window and one `RN_wa` airing; `child_segments` removed.

Request: `url_template` with `{network}` = `params.network`, `{from_utc}`/`{to_utc}` = local day
[D 00:00, D+1 00:00) in `params.timezone` converted to UTC, written `YYYY-MM-DDTHH:MM:SS` (no zone),
`{offset}` = 0, then `offset += count` while `offset < total`. The answer is the whole
**network** (all state variants, sometimes local stations that simulcast a show): each item's
`live[]` lists **every** airing of that episode, including ones days before the window.

| ProgrammeItem | ABC source |
|---|---|
| (filter) | one ProgrammeItem per `live[]` entry whose `outlets[].partof_service.service_id` equals `params.service_id` **and** whose start lies in the requested window; dedupe by (start, title) — the same airing can be listed once per outlet |
| id | `"abc:" + item.arid + "@" + start_utc` |
| start_utc / end_utc | `live[].start` / `live[].end`, ISO with offset **without colon** (`2026-12-02T17:00:00+0000`); `duration_seconds` as fallback; `defining_timezone` is informational |
| title | `title` (episode/programme), fallback `program.title` |
| subtitle | `program.title` when it differs from `title`; else first `presenters[].display_name` prefixed "with " is acceptable UI sugar, not required |
| description | `short_synopsis` → `mini_synopsis` → `program.short_synopsis` |
| genres | `categories[].label` and `categories[].parent_category.label` (e.g. "Indigenous" / "Society, Culture & Arts", "Health & Wellbeing") through `genre_map.label_keywords` |
| provider | `abc_au` |

Quirks: `total` counts items, not airings; an item can have zero `live` entries for the
requested service (another state variant's airing pulled it in) → produces nothing; ignore
`primary_webpage`, images and `properties`. Unknown `service` answers `{"total":0,…,"items":[]}`
(not 404) → "no guide". 404 for unknown paths is an HTML page with DOCTYPE (check status first).

## 8. NPR Composer — `npr_composer_kunc_20261203.json` (provider type `npr_composer`, NEW)

Source: https://api.composer.nprstations.org/v1/widget/50e742a4e1c8e204c0dcca8a/day?date=2026-12-03&format=json
(KUNC, Colorado). Trimmed: 4 of 12 `onToday` entries (first three and the last one, which ends
at `00:00`, i.e. crosses midnight). `affiliate` and `params` are as served.

| ProgrammeItem | Composer source |
|---|---|
| (filter) | `onToday[]` entries with `date` == requested date |
| id | `"composer:" + params.ucs + ":" + _id` (`_id` is per occurrence; `event_id`/`program_id` repeat) |
| start_utc | wall clock `date` + `start_time` (`HH:MM`) in **`params.timezone`** → UTC (DST gap/fold per corpus/date_rules.md). **Ignore `start_utc`/`end_utc`**: their label is the server's zone (`GMT-0500 (EST)` for a Mountain-time station), not the station's. |
| end_utc | `date` + `end_time` in `params.timezone`; if `end_time` <= `start_time` (e.g. `21:00`→`00:00`) the end is on the next day. `fullend` (`YYYY-MM-DD HH:MM`, may be absent) can be used instead. |
| title | `program.name` |
| subtitle | null, or the non-empty `program.hosts[].name` values joined (empty names occur) |
| description | `program.program_desc` (often empty) |
| genres | `program.program_format` (seen: "News/Information", "Jazz", "AAA", "Entertainment", "Other") through `genre_map.label_keywords` ("AAA" = adult album alternative → no genre or `music`) |
| provider | `npr_composer` |

Quirks: `conflicts`, `widget_config`, `playlist` (null or track list) are not needed; the
`/week` variant returns an HTML table (`weeklyTable`) — do not use it; `/now` exists but the
day file is enough.

