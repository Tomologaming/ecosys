//! Ecosys Linux app library.
//!
//! The protocol, transport, identity and file handling code is independent of
//! GTK so it can be tested on headless build hosts. The GTK4/libadwaita user
//! interface lives in `ui` and is only compiled with the default `gui` feature.

pub mod discovery;
pub mod engine;
pub mod files;
pub mod i18n;
pub mod identity;

#[cfg(feature = "gui")]
pub mod ui;
