//! Bounded BLE fragmentation for already-encrypted Noise frames.
//!
//! This module only splits and reassembles opaque frame bytes. It does not
//! authenticate, decrypt, or parse application messages. Callers must feed a
//! completed frame to the existing SecureSession receive path.

use crate::{CoreError, MAX_MESSAGE_SIZE};

const MAGIC: [u8; 4] = *b"ECF1";
const HEADER_LEN: usize = 16;
pub const MAX_BLE_FRAGMENTS: usize = 4096;
const MAX_FRAME_LEN: usize = MAX_MESSAGE_SIZE + 2;

/// Split one complete length-prefixed Noise frame into bounded BLE packets.
///
/// max_packet_size is the negotiated ATT value length, including this
/// module's 16-byte header. Every emitted packet is no larger than that value.
pub fn fragment_frame(
    frame: &[u8],
    transfer_id: u32,
    max_packet_size: usize,
) -> Result<Vec<Vec<u8>>, CoreError> {
    crate::frame::decode(frame)?;
    if frame.len() > MAX_FRAME_LEN {
        return Err(CoreError::MessageTooLarge);
    }
    let payload_limit = max_packet_size
        .checked_sub(HEADER_LEN)
        .filter(|limit| *limit > 0)
        .ok_or(CoreError::InvalidFrame)?;
    let count = frame.len().div_ceil(payload_limit);
    if count == 0 || count > MAX_BLE_FRAGMENTS || count > u16::MAX as usize {
        return Err(CoreError::MessageTooLarge);
    }

    let total_len = u32::try_from(frame.len()).map_err(|_| CoreError::MessageTooLarge)?;
    let mut packets = Vec::with_capacity(count);
    for (index, chunk) in frame.chunks(payload_limit).enumerate() {
        let mut packet = Vec::with_capacity(HEADER_LEN + chunk.len());
        packet.extend_from_slice(&MAGIC);
        packet.extend_from_slice(&transfer_id.to_be_bytes());
        packet.extend_from_slice(&(index as u16).to_be_bytes());
        packet.extend_from_slice(&(count as u16).to_be_bytes());
        packet.extend_from_slice(&total_len.to_be_bytes());
        packet.extend_from_slice(chunk);
        packets.push(packet);
    }
    Ok(packets)
}

struct PendingTransfer {
    transfer_id: u32,
    total_len: usize,
    fragment_count: usize,
    fragments: Vec<Option<Vec<u8>>>,
    received_bytes: usize,
    received_count: usize,
}

/// Reassembles one bounded transfer. Out-of-order packets are supported;
/// identical duplicates are ignored and conflicting duplicates abort it.
/// The owner must call reset on disconnect/session close and enforce a
/// transport-level timeout for incomplete transfers.
#[derive(Default)]
pub struct BleReassembler {
    pending: Option<PendingTransfer>,
}

impl BleReassembler {
    pub fn new() -> Self {
        Self::default()
    }

    /// Add one packet. Returns the complete opaque frame once all fragments
    /// arrive, otherwise None. Any malformed or conflicting packet clears
    /// the in-progress transfer.
    pub fn push(&mut self, packet: &[u8]) -> Result<Option<Vec<u8>>, CoreError> {
        if packet.len() <= HEADER_LEN || packet[..4] != MAGIC {
            self.reset();
            return Err(CoreError::InvalidFrame);
        }

        let transfer_id = u32::from_be_bytes(packet[4..8].try_into().unwrap());
        let index = u16::from_be_bytes(packet[8..10].try_into().unwrap()) as usize;
        let count = u16::from_be_bytes(packet[10..12].try_into().unwrap()) as usize;
        let total_len = u32::from_be_bytes(packet[12..16].try_into().unwrap()) as usize;
        let fragment = &packet[HEADER_LEN..];

        if count == 0
            || count > MAX_BLE_FRAGMENTS
            || index >= count
            || total_len < 3
            || total_len > MAX_FRAME_LEN
            || count > total_len
            || fragment.len() > total_len
        {
            self.reset();
            return Err(CoreError::InvalidFrame);
        }

        if self.pending.is_none() {
            self.pending = Some(PendingTransfer {
                transfer_id,
                total_len,
                fragment_count: count,
                fragments: vec![None; count],
                received_bytes: 0,
                received_count: 0,
            });
        }

        let pending = self.pending.as_mut().expect("pending transfer initialized");
        if pending.transfer_id != transfer_id
            || pending.total_len != total_len
            || pending.fragment_count != count
        {
            self.reset();
            return Err(CoreError::InvalidFrame);
        }

        if let Some(existing) = &pending.fragments[index] {
            if existing == fragment {
                return Ok(None);
            }
            self.reset();
            return Err(CoreError::InvalidFrame);
        }

        let new_total = pending
            .received_bytes
            .checked_add(fragment.len())
            .ok_or(CoreError::InvalidFrame)?;
        if new_total > pending.total_len {
            self.reset();
            return Err(CoreError::InvalidFrame);
        }
        pending.fragments[index] = Some(fragment.to_vec());
        pending.received_bytes = new_total;
        pending.received_count += 1;

        if pending.received_count != pending.fragment_count {
            return Ok(None);
        }
        if pending.received_bytes != pending.total_len {
            self.reset();
            return Err(CoreError::InvalidFrame);
        }

        let pending = self.pending.take().expect("completed transfer exists");
        let mut frame = Vec::with_capacity(pending.total_len);
        for fragment in pending.fragments {
            frame.extend_from_slice(&fragment.ok_or(CoreError::InvalidFrame)?);
        }
        if frame.len() != pending.total_len || crate::frame::decode(&frame).is_err() {
            return Err(CoreError::InvalidFrame);
        }
        Ok(Some(frame))
    }

    /// Discard a partial transfer, for example after disconnect or timeout.
    pub fn reset(&mut self) {
        self.pending = None;
    }

    pub fn buffered_bytes(&self) -> usize {
        self.pending
            .as_ref()
            .map_or(0, |pending| pending.received_bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fragments_and_reassembles_in_order() {
        let frame = crate::frame::encode(&vec![7; 128]).unwrap();
        let packets = fragment_frame(&frame, 42, 40).unwrap();
        let mut reassembler = BleReassembler::new();
        let mut result = None;
        for packet in &packets {
            result = reassembler.push(packet).unwrap().or(result);
        }
        assert_eq!(result.unwrap(), frame);
    }

    #[test]
    fn reassembles_out_of_order_and_ignores_identical_duplicates() {
        let frame = crate::frame::encode(&vec![9; 100]).unwrap();
        let packets = fragment_frame(&frame, 7, 32).unwrap();
        let mut reassembler = BleReassembler::new();
        assert!(reassembler.push(&packets[1]).unwrap().is_none());
        assert!(reassembler.push(&packets[1]).unwrap().is_none());
        let mut result = None;
        for (index, packet) in packets.iter().enumerate() {
            if index != 1 {
                result = reassembler.push(packet).unwrap().or(result);
            }
        }
        assert_eq!(result.unwrap(), frame);
    }

    #[test]
    fn rejects_conflicting_duplicate_and_resets() {
        let frame = crate::frame::encode(b"hello world").unwrap();
        let packets = fragment_frame(&frame, 8, 24).unwrap();
        let mut reassembler = BleReassembler::new();
        reassembler.push(&packets[0]).unwrap();
        let mut conflict = packets[0].clone();
        *conflict.last_mut().unwrap() ^= 1;
        assert!(reassembler.push(&conflict).is_err());
        assert_eq!(reassembler.buffered_bytes(), 0);
    }

    #[test]
    fn rejects_invalid_limits_and_session_mixing() {
        let frame = crate::frame::encode(b"payload").unwrap();
        assert!(fragment_frame(&frame, 1, HEADER_LEN).is_err());
        let packets = fragment_frame(&frame, 1, 24).unwrap();
        let mut reassembler = BleReassembler::new();
        reassembler.push(&packets[0]).unwrap();
        let other = fragment_frame(&frame, 2, 24).unwrap();
        assert!(reassembler.push(&other[0]).is_err());
        assert_eq!(reassembler.buffered_bytes(), 0);
    }
}
