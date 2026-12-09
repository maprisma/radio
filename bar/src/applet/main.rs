//! maprisma-radio-applet: COSMIC panel applet for Maprisma Radio. The applet itself (panel size,
//! click on press, accent, tooltip at the panel side, the watch loop) is maprisma-kit-applet's;
//! here is what Radio shows: the icon by playback and scheduled starts, the status line and the
//! next scheduled start, every second.
use maprisma_kit_applet::bar::{self, Bar, Face, Watch};
use maprisma_kit_applet::watch::Language;
use radio_bar::paths::Paths;
use radio_bar::state::{self, Look, PlaybackState, ScheduleReader, ScheduleSummary};
use std::future::Future;
use std::path::Path;
use std::time::Duration;

fn main() -> maprisma_kit_applet::cosmic::iced::Result {
    bar::run::<Radio>()
}

/// What the icon shows: the window shown or not, the playback, the waiting scheduled starts.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
struct Now {
    shown: bool,
    playback: PlaybackState,
    schedule: ScheduleSummary,
}

struct Radio;

impl Bar for Radio {
    const APP_ID: &'static str = radio_bar::APP_ID;
    const AUTOSIZE_ID: &'static str = "radio-autosize";
    type State = Now;
    type Watch = RadioWatch;

    fn face(now: &Now) -> Face {
        let look = state::look_with(&now.playback, &now.schedule);
        Face::symbolic(state::icon(look)).accent(look == Look::Playing)
    }

    fn tooltip(now: &Now) -> Option<String> {
        let status = state::status_line(now.shown, &now.playback);
        Some(match state::schedule_line(&now.schedule) {
            Some(next) => format!("{status}\n{next}"),
            None => status,
        })
    }

    fn click(_: &Now) {
        radio_bar::toggle::click_session();
    }
}

/// The files are read again only when they changed; the window's process is looked at each time.
struct RadioWatch {
    paths: Paths,
    language: Language,
    reader: state::Reader,
    schedules: ScheduleReader,
}

impl Watch for RadioWatch {
    type State = Now;
    const PERIOD: Duration = Duration::from_secs(1);

    fn start() -> Option<Self> {
        let paths = Paths::session();
        Some(RadioWatch {
            language: Language::new(paths.settings()),
            paths,
            reader: state::Reader::default(),
            schedules: ScheduleReader::default(),
        })
    }

    fn language_changed(&mut self) -> bool {
        let paths = &self.paths;
        self.language.check(|_| radio_bar::i18n::set_language(&paths.language()))
    }

    fn read(&mut self) -> impl Future<Output = Now> + Send {
        let proc = Path::new("/proc");
        let now = Now {
            shown: self.reader.shown(&self.paths, proc),
            playback: self.reader.playback(&self.paths, proc),
            schedule: self.schedules.summary(&self.paths, state::now_epoch()),
        };
        std::future::ready(now)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use maprisma_kit_applet::bar::TooltipAt;
    use radio_bar::state::PlaybackStatus;
    use std::path::PathBuf;
    use std::sync::Mutex;

    /// The bar's language is one per process: tests that set it take turns.
    static LANGUAGE: Mutex<()> = Mutex::new(());

    #[test]
    fn ids_and_loop_as_before() {
        assert_eq!(<Radio as Bar>::APP_ID, "io.github.ubruckhaus.CosmicMaprismaRadio");
        assert_eq!(Radio::AUTOSIZE_ID, "radio-autosize");
        assert_eq!(Radio::TOOLTIP_AT, TooltipAt::PanelSide);
        const { assert!(!Radio::KEEP_FONTS) };
        assert_eq!(RadioWatch::PERIOD, Duration::from_secs(1));
    }

    #[test]
    fn faces() {
        let idle = Now::default();
        assert_eq!(Radio::face(&idle), Face::symbolic("io.github.ubruckhaus.CosmicMaprismaRadio-symbolic"));
        let playing = Now {
            playback: PlaybackState { status: PlaybackStatus::Playing, station: Some("FIP".into()), title: None, has_station: true },
            ..Now::default()
        };
        let face = Radio::face(&playing);
        assert_eq!(face.icon, "io.github.ubruckhaus.CosmicMaprismaRadio-active-symbolic");
        assert!(face.accent && face.symbolic && face.badge.is_none(), "in the accent while playing");
        let scheduled = Now { schedule: ScheduleSummary { pending: 1, next: Some((4_000_000_000, "FIP".into())) }, ..Now::default() };
        let face = Radio::face(&scheduled);
        assert_eq!(face.icon, "io.github.ubruckhaus.CosmicMaprismaRadio-scheduled-symbolic");
        assert!(!face.accent);
        let both = Now { schedule: scheduled.schedule.clone(), ..playing };
        assert_eq!(Radio::face(&both).icon, "io.github.ubruckhaus.CosmicMaprismaRadio-active-symbolic", "playing wins");
    }

    #[test]
    fn tooltips() {
        let _turn = LANGUAGE.lock().unwrap_or_else(|e| e.into_inner());
        radio_bar::i18n::set_language("en");
        assert_eq!(Radio::tooltip(&Now::default()).as_deref(), Some("Click to open Maprisma Radio"));
        assert_eq!(Radio::tooltip(&Now { shown: true, ..Now::default() }).as_deref(), Some("Click to hide Maprisma Radio"));
        let scheduled = Now { schedule: ScheduleSummary { pending: 2, next: Some((4_000_000_000, "FIP".into())) }, ..Now::default() };
        let tip = Radio::tooltip(&scheduled).unwrap();
        let (first, second) = tip.split_once('\n').expect("two lines");
        assert_eq!(first, "Click to open Maprisma Radio");
        assert!(second.starts_with("Next: FIP · ") && second.ends_with(" (+1)"), "{second}");
    }

    fn watch_in(root: &Path) -> RadioWatch {
        let paths = Paths { home: root.to_path_buf(), config: root.join("config"), runtime: Some(root.join("run")) };
        RadioWatch {
            language: Language::new(paths.settings()),
            paths,
            reader: state::Reader::default(),
            schedules: ScheduleReader::default(),
        }
    }

    fn temp(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("radio-applet-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("config")).unwrap();
        dir
    }

    #[test]
    fn the_watch_follows_the_language() {
        let _turn = LANGUAGE.lock().unwrap_or_else(|e| e.into_inner());
        let root = temp("lang");
        let mut watch = watch_in(&root);
        std::fs::write(watch.paths.settings(), r#"{"language": "fr"}"#).unwrap();
        assert!(watch.language_changed(), "the first look");
        assert_eq!(radio_bar::i18n::current(), "fr");
        assert!(!watch.language_changed(), "unchanged");
        std::fs::write(watch.paths.settings(), r#"{"language": "pl", "volume": 1}"#).unwrap();
        assert!(watch.language_changed());
        assert_eq!(radio_bar::i18n::current(), "pl");
        radio_bar::i18n::set_language("en");
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn the_watch_reads_the_files() {
        let root = temp("read");
        let mut watch = watch_in(&root);
        let rt = tokio::runtime::Builder::new_current_thread().build().unwrap();
        assert_eq!(rt.block_on(watch.read()), Now::default(), "nothing there: hidden, stopped, nothing waiting");
        std::fs::write(
            watch.paths.schedules_file(),
            r#"{"entries": [{"enabled": true, "next_fire_epoch": 4000000000, "station": {"name": "FIP"}}]}"#,
        )
        .unwrap();
        std::fs::write(watch.paths.last_station_file(), r#"{"name": "FIP", "streamUrl": "http://x"}"#).unwrap();
        // no window: its pid file (a pid that isn't a Radio window) doesn't count
        std::fs::create_dir_all(root.join("run")).unwrap();
        std::fs::write(watch.paths.pid_file().unwrap(), format!("{} 1\n", std::process::id())).unwrap();
        let now = rt.block_on(watch.read());
        assert!(!now.shown);
        assert_eq!(now.playback.station.as_deref(), Some("FIP"), "the last station");
        assert_eq!(now.playback.status, PlaybackStatus::Stopped);
        assert_eq!(now.schedule, ScheduleSummary { pending: 1, next: Some((4_000_000_000, "FIP".into())) });
        std::fs::remove_dir_all(&root).unwrap();
    }
}
