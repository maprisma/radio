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
- **Reliable Linux Audio (`mpv` IPC)**: Isolated `--no-video --no-config --ytdl=no` mpv backend over UNIX JSON IPC with strict HTTP(S) URL validation, live ICY `StreamTitle` display, codec/bitrate telemetry, reconnect backoff, and clean shutdown.
- **Network safety**: every web request (Radio Browser, Topic Search, map tiles) resolves the host once, refuses hosts with any private/loopback/link-local/CGNAT/NAT64 answer and connects to the checked IP (TLS keeps the real host name, redirects are checked the same way, no proxy); stream hosts are checked the same way right before mpv opens them (mpv's own later lookup and redirects stay outside this check).
- **Maprisma Desktop Integration**: Single-instance GTK runner (`com.maprisma.Radio`), see-through/glassy window support (`~/.config/maprisma/windows.json`), Esc rule 5a, remembered window size/position, F12 screenshots, and 8 built-in languages (`en, de, fr, es, it, pt, nl, pl`).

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
(cd packages/maprisma_radio_core && dart pub get && dart analyze && dart test)
(cd flutter_app && flutter pub get && flutter analyze && flutter test)
tools/install-local
```
