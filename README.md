# Maprisma Radio

Stream international radio stations on an interactive 3D Earth globe (`Erdkugel`), built for Linux desktops in the Maprisma app family.

## Features

- **Interactive 3D Earth Globe**: GPU raycast sphere shader (`shaders/earth.frag`) paired with a runtime-tinted Natural Earth 50m coastline + country border texture that matches your live Maprisma desktop theme (Light, Dark, COSMIC, KDE, Hyprland, and Glassy/Transparent windows).
  - Mouse drag rotation with smooth momentum inertia
  - Scroll-wheel zoom (`0.85×`–`6.0×`) and double-click fly-to
  - Glowing station beacons & spatial clustering that resolves into individual cities as you zoom in
  - Animated radar pulse ring on the currently streaming station
- **Global Radio Directory**: Powered by the community-maintained [Radio Browser API](https://www.radio-browser.info/) with mirror discovery/failover, atomic local disk caching, live remote search fallback, and a built-in starter list for instant/offline launch.
- **Category Filters**: Filter both the 3D globe and station list instantaneously by genre (`All`, `News`, `Jazz`, `Rock`, `Pop`, `Classical`, `Electronic`, `Chill & Lo-Fi`, `Hip-Hop & Soul`, `Blues`, `Metal`, `Folk & Country`, `World & Latin`, `Talk & Culture`, `Sports`).
- **Manageable, Searchable Favorites**: Dedicated collapsible Favorites rail with its own search bar, drag-to-reorder, custom nicknames, quick-play keyboard slots `1`–`9`, show-on-globe, and removal with Undo.
- **Reliable Linux Audio (`mpv` IPC)**: Isolated `--no-video --no-config --ytdl=no` mpv backend over UNIX JSON IPC, fed only through the local stream relay (see [Network and playback](#network-and-playback)), with live ICY `StreamTitle` display, codec/bitrate telemetry, reconnect backoff, and clean shutdown.
- **Network safety**: every web request (Radio Browser, Topic Search, map tiles) and every stream connection resolves the host once, refuses hosts with any private/loopback/link-local/CGNAT/NAT64 answer and connects to the checked IP (TLS keeps the real host name, every redirect is checked the same way, no proxy). mpv itself only ever talks to the app on `127.0.0.1`.
- **Station menu**: one menu ("…" button or right click) in Favorites, Recent and the station list/search results: Play, Programme…, Schedule start…, Show on map, Open website, Copy stream URL, Add to / Remove from favorites, and for favorites Rename… and Set group….
- **Scheduled starts**: start a station later — once, daily, on weekdays, at weekends or on chosen days — optionally stopping after 15 min to 12 h (with the sleep timer's 10-second fade). The **Schedule** page (clock button in the header with the number of waiting starts, `maprisma-radio --page schedule`, tray menu "Schedule…") lists them by Today / Tomorrow / Later / Off & past with enable switches, Edit, Delete with Undo and "Pause all". Starts also work while the app is closed (see [Scheduled starts](#scheduled-starts)); the bar icon shows a clock while a start is waiting.
- **Programme guides**: "Programme…" in the station menu shows today's and the next days' programmes of public stations (Deutschlandradio, ARD, BBC, Global, NPO, ORF, AzuraCast) with a clock toggle to start a station when a programme begins (see [Programme guides](#programme-guides)).
- **Ask AI › Programme & schedule**: ask what is on ("Jazz shows this weekend") or say when to start a station ("Start WDR 5 tomorrow at 7 for an hour"); the app checks the AI's intent, resolves stations and times itself, and creates, lists, changes or deletes starts with Undo.
- **Maprisma Desktop Integration**: Single-instance GTK runner (`com.maprisma.Radio`), see-through/glassy window support (`~/.config/maprisma/windows.json`), Esc rule 5a, remembered window size/position, F12 screenshots, and 8 built-in languages (`en, de, fr, es, it, pt, nl, pl`).

## Network and playback

mpv never receives a remote URL. Every playback (live station, on-demand episode, custom stream, imported favorites or playlists) starts a **per-play local relay**:

- **The relay** is an HTTP server bound to `127.0.0.1` on a random port. It only answers `GET` requests whose path carries this play's random 128-bit token (constant-time compare); anything else gets `404`, other methods `405`. It stops on stop, next station, error, end of episode and quit.
- **mpv** gets only the relay URL (sent over IPC with `loadfile`; its command line has no URL) and options that keep it there: `--ytdl=no`, `--load-unsafe-playlists=no`, `--demuxer=lavf` (mpv's own playlist parser is not used), `--curl-max-redirects=0`, `--stream-lavf-o=max_redirects=0,protocol_whitelist=[http,tcp]`, `--demuxer-lavf-o=protocol_whitelist=[http,tcp,crypto],format_whitelist=[…audio containers and HLS…]` (no DASH, concat or other manifest demuxers), no proxy (proxy variables are removed from mpv's environment).
- **Upstream** connections are made only by the app's hardened client: the host is resolved once, refused when any answer is private, loopback, link-local, CGNAT, NAT64/6to4/Teredo, multicast or reserved, and the socket connects to the checked IP (TLS verifies the real host name). Redirects are followed by the relay itself — at most 5 hops, each one checked and pinned again. Response headers are capped (32 KiB), the body is streamed with backpressure (no size cap for live streams, an idle timeout instead).
- **Headers**: upstream gets only `Range`, `Icy-MetaData` and the app's user agent; mpv gets only `Content-Type`, `Content-Length`, `Content-Range`, `Accept-Ranges` and `icy-name/genre/br/metaint/description` (cleaned to printable ASCII, length capped). Seeking (`Range`) and now-playing titles (ICY metadata) keep working.
- **Playlists**: `.pls` and `.m3u` (also when served under another type) are read by the app (bounded), every entry is checked with the same rule, and the first good entry plays. **HLS** (`#EXTM3U` with `#EXT-X-` tags): the relay rewrites every URI — variant playlists, media segments, `EXT-X-KEY`, `EXT-X-MAP`, `EXT-X-MEDIA` and the other URI tags, relative or absolute — to relay URLs with their own random ids, and fetches each one through the hardened client when mpv asks for it; a playlist with a URI-bearing tag the relay does not know is refused, and a variant URL that does not answer with HLS is refused too. Tags with attributes are re-emitted in a strict canonical form (playlists with backslashes, control characters or attribute lists outside that form are refused, `#EXTINF` titles are dropped), so ffmpeg reads exactly what the relay checked, and a final check makes sure every URL left in the relayed playlist points to the relay. Every body is classified from its first bytes (also behind leading ID3 tags, as ffmpeg's probe does) before anything reaches mpv; a body that does not start in time is an error. Relay URLs never end in `.m3u8`/`.pls` (or another manifest extension) and never carry a playlist content type, except for playlists the relay rewrote itself. **DASH (`.mpd`)** and other manifest types (XML, ASX, ffconcat, HTML) are refused with a message.
- **Errors** (blocked address, playlist without a public entry, unsupported manifest, unknown HLS tag, bad headers, too many redirects) are shown in the Now Playing bar in all 8 languages; the relay runs inside the app's event loop and a failing stream never takes the window down.

## Scheduled starts

Scheduled starts live in `~/.config/maprisma-radio/schedules.json` (private `0600`, written atomically under `schedules.json.lock`, read without following links, at most 256 KiB / 100 entries). Each entry keeps a snapshot of the station (its stream URL is checked again on every load), the repeat rule and a precomputed `next_fire_epoch` (UTC seconds) that the bar icon reads directly. One-shot starts store their exact UTC instant; repeating starts store the wall-clock time and are computed in the **system time zone** (Dart has no IANA database built in, so the app does not add one): when the clock springs forward the start moves to the first valid minute after the gap, when it falls back it fires only at the first of the two times.

**While the app is closed** one systemd user timer per account fires the earliest start. The app writes exactly two units into `$XDG_CONFIG_HOME/systemd/user/` and manages them with `systemctl --user`:

- `maprisma-radio-schedule.service` — static, no user data: `ExecStart=<installed maprisma-radio> --control run-scheduled`, `ConditionPathExists=` that binary, `Requisite=`/`After=graphical-session.target`, `Type=simple` (the app runs inside the service while it plays).
- `maprisma-radio-schedule.timer` — only `OnCalendar=<YYYY-MM-DD HH:MM:SS> UTC` of the earliest enabled start, `AccuracySec=1s`, `Persistent=true` (a start missed while the PC was off or asleep is checked once at the next boot/resume), `WantedBy=timers.target`.

The service starts the app in your graphical session, so the session must share its display variables (`WAYLAND_DISPLAY`/`DISPLAY`) with the systemd user manager — Plasma, COSMIC, GNOME and uwsm-based Hyprland sessions do. The timer is rewritten after every change and every start (`daemon-reload`, `enable`, `restart`); with nothing enabled, or with **Pause all**, it is disabled and both files are removed. The units are only written by an installed `maprisma-radio` binary whose canonical path contains nothing but `[A-Za-z0-9._/+-]`; development and test runs never write them. To remove everything by hand: `systemctl --user disable --now maprisma-radio-schedule.timer`, delete the two files and run `systemctl --user daemon-reload`.

`maprisma-radio --control run-scheduled` starts the app **hidden** (like `--control play`) or, when it already runs, hands the request to the running window over D-Bus. The dispatcher takes entries due within 30 s: a start up to 10 minutes late still plays (longer when its programme or its "stop after" is still running); later ones are marked **Missed** with one desktop notification. At most one start plays per run (the most recent one; in the same minute the earliest created wins, the other is **Skipped**). The stream start is tried 3 times, 5 s apart (the network may still be coming up after a resume), then marked **Error** with a notification. A hidden start shows a desktop notification (`notify-send`), a visible window a toast; the window is never raised. A "stop after" fades out and stops; when the app was started hidden by the timer and never shown, it quits afterwards — and at once when nothing was due. Stopping, pausing or switching stations yourself cancels the automatic stop. While the app runs it also checks every 15 s, because systemd drops a timer that elapses while its service is still running. A sleeping PC is not woken.

## Programme guides

Programme data comes from a built-in registry, `data/programme_sources.json` (compiled into the app by `tools/gen-programme-sources`): 205 stations on every continent — Deutschlandradio, ARD (BR, HR, MDR, rbb, Radio Bremen, SR, SWR, WDR), BBC, Global, NPO, ORF and Sveriges Radio in Europe, ABC in Australia, four NPR member stations (NPR Composer) in the US, and 24 AzuraCast stations worldwide — each with the provider's programme-information address and its continent. A station is matched by its stream host and path, then by an exact name (country must agree), then by its homepage host. Streams served by AzuraCast (`https://<host>/listen/<station>/…`) are asked for their schedule on their own host; a miss is remembered for 7 days.

- **Fetching**: only when you open "Programme…", press Refresh or ask in Ask AI › Programme & schedule — never in the background. Requests go over HTTPS to the provider's listed hosts only (AzuraCast: the stream's own host), through the hardened client (public addresses only, connect to the checked IP), with same-host redirects only, no cookies, a neutral user agent and a 1 MiB cap per response. RadioDNS SPI files are read for the day before and the day itself in the provider's time zone; XML with a DOCTYPE or entities is refused, and depth and element counts are capped.
- **Data**: titles, subtitles and descriptions are shown as sent, only cleaned (control and bidi characters removed) and capped (descriptions at 600 characters); genres come from the TV-Anytime / ORF categories via a fixed map. Every view names its source ("Programme data: ARD (WDR)").
- **Time zones**: file days and wall-clock times outside the EU rule (ABC, NPR Composer, guide lists with other `file_timezone`s) are read from the system tz database (`/usr/share/zoneinfo`, including its rules for years after the last listed transition). Without that database such zones fall back to UTC, so those guides may be shifted by the zone's offset.
- **Cache**: `~/.cache/maprisma-radio/programme_cache.json` (private `0600`, written atomically): today 30 min, other days 6 h, "no guide" answers 6 h, at most 64 stations / 4 MiB.
- **Ask AI › Programme & schedule**: the helper only gets your sentence, the current time, weekday and zone, a 14-day calendar, the numbered names of your favorites and known stations, and the JSON schema; it answers with an intent that the app validates strictly (re-asked once when invalid, otherwise the built-in German/English rule parser takes over). Stations, days, times and ranges are resolved by the app. A programme search reads at most 60 guide files per Ask (4 per host) from the named stations — or from your favorites and the public stations of your locale's and your favorites' countries — and shows at most 200 rows. Only when more than 30 programmes match, an optional second pass sends at most 40 candidate lines inside an `<epg_data>` block marked as untrusted and gets back ids only.

### Guide updates and continent station lists

Settings › **Programme guides & stations** has one row per continent (Europe, North America, South America, Asia, Africa, Oceania): how many of its stations are in your list, how many stations it has programme guides for, when it was last updated, an on/off switch and **Update**. **Check for updates** and **Update all** sit above the rows. Nothing is downloaded until you click one of these buttons; the app never checks on its own.

- **Hosts contacted**: guide lists come only from `https://raw.githubusercontent.com/maprisma/radio/main/guides/` (`index.json`, `index.json.sig`, `<continent>.json`), through the same hardened client as the guides themselves (public addresses only, same-host redirects, no cookies), capped at 64 KiB for the index, 4 KiB for the signature and 1 MiB per list. The station part of **Update** asks the Radio Browser mirrors the app already uses (`/json/stations/bycountrycodeexact/<CC>`, at most 60 countries per continent and 1500 stations kept); no other host is contacted.
- **Signature**: `index.json` is signed with the developer's Ed25519 key (`ssh-keygen -Y sign -n radio-guides`, principal `guides@radio`, key fingerprint `SHA256:2r1zaEzpkQejNBRNSf4w5KL39N77YfaGpmzvGC1KiOo`); the public key is built into the app and the signature is checked in pure Dart (no `ssh-keygen` needed). Each continent list is covered by its SHA-256 in the signed index. An index with another format, or an older version than the one installed, is refused; a list whose checksum does not match is refused and the previous one stays.
- **Data only**: a list has the format of `data/programme_sources.json` plus its continent, and is checked as strictly as the built-in registry: only known provider types and fields, plain public DNS host names (no IP addresses, no ports other than 443, no user info), HTTPS addresses on the provider's own hosts (AzuraCast: the station's own host, with the built-in stream pattern only), at most 2000 stations and 50 providers, capped string lengths. Anything else drops that provider or station. Lists contain programme guide addresses and station data — never code.
- **Storage**: verified lists are kept in `~/.config/maprisma-radio/guides/` (folder `0700`, files `0600`, written atomically) with `state.json` (index version, and per continent the checksum, update times and the switch). An installed continent replaces the built-in entries of that continent; a switched-off continent shows no programme guides at all. Station updates replace that continent's entries in the station cache and keep the others.
- **For the developer**: `tools/guides/mkguides.py data/programme_sources.json <out>` writes the continent lists and `index.json` (version + 1); `tools/guides/sign-guides.sh <out>` signs the index with `~/.ssh/radio-guides` and verifies it. Commit the folder as `guides/` on `main`.

## Keyboard Shortcuts

- `/` — Focus global search
- `Space` — Play / Stop
- `F` — Toggle favorite on active station
- `1`–`9` — Quick-play saved favorites 1–9
- `Arrow keys` — Rotate the globe
- `+` / `-` — Zoom globe in / out
- `Esc` — Close settings / drawer / search, then hide window
- `F12` — Save window screenshot to `~/Pictures/Maprisma Radio`

## Build & Local Install

Requires Flutter Linux desktop SDK and `mpv`.

```bash
export PATH="/mnt/Data/flutter/bin:$PATH"
tools/gen-translations
tools/i18n-keys --check
(cd packages/maprisma_radio_core && dart pub get && dart analyze && dart test)  # relay_mpv_test runs the installed mpv silently (null audio output)
(cd flutter_app && flutter pub get && flutter analyze && flutter test)
tools/install-local
```
