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
- **Maprisma Desktop Integration**: Single-instance GTK runner (`com.maprisma.Radio`), see-through/glassy window support (`~/.config/maprisma/windows.json`), Esc rule 5a, remembered window size/position, F12 screenshots, and 8 built-in languages (`en, de, fr, es, it, pt, nl, pl`).

## Network and playback

mpv never receives a remote URL. Every playback (live station, on-demand episode, custom stream, imported favorites or playlists) starts a **per-play local relay**:

- **The relay** is an HTTP server bound to `127.0.0.1` on a random port. It only answers `GET` requests whose path carries this play's random 128-bit token (constant-time compare); anything else gets `404`, other methods `405`. It stops on stop, next station, error, end of episode and quit.
- **mpv** gets only the relay URL (sent over IPC with `loadfile`; its command line has no URL) and options that keep it there: `--ytdl=no`, `--load-unsafe-playlists=no`, `--demuxer=lavf` (mpv's own playlist parser is not used), `--curl-max-redirects=0`, `--stream-lavf-o=max_redirects=0,protocol_whitelist=[http,tcp]`, `--demuxer-lavf-o=protocol_whitelist=[http,tcp,crypto],format_whitelist=[…audio containers and HLS…]` (no DASH, concat or other manifest demuxers), no proxy (proxy variables are removed from mpv's environment).
- **Upstream** connections are made only by the app's hardened client: the host is resolved once, refused when any answer is private, loopback, link-local, CGNAT, NAT64/6to4/Teredo, multicast or reserved, and the socket connects to the checked IP (TLS verifies the real host name). Redirects are followed by the relay itself — at most 5 hops, each one checked and pinned again. Response headers are capped (32 KiB), the body is streamed with backpressure (no size cap for live streams, an idle timeout instead).
- **Headers**: upstream gets only `Range`, `Icy-MetaData` and the app's user agent; mpv gets only `Content-Type`, `Content-Length`, `Content-Range`, `Accept-Ranges` and `icy-name/genre/br/metaint/description` (cleaned to printable ASCII, length capped). Seeking (`Range`) and now-playing titles (ICY metadata) keep working.
- **Playlists**: `.pls` and `.m3u` (also when served under another type) are read by the app (bounded), every entry is checked with the same rule, and the first good entry plays. **HLS** (`#EXTM3U` with `#EXT-X-` tags): the relay rewrites every URI — variant playlists, media segments, `EXT-X-KEY`, `EXT-X-MAP`, `EXT-X-MEDIA` and the other URI tags, relative or absolute — to relay URLs with their own random ids, and fetches each one through the hardened client when mpv asks for it; a playlist with a URI-bearing tag the relay does not know is refused, and a variant URL that does not answer with HLS is refused too. Tags with attributes are re-emitted in a strict canonical form (playlists with backslashes, control characters or attribute lists outside that form are refused, `#EXTINF` titles are dropped), so ffmpeg reads exactly what the relay checked, and a final check makes sure every URL left in the relayed playlist points to the relay. Every body is classified from its first bytes (also behind leading ID3 tags, as ffmpeg's probe does) before anything reaches mpv; a body that does not start in time is an error. Relay URLs never end in `.m3u8`/`.pls` (or another manifest extension) and never carry a playlist content type, except for playlists the relay rewrote itself. **DASH (`.mpd`)** and other manifest types (XML, ASX, ffconcat, HTML) are refused with a message.
- **Errors** (blocked address, playlist without a public entry, unsupported manifest, unknown HLS tag, bad headers, too many redirects) are shown in the Now Playing bar in all 8 languages; the relay runs inside the app's event loop and a failing stream never takes the window down.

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
