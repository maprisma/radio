//! Commands the bar icon launches (argv only, never a shell).
use std::path::{Path, PathBuf};

/// A program with its arguments, started detached (the kit's).
pub use maprisma_kit_applet::programs::Command;
/// The app's program: next to the bar's own, else ~/.local/bin, else on PATH (the kit's).
pub use maprisma_kit_applet::programs::find as program;

pub const WINDOW: &str = "maprisma-radio";

/// Who says "could not start …" on stderr.
pub const WHO: &str = "maprisma-radio bar";

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Programs {
    pub window: PathBuf,
}

impl Programs {
    pub fn find(exe: Option<&Path>, home: &Path) -> Self {
        Programs { window: program(WINDOW, exe, home) }
    }

    pub fn session() -> Self {
        Self::find(std::env::current_exe().ok().as_deref(), &crate::paths::Paths::session().home)
    }

    fn window_with(&self, args: &[&str]) -> Command {
        Command::new(self.window.clone(), args)
    }

    pub fn toggle(&self) -> Command {
        self.window_with(&["--toggle", "--widget"])
    }

    pub fn open(&self) -> Command {
        self.window_with(&["--widget"])
    }

    pub fn open_widget(&self) -> Command {
        self.window_with(&["--view", "widget"])
    }

    pub fn open_full(&self) -> Command {
        self.window_with(&["--view", "full"])
    }

    pub fn play(&self) -> Command {
        self.window_with(&["--control", "play"])
    }

    pub fn play_favorite(&self, uuid: &str) -> Command {
        let arg = format!("play-fav:{uuid}");
        self.window_with(&["--control", &arg])
    }

    pub fn play_podcast(&self, id: &str) -> Command {
        let arg = format!("play-podcast:{id}");
        self.window_with(&["--control", &arg])
    }

    pub fn pause(&self) -> Command {
        self.window_with(&["--control", "pause"])
    }

    pub fn stop(&self) -> Command {
        self.window_with(&["--control", "stop"])
    }

    pub fn settings(&self) -> Command {
        self.window_with(&["--page", "settings"])
    }

    pub fn schedule(&self) -> Command {
        self.window_with(&["--page", "schedule"])
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn commands() {
        let p = Programs { window: "w".into() };
        let args = |c: Command| (c.program.to_string_lossy().into_owned(), c.args.join(" "));
        assert_eq!(args(p.toggle()), ("w".into(), "--toggle --widget".into()));
        assert_eq!(args(p.open()), ("w".into(), "--widget".into()));
        assert_eq!(args(p.open_widget()), ("w".into(), "--view widget".into()));
        assert_eq!(args(p.open_full()), ("w".into(), "--view full".into()));
        assert_eq!(args(p.play()), ("w".into(), "--control play".into()));
        assert_eq!(args(p.play_favorite("u1")), ("w".into(), "--control play-fav:u1".into()));
        assert_eq!(args(p.play_podcast("p1")), ("w".into(), "--control play-podcast:p1".into()));
        assert_eq!(args(p.pause()), ("w".into(), "--control pause".into()));
        assert_eq!(args(p.stop()), ("w".into(), "--control stop".into()));
        assert_eq!(args(p.settings()), ("w".into(), "--page settings".into()));
        assert_eq!(args(p.schedule()), ("w".into(), "--page schedule".into()));
    }
}
