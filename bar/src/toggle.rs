//! A click on the bar icon toggles the window (`maprisma-radio --toggle`), by the family's toggle
//! rule (maprisma-kit-applet's `toggle`: a click while the window still starts waits for it).
pub use maprisma_kit_applet::toggle::{START_WAIT, Toggler, wait_until};

/// The bar process's toggler.
pub static TOGGLER: Toggler = Toggler::new();

/// A click from the tray or the applet: toggles the session's window on a thread of its own.
pub fn click_session() {
    std::thread::spawn(|| {
        let paths = crate::paths::Paths::session();
        let programs = crate::programs::Programs::session();
        TOGGLER.click(
            || crate::state::shown(&paths, std::path::Path::new("/proc")),
            || programs.toggle().spawn_logged(crate::programs::WHO),
        );
    });
}
