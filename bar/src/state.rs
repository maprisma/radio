//! Window visibility state from `$XDG_RUNTIME_DIR/maprisma-radio/window.pid`.
use crate::i18n::tr;
use crate::paths::Paths;
use std::path::Path;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Process {
    pub pid: u32,
    pub start: u64,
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
    let Ok(meta) = std::fs::symlink_metadata(&file) else { return false };
    if !meta.is_file() || meta.len() > 64 {
        return false;
    }
    match std::fs::read_to_string(&file).ok().as_deref().and_then(parse_pid_file) {
        Some(process) => window_alive(proc, process),
        None => false,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Look {
    Shown,
    Hidden,
}

pub fn look(shown: bool) -> Look {
    if shown { Look::Shown } else { Look::Hidden }
}

pub fn icon(look: Look) -> &'static str {
    match look {
        Look::Shown => "io.github.ubruckhaus.CosmicMaprismaRadio-active-symbolic",
        Look::Hidden => "io.github.ubruckhaus.CosmicMaprismaRadio-symbolic",
    }
}

pub const ALL_ICONS: [Look; 2] = [Look::Hidden, Look::Shown];

pub const TEXTS: &[&str] = &[
    "Click to open Maprisma Radio",
    "Click to hide Maprisma Radio",
    "Open Maprisma Radio",
    "Settings…",
    "Quit tray",
];

pub fn status_line(shown: bool) -> String {
    if shown {
        tr("Click to hide Maprisma Radio")
    } else {
        tr("Click to open Maprisma Radio")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn temp(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("radio-bar-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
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
        assert_eq!(look(true), Look::Shown);
        assert_eq!(look(false), Look::Hidden);
        assert!(icon(Look::Shown).ends_with("-active-symbolic"));
        for l in ALL_ICONS {
            assert!(icon(l).starts_with(crate::APP_ID) && icon(l).ends_with("-symbolic"));
        }
        assert_eq!(status_line(false), "Click to open Maprisma Radio");
        assert_eq!(status_line(true), "Click to hide Maprisma Radio");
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
        let stat = |start: u64| format!("4242 (maprisma-radio) S 1 4242 4242 0 -1 4194560 100 0 0 0 5 3 0 0 20 0 30 0 {start} 1000 50");
        std::fs::create_dir_all(proc.join("4242")).unwrap();
        std::fs::write(proc.join("4242/stat"), stat(5000)).unwrap();
        std::fs::write(proc.join("4242/comm"), "maprisma-radio\n").unwrap();
        assert!(shown(&paths, &proc));
        std::fs::write(proc.join("4242/stat"), stat(9999)).unwrap();
        assert!(!shown(&paths, &proc));
        std::fs::remove_dir_all(&root).unwrap();
    }
}
