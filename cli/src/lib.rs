//! Command-line sender and receiver for encrypted Ecosys LAN file transfers.
//!
//! The CLI uses the shared `ecosys-core` crate for Noise XX, SAS derivation,
//! encrypted frames and `ecosys/1` validation. It carries the same LAN
//! transport as the iOS and Windows clients: TCP port 53318, a tiny HTTP-style
//! discovery probe and two-byte big-endian Noise stream framing.

pub mod base64;
pub mod error;
pub mod i18n;
pub mod identity;
pub mod net;
pub mod protocol;
pub mod transfer;

pub use error::{CliError, ExitCode};
pub use i18n::Lang;
