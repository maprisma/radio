# Changelog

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
