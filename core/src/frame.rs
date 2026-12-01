//! Bounded stream framing. The transport shell moves bytes; it never parses
//! application payloads before the Noise session authenticates them.

use crate::{CoreError, MAX_MESSAGE_SIZE};

/// Prefix a message with its two-byte big-endian length.
pub fn encode(message: &[u8]) -> Result<Vec<u8>, CoreError> {
    if message.is_empty() || message.len() > MAX_MESSAGE_SIZE {
        return Err(CoreError::MessageTooLarge);
    }

    let length = u16::try_from(message.len()).map_err(|_| CoreError::MessageTooLarge)?;
    let mut frame = Vec::with_capacity(2 + message.len());
    frame.extend_from_slice(&length.to_be_bytes());
    frame.extend_from_slice(message);
    Ok(frame)
}

/// Decode exactly one length-prefixed message. Trailing bytes are rejected so
/// callers cannot accidentally desynchronize a stream parser.
pub fn decode(frame: &[u8]) -> Result<&[u8], CoreError> {
    if frame.len() < 3 {
        return Err(CoreError::InvalidFrame);
    }

    let length = u16::from_be_bytes([frame[0], frame[1]]) as usize;
    if length == 0 || length > MAX_MESSAGE_SIZE || frame.len() != length + 2 {
        return Err(CoreError::InvalidFrame);
    }

    Ok(&frame[2..])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trips_message() {
        let input = b"encrypted bytes";
        let encoded = encode(input).unwrap();
        assert_eq!(decode(&encoded).unwrap(), input);
    }

    #[test]
    fn rejects_truncated_and_trailing_data() {
        assert!(decode(&[0, 3, 1]).is_err());
        assert!(decode(&[0, 1, 1, 2]).is_err());
        assert!(decode(&[0, 0]).is_err());
    }

    #[test]
    fn rejects_empty_messages() {
        assert!(encode(&[]).is_err());
    }
}
