//! Noise XX handshake and pending-session authorization.
//!
//! Exact suite: Noise_XX_25519_ChaChaPoly_BLAKE2s.
//! The prologue is the UTF-8 bytes "ecosys/1" followed by the raw 16-byte
//! Ecosys service UUID from VERSCHLÜSSLUNG.MD.

use snow::{Builder, HandshakeState, params::NoiseParams};
use zeroize::{Zeroize, Zeroizing};

use crate::{
    CoreError,
    pairing::PairingCode,
    session::SecureSession,
    trust::TrustStore,
};

const NOISE_PATTERN: &str = "Noise_XX_25519_ChaChaPoly_BLAKE2s";
const PROTOCOL_LABEL: &[u8] = b"ecosys/1";
pub const ECOSYS_SERVICE_UUID_BYTES: [u8; 16] = [
    0x6E, 0x6F, 0x4D, 0x4F, 0x00, 0x02, 0x4D, 0x4F,
    0x4D, 0x4F, 0x45, 0x43, 0x4F, 0x59, 0x53, 0x00,
];

/// Long-term identity generated once during device setup. Its private key is
/// zeroized when this value is dropped. Persist it in the platform secret
/// store before dropping it; never log, export, or regenerate it on reconnect.
pub struct GeneratedIdentity {
    public_key: [u8; 32],
    private_key: Zeroizing<[u8; 32]>,
}

impl GeneratedIdentity {
    pub fn public_key(&self) -> &[u8; 32] {
        &self.public_key
    }

    pub fn private_key(&self) -> &[u8; 32] {
        &self.private_key
    }
}

/// Generate a long-term static identity keypair once during device setup.
pub fn generate_static_keypair() -> Result<GeneratedIdentity, CoreError> {
    let params: NoiseParams = NOISE_PATTERN.parse().map_err(|_| CoreError::InvalidState)?;
    let mut keypair = Builder::new(params).generate_keypair()?;

    let mut private: [u8; 32] = keypair.private.as_slice()
        .try_into()
        .map_err(|_| CoreError::MissingRemoteStatic)?;
    let public: [u8; 32] = keypair.public.as_slice()
        .try_into()
        .map_err(|_| CoreError::MissingRemoteStatic)?;

    keypair.private.zeroize();
    keypair.public.zeroize();

    // Arrays are Copy; explicitly clear the stack copy after transferring a
    // separate copy into Zeroizing so the temporary does not linger.
    let protected_private = Zeroizing::new(private);
    private.zeroize();

    Ok(GeneratedIdentity {
        public_key: public,
        private_key: protected_private,
    })
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum HandshakeRole {
    Initiator,
    Responder,
}

pub struct NoiseHandshake {
    state: HandshakeState,
}

impl NoiseHandshake {
    /// Construct a handshake using the device's persistent 32-byte Noise
    /// static private key, loaded by the platform from its protected secret
    /// store. Never generate a new identity for each connection.
    pub fn new(
        role: HandshakeRole,
        local_static_private_key: &[u8; 32],
    ) -> Result<Self, CoreError> {
        let params: NoiseParams = NOISE_PATTERN.parse().map_err(|_| CoreError::InvalidState)?;
        let mut prologue = Vec::with_capacity(PROTOCOL_LABEL.len() + ECOSYS_SERVICE_UUID_BYTES.len());
        prologue.extend_from_slice(PROTOCOL_LABEL);
        prologue.extend_from_slice(&ECOSYS_SERVICE_UUID_BYTES);

        // snow 0.9.6 builder setters are infallible; validation occurs when
        // the handshake state is built.
        let builder = Builder::new(params)
            .local_private_key(local_static_private_key)
            .prologue(&prologue);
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
            local_confirmed: false,
            remote_confirmed: false,
            local_rejected: false,
            remote_rejected: false,
        })
    }
}

/// A completed Noise handshake that is not yet authorized for application data.
pub struct PendingSession {
    transport: snow::TransportState,
    remote_static_key: [u8; 32],
    pairing_code: PairingCode,
    local_confirmed: bool,
    remote_confirmed: bool,
    local_rejected: bool,
    remote_rejected: bool,
}

impl PendingSession {
    pub fn remote_static_key(&self) -> &[u8; 32] {
        &self.remote_static_key
    }

    pub fn pairing_code(&self) -> PairingCode {
        self.pairing_code
    }

    /// Send the encrypted CONFIRM_PAIR control message only after the local
    /// user has compared and approved the SAS on both screens.
    pub fn send_pair_confirmation(&mut self, local_user_confirmed: bool) -> Result<Vec<u8>, CoreError> {
        if !local_user_confirmed || self.local_confirmed || self.local_rejected || self.remote_rejected {
            return Err(CoreError::PairingNotConfirmed);
        }
        let mut ciphertext = [0u8; 64];
        let length = self.transport.write_message(&[0x02], &mut ciphertext)?;
        self.local_confirmed = true;
        Ok(ciphertext[..length].to_vec())
    }

    /// Send an encrypted REJECT_PAIR control message so the remote device
    /// aborts immediately when the local user rejects the SAS or the codes
    /// do not match. Rejection is terminal for this pending session.
    pub fn send_pair_rejection(&mut self) -> Result<Vec<u8>, CoreError> {
        if self.local_confirmed || self.local_rejected || self.remote_rejected {
            return Err(CoreError::InvalidState);
        }
        let mut ciphertext = [0u8; 64];
        let length = self.transport.write_message(&[0x03], &mut ciphertext)?;
        self.local_rejected = true;
        Ok(ciphertext[..length].to_vec())
    }

    /// Accept only an authenticated, encrypted CONFIRM_PAIR or REJECT_PAIR
    /// message from the remote peer. Arbitrary booleans from a platform shell
    /// cannot authorize or reject a pending pairing.
    pub fn receive_pair_confirmation(&mut self, ciphertext: &[u8]) -> Result<(), CoreError> {
        if self.remote_confirmed || self.remote_rejected || ciphertext.is_empty() || ciphertext.len() > 64 {
            return Err(CoreError::InvalidState);
        }
        let mut plaintext = [0u8; 64];
        let length = self.transport.read_message(ciphertext, &mut plaintext)?;
        if length != 1 {
            return Err(CoreError::PairingNotConfirmed);
        }
        match plaintext[0] {
            0x02 => {
                self.remote_confirmed = true;
                Ok(())
            }
            0x03 => {
                self.remote_rejected = true;
                Err(CoreError::PairingRejected)
            }
            _ => Err(CoreError::PairingNotConfirmed),
        }
    }

    /// Known keys may proceed without a new prompt. Unknown keys are persisted
    /// only after the local user approved and the encrypted CONFIRM_PAIR
    /// control message was received from the remote user.
    pub fn authorize(
        self,
        trust_store: &mut dyn TrustStore,
    ) -> Result<SecureSession, CoreError> {
        if self.local_rejected || self.remote_rejected {
            return Err(CoreError::PairingRejected);
        }
        let already_trusted = trust_store.contains(&self.remote_static_key)?;
        if !already_trusted {
            if !(self.local_confirmed && self.remote_confirmed) {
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
        let initiator_key = [0x11u8; 32];
        let responder_key = [0x22u8; 32];
        let mut initiator = NoiseHandshake::new(HandshakeRole::Initiator, &initiator_key).unwrap();
        let mut responder = NoiseHandshake::new(HandshakeRole::Responder, &responder_key).unwrap();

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
    fn generated_identity_contains_32_byte_keys() {
        let identity = generate_static_keypair().unwrap();
        assert_eq!(identity.public_key().len(), 32);
        assert_eq!(identity.private_key().len(), 32);
    }

    #[test]
    fn noise_xx_establishes_matching_sas_and_encrypted_channel() {
        let (initiator_pending, responder_pending) = complete_handshake();
        assert_eq!(initiator_pending.pairing_code(), responder_pending.pairing_code());

        let mut initiator_pending = initiator_pending;
        let mut responder_pending = responder_pending;
        let initiator_confirmation = initiator_pending.send_pair_confirmation(true).unwrap();
        let responder_confirmation = responder_pending.send_pair_confirmation(true).unwrap();
        initiator_pending.receive_pair_confirmation(&responder_confirmation).unwrap();
        responder_pending.receive_pair_confirmation(&initiator_confirmation).unwrap();

        let mut initiator_store = InMemoryTrustStore::default();
        let mut responder_store = InMemoryTrustStore::default();
        let mut initiator = initiator_pending.authorize(&mut initiator_store).unwrap();
        let mut responder = responder_pending.authorize(&mut responder_store).unwrap();

        let encoded_frame = initiator.encrypt_frame(b"secret payload").unwrap();
        assert_ne!(encoded_frame.as_slice(), &b"secret payload"[..]);
        assert_eq!(
            responder.decrypt_frame(&encoded_frame).unwrap(),
            b"secret payload".to_vec()
        );
        assert!(initiator.is_active());
        assert!(responder.is_active());
    }

    #[test]
    fn modified_ciphertext_is_rejected() {
        let (initiator_pending, responder_pending) = complete_handshake();
        let mut initiator_pending = initiator_pending;
        let mut responder_pending = responder_pending;
        let initiator_confirmation = initiator_pending.send_pair_confirmation(true).unwrap();
        let responder_confirmation = responder_pending.send_pair_confirmation(true).unwrap();
        initiator_pending.receive_pair_confirmation(&responder_confirmation).unwrap();
        responder_pending.receive_pair_confirmation(&initiator_confirmation).unwrap();

        let mut initiator_store = InMemoryTrustStore::default();
        let mut responder_store = InMemoryTrustStore::default();
        let mut initiator = initiator_pending.authorize(&mut initiator_store).unwrap();
        let mut responder = responder_pending.authorize(&mut responder_store).unwrap();

        let mut ciphertext = initiator.encrypt(b"tamper test").unwrap();
        ciphertext[0] ^= 0x80;
        assert!(responder.decrypt(&ciphertext).is_err());
        assert!(!responder.is_active());
        assert!(matches!(
            responder.decrypt(b"later ciphertext"),
            Err(CoreError::SessionClosed)
        ));
    }

    #[test]
    fn malformed_inbound_frame_closes_the_secure_session() {
        let (initiator_pending, responder_pending) = complete_handshake();
        let mut initiator_pending = initiator_pending;
        let mut responder_pending = responder_pending;
        let initiator_confirmation = initiator_pending.send_pair_confirmation(true).unwrap();
        let responder_confirmation = responder_pending.send_pair_confirmation(true).unwrap();
        initiator_pending.receive_pair_confirmation(&responder_confirmation).unwrap();
        responder_pending.receive_pair_confirmation(&initiator_confirmation).unwrap();

        let mut initiator_store = InMemoryTrustStore::default();
        let mut responder_store = InMemoryTrustStore::default();
        let mut _initiator = initiator_pending.authorize(&mut initiator_store).unwrap();
        let mut responder = responder_pending.authorize(&mut responder_store).unwrap();

        assert!(matches!(
            responder.decrypt_frame(&[0, 0]),
            Err(CoreError::InvalidFrame)
        ));
        assert!(!responder.is_active());
    }

    #[test]
    fn unknown_peer_cannot_send_before_both_confirmations() {
        let (pending, _) = complete_handshake();
        let mut store = InMemoryTrustStore::default();
        let mut pending = pending;
        pending.send_pair_confirmation(true).unwrap();
        let result = pending.authorize(&mut store);
        assert!(matches!(result, Err(CoreError::PairingNotConfirmed)));
    }

    #[test]
    fn encrypted_rejection_aborts_both_sides_and_blocks_authorization() {
        let (mut initiator_pending, mut responder_pending) = complete_handshake();
        let rejection = responder_pending.send_pair_rejection().unwrap();
        assert!(matches!(
            responder_pending.send_pair_confirmation(true),
            Err(CoreError::PairingNotConfirmed)
        ));
        assert!(matches!(
            initiator_pending.receive_pair_confirmation(&rejection),
            Err(CoreError::PairingRejected)
        ));

        let mut initiator_store = InMemoryTrustStore::default();
        let mut responder_store = InMemoryTrustStore::default();
        assert!(matches!(
            initiator_pending.authorize(&mut initiator_store),
            Err(CoreError::PairingRejected)
        ));
        assert!(matches!(
            responder_pending.authorize(&mut responder_store),
            Err(CoreError::PairingRejected)
        ));
    }

    #[test]
    fn one_sided_confirmation_cannot_survive_remote_rejection() {
        let (mut initiator_pending, mut responder_pending) = complete_handshake();
        let _ = initiator_pending.send_pair_confirmation(true).unwrap();
        let rejection = responder_pending.send_pair_rejection().unwrap();
        assert!(matches!(
            initiator_pending.receive_pair_confirmation(&rejection),
            Err(CoreError::PairingRejected)
        ));
        let mut initiator_store = InMemoryTrustStore::default();
        assert!(matches!(
            initiator_pending.authorize(&mut initiator_store),
            Err(CoreError::PairingRejected)
        ));
    }

    #[test]
    fn trusted_peer_does_not_need_repeated_confirmation() {
        let (pending, _) = complete_handshake();
        let mut store = InMemoryTrustStore::default();
        store.remember(*pending.remote_static_key()).unwrap();
        assert!(pending.authorize(&mut store).is_ok());
    }
}
