//! Bounded transport-only fragmentation for BLE GATT packet boundaries.
//!
//! BLE writes and notifications are limited to one ATT payload (typically well
//! below 512 bytes). A complete Noise frame, especially a `file.chunk` envelope,
//! is larger. This module splits one already-encrypted frame into small packets
//! and reassembles packets into exactly one frame on the peer. It never parses
//! application plaintext and adds no security property of its own: every
//! reassembled frame still has to pass Rust Noise frame authentication before
//! any platform code sees plaintext.
//!
//! Packet layout (first byte is the kind):
//! - `0x01`: the complete frame follows in this packet.
//! - `0x02`: first fragment; next two bytes are the big-endian total frame
//!   length, followed by the first fragment bytes. The final fragment must be
//!   marked with `0x04`.
//! - `0x03`: middle fragment; fragment bytes follow.
//! - `0x04`: final fragment; fragment bytes follow and complete the frame.
//!
//! Fragment packets must be delivered in order without gaps. The payload is
//! opaque ciphertext; malformed length state is rejected and cleared.

use zeroize::Zeroize;

use crate::CoreError;

/// Maximum complete frame size that fits the two-byte big-endian total length.
pub const MAX_BLE_FRAME_BYTES: usize = u16::MAX as usize;
/// Smallest ATT payload used by BLE (default ATT_MTU 23 minus 3 bytes).
pub const MIN_BLE_PACKET_BYTES: usize = 4;
/// Upper bound for a platform-supplied ATT payload size.
pub const MAX_BLE_PACKET_BYTES: usize = 4096;

const KIND_SINGLE: u8 = 0x01;
const KIND_FIRST: u8 = 0x02;
const KIND_CONTINUE: u8 = 0x03;
const KIND_LAST: u8 = 0x04;

/// Splits one encrypted frame into ordered BLE packets.
pub struct BleFrameWriter {
    frame: Vec<u8>,
    offset: usize,
    first: bool,
    done: bool,
}

impl BleFrameWriter {
    /// Wrap one complete encrypted frame (at least the two-byte stream prefix
    /// plus minimal ciphertext, at most [`MAX_BLE_FRAME_BYTES`]).
    pub fn new(frame: &[u8]) -> Result<Self, CoreError> {
        if frame.len() < 3 || frame.len() > MAX_BLE_FRAME_BYTES {
            return Err(CoreError::InvalidFrame);
        }
        Ok(Self {
            frame: frame.to_vec(),
            offset: 0,
            first: true,
            done: false,
        })
    }

    /// Return the next packet, or `None` when the complete frame was produced.
    /// `max_packet` is the complete ATT payload size in bytes including the
    /// one-byte fragment kind (and the two-byte length on the first fragment).
    pub fn next_packet(&mut self, max_packet: usize) -> Result<Option<Vec<u8>>, CoreError> {
        if self.done {
            return Ok(None);
        }
        if !(MIN_BLE_PACKET_BYTES..=MAX_BLE_PACKET_BYTES).contains(&max_packet) {
            return Err(CoreError::InvalidFrame);
        }

        let remaining = self.frame.len() - self.offset;
        if self.first && remaining + 1 <= max_packet {
            let mut packet = Vec::with_capacity(remaining + 1);
            packet.push(KIND_SINGLE);
            packet.extend_from_slice(&self.frame[self.offset..]);
            self.offset = self.frame.len();
            self.first = false;
            self.done = true;
            return Ok(Some(packet));
        }

        let header = if self.first { 3 } else { 1 };
        let take = remaining.min(max_packet - header);
        if take == 0 {
            return Err(CoreError::InvalidFrame);
        }
        let is_last = take == remaining;
        let mut packet = Vec::with_capacity(header + take);
        if self.first {
            packet.push(KIND_FIRST);
            packet.extend_from_slice(&(self.frame.len() as u16).to_be_bytes());
        } else if is_last {
            packet.push(KIND_LAST);
        } else {
            packet.push(KIND_CONTINUE);
        }
        packet.extend_from_slice(&self.frame[self.offset..self.offset + take]);
        self.offset += take;
        self.first = false;
        if is_last {
            self.done = true;
        }
        Ok(Some(packet))
    }

    /// Number of frame bytes already emitted into packets.
    pub fn bytes_emitted(&self) -> usize {
        self.offset
    }

    pub fn is_done(&self) -> bool {
        self.done
    }
}

impl Drop for BleFrameWriter {
    fn drop(&mut self) {
        self.frame.zeroize();
    }
}

/// Reassembles ordered BLE packets into one complete encrypted frame.
#[derive(Default)]
pub struct BleFrameReassembler {
    buffer: Vec<u8>,
    expected: Option<usize>,
}

impl BleFrameReassembler {
    pub fn new() -> Self {
        Self::default()
    }

    /// Feed one BLE packet. Returns `Some(frame)` only when the packet completed
    /// a frame. Any malformed, overlapping, truncated or out-of-order packet
    /// clears the partial state and returns an error.
    pub fn push(&mut self, packet: &[u8]) -> Result<Option<Vec<u8>>, CoreError> {
        let result = self.push_inner(packet);
        if result.is_err() {
            self.reset();
        }
        result
    }

    fn push_inner(&mut self, packet: &[u8]) -> Result<Option<Vec<u8>>, CoreError> {
        let (&kind, rest) = packet.split_first().ok_or(CoreError::InvalidFrame)?;
        match kind {
            KIND_SINGLE => {
                if self.expected.is_some() || rest.len() < 3 || rest.len() > MAX_BLE_FRAME_BYTES {
                    return Err(CoreError::InvalidFrame);
                }
                Ok(Some(rest.to_vec()))
            }
            KIND_FIRST => {
                if self.expected.is_some() || rest.len() < 3 {
                    return Err(CoreError::InvalidFrame);
                }
                let total = u16::from_be_bytes([rest[0], rest[1]]) as usize;
                if total < 3 || total > MAX_BLE_FRAME_BYTES {
                    return Err(CoreError::InvalidFrame);
                }
                let data = &rest[2..];
                // A first fragment that already contains the whole frame is
                // non-canonical and rejected; a final fragment must use KIND_LAST.
                if data.is_empty() || data.len() >= total {
                    return Err(CoreError::InvalidFrame);
                }
                self.buffer.clear();
                self.buffer.reserve(total);
                self.buffer.extend_from_slice(data);
                self.expected = Some(total);
                Ok(None)
            }
            KIND_CONTINUE | KIND_LAST => {
                let total = self.expected.ok_or(CoreError::InvalidFrame)?;
                if rest.is_empty() {
                    return Err(CoreError::InvalidFrame);
                }
                let new_len = self
                    .buffer
                    .len()
                    .checked_add(rest.len())
                    .ok_or(CoreError::InvalidFrame)?;
                if new_len > total {
                    return Err(CoreError::InvalidFrame);
                }
                if kind == KIND_CONTINUE && new_len >= total {
                    return Err(CoreError::InvalidFrame);
                }
                if kind == KIND_LAST && new_len != total {
                    return Err(CoreError::InvalidFrame);
                }
                self.buffer.extend_from_slice(rest);
                if kind == KIND_LAST {
                    self.expected = None;
                    let frame = std::mem::take(&mut self.buffer);
                    Ok(Some(frame))
                } else {
                    Ok(None)
                }
            }
            _ => Err(CoreError::InvalidFrame),
        }
    }

    /// Whether a first fragment is buffered and waiting for more packets.
    pub fn is_in_progress(&self) -> bool {
        self.expected.is_some()
    }

    /// Number of buffered fragment bytes for the incomplete frame.
    pub fn buffered_len(&self) -> usize {
        self.buffer.len()
    }

    /// Drop and wipe any partial frame, for example after a disconnect or error.
    pub fn reset(&mut self) {
        self.buffer.zeroize();
        self.buffer.clear();
        self.expected = None;
    }
}

impl Drop for BleFrameReassembler {
    fn drop(&mut self) {
        self.reset();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn round_trip(frame: &[u8], max_packet: usize) {
        let mut writer = BleFrameWriter::new(frame).unwrap();
        let mut packets = Vec::new();
        while let Some(packet) = writer.next_packet(max_packet).unwrap() {
            assert!(packet.len() <= max_packet, "packet exceeds ATT payload");
            assert!(!packet.is_empty());
            packets.push(packet);
        }
        assert!(writer.is_done());
        assert_eq!(writer.next_packet(max_packet).unwrap(), None);

        let mut reassembler = BleFrameReassembler::new();
        for (index, packet) in packets.iter().enumerate() {
            let result = reassembler.push(packet).unwrap();
            if index + 1 == packets.len() {
                let completed = result.expect("last packet must complete the frame");
                assert_eq!(completed, frame);
                assert!(!reassembler.is_in_progress());
                assert_eq!(reassembler.buffered_len(), 0);
            } else {
                assert!(result.is_none(), "frame completed too early");
            }
        }
    }

    #[test]
    fn round_trips_single_and_multi_packet_frames() {
        for max_packet in [4usize, 7, 20, 185, 512] {
            for len in [3usize, 4, 5, 17, 18, 19, 20, 21, 64, 500] {
                let frame: Vec<u8> = (0..len).map(|i| (i % 251) as u8).collect();
                round_trip(&frame, max_packet);
            }
        }
    }

    #[test]
    fn round_trips_maximum_file_chunk_frame() {
        // 32 KiB chunk -> 43,692 Base64 chars -> ~44 KiB envelope -> Noise frame.
        let frame = vec![0xA5u8; 61_458];
        round_trip(&frame, 20);
        round_trip(&frame, 185);
        round_trip(&frame, 512);
    }

    #[test]
    fn small_frame_uses_single_packet() {
        let frame = [1u8, 0, 3, 9, 8, 7];
        let mut writer = BleFrameWriter::new(&frame).unwrap();
        let packet = writer.next_packet(20).unwrap().unwrap();
        assert_eq!(packet[0], KIND_SINGLE);
        assert_eq!(&packet[1..], &frame);
        assert_eq!(writer.next_packet(20).unwrap(), None);
    }

    #[test]
    fn rejects_invalid_writer_arguments() {
        assert!(BleFrameWriter::new(&[1, 2]).is_err());
        assert!(BleFrameWriter::new(&vec![0u8; MAX_BLE_FRAME_BYTES + 1]).is_err());
        let mut writer = BleFrameWriter::new(&[1, 2, 3]).unwrap();
        assert!(writer.next_packet(3).is_err());
        assert!(writer.next_packet(MAX_BLE_PACKET_BYTES + 1).is_err());
    }

    #[test]
    fn rejects_malformed_fragment_sequences() {
        let mut r = BleFrameReassembler::new();
        assert!(r.push(&[]).is_err());
        assert!(r.push(&[0x7f, 1, 2, 3]).is_err());
        // Single frame with an assembly in progress.
        let mut r = BleFrameReassembler::new();
        assert_eq!(r.push(&[KIND_FIRST, 0, 5, 1, 2]).unwrap(), None);
        assert!(r.push(&[KIND_SINGLE, 1, 2, 3]).is_err());
        assert!(!r.is_in_progress());

        // First fragment must not be the complete frame and declares a real length.
        assert!(BleFrameReassembler::new().push(&[KIND_FIRST, 0, 3, 1, 2, 3]).is_err());
        assert!(BleFrameReassembler::new().push(&[KIND_FIRST, 0, 2, 1]).is_err());
        assert!(BleFrameReassembler::new().push(&[KIND_FIRST, 0, 5, 1, 2]).unwrap().is_none());

        // Continuation cannot complete the frame; last must reach exact total.
        let mut r = BleFrameReassembler::new();
        assert_eq!(r.push(&[KIND_FIRST, 0, 5, 1, 2]).unwrap(), None);
        assert!(r.push(&[KIND_CONTINUE, 3, 4, 5]).is_err());
        assert!(!r.is_in_progress());

        let mut r = BleFrameReassembler::new();
        assert_eq!(r.push(&[KIND_FIRST, 0, 5, 1, 2]).unwrap(), None);
        assert!(r.push(&[KIND_LAST, 3]).is_err());
        assert!(!r.is_in_progress());

        let mut r = BleFrameReassembler::new();
        assert_eq!(r.push(&[KIND_FIRST, 0, 5, 1, 2]).unwrap(), None);
        assert!(r.push(&[KIND_LAST, 3, 4]).is_err());
        assert!(!r.is_in_progress());

        let mut r = BleFrameReassembler::new();
        assert_eq!(r.push(&[KIND_FIRST, 0, 5, 1, 2]).unwrap(), None);
        assert!(r.push(&[KIND_LAST, 3, 4, 5, 6]).is_err());
        assert!(!r.is_in_progress());

        // Orphan continuation/last packets and empty fragments.
        assert!(BleFrameReassembler::new().push(&[KIND_LAST, 1]).is_err());
        assert!(BleFrameReassembler::new().push(&[KIND_CONTINUE, 1]).is_err());
        let mut r = BleFrameReassembler::new();
        assert_eq!(r.push(&[KIND_FIRST, 0, 5, 1, 2]).unwrap(), None);
        assert!(r.push(&[KIND_LAST]).is_err());
        assert!(!r.is_in_progress());

        // A fresh frame is accepted after an error cleared the state.
        assert_eq!(
            r.push(&[KIND_SINGLE, 0, 3, 1, 2, 3]).unwrap(),
            Some(vec![0, 3, 1, 2, 3])
        );
    }
}
