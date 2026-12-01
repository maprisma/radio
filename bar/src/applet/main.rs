//! maprisma-radio-applet: COSMIC panel applet for Maprisma Radio.
use radio_bar::APP_ID;
use radio_bar::paths::Paths;
use radio_bar::state::{self, Look, PlaybackState};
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
}

#[derive(Debug, Clone)]
enum Message {
    Toggle,
    State(bool, PlaybackState),
}

fn watch() -> Subscription<Message> {
    Subscription::run(|| {
        cosmic::iced::stream::channel(
            8,
            |mut output: cosmic::iced::futures::channel::mpsc::Sender<Message>| async move {
                let paths = Paths::session();
                let proc = std::path::Path::new("/proc");
                loop {
                    radio_bar::i18n::set_language(&paths.language());
                    let shown = state::shown(&paths, proc);
                    let playback = state::playback(&paths, proc);
                    let _ = output.try_send(Message::State(shown, playback));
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
            Message::State(shown, playback) => {
                self.shown = shown;
                self.playback = playback;
            }
        }
        Task::none()
    }

    fn view(&self) -> Element<'_, Message> {
        let horizontal = matches!(self.core.applet.anchor, PanelAnchor::Top | PanelAnchor::Bottom);
        let padding = self.core.applet.suggested_padding(true).0;
        let size = self.core.applet.suggested_size(true).0;
        let look = state::look(&self.playback);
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
                text::body(state::status_line(self.shown, &self.playback)),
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
