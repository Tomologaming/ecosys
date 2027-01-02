//! Noise XX handshake, SAS pairing and encrypted application messaging.

use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use ecosys_core::message::{
    device_id_from_static_key, PROTOCOL_V1,
};
use ecosys_core::{
    CoreError, HandshakeRole, InMemoryTrustStore, NoiseHandshake, PendingSession, SecureSession,
    ValidatedMessage,
};

use crate::error::{CliError, ExitCode};
use crate::i18n::Lang;
use crate::identity::CliIdentity;
use crate::net::FramedStream;

pub const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(30);
pub const PAIRING_TIMEOUT: Duration = Duration::from_secs(120);
pub const MESSAGE_TIMEOUT: Duration = Duration::from_secs(120);

static MESSAGE_COUNTER: AtomicU64 = AtomicU64::new(0);

/// Fresh protocol identifier: timestamp, process ID and a counter.
pub fn next_identifier(prefix: &str) -> String {
    let millis = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis())
        .unwrap_or(0);
    let counter = MESSAGE_COUNTER.fetch_add(1, Ordering::Relaxed);
    let pid = std::process::id();
    format!("{prefix}-{millis}-{pid}-{counter}")
}

pub fn now_millis() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as i64)
        .unwrap_or(0)
}

/// Run the Noise XX handshake as initiator. All three messages carry empty
/// payloads, matching the native clients.
pub fn initiator_handshake(
    stream: &mut FramedStream,
    identity: &CliIdentity,
    lang: Lang,
) -> Result<PendingSession, CliError> {
    stream.set_read_timeout(Some(HANDSHAKE_TIMEOUT));
    stream.set_write_timeout(Some(HANDSHAKE_TIMEOUT));
    let mut handshake = NoiseHandshake::new(HandshakeRole::Initiator, identity.private_key())
        .map_err(|error| noise_error(error, lang))?;
    let message1 = handshake.write_message(&[]).map_err(|error| noise_error(error, lang))?;
    stream.write_message(&message1).map_err(|error| io_error(error, lang))?;

    let message2 = stream.read_message().map_err(|error| io_error(error, lang))?;
    let payload = handshake.read_message(&message2).map_err(|error| noise_error(error, lang))?;
    if !payload.is_empty() {
        return Err(CliError::security(lang.t(
            "Unerwartete Nutzdaten in der Noise-Handshake-Nachricht.",
            "Unexpected payload in the Noise handshake message.",
        )));
    }

    let message3 = handshake.write_message(&[]).map_err(|error| noise_error(error, lang))?;
    stream.write_message(&message3).map_err(|error| io_error(error, lang))?;

    handshake.finish().map_err(|error| noise_error(error, lang))
}

/// Run the Noise XX handshake as responder.
pub fn responder_handshake(
    stream: &mut FramedStream,
    identity: &CliIdentity,
    lang: Lang,
) -> Result<PendingSession, CliError> {
    stream.set_read_timeout(Some(HANDSHAKE_TIMEOUT));
    stream.set_write_timeout(Some(HANDSHAKE_TIMEOUT));
    let mut handshake = NoiseHandshake::new(HandshakeRole::Responder, identity.private_key())
        .map_err(|error| noise_error(error, lang))?;

    let message1 = stream.read_message().map_err(|error| io_error(error, lang))?;
    let payload = handshake.read_message(&message1).map_err(|error| noise_error(error, lang))?;
    if !payload.is_empty() {
        return Err(CliError::security(lang.t(
            "Unerwartete Nutzdaten in der Noise-Handshake-Nachricht.",
            "Unexpected payload in the Noise handshake message.",
        )));
    }

    let message2 = handshake.write_message(&[]).map_err(|error| noise_error(error, lang))?;
    stream.write_message(&message2).map_err(|error| io_error(error, lang))?;

    let message3 = stream.read_message().map_err(|error| io_error(error, lang))?;
    let payload = handshake.read_message(&message3).map_err(|error| noise_error(error, lang))?;
    if !payload.is_empty() {
        return Err(CliError::security(lang.t(
            "Unerwartete Nutzdaten in der Noise-Handshake-Nachricht.",
            "Unexpected payload in the Noise handshake message.",
        )));
    }

    handshake.finish().map_err(|error| noise_error(error, lang))
}

/// Show the SAS through `confirm`, exchange encrypted mutual confirmation and
/// authorize the session. An unknown peer is never authorized unless the local
/// user confirmed and the encrypted remote confirmation was received.
pub fn complete_pairing<F>(
    stream: &mut FramedStream,
    mut pending: PendingSession,
    confirm: F,
    lang: Lang,
) -> Result<SecureSession, CliError>
where
    F: FnOnce(&str) -> bool,
{
    stream.set_read_timeout(Some(PAIRING_TIMEOUT));
    stream.set_write_timeout(Some(PAIRING_TIMEOUT));
    let sas = pending.pairing_code().display();
    if !confirm(&sas) {
        if let Ok(rejection) = pending.send_pair_rejection() {
            let _ = stream.write_message(&rejection);
        }
        return Err(CliError::security(lang.t(
            "SAS-Code lokal abgelehnt. Verbindung wurde geschlossen.",
            "SAS code rejected locally. Connection closed.",
        )));
    }

    let local_confirmation = pending
        .send_pair_confirmation(true)
        .map_err(|error| noise_error(error, lang))?;
    stream.write_message(&local_confirmation).map_err(|error| io_error(error, lang))?;

    let remote_confirmation = stream.read_message().map_err(|error| io_error(error, lang))?;
    match pending.receive_pair_confirmation(&remote_confirmation) {
        Ok(()) => {}
        Err(CoreError::PairingRejected) => {
            return Err(CliError::security(lang.t(
                "Das andere Gerät hat die Bestätigung abgelehnt.",
                "The other device rejected the confirmation.",
            )));
        }
        Err(_) => {
            return Err(CliError::security(lang.t(
                "Die verschlüsselte Gegenbestätigung ist ungültig.",
                "The encrypted counter-confirmation is invalid.",
            )));
        }
    }

    let mut trust_store = InMemoryTrustStore::default();
    pending.authorize(&mut trust_store).map_err(|error| match error {
        CoreError::PairingNotConfirmed => CliError::security(lang.t(
            "Paarung wurde nicht auf beiden Geräten bestätigt.",
            "Pairing was not confirmed on both devices.",
        )),
        CoreError::PairingRejected => CliError::security(lang.t(
            "Die Paarung wurde abgelehnt.",
            "Pairing was rejected.",
        )),
        other => noise_error(other, lang),
    })
}

/// Authorized encrypted session with typed receive helpers.
pub struct CliSession {
    pub stream: FramedStream,
    pub session: SecureSession,
    pub local_public_key: [u8; 32],
    pub peer_name: Option<String>,
    pub peer_device_id: String,
}

impl CliSession {
    pub fn new(stream: FramedStream, session: SecureSession, local_public_key: [u8; 32]) -> Self {
        let peer_device_id = device_id_from_static_key(session.remote_static_key());
        Self {
            stream,
            session,
            local_public_key,
            peer_name: None,
            peer_device_id,
        }
    }

    pub fn set_timeout(&self, timeout: Option<Duration>) {
        self.stream.set_read_timeout(timeout);
        self.stream.set_write_timeout(timeout);
    }

    /// Encrypt and send one validated application envelope.
    pub fn send_envelope(&mut self, envelope: &[u8]) -> Result<(), CliError> {
        let frame = self.session.encrypt_frame(envelope).map_err(|error| {
            CliError::new(ExitCode::Transfer, format!("{}: {error}", "encrypt"))
        })?;
        self.stream.write_raw(&frame).map_err(|error| io_error(error, Lang::En))
    }

    /// Read, authenticate, validate and bind the next application message.
    /// Returns `Ok(None)` on a clean peer disconnect before a frame starts.
    pub fn receive_message(&mut self, lang: Lang) -> Result<Option<ValidatedMessage>, CliError> {
        let raw = match self.stream.read_raw() {
            Ok(raw) => raw,
            Err(error) if error.kind() == std::io::ErrorKind::UnexpectedEof => return Ok(None),
            Err(error) => return Err(io_error(error, lang)),
        };
        let plaintext = match self.session.decrypt_frame(&raw) {
            Ok(plaintext) => plaintext,
            Err(error) => {
                self.session.close();
                return Err(CliError::security(format!(
                    "{}: {error}",
                    lang.t("Authentifizierung fehlgeschlagen", "Authentication failed")
                )));
            }
        };
        let message = match self.session.validate_message(&plaintext) {
            Ok(message) => message,
            Err(error) => {
                self.session.close();
                return Err(CliError::security(format!(
                    "{}: {error}",
                    lang.t("Ungültige Nachricht", "Invalid message")
                )));
            }
        };
        if message.kind == ecosys_core::MessageKind::Hello {
            if let Some(name) = message.payload.get("deviceName").and_then(|v| v.as_str()) {
                self.peer_name = Some(crate::net::sanitize_name(name));
            }
        }
        Ok(Some(message))
    }

    /// Send an encrypted `hello` with display metadata (never identity proof).
    pub fn send_hello(&mut self, device_name: &str, platform: &str, lang: Lang) -> Result<(), CliError> {
        let envelope = encode_hello(&self.local_public_key, device_name, platform, lang)?;
        self.send_envelope(&envelope)
    }
}

/// Encode a bounded `hello` envelope. The sender ID is derived with the core
/// helper and the envelope is re-validated by the core parser.
pub fn encode_hello(
    local_public_key: &[u8; 32],
    device_name: &str,
    platform: &str,
    lang: Lang,
) -> Result<Vec<u8>, CliError> {
    let name = crate::net::sanitize_name(device_name);
    let platform = platform.chars().filter(|c| c.is_ascii_alphanumeric()).take(16).collect::<String>();
    let platform = if platform.is_empty() { "cli".to_string() } else { platform };
    let sender = device_id_from_static_key(local_public_key);
    let timestamp = now_millis();
    let envelope = serde_json::json!({
        "protocol": PROTOCOL_V1,
        "type": "hello",
        "messageId": next_identifier("hello"),
        "sender": sender,
        "timestamp": timestamp,
        "payload": {
            "deviceName": name,
            "platform": platform,
            "capabilities": ["hello", "file.offer", "file.ack", "file.finish", "file.complete"]
        }
    });
    let encoded = serde_json::to_vec(&envelope).map_err(|_| {
        CliError::error(lang.t("Nachricht konnte nicht kodiert werden.", "Could not encode message."))
    })?;
    ValidatedMessage::parse(&encoded).map_err(|error| {
        CliError::error(format!(
            "{}: {error}",
            lang.t("Nachricht konnte nicht validiert werden.", "Could not validate message.")
        ))
    })?;
    Ok(encoded)
}

pub fn noise_error(error: CoreError, lang: Lang) -> CliError {
    CliError::security(format!(
        "{}: {error}",
        lang.t("Sicherheitsfehler", "Security error")
    ))
}

pub fn io_error(error: std::io::Error, lang: Lang) -> CliError {
    if matches!(error.kind(), std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock) {
        return CliError::new(
            ExitCode::Transfer,
            lang.t("Zeitüberschreitung bei der Verbindung.", "Connection timed out.").to_string(),
        );
    }
    if error.kind() == std::io::ErrorKind::UnexpectedEof {
        return CliError::new(
            ExitCode::Transfer,
            lang.t("Das andere Gerät hat die Verbindung getrennt.", "The other device closed the connection.").to_string(),
        );
    }
    if error.kind() == std::io::ErrorKind::InvalidData {
        return CliError::security(format!(
            "{}: {error}",
            lang.t("Ungültiger Frame empfangen.", "Received an invalid frame.")
        ));
    }
    CliError::error(format!(
        "{}: {error}",
        lang.t("Netzwerkfehler", "Network error")
    ))
}
