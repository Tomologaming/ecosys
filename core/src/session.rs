//! Authenticated encrypted transport sessions.
//!
//! A SecureSession can only be constructed by authorizing a completed Noise
//! handshake. No plaintext fallback is exposed by this API.

use snow::TransportState;

use crate::{CoreError, MAX_MESSAGE_SIZE};

pub struct SecureSession {
    transport: TransportState,
    remote_static_key: [u8; 32],
}

impl SecureSession {
    pub(crate) fn new(
        transport: TransportState,
        remote_static_key: [u8; 32],
    ) -> Self {
        Self {
            transport,
            remote_static_key,
        }
    }

    pub fn remote_static_key(&self) -> &[u8; 32] {
        &self.remote_static_key
    }

    /// Encrypt one application message using Noise's send cipher state.
    pub fn encrypt(&mut self, plaintext: &[u8]) -> Result<Vec<u8>, CoreError> {
        if plaintext.is_empty() || plaintext.len() > MAX_MESSAGE_SIZE - 16 {
            return Err(CoreError::MessageTooLarge);
        }

        let mut output = vec![0u8; plaintext.len() + 16];
        let length = self.transport.write_message(plaintext, &mut output)?;
        output.truncate(length);
        Ok(output)
    }

    /// Authenticate and decrypt one application message using Noise's receive
    /// cipher state. Authentication failures are fatal to the caller's session.
    pub fn decrypt(&mut self, ciphertext: &[u8]) -> Result<Vec<u8>, CoreError> {
        if ciphertext.len() < 16 || ciphertext.len() > MAX_MESSAGE_SIZE {
            return Err(CoreError::InvalidFrame);
        }

        let mut output = vec![0u8; ciphertext.len()];
        let length = self.transport.read_message(ciphertext, &mut output)?;
        output.truncate(length);
        Ok(output)
    }
}
