//! Bounded, transport-independent receiver state for secure file transfers.
//!
//! The platform must create a quarantine file only after explicit user consent,
//! write only chunks accepted by this state machine, and delete that file on any
//! error or failed final digest. This module never opens or publishes files.

use sha2::{Digest, Sha256};

use crate::CoreError;

/// Maximum file size accepted by protocol v1 (100 MiB).
pub const MAX_FILE_BYTES: u64 = 100 * 1024 * 1024;
/// Maximum plaintext data carried by one authenticated Noise application frame.
pub const MAX_FILE_CHUNK_BYTES: usize = 32 * 1024;
pub const MAX_FILE_NAME_BYTES: usize = 255;
/// 100 MiB divided into 32 KiB chunks, rounded up.
pub const MAX_FILE_CHUNKS: u32 = 3200;

/// Outcome of validating a chunk. A retransmission of the immediately
/// previous chunk with identical content is safe to acknowledge again, but
/// the platform must not append it to quarantine a second time.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ChunkDisposition {
    Accepted,
    Duplicate,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FileOffer {
    pub transfer_id: String,
    pub file_name: String,
    pub size: u64,
    pub chunks: u32,
    /// Expected SHA-256 digest, represented as 64 lowercase hexadecimal characters.
    pub sha256: String,
}

impl FileOffer {
    pub fn validate(&self) -> Result<(), CoreError> {
        if !valid_identifier(&self.transfer_id)
            || !valid_file_name(&self.file_name)
            || self.size > MAX_FILE_BYTES
            || self.sha256.len() != 64
            || !self.sha256.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
        {
            return Err(CoreError::InvalidMessage);
        }
        let expected_chunks = self.size
            .checked_add(MAX_FILE_CHUNK_BYTES as u64 - 1)
            .ok_or(CoreError::InvalidMessage)?
            / MAX_FILE_CHUNK_BYTES as u64;
        if expected_chunks != self.chunks as u64 || self.chunks > MAX_FILE_CHUNKS {
            return Err(CoreError::InvalidMessage);
        }
        Ok(())
    }
}

/// Receiver lifecycle: offered -> accepted -> verified. Declining or any
/// transport/storage error must discard the platform's quarantine file.
pub struct FileTransferReceiver {
    offer: FileOffer,
    accepted: bool,
    finished: bool,
    next_chunk: u32,
    received_bytes: u64,
    hasher: Sha256,
    last_chunk_digest: Option<[u8; 32]>,
    last_chunk_len: usize,
}

impl FileTransferReceiver {
    /// Validate an offer but do not accept data. The UI must ask the user first.
    pub fn new(offer: FileOffer) -> Result<Self, CoreError> {
        offer.validate()?;
        Ok(Self {
            offer,
            accepted: false,
            finished: false,
            next_chunk: 0,
            received_bytes: 0,
            hasher: Sha256::new(),
            last_chunk_digest: None,
            last_chunk_len: 0,
        })
    }

    pub fn offer(&self) -> &FileOffer { &self.offer }

    /// Call only after the user explicitly accepts the incoming file.
    pub fn accept(&mut self) -> Result<(), CoreError> {
        if self.accepted || self.finished {
            return Err(CoreError::InvalidState);
        }
        self.accepted = true;
        Ok(())
    }

    /// Validate exactly the next chunk before the platform writes it to its
    /// private quarantine file. Chunks are never buffered in this core.
    ///
    /// Retransmitting the immediately previous chunk with identical bytes is
    /// acknowledged as `Duplicate` so a lost application ack can be recovered
    /// without writing duplicate bytes. Any older, conflicting, oversized or
    /// out-of-order chunk is terminal and fails closed.
    pub fn accept_chunk(
        &mut self,
        index: u32,
        data: &[u8],
    ) -> Result<ChunkDisposition, CoreError> {
        if !self.accepted || self.finished {
            return Err(CoreError::InvalidState);
        }
        if self.next_chunk > 0 && index == self.next_chunk - 1 {
            let digest: [u8; 32] = Sha256::digest(data).into();
            if self.last_chunk_digest == Some(digest) && self.last_chunk_len == data.len() {
                return Ok(ChunkDisposition::Duplicate);
            }
            self.finished = true;
            return Err(CoreError::InvalidMessage);
        }
        if index != self.next_chunk || index >= self.offer.chunks
            || data.is_empty() || data.len() > MAX_FILE_CHUNK_BYTES
        {
            self.finished = true;
            return Err(CoreError::InvalidMessage);
        }
        let remaining = match self.offer.size.checked_sub(self.received_bytes) {
            Some(value) => value,
            None => {
                self.finished = true;
                return Err(CoreError::InvalidMessage);
            }
        };
        let expected_len = remaining.min(MAX_FILE_CHUNK_BYTES as u64) as usize;
        if data.len() != expected_len {
            self.finished = true;
            return Err(CoreError::InvalidMessage);
        }
        self.hasher.update(data);
        self.last_chunk_digest = Some(Sha256::digest(data).into());
        self.last_chunk_len = data.len();
        self.received_bytes = self.received_bytes.checked_add(data.len() as u64)
            .ok_or(CoreError::InvalidMessage)?;
        self.next_chunk += 1;
        Ok(ChunkDisposition::Accepted)
    }

    /// Verify completion after all accepted chunks have been written to
    /// quarantine. A failed digest is terminal and the caller must delete it.
    pub fn finish(&mut self) -> Result<(), CoreError> {
        if !self.accepted || self.finished {
            return Err(CoreError::InvalidState);
        }
        if self.next_chunk != self.offer.chunks || self.received_bytes != self.offer.size {
            self.finished = true;
            return Err(CoreError::InvalidState);
        }
        let digest = self.hasher.clone().finalize();
        let actual = digest.iter().map(|b| format!("{b:02x}")).collect::<String>();
        if actual != self.offer.sha256 {
            self.finished = true;
            return Err(CoreError::InvalidMessage);
        }
        self.finished = true;
        Ok(())
    }
}

fn valid_identifier(value: &str) -> bool {
    !value.is_empty() && value.len() <= 128 && value.bytes().all(|b| {
        b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-' | b'.' | b':')
    })
}

fn valid_file_name(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= MAX_FILE_NAME_BYTES
        && value != "."
        && value != ".."
        && !value.starts_with('.')
        && !value.chars().any(|c| c.is_control() || matches!(c, '/' | '\\' | ':'))
        && !value.trim().is_empty()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn offer(data: &[u8]) -> FileOffer {
        let digest = Sha256::digest(data).iter().map(|b| format!("{b:02x}")).collect();
        FileOffer {
            transfer_id: "transfer-1".into(),
            file_name: "bericht.pdf".into(),
            size: data.len() as u64,
            chunks: ((data.len() + MAX_FILE_CHUNK_BYTES - 1) / MAX_FILE_CHUNK_BYTES) as u32,
            sha256: digest,
        }
    }

    #[test]
    fn requires_explicit_acceptance_and_verifies_content() {
        let data = b"encrypted file payload";
        let mut receiver = FileTransferReceiver::new(offer(data)).unwrap();
        assert!(receiver.accept_chunk(0, data).is_err());
        receiver.accept().unwrap();
        receiver.accept_chunk(0, data).unwrap();
        receiver.finish().unwrap();
        assert!(receiver.finish().is_err());
    }

    #[test]
    fn rejects_missing_duplicate_out_of_order_and_oversized_chunks() {
        let data = vec![7; MAX_FILE_CHUNK_BYTES + 1];

        let mut out_of_order = FileTransferReceiver::new(offer(&data)).unwrap();
        out_of_order.accept().unwrap();
        assert!(out_of_order.accept_chunk(1, &[7]).is_err());
        assert!(out_of_order.accept_chunk(0, &data[..MAX_FILE_CHUNK_BYTES]).is_err());

        let mut oversized = FileTransferReceiver::new(offer(&data)).unwrap();
        oversized.accept().unwrap();
        assert!(oversized.accept_chunk(0, &data).is_err());

        let mut valid = FileTransferReceiver::new(offer(&data)).unwrap();
        valid.accept().unwrap();
        valid.accept_chunk(0, &data[..MAX_FILE_CHUNK_BYTES]).unwrap();
        assert!(valid.accept_chunk(0, &data[..1]).is_err());
    }

    #[test]
    fn verifies_a_multi_chunk_file_in_order() {
        let data = vec![3; MAX_FILE_CHUNK_BYTES * 2 + 17];
        let mut receiver = FileTransferReceiver::new(offer(&data)).unwrap();
        receiver.accept().unwrap();
        receiver.accept_chunk(0, &data[..MAX_FILE_CHUNK_BYTES]).unwrap();
        receiver.accept_chunk(1, &data[MAX_FILE_CHUNK_BYTES..MAX_FILE_CHUNK_BYTES * 2]).unwrap();
        receiver.accept_chunk(2, &data[MAX_FILE_CHUNK_BYTES * 2..]).unwrap();
        receiver.finish().unwrap();
    }

    #[test]
    fn rejects_tampered_content_and_unsafe_names() {
        let mut receiver = FileTransferReceiver::new(offer(b"original")).unwrap();
        receiver.accept().unwrap();
        receiver.accept_chunk(0, b"tampered").unwrap();
        assert!(receiver.finish().is_err());

        let mut bad = offer(b"x");
        bad.file_name = "../private.txt".into();
        assert!(FileTransferReceiver::new(bad).is_err());
        let mut bad = offer(b"x");
        bad.file_name = ".hidden".into();
        assert!(FileTransferReceiver::new(bad).is_err());
    }

    #[test]
    fn rejects_inconsistent_size_chunk_count_and_digest() {
        let mut bad = offer(b"x");
        bad.chunks = 2;
        assert!(FileTransferReceiver::new(bad).is_err());
        let mut bad = offer(b"x");
        bad.sha256 = "A".repeat(64);
        assert!(FileTransferReceiver::new(bad).is_err());
        let mut bad = offer(b"x");
        bad.size = MAX_FILE_BYTES + 1;
        assert!(FileTransferReceiver::new(bad).is_err());
    }

    #[test]
    fn supports_empty_files_without_chunks() {
        let mut receiver = FileTransferReceiver::new(offer(b"")).unwrap();
        receiver.accept().unwrap();
        receiver.finish().unwrap();
    }

    #[test]
    fn accepts_exact_duplicate_of_last_chunk_idempotently_for_lost_ack_retry() {
        let data = vec![9u8; MAX_FILE_CHUNK_BYTES + 5];
        let mut receiver = FileTransferReceiver::new(offer(&data)).unwrap();
        receiver.accept().unwrap();
        assert_eq!(
            receiver.accept_chunk(0, &data[..MAX_FILE_CHUNK_BYTES]).unwrap(),
            ChunkDisposition::Accepted
        );
        assert_eq!(
            receiver.accept_chunk(0, &data[..MAX_FILE_CHUNK_BYTES]).unwrap(),
            ChunkDisposition::Duplicate
        );
        assert_eq!(
            receiver.accept_chunk(1, &data[MAX_FILE_CHUNK_BYTES..]).unwrap(),
            ChunkDisposition::Accepted
        );
        receiver.finish().unwrap();
    }

    #[test]
    fn rejects_conflicting_stale_and_older_duplicate_chunks_terminally() {
        let data = vec![4u8; MAX_FILE_CHUNK_BYTES * 2];
        let mut receiver = FileTransferReceiver::new(offer(&data)).unwrap();
        receiver.accept().unwrap();
        receiver.accept_chunk(0, &data[..MAX_FILE_CHUNK_BYTES]).unwrap();
        receiver.accept_chunk(1, &data[MAX_FILE_CHUNK_BYTES..MAX_FILE_CHUNK_BYTES * 2]).unwrap();
        // Conflicting content for the previous index must fail closed.
        let mut conflicting = vec![5u8; MAX_FILE_CHUNK_BYTES];
        conflicting[0] = 6;
        assert!(receiver.accept_chunk(1, &conflicting).is_err());
        // The receiver is terminal after the failure.
        assert!(receiver.accept_chunk(1, &data[MAX_FILE_CHUNK_BYTES..MAX_FILE_CHUNK_BYTES * 2]).is_err());

        let mut receiver = FileTransferReceiver::new(offer(&data)).unwrap();
        receiver.accept().unwrap();
        receiver.accept_chunk(0, &data[..MAX_FILE_CHUNK_BYTES]).unwrap();
        receiver.accept_chunk(1, &data[MAX_FILE_CHUNK_BYTES..MAX_FILE_CHUNK_BYTES * 2]).unwrap();
        // An ack-recovery duplicate of chunk 0 after chunk 1 is stale.
        assert!(receiver.accept_chunk(0, &data[..MAX_FILE_CHUNK_BYTES]).is_err());
    }

    #[test]
    fn rejects_duplicate_chunk_when_last_chunk_was_final_or_wrong_length() {
        let data = b"short";
        let mut receiver = FileTransferReceiver::new(offer(data)).unwrap();
        receiver.accept().unwrap();
        assert_eq!(receiver.accept_chunk(0, data).unwrap(), ChunkDisposition::Accepted);
        assert_eq!(receiver.accept_chunk(0, data).unwrap(), ChunkDisposition::Duplicate);
        receiver.finish().unwrap();

        let data = vec![1u8; MAX_FILE_CHUNK_BYTES + 3];
        let mut receiver = FileTransferReceiver::new(offer(&data)).unwrap();
        receiver.accept().unwrap();
        receiver.accept_chunk(0, &data[..MAX_FILE_CHUNK_BYTES]).unwrap();
        assert!(receiver.accept_chunk(0, &data[..MAX_FILE_CHUNK_BYTES - 1]).is_err());
    }
}
