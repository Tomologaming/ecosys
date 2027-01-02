//! Transport-independent security primitives for Ecosys.
//!
//! This crate deliberately does not implement Bluetooth access or general
//! file-system access. Platform shells provide an opaque byte stream and
//! protected secret storage. The only file the core writes is the caller-chosen
//! known-device metadata document (public data only, never private keys).
//! Application data must only be sent through an authorized SecureSession.

pub mod ble_fragment;
pub mod frame;
pub mod file_transfer;
pub mod hello;
pub mod known_devices;
pub mod message;
pub mod noise;
pub mod pairing;
pub mod receipts;
pub mod session;
pub mod trust;
pub mod android_jni;
pub mod ios_ffi;
pub mod windows_ffi;

pub use hello::HelloPayload;
pub use known_devices::{KeyStatus, KnownDevice, KnownDevices, RememberOutcome};
pub use message::{MessageKind, ValidatedMessage};
pub use noise::{generate_static_keypair, GeneratedIdentity, HandshakeRole, NoiseHandshake, PendingSession, ECOSYS_SERVICE_UUID_BYTES};
pub use pairing::PairingCode;
pub use receipts::{DeliveryReceiptLedger, DeliveryStatus, MAX_PENDING_DELIVERIES};
pub use session::SecureSession;
pub use trust::{InMemoryTrustStore, TrustStore};

use thiserror::Error;

/// Maximum plaintext or ciphertext protocol message size.
pub const MAX_MESSAGE_SIZE: usize = u16::MAX as usize;

#[derive(Debug, Error)]
pub enum CoreError {
    #[error("Noise error: {0}")]
    Noise(#[from] snow::Error),
    #[error("invalid protocol state")]
    InvalidState,
    #[error("remote static key is missing or malformed")]
    MissingRemoteStatic,
    #[error("pairing requires confirmation by both users")]
    PairingNotConfirmed,
    #[error("pairing was rejected by a peer")]
    PairingRejected,
    #[error("message exceeds the protocol size limit")]
    MessageTooLarge,
    #[error("invalid application message")]
    InvalidMessage,
    #[error("trust store error: {0}")]
    TrustStore(String),
    #[error("frame is truncated or malformed")]
    InvalidFrame,
    #[error("secure session is closed")]
    SessionClosed,
}
