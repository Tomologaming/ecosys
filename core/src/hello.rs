//! Device metadata carried only inside encrypted Noise handshake payloads.
//! Device names must never be copied into Bluetooth advertisements.

use crate::CoreError;

pub const MAX_DEVICE_NAME_BYTES: usize = 32;

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct HelloPayload {
    pub version: u8,
    pub capabilities: u16,
    pub platform: u8,
    pub max_chunk: u16,
    pub device_name: String,
}

impl HelloPayload {
    pub fn encode(&self) -> Result<Vec<u8>, CoreError> {
        let name = self.device_name.as_bytes();
        if self.version != 1 || name.is_empty() || name.len() > MAX_DEVICE_NAME_BYTES {
            return Err(CoreError::InvalidState);
        }

        let mut output = Vec::with_capacity(6 + name.len());
        output.push(self.version);
        output.extend_from_slice(&self.capabilities.to_be_bytes());
        output.push(self.platform);
        output.extend_from_slice(&self.max_chunk.to_be_bytes());
        output.extend_from_slice(name);
        Ok(output)
    }

    pub fn decode(input: &[u8]) -> Result<Self, CoreError> {
        if input.len() < 7 || input.len() > 6 + MAX_DEVICE_NAME_BYTES {
            return Err(CoreError::InvalidFrame);
        }

        let version = input[0];
        let capabilities = u16::from_be_bytes([input[1], input[2]]);
        let platform = input[3];
        let max_chunk = u16::from_be_bytes([input[4], input[5]]);
        let device_name = std::str::from_utf8(&input[6..])
            .map_err(|_| CoreError::InvalidFrame)?
            .to_owned();

        if version != 1 || device_name.is_empty() {
            return Err(CoreError::InvalidFrame);
        }

        Ok(Self {
            version,
            capabilities,
            platform,
            max_chunk,
            device_name,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trips_hello_payload() {
        let hello = HelloPayload {
            version: 1,
            capabilities: 0x0003,
            platform: 2,
            max_chunk: 8192,
            device_name: "Momos Laptop".to_owned(),
        };
        assert_eq!(HelloPayload::decode(&hello.encode().unwrap()).unwrap(), hello);
    }

    #[test]
    fn rejects_invalid_version_and_oversized_names() {
        let invalid_version = HelloPayload {
            version: 2,
            capabilities: 0,
            platform: 1,
            max_chunk: 8192,
            device_name: "Device".to_owned(),
        };
        assert!(invalid_version.encode().is_err());

        let oversized = HelloPayload {
            version: 1,
            capabilities: 0,
            platform: 1,
            max_chunk: 8192,
            device_name: "x".repeat(33),
        };
        assert!(oversized.encode().is_err());
    }

    #[test]
    fn rejects_invalid_utf8() {
        let mut input = vec![1, 0, 0, 1, 0x20, 0];
        input.extend_from_slice(&[0xFF]);
        assert!(HelloPayload::decode(&input).is_err());
    }
}
