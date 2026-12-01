//! Window visibility and playback state from `$XDG_RUNTIME_DIR/maprisma-radio/`.
use crate::i18n::{tr, trf};
use crate::paths::{Paths, read_regular_file};
use std::path::Path;

const MAX_PLAYBACK_BYTES: u64 = 4096;
const MAX_LAST_STATION_BYTES: u64 = 8192;
const MAX_PID_FILE_BYTES: u64 = 64;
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

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Process {
    pub pid: u32,
    pub start: u64,
}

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

pub fn parse_pid_file(text: &str) -> Option<Process> {
    let mut words = text.split_whitespace();
    let pid = words.next()?.parse::<u32>().ok().filter(|p| *p > 0)?;
    let start = words.next()?.parse::<u64>().ok().filter(|s| *s > 0)?;
    words.next().is_none().then_some(Process { pid, start })
}

pub fn start_time(stat: &str) -> Option<u64> {
    let rest = &stat[stat.rfind(')')? + 1..];
    rest.split_whitespace().nth(19)?.parse().ok()
}

pub fn window_alive(proc: &Path, p: Process) -> bool {
    let dir = proc.join(p.pid.to_string());
    let named = std::fs::read_to_string(dir.join("comm"))
        .map(|c| c.trim_end() == crate::programs::WINDOW)
        .unwrap_or(false);
    named && std::fs::read_to_string(dir.join("stat")).ok().as_deref().and_then(start_time) == Some(p.start)
}

pub fn shown(paths: &Paths, proc: &Path) -> bool {
    let Some(file) = paths.pid_file() else { return false };
    match read_regular_file(&file, MAX_PID_FILE_BYTES).as_deref().and_then(parse_pid_file) {
        Some(process) => window_alive(proc, process),
        None => false,
    }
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
    if let Some(file) = paths.playback_file()
        && let Some(text) = read_regular_file(&file, MAX_PLAYBACK_BYTES)
        && let Some((process, state)) = parse_playback_file(&text)
        && window_alive(proc, process)
    {
        return state;
    }
    if let Some(text) = read_regular_file(&paths.last_station_file(), MAX_LAST_STATION_BYTES)
        && let Some(name) = parse_last_station(&text)
    {
        return PlaybackState {
            status: PlaybackStatus::Stopped,
            station: Some(name),
            title: None,
            has_station: true,
        };
    }
    PlaybackState::default()
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Look {
    Playing,
    Idle,
}

pub fn look(playback: &PlaybackState) -> Look {
    if playback.status == PlaybackStatus::Playing { Look::Playing } else { Look::Idle }
}

pub fn icon(look: Look) -> &'static str {
    match look {
        Look::Playing => "io.github.ubruckhaus.CosmicMaprismaRadio-active-symbolic",
        Look::Idle => "io.github.ubruckhaus.CosmicMaprismaRadio-symbolic",
    }
}

pub const ALL_ICONS: [Look; 2] = [Look::Idle, Look::Playing];

pub const TEXTS: &[&str] = &[
    "Click to open Maprisma Radio",
    "Click to hide Maprisma Radio",
    "Open Maprisma Radio",
    "Hide Maprisma Radio",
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
