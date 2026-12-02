//! Settings and runtime pid file locations for Maprisma Radio's bar icon.
use std::io::Read;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};

/// `settings.json` is read on every tick; anything larger is not ours.
pub const MAX_SETTINGS_BYTES: u64 = 64 * 1024;

/// Reads a small regular file without following a link (`O_NOFOLLOW`) or waiting on a
/// FIFO/device (`O_NONBLOCK`), checks the opened file itself is regular, and reads at
/// most `max_bytes`; `None` for anything else or a larger file.
pub fn read_regular_file(path: &Path, max_bytes: u64) -> Option<String> {
    let file = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC)
        .open(path)
        .ok()?;
    let meta = file.metadata().ok()?;
    if !meta.is_file() || meta.len() > max_bytes {
        return None;
    }
    let mut buf = Vec::new();
    file.take(max_bytes + 1).read_to_end(&mut buf).ok()?;
    if buf.len() as u64 > max_bytes {
        return None; // grew while being read
    }
    String::from_utf8(buf).ok()
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Paths {
    pub home: PathBuf,
    pub config: PathBuf,
    pub runtime: Option<PathBuf>,
}

impl Paths {
    pub fn from(env: impl Fn(&str) -> Option<String>) -> Self {
        let home = PathBuf::from(env("HOME").unwrap_or_else(|| "/".into()));
        let config = match env("XDG_CONFIG_HOME") {
            Some(v) if Path::new(&v).is_absolute() => PathBuf::from(v),
            _ => home.join(".config"),
        };
        let runtime = env("XDG_RUNTIME_DIR")
            .filter(|v| Path::new(v).is_absolute())
            .map(|v| PathBuf::from(v).join("maprisma-radio"));
        Paths { config: config.join("maprisma-radio"), runtime, home }
    }

    pub fn session() -> Self {
        Self::from(|k| std::env::var(k).ok())
    }

    pub fn settings(&self) -> PathBuf {
        self.config.join("settings.json")
    }

    pub fn pid_file(&self) -> Option<PathBuf> {
        self.runtime.as_ref().map(|r| r.join("window.pid"))
    }

    pub fn playback_file(&self) -> Option<PathBuf> {
        self.runtime.as_ref().map(|r| r.join("playback.json"))
    }

    pub fn last_station_file(&self) -> PathBuf {
        self.config.join("last_station.json")
    }

    /// The app's scheduled starts (read directly, the app may be closed).
    pub fn schedules_file(&self) -> PathBuf {
        self.config.join("schedules.json")
    }

    pub fn language(&self) -> String {
        read_regular_file(&self.settings(), MAX_SETTINGS_BYTES)
            .and_then(|t| serde_json::from_str::<serde_json::Value>(&t).ok())
            .and_then(|v| v.get("language").and_then(|l| l.as_str()).map(str::to_string))
            .unwrap_or_else(|| "auto".into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn xdg_and_defaults() {
        let p = Paths::from(|k| match k {
            "HOME" => Some("/home/u".into()),
            "XDG_CONFIG_HOME" => Some("relative".into()),
            "XDG_RUNTIME_DIR" => Some("/run/user/1000".into()),
            _ => None,
        });
        assert_eq!(p.settings(), PathBuf::from("/home/u/.config/maprisma-radio/settings.json"));
        assert_eq!(p.last_station_file(), PathBuf::from("/home/u/.config/maprisma-radio/last_station.json"));
        assert_eq!(p.schedules_file(), PathBuf::from("/home/u/.config/maprisma-radio/schedules.json"));
        assert_eq!(p.pid_file(), Some(PathBuf::from("/run/user/1000/maprisma-radio/window.pid")));
        assert_eq!(p.playback_file(), Some(PathBuf::from("/run/user/1000/maprisma-radio/playback.json")));
        let none = Paths::from(|k| if k == "XDG_RUNTIME_DIR" { Some("run".into()) } else { None });
        assert_eq!(none.pid_file(), None);
        assert_eq!(none.playback_file(), None);
    }

    fn temp(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("radio-bar-paths-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("maprisma-radio")).unwrap();
        dir
    }

    fn paths_in(root: &Path) -> Paths {
        Paths { home: root.to_path_buf(), config: root.join("maprisma-radio"), runtime: None }
    }

    #[test]
    fn language_from_settings() {
        let root = temp("lang");
        let paths = paths_in(&root);
        assert_eq!(paths.language(), "auto");
        std::fs::write(paths.settings(), r#"{"language": "de"}"#).unwrap();
        assert_eq!(paths.language(), "de");
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn hostile_settings_files_are_ignored() {
        let root = temp("hostile");
        let paths = paths_in(&root);
        // oversized: a valid object padded past the cap
        let pad = " ".repeat(MAX_SETTINGS_BYTES as usize);
        std::fs::write(paths.settings(), format!(r#"{{"language": "de"}}{pad}"#)).unwrap();
        assert_eq!(paths.language(), "auto");
        // a link to a valid file
        let real = root.join("real.json");
        std::fs::write(&real, r#"{"language": "fr"}"#).unwrap();
        std::fs::remove_file(paths.settings()).unwrap();
        std::os::unix::fs::symlink(&real, paths.settings()).unwrap();
        assert_eq!(paths.language(), "auto");
        // a FIFO with no writer must not block
        std::fs::remove_file(paths.settings()).unwrap();
        let name = std::ffi::CString::new(paths.settings().into_os_string().into_encoded_bytes()).unwrap();
        assert_eq!(unsafe { libc::mkfifo(name.as_ptr(), 0o600) }, 0);
        assert_eq!(paths.language(), "auto");
        // a folder
        std::fs::remove_file(paths.settings()).unwrap();
        std::fs::create_dir(paths.settings()).unwrap();
        assert_eq!(paths.language(), "auto");
        assert_eq!(read_regular_file(&real, 4), None);
        assert_eq!(read_regular_file(&real, 64).as_deref(), Some(r#"{"language": "fr"}"#));
        std::fs::remove_dir_all(&root).unwrap();
    }
}
