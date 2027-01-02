//! Safe local file handling for the Linux app.
//!
//! The shared Rust core validates every offer and chunk. This module owns the
//! private quarantine file, strict Base64 decoding, safe local names and the
//! atomic publish step into the user's receive folder.

use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};

use ecosys_core::file_transfer::{
    ChunkDisposition, FileOffer, FileTransferReceiver, MAX_FILE_BYTES, MAX_FILE_CHUNK_BYTES,
    MAX_FILE_CHUNKS, MAX_FILE_NAME_BYTES,
};
use sha2::{Digest, Sha256};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OutgoingFile {
    pub path: PathBuf,
    pub offer: FileOffer,
}

impl OutgoingFile {
    pub fn from_path(path: &Path) -> Result<Self, FileError> {
        let metadata = fs::metadata(path).map_err(|_| FileError::Io)?;
        if !metadata.is_file() {
            return Err(FileError::Io);
        }
        let raw_name = path
            .file_name()
            .map(|name| name.to_string_lossy().into_owned())
            .ok_or(FileError::UnsafeFileName)?;
        let file_name = safe_local_file_name(&raw_name);
        if !is_valid_peer_file_name(&file_name) {
            return Err(FileError::UnsafeFileName);
        }
        let size = metadata.len();
        if size > MAX_FILE_BYTES {
            return Err(FileError::TooLarge);
        }
        let chunks = chunk_count(size);
        if chunks > MAX_FILE_CHUNKS {
            return Err(FileError::TooLarge);
        }

        let mut file = File::open(path).map_err(|_| FileError::Io)?;
        let mut hasher = Sha256::new();
        let mut buffer = vec![0u8; 64 * 1024];
        let mut total: u64 = 0;
        loop {
            let count = file.read(&mut buffer).map_err(|_| FileError::Io)?;
            if count == 0 {
                break;
            }
            total += count as u64;
            if total > MAX_FILE_BYTES {
                return Err(FileError::TooLarge);
            }
            hasher.update(&buffer[..count]);
        }
        if total != size {
            return Err(FileError::Io);
        }
        let sha256 = hasher
            .finalize()
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect::<String>();
        let transfer_id = format!("t-{}", random_hex(16));
        let offer = FileOffer { transfer_id, file_name, size, chunks, sha256 };
        offer.validate().map_err(|_| FileError::UnsafeFileName)?;
        Ok(Self { path: path.to_path_buf(), offer })
    }

    pub fn read_chunk(&self, index: u32) -> Result<Vec<u8>, FileError> {
        let offset = u64::from(index) * MAX_FILE_CHUNK_BYTES as u64;
        if offset >= self.offer.size {
            return Err(FileError::Io);
        }
        let expected = (self.offer.size - offset).min(MAX_FILE_CHUNK_BYTES as u64) as usize;
        let mut file = File::open(&self.path).map_err(|_| FileError::Io)?;
        use std::io::{Seek, SeekFrom};
        file.seek(SeekFrom::Start(offset)).map_err(|_| FileError::Io)?;
        let mut data = vec![0u8; expected];
        file.read_exact(&mut data).map_err(|_| FileError::Io)?;
        Ok(data)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FileError {
    TooLarge,
    UnsafeFileName,
    Io,
    InvalidChunk,
    HashMismatch,
    SizeMismatch,
    InvalidState,
}

pub fn chunk_count(size: u64) -> u32 {
    if size == 0 {
        0
    } else {
        ((size + MAX_FILE_CHUNK_BYTES as u64 - 1) / MAX_FILE_CHUNK_BYTES as u64) as u32
    }
}

/// Same rules as the core file validator.
pub fn is_valid_peer_file_name(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= MAX_FILE_NAME_BYTES
        && value != "."
        && value != ".."
        && !value.starts_with('.')
        && !value.chars().any(|character| character.is_control() || matches!(character, '/' | '\\' | ':'))
        && !value.trim().is_empty()
}

/// Maps a peer-supplied name to a safe local file name. Path separators,
/// control characters and reserved characters become `_`; leading dots are
/// stripped so the result can never escape the receive folder or be hidden.
pub fn safe_local_file_name(peer_file_name: &str) -> String {
    let mut cleaned = String::new();
    for character in peer_file_name.chars() {
        if character.is_control()
            || matches!(character, '/' | '\\' | ':' | '<' | '>' | '"' | '|' | '?' | '*')
        {
            cleaned.push('_');
        } else {
            cleaned.push(character);
        }
    }
    let trimmed = cleaned.trim_matches(|character: char| character == ' ' || character == '.');
    let name = if trimmed.is_empty() { "Datei".to_owned() } else { trimmed.to_owned() };

    // Split off a short extension so long names keep their suffix.
    let (stem_part, extension_part) = split_extension(&name);
    let extension = extension_part.to_owned();
    let mut stem = stem_part.to_owned();
    if stem.len() > 120 {
        stem = truncate_utf8(&stem, 120).trim_end_matches([' ', '.']).to_owned();
        if stem.is_empty() {
            stem = "Datei".to_owned();
        }
    }
    let name = format!("{stem}{extension}");
    if is_valid_peer_file_name(&name) {
        name
    } else {
        format!("Datei{extension}")
    }
}

fn split_extension(name: &str) -> (&str, &str) {
    if let Some(dot) = name.rfind('.') {
        if dot > 0 && name.len() - dot <= 16 {
            return (&name[..dot], &name[dot..]);
        }
    }
    (name, "")
}

fn truncate_utf8(value: &str, max_bytes: usize) -> &str {
    if value.len() <= max_bytes {
        return value;
    }
    let mut boundary = max_bytes;
    while boundary > 0 && !value.is_char_boundary(boundary) {
        boundary -= 1;
    }
    &value[..boundary]
}

pub fn non_colliding_path(directory: &Path, safe_name: &str) -> PathBuf {
    let candidate = directory.join(safe_name);
    if !candidate.exists() {
        return candidate;
    }
    let (stem, extension) = split_extension(safe_name);
    for suffix in 1..=10_000u32 {
        let candidate = directory.join(format!("{stem} ({suffix}){extension}"));
        if !candidate.exists() {
            return candidate;
        }
    }
    directory.join(format!("{stem} ({}){extension}", random_hex(8)))
}

pub fn ensure_directory(directory: &Path) -> Result<(), FileError> {
    fs::create_dir_all(directory).map_err(|_| FileError::Io)
}

/// Strict canonical RFC 4648 Base64 decoding for `file.chunk` data.
pub fn decode_base64(input: &str) -> Option<Vec<u8>> {
    if input.is_empty() || input.len() > 44 * 1024 || input.len() % 4 != 0 {
        return None;
    }
    let bytes = input.as_bytes();
    if !bytes
        .iter()
        .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'+' | b'/' | b'='))
    {
        return None;
    }
    let padding = if input.ends_with("==") {
        2
    } else if input.ends_with('=') {
        1
    } else {
        0
    };
    if bytes[..bytes.len() - padding].contains(&b'=') {
        return None;
    }
    let mut output = Vec::with_capacity(input.len() / 4 * 3);
    let mut index = 0;
    while index < bytes.len() {
        let remaining = bytes.len() - index;
        let chunk_len = remaining.min(4);
        let a = base64_value(bytes[index])?;
        let b = base64_value(bytes[index + 1])?;
        if chunk_len < 4 {
            return None;
        }
        let c = if bytes[index + 2] == b'=' { None } else { Some(base64_value(bytes[index + 2])?) };
        let d = if bytes[index + 3] == b'=' { None } else { Some(base64_value(bytes[index + 3])?) };
        let triple = (u32::from(a) << 18) | (u32::from(b) << 12);
        match (c, d) {
            (Some(c), Some(d)) => {
                let value = triple | (u32::from(c) << 6) | u32::from(d);
                output.push((value >> 16) as u8);
                output.push((value >> 8) as u8);
                output.push(value as u8);
            }
            (Some(c), None) => {
                if index + 4 != bytes.len() {
                    return None;
                }
                // Canonical check: the low 2 bits of c must be zero.
                if c & 0x03 != 0 {
                    return None;
                }
                let value = triple | (u32::from(c) << 6);
                output.push((value >> 16) as u8);
                output.push((value >> 8) as u8);
            }
            (None, None) => {
                if index + 4 != bytes.len() {
                    return None;
                }
                // Canonical check: the low 4 bits of b must be zero.
                if b & 0x0F != 0 {
                    return None;
                }
                output.push((triple >> 16) as u8);
            }
            (None, Some(_)) => return None,
        }
        index += 4;
    }
    if output.is_empty() || output.len() > MAX_FILE_CHUNK_BYTES {
        return None;
    }
    // Re-encode to reject non-canonical input.
    if base64_encode(&output) != input {
        return None;
    }
    Some(output)
}

fn base64_value(byte: u8) -> Option<u8> {
    match byte {
        b'A'..=b'Z' => Some(byte - b'A'),
        b'a'..=b'z' => Some(byte - b'a' + 26),
        b'0'..=b'9' => Some(byte - b'0' + 52),
        b'+' => Some(62),
        b'/' => Some(63),
        _ => None,
    }
}

pub fn base64_encode(input: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut output = String::with_capacity(input.len().div_ceil(3) * 4);
    for chunk in input.chunks(3) {
        let first = chunk[0] as u32;
        let second = chunk.get(1).copied().unwrap_or(0) as u32;
        let third = chunk.get(2).copied().unwrap_or(0) as u32;
        let triple = (first << 16) | (second << 8) | third;
        output.push(TABLE[((triple >> 18) & 0x3F) as usize] as char);
        output.push(TABLE[((triple >> 12) & 0x3F) as usize] as char);
        output.push(if chunk.len() > 1 { TABLE[((triple >> 6) & 0x3F) as usize] as char } else { '=' });
        output.push(if chunk.len() > 2 { TABLE[(triple & 0x3F) as usize] as char } else { '=' });
    }
    output
}

fn random_hex(bytes: usize) -> String {
    use std::io::Read as _;
    let mut data = vec![0u8; bytes];
    let filled = File::open("/dev/urandom")
        .and_then(|mut file| file.read_exact(&mut data))
        .is_ok();
    if !filled {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|value| value.as_nanos())
            .unwrap_or(0);
        for (index, slot) in data.iter_mut().enumerate() {
            *slot = ((nanos >> ((index % 8) * 8)) as u8) ^ (index as u8);
        }
    }
    data.iter().map(|byte| format!("{byte:02x}")).collect()
}

/// One accepted incoming file. Rust validates and hashes every chunk before
/// this struct writes it to a private quarantine file.
pub struct IncomingFile {
    receiver: FileTransferReceiver,
    quarantine_path: PathBuf,
    stream: Option<File>,
    received_bytes: u64,
    completed: bool,
}

impl IncomingFile {
    pub fn new(
        offer: FileOffer,
        quarantine_dir: &Path,
        _receive_dir: &Path,
    ) -> Result<Self, FileError> {
        let receiver = FileTransferReceiver::new(offer.clone()).map_err(|_| FileError::UnsafeFileName)?;
        ensure_directory(quarantine_dir)?;
        let quarantine_path = quarantine_dir.join(format!("{}.part", random_hex(16)));
        Ok(Self {
            receiver,
            quarantine_path,
            stream: None,
            received_bytes: 0,
            completed: false,
        })
    }

    pub fn offer(&self) -> &FileOffer {
        self.receiver.offer()
    }

    pub fn received_bytes(&self) -> u64 {
        self.received_bytes
    }

    /// Call only after the user explicitly accepted the offered file.
    pub fn accept(&mut self, quarantine_dir: &Path) -> Result<(), FileError> {
        if self.stream.is_some() || self.completed {
            return Err(FileError::InvalidState);
        }
        ensure_directory(quarantine_dir)?;
        self.receiver.accept().map_err(|_| FileError::InvalidState)?;
        let path = self.quarantine_path.clone();
        let file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&path)
            .map_err(|_| FileError::Io)?;
        self.stream = Some(file);
        Ok(())
    }

    /// Validates the chunk through the core, writes it once and returns the
    /// number of bytes received so far.
    pub fn append_chunk(&mut self, index: u32, base64: &str) -> Result<u64, FileError> {
        let data = decode_base64(base64).ok_or(FileError::InvalidChunk)?;
        let disposition = self
            .receiver
            .accept_chunk(index, &data)
            .map_err(|_| FileError::InvalidChunk)?;
        if disposition == ChunkDisposition::Duplicate {
            return Ok(self.received_bytes);
        }
        let stream = self.stream.as_mut().ok_or(FileError::InvalidState)?;
        stream.write_all(&data).map_err(|_| FileError::Io)?;
        self.received_bytes += data.len() as u64;
        Ok(self.received_bytes)
    }

    /// Flushes, verifies the digest through the core and publishes the file
    /// under a safe non-colliding name in `receive_dir`.
    pub fn finish_and_publish(&mut self, receive_dir: &Path) -> Result<PathBuf, FileError> {
        if self.completed {
            return Err(FileError::InvalidState);
        }
        let expected = self.receiver.offer().sha256.clone();
        let file_name = self.receiver.offer().file_name.clone();
        if let Some(mut stream) = self.stream.take() {
            stream.flush().map_err(|_| FileError::Io)?;
            stream.sync_all().map_err(|_| FileError::Io)?;
        }
        if let Err(_error) = self.receiver.finish() {
            self.discard();
            return Err(FileError::HashMismatch);
        }
        if self.received_bytes != self.receiver.offer().size {
            self.discard();
            return Err(FileError::SizeMismatch);
        }
        let _ = expected;
        ensure_directory(receive_dir)?;
        let safe_name = safe_local_file_name(&file_name);
        let destination = non_colliding_path(receive_dir, &safe_name);
        match fs::rename(&self.quarantine_path, &destination) {
            Ok(()) => {}
            Err(_) => {
                // Different filesystem: copy to a temporary sibling and rename,
                // so a partial file is never visible under the final name.
                let temporary = destination.with_extension("part");
                let copied = fs::copy(&self.quarantine_path, &temporary)
                    .and_then(|_| fs::rename(&temporary, &destination));
                if copied.is_err() {
                    let _ = fs::remove_file(&temporary);
                    self.discard();
                    return Err(FileError::Io);
                }
                let _ = fs::remove_file(&self.quarantine_path);
            }
        }
        self.completed = true;
        Ok(destination)
    }

    pub fn discard(&mut self) {
        self.stream.take();
        let _ = fs::remove_file(&self.quarantine_path);
        self.completed = true;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "ecosys-linux-files-{name}-{}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn offer_for(data: &[u8], name: &str) -> FileOffer {
        let sha256 = Sha256::digest(data).iter().map(|b| format!("{b:02x}")).collect();
        FileOffer {
            transfer_id: "t-1".into(),
            file_name: name.into(),
            size: data.len() as u64,
            chunks: chunk_count(data.len() as u64),
            sha256,
        }
    }

    #[test]
    fn base64_round_trips_and_rejects_non_canonical_input() {
        for data in [&b"f"[..], b"fo", b"foo", b"foob", b"fooba", b"foobar"] {
            let encoded = base64_encode(data);
            assert_eq!(decode_base64(&encoded).unwrap(), data);
        }
        assert!(decode_base64("Zg").is_none());
        assert!(decode_base64("Zh==").is_none());
        assert!(decode_base64("Zg==\n").is_none());
        assert!(decode_base64("====").is_none());
    }

    #[test]
    fn incoming_file_requires_acceptance_and_writes_chunked_content() {
        let root = temp_dir("receive");
        let quarantine = root.join("quarantine");
        let receive = root.join("receive");
        let data = vec![5u8; MAX_FILE_CHUNK_BYTES + 11];
        let offer = offer_for(&data, "bericht.pdf");
        let mut incoming = IncomingFile::new(offer.clone(), &quarantine, &receive).unwrap();
        assert_eq!(
            incoming.append_chunk(0, &base64_encode(&data[..MAX_FILE_CHUNK_BYTES])).unwrap_err(),
            FileError::InvalidChunk
        );
        incoming.accept(&quarantine).unwrap();
        assert_eq!(
            incoming.append_chunk(0, &base64_encode(&data[..MAX_FILE_CHUNK_BYTES])).unwrap(),
            MAX_FILE_CHUNK_BYTES as u64
        );
        assert_eq!(
            incoming.append_chunk(1, &base64_encode(&data[MAX_FILE_CHUNK_BYTES..])).unwrap(),
            data.len() as u64
        );
        let path = incoming.finish_and_publish(&receive).unwrap();
        assert_eq!(path, receive.join("bericht.pdf"));
        assert_eq!(fs::read(&path).unwrap(), data);
        assert!(!quarantine.join("x").exists());
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn tampered_content_is_rejected_and_deleted() {
        let root = temp_dir("tamper");
        let quarantine = root.join("quarantine");
        let receive = root.join("receive");
        let data = b"original";
        let offer = offer_for(data, "note.txt");
        let mut incoming = IncomingFile::new(offer, &quarantine, &receive).unwrap();
        incoming.accept(&quarantine).unwrap();
        let tampered = b"tampered";
        incoming.append_chunk(0, &base64_encode(tampered)).unwrap();
        assert_eq!(incoming.finish_and_publish(&receive).unwrap_err(), FileError::HashMismatch);
        assert!(!receive.join("note.txt").exists());
        let remaining: Vec<_> = fs::read_dir(&quarantine).unwrap().collect();
        assert!(remaining.is_empty());
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn safe_names_never_escape_the_receive_folder() {
        assert_eq!(safe_local_file_name("../../etc/passwd"), "_.._etc_passwd");
        assert_eq!(safe_local_file_name(".hidden"), "hidden");
        assert_eq!(safe_local_file_name("a/b\\c:d"), "a_b_c_d");
        assert_eq!(safe_local_file_name(""), "Datei");
        let long = format!("{}.txt", "x".repeat(300));
        assert!(safe_local_file_name(&long).len() <= MAX_FILE_NAME_BYTES);
        assert!(is_valid_peer_file_name(&safe_local_file_name(&long)));
    }

    #[test]
    fn non_colliding_path_adds_a_counter() {
        let root = temp_dir("collide");
        fs::write(root.join("foto.jpg"), b"x").unwrap();
        assert_eq!(non_colliding_path(&root, "foto.jpg"), root.join("foto (1).jpg"));
        assert_eq!(non_colliding_path(&root, "neu.jpg"), root.join("neu.jpg"));
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn outgoing_file_digest_matches_content_and_empty_files_are_allowed() {
        let root = temp_dir("outgoing");
        let path = root.join("klein.txt");
        fs::write(&path, b"hallo welt").unwrap();
        let outgoing = OutgoingFile::from_path(&path).unwrap();
        assert_eq!(outgoing.offer.size, 10);
        assert_eq!(outgoing.offer.chunks, 1);
        assert_eq!(outgoing.read_chunk(0).unwrap(), b"hallo welt");

        let empty = root.join("leer.txt");
        fs::write(&empty, b"").unwrap();
        let outgoing = OutgoingFile::from_path(&empty).unwrap();
        assert_eq!(outgoing.offer.chunks, 0);
        let _ = fs::remove_dir_all(&root);
    }
}
