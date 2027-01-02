//! Bounded, transport-independent receiver state for secure file transfers.
//!
//! The platform must create a quarantine file only after explicit user consent,
//! write only chunks accepted by this state machine, and delete that file on any
//! error or failed final digest. This module never opens or publishes files.

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::CoreError;

/// Maximum file size accepted by protocol v1 (100 MiB).
pub const MAX_FILE_BYTES: u64 = 100 * 1024 * 1024;
/// Maximum plaintext data carried by one authenticated Noise application frame.
pub const MAX_FILE_CHUNK_BYTES: usize = 32 * 1024;
pub const MAX_FILE_NAME_BYTES: usize = 255;
/// 100 MiB divided into 32 KiB chunks, rounded up.
pub const MAX_FILE_CHUNKS: u32 = 3200;
/// Persisted partial receive records older than this are pruned.
pub const RESUME_MAX_AGE_MS: u64 = 7 * 24 * 60 * 60 * 1000;
/// Version tag for persisted resume records.
pub const RESUME_RECORD_VERSION: u32 = 1;
/// Maximum accepted length of a platform-supplied partial file path.
pub const MAX_PARTIAL_PATH_BYTES: usize = 4096;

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
    /// Byte offset at which the given chunk index starts.
    pub fn chunk_offset(&self, index: u32) -> Result<u64, CoreError> {
        if index > self.chunks {
            return Err(CoreError::InvalidMessage);
        }
        index
            .checked_mul(MAX_FILE_CHUNK_BYTES as u32)
            .map(|value| (value as u64).min(self.size))
            .ok_or(CoreError::InvalidMessage)
    }

    /// Exact byte length of the given chunk index.
    pub fn chunk_length(&self, index: u32) -> Result<usize, CoreError> {
        if index >= self.chunks {
            return Err(CoreError::InvalidMessage);
        }
        let offset = self.chunk_offset(index)?;
        let remaining = self.size.checked_sub(offset).ok_or(CoreError::InvalidMessage)?;
        Ok(remaining.min(MAX_FILE_CHUNK_BYTES as u64) as usize)
    }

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

    /// Number of chunks accepted after this receiver was created. After
    /// replaying an existing partial file prefix this is the resume offset.
    pub fn received_chunks(&self) -> u32 { self.next_chunk }
    pub fn received_bytes(&self) -> u64 { self.received_bytes }
    pub fn is_finished(&self) -> bool { self.finished }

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

/// Durable intermediate state of an accepted incoming transfer. Platforms
/// persist one validated record per transfer (for example as JSON) and delete
/// both record and partial file when the transfer completes, is discarded,
/// does not match the new offer, or becomes older than [`RESUME_MAX_AGE_MS`].
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TransferResumeRecord {
    pub version: u32,
    pub transfer_id: String,
    pub file_name: String,
    pub size: u64,
    pub chunks: u32,
    pub sha256: String,
    /// Number of chunks already accepted and persisted in the partial file.
    pub received_chunks: u32,
    /// Stable `noise-...` device ID of the sender bound to this partial file.
    pub sender_id: String,
    /// Absolute path of the partial file inside the receiver's quarantine folder.
    pub partial_path: String,
    pub updated_at_ms: u64,
}

impl TransferResumeRecord {
    /// Creates a fresh record after the user accepted an offered file.
    pub fn new(
        offer: &FileOffer,
        sender_id: &str,
        partial_path: &str,
        updated_at_ms: u64,
    ) -> Result<Self, CoreError> {
        let record = Self {
            version: RESUME_RECORD_VERSION,
            transfer_id: offer.transfer_id.clone(),
            file_name: offer.file_name.clone(),
            size: offer.size,
            chunks: offer.chunks,
            sha256: offer.sha256.clone(),
            received_chunks: 0,
            sender_id: sender_id.to_owned(),
            partial_path: partial_path.to_owned(),
            updated_at_ms,
        };
        record.validate(Some(offer))?;
        Ok(record)
    }

    /// Validates every persisted field. An optional freshly received offer is
    /// used to confirm that the transfer description is still consistent.
    pub fn validate(&self, offer: Option<&FileOffer>) -> Result<(), CoreError> {
        if self.version != RESUME_RECORD_VERSION
            || self.updated_at_ms == 0
            || !valid_identifier(&self.transfer_id)
            || !valid_file_name(&self.file_name)
            || !valid_identifier(&self.sender_id)
            || !valid_sender_id(&self.sender_id)
            || self.size > MAX_FILE_BYTES
            || self.sha256.len() != 64
            || !self.sha256.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
            || self.partial_path.is_empty()
            || self.partial_path.len() > MAX_PARTIAL_PATH_BYTES
            || self.partial_path.chars().any(char::is_control)
            || self.received_chunks > self.chunks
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
        if let Some(offer) = offer {
            offer.validate()?;
            if !self.matches_offer(offer, &self.sender_id) {
                return Err(CoreError::InvalidMessage);
            }
        }
        Ok(())
    }

    /// A stored partial may only be reused for the same bound device, the same
    /// transfer ID and the unchanged file description (name, size, chunks, hash).
    pub fn matches_offer(&self, offer: &FileOffer, authenticated_sender_id: &str) -> bool {
        self.sender_id == authenticated_sender_id
            && self.transfer_id == offer.transfer_id
            && self.file_name == offer.file_name
            && self.size == offer.size
            && self.chunks == offer.chunks
            && self.sha256 == offer.sha256
    }

    /// Exact partial file size expected for the persisted chunk count.
    pub fn partial_bytes(&self) -> Result<u64, CoreError> {
        if self.received_chunks > self.chunks {
            return Err(CoreError::InvalidMessage);
        }
        let bytes = self.received_chunks as u64 * MAX_FILE_CHUNK_BYTES as u64;
        Ok(bytes.min(self.size))
    }

    /// Advances the persisted progress after a new chunk was written.
    pub fn advance(&mut self, received_chunks: u32, updated_at_ms: u64) -> Result<(), CoreError> {
        if received_chunks < self.received_chunks
            || received_chunks > self.chunks
            || updated_at_ms == 0
        {
            return Err(CoreError::InvalidMessage);
        }
        self.received_chunks = received_chunks;
        self.updated_at_ms = updated_at_ms;
        Ok(())
    }

    pub fn is_expired(&self, now_ms: u64) -> bool {
        now_ms.saturating_sub(self.updated_at_ms) > RESUME_MAX_AGE_MS
    }

    /// JSON persistence helpers used by platform stores. Parsing always runs
    /// the full validation so a corrupted manifest cannot resume a transfer.
    pub fn to_json(&self) -> Result<Vec<u8>, CoreError> {
        self.validate(None)?;
        serde_json::to_vec(self).map_err(|_| CoreError::InvalidMessage)
    }

    pub fn from_json(bytes: &[u8]) -> Result<Self, CoreError> {
        if bytes.is_empty() || bytes.len() > 16 * 1024 {
            return Err(CoreError::InvalidMessage);
        }
        let record: Self = serde_json::from_slice(bytes).map_err(|_| CoreError::InvalidMessage)?;
        record.validate(None)?;
        Ok(record)
    }
}

fn valid_sender_id(value: &str) -> bool {
    match value.strip_prefix("noise-") {
        Some(hex) => hex.len() == 64
            && hex.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)),
        None => false,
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
    fn resumes_after_replaying_the_persisted_prefix_and_verifies_the_whole_file() {
        let data = vec![6u8; MAX_FILE_CHUNK_BYTES * 3 + 11];
        let offered = offer(&data);

        // First attempt: accept only the first two chunks, then stop.
        let mut first = FileTransferReceiver::new(offered.clone()).unwrap();
        first.accept().unwrap();
        first.accept_chunk(0, &data[..MAX_FILE_CHUNK_BYTES]).unwrap();
        first.accept_chunk(1, &data[MAX_FILE_CHUNK_BYTES..MAX_FILE_CHUNK_BYTES * 2]).unwrap();
        assert_eq!(first.received_chunks(), 2);
        assert_eq!(first.received_bytes(), (MAX_FILE_CHUNK_BYTES * 2) as u64);
        drop(first);

        // New session after restart: replay the persisted prefix, then continue.
        let mut resumed = FileTransferReceiver::new(offered.clone()).unwrap();
        resumed.accept().unwrap();
        for index in 0..2u32 {
            let start = index as usize * MAX_FILE_CHUNK_BYTES;
            resumed.accept_chunk(index, &data[start..start + MAX_FILE_CHUNK_BYTES]).unwrap();
        }
        assert_eq!(resumed.received_chunks(), 2);
        // A stale chunk below the resume offset must fail closed.
        let mut stale = FileTransferReceiver::new(offered.clone()).unwrap();
        stale.accept().unwrap();
        stale.accept_chunk(0, &data[..MAX_FILE_CHUNK_BYTES]).unwrap();
        stale.accept_chunk(1, &data[MAX_FILE_CHUNK_BYTES..MAX_FILE_CHUNK_BYTES * 2]).unwrap();
        assert!(stale.accept_chunk(0, &data[..MAX_FILE_CHUNK_BYTES]).is_err());

        resumed.accept_chunk(2, &data[MAX_FILE_CHUNK_BYTES * 2..MAX_FILE_CHUNK_BYTES * 3]).unwrap();
        resumed.accept_chunk(3, &data[MAX_FILE_CHUNK_BYTES * 3..]).unwrap();
        resumed.finish().unwrap();
    }

    #[test]
    fn resume_record_binds_device_transfer_and_file_identity() {
        let data = b"resume record payload";
        let offered = offer(data);
        let sender = "noise-".to_owned() + &"a".repeat(64);
        let mut record = TransferResumeRecord::new(&offered, &sender, "/tmp/q/abc.part", 1_000).unwrap();
        assert_eq!(record.partial_bytes().unwrap(), 0);
        assert!(record.matches_offer(&offered, &sender));
        // Foreign device with the same transfer ID must not resume.
        assert!(!record.matches_offer(&offered, &("noise-".to_owned() + &"b".repeat(64))));
        // Changed file size or hash must not resume.
        let mut changed = offered.clone();
        changed.size = offered.size + 1;
        changed.chunks = 1;
        assert!(!record.matches_offer(&changed, &sender));
        let mut changed = offered.clone();
        changed.sha256 = "0".repeat(64);
        assert!(!record.matches_offer(&changed, &sender));

        record.advance(1, 2_000).unwrap();
        assert_eq!(record.partial_bytes().unwrap(), data.len() as u64);
        assert!(record.advance(0, 3_000).is_err());
        assert!(record.advance(2, 3_000).is_err());
        assert!(!record.is_expired(2_000 + RESUME_MAX_AGE_MS));
        assert!(record.is_expired(2_000 + RESUME_MAX_AGE_MS + 1));

        let encoded = record.to_json().unwrap();
        assert_eq!(TransferResumeRecord::from_json(&encoded).unwrap(), record);

        // Corrupted and non-noise sender IDs are rejected on load.
        let mut bad = record.clone();
        bad.sender_id = "device-1".into();
        assert!(bad.validate(None).is_err());
        let mut bad = record.clone();
        bad.received_chunks = offered.chunks + 1;
        assert!(bad.validate(None).is_err());
        assert!(TransferResumeRecord::from_json(b"not json").is_err());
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
