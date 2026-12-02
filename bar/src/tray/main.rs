//! maprisma-radio-tray: SNI bar icon for KDE Plasma and Hyprland / Maprisma Shell.
use radio_bar::i18n::tr;
use radio_bar::paths::Paths;
use radio_bar::programs::Programs;
use radio_bar::state::{self, Look, PlaybackState, PlaybackStatus, ScheduleReader, ScheduleSummary};
use radio_bar::{SNI_ID, TRAY_NAME, toggle};
use std::{collections::HashMap, sync::Arc, time::Duration};
use tokio::sync::{Mutex, mpsc};
use zbus::{
    Connection,
    object_server::SignalEmitter,
    zvariant::{OwnedObjectPath, OwnedValue, Value as Variant},
};

type Props = HashMap<String, OwnedValue>;
type Layout = (i32, Props, Vec<OwnedValue>);
type Pixmaps = Vec<(i32, i32, Vec<u8>)>;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Action {
    Toggle,
    Open,
    Play,
    Pause,
    Stop,
    Settings,
    Schedule,
    Quit,
}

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
}

fn menu(shown: bool, playback: &PlaybackState, schedule: &ScheduleSummary) -> Item {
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
        // One clean line (no control characters, capped); DBusMenu treats '_' as a mnemonic
        // marker, so it is doubled and station names render literally.
        let safe = state::clean_label(station).replace('_', "__");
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
    children.push(sep(13));
    if let Some((epoch, station)) = &schedule.next {
        // the station name is one clean line from the app's file; '_' doubled (mnemonics)
        let safe = state::clean_label(station).replace('_', "__");
        let more = if schedule.pending > 1 { format!(" (+{})", schedule.pending - 1) } else { String::new() };
        children.push(item(14, format!("⏰ {} · {safe}{more}", state::local_weekday_time(*epoch)), false, None));
    }
    children.push(item(15, tr("Schedule…"), true, Some(Action::Schedule)));
    if shown {
        children.push(item(1, tr("Hide Maprisma Radio"), true, Some(Action::Toggle)));
    } else {
        children.push(item(1, tr("Open Maprisma Radio"), true, Some(Action::Open)));
    }
    children.push(item(4, tr("Settings…"), true, Some(Action::Settings)));
    children.push(sep(5));
    children.push(item(6, tr("Quit tray"), true, Some(Action::Quit)));
    Item { id: 0, label: String::new(), enabled: true, separator: false, children, action: None }
}

struct State {
    shown: bool,
    playback: PlaybackState,
    schedule: ScheduleSummary,
    menu: Item,
    revision: u32,
}
type Shared = Arc<Mutex<State>>;

fn owned<T: Into<Variant<'static>>>(value: T) -> OwnedValue {
    OwnedValue::try_from(value.into()).unwrap()
}

fn properties(item: &Item, names: &[String]) -> Props {
    let mut props = Props::new();
    props.insert("label".into(), owned(item.label.clone()));
    props.insert("enabled".into(), owned(item.enabled));
    props.insert("visible".into(), owned(true));
    if item.separator {
        props.insert("type".into(), owned("separator"));
    }
    if !names.is_empty() {
        props.retain(|key, _| names.contains(key));
    }
    props
}

fn layout(item: &Item, depth: i32, names: &[String]) -> Layout {
    let children = if depth == 0 {
        vec![]
    } else {
        item.children
            .iter()
            .map(|c| OwnedValue::try_from(Variant::new(layout(c, if depth < 0 { -1 } else { depth - 1 }, names))).unwrap())
            .collect()
    };
    (item.id, properties(item, names), children)
}

#[derive(Clone)]
struct Menu {
    state: Shared,
    tx: mpsc::UnboundedSender<Action>,
}

impl Menu {
    async fn dispatch(&self, id: i32, event: &str) -> bool {
        let s = self.state.lock().await;
        let Some(item) = s.menu.find(id) else { return false };
        if event == "clicked"
            && item.enabled
            && let Some(action) = item.action
        {
            let _ = self.tx.send(action);
        }
        true
    }
}

#[zbus::interface(name = "com.canonical.dbusmenu")]
impl Menu {
    #[zbus(property)]
    fn version(&self) -> u32 {
        3
    }
    #[zbus(property)]
    fn text_direction(&self) -> &str {
        "ltr"
    }
    #[zbus(property)]
    fn status(&self) -> &str {
        "normal"
    }
    #[zbus(property)]
    fn icon_theme_path(&self) -> Vec<String> {
        vec![]
    }
    async fn get_layout(&self, parent_id: i32, recursion_depth: i32, property_names: Vec<String>) -> zbus::fdo::Result<(u32, Layout)> {
        let s = self.state.lock().await;
        let item = s.menu.find(parent_id).ok_or_else(|| zbus::fdo::Error::InvalidArgs("unknown menu id".into()))?;
        Ok((s.revision, layout(item, recursion_depth, &property_names)))
    }
    async fn get_group_properties(&self, ids: Vec<i32>, property_names: Vec<String>) -> Vec<(i32, Props)> {
        let s = self.state.lock().await;
        ids.iter().filter_map(|id| s.menu.find(*id).map(|i| (*id, properties(i, &property_names)))).collect()
    }
    async fn get_property(&self, id: i32, name: String) -> zbus::fdo::Result<OwnedValue> {
        let s = self.state.lock().await;
        s.menu.find(id).and_then(|i| properties(i, &[]).remove(&name)).ok_or_else(|| zbus::fdo::Error::InvalidArgs("unknown menu property".into()))
    }
    async fn event(&self, id: i32, event_id: String, _data: OwnedValue, _timestamp: u32) {
        self.dispatch(id, &event_id).await;
    }
    async fn event_group(&self, events: Vec<(i32, String, OwnedValue, u32)>) -> Vec<i32> {
        let mut errors = vec![];
        for (id, event, _, _) in events {
            if !self.dispatch(id, &event).await {
                errors.push(id);
            }
        }
        errors
    }
    async fn about_to_show(&self, _id: i32) -> bool {
        false
    }
    async fn about_to_show_group(&self, ids: Vec<i32>) -> (Vec<i32>, Vec<i32>) {
        let s = self.state.lock().await;
        (vec![], ids.into_iter().filter(|id| s.menu.find(*id).is_none()).collect())
    }
    #[zbus(signal)]
    async fn layout_updated(emitter: &SignalEmitter<'_>, revision: u32, parent: i32) -> zbus::Result<()>;
}

struct Tray {
    state: Shared,
    tx: mpsc::UnboundedSender<Action>,
}

fn icon_theme_path() -> String {
    let exe = std::env::current_exe().ok();
    let Some(icons) = exe
        .as_deref()
        .and_then(std::path::Path::parent)
        .and_then(std::path::Path::parent)
        .map(|p| p.join("share/icons"))
    else {
        return String::new();
    };
    if icons.join(format!("hicolor/scalable/apps/{}.svg", state::icon(Look::Idle))).is_file() {
        icons.to_string_lossy().into_owned()
    } else {
        String::new()
    }
}

#[zbus::interface(name = "org.kde.StatusNotifierItem")]
impl Tray {
    #[zbus(property)]
    fn category(&self) -> &str {
        "ApplicationStatus"
    }
    #[zbus(property)]
    fn id(&self) -> &str {
        SNI_ID
    }
    #[zbus(property)]
    fn title(&self) -> String {
        tr("Maprisma Radio")
    }
    #[zbus(property)]
    fn status(&self) -> &str {
        "Active"
    }
    #[zbus(property)]
    fn window_id(&self) -> u32 {
        0
    }
    #[zbus(property)]
    async fn icon_name(&self) -> &str {
        let s = self.state.lock().await;
        state::icon(state::look_with(&s.playback, &s.schedule))
    }
    #[zbus(property)]
    fn icon_pixmap(&self) -> Pixmaps {
        vec![]
    }
    #[zbus(property)]
    fn icon_theme_path(&self) -> String {
        icon_theme_path()
    }
    #[zbus(property)]
    fn overlay_icon_name(&self) -> &str {
        ""
    }
    #[zbus(property)]
    fn overlay_icon_pixmap(&self) -> Pixmaps {
        vec![]
    }
    #[zbus(property)]
    fn attention_icon_name(&self) -> &str {
        ""
    }
    #[zbus(property)]
    fn attention_icon_pixmap(&self) -> Pixmaps {
        vec![]
    }
    #[zbus(property)]
    fn attention_movie_name(&self) -> &str {
        ""
    }
    #[zbus(property)]
    async fn tool_tip(&self) -> (String, Pixmaps, String, String) {
        let s = self.state.lock().await;
        let mut text = state::status_line(s.shown, &s.playback);
        if let Some(next) = state::schedule_line(&s.schedule) {
            text = format!("{text}  ·  {next}");
        }
        (
            state::icon(state::look_with(&s.playback, &s.schedule)).into(),
            vec![],
            tr("Maprisma Radio"),
            // station names and ICY titles come from the network: never markup in the tooltip
            state::tooltip_markup_safe(&text),
        )
    }
    #[zbus(property)]
    fn item_is_menu(&self) -> bool {
        false
    }
    #[zbus(property)]
    fn menu(&self) -> OwnedObjectPath {
        OwnedObjectPath::try_from("/MenuBar").unwrap()
    }
    fn activate(&self, _x: i32, _y: i32) {
        let _ = self.tx.send(Action::Toggle);
    }
    fn secondary_activate(&self, _x: i32, _y: i32) {
        let _ = self.tx.send(Action::Open);
    }
    fn context_menu(&self, _x: i32, _y: i32) {}
    fn scroll(&self, _delta: i32, _orientation: String) {}
    #[zbus(signal)]
    async fn new_status(emitter: &SignalEmitter<'_>, status: &str) -> zbus::Result<()>;
    #[zbus(signal)]
    async fn new_tool_tip(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
    #[zbus(signal)]
    async fn new_icon(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
}

async fn refresh(
    state: &Shared,
    connection: &Connection,
    shown: bool,
    playback: PlaybackState,
    schedule: ScheduleSummary,
) -> zbus::Result<()> {
    let mut s = state.lock().await;
    let next_menu = menu(shown, &playback, &schedule);
    let menu_changed = s.menu != next_menu;
    let icon_changed = state::look_with(&s.playback, &s.schedule) != state::look_with(&playback, &schedule);
    let state_changed = s.shown != shown || s.playback != playback || s.schedule != schedule;
    let revision = if menu_changed {
        s.menu = next_menu;
        s.revision += 1;
        Some(s.revision)
    } else {
        None
    };
    s.shown = shown;
    s.playback = playback;
    s.schedule = schedule;
    drop(s);
    if let Some(rev) = revision {
        Menu::layout_updated(&SignalEmitter::new(connection, "/MenuBar")?, rev, 0).await?;
    }
    let emitter = SignalEmitter::new(connection, "/StatusNotifierItem")?;
    if icon_changed {
        Tray::new_icon(&emitter).await?;
    }
    if state_changed || menu_changed {
        Tray::new_tool_tip(&emitter).await?;
    }
    Ok(())
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let paths = Paths::session();
    radio_bar::i18n::set_language(&paths.language());
    let programs = Programs::session();
    let proc = std::path::Path::new("/proc");
    let initial_shown = state::shown(&paths, proc);
    let initial_playback = state::playback(&paths, proc);
    let mut schedules = ScheduleReader::default();
    let initial_schedule = schedules.summary(&paths, state::now_epoch());
    let state = Arc::new(Mutex::new(State {
        menu: menu(initial_shown, &initial_playback, &initial_schedule),
        shown: initial_shown,
        playback: initial_playback,
        schedule: initial_schedule,
        revision: 1,
    }));
    let (tx, mut rx) = mpsc::unbounded_channel();
    let connection = zbus::connection::Builder::session()?
        .serve_at("/StatusNotifierItem", Tray { state: state.clone(), tx: tx.clone() })?
        .serve_at("/MenuBar", Menu { state: state.clone(), tx })?
        .build()
        .await?;
    match connection.request_name_with_flags(TRAY_NAME, zbus::fdo::RequestNameFlags::DoNotQueue.into()).await {
        Ok(_) => (),
        Err(zbus::Error::NameTaken) => return Ok(()),
        Err(error) => return Err(error.into()),
    }
    let watcher_connection = connection.clone();
    tokio::spawn(async move {
        let mut registered = String::new();
        loop {
            let owner = match zbus::fdo::DBusProxy::new(&watcher_connection).await {
                Ok(p) => p
                    .get_name_owner("org.kde.StatusNotifierWatcher".try_into().unwrap())
                    .await
                    .map(|s| s.to_string())
                    .unwrap_or_default(),
                Err(_) => String::new(),
            };
            if owner.is_empty() {
                registered.clear();
            } else if owner != registered
                && let Ok(proxy) = zbus::Proxy::new(
                    &watcher_connection,
                    owner.as_str(),
                    "/StatusNotifierWatcher",
                    "org.kde.StatusNotifierWatcher",
                )
                .await
                && proxy
                    .call::<_, _, ()>("RegisterStatusNotifierItem", &(watcher_connection.unique_name().unwrap().as_str(),))
                    .await
                    .is_ok()
            {
                registered = owner;
            }
            tokio::time::sleep(Duration::from_secs(2)).await;
        }
    });
    let mut tick = tokio::time::interval(Duration::from_secs(1));
    loop {
        tokio::select! {
            _ = tick.tick() => {
                radio_bar::i18n::set_language(&paths.language());
                let schedule = schedules.summary(&paths, state::now_epoch());
                refresh(&state, &connection, state::shown(&paths, proc), state::playback(&paths, proc), schedule).await?;
            }
            Some(action) = rx.recv() => {
                match action {
                    Action::Toggle => toggle::click_session(),
                    Action::Open => programs.open().spawn_logged(),
                    Action::Play => programs.play().spawn_logged(),
                    Action::Pause => programs.pause().spawn_logged(),
                    Action::Stop => programs.stop().spawn_logged(),
                    Action::Settings => programs.settings().spawn_logged(),
                    Action::Schedule => programs.schedule().spawn_logged(),
                    Action::Quit => return Ok(()),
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
        let m = menu(false, &PlaybackState::default(), &ScheduleSummary::default());
        let ids: Vec<i32> = m.children.iter().map(|c| c.id).collect();
        assert_eq!(ids, [10, 11, 12, 13, 15, 1, 4, 5, 6]);
        assert_eq!(m.find(15).unwrap().action, Some(Action::Schedule));
        assert!(m.find(14).is_none());
        assert!(m.find(9).is_none());
        assert!(!m.find(10).unwrap().enabled);
        assert!(!m.find(11).unwrap().enabled);
        assert!(!m.find(12).unwrap().enabled);
        assert_eq!(m.find(1).unwrap().label, "Open Maprisma Radio");
        assert_eq!(m.find(1).unwrap().action, Some(Action::Open));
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
        let m = menu(true, &pb, &ScheduleSummary::default());
        assert!(m.find(9).is_none());
        assert!(m.find(10).unwrap().enabled);
        assert!(!m.find(11).unwrap().enabled);
        assert!(!m.find(12).unwrap().enabled);
        assert_eq!(m.find(1).unwrap().label, "Hide Maprisma Radio");
        assert_eq!(m.find(1).unwrap().action, Some(Action::Toggle));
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
        let m = menu(false, &playing, &ScheduleSummary::default());
        let ids: Vec<i32> = m.children.iter().map(|c| c.id).collect();
        assert_eq!(ids, [9, 10, 11, 12, 13, 15, 1, 4, 5, 6]);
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
        let label = menu(false, &hostile, &ScheduleSummary::default()).find(9).unwrap().label.clone();
        assert!(label.starts_with("♫ Bad __FM x"));
        assert!(!label.chars().any(char::is_control));
        assert!(label.chars().count() <= 2 + state::MAX_LABEL_CHARS + 1);

        let paused = PlaybackState {
            status: PlaybackStatus::Paused,
            station: Some("Radio Paradise".into()),
            title: None,
            has_station: true,
        };
        let m_paused = menu(false, &paused, &ScheduleSummary::default());
        assert_eq!(m_paused.find(9).unwrap().label, "⏸ Radio Paradise");
        assert!(!m_paused.find(9).unwrap().enabled);
        assert!(m_paused.find(10).unwrap().enabled);
        assert!(!m_paused.find(11).unwrap().enabled);
        assert!(m_paused.find(12).unwrap().enabled);
        assert_ne!(m, m_paused);

        let waiting = ScheduleSummary { pending: 2, next: Some((1_796_212_800, "Evil_FM\n".into())) };
        let m_sched = menu(false, &PlaybackState::default(), &waiting);
        let ids: Vec<i32> = m_sched.children.iter().map(|c| c.id).collect();
        assert_eq!(ids, [10, 11, 12, 13, 14, 15, 1, 4, 5, 6]);
        let info = m_sched.find(14).unwrap();
        assert!(!info.enabled);
        assert_eq!(info.action, None);
        assert!(info.label.starts_with("⏰ "));
        assert!(info.label.ends_with(" · Evil__FM (+1)"), "{}", info.label);

        radio_bar::i18n::set_language("de");
        let m_de = menu(false, &PlaybackState::default(), &ScheduleSummary::default());
        assert_eq!(m_de.find(1).unwrap().label, "Maprisma Radio öffnen");
        assert_eq!(m_de.find(10).unwrap().label, "Abspielen");
        assert_eq!(m_de.find(11).unwrap().label, "Pausieren");
        assert_eq!(m_de.find(12).unwrap().label, "Stopp");
        radio_bar::i18n::set_language("en");
    }
}
