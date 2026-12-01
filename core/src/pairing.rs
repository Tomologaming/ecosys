//! First-pairing short authentication string (SAS).
//!
//! This follows VERSCHLÜSSLUNG.MD: HKDF-BLAKE2s over the Noise handshake hash,
//! info = ecosys/sas/1, first four bytes as big-endian u32 modulo 10^8.

use blake2::Blake2s256;
use hkdf::Hkdf;

use crate::CoreError;

const SAS_INFO: &[u8] = b"ecosys/sas/1";
const SAS_MODULUS: u32 = 100_000_000;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct PairingCode(u32);

impl PairingCode {
    pub fn from_handshake_hash(handshake_hash: &[u8]) -> Result<Self, CoreError> {
        if handshake_hash.len() != 32 {
            return Err(CoreError::InvalidState);
        }

        let hk = Hkdf::<Blake2s256>::new(None, handshake_hash);
        let mut output = [0u8; 4];
        hk.expand(SAS_INFO, &mut output)
            .map_err(|_| CoreError::InvalidState)?;

        let value = u32::from_be_bytes(output) % SAS_MODULUS;
        Ok(Self(value))
    }

    pub fn value(self) -> u32 {
        self.0
    }

    pub fn display(self) -> String {
        format!("{:04} {:04}", self.0 / 10_000, self.0 % 10_000)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn formats_exactly_eight_digits_in_two_groups() {
        let code = PairingCode(123);
        assert_eq!(code.display(), "0000 0123");
        assert_eq!(PairingCode(12_345_678).display(), "1234 5678");
    }

    #[test]
    fn rejects_wrong_hash_length() {
        assert!(PairingCode::from_handshake_hash(&[0; 31]).is_err());
    }
}
