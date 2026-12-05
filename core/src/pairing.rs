//! First-pairing short authentication string (SAS).
//!
//! This implements RFC 5869 HKDF using HMAC-BLAKE2s-256:
//! salt = 32 zero bytes, info = ecosys/sas/1, first four output bytes as a
//! big-endian u32 modulo 10^8. The BLAKE2s block size is 64 bytes.

use blake2::{Blake2s256, Digest};
use zeroize::{Zeroize, Zeroizing};

use crate::CoreError;

const SAS_INFO: &[u8] = b"ecosys/sas/1";
const SAS_MODULUS: u32 = 100_000_000;
const BLAKE2S_BLOCK_BYTES: usize = 64;
const BLAKE2S_OUTPUT_BYTES: usize = 32;

/// HMAC-BLAKE2s-256 (64-byte compression block, 32-byte digest).
///
/// The blake2 crate exposes BLAKE2s as a variable-output digest, which is not
/// accepted by the generic hmac/hkdf traits. This small RFC 2104 construction
/// uses only the audited BLAKE2s digest implementation and the fixed standard
/// block size. It is not a custom hash or key-derivation primitive.
fn hmac_blake2s(key: &[u8], data: &[u8]) -> [u8; BLAKE2S_OUTPUT_BYTES] {
    let mut key_block = [0u8; BLAKE2S_BLOCK_BYTES];
    if key.len() > BLAKE2S_BLOCK_BYTES {
        let digest = Zeroizing::new(<[u8; BLAKE2S_OUTPUT_BYTES]>::from(Blake2s256::digest(key)));
        key_block[..BLAKE2S_OUTPUT_BYTES].copy_from_slice(&digest[..]);
    } else {
        key_block[..key.len()].copy_from_slice(key);
    }

    let mut inner_pad = [0x36u8; BLAKE2S_BLOCK_BYTES];
    let mut outer_pad = [0x5cu8; BLAKE2S_BLOCK_BYTES];
    for index in 0..BLAKE2S_BLOCK_BYTES {
        inner_pad[index] ^= key_block[index];
        outer_pad[index] ^= key_block[index];
    }

    let mut inner = Blake2s256::new();
    inner.update(&inner_pad);
    inner.update(data);
    let inner_digest = Zeroizing::new(<[u8; BLAKE2S_OUTPUT_BYTES]>::from(inner.finalize()));

    let mut outer = Blake2s256::new();
    outer.update(&outer_pad);
    outer.update(&inner_digest[..]);
    let digest = outer.finalize();

    let mut output = [0u8; BLAKE2S_OUTPUT_BYTES];
    output.copy_from_slice(&digest);

    key_block.zeroize();
    inner_pad.zeroize();
    outer_pad.zeroize();
    output
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct PairingCode(u32);

impl PairingCode {
    pub fn from_handshake_hash(handshake_hash: &[u8]) -> Result<Self, CoreError> {
        if handshake_hash.len() != BLAKE2S_OUTPUT_BYTES {
            return Err(CoreError::InvalidState);
        }

        // RFC 5869 HKDF-Extract with an absent salt represented by HashLen zeros.
        let zero_salt = [0u8; BLAKE2S_OUTPUT_BYTES];
        let prk = Zeroizing::new(hmac_blake2s(&zero_salt, handshake_hash));

        // HKDF-Expand for a four-byte output: T(1) = HMAC(PRK, info || 0x01).
        let mut expand_input = Vec::with_capacity(SAS_INFO.len() + 1);
        expand_input.extend_from_slice(SAS_INFO);
        expand_input.push(1);
        let block = Zeroizing::new(hmac_blake2s(&prk[..], &expand_input));
        expand_input.zeroize();

        let value = u32::from_be_bytes(block[..4].try_into().map_err(|_| CoreError::InvalidState)?)
            % SAS_MODULUS;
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

    #[test]
    fn hkdf_blake2s_matches_reference_vector() {
        let input: Vec<u8> = (0u8..32).collect();
        let code = PairingCode::from_handshake_hash(&input).unwrap();
        assert_eq!(code.value(), 88_216_964);
        assert_eq!(code.display(), "8821 6964");
    }
}
