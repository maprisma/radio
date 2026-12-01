//! Toggle debounce matching the Maprisma app toggle rule.
use std::sync::Mutex;
use std::time::{Duration, Instant};

pub const START_WAIT: Duration = Duration::from_secs(2);
const POLL: Duration = Duration::from_millis(50);

pub fn wait_until(opened: Option<Instant>, shown: bool, now: Instant) -> Option<Instant> {
    let deadline = opened? + START_WAIT;
    (!shown && now < deadline).then_some(deadline)
}

#[derive(Default)]
pub struct Toggler {
    opened: Mutex<Option<Instant>>,
}

impl Toggler {
    pub const fn new() -> Self {
        Toggler { opened: Mutex::new(None) }
    }

    pub fn click(&self, shown: impl Fn() -> bool, send: impl FnOnce()) {
        let mut opened = self.opened.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(deadline) = wait_until(*opened, shown(), Instant::now()) {
            while Instant::now() < deadline && !shown() {
                std::thread::sleep(POLL);
            }
            *opened = None;
        } else {
            *opened = if shown() { None } else { Some(Instant::now()) };
        }
        send();
    }
}

pub static TOGGLER: Toggler = Toggler::new();

pub fn click_session() {
    std::thread::spawn(|| {
        let paths = crate::paths::Paths::session();
        let programs = crate::programs::Programs::session();
        TOGGLER.click(
            || crate::state::shown(&paths, std::path::Path::new("/proc")),
            || programs.toggle().spawn_logged(),
        );
    });
}
