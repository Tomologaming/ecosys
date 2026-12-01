//! Trust persistence is supplied by each platform using its protected store.
//! Implementations must never persist private keys through this interface.

use crate::CoreError;

/// Stores only a remote Noise static public key (32 bytes).
pub trait TrustStore {
    fn contains(&self, remote_static_key: &[u8; 32]) -> Result<bool, CoreError>;
    fn remember(&mut self, remote_static_key: [u8; 32]) -> Result<(), CoreError>;
}

/// Test/demo implementation only. Production apps must use Keychain,
/// Android Keystore, Windows CNG/DPAPI, or an equivalent protected store.
#[derive(Default)]
pub struct InMemoryTrustStore {
    keys: Vec<[u8; 32]>,
}

impl TrustStore for InMemoryTrustStore {
    fn contains(&self, remote_static_key: &[u8; 32]) -> Result<bool, CoreError> {
        Ok(self.keys.iter().any(|key| constant_time_eq(key, remote_static_key)))
    }

    fn remember(&mut self, remote_static_key: [u8; 32]) -> Result<(), CoreError> {
        if !self.contains(&remote_static_key)? {
            self.keys.push(remote_static_key);
        }
        Ok(())
    }
}

fn constant_time_eq(left: &[u8; 32], right: &[u8; 32]) -> bool {
    left.iter()
        .zip(right.iter())
        .fold(0u8, |difference, (a, b)| difference | (a ^ b))
        == 0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stores_and_checks_remote_public_keys() {
        let mut store = InMemoryTrustStore::default();
        let key = [7u8; 32];
        assert!(!store.contains(&key).unwrap());
        store.remember(key).unwrap();
        assert!(store.contains(&key).unwrap());
    }
}
