//! Commands the bar icon launches (argv only, never a shell).
use std::path::{Path, PathBuf};

pub const WINDOW: &str = "maprisma-radio";

pub fn program(name: &str, exe: Option<&Path>, home: &Path) -> PathBuf {
    if let Some(sibling) = exe.and_then(Path::parent).map(|dir| dir.join(name))
        && sibling.is_file()
    {
        return sibling;
    }
    let local = home.join(".local/bin").join(name);
    if local.is_file() { local } else { PathBuf::from(name) }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Command {
    pub program: PathBuf,
    pub args: Vec<String>,
}

impl Command {
    pub fn spawn(&self) -> std::io::Result<()> {
        let mut child = std::process::Command::new(&self.program)
            .args(&self.args)
            .stdin(std::process::Stdio::null())
            .spawn()?;
        std::thread::spawn(move || {
            let _ = child.wait();
        });
        Ok(())
    }

    pub fn spawn_logged(&self) {
        if let Err(error) = self.spawn() {
            eprintln!("maprisma-radio bar: could not start {}: {error}", self.program.display());
        }
    }
}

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
        Command { program: self.window.clone(), args: args.iter().map(|a| a.to_string()).collect() }
    }

    pub fn toggle(&self) -> Command {
        self.window_with(&["--toggle"])
    }

    pub fn open(&self) -> Command {
        self.window_with(&[])
    }

    pub fn play(&self) -> Command {
        self.window_with(&["--control", "play"])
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
        assert_eq!(args(p.toggle()), ("w".into(), "--toggle".into()));
        assert_eq!(args(p.open()), ("w".into(), String::new()));
        assert_eq!(args(p.play()), ("w".into(), "--control play".into()));
        assert_eq!(args(p.pause()), ("w".into(), "--control pause".into()));
        assert_eq!(args(p.stop()), ("w".into(), "--control stop".into()));
        assert_eq!(args(p.settings()), ("w".into(), "--page settings".into()));
        assert_eq!(args(p.schedule()), ("w".into(), "--page schedule".into()));
    }
}
