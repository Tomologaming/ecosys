//! Authenticated encrypted transport sessions.
//!
//! A SecureSession can only be constructed by authorizing a completed Noise
//! handshake. No plaintext fallback is exposed by this API. Any inbound
//! framing or authentication failure permanently closes the session.

use snow::TransportState;
use zeroize::Zeroizing;

use crate::message::{MessageKind, MessageReplayGuard, ValidatedMessage};
use crate::receipts::DeliveryReceiptLedger;

use crate::{frame, CoreError, MAX_MESSAGE_SIZE};

pub struct SecureSession {
    transport: Option<TransportState>,
    remote_static_key: [u8; 32],
    replay_guard: MessageReplayGuard,
    delivery_ledger: DeliveryReceiptLedger,
}

impl SecureSession {
    pub(crate) fn new(
        transport: TransportState,
        remote_static_key: [u8; 32],
    ) -> Self {
        Self {
            transport: Some(transport),
            remote_static_key,
            replay_guard: MessageReplayGuard::default(),
            delivery_ledger: DeliveryReceiptLedger::default(),
        }
    }

    pub fn remote_static_key(&self) -> &[u8; 32] {
        &self.remote_static_key
    }

    /// Whether this session still owns live Noise transport cipher states.
    pub fn is_active(&self) -> bool {
        self.transport.is_some()
    }

    /// Drop both directional Noise transport cipher states immediately.
    pub fn close(&mut self) {
        self.transport = None;
        self.replay_guard.clear();
        self.delivery_ledger.clear();
    }

    /// Validate an authenticated envelope, bind sender to this Noise peer and
    /// reject duplicate message IDs within the current session.
    pub fn validate_message(&mut self, input: &[u8]) -> Result<ValidatedMessage, CoreError> {
        if self.transport.is_none() {
            return Err(CoreError::SessionClosed);
        }
        let message = ValidatedMessage::parse_for_peer(input, &self.remote_static_key)?;
        self.replay_guard.accept(&message)?;
        if message.kind == MessageKind::Receipt {
            if let Some(received_id) = message.payload.get("receivedMessageId").and_then(serde_json::Value::as_str) {
                self.delivery_ledger.mark_delivered(received_id);
            }
        }
        Ok(message)
    }

    /// Track a text message only after its encrypted frame has been written successfully.
    pub fn record_outgoing_text(&mut self, message_id: &str) -> Result<(), CoreError> {
        if self.transport.is_none() { return Err(CoreError::SessionClosed); }
        if !self.delivery_ledger.track(message_id) { return Err(CoreError::InvalidMessage); }
        Ok(())
    }

    /// Number of outgoing text messages still awaiting an authenticated receipt.
    pub fn pending_delivery_count(&self) -> usize { self.delivery_ledger.pending_count() }

    /// Encrypt one application message using Noise's send cipher state.
    pub fn encrypt(&mut self, plaintext: &[u8]) -> Result<Vec<u8>, CoreError> {
        if plaintext.is_empty() || plaintext.len() > MAX_MESSAGE_SIZE - 16 {
            return Err(CoreError::MessageTooLarge);
        }

        let transport = self.transport.as_mut().ok_or(CoreError::SessionClosed)?;
        let mut output = Zeroizing::new(vec![0u8; plaintext.len() + 16]);
        let length = transport.write_message(plaintext, &mut output[..])?;
        Ok(output[..length].to_vec())
    }

    /// Authenticate and decrypt one Noise transport message.
    ///
    /// An authentication, nonce/state, or malformed ciphertext error is
    /// terminal: the Noise cipher states are dropped and cannot be reused.
    pub fn decrypt(&mut self, ciphertext: &[u8]) -> Result<Vec<u8>, CoreError> {
        if self.transport.is_none() {
            return Err(CoreError::SessionClosed);
        }
        if ciphertext.len() < 16 || ciphertext.len() > MAX_MESSAGE_SIZE {
            self.close();
            return Err(CoreError::InvalidFrame);
        }

        let mut output = Zeroizing::new(vec![0u8; ciphertext.len()]);
        let result = self
            .transport
            .as_mut()
            .ok_or(CoreError::SessionClosed)?
            .read_message(ciphertext, &mut output[..]);

        match result {
            Ok(length) => Ok(output[..length].to_vec()),
            Err(error) => {
                self.close();
                Err(CoreError::Noise(error))
            }
        }
    }

    /// Encrypt an application message and wrap its ciphertext in the bounded
    /// two-byte big-endian stream frame used by Ecosys transports.
    pub fn encrypt_frame(&mut self, plaintext: &[u8]) -> Result<Vec<u8>, CoreError> {
        let ciphertext = self.encrypt(plaintext)?;
        frame::encode(&ciphertext)
    }

    /// Decode exactly one encrypted frame and authenticate it. A malformed
    /// inbound frame closes the session; plaintext is never returned before
    /// Noise authentication succeeds.
    pub fn decrypt_frame(&mut self, encoded: &[u8]) -> Result<Vec<u8>, CoreError> {
        if self.transport.is_none() {
            return Err(CoreError::SessionClosed);
        }

        let ciphertext = match frame::decode(encoded) {
            Ok(ciphertext) => ciphertext,
            Err(error) => {
                self.close();
                return Err(error);
            }
        };

        self.decrypt(ciphertext)
    }
}
