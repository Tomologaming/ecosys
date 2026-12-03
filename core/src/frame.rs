//! Bounded stream framing. The transport shell moves bytes; it never parses
//! application payloads before the Noise session authenticates them.

use crate::{CoreError, MAX_MESSAGE_SIZE};

/// Maximum number of complete frames returned by one decoder feed. This keeps
/// a single transport callback from creating an unbounded batch of messages.
pub const MAX_FRAMES_PER_FEED: usize = 64;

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

/// Incremental decoder for stream transports. It accepts fragmented frames and
/// multiple coalesced frames while retaining at most one bounded frame between
/// calls. The returned payloads are still opaque ciphertext; callers must pass
/// each one to SecureSession::decrypt before application parsing.
#[derive(Default)]
pub struct FrameDecoder {
    pending: Vec<u8>,
}

impl FrameDecoder {
    pub fn new() -> Self {
        Self::default()
    }

    /// Feed arbitrary stream bytes and return all complete opaque frames.
    /// More than MAX_FRAMES_PER_FEED frames in one call is rejected.
    pub fn push(&mut self, input: &[u8]) -> Result<Vec<Vec<u8>>, CoreError> {
        let mut frames = Vec::new();
        let mut cursor = 0;

        while cursor < input.len() {
            let target_len = if self.pending.len() < 2 {
                2
            } else {
                let declared =
                    u16::from_be_bytes([self.pending[0], self.pending[1]]) as usize;
                if declared == 0 || declared > MAX_MESSAGE_SIZE {
                    self.reset();
                    return Err(CoreError::InvalidFrame);
                }
                declared + 2
            };

            let needed = target_len.saturating_sub(self.pending.len());
            let take = needed.min(input.len() - cursor);
            self.pending.extend_from_slice(&input[cursor..cursor + take]);
            cursor += take;

            if self.pending.len() >= 2 {
                let declared =
                    u16::from_be_bytes([self.pending[0], self.pending[1]]) as usize;
                if declared == 0 || declared > MAX_MESSAGE_SIZE {
                    self.reset();
                    return Err(CoreError::InvalidFrame);
                }

                let expected_len = declared + 2;
                if self.pending.len() == expected_len {
                    if frames.len() >= MAX_FRAMES_PER_FEED {
                        self.reset();
                        return Err(CoreError::InvalidFrame);
                    }
                    frames.push(self.pending[2..].to_vec());
                    self.pending.clear();
                }
            }
        }

        Ok(frames)
    }

    /// Number of bytes currently buffered for an incomplete frame.
    pub fn buffered_len(&self) -> usize {
        self.pending.len()
    }

    /// Discard any partial frame, for example when the underlying transport
    /// disconnects or a session is closed.
    pub fn reset(&mut self) {
        self.pending.clear();
    }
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

    #[test]
    fn decoder_reassembles_fragmented_prefix_and_payload() {
        let encoded = encode(b"ciphertext").unwrap();
        let mut decoder = FrameDecoder::new();

        assert!(decoder.push(&encoded[..1]).unwrap().is_empty());
        assert_eq!(decoder.buffered_len(), 1);
        assert!(decoder.push(&encoded[1..4]).unwrap().is_empty());
        assert_eq!(decoder.buffered_len(), 4);
        assert_eq!(decoder.push(&encoded[4..]).unwrap(), vec![b"ciphertext".to_vec()]);
        assert_eq!(decoder.buffered_len(), 0);
    }

    #[test]
    fn decoder_handles_multiple_coalesced_frames() {
        let mut input = encode(b"first").unwrap();
        input.extend_from_slice(&encode(b"second").unwrap());
        let mut decoder = FrameDecoder::new();

        assert_eq!(
            decoder.push(&input).unwrap(),
            vec![b"first".to_vec(), b"second".to_vec()]
        );
        assert_eq!(decoder.buffered_len(), 0);
    }

    #[test]
    fn decoder_rejects_zero_length_and_resets() {
        let mut decoder = FrameDecoder::new();
        assert!(decoder.push(&[0, 0]).is_err());
        assert_eq!(decoder.buffered_len(), 0);
    }

    #[test]
    fn decoder_rejects_unbounded_frame_batches() {
        let mut input = Vec::new();
        for _ in 0..=MAX_FRAMES_PER_FEED {
            input.extend_from_slice(&encode(b"x").unwrap());
        }
        let mut decoder = FrameDecoder::new();
        assert!(decoder.push(&input).is_err());
        assert_eq!(decoder.buffered_len(), 0);
    }
}
