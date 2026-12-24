//! maprisma-radio-tray: SNI bar icon for KDE Plasma and Hyprland / Maprisma Shell.
use radio_bar::i18n::tr;
use radio_bar::paths::Paths;
use radio_bar::programs::Programs;
use radio_bar::state::{
    self, FavoriteEntry, FavoriteKind, FavoritesReader, Look, PlaybackState, PlaybackStatus,
    ScheduleReader, ScheduleSummary,
};
use radio_bar::{SNI_ID, TRAY_NAME, toggle};
use maprisma_kit_tray::{Event, MenuItem, Tray};
use std::{error::Error, time::Duration};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Action {
    Toggle,
    Open,
    OpenWidget,
    OpenFull,
    Play,
    Pause,
    Stop,
    PlayFavorite(usize),
    Settings,
    Schedule,
    Quit,
}

/// The app's menu entry, with what it does.
#[derive(Clone, Debug, PartialEq)]
struct Item {
    id: i32,
    label: String,
    enabled: bool,
    separator: bool,
    children: Vec<Item>,
    action: Option<Action>,
}

impl Item {
    fn find(&self, id: i32) -> Option<&Self> {
        if self.id == id { Some(self) } else { self.children.iter().find_map(|c| c.find(id)) }
    }

    /// What clicking the entry [id] does (nothing while it is disabled).
    fn activate(&self, id: i32) -> Option<Action> {
        self.find(id).filter(|i| i.enabled).and_then(|i| i.action)
    }
}

fn menu(
    shown: bool,
    playback: &PlaybackState,
    schedule: &ScheduleSummary,
    favorites: &[FavoriteEntry],
) -> Item {
    let item = |id, label: String, enabled, action| Item {
        id,
        label,
        enabled,
        separator: false,
        children: vec![],
        action,
    };
    let sep = |id| Item {
        id,
        label: String::new(),
        enabled: true,
        separator: true,
        children: vec![],
        action: None,
    };
    let mut children = Vec::new();
    if let Some(station) = playback.station.as_deref().filter(|s| !s.is_empty()) {
        // One clean line (no control characters, capped); plain text: the tray doubles '_'
        // (DBusMenu's mnemonic marker) itself, so station names render literally.
        let safe = state::clean_label(station);
        match playback.status {
            PlaybackStatus::Playing => children.push(item(9, format!("♫ {safe}"), false, None)),
            PlaybackStatus::Paused => children.push(item(9, format!("⏸ {safe}"), false, None)),
            PlaybackStatus::Stopped => {}
        }
    }
    let can_play = playback.has_station && playback.status != PlaybackStatus::Playing;
    let can_pause = playback.status == PlaybackStatus::Playing;
    let can_stop = matches!(playback.status, PlaybackStatus::Playing | PlaybackStatus::Paused);
    children.push(item(10, tr("Play"), can_play, Some(Action::Play)));
    children.push(item(11, tr("Pause"), can_pause, Some(Action::Pause)));
    children.push(item(12, tr("Stop"), can_stop, Some(Action::Stop)));
    if !favorites.is_empty() {
        let fav_children = favorites
            .iter()
            .enumerate()
            .map(|(i, f)| {
                let safe = state::clean_label(&f.label);
                let label = match f.kind {
                    FavoriteKind::Station => safe,
                    FavoriteKind::Podcast => format!("🎙 {safe}"),
                };
                item(1000 + i as i32, label, true, Some(Action::PlayFavorite(i)))
            })
            .collect();
        children.push(Item {
            id: 16,
            label: tr("Favorites"),
            enabled: true,
            separator: false,
            children: fav_children,
            action: None,
        });
    }
    children.push(sep(13));
    if let Some((epoch, station)) = &schedule.next {
        // the station name is one clean line from the app's file (plain text, as above)
        let safe = state::clean_label(station);
        let more = if schedule.pending > 1 { format!(" (+{})", schedule.pending - 1) } else { String::new() };
        children.push(item(14, format!("⏰ {} · {safe}{more}", state::local_weekday_time(*epoch)), false, None));
    }
    children.push(item(15, tr("Schedule…"), true, Some(Action::Schedule)));
    // Each id means one action in every state: a click queued against the menu just before the
    // window opened or closed must never do the opposite.
    if shown {
        children.push(item(2, tr("Hide Maprisma Radio"), true, Some(Action::Toggle)));
    }
    children.push(item(17, tr("Open Widget Player"), true, Some(Action::OpenWidget)));
    children.push(item(18, tr("Open Full App"), true, Some(Action::OpenFull)));
    children.push(item(4, tr("Settings…"), true, Some(Action::Settings)));
    children.push(sep(5));
    children.push(item(6, tr("Quit tray"), true, Some(Action::Quit)));
    Item { id: 0, label: String::new(), enabled: true, separator: false, children, action: None }
}

/// The app's menu as the shared tray shows it.
fn menu_of(item: &Item) -> MenuItem {
    let entry = if item.separator { MenuItem::separator(item.id) } else { MenuItem::item(item.id, item.label.clone()) };
    entry.enabled(item.enabled).children(item.children.iter().map(menu_of).collect())
}

/// What the tray shows: the window, the playback, the schedule, and favorites.
#[derive(Clone, Debug, Default, PartialEq)]
struct Shown {
    shown: bool,
    playback: PlaybackState,
    schedule: ScheduleSummary,
    favorites: Vec<FavoriteEntry>,
}

impl Shown {
    fn menu(&self) -> Item {
        menu(self.shown, &self.playback, &self.schedule, &self.favorites)
    }
}

/// Everything the tray shows for [now], in the current language.
fn look(now: &Shown) -> maprisma_kit_tray::Look {
    let mut text = state::status_line(now.shown, &now.playback);
    if let Some(next) = state::schedule_line(&now.schedule) {
        text = format!("{text}  ·  {next}");
    }
    maprisma_kit_tray::Look {
        id: SNI_ID.into(),
        title: tr("Maprisma Radio"),
        icon_name: state::icon(state::look_with(&now.playback, &now.schedule)).into(),
        tooltip_title: tr("Maprisma Radio"),
        // station names and ICY titles come from the network: never markup in the tooltip
        tooltip_body: state::tooltip_markup_safe(&text),
        menu: menu_of(&now.menu()),
        ..Default::default()
    }
}

/// Shows [now] (or the same again in a new language): icon, title, tooltip, menu.
async fn refresh(tray: &Tray, now: &Shown) -> Result<(), Box<dyn Error>> {
    let next = look(now);
    tray.update(|l| {
        l.icon_name = next.icon_name;
        l.title = next.title;
        l.tooltip_title = next.tooltip_title;
        l.tooltip_body = next.tooltip_body;
        l.menu = next.menu;
    })
    .await?;
    Ok(())
}

/// What a tray event does: left click toggles, middle click opens; [now] is what the menu showed.
fn action_of(event: Event, now: &Shown) -> Option<Action> {
    match event {
        Event::Activate { .. } => Some(Action::Toggle),
        Event::SecondaryActivate { .. } => Some(Action::Open),
        Event::Menu(id) => now.menu().activate(id),
        _ => None, // wheel, menu opened or closed: nothing
    }
}

/// Starts a command in the background (stdin closed); a task on the tray's one thread reaps it.
fn start(c: radio_bar::programs::Command) {
    match tokio::process::Command::new(&c.program).args(&c.args).stdin(std::process::Stdio::null()).spawn() {
        Ok(mut child) => {
            tokio::spawn(async move {
                let _ = child.wait().await;
            });
        }
        Err(error) => eprintln!("maprisma-radio bar: could not start {}: {error}", c.program.display()),
    }
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn Error>> {
    let paths = Paths::session();
    radio_bar::i18n::set_language(&paths.language());
    let programs = Programs::session();
    let proc = std::path::Path::new("/proc");
    let mut schedules = ScheduleReader::default();
    let mut fav_reader = FavoritesReader::default();
    let mut now = Shown {
        shown: state::shown(&paths, proc),
        playback: state::playback(&paths, proc),
        schedule: schedules.summary(&paths, state::now_epoch()),
        favorites: fav_reader.entries(&paths).to_vec(),
    };
    // One tray per session: a second one ends here. It registers with the watcher now and
    // whenever one (re)appears (Plasma or the shell restarted).
    let first = maprisma_kit_tray::Look {
        // Where the icons are when they aren't in the icon theme's search path (a prefix install).
        icon_theme_path: maprisma_kit_tray::bundled_icons(state::icon(Look::Idle)),
        ..look(&now)
    };
    let Some((tray, mut events)) = maprisma_kit_tray::start(TRAY_NAME, first).await? else {
        return Ok(());
    };
    // Every second: the files are read again only when they changed (stat per look).
    let mut reader = state::Reader::default();
    let mut settings = radio_bar::stamp::Watch::default();
    settings.changed(&paths.settings()); // read above
    let mut tick = tokio::time::interval(Duration::from_secs(1));
    loop {
        tokio::select! {
            _ = tick.tick() => {
                if settings.changed(&paths.settings()) {
                    radio_bar::i18n::set_language(&paths.language());
                }
                let schedule = schedules.summary(&paths, state::now_epoch());
                let favorites = fav_reader.entries(&paths).to_vec();
                now = Shown { shown: reader.shown(&paths, proc), playback: reader.playback(&paths, proc), schedule, favorites };
                refresh(&tray, &now).await?;
            }
            Some(event) = events.recv() => {
                match action_of(event, &now) {
                    Some(Action::Toggle) => toggle::click_session(),
                    Some(Action::Open) => start(programs.open()),
                    Some(Action::OpenWidget) => start(programs.open_widget()),
                    Some(Action::OpenFull) => start(programs.open_full()),
                    Some(Action::Play) => start(programs.play()),
                    Some(Action::Pause) => start(programs.pause()),
                    Some(Action::Stop) => start(programs.stop()),
                    Some(Action::PlayFavorite(idx)) => {
                        if let Some(fav) = now.favorites.get(idx) {
                            match fav.kind {
                                FavoriteKind::Station => start(programs.play_favorite(&fav.id)),
                                FavoriteKind::Podcast => start(programs.play_podcast(&fav.id)),
                            }
                        }
                    }
                    Some(Action::Settings) => start(programs.settings()),
                    Some(Action::Schedule) => start(programs.schedule()),
                    Some(Action::Quit) => return Ok(()),
                    None => {}
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex as StdMutex;

    static LANG_LOCK: StdMutex<()> = StdMutex::new(());

    #[test]
    fn menu_stopped_without_station() {
        let _guard = LANG_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        radio_bar::i18n::set_language("en");
        let m = menu(false, &PlaybackState::default(), &ScheduleSummary::default(), &[]);
        let ids: Vec<i32> = m.children.iter().map(|c| c.id).collect();
        assert_eq!(ids, [10, 11, 12, 13, 15, 17, 18, 4, 5, 6]);
        assert_eq!(m.find(15).unwrap().action, Some(Action::Schedule));
        assert!(m.find(14).is_none());
        assert!(m.find(9).is_none());
        assert!(!m.find(10).unwrap().enabled);
        assert!(!m.find(11).unwrap().enabled);
        assert!(!m.find(12).unwrap().enabled);
        assert!(m.find(1).is_none());
        assert_eq!(m.find(17).unwrap().label, "Open Widget Player");
        assert_eq!(m.find(17).unwrap().action, Some(Action::OpenWidget));
        assert_eq!(m.find(18).unwrap().label, "Open Full App");
        assert_eq!(m.find(18).unwrap().action, Some(Action::OpenFull));
    }

    #[test]
    fn menu_stopped_with_last_station() {
        let _guard = LANG_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        radio_bar::i18n::set_language("en");
        let pb = PlaybackState {
            status: PlaybackStatus::Stopped,
            station: Some("FIP".into()),
            title: None,
            has_station: true,
        };
        let m = menu(true, &pb, &ScheduleSummary::default(), &[]);
        assert!(m.find(9).is_none());
        assert!(m.find(10).unwrap().enabled);
        assert!(!m.find(11).unwrap().enabled);
        assert!(!m.find(12).unwrap().enabled);
        assert_eq!(m.find(2).unwrap().label, "Hide Maprisma Radio");
        assert_eq!(m.find(2).unwrap().action, Some(Action::Toggle));
        assert!(m.find(1).is_none());
    }

    #[test]
    fn menu_playing_and_paused() {
        let _guard = LANG_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        radio_bar::i18n::set_language("en");
        let playing = PlaybackState {
            status: PlaybackStatus::Playing,
            station: Some("Radio Paradise".into()),
            title: Some("Song".into()),
            has_station: true,
        };
        let m = menu(false, &playing, &ScheduleSummary::default(), &[]);
        let ids: Vec<i32> = m.children.iter().map(|c| c.id).collect();
        assert_eq!(ids, [9, 10, 11, 12, 13, 15, 17, 18, 4, 5, 6]);
        let header = m.find(9).unwrap();
        assert_eq!(header.label, "♫ Radio Paradise");
        assert!(!header.enabled);
        assert_eq!(header.action, None);
        assert!(!m.find(10).unwrap().enabled);
        assert!(m.find(11).unwrap().enabled);
        assert!(m.find(12).unwrap().enabled);
        assert_eq!(m.find(10).unwrap().action, Some(Action::Play));
        assert_eq!(m.find(11).unwrap().action, Some(Action::Pause));
        assert_eq!(m.find(12).unwrap().action, Some(Action::Stop));

        let hostile = PlaybackState {
            station: Some(format!("Bad\u{0}_FM\n\u{85}{}", "x".repeat(400))),
            ..playing.clone()
        };
        let label = menu(false, &hostile, &ScheduleSummary::default(), &[]).find(9).unwrap().label.clone();
        assert!(label.starts_with("♫ Bad _FM x"), "plain text, the tray escapes '_': {label}");
        assert!(!label.chars().any(char::is_control));
        assert!(label.chars().count() <= 2 + state::MAX_LABEL_CHARS + 1);

        let paused = PlaybackState {
            status: PlaybackStatus::Paused,
            station: Some("Radio Paradise".into()),
            title: None,
            has_station: true,
        };
        let m_paused = menu(false, &paused, &ScheduleSummary::default(), &[]);
        assert_eq!(m_paused.find(9).unwrap().label, "⏸ Radio Paradise");
        assert!(!m_paused.find(9).unwrap().enabled);
        assert!(m_paused.find(10).unwrap().enabled);
        assert!(!m_paused.find(11).unwrap().enabled);
        assert!(m_paused.find(12).unwrap().enabled);
        assert_ne!(m, m_paused);

        let waiting = ScheduleSummary { pending: 2, next: Some((1_796_212_800, "Evil_FM\n".into())) };
        let m_sched = menu(false, &PlaybackState::default(), &waiting, &[]);
        let ids: Vec<i32> = m_sched.children.iter().map(|c| c.id).collect();
        assert_eq!(ids, [10, 11, 12, 13, 14, 15, 17, 18, 4, 5, 6]);
        let info = m_sched.find(14).unwrap();
        assert!(!info.enabled);
        assert_eq!(info.action, None);
        assert!(info.label.starts_with("⏰ "));
        assert!(info.label.ends_with(" · Evil_FM (+1)"), "{}", info.label);

        radio_bar::i18n::set_language("de");
        let m_de = menu(false, &PlaybackState::default(), &ScheduleSummary::default(), &[]);
        assert_eq!(m_de.find(17).unwrap().label, "Widget-Player öffnen");
        assert_eq!(m_de.find(18).unwrap().label, "Vollansicht öffnen");
        assert_eq!(m_de.find(10).unwrap().label, "Abspielen");
        assert_eq!(m_de.find(11).unwrap().label, "Pausieren");
        assert_eq!(m_de.find(12).unwrap().label, "Stopp");
        radio_bar::i18n::set_language("en");
    }

    #[test]
    fn the_shared_menu_mirrors_the_apps() {
        let _guard = LANG_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        use maprisma_kit_tray::Kind;
        let playing = PlaybackState { status: PlaybackStatus::Playing, station: Some("FIP".into()), title: None, has_station: true };
        let waiting = ScheduleSummary { pending: 1, next: Some((1_796_212_800, "FIP".into())) };
        for now in [
            Shown::default(),
            Shown { shown: true, playback: playing, schedule: waiting, favorites: vec![] },
        ] {
            let ours = now.menu();
            let shown = menu_of(&ours);
            assert_eq!(shown.id, 0);
            let expected: Vec<(i32, String, bool, Kind)> = ours
                .children
                .iter()
                .map(|c| (c.id, c.label.clone(), c.enabled, if c.separator { Kind::Separator } else { Kind::Normal }))
                .collect();
            let entries: Vec<(i32, String, bool, Kind)> = shown.children.iter().map(|c| (c.id, c.label.clone(), c.enabled, c.kind.clone())).collect();
            assert_eq!(entries, expected);
        }
    }

    #[test]
    fn clicks_map_to_the_same_actions() {
        let stopped = Shown::default();
        let playing = Shown {
            shown: true,
            playback: PlaybackState { status: PlaybackStatus::Playing, station: Some("FIP".into()), title: None, has_station: true },
            ..Shown::default()
        };
        assert_eq!(action_of(Event::Activate { x: 0, y: 0 }, &stopped), Some(Action::Toggle));
        assert_eq!(action_of(Event::SecondaryActivate { x: 0, y: 0 }, &stopped), Some(Action::Open));
        assert_eq!(action_of(Event::Menu(17), &stopped), Some(Action::OpenWidget));
        assert_eq!(action_of(Event::Menu(18), &stopped), Some(Action::OpenFull));
        assert_eq!(action_of(Event::Menu(2), &playing), Some(Action::Toggle), "Hide while shown");
        // A click queued just before the window flipped does nothing (never the opposite).
        assert_eq!(action_of(Event::Menu(1), &stopped), None);
        assert_eq!(action_of(Event::Menu(1), &playing), None);
        assert_eq!(action_of(Event::Menu(2), &stopped), None);
        let ready = Shown {
            playback: PlaybackState { status: PlaybackStatus::Stopped, station: Some("FIP".into()), title: None, has_station: true },
            ..Shown::default()
        };
        assert_eq!(action_of(Event::Menu(10), &ready), Some(Action::Play));
        let paused = Shown { playback: PlaybackState { status: PlaybackStatus::Paused, ..ready.playback.clone() }, ..Shown::default() };
        assert_eq!(action_of(Event::Menu(10), &paused), Some(Action::Play));
        assert_eq!(action_of(Event::Menu(13), &stopped), None, "separator");
        let waiting = Shown { schedule: ScheduleSummary { pending: 1, next: Some((1_796_212_800, "FIP".into())) }, ..Shown::default() };
        assert!(waiting.menu().find(14).is_some());
        assert_eq!(action_of(Event::Menu(14), &waiting), None, "the schedule line does nothing");
        assert_eq!(action_of(Event::Scroll { delta: 1, orientation: "vertical".into() }, &stopped), None);
        assert_eq!(action_of(Event::Menu(10), &stopped), None, "Play needs a station");
        assert_eq!(action_of(Event::Menu(11), &playing), Some(Action::Pause));
        assert_eq!(action_of(Event::Menu(12), &playing), Some(Action::Stop));
        assert_eq!(action_of(Event::Menu(9), &playing), None, "the station line does nothing");
        assert_eq!(action_of(Event::Menu(15), &stopped), Some(Action::Schedule));
        assert_eq!(action_of(Event::Menu(4), &stopped), Some(Action::Settings));
        assert_eq!(action_of(Event::Menu(6), &stopped), Some(Action::Quit));
        assert_eq!(action_of(Event::Menu(5), &stopped), None);
        assert_eq!(action_of(Event::Menu(99), &stopped), None);
        assert_eq!(action_of(Event::MenuOpened(0), &stopped), None);
    }

    #[test]
    fn each_id_means_one_action_in_every_state() {
        let _guard = LANG_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let mut seen: std::collections::HashMap<i32, Option<Action>> = Default::default();
        let schedules = [ScheduleSummary::default(), ScheduleSummary { pending: 1, next: Some((1_796_212_800, "FIP".into())) }];
        for shown in [false, true] {
            for status in [PlaybackStatus::Stopped, PlaybackStatus::Playing, PlaybackStatus::Paused] {
                for has_station in [false, true] {
                    for schedule in &schedules {
                        let playback = PlaybackState { status, station: has_station.then(|| "FIP".into()), title: None, has_station };
                        for c in &menu(shown, &playback, schedule, &[]).children {
                            let before = seen.insert(c.id, c.action);
                            assert!(before.is_none() || before == Some(c.action), "id {} means {:?} and {:?}", c.id, before, c.action);
                        }
                    }
                }
            }
        }
    }

    #[test]
    fn the_look_follows_playback() {
        let _guard = LANG_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let now = Shown::default();
        let l = look(&now);
        assert_eq!(l.id, "maprisma-radio");
        assert_eq!((l.title.clone(), l.tooltip_title.clone()), (tr("Maprisma Radio"), tr("Maprisma Radio")));
        assert_eq!(l.icon_name, state::icon(state::look_with(&now.playback, &now.schedule)));
        assert!(l.tooltip_icon.is_empty() && l.attention_icon_name.is_empty());
        assert_eq!(l.status, maprisma_kit_tray::Status::Active);
        assert_eq!(l.tooltip_body, state::tooltip_markup_safe(&state::status_line(false, &now.playback)));
        let playing = Shown {
            shown: true,
            playback: PlaybackState { status: PlaybackStatus::Playing, station: Some("<b>FIP</b>".into()), title: None, has_station: true },
            schedule: ScheduleSummary::default(),
            favorites: vec![],
        };
        let l = look(&playing);
        assert_eq!(l.icon_name, state::icon(state::look_with(&playing.playback, &playing.schedule)));
        assert!(!l.tooltip_body.contains("<b>"), "no markup from the network: {}", l.tooltip_body);
        // A scheduled start: the clock icon, the schedule after the status line, escaped.
        let waiting = Shown { schedule: ScheduleSummary { pending: 2, next: Some((1_796_212_800, "<i>Evil_FM</i>".into())) }, ..Shown::default() };
        let l = look(&waiting);
        assert_eq!(l.icon_name, state::icon(Look::Scheduled));
        let next = state::schedule_line(&waiting.schedule).unwrap();
        let expected = format!("{}  ·  {next}", state::status_line(false, &waiting.playback));
        assert_eq!(l.tooltip_body, state::tooltip_markup_safe(&expected));
        assert!(l.tooltip_body.contains("&lt;i&gt;Evil_FM&lt;/i&gt;"), "{}", l.tooltip_body);
        assert!(l.tooltip_body.ends_with("(+1)"), "{}", l.tooltip_body);
    }

    #[test]
    fn menu_includes_favorites_submenu_and_view_options() {
        let _guard = LANG_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        radio_bar::i18n::set_language("en");
        let favs = vec![
            FavoriteEntry { kind: FavoriteKind::Station, id: "u1".into(), label: "FIP".into() },
            FavoriteEntry { kind: FavoriteKind::Podcast, id: "p1".into(), label: "Daily Tech".into() },
        ];
        let m = menu(false, &PlaybackState::default(), &ScheduleSummary::default(), &favs);
        let fav_menu = m.find(16).expect("favorites submenu");
        assert_eq!(fav_menu.children.len(), 2);
        assert_eq!(fav_menu.children[0].label, "FIP");
        assert_eq!(fav_menu.children[0].action, Some(Action::PlayFavorite(0)));
        assert_eq!(fav_menu.children[1].label, "🎙 Daily Tech");
        assert_eq!(fav_menu.children[1].action, Some(Action::PlayFavorite(1)));
        assert_eq!(m.find(17).unwrap().action, Some(Action::OpenWidget));
        assert_eq!(m.find(18).unwrap().action, Some(Action::OpenFull));
    }
}
