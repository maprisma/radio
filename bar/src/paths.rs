//! Settings and runtime pid file locations for Maprisma Radio's bar icon.
use std::path::{Path, PathBuf};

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

    pub fn language(&self) -> String {
        std::fs::read_to_string(self.settings())
            .ok()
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
        assert_eq!(p.pid_file(), Some(PathBuf::from("/run/user/1000/maprisma-radio/window.pid")));
        assert_eq!(p.playback_file(), Some(PathBuf::from("/run/user/1000/maprisma-radio/playback.json")));
        let none = Paths::from(|k| if k == "XDG_RUNTIME_DIR" { Some("run".into()) } else { None });
        assert_eq!(none.pid_file(), None);
        assert_eq!(none.playback_file(), None);
    }
}
