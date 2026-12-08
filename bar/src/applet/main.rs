//! maprisma-radio-applet: COSMIC panel applet for Maprisma Radio.
use radio_bar::APP_ID;
use radio_bar::paths::Paths;
use radio_bar::state::{self, Look, PlaybackState, ScheduleReader, ScheduleSummary};
use std::sync::LazyLock;
use std::time::Duration;

use cosmic::app::{Core, Task};
use cosmic::applet::cosmic_panel_config::PanelAnchor;
use cosmic::iced::Subscription;
use cosmic::iced::widget::svg as iced_svg;
use cosmic::widget::{Id, autosize, button, icon, text};
use cosmic::{Element, theme};

static AUTOSIZE_ID: LazyLock<Id> = LazyLock::new(|| Id::new("radio-autosize"));

fn main() -> cosmic::iced::Result {
    cosmic::applet::run::<Applet>(())
}

#[derive(Default)]
struct Applet {
    core: Core,
    shown: bool,
    playback: PlaybackState,
    schedule: ScheduleSummary,
}

#[derive(Debug, Clone)]
enum Message {
    Toggle,
    State(bool, PlaybackState, ScheduleSummary),
}

fn watch() -> Subscription<Message> {
    Subscription::run(|| {
        cosmic::iced::stream::channel(
            8,
            |mut output: cosmic::iced::futures::channel::mpsc::Sender<Message>| async move {
                let paths = Paths::session();
                let proc = std::path::Path::new("/proc");
                let mut schedules = ScheduleReader::default();
                // The files are read again only when they changed; sent on only when it changed.
                let mut reader = state::Reader::default();
                let mut settings = radio_bar::stamp::Watch::default();
                let mut last = None;
                loop {
                    let language_changed = settings.changed(&paths.settings());
                    if language_changed {
                        radio_bar::i18n::set_language(&paths.language());
                    }
                    let shown = reader.shown(&paths, proc);
                    let playback = reader.playback(&paths, proc);
                    let schedule = schedules.summary(&paths, state::now_epoch());
                    let now = (shown, playback, schedule);
                    if (language_changed || last.as_ref() != Some(&now))
                        && output.try_send(Message::State(now.0, now.1.clone(), now.2.clone())).is_ok()
                    {
                        last = Some(now);
                    }
                    tokio::time::sleep(Duration::from_secs(1)).await;
                }
            },
        )
    })
}

impl cosmic::Application for Applet {
    type Executor = cosmic::SingleThreadExecutor;
    type Flags = ();
    type Message = Message;
    const APP_ID: &'static str = APP_ID;

    fn core(&self) -> &Core {
        &self.core
    }

    fn core_mut(&mut self) -> &mut Core {
        &mut self.core
    }

    fn init(core: Core, _flags: ()) -> (Self, Task<Message>) {
        (Self { core, ..Default::default() }, Task::none())
    }

    fn subscription(&self) -> Subscription<Message> {
        watch()
    }

    fn update(&mut self, message: Message) -> Task<Message> {
        match message {
            Message::Toggle => radio_bar::toggle::click_session(),
            Message::State(shown, playback, schedule) => {
                self.shown = shown;
                self.playback = playback;
                self.schedule = schedule;
            }
        }
        Task::none()
    }

    fn view(&self) -> Element<'_, Message> {
        let horizontal = matches!(self.core.applet.anchor, PanelAnchor::Top | PanelAnchor::Bottom);
        let padding = self.core.applet.suggested_padding(true).0;
        let size = self.core.applet.suggested_size(true).0;
        let look = state::look_with(&self.playback, &self.schedule);
        let mut bar_icon = icon::from_name(state::icon(look)).size(size).symbolic(true).icon();
        if look == Look::Playing {
            bar_icon = bar_icon.class(theme::Svg::custom(|theme: &cosmic::Theme| iced_svg::Style {
                color: Some(theme.cosmic().accent_color().into()),
            }));
        }
        let button = button::custom(bar_icon)
            .padding(if horizontal { [0, padding] } else { [padding, 0] })
            .on_press_down(Message::Toggle)
            .class(theme::Button::AppletIcon);
        let tooltip_pos = match self.core.applet.anchor {
            PanelAnchor::Top => cosmic::widget::tooltip::Position::Bottom,
            PanelAnchor::Bottom => cosmic::widget::tooltip::Position::Top,
            PanelAnchor::Left => cosmic::widget::tooltip::Position::Right,
            PanelAnchor::Right => cosmic::widget::tooltip::Position::Left,
        };
        autosize::autosize(
            cosmic::widget::tooltip(
                button,
                text::body(match state::schedule_line(&self.schedule) {
                    Some(next) => format!("{}\n{next}", state::status_line(self.shown, &self.playback)),
                    None => state::status_line(self.shown, &self.playback),
                }),
                tooltip_pos,
            ),
            AUTOSIZE_ID.clone(),
        )
        .into()
    }

    fn style(&self) -> Option<cosmic::iced::theme::Style> {
        Some(cosmic::applet::style())
    }
}
