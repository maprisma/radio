//! Maprisma Radio's bar icon, shared by the COSMIC applet (`maprisma-radio-applet`) and the SNI
//! tray for KDE Plasma and Hyprland (`maprisma-radio-tray`).
pub mod i18n;
pub mod paths;
pub mod programs;
/// Re-read a file only after it changed (maprisma-kit-applet's).
pub use maprisma_kit_applet::stamp;
pub mod state;
pub mod toggle;

/// The applet's id (its desktop entry and icon names), matching every Maprisma panel applet.
pub const APP_ID: &str = "io.github.ubruckhaus.CosmicMaprismaRadio";
/// The tray's own D-Bus name (one tray per session).
pub const TRAY_NAME: &str = "io.github.ubruckhaus.CosmicMaprismaRadio.Tray";
/// The StatusNotifierItem `Id` (Maprisma Settings' `kdeId`, Maprisma Shell's `tray:<id>`).
pub const SNI_ID: &str = "maprisma-radio";
