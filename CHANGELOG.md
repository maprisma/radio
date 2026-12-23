# Changelog

## 1.0.2 — 2026-12-23

- **COSMIC Floating Widget Overlay:** automatically register `com.maprisma.Radio.Widget` in COSMIC's `tiling_exception_custom` when entering widget mode so `cosmic-comp` opens the Widget Player as a floating overlay instead of auto-tiling it full-screen.
- **COSMIC Live Mode Remap:** re-map the GTK window with the updated Wayland `app_id` and lowered `min_size` hints when switching between Full and Widget views on COSMIC so the compositor moves it cleanly between the tiling tree and the floating layer.

## 1.0.1 — 2026-12-23

- **Widget Player Tier Hysteresis:** raised the Card-to-Drawer threshold to `500px` with hysteresis (`200–499px` stays in Card; `< 220px` / `>= 240px` for Strip) so small resizes in GNOME and other desktops stay in the compact overlay widget instead of switching to the Full Widget Drawer.
- **GNOME Floating Unmaximize:** unmaximize the Linux GTK window when switching from a maximized full window to floating widget mode, and restore maximization when returning to full view.

## 1.0.0 — 2026-12-22

- **Interactive Playlist Builder & Preview:** added `PlaylistBuilderDialog` with zero outbound requests on open, explicit **Search & Preview** and **Search more** (preserving existing candidate selections), multi-criteria filtering (artist, title, genre, keywords, podcast), public iTunes/Apple Music catalog & Spotify track search fallback, and atomic save with compare-and-undo tokens.
- **Expanded Playlist Management:** added playlist duplication, clear playlist, multi-select item removal with confirmation, `Title A–Z` and `Artist A–Z` deterministic sorting, move up/down controls, and revision-checked compare-and-undo across all playlist mutations.
- **Remote Playback Guide & Streaming Polish:** added step-by-step Linux & Windows Remote Playback Guide (browser web players, Cider, official Apple Music app on Windows via SMTC, Spotify Desktop App), improved `detectProviderFromPlayer` with metadata URL & artwork CDN host detection, and clearer Spotify Queue / Settings error guidance.
- **Windows Release Build:** build `smtc_bridge` with C++20 for MSVC `<coroutine>` compatibility (`Maprisma-Audio-Atlas-Windows-x64.zip`).
- **Translations & Tests:** verified all 8 translation catalogs (`981 keys, 0 problems`), 366 core Dart tests, and 149 Flutter widget tests.

## 0.13.0 — 2026-12-22

- **Unified Mixed Audio Playlists:** added private `0600` atomic `playlists.json` store (`O_NOFOLLOW`, 4 MiB cap) combining RSS podcast episodes, Spotify tracks/episodes, Apple Music, and Amazon Music links with drag-to-reorder, sorting (`podcasts_first`, `streaming_first`, `shortest_first`, `longest_first`), auto-advance on local EOF, cross-provider deduplication (`streaming:<provider>:<kind>:<id>`), **Send to Spotify Queue**, **Playlists** filter chip in Widget Player, and Undo support.
- **Spotify Podcasts & Queue:** added `user-read-playback-position` scope, `episode` search, saved episodes, expandable show episodes, `additional_types=track,episode` now-playing parsing, and `+Q` / `+PL` buttons.
- **Apple Podcasts (Zero-Login RSS):** added public iTunes Lookup URL-to-RSS resolver with TTL cache and HTTPS/public-IP validation, wired into Podcasts and Music views with an **Open in Apple Podcasts** web fallback button.
- **Ask AI › Playlists:** added `playlists` category with URL-free validated actions (`create`, `rename`, `delete`, `add_items`, `remove_items`, `reorder`), deterministic local labels, strict opt-in privacy consent gating, destructive confirmation dialog (`delete` / `remove_items`), exact-title removal matching, 1-click Apply/Undo, and an **Ask AI** shortcut in the Playlists header.
- **Colorful Animated Player Backgrounds & Separate Player Skin/Corners:** expanded to 10 animated backgrounds (adding `Pop Bubbles`, `Starfield Warp`, `Prism Bars`, `Synthwave Grid`, etc.) and 7 vivid palettes (`Rainbow Pop`, `Neon Pop`, `Sunset`, `Ocean`, `Cotton Candy`, `Cyber Lime`, `Theme`), plus separate **Player skin** (`Follow app` or override) and **Player corners** (`Follow`, `Pill` 22px, `Rounded`, `Slight`, `Square`) settings.
- **Floating Overlay Widget & Windows Parity:** fixed overlay widget window floating behavior on Linux/KDE and bar-icon launch, and added native Windows SMTC media controls bridge (`smtc_bridge.cpp`).
- **Docs, Translations & Screenshots:** refreshed `radio-atlas-widget.webp` and added `radio-atlas-playlists.webp`, `radio-atlas-music.webp`, and `radio-atlas-ask-ai.webp`; verified all 8 translation catalogs (`847 keys, 0 problems`).

## 0.12.0 — 2026-12-21

- **Compact Widget Player:** single-column day-to-day player reachable from the navigation rail, `--widget` CLI flag, or **Settings → Default view** (`full | widget | small`). Dynamically lowers minimum window size (`340×420` Linux & Windows) with hero card, pulsing live beacon, 4-bar equalizer, reduced-motion-safe animations (fixing `RenderAnimatedSize` assertions when animations are disabled), scroll-wheel volume (±5%), drag-safe seek slider, muted volume unmute-on-drag, Stop enabled while paused, sleep timer chip, and click-to-copy track.
- **Inline Schedule Controls:** header alarm pill, next-schedule strip with countdown and `+N` badge, collapsible inline drawer (enable switches, **Pause all / Resume**, **Add**, **Manage**), and per-station schedule badges.
- **Podcast Support in Widget Player:** **Continue listening** resumable episodes, favorite & deduplicated subscribed shows, active highlight & equalizer, loading spinner, dismissible error banner, and inline expandable RSS episode drawer with Up Next toggle.
- **Security & UX Hardening (backported from Audio Atlas `v0.9.1`/`v0.9.2`):** keep Widget Player typing strictly local until explicit Enter submit (cancelling pending Full-view debounce timers on entering Widget view), bound widget search input to 160 chars, clear stale podcast results on edit/Escape, reject hostile non-finite/bool/string numbers and symlinked `podcasts.json`, fix `playFavoritePodcast`/`openPodcastShow`/`openPodcastFeedUrl` spinner & sequence races, and replace raw exception strings with translated generic errors across all 8 languages.
- **Windows Runner Parity:** dynamic `min_size`, DPI-scaled resizing, `WM_GETMINMAXINFO`, `WM_CLOSE` handling, `Esc` minimize, clean `X` quit, and guarded `SIGTERM` handling.
- **Docs & Screenshots:** added Widget Player showcase screenshot (`docs/screenshots/radio-atlas-widget.webp`) and updated README/metainfo descriptions.

## 0.11.1 — 2026-12-20

- **Loopback Relay & Playback Fallback:** bind loopback `StreamRelay` access to the current OS user on Linux, and add `ffmpeg` + `pw-play`/`aplay`/`ffplay` playback fallback when `mpv` is absent.

## 0.11.0 — 2026-12-19

- **Redesigned Audio Atlas GUI:** responsive Navigation Rail (`Explore`, `Library`, `Topics`, `Podcasts`, `Pools`, `Schedule`, `Ask AI`), Explore 3D Globe / 2D Map / List modes, non-interrupting station preview cards, Library with Continue Listening, reorderable Up Next queue with merge-safe Clear Undo, Knowledge Pool session preview, persistent Now Playing bar & `LiveCaptionStrip`, and Windows release workflow.

## 0.10.3 — 2026-12-11

- **In-app Updater:** read the installed app version dynamically from `data/flutter_assets/version.json` instead of a hardcoded version string so the header update indicator never drifts from the installed release.

## 0.10.2 — 2026-12-11

- **Settings layout:** redesigned the Settings page with a left navigation and category sidebar in desktop/max view (`>= 860px`) and a compact horizontal category pill bar in small view (`< 860px`).

## 0.10.1 — 2026-12-11

- **AI helper discovery (`environment.d`):** parse `PATH=` entries from `$XDG_CONFIG_HOME/environment.d/*.conf` (no shell execution) so desktop/tray sessions discover CLI agents such as Antigravity CLI (`agy`) and `pi` installed in custom bin directories.
- **Translation engine & local model installer:** decouple the Translation engine dropdown from `ai_helper` fallbacks and add **Search & install local translation model (Ollama / Hugging Face GGUF)** in Settings → Live & Podcast Translation with curated translation models, Hugging Face GGUF search, streaming loopback Ollama pulls, cancel support, and automatic helper refresh.

## 0.9.20 — 2026-12-11

- **Ask AI helpers:** removed the Omarchy-only tool-agent restriction so all Ask-capable CLI agents in the Maprisma helper catalog (including Antigravity CLI `agy`, Codex, Copilot, Cursor, Grok, OpenClaw) can be selected and used alongside Claude Code, pi, Hermes, and model servers.
- **F12 screenshots:** migrated to the shared `F12Screenshots` component from `maprisma_ui`, so pressing F12 now opens the screenshot note dialog and saves an optional `.txt` note alongside the PNG.

## 0.9.19 — 2026-12-09

- Window handling now comes from the shared Maprisma kit (no visible change).

## 0.9.18 — 2026-12-09

- Shared Maprisma kit 0.5.1: crashes and errors are now written to a private error log (~/.local/state/maprisma-radio/errors.log). The window code now comes from the kit (same behaviour).

## 0.9.17 — 2026-12-09

- Panel applet now uses the shared Maprisma kit (no visible change). Through the kit, a Radio window that has already ended no longer counts as shown.

## 0.9.16 — 2026-12-09

- Tray: on the shared maprisma-kit-tray (kit 0.4.0). “Open” and “Hide Maprisma Radio” are separate menu entries, so a click just as the window opens or closes never does the opposite; the tray's title follows a language change right away.

## 0.9.15 — 2026-12-08

- Shared maprisma-kit 0.4.3: llama.cpp only offers models that can load, and shows a clear "no models" note when it has none.

## 0.9.14 — 2026-12-08

- Shared maprisma-kit 0.4.1 (performance fixes for watchers, Hyprland polling and look parsing) and a lighter bar/tray helper.

## 0.9.13 — 2026-12-07

- maprisma-kit v0.4.0 (`41708f7`): built-in self-update and desktop compatibility hints (`Updater` with `id: radio`, `repo: maprisma/radio`, `assetPrefix: Maprisma-Radio`), `UpdateHeaderButton` in the toolbar, and `UpdateSettingsSection` in Settings.

## 0.9.12 — 2026-12-05

- maprisma-kit v0.3.5: Copilot denies file reads and its built-in MCP servers (Maprisma Radio still never asks Copilot). Test: `kit_035_copilot_test`.

## 0.9.11 — 2026-12-05

Port of Earth Radio Map 0.7.15 (marketplace review #16741, round 3):

- **Owner check on the connection itself:** every request to a model server (probes and the one chat request) goes through an `HttpClient` whose `connectionFactory` connects to `127.0.0.1:<port>` only and hands the socket to the request only after `checkLoopbackPeer` (`loopback_owner.dart`): the socket that accepted this very connection (`acceptingOwners`: its server side in `/proc/net/tcp(6)`, ESTABLISHED or SYN_RECV, for our exact address/port pair) must belong to you or a system service (uid ≤ 999). Unknown owner: nothing is sent. A listener that replaced the one seen at discovery is checked itself; `loopbackPortTrusted` before connecting stays as a first filter.
- **Saved favorites never go to a model server** (agy round 1: a consent for a loopback address could only follow the address): `radioHelperTakesPrivateData` is false for llama-server, LM Studio and Ollama; `ask(includeFavorites/includePrivateNames)` and `askRaw(withFavorites)` with a server model are refused before anything runs (`radioPrivateDataApproved`, `radioAiNotApprovedError`); `aiHelperConsentKey` gives a server no key, so the favorites switch (Settings › AI and Ask AI) is off for it with an explanation, and `approvedFavoritesHelperId` ignores server approvals stored by 0.9.10 (they are cleared). Questions without favorites still go to model servers. Favorites go only to the tool-less agents with the per-helper consent.
- **Agents with tools are not used:** every prompt carries web data (station names, stream titles, programme guides), so only tool-less helpers are asked: model servers, Claude Code, pi, Hermes and Oh My Pi (catalog argv exactly `omp -p --no-tools --no-extensions`) (`radioHelperSealed`). Copilot, Codex, Antigravity, Cursor, Grok, OpenClaw and any other catalog agent are listed with `hasTools`, never ready or picked by Automatic, and `ask` / `askRaw` refuse them before anything runs (`radioAiToolsError`). A chosen one says why on the Ask AI page; Settings › AI lists them as "Not usable here".
- **Scheduled starts: a failed timer is never "armed":** `ScheduleTimerSync` returns `armed` only when `daemon-reload`, `enable` and `restart` all exit 0, else `failed`; matching unit files count as `unchanged` only when this `ScheduleTimerSync` itself completed the activation of exactly those (service, timer) texts and `is-enabled --quiet` / `is-active --quiet` succeed, otherwise the timer is activated again (the marker is cleared before files are written, at the start of every activation, after any failed step and on removal; a new process activates once). The Schedule page shows a failure and the app retries every 60 s; quitting always runs one final sync (a failed state or pending retry included) and only then, if the timer is still not armed while starts are waiting, sends one notification; no other sync notifies. New texts in all 8 languages.

## 0.9.10 — 2026-12-05

- **Favorites approval bound to the endpoint** (port of Earth Radio Map 0.7.14, HANCORE #16741: the plugin advertised an IPv4 listener while a separate IPv6 listener on the same port could receive favorites approved by helper id): the saved approval is now `<id>|<endpoint>|approved` (`aiHelperConsentKey`, `radioHelperEndpoint`: the helper's `destinationAddress` `127.0.0.1:<port>` for a model server, the address the approval names and every request uses, or `agent`). `approvedFavoritesHelperId` accepts only that form; approvals of 0.9.9 and earlier (`<id>|approved`, `<id>|local`) count as none and are asked again. The stored key may be 200 characters (was 180), so the longest model id still fits. Maprisma Radio already reached model servers only at `127.0.0.1` (the IPv4 literal; no `localhost`, no `[::1]`). Tests: `ask_ai_test.dart` (key format, old keys rejected, long id).

## 0.9.9 — 2026-12-04

- **Programme & schedule: Undo is compare-and-undo** (port of Earth Radio Map 0.7.12, HANCORE #16741): Undo after Confirm no longer works by id. It compares under the schedule lock with the exact start that Confirm saved and writes nothing when anything changed meanwhile: a created start is deleted only while it is unchanged (`ScheduleStore.removeAllIfUnchanged`), a changed start is put back only while it is still the committed one (`ScheduleStore.revertIfUnchanged`), and deleted starts come back all or nothing, only while none of their ids is stored again — an existing start is never overwritten (`ScheduleStore.restoreAllIfAbsent`). A stale Undo turns the card into "Cannot undo: this scheduled start was changed in the meantime." (`ProgrammeUndoStaleAnswer`, new text in all 8 languages); Undo of a programme scheduled from the card's clock toggle does the same and says so in a toast.
- **maprisma-kit v0.3.4** (was v0.3.0): every catalog AI helper gets the question only on stdin, never in its arguments (the `promptInArgv` path is gone); Antigravity CLI (`agy`) gets it as one stream-json message (`catalogAskStdin(…, helper:)`) and its answer is the final `result` event (`catalogAskAnswer`; agy's own error or a missing result is a helper error). Test: `kit_0_3_4_stdin_test`.

## 0.9.8 — 2026-12-04

No helper is promised to be local any more (family rule, after marketplace review #16363 of Chords: even a llama-server or LM Studio port on this computer may be a proxy that passes a question on):

- **Every send names its destination:** the Ask AI page always shows where the question goes before you press Ask — the helper and, for a model server, its address ("llama-server · qwen3 at 127.0.0.1:8080", "Ollama · llama3.2 at 127.0.0.1:11434") — and the warning "Ollama may pass your question on to other services (for example a cloud model); Maprisma Radio cannot check this." (with the helper's name) Turning the token hint off never hides it.
- **Saved favorites only with an approval for that helper:** the **Include saved favorites** approval (Settings › AI and the Ask AI checkbox) names the helper and its address, carries the same warning, and can be given to any helper (llama-server, LM Studio, Ollama or an AI agent) — no "local" test decides anything any more. It is stored for that one helper (`<id>|approved`), another helper asks again, switching or unticking withdraws it, and approvals saved by 0.9.7 or older (`|local`, `|cloud`) do not carry over. Requests with favorites carry the approved helper id (`askRaw(withFavorites, favoritesApprovedFor)`, `ask(favoritesApprovedFor)`), and the runner refuses any other helper before anything runs; Programme & schedule uses favorites (station index, search scope, prompts, Pass-2 ranking) only for the approved helper.
- **No locality wording:** no "Local" label, no "runs on this PC", no "nothing leaves this computer" in the UI, notes or README; llama-server models are listed as "llama-server · <model>". The token hint is for AI agents only (plan limits or API tokens; "llama-server and LM Studio use no API tokens of an online service"). Model-server errors name the server ("Ollama returned HTTP 503.", "Empty reply from LM Studio."). New and changed texts in all 8 languages; the old ones are removed.
- **A chosen helper is never replaced:** a helper chosen in Settings › AI or in Maprisma Settings that is not ready is shown on the Ask AI page ("… is not available", also in the helper selector) and no other helper is asked.
- **One order:** helper lists, the Automatic label and the helper that is asked share one order (`radioAutomaticOrder`, the same as maprisma-kit's `resolveSharedHelper` and Earth Radio Map): llama-server / LM Studio, then Ollama, AI agents last. Automatic now takes a running llama-server or LM Studio model before a signed-in agent (it took the agent first before).
- **One request, nothing started:** a model-server question is sent once (any failure is an error, never a retry or a weaker resend); a server that is down is "Ollama / llama-server / LM Studio is not running", nothing is started.
- The Ollama cloud-model filter stays as a best-effort extra only.

## 0.9.7 — 2026-12-04

- **Programme & schedule: schedule changes only after Confirm** (port of Earth Radio Map 0.7.10): an Ask never creates, changes or deletes a scheduled start by itself any more — neither from the AI's intent nor from the built-in rule parser, a pick chip or "Delete all". The answer is a proposal (`ProgrammeConfirmAnswer`) showing the action and every affected start (station, label, time, repeat days, stop time, off) with **Confirm** / **Cancel**. Only the Confirm click (`RadioModel.confirmProgrammeAnswer` → `ProgrammeAsk.confirm`) writes `schedules.json`, at most once per proposal; Cancel writes nothing. A change or deletion is written only when every affected start is still exactly as shown, checked under the schedule lock (`ScheduleStore.replaceIfUnchanged` / `removeAllIfUnchanged`; otherwise nothing is saved and the card says so); a one-time start whose time went by before Confirm is not saved. Undo after Confirm works as before. New texts in all 8 languages.

## 0.9.6 — 2026-12-04

- **Programme & schedule prompts:** the station-name list of an AI call takes saved favorites only when they are shared with a local model server (`ProgrammeAsk.withFavorites`, the same rule as the station index and Pass-2 ranking), so a misconfigured call with favorites for an agent does not even format their names into its prompt (it was already refused before running).

## 0.9.5 — 2026-12-03

Saved favorites and AI, one rule (port of Earth Radio Map 0.7.8):

- **Saved favorites only to a local model server:** saved favorite names and custom station nicknames only ever go to llama-server, Ollama or LM Studio, which Maprisma Radio itself talks to over loopback HTTP (no proxy, no redirects), and only after you confirm **Include saved favorites** for that server. AI agents (Claude Code, Codex, Hermes, pi and every other one) never get them, whatever model they are set up with: locality is decided by the helper id alone (`radioHelperIsLocal()`).
- **Refused before anything runs:** `askRaw(requireLocal: true)` and `ask()` with favorites or private names refuse every agent id before a process starts; Programme & schedule sends every AI call with `requireLocal` whenever favorites are included (the rule parser answers instead).
- **Greyed out for agents:** the **Include saved favorites** switch (Settings › AI) and checkbox (Ask AI) are disabled while an agent is chosen, with "Saved favorites are only sent to a local model server on this PC (llama-server, Ollama, LM Studio), never to AI agents." (8 languages). Consents saved for agents by older versions are cleared.
- **pi is only an agent:** the `pi:<provider>/<model>` helpers, pi's local-model detection (`~/.pi/agent/models.json`) and the `--offline --provider --model` pinning are gone; pi shows its default model in its label only and needs its own sign-in.
- **No Ollama cloud models:** models with a `-cloud` / `:cloud` tag or a `remote_host` / `remote_model` are neither listed nor used; an ask re-checks that the model is one Ollama has on this PC.
- **Listener owner check:** a local model server port is only listed and asked when every loopback listener on it belongs to you or a system service (`/proc/net/tcp`, `tcp6`).
- **Programme ranking (Pass 2) without favorites:** unless saved favorites are confirmed for a local model server, the candidates sent for ranking are public guide-registry stations only, named by their registry name (never a favorite's own entry such as an AzuraCast stream, never a nickname); with no station named, only those of your locale's country, and none when the locale has no country (the results stay in their own order).
- **Station names without favorites:** unless saved favorites are shared with a local model server, Programme & schedule resolves stations through the public guide registry alone (no favorite names or nicknames, also not as substrings), so nothing an AI call carries is derived from your favorites.
- **README › Ask AI:** what each of the five modes sends with "Only send what I typed" off and on, how helpers are found and run, the Topic Search hosts, the outside programs and the bar icon binaries.
- Smaller: Settings › AI no longer mentions pi local models; the Listening briefing texts no longer promise favorites; the playlist Browse dialog's output is capped; notification titles are escaped like their text; stricter `/proc/net` parsing.

## 0.9.4 — 2026-12-03

Ask AI privacy controls and systemd unit ownership checks:

- **Ask AI favorites opt-in & per-helper consent:** saved favorites, private station nicknames (`custom_name`), and favorite-only countries are no longer sent with Ask AI prompts by default. Turning on **Include saved favorites** (in Ask AI › Programme & schedule or **Settings › AI**) asks for explicit confirmation naming the active helper (local LLM vs. cloud helper), binds consent to both helper ID and locality, and clears it when switching helpers.
- **Only send what I typed:** new toggle in the Ask AI composer and **Settings › AI** limits every Ask AI request strictly to your typed text (no playing station, recent songs, history, station list, or Pass-2 programme ranking).
- **Private nickname scrubbing:** playback context and listening history omit custom nicknames and `custom-*` stream names by default.
- **Systemd user unit ownership confirmation:** `ScheduleTimerSync` verifies both `maprisma-radio-schedule.service` and `.timer` are user-owned regular files carrying Maprisma Radio's marker (or legacy 0.9.x signature) before modifying, replacing, disabling, or deleting either file, and creates absent units exclusively.
- All new UI texts translated across all 8 languages.

## 0.9.3 — 2026-12-03

Cleaner multiline programme descriptions (e.g. Deutschlandfunk):

- **Programme dialog:** collapsed descriptions now join newline-separated lines with ` · ` for a denser two-line preview instead of two short half-empty lines; tapping expands to the full multi-line list.
- **Expandable Now card:** the currently airing **Now** card can now be tapped to expand and collapse its full description, matching upcoming rows.

## 0.9.2 — 2026-12-02

Compact mini-player mode and hideable map column:

- **Start in small view (Settings › Window):** opens Maprisma Radio as a compact mini-player (Favorites/Stations switch + list + Now Playing bar, without the map, view tabs, or genre bar), with a button to expand to the full view and a toolbar button to enter small view anytime.
- **Hide map column (Settings › Window):** hides the center map and 3D globe column so Favorites and Stations share the window width (Topics and Ask AI still open when selected).
- **Map & toolbar toggle symbols:** added a hide-map symbol on the top-right map HUD and a map hide/unhide symbol in the top toolbar; tooltips point to the matching options in Settings › Window.
- All new texts translated in all 8 languages.

## 0.9.1 — 2026-12-02

Narrow windows (a half-screen tile is 941×1021):

- **Tab and chip rows stay reachable:** the view tabs (Atlas 3D … Ask AI), the genre chips, the Topics suggestion/language/broadcaster rows, the favorite groups and the Programme dialog's day switcher scroll sideways with a plain mouse wheel or by dragging, and show "‹"/"›" arrows at an edge while items are hidden behind it (before, the hidden tabs and chips could only be reached with Shift+wheel or a keyboard shortcut).
- **Selected tab in sight:** a tab chosen with Ctrl+1–9/Ctrl+0, restored at start or half hidden under an edge arrow scrolls into the middle of the row.
- **Map room:** with Favorites and the station list both open in a window just above 920 px, the panels give way (down to their minimum widths) so the map keeps at least 360 px.
- **No overflow in short windows:** the Topics start page scrolls instead of overflowing (it was cut off by 54 px at 760×560), the favorites panel drops its hint line and scrolls as a whole when it gets very short, and the player bar's two-row controls shrink instead of overflowing in tiles below the minimum.
- **Minimum window size 600×540** (was 440×400, which the layout could not show without overflow).

## 0.9.0 — 2026-12-02

Scheduled starts, programme guides and one station menu:

- **One station menu:** Favorites, Recent and the station list/search results share one menu — Play, Programme…, Schedule start…, Show on map (greyed out without coordinates; "Show on globe" is gone), Open website, Copy stream URL, Add to favorites — and for favorites in any list Rename…, Set group… and Remove from favorites (last, with Undo). The "…" button is always visible, and a right click opens the same menu.
- **Scheduled starts:** "Schedule start…" opens an editor (station, Once/Daily/Weekdays/Weekends/Weekly with day chips, date and time, stop after 15 min – 12 h or custom, optional label) with a live "Starts Wed, Dec 3, 07:00 — in 18 h 25 min" line, checks and a warning for another start in the same minute.
- **Schedule page:** header clock button (badge = waiting starts), `--page schedule` and the tray's "Schedule…" open it: Today / Tomorrow / Later / Off & past, enable switches, Edit, Delete with Undo, Pause all.
- **Starts while the app is closed:** one systemd user timer (`maprisma-radio-schedule.timer` + static `.service`, see README) runs `maprisma-radio --control run-scheduled`, which starts hidden; 10-minute grace, missed/skipped/error states, 3 stream attempts, notifications when hidden, toasts when shown, automatic stop with fade, and the app quits again when it was only started for the schedule. A 15 s check covers starts while the app runs.
- **Bar icon:** a new clock icon while a start is waiting (idle), "Next: station · Wed 07:00" in the tooltip, and the tray menu shows the next start plus "Schedule…".
- **Programme guides:** "Programme…" (station menu, every station) shows the guide of 205 stations on every continent — Deutschlandradio, ARD (BR, HR, MDR, rbb, Radio Bremen, SR, SWR, WDR), BBC, Global, NPO, ORF, Sveriges Radio, ABC (Australia), NPR member stations via NPR Composer and 24 AzuraCast stations — plus any other AzuraCast station: day switcher (today + up to 6 days), a Now card with progress, the upcoming programmes with a clock toggle each ("Start at this time" creates a start for that programme; on again = scheduled), "Stop when the programme ends", Refresh, the source line ("Programme data: ARD (WDR)"), and clear no-guide/error states with "Schedule a start…" and "Open schedule". Stations are matched by stream host and path, then by name, then by homepage, using a built-in registry (`data/programme_sources.json`). Guides are fetched only when you open them (or ask in Ask AI), over HTTPS to the provider's own hosts, without cookies, through the hardened client with same-host redirects only and a 1 MiB cap; XML with DOCTYPE/entities is refused. Titles and descriptions are cleaned and capped (descriptions at 600 characters) and cached in `programme_cache.json` (private, 30 min for today, 6 h for other days, at most 64 stations / 4 MiB).
- **Ask AI › Programme & schedule:** a new category for "What's on Deutschlandfunk tomorrow evening?", "Jazz shows this weekend", "Start WDR 5 tomorrow at 7 for an hour", "Every weekday at 6:30 play Deutschlandfunk", "Show my scheduled starts" or "Delete the WDR 5 start". The AI only turns the sentence into a checked JSON intent (with a 14-day calendar and the station names in the prompt; local servers get the schema as structured output, temperature 0); the app resolves stations, days and times itself, re-asks once on an invalid reply and otherwise falls back to a built-in German/English parser (all 82 shared test sentences pass). Results: programmes grouped by day with Schedule (Undo), Programme… and Play now; a start is created at once (Undo, Edit, Open schedule, "assumed" marks where the app had to guess); several matching stations or starts give pick chips; list, change and delete work with Undo. A search loads at most 60 guide files (4 per host) from the named stations, or from your favorites and the public stations of your and their countries; above 30 hits an optional second pass ranks them (ids only, programme data marked as untrusted). Tokens are spent only when you press Ask.
- **Programme guides & stations (Settings):** one row per continent with its station count, how many have a guide, the last update ("Update available" after a check), an on/off switch (off: no guides there at all) and Update with progress ("Europe: stations 12/48…") and Cancel; Check for updates and Update all above. Update downloads the continent's signed guide list from `raw.githubusercontent.com/maprisma/radio/main/guides/` (index signed with the developer's Ed25519 key, checked in pure Dart; older indexes and lists with a wrong checksum are refused and the previous list stays; every list is validated as strictly as the built-in registry and kept privately in `guides/`) and refreshes that continent's stations from Radio Browser (per country, at most 60 countries) into the station cache. Only data — guide addresses and station data, never code — and only when you click.
- All new texts in the 8 languages.

## 0.8.0 — 2026-12-02

Playback through a local relay (marketplace review finding on Earth Radio Map: the public-address check covered only the first host, while mpv opened the URL itself and followed redirects on its own):

- **Local stream relay:** mpv never gets a remote URL. Each playback (stations, episodes, custom streams, imported favorites and playlists) starts a relay on `127.0.0.1` with a random port and a 128-bit token in every path (other paths `404`, other methods `405`); it stops on stop, next station, error, end of episode and quit.
- **Every connection checked:** the relay fetches only through the hardened client (resolve once, every answer public, connect to the checked IP, TLS for the real host name) and follows redirects itself, at most 5 hops, each checked and pinned again; a later DNS answer pointing into the LAN is refused.
- **mpv kept on the relay:** no youtube-dl, no playlists of its own (`--demuxer=lavf`, `--load-unsafe-playlists=no`), no redirects (`--curl-max-redirects=0`, `max_redirects=0`), only http/tcp (plus `crypto` for encrypted HLS), audio formats and HLS only (no DASH/concat), proxy variables removed.
- **Playlists:** `.pls`/`.m3u` are resolved by the app, every entry checked, the first good one plays. HLS: every URI (variants, segments, keys, init sections, renditions) is rewritten to a relay URL and checked when fetched; unknown URI tags refuse the stream; tags are re-emitted in a strict canonical form so ffmpeg reads exactly what was checked. Bodies are classified before mpv sees them (also behind ID3 tags); relay URLs never carry a playlist extension or type for content the relay did not rewrite. DASH and other manifests are refused.
- **Headers and limits:** only `Range`, `Icy-MetaData` and the app's agent go upstream; only content type/length/range, accept-ranges and ICY name/genre/bitrate/metaint/description come back (cleaned to printable ASCII, capped). Upstream headers are capped at 32 KiB with a deadline; bodies stream with backpressure and an idle timeout. Seeking and now-playing titles keep working.
- **Clear errors:** blocked hosts, playlists without a public entry, unsupported manifests, unknown HLS tags, bad headers and redirect loops are shown in all 8 languages; player errors that were English only (mpv missing, private runtime folder …) are translated too.
- **Shutdown:** a silent mpv no longer stalls closing the player.

## 0.7.3 — 2026-12-02

Low findings left from the 0.7.2 review:

- **Songs:** a station whose long name (181–256 characters) arrives as the stream title is no longer logged as a song.
- **Nicknames:** a nickname made only of control characters clears the nickname (favorites, history, the playing station) instead of leaving an empty name.
- **Favorites:** a write error (read-only or full config folder) no longer escapes into the window; the list in memory stays current, like history and songs.
- **Station details:** country, region, country code, language, codec and tags from Radio Browser, the cache, favorites and imports lose control characters and line breaks and are capped.
- **Settings:** a `settings.json` field of the wrong type (for example a number for the language) falls back to its default instead of failing at start-up or while the window is drawn.
- **Topic Search:** episode titles, show titles and broadcasters from ARD Audiothek, the public radio feeds, iTunes and the cache or queue are cleaned and capped like station names; summaries lose control characters and are cut without splitting emoji.

## 0.7.2 — 2026-12-01

Low findings from the second review round:

- **Orphan mpv sockets:** the start-up clean-up of sockets left by a crashed instance only runs in this account's own 0700 folder (never a link); sockets in a shared or foreign folder are neither contacted nor deleted.
- **Playlist import:** files up to 4 MiB are read (was 512 KiB), so a full favorites export (2,000 stations) imports again completely; a bad entry in an imported JSON list drops only that entry.
- **History and Songs:** a malformed entry in `history.json` or the song log (wrong field types, non-finite numbers) is skipped instead of emptying the whole list.
- **Station names:** names, nicknames and groups from Radio Browser, the cache, imports, playlists and episodes lose control characters and line breaks and are capped at 256 characters (window, menus, MPRIS, bar icon).
- **Bar icon:** `settings.json` (and the pid, playback and last-station files) are read without following links or waiting on FIFOs, with a size cap (64 KiB for settings); tray menu labels are one clean line.
- **Titles:** episode titles shown as the playing title are cleaned and capped like stream titles; titles stored in the history, song log and `playback.json` (and favorite group names) are cut without splitting emoji, and a title made only of control characters counts as empty; a station name containing `{1}` no longer pulls the song title into itself in the bar icon's status line.

## 0.7.1 — 2026-12-01

Security fixes ported from the Earth Radio Map marketplace review:

- **Public-only connections:** every web request (Radio Browser, Topic Search, map tiles) now resolves the host once, refuses it when any answer is a private, loopback, link-local, CGNAT, NAT64/6to4/Teredo or other non-public address, and connects to the checked IP (TLS still verifies the real host name); redirects go through the same check, and no proxy is used.
- **Stream host check:** before mpv opens a station or episode, its host is resolved and refused when it points into the local network.
- **Stricter URLs:** stream, homepage and cover URLs must be printable ASCII without credentials or backslashes, with a valid port; local names (`.lan`, `.internal`, `.home.arpa`) are refused.
- **Bounded data:** mpv IPC lines are capped at 256 KiB (stream metadata cannot exhaust memory) and a bad line never stops playback updates; media times are clamped; Radio Browser answers, directory cache, ARD/iTunes results and favorites imports are capped; a huge iTunes duration no longer breaks Podcast search; click reports only for real station UUIDs.
- **No remote station logos:** station favicons are no longer downloaded (their addresses come from a public directory; the image loader followed redirects into the local network without limits); homepage and logo addresses from imports are checked like stream URLs.
- **Sturdier parsing:** hostile numbers or field types in Radio Browser, ARD, iTunes, cache and favorites data now drop only the bad entry; RSS feeds with characters such as "İ" no longer break the scanner; stream titles are cleaned and capped at 256 characters.
- **Private files:** without `XDG_RUNTIME_DIR` the mpv socket folder is a fresh private `mkdtemp` folder (never a guessable `/tmp` name), and mpv refuses to start in a folder that is not this account's own 0700 folder; map tiles are read without following links and written as private files; the directory cache and favorites are read with limits matching their sizes (a large cache or favorites file was silently ignored before).
- **Bar icon (KDE/SNI):** station names and song titles in the tray tooltip are escaped (no markup).
- **CBC feed fixed:** Topic Search now uses a short user agent (CBC's CDN stalled requests whose agent contained a URL).

## 0.7.0 — 2026-12-01

- **Ask AI (`Ctrl+0`):** New built-in Ask AI tab with four modes—**Topics scout**, **Station finder**, **Now playing**, and **Listening briefing**—plus clickable example prompts (fill-only until you click **Ask** or press Enter), active station/song/on-demand context card, closable cloud token usage hint, copyable plain-text answers, and zero-URL structured action chips that jump directly into real Topic Search or Globe station filtering.
- **Selectable AI agents & free local LLMs:** Switch between **Automatic** (following `~/.config/maprisma-ai/settings.json`), signed-in CLI agents (**Claude Code**, **Codex**, **pi**, **Hermes**, and `maprisma_core_kit` catalog helpers run with strictly tool-disabled argv and bounded output/timeouts), and local loopback LLMs (**Ollama** `:11434`, **llama-server** `:8080`, **LM Studio** `:1234`, and **pi** local models) right from the Ask AI header dropdown or **Settings › AI**.
- **Quick entry points & Settings › AI:** Added compact **✨ Ask AI** shortcuts in the **Now Playing** bar (when active) and **Topics** tab, three-state **Ask AI** (`Automatic` / `Always on` / `Off`), **AI helper** selector, helper discovery status with refresh, **Show token usage hint** toggle, and full 8-language translations (`en`, `de`, `fr`, `es`, `it`, `pt`, `nl`, `pl`).

## 0.6.0 — 2026-12-01

- **Modular Topic Search (`Topics` tab, `Ctrl+9`):** Search on-demand radio reports, documentaries, and episodes across national and international public broadcasters via three modular HTTPS-only providers: **ARD Audiothek** (GraphQL), curated official **Public Radio RSS** feeds (**Deutschlandfunk**, **Dlf Kultur**, **Dlf Nova**, **ORF Ö1**, **SRF**, **BBC World Service**, **NPR**, **Radio France**, **CBC**), and **iTunes Podcasts**—with parallel execution, per-provider timeouts, non-fatal geo-block/timeout diagnostics, disk caching, and deduplication.
- **Topic filters & quick suggestions:** Filter results by **Language** (`All`, `DE`, `EN`, `FR`), **Broadcaster** (`All`, `ARD`, `Dlf`, `BBC`, `NPR`, `Radio France`, `ORF`, `SRF`, `CBC`, `Podcasts`), and sort by **Relevance** or **Newest**, plus one-click topic suggestion chips and safe HTTPS website links.
- **Persistent Queue / Watchlist (`Favorites | Recent | Songs | Queue`):** Save up to 100 on-demand episodes to a persistent queue (`topic_queue.json`) in the left rail; playback automatically advances to the next queued episode when an on-demand item reaches EOF.
- **On-Demand audio playback & seek bar:** Observed `time-pos` and `duration` over mpv IPC, true pause-in-place for on-demand episodes, compact **Seek Bar** with `−15s` / `+15s` skip buttons, `mm:ss / mm:ss` counter, and `ON DEMAND` badge in the Now Playing bar (automatically hidden during live radio), plus Radio Browser click-reporting guard for synthetic `topic-` items.

## 0.5.0 — 2026-12-01

- **Native MPRIS2 / D-Bus media integration:** Exposes `org.mpris.MediaPlayer2.MaprismaRadio` directly from the Linux runner so hardware media keys, `playerctl`, KDE/GNOME/Hyprland media applets, and lock-screen controls work seamlessly—even while playing in the background.
- **Sleep timer with gentle 10s fade-out (`T`):** Choose 15, 30, 60, or 90 minutes from the Now Playing bar with a live countdown badge; volume smoothly fades over the final 10 seconds before stopping and restoring your saved level.
- **Songs I Heard discovery log:** New **Favorites | Recent | Songs** rail automatically records up to 200 heard ICY song titles with station and timestamp, one-click copy, MusicBrainz / YouTube Music / Spotify lookup, and formula-safe CSV export.
- **Custom streams, playlist import/export & Earth Radio Map sync:** Add any custom `http://`/`https://` radio stream directly, import `.m3u`/`.m3u8`/`.pls`/`.json` playlists, export favorites to `.m3u` or `.json`, or import favorites from **Earth Radio Map** in one click.
- **Live Day/Night solar terminator on 3D Atlas:** Real-time UTC solar illumination with twilight glow rendered in the GLSL Earth shader, toggleable via Settings or the globe HUD button.
- **Station sorting, HD/GPS filters & Car-Radio Scan Mode (`X`):** Sort station lists by **Popular**, **Bitrate**, **A–Z**, or **Nearest**; filter by **HD** (≥128 kbps) and exact **GPS** coordinates; auto-preview stations every 12 seconds with Scan Mode skipping unreachable streams.
- **Live mini equalizer & Mood Collections:** Animated 5-bar equalizer in the Now Playing bar while playing, plus customizable Favorites group/collection tags (`Focus`, `Chill`, `News`, etc.) with filter chips.

## 0.4.0 — 2026-12-01

- **Recently Played history:** New **Favorites | Recent** switcher in the left rail persisting the last 25 listened stations along with the last song title heard on each, quick star pinning, and one-click clear.
- **Channel surfing & stream recovery:** Added **Previous / Next** station controls (`[` / `]` or `P` / `N` or `Alt+←/→`), explicit **Retry** button when a stream fails (with distinct timeout vs unavailable reason), and smarter **Surprise me** (`R`) that skips the current station and recently failed streams.
- **Now Playing bar & clipboard ergonomics:** Click the station name to fly to it on the map, click the song title or copy icon (`C`) to copy the active track, copy stream URLs from any row menu, adjust volume with the mouse wheel over the volume control, and persist `muted` across restarts.
- **Keyboard shortcuts & honest states:** Added `?` shortcuts dialog, `S` (stop), `M` (mute), `R` (surprise), `C` (copy track), `B` (borders), `0`/`Home` (reset view), `Ctrl+F` (search), and numpad `1–9` favorite slots; live `"Searching Radio Browser…"` empty state, `"Offline · Retry"` HUD pill when directory fetch fails, zoom indicator (`z6` / `1.8×`), and tag fallback in remote search.
- **Layout, HiDPI & reliability fixes:** Persist sidebar visibility and dragged column widths across restarts, enable HiDPI base tiles on Dark and Light Esri canvas skins, constrain attribution left of zoom controls, fix 3D globe hit-test radius, and ensure mpv stops cleanly on blocked URLs and exhausted reconnects.

## 0.3.1 — 2026-12-01

- **Map skins work again without an API key.** CARTO now answers keyless requests with an "API key required" image, which broke Dark Matter, Voyager, Positron Light and the Hybrid labels. **Dark** and **Light** now use Esri's dark and light gray canvas with a label layer, **Hybrid** uses Esri's Boundaries & Places labels, and Voyager was removed. Old CARTO tiles are deleted from the cache.
- **Sharper maps:** satellite imagery (Satellite, Hybrid) loads one zoom level deeper on HiDPI screens; tile levels are rounded instead of floored (at most ~1.4× scaling) and drawn with mipmapped filtering.
- **Readable secondary text:** dimmed text is lifted to 7:1 contrast on every panel surface (dark `muted` theme colours were hard to read), and text on accent buttons picks black or white by contrast.

## 0.3.0 — 2026-12-01

- Interactive OpenStreetMap **World** & **6 Continent** tabs (`Ctrl+2`–`Ctrl+8`: World, Europe, North America, South America, Asia, Africa, Oceania with seamless ±180° wrapping) alongside the animated **Atlas 3D** globe (`Ctrl+1`).
- **7 switchable map skins** (`Dark Matter`, `Voyager`, `Standard OSM`, `Positron Light`, `Satellite`, `Hybrid`, `Terrain`) that style both the 2D OpenStreetMap map and the 3D Earth globe texture, with per-skin attribution and a compact switcher on narrower stages.
- Crisp Natural Earth vector **Country Borders** overlay toggleable over every map skin, plus a **Continent only / All world** station scope toggle.
- Deterministic country-centroid placement for stations lacking GPS tags and proportional touchpad scroll zooming.
- Security & robustness hardening: rate-limited async tile cache with PNG/JPEG decompression-bomb validation (`≤512×512`), stream URL blocking for loopback/LAN/`localhost`/`*.local`/non-standard numeric IPv4 literals, HTTPS-only Radio Browser redirect enforcement with body timeouts, and `mpv --load-unsafe-playlists=no`.
- Updated all 8 built-in interface languages (`en`, `de`, `fr`, `es`, `it`, `pt`, `nl`, `pl`).

## 0.2.0 — 2026-12-01

- Active on-air bar icon indicator (`-active-symbolic` with broadcast signal waves) whenever a radio station is playing, including while the window is closed/hidden.
- Background playback: closing the window while a station is playing hides the window and keeps streaming until stopped; closing while stopped exits cleanly.
- Bar icon right-click menu now includes **Play** (enabled when a station was previously selected and is paused/stopped, even after app restart), **Pause**, and **Stop** via silent `--control` actions that never steal focus or pop open the window.
- Fully resizable window (440×400 minimum up to 4K) with responsive toolbar, adaptive two-row narrow Now Playing bar with separate Play/Pause and Stop buttons, draggable side-panel splitters, and paused globe rendering while hidden.

## 0.1.2 — 2026-12-01

- Clip globe beacons and shader output strictly to the globe viewport so zoomed-in station pins never overlap surrounding toolbars.

## 0.1.1 — 2026-12-01

- Added native bar icon (`bar/`): SNI tray (`maprisma-radio-tray`) for Hyprland / Maprisma Shell and KDE Plasma plus COSMIC panel applet (`maprisma-radio-applet`).
- Symbolic globe icons (`-symbolic` and accent `-active-symbolic`) with 8-language tooltips and tray menu (`Open Maprisma Radio`, `Settings…`, `Quit tray`).

## 0.1.0 — 2026-12-01

- Interactive 3D Earth globe (`Erdkugel`) powered by a custom GLSL raycast sphere shader (`shaders/earth.frag`) and runtime-tinted Natural Earth 50m coastline + country border texture.
- Mouse-drag rotation with momentum inertia, scroll-wheel zoom (`0.85×`–`6.0×`), double-click fly-to, idle auto-rotation toggle, glowing station clusters, hover tooltips, and pulsing active broadcast beacon.
- International station directory via `radio-browser.info` with mirror failover, atomic disk cache, live remote search fallback, and built-in starter stations.
- Instant category filtering across both globe and station drawer (`All`, `News`, `Jazz`, `Rock`, `Pop`, `Classical`, `Electronic`, `Chill & Lo-Fi`, `Hip-Hop & Soul`, `Blues`, `Metal`, `Folk & Country`, `World & Latin`, `Talk & Culture`, `Sports`).
- Collapsible, searchable, drag-to-reorder Favorites rail with custom nicknames, `1`–`9` quick-play shortcuts, show-on-globe, and removal with Undo.
- Isolated system `mpv` JSON IPC audio engine with strict HTTP(S) URL validation, live ICY `StreamTitle` display, codec/bitrate badge, reconnect backoff, and clean teardown.
- Native Maprisma Linux desktop integration via `maprisma-kit` v0.3.0 (single-instance RGBA GTK runner, see-through/glassy window support, Esc rule 5a, remembered window geometry, F12 screenshots, and 8 languages).
