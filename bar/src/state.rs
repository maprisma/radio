//! Window visibility and playback state from `$XDG_RUNTIME_DIR/maprisma-radio/`, and the
//! waiting scheduled starts from `~/.config/maprisma-radio/schedules.json`.
use crate::i18n::{tr, trf};
use crate::paths::{Paths, read_regular_file};
use std::path::Path;

const MAX_PLAYBACK_BYTES: u64 = 4096;
const MAX_LAST_STATION_BYTES: u64 = 8192;
const MAX_FAVORITES_BYTES: u64 = 4 * 1024 * 1024;
const MAX_MENU_FAVORITES: usize = 40;
/// `schedules.json` cap (the app writes at most this much).
pub const MAX_SCHEDULES_BYTES: u64 = 256 * 1024;
/// At most this many entries are looked at (the app keeps 100).
const MAX_SCHEDULE_ENTRIES: usize = 100;
/// Longest station name or song title shown in a menu or tooltip (characters).
pub const MAX_LABEL_CHARS: usize = 256;

/// One-line label text from the app's files: control characters (C0/C1, line breaks)
/// become spaces, whitespace runs collapse, at most [`MAX_LABEL_CHARS`] characters.
pub fn clean_label(text: &str) -> String {
    let mut out = String::with_capacity(text.len().min(MAX_LABEL_CHARS * 4));
    let mut count = 0;
    let mut pending_space = false;
    for ch in text.chars() {
        if ch.is_control() || ch.is_whitespace() {
            pending_space = !out.is_empty();
            continue;
        }
        if pending_space {
            if count + 1 >= MAX_LABEL_CHARS {
                break;
            }
            out.push(' ');
            count += 1;
            pending_space = false;
        }
        if count >= MAX_LABEL_CHARS {
            break;
        }
        out.push(ch);
        count += 1;
    }
    out
}

/// The window's process as its pid or playback file names it (the kit's `pidfile`).
pub use maprisma_kit_applet::pidfile::{Process, parse_pid_file, start_time};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum PlaybackStatus {
    Playing,
    Paused,
    #[default]
    Stopped,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct PlaybackState {
    pub status: PlaybackStatus,
    pub station: Option<String>,
    pub title: Option<String>,
    pub has_station: bool,
}

/// The process is the Radio window (same start time, the name maprisma-radio).
pub fn window_alive(proc: &Path, p: Process) -> bool {
    maprisma_kit_applet::pidfile::alive(proc, p, crate::programs::WINDOW)
}

pub fn shown(paths: &Paths, proc: &Path) -> bool {
    Reader::default().shown(paths, proc)
}

pub fn parse_playback_file(text: &str) -> Option<(Process, PlaybackState)> {
    let value: serde_json::Value = serde_json::from_str(text).ok()?;
    let obj = value.as_object()?;
    let pid = obj.get("pid")?.as_u64().and_then(|p| u32::try_from(p).ok()).filter(|p| *p > 0)?;
    let start = obj.get("start")?.as_u64().filter(|s| *s > 0)?;
    let status = match obj.get("status")?.as_str()? {
        "playing" => PlaybackStatus::Playing,
        "paused" => PlaybackStatus::Paused,
        "stopped" => PlaybackStatus::Stopped,
        _ => return None,
    };
    let station = obj.get("station").and_then(|v| v.as_str()).map(clean_label).filter(|s| !s.is_empty());
    let title = obj.get("title").and_then(|v| v.as_str()).map(clean_label).filter(|s| !s.is_empty());
    let has_station = obj.get("has_station").and_then(|v| v.as_bool()).unwrap_or(station.is_some());
    Some((Process { pid, start }, PlaybackState { status, station, title, has_station }))
}

pub fn parse_last_station(text: &str) -> Option<String> {
    let value: serde_json::Value = serde_json::from_str(text).ok()?;
    let obj = value.as_object()?;
    let name = clean_label(obj.get("name")?.as_str()?);
    let stream_url = obj.get("streamUrl")?.as_str()?.trim();
    if name.is_empty() || stream_url.is_empty() {
        return None;
    }
    Some(name)
}

pub fn playback(paths: &Paths, proc: &Path) -> PlaybackState {
    Reader::default().playback(paths, proc)
}

/// [shown] and [playback] for a bar that looks every second: each file is read again only when
/// it changed; whether the window it names still runs is checked every time.
#[derive(Default)]
pub struct Reader {
    pid: maprisma_kit_applet::pidfile::PidReader,
    playback: crate::stamp::Cached<Option<(Process, PlaybackState)>>,
    last_station: crate::stamp::Cached<Option<String>>,
}

impl Reader {
    pub fn shown(&mut self, paths: &Paths, proc: &Path) -> bool {
        let Some(file) = paths.pid_file() else { return false };
        self.pid.shown(&file, proc, crate::programs::WINDOW)
    }

    pub fn playback(&mut self, paths: &Paths, proc: &Path) -> PlaybackState {
        if let Some(file) = paths.playback_file()
            && let Some((process, state)) =
                self.playback.get(&file, |f| read_regular_file(f, MAX_PLAYBACK_BYTES).as_deref().and_then(parse_playback_file))
            && window_alive(proc, *process)
        {
            return state.clone();
        }
        let last = self.last_station.get(&paths.last_station_file(), |f| {
            read_regular_file(f, MAX_LAST_STATION_BYTES).as_deref().and_then(parse_last_station)
        });
        match last {
            Some(name) => PlaybackState { status: PlaybackStatus::Stopped, station: Some(name.clone()), title: None, has_station: true },
            None => PlaybackState::default(),
        }
    }
}

/// Waiting scheduled starts: how many, and the soonest one (UTC seconds, station name).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ScheduleSummary {
    pub pending: usize,
    pub next: Option<(i64, String)>,
}

/// Enabled entries of `schedules.json` as `(next_fire_epoch, station name)`; nothing when
/// paused. Only the precomputed `next_fire_epoch` is used (no recurrence rules here).
pub fn parse_schedules(text: &str) -> Vec<(i64, String)> {
    let Ok(value) = serde_json::from_str::<serde_json::Value>(text) else { return vec![] };
    let Some(obj) = value.as_object() else { return vec![] };
    if obj.get("paused").and_then(|v| v.as_bool()) == Some(true) {
        return vec![];
    }
    let Some(entries) = obj.get("entries").and_then(|v| v.as_array()) else { return vec![] };
    let mut out = Vec::new();
    for entry in entries.iter().take(MAX_SCHEDULE_ENTRIES) {
        let Some(e) = entry.as_object() else { continue };
        if e.get("enabled").and_then(|v| v.as_bool()) != Some(true) {
            continue;
        }
        let Some(next) = e.get("next_fire_epoch").and_then(|v| v.as_i64()).filter(|n| *n > 0) else { continue };
        let Some(station) = e.get("station").and_then(|v| v.as_object()) else { continue };
        let name = ["customName", "custom_name", "name"]
            .iter()
            .filter_map(|k| station.get(*k).and_then(|v| v.as_str()))
            .map(clean_label)
            .find(|n| !n.is_empty());
        if let Some(name) = name {
            out.push((next, name));
        }
    }
    out
}

/// Summary of the entries waiting after `now`.
pub fn summarize(entries: &[(i64, String)], now: i64) -> ScheduleSummary {
    let mut pending = 0;
    let mut next: Option<&(i64, String)> = None;
    for e in entries.iter().filter(|e| e.0 > now) {
        pending += 1;
        if next.is_none_or(|n| e.0 < n.0) {
            next = Some(e);
        }
    }
    ScheduleSummary { pending, next: next.cloned() }
}

/// Reads `schedules.json` on every tick, but parses it only when its size, inode or
/// modification time changed (no links, no FIFOs, 256 KiB cap).
#[derive(Default)]
pub struct ScheduleReader {
    key: Option<(u64, u64, i64, i64)>,
    entries: Vec<(i64, String)>,
}

impl ScheduleReader {
    pub fn summary(&mut self, paths: &Paths, now: i64) -> ScheduleSummary {
        use std::os::unix::fs::MetadataExt;
        let file = paths.schedules_file();
        let key = std::fs::symlink_metadata(&file)
            .ok()
            .filter(|m| m.file_type().is_file())
            .map(|m| (m.ino(), m.len(), m.mtime(), m.mtime_nsec()));
        if key != self.key {
            self.entries = match key {
                Some(_) => read_regular_file(&file, MAX_SCHEDULES_BYTES).map(|t| parse_schedules(&t)).unwrap_or_default(),
                None => vec![],
            };
            self.key = key;
        }
        summarize(&self.entries, now)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FavoriteKind {
    Station,
    Podcast,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FavoriteEntry {
    pub kind: FavoriteKind,
    pub id: String,
    pub label: String,
}

fn clean_id(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > 160 || trimmed.chars().any(|c| c.is_control() || c.is_whitespace()) {
        return None;
    }
    Some(trimmed.to_string())
}

/// Parses favorite stations and podcasts from `favorites.json`.
pub fn parse_favorites(text: &str) -> Vec<FavoriteEntry> {
    let Ok(value) = serde_json::from_str::<serde_json::Value>(text) else { return vec![] };
    let mut out = Vec::new();
    let stations = value.get("favorites").and_then(|v| v.as_array()).or_else(|| value.as_array());
    if let Some(arr) = stations {
        for entry in arr {
            if out.len() >= MAX_MENU_FAVORITES {
                break;
            }
            let Some(obj) = entry.as_object() else { continue };
            let Some(id) = obj.get("uuid").and_then(|v| v.as_str()).and_then(clean_id) else { continue };
            let label = ["customName", "custom_name", "name"]
                .iter()
                .filter_map(|k| obj.get(*k).and_then(|v| v.as_str()))
                .map(clean_label)
                .find(|n| !n.is_empty());
            if let Some(label) = label {
                out.push(FavoriteEntry { kind: FavoriteKind::Station, id, label });
            }
        }
    }
    if let Some(pods) = value.get("podcasts").and_then(|v| v.as_array()) {
        for entry in pods {
            if out.len() >= MAX_MENU_FAVORITES {
                break;
            }
            let Some(obj) = entry.as_object() else { continue };
            let Some(id) = obj.get("id").and_then(|v| v.as_str()).and_then(clean_id) else { continue };
            let Some(label) = obj.get("title").and_then(|v| v.as_str()).map(clean_label).filter(|n| !n.is_empty()) else {
                continue;
            };
            out.push(FavoriteEntry { kind: FavoriteKind::Podcast, id, label });
        }
    }
    out
}

#[derive(Default)]
pub struct FavoritesReader {
    key: Option<(u64, u64, i64, i64)>,
    entries: Vec<FavoriteEntry>,
}

impl FavoritesReader {
    pub fn entries(&mut self, paths: &Paths) -> &[FavoriteEntry] {
        use std::os::unix::fs::MetadataExt;
        let file = paths.favorites_file();
        let key = std::fs::symlink_metadata(&file)
            .ok()
            .filter(|m| m.file_type().is_file())
            .map(|m| (m.ino(), m.len(), m.mtime(), m.mtime_nsec()));
        if key != self.key {
            self.entries = match key {
                Some(_) => read_regular_file(&file, MAX_FAVORITES_BYTES).map(|t| parse_favorites(&t)).unwrap_or_default(),
                None => vec![],
            };
            self.key = key;
        }
        &self.entries
    }
}

/// Seconds since the epoch.
pub fn now_epoch() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// Short weekday names, Sunday first (`tm_wday`), shared with the app's translations.
pub const WEEKDAYS: [&str; 7] = [
    /*i18n*/ "Sun",
    /*i18n*/ "Mon",
    /*i18n*/ "Tue",
    /*i18n*/ "Wed",
    /*i18n*/ "Thu",
    /*i18n*/ "Fri",
    /*i18n*/ "Sat",
];

/// "Wed 07:00" of `epoch` in the local time zone.
pub fn local_weekday_time(epoch: i64) -> String {
    let t: libc::time_t = epoch as libc::time_t;
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    if unsafe { libc::localtime_r(&t, &mut tm) }.is_null() {
        return String::new();
    }
    let day = WEEKDAYS.get(tm.tm_wday as usize).copied().unwrap_or("");
    format!("{} {:02}:{:02}", tr(day), tm.tm_hour, tm.tm_min)
}

/// Tooltip line "Next: {station} · {Wed 07:00}" (+ " (+N)" when more are waiting).
pub fn schedule_line(schedule: &ScheduleSummary) -> Option<String> {
    let (epoch, station) = schedule.next.as_ref()?;
    let mut line = trf("Next: {0} · {1}", &[station, &local_weekday_time(*epoch)]);
    if schedule.pending > 1 {
        line.push_str(&format!(" (+{})", schedule.pending - 1));
    }
    Some(line)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Look {
    Playing,
    Idle,
    /// Idle with a scheduled start waiting.
    Scheduled,
}

pub fn look(playback: &PlaybackState) -> Look {
    if playback.status == PlaybackStatus::Playing { Look::Playing } else { Look::Idle }
}

/// Playing wins; otherwise a waiting scheduled start shows the clock icon.
pub fn look_with(playback: &PlaybackState, schedule: &ScheduleSummary) -> Look {
    match look(playback) {
        Look::Idle if schedule.pending > 0 => Look::Scheduled,
        other => other,
    }
}

pub fn icon(look: Look) -> &'static str {
    match look {
        Look::Playing => "io.github.ubruckhaus.CosmicMaprismaRadio-active-symbolic",
        Look::Idle => "io.github.ubruckhaus.CosmicMaprismaRadio-symbolic",
        Look::Scheduled => "io.github.ubruckhaus.CosmicMaprismaRadio-scheduled-symbolic",
    }
}

pub const ALL_ICONS: [Look; 3] = [Look::Idle, Look::Playing, Look::Scheduled];

pub const TEXTS: &[&str] = &[
    "Click to open Maprisma Radio",
    "Click to hide Maprisma Radio",
    "Open Maprisma Radio",
    "Hide Maprisma Radio",
    "Open Widget Player",
    "Open Full App",
    "Favorites",
    "Play",
    "Pause",
    "Stop",
    "Playing",
    "Playing: {0}",
    "Playing: {0} — {1}",
    "Paused",
    "Paused: {0}",
    "Settings…",
    "Quit tray",
    "Next: {0} · {1}",
    "Schedule…",
    "Sun",
    "Mon",
    "Tue",
    "Wed",
    "Thu",
    "Fri",
    "Sat",
];

pub fn status_line(shown: bool, playback: &PlaybackState) -> String {
    let station = playback.station.as_deref().filter(|s| !s.is_empty());
    let title = playback.title.as_deref().filter(|t| !t.is_empty());
    match playback.status {
        PlaybackStatus::Playing => match (station, title) {
            (Some(s), Some(t)) => trf("Playing: {0} — {1}", &[s, t]),
            (Some(s), None) => trf("Playing: {0}", &[s]),
            (None, _) => tr("Playing"),
        },
        PlaybackStatus::Paused => match station {
            Some(s) => trf("Paused: {0}", &[s]),
            None => tr("Paused"),
        },
        PlaybackStatus::Stopped => {
            if shown {
                tr("Click to hide Maprisma Radio")
            } else {
                tr("Click to open Maprisma Radio")
            }
        }
    }
}

/// Text for an SNI `ToolTip` description, which hosts such as KDE Plasma render as rich text:
/// control characters dropped, `& < > " '` escaped, at most 300 characters.
pub fn tooltip_markup_safe(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for ch in text.chars().filter(|c| !c.is_control()).take(300) {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            c => out.push(c),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn labels_are_one_clean_line() {
        assert_eq!(clean_label("  Evil\u{0}FM\r\n\u{7}\u{1b}[31m\u{85}x  "), "Evil FM [31m x");
        let long = format!("{}{}", "é".repeat(300), "tail");
        assert_eq!(clean_label(&long).chars().count(), MAX_LABEL_CHARS);
        assert_eq!(clean_label(&format!("{} {}", "a".repeat(255), "b")), "a".repeat(255));
        assert_eq!(clean_label("\n\t"), "");
        let text = r#"{"pid": 1, "start": 2, "status": "playing", "station": "A\u0000B\nC", "title": "\u0007"}"#;
        let (_, state) = parse_playback_file(text).unwrap();
        assert_eq!(state.station.as_deref(), Some("A B C"));
        assert_eq!(state.title, None);
        let last = r#"{"name": "Line\u2028one\u009b", "streamUrl": "https://x/s"}"#;
        assert_eq!(parse_last_station(last).as_deref(), Some("Line one"));
        assert_eq!(parse_last_station(r#"{"name": "\u0000", "streamUrl": "https://x/s"}"#), None);
    }

    #[test]
    fn schedules_summary_and_look() {
        crate::i18n::set_language("en");
        let text = r#"{"version": 1, "paused": false, "entries": [
            {"id": "sched-000000000001", "enabled": true, "next_fire_epoch": 2000, "station": {"name": "Later FM"}},
            {"id": "sched-000000000002", "enabled": true, "next_fire_epoch": 1500, "station": {"name": "DLF", "customName": "My\u0000DLF\n"}},
            {"id": "sched-000000000003", "enabled": false, "next_fire_epoch": 1200, "station": {"name": "Off"}},
            {"id": "sched-000000000004", "enabled": true, "next_fire_epoch": 900, "station": {"name": "Past"}},
            {"id": "sched-000000000005", "enabled": true, "next_fire_epoch": "1300", "station": {"name": "Bad"}},
            {"id": "sched-000000000006", "enabled": true, "next_fire_epoch": 1300, "station": {"name": "\u0007"}},
            {"id": "sched-000000000007", "enabled": true, "next_fire_epoch": 1300},
            "junk"
        ]}"#;
        let entries = parse_schedules(text);
        assert_eq!(entries.len(), 3);
        let summary = summarize(&entries, 1000);
        assert_eq!(summary.pending, 2);
        assert_eq!(summary.next, Some((1500, "My DLF".into())));
        assert_eq!(summarize(&entries, 5000), ScheduleSummary::default());
        assert_eq!(parse_schedules(&text.replace(r#""paused": false"#, r#""paused": true"#)), vec![]);
        for bad in ["", "[]", r#"{"entries": 5}"#, "null", r#"{"entries": [1, 2]}"#] {
            assert!(parse_schedules(bad).is_empty(), "{bad}");
        }

        let idle = PlaybackState::default();
        let playing = PlaybackState { status: PlaybackStatus::Playing, ..PlaybackState::default() };
        assert_eq!(look_with(&idle, &summary), Look::Scheduled);
        assert_eq!(look_with(&idle, &ScheduleSummary::default()), Look::Idle);
        assert_eq!(look_with(&playing, &summary), Look::Playing);
        assert!(icon(Look::Scheduled).ends_with("-scheduled-symbolic"));

        let line = schedule_line(&summary).unwrap();
        assert!(line.starts_with("Next: My DLF · "), "{line}");
        assert!(line.ends_with(" (+1)"), "{line}");
        assert_eq!(schedule_line(&ScheduleSummary::default()), None);
        let one = ScheduleSummary { pending: 1, next: Some((1500, "A".into())) };
        assert!(!schedule_line(&one).unwrap().contains("(+"));
    }

    #[test]
    fn weekday_time_is_local() {
        crate::i18n::set_language("en");
        let text = local_weekday_time(1_796_212_800);
        let (day, time) = text.split_once(' ').unwrap();
        assert!(WEEKDAYS.contains(&day), "{text}");
        assert_eq!(time.len(), 5);
        assert_eq!(&time[2..3], ":");
    }

    #[test]
    fn schedule_reader_is_bounded_and_cached() {
        let root = temp("schedules");
        let paths = Paths { home: root.clone(), config: root.join("config"), runtime: None };
        std::fs::create_dir_all(&paths.config).unwrap();
        let mut reader = ScheduleReader::default();
        assert_eq!(reader.summary(&paths, 0), ScheduleSummary::default());
        let good = r#"{"entries": [{"enabled": true, "next_fire_epoch": 100, "station": {"name": "FIP"}}]}"#;
        std::fs::write(paths.schedules_file(), good).unwrap();
        assert_eq!(reader.summary(&paths, 0).pending, 1);
        assert_eq!(reader.summary(&paths, 200).pending, 0);
        // a link to a valid file is refused
        let real = root.join("real.json");
        std::fs::write(&real, good).unwrap();
        std::fs::remove_file(paths.schedules_file()).unwrap();
        symlink(&real, paths.schedules_file()).unwrap();
        assert_eq!(reader.summary(&paths, 0), ScheduleSummary::default());
        // oversized
        std::fs::remove_file(paths.schedules_file()).unwrap();
        let pad = " ".repeat(MAX_SCHEDULES_BYTES as usize);
        std::fs::write(paths.schedules_file(), format!("{good}{pad}")).unwrap();
        assert_eq!(reader.summary(&paths, 0), ScheduleSummary::default());
        // a FIFO must not block
        std::fs::remove_file(paths.schedules_file()).unwrap();
        let name = std::ffi::CString::new(paths.schedules_file().into_os_string().into_encoded_bytes()).unwrap();
        assert_eq!(unsafe { libc::mkfifo(name.as_ptr(), 0o600) }, 0);
        assert_eq!(reader.summary(&paths, 0), ScheduleSummary::default());
        // 150 entries: only 100 looked at
        std::fs::remove_file(paths.schedules_file()).unwrap();
        let many: Vec<String> = (0..150)
            .map(|i| format!(r#"{{"enabled": true, "next_fire_epoch": {}, "station": {{"name": "S{i}"}}}}"#, 1000 + i))
            .collect();
        std::fs::write(paths.schedules_file(), format!(r#"{{"entries": [{}]}}"#, many.join(","))).unwrap();
        assert_eq!(reader.summary(&paths, 0).pending, 100);
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn tooltip_text_is_escaped() {
        assert_eq!(
            tooltip_markup_safe("<img src=\"http://x/y\"> & \u{7}a'b"),
            "&lt;img src=&quot;http://x/y&quot;&gt; &amp; a&#39;b"
        );
        assert_eq!(tooltip_markup_safe(&"x".repeat(1000)).len(), 300);
    }
    use std::os::unix::fs::symlink;
    use std::path::PathBuf;

    fn temp(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("radio-bar-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn write_proc(proc: &Path, pid: u32, comm: &str, start: u64) {
        let dir = proc.join(pid.to_string());
        std::fs::create_dir_all(&dir).unwrap();
        let stat = format!(
            "{pid} ({comm}) S 1 {pid} {pid} 0 -1 4194560 100 0 0 0 5 3 0 0 20 0 30 0 {start} 1000 50"
        );
        std::fs::write(dir.join("stat"), stat).unwrap();
        std::fs::write(dir.join("comm"), format!("{comm}\n")).unwrap();
    }

    #[test]
    fn reader_reads_only_changes() {
        let root = temp("reader");
        let proc = root.join("proc");
        let paths = Paths { home: root.clone(), config: root.join("config"), runtime: Some(root.join("run")) };
        std::fs::create_dir_all(root.join("run")).unwrap();
        let mut r = Reader::default();
        assert!(!r.shown(&paths, &proc));
        assert_eq!(r.playback(&paths, &proc), PlaybackState::default());
        std::fs::write(paths.pid_file().unwrap(), "4242 5000\n").unwrap();
        write_proc(&proc, 4242, "maprisma-radio", 5000);
        assert!(r.shown(&paths, &proc), "a new pid file is read");
        let pb = paths.playback_file().unwrap();
        std::fs::write(&pb, r#"{"pid": 4242, "start": 5000, "status": "playing", "station": "A"}"#).unwrap();
        assert_eq!(r.playback(&paths, &proc).station.as_deref(), Some("A"));
        std::fs::write(&pb, r#"{"pid": 4242, "start": 5000, "status": "paused", "station": "B"}"#).unwrap();
        assert_eq!(r.playback(&paths, &proc).status, PlaybackStatus::Paused, "a changed file is read again");
        write_proc(&proc, 4242, "maprisma-radio", 9999);
        assert!(!r.shown(&paths, &proc), "same file, the window gone");
        assert_eq!(r.playback(&paths, &proc), PlaybackState::default());
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn parsing() {
        assert_eq!(parse_pid_file("42 777\n"), Some(Process { pid: 42, start: 777 }));
        assert_eq!(parse_pid_file("42"), None);
        assert_eq!(parse_pid_file("0 777"), None);
        assert_eq!(parse_pid_file(""), None);
    }

    #[test]
    fn looks_and_lines() {
        crate::i18n::set_language("en");
        let stopped = PlaybackState::default();
        let playing_full = PlaybackState {
            status: PlaybackStatus::Playing,
            station: Some("FIP".into()),
            title: Some("Miles Davis - So What".into()),
            has_station: true,
        };
        let playing_station = PlaybackState {
            status: PlaybackStatus::Playing,
            station: Some("FIP".into()),
            title: None,
            has_station: true,
        };
        let playing_bare = PlaybackState {
            status: PlaybackStatus::Playing,
            station: None,
            title: Some("Ignored without station".into()),
            has_station: false,
        };
        let paused_station = PlaybackState {
            status: PlaybackStatus::Paused,
            station: Some("FIP".into()),
            title: None,
            has_station: true,
        };
        let paused_bare = PlaybackState {
            status: PlaybackStatus::Paused,
            station: None,
            title: None,
            has_station: false,
        };

        assert_eq!(look(&playing_full), Look::Playing);
        assert_eq!(look(&paused_station), Look::Idle);
        assert_eq!(look(&stopped), Look::Idle);
        assert!(icon(Look::Playing).ends_with("-active-symbolic"));
        assert!(!icon(Look::Idle).ends_with("-active-symbolic"));
        for l in ALL_ICONS {
            assert!(icon(l).starts_with(crate::APP_ID) && icon(l).ends_with("-symbolic"));
        }

        assert_eq!(status_line(false, &playing_full), "Playing: FIP — Miles Davis - So What");
        assert_eq!(status_line(true, &playing_station), "Playing: FIP");
        assert_eq!(status_line(false, &playing_bare), "Playing");
        assert_eq!(status_line(false, &paused_station), "Paused: FIP");
        assert_eq!(status_line(true, &paused_bare), "Paused");
        assert_eq!(status_line(false, &stopped), "Click to open Maprisma Radio");
        assert_eq!(status_line(true, &stopped), "Click to hide Maprisma Radio");
    }

    #[test]
    fn reading_the_file() {
        let root = temp("read");
        let proc = root.join("proc");
        let paths = Paths { home: root.clone(), config: root.join("config"), runtime: Some(root.join("run")) };
        let file = paths.pid_file().unwrap();
        assert!(!shown(&paths, &proc));
        std::fs::create_dir_all(root.join("run")).unwrap();
        std::fs::write(&file, "4242 5000\n").unwrap();
        write_proc(&proc, 4242, "maprisma-radio", 5000);
        assert!(shown(&paths, &proc));
        write_proc(&proc, 4242, "maprisma-radio", 9999);
        assert!(!shown(&paths, &proc));
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn playback_json_live_and_stale() {
        let root = temp("playback");
        let proc = root.join("proc");
        let paths = Paths { home: root.clone(), config: root.join("config"), runtime: Some(root.join("run")) };
        std::fs::create_dir_all(root.join("run")).unwrap();
        std::fs::create_dir_all(root.join("config")).unwrap();

        let pb_file = paths.playback_file().unwrap();
        std::fs::write(
            &pb_file,
            r#"{"pid": 12345, "start": 526062, "status": "playing", "station": "Radio Paradise", "title": "Pink Floyd - Time", "has_station": true}"#,
        )
        .unwrap();
        write_proc(&proc, 12345, "maprisma-radio", 526062);

        let live = playback(&paths, &proc);
        assert_eq!(
            live,
            PlaybackState {
                status: PlaybackStatus::Playing,
                station: Some("Radio Paradise".into()),
                title: Some("Pink Floyd - Time".into()),
                has_station: true,
            }
        );
        assert_eq!(look(&live), Look::Playing);

        // Stale start_time rejects playback.json and falls back to Stopped (no last_station yet).
        write_proc(&proc, 12345, "maprisma-radio", 999999);
        assert_eq!(playback(&paths, &proc), PlaybackState::default());

        // Wrong comm rejects playback.json even with matching start_time.
        write_proc(&proc, 12345, "other-app", 526062);
        assert_eq!(playback(&paths, &proc), PlaybackState::default());

        // Add last_station.json: stale playback.json now falls back to last_station.
        std::fs::write(
            paths.last_station_file(),
            r#"{"name": "Deutschlandfunk", "streamUrl": "https://stream.example/dlf"}"#,
        )
        .unwrap();
        assert_eq!(
            playback(&paths, &proc),
            PlaybackState {
                status: PlaybackStatus::Stopped,
                station: Some("Deutschlandfunk".into()),
                title: None,
                has_station: true,
            }
        );

        // Oversized playback.json (> 4096 bytes) is rejected and falls back.
        write_proc(&proc, 12345, "maprisma-radio", 526062);
        let pad = "a".repeat(4100);
        std::fs::write(
            &pb_file,
            format!(r#"{{"pid": 12345, "start": 526062, "status": "playing", "station": "{pad}", "has_station": true}}"#),
        )
        .unwrap();
        assert_eq!(playback(&paths, &proc).status, PlaybackStatus::Stopped);
        assert_eq!(playback(&paths, &proc).station.as_deref(), Some("Deutschlandfunk"));

        // Symlinked playback.json is rejected and falls back.
        let target = root.join("real_playback.json");
        std::fs::write(
            &target,
            r#"{"pid": 12345, "start": 526062, "status": "playing", "station": "Symlinked", "has_station": true}"#,
        )
        .unwrap();
        std::fs::remove_file(&pb_file).unwrap();
        symlink(&target, &pb_file).unwrap();
        assert_eq!(playback(&paths, &proc).status, PlaybackStatus::Stopped);
        assert_eq!(playback(&paths, &proc).station.as_deref(), Some("Deutschlandfunk"));

        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn last_station_fallback_rules() {
        let root = temp("last-station");
        let proc = root.join("proc");
        let paths = Paths { home: root.clone(), config: root.join("config"), runtime: Some(root.join("run")) };
        std::fs::create_dir_all(root.join("config")).unwrap();

        // Missing streamUrl or empty name -> ignored.
        std::fs::write(paths.last_station_file(), r#"{"name": "Only Name", "streamUrl": ""}"#).unwrap();
        assert_eq!(playback(&paths, &proc), PlaybackState::default());

        std::fs::write(paths.last_station_file(), r#"{"name": "", "streamUrl": "https://example.com/stream"}"#).unwrap();
        assert_eq!(playback(&paths, &proc), PlaybackState::default());

        // Oversized last_station.json (> 8192 bytes) -> rejected.
        let big = "x".repeat(8200);
        std::fs::write(
            paths.last_station_file(),
            format!(r#"{{"name": "Big", "streamUrl": "https://example.com/{big}"}}"#),
        )
        .unwrap();
        assert_eq!(playback(&paths, &proc), PlaybackState::default());

        // Symlinked last_station.json -> rejected.
        let real = root.join("real_last.json");
        std::fs::write(&real, r#"{"name": "FIP", "streamUrl": "https://stream.example/fip"}"#).unwrap();
        std::fs::remove_file(paths.last_station_file()).unwrap();
        symlink(&real, paths.last_station_file()).unwrap();
        assert_eq!(playback(&paths, &proc), PlaybackState::default());

        // Valid regular file -> Stopped with has_station = true and station = Some(name).
        std::fs::remove_file(paths.last_station_file()).unwrap();
        std::fs::write(paths.last_station_file(), r#"{"name": "FIP", "streamUrl": "https://stream.example/fip"}"#).unwrap();
        assert_eq!(
            playback(&paths, &proc),
            PlaybackState {
                status: PlaybackStatus::Stopped,
                station: Some("FIP".into()),
                title: None,
                has_station: true,
            }
        );

        std::fs::remove_dir_all(&root).unwrap();
    }
}
