//! Noise XX handshake and pending-session authorization.
//!
//! Exact suite: Noise_XX_25519_ChaChaPoly_BLAKE2s.
//! The prologue is the UTF-8 bytes "ecosys/1" followed by the raw 16-byte
//! Ecosys service UUID from VERSCHLÜSSLUNG.MD.

use snow::{Builder, HandshakeState, params::NoiseParams};

use crate::{
    CoreError,
    pairing::PairingCode,
    session::SecureSession,
    trust::TrustStore,
};

const NOISE_PATTERN: &str = "Noise_XX_25519_ChaChaPoly_BLAKE2s";
const PROTOCOL_LABEL: &[u8] = b"ecosys/1";
const SERVICE_UUID: [u8; 16] = [
    0x6E, 0x6F, 0x4D, 0x4F, 0x00, 0x02, 0x4D, 0x4F,
    0x4D, 0x4F, 0x45, 0x43, 0x4F, 0x59, 0x53, 0x00,
];

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum HandshakeRole {
    Initiator,
    Responder,
}

pub struct NoiseHandshake {
    state: HandshakeState,
}

impl NoiseHandshake {
    pub fn new(role: HandshakeRole) -> Result<Self, CoreError> {
        let params: NoiseParams = NOISE_PATTERN.parse().map_err(|_| CoreError::InvalidState)?;
        let mut prologue = Vec::with_capacity(PROTOCOL_LABEL.len() + SERVICE_UUID.len());
        prologue.extend_from_slice(PROTOCOL_LABEL);
        prologue.extend_from_slice(&SERVICE_UUID);

        let builder = Builder::new(params).prologue(&prologue)?;
        let state = match role {
            HandshakeRole::Initiator => builder.build_initiator()?,
            HandshakeRole::Responder => builder.build_responder()?,
        };
        Ok(Self { state })
    }

    pub fn is_finished(&self) -> bool {
        self.state.is_handshake_finished()
    }

    /// Write the next Noise handshake message. Payloads are encrypted by Noise
    /// whenever the pattern has established the relevant cipher state.
    pub fn write_message(&mut self, payload: &[u8]) -> Result<Vec<u8>, CoreError> {
        if self.is_finished() {
            return Err(CoreError::InvalidState);
        }
        let mut output = vec![0u8; 65_535];
        let length = self.state.write_message(payload, &mut output)?;
        output.truncate(length);
        Ok(output)
    }

    /// Read the next Noise handshake message and return its authenticated
    /// payload, if that step carries one.
    pub fn read_message(&mut self, message: &[u8]) -> Result<Vec<u8>, CoreError> {
        if self.is_finished() || message.is_empty() || message.len() > 65_535 {
            return Err(CoreError::InvalidState);
        }
        let mut payload = vec![0u8; 65_535];
        let length = self.state.read_message(message, &mut payload)?;
        payload.truncate(length);
        Ok(payload)
    }

    /// Finish only after all three XX messages have completed successfully.
    pub fn finish(self) -> Result<PendingSession, CoreError> {
        if !self.state.is_handshake_finished() {
            return Err(CoreError::InvalidState);
        }

        let remote = self
            .state
            .get_remote_static()
            .ok_or(CoreError::MissingRemoteStatic)?;
        if remote.len() != 32 {
            return Err(CoreError::MissingRemoteStatic);
        }
        let mut remote_static_key = [0u8; 32];
        remote_static_key.copy_from_slice(remote);

        let handshake_hash = self.state.get_handshake_hash().to_vec();
        let pairing_code = PairingCode::from_handshake_hash(&handshake_hash)?;
        let transport = self.state.into_transport_mode()?;

        Ok(PendingSession {
            transport,
            remote_static_key,
            pairing_code,
        })
    }
}

/// A completed Noise handshake that is not yet authorized for application data.
pub struct PendingSession {
    transport: snow::TransportState,
    remote_static_key: [u8; 32],
    pairing_code: PairingCode,
}

impl PendingSession {
    pub fn remote_static_key(&self) -> &[u8; 32] {
        &self.remote_static_key
    }

    pub fn pairing_code(&self) -> PairingCode {
        self.pairing_code
    }

    /// Known keys may proceed without a new prompt. Unknown keys are persisted
    /// only after explicit confirmation on both devices.
    pub fn authorize(
        self,
        trust_store: &mut dyn TrustStore,
        local_confirmed: bool,
        remote_confirmed: bool,
    ) -> Result<SecureSession, CoreError> {
        let already_trusted = trust_store.contains(&self.remote_static_key)?;
        if !already_trusted {
            if !(local_confirmed && remote_confirmed) {
                return Err(CoreError::PairingNotConfirmed);
            }
            trust_store.remember(self.remote_static_key)?;
        }

        Ok(SecureSession::new(self.transport, self.remote_static_key))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::InMemoryTrustStore;

    fn complete_handshake() -> (PendingSession, PendingSession) {
        let mut initiator = NoiseHandshake::new(HandshakeRole::Initiator).unwrap();
        let mut responder = NoiseHandshake::new(HandshakeRole::Responder).unwrap();

        let message1 = initiator.write_message(&[]).unwrap();
        assert!(responder.read_message(&message1).unwrap().is_empty());

        let hello_responder = b"hello-responder";
        let message2 = responder.write_message(hello_responder).unwrap();
        assert_eq!(initiator.read_message(&message2).unwrap(), hello_responder);

        let hello_initiator = b"hello-initiator";
        let message3 = initiator.write_message(hello_initiator).unwrap();
        assert_eq!(responder.read_message(&message3).unwrap(), hello_initiator);

        assert!(initiator.is_finished());
        assert!(responder.is_finished());
        (initiator.finish().unwrap(), responder.finish().unwrap())
    }

    #[test]
    fn noise_xx_establishes_matching_sas_and_encrypted_channel() {
        let (initiator_pending, responder_pending) = complete_handshake();
        assert_eq!(initiator_pending.pairing_code(), responder_pending.pairing_code());

        let mut initiator_store = InMemoryTrustStore::default();
        let mut responder_store = InMemoryTrustStore::default();
        let mut initiator = initiator_pending
            .authorize(&mut initiator_store, true, true)
            .unwrap();
        let mut responder = responder_pending
            .authorize(&mut responder_store, true, true)
            .unwrap();

        let ciphertext = initiator.encrypt(b"secret payload").unwrap();
        assert_ne!(ciphertext, b"secret payload");
        assert_eq!(responder.decrypt(&ciphertext).unwrap(), b"secret payload");
    }

    #[test]
    fn unknown_peer_cannot_send_before_both_confirmations() {
        let (pending, _) = complete_handshake();
        let mut store = InMemoryTrustStore::default();
        let result = pending.authorize(&mut store, true, false);
        assert!(matches!(result, Err(CoreError::PairingNotConfirmed)));
    }

    #[test]
    fn trusted_peer_does_not_need_repeated_confirmation() {
        let (pending, _) = complete_handshake();
        let mut store = InMemoryTrustStore::default();
        store.remember(*pending.remote_static_key()).unwrap();
        assert!(pending.authorize(&mut store, false, false).is_ok());
    }
}
