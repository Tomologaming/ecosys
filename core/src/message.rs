//! Strict, bounded validation for decrypted `ecosys/1` application envelopes.
//!
//! This parser must only be called after Noise frame authentication. It does
//! not establish peer identity: callers must bind `sender` to the authenticated
//! peer's locally stored device identity before dispatching user data.

use blake2::{digest::consts::U32, Blake2b, Digest};
use serde::Deserialize;
use sha2::Sha256;
use serde_json::Value;
use std::collections::{HashSet, VecDeque};

use crate::{
    file_transfer::{FileOffer, MAX_FILE_CHUNK_BYTES, MAX_FILE_CHUNKS, MAX_FILE_NAME_BYTES},
    CoreError,
};

pub const PROTOCOL_V1: &str = "ecosys/1";
pub const MAX_ENVELOPE_BYTES: usize = 60 * 1024;
pub const MAX_IDENTIFIER_BYTES: usize = 128;
pub const MAX_TEXT_BYTES: usize = 16 * 1024;
pub const MAX_DEVICE_NAME_BYTES: usize = 64;
pub const MAX_CAPABILITIES: usize = 32;
pub const MAX_RECENT_MESSAGE_IDS: usize = 4096;
pub const MAX_CLIPBOARD_CHARS: usize = 65_536;
pub const MAX_CLIPBOARD_FORMAT_BYTES: usize = 32;
pub const CLIPBOARD_FORMAT_TEXT_PLAIN: &str = "text/plain";
pub const MAX_VIDEO_CHUNK_BYTES: usize = 24 * 1024;
pub const MAX_VIDEO_FRAME_CHUNKS: u32 = 64;
pub const MAX_VIDEO_DIMENSION: u32 = 3840;
pub const MAX_VIDEO_FPS: u32 = 60;
pub const VIDEO_CODEC_H264: &str = "h264";
pub const VIDEO_CODEC_HEVC: &str = "hevc";

type Blake2b256 = Blake2b<U32>;

/// Stable protocol sender ID derived only from the authenticated Noise static
/// public key. It is intentionally separate from Bluetooth addresses and local
/// display/history IDs.
pub fn device_id_from_static_key(public_key: &[u8; 32]) -> String {
    let digest = Blake2b256::digest(public_key);
    let mut id = String::with_capacity(70);
    id.push_str("noise-");
    for byte in digest {
        use std::fmt::Write as _;
        let _ = write!(id, "{byte:02x}");
    }
    id
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum MessageKind {
    Hello,
    HelloAck,
    Ping,
    Pong,
    Text,
    Receipt,
    ClipboardState,
    ClipboardSet,
    FileOffer,
    FileAccept,
    FileReject,
    FileChunk,
    FileAck,
    FileFinish,
    FileComplete,
    FileCancel,
    FileError,
    VideoRequest,
    VideoStart,
    VideoFrame,
    VideoStop,
    DeviceAnnounce,
}

impl MessageKind {
    fn parse(value: &str) -> Result<Self, CoreError> {
        match value {
            "hello" => Ok(Self::Hello),
            "hello.ack" => Ok(Self::HelloAck),
            "ping" => Ok(Self::Ping),
            "pong" => Ok(Self::Pong),
            "text" => Ok(Self::Text),
            "receipt" => Ok(Self::Receipt),
            "clipboard.state" => Ok(Self::ClipboardState),
            "clipboard.set" => Ok(Self::ClipboardSet),
            // `file.start` is the legacy name for `file.offer`; new senders
            // always emit `file.offer`, while older peers stay readable.
            "file.start" | "file.offer" => Ok(Self::FileOffer),
            "file.accept" => Ok(Self::FileAccept),
            "file.reject" => Ok(Self::FileReject),
            "file.chunk" => Ok(Self::FileChunk),
            "file.ack" => Ok(Self::FileAck),
            "file.finish" => Ok(Self::FileFinish),
            "file.complete" => Ok(Self::FileComplete),
            "file.cancel" => Ok(Self::FileCancel),
            "file.error" => Ok(Self::FileError),
            "video.request" => Ok(Self::VideoRequest),
            "video.start" => Ok(Self::VideoStart),
            "video.frame" => Ok(Self::VideoFrame),
            "video.stop" => Ok(Self::VideoStop),
            "device.announce" => Ok(Self::DeviceAnnounce),
            _ => Err(CoreError::InvalidMessage),
        }
    }
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Envelope {
    protocol: String,
    #[serde(rename = "type")]
    message_type: String,
    message_id: String,
    sender: String,
    timestamp: i64,
    payload: Value,
}

/// A validated envelope. Payload remains JSON data so platform dispatchers can
/// map the small, versioned schema into native UI models without reparsing JSON.
#[derive(Clone, Debug, PartialEq)]
pub struct ValidatedMessage {
    pub kind: MessageKind,
    pub message_id: String,
    pub sender: String,
    pub timestamp: i64,
    pub payload: Value,
}

/// Bounded per-session replay protection for application message IDs.
#[derive(Default)]
pub struct MessageReplayGuard {
    seen: HashSet<String>,
    order: VecDeque<String>,
}

impl MessageReplayGuard {
    pub fn accept(&mut self, message: &ValidatedMessage) -> Result<(), CoreError> {
        if !self.seen.insert(message.message_id.clone()) {
            return Err(CoreError::InvalidMessage);
        }
        self.order.push_back(message.message_id.clone());
        if self.order.len() > MAX_RECENT_MESSAGE_IDS {
            if let Some(expired) = self.order.pop_front() {
                self.seen.remove(&expired);
            }
        }
        Ok(())
    }

    pub fn clear(&mut self) {
        self.seen.clear();
        self.order.clear();
    }
}

impl ValidatedMessage {
    pub fn parse(input: &[u8]) -> Result<Self, CoreError> {
        if input.is_empty() || input.len() > MAX_ENVELOPE_BYTES {
            return Err(CoreError::InvalidMessage);
        }
        let envelope: Envelope =
            serde_json::from_slice(input).map_err(|_| CoreError::InvalidMessage)?;

        if envelope.protocol != PROTOCOL_V1
            || !valid_identifier(&envelope.message_id)
            || !valid_identifier(&envelope.sender)
            || envelope.timestamp < 0
            || !envelope.payload.is_object()
        {
            return Err(CoreError::InvalidMessage);
        }

        let kind = MessageKind::parse(&envelope.message_type)?;
        validate_payload(kind, &envelope.payload, &envelope.sender)?;

        Ok(Self {
            kind,
            message_id: envelope.message_id,
            sender: envelope.sender,
            timestamp: envelope.timestamp,
            payload: envelope.payload,
        })
    }

    /// Parses an authenticated application payload and binds its sender field
    /// to the remote static key proven by the active Noise session.
    pub fn parse_for_peer(input: &[u8], remote_static_key: &[u8; 32]) -> Result<Self, CoreError> {
        let message = Self::parse(input)?;
        if message.sender != device_id_from_static_key(remote_static_key) {
            return Err(CoreError::InvalidMessage);
        }
        Ok(message)
    }
}

fn valid_identifier(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= MAX_IDENTIFIER_BYTES
        && value.bytes().all(|byte| {
            byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-' | b'.' | b':')
        })
}

pub fn is_valid_device_id(value: &str) -> bool {
    valid_identifier(value)
}

fn required_string<'a>(payload: &'a Value, key: &str, max_bytes: usize) -> Result<&'a str, CoreError> {
    let value = payload.get(key).and_then(Value::as_str).ok_or(CoreError::InvalidMessage)?;
    if value.is_empty() || value.len() > max_bytes || value.chars().any(char::is_control) {
        return Err(CoreError::InvalidMessage);
    }
    Ok(value)
}

fn required_text(payload: &Value) -> Result<(), CoreError> {
    let value = payload.get("text").and_then(Value::as_str).ok_or(CoreError::InvalidMessage)?;
    if value.is_empty() || value.len() > MAX_TEXT_BYTES
        || value.chars().any(|character| character.is_control() && character != '\n' && character != '\t')
    {
        return Err(CoreError::InvalidMessage);
    }
    Ok(())
}

/// Bounded `clipboard.state` summary: whether the peer shares its clipboard
/// and the largest single `clipboard.set` text it accepts.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ClipboardState {
    pub enabled: bool,
    pub max_chars: u32,
}

impl ClipboardState {
    pub fn new(enabled: bool, max_chars: u32) -> Result<Self, CoreError> {
        if max_chars as usize > MAX_CLIPBOARD_CHARS {
            return Err(CoreError::InvalidMessage);
        }
        Ok(Self { enabled, max_chars })
    }

    pub fn from_payload(payload: &Value) -> Result<Self, CoreError> {
        let enabled = payload.get("enabled").and_then(Value::as_bool).ok_or(CoreError::InvalidMessage)?;
        let max_chars = payload.get("maxChars").and_then(Value::as_u64).ok_or(CoreError::InvalidMessage)?;
        if max_chars > MAX_CLIPBOARD_CHARS as u64 {
            return Err(CoreError::InvalidMessage);
        }
        Ok(Self { enabled, max_chars: max_chars as u32 })
    }
}

/// Bounded `clipboard.set` content. The hash is computed by the core so
/// platforms cannot drift from the wire rule.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ClipboardSet {
    pub text: String,
    pub format: String,
    pub hash: String,
    pub bytes: u32,
}

/// `sha256:` followed by the first 16 lowercase hex characters of SHA-256 over
/// the UTF-8 text.
pub fn clipboard_hash(text: &str) -> String {
    let digest = Sha256::digest(text.as_bytes());
    let mut hash = String::with_capacity(7 + 16);
    hash.push_str("sha256:");
    for byte in &digest[..8] {
        use std::fmt::Write as _;
        let _ = write!(hash, "{byte:02x}");
    }
    hash
}

fn valid_clipboard_hash(hash: &str) -> bool {
    let Some(hex) = hash.strip_prefix("sha256:") else { return false; };
    hex.len() == 16 && hex.bytes().all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

fn validate_clipboard_state(payload: &Value) -> Result<(), CoreError> {
    ClipboardState::from_payload(payload).map(|_| ())
}

fn validate_clipboard_set(payload: &Value) -> Result<(), CoreError> {
    let text = payload.get("text").and_then(Value::as_str).ok_or(CoreError::InvalidMessage)?;
    if text.is_empty() || text.chars().count() > MAX_CLIPBOARD_CHARS {
        return Err(CoreError::InvalidMessage);
    }
    // Unknown formats stay structurally valid so dispatchers can ignore them
    // for forward compatibility; malformed formats still fail closed.
    required_string(payload, "format", MAX_CLIPBOARD_FORMAT_BYTES)?;
    let hash = payload.get("hash").and_then(Value::as_str).ok_or(CoreError::InvalidMessage)?;
    if !valid_clipboard_hash(hash) || hash != clipboard_hash(text) {
        return Err(CoreError::InvalidMessage);
    }
    let bytes = payload.get("bytes").and_then(Value::as_u64).ok_or(CoreError::InvalidMessage)?;
    if bytes != text.len() as u64 {
        return Err(CoreError::InvalidMessage);
    }
    Ok(())
}

fn validate_capabilities(payload: &Value) -> Result<(), CoreError> {
    let values = payload.get("capabilities").and_then(Value::as_array)
        .ok_or(CoreError::InvalidMessage)?;
    if values.len() > MAX_CAPABILITIES || values.iter().any(|value| {
        value.as_str().map_or(true, |item| item.is_empty() || item.len() > 48
            || !item.bytes().all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'-' | b'_')))
    }) {
        return Err(CoreError::InvalidMessage);
    }
    Ok(())
}

fn valid_file_name(value: &str) -> bool {
    !value.is_empty() && value.len() <= MAX_FILE_NAME_BYTES && value != "." && value != ".."
        && !value.starts_with('.')
        && !value.chars().any(|c| c.is_control() || matches!(c, '/' | '\\' | ':'))
        && !value.trim().is_empty()
}

pub const FILE_ERROR_CODES: &[&str] = &[
    "busy",
    "declined",
    "cancelled",
    "no_space",
    "io_failure",
    "invalid_transfer",
    "invalid_chunk",
    "hash_mismatch",
    "size_mismatch",
    "timeout",
    "protocol_error",
    "unsupported",
];

fn valid_file_digest(value: &str) -> bool {
    value.len() == 64
        && value.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

fn valid_transfer_id_field(payload: &Value) -> Result<&str, CoreError> {
    let transfer_id = required_string(payload, "transferId", MAX_IDENTIFIER_BYTES)?;
    if !valid_identifier(transfer_id) {
        return Err(CoreError::InvalidMessage);
    }
    Ok(transfer_id)
}

fn validate_payload(kind: MessageKind, payload: &Value, sender: &str) -> Result<(), CoreError> {
    match kind {
        MessageKind::DeviceAnnounce => {
            required_string(payload, "deviceName", MAX_DEVICE_NAME_BYTES)?;
            required_string(payload, "platform", 16)?;
            let signing_key = required_string(payload, "signingKey", 64)?;
            let binding = required_string(payload, "signingKeySignature", 128)?;
            if !crate::security::is_hex(signing_key, 32)
                || !crate::security::is_hex(binding, 64)
                || crate::security::verify_device_announce(sender, signing_key, binding).is_err()
            {
                return Err(CoreError::InvalidMessage);
            }
            let official = payload.get("official").and_then(Value::as_bool)
                .ok_or(CoreError::InvalidMessage)?;
            if let Some(version) = payload.get("officialVersion") {
                let version = version.as_str().ok_or(CoreError::InvalidMessage)?;
                if version.is_empty() || version.len() > 32 || version.chars().any(char::is_control) {
                    return Err(CoreError::InvalidMessage);
                }
            }
            if let Some(artifact) = payload.get("officialArtifactSha256") {
                let artifact = artifact.as_str().ok_or(CoreError::InvalidMessage)?;
                if !artifact.is_empty() && !crate::security::is_hex(artifact, 32) {
                    return Err(CoreError::InvalidMessage);
                }
            }
            if let Some(signature) = payload.get("officialSignature") {
                let signature = signature.as_str().ok_or(CoreError::InvalidMessage)?;
                if !signature.is_empty() && !crate::security::is_hex(signature, 64) {
                    return Err(CoreError::InvalidMessage);
                }
            }
            if official {
                let version = payload.get("officialVersion").and_then(Value::as_str)
                    .ok_or(CoreError::InvalidMessage)?;
                required_string(payload, "officialSignature", 128)?;
                let _ = version;
            }
        }
        MessageKind::Hello => {
            required_string(payload, "deviceName", MAX_DEVICE_NAME_BYTES)?;
            required_string(payload, "platform", 16)?;
            validate_capabilities(payload)?;
        }
        MessageKind::HelloAck => validate_capabilities(payload)?,
        MessageKind::Ping | MessageKind::Pong => {
            if !payload.as_object().is_some_and(|object| object.is_empty()) {
                return Err(CoreError::InvalidMessage);
            }
        }
        MessageKind::Text => required_text(payload)?,
        MessageKind::Receipt => {
            let id = payload.get("receivedMessageId").and_then(Value::as_str)
                .ok_or(CoreError::InvalidMessage)?;
            if !valid_identifier(id) || payload.get("status").and_then(Value::as_str) != Some("delivered") {
                return Err(CoreError::InvalidMessage);
            }
        }
        MessageKind::ClipboardState => validate_clipboard_state(payload)?,
        MessageKind::ClipboardSet => validate_clipboard_set(payload)?,
        MessageKind::FileOffer => {
            let transfer_id = valid_transfer_id_field(payload)?;
            let name = required_string(payload, "fileName", MAX_FILE_NAME_BYTES)?;
            if !valid_file_name(name) { return Err(CoreError::InvalidMessage); }
            let size = payload.get("size").and_then(Value::as_u64).ok_or(CoreError::InvalidMessage)?;
            let chunks = payload.get("chunks").and_then(Value::as_u64).ok_or(CoreError::InvalidMessage)?;
            let digest = required_string(payload, "sha256", 64)?;
            let expected_chunks = size
                .checked_add(32 * 1024 - 1)
                .ok_or(CoreError::InvalidMessage)?
                / (32 * 1024);
            if size > 100 * 1024 * 1024
                || chunks > MAX_FILE_CHUNKS as u64
                || chunks != expected_chunks
                || !valid_file_digest(digest) {
                return Err(CoreError::InvalidMessage);
            }
            // Every file offer carries a device signature over its SHA-256
            // descriptor. Unsigned files fail closed.
            let signer = required_string(payload, "signer", 64)?;
            let signature = required_string(payload, "signature", 128)?;
            if !crate::security::is_hex(signer, 32) || !crate::security::is_hex(signature, 64) {
                return Err(CoreError::InvalidMessage);
            }
            crate::security::verify_file_descriptor_signature(
                signer, transfer_id, name, size, chunks as u32, digest, signature,
            )?;
        }
        MessageKind::FileAccept | MessageKind::FileReject | MessageKind::FileCancel => {
            valid_transfer_id_field(payload)?;
        }
        MessageKind::FileChunk => {
            valid_transfer_id_field(payload)?;
            let index = payload.get("index").and_then(Value::as_u64).ok_or(CoreError::InvalidMessage)?;
            let data = required_string(payload, "data", 44 * 1024)?;
            if index >= MAX_FILE_CHUNKS as u64 || data.is_empty() || data.len() > 44 * 1024
                || data.len() % 4 != 0
                || !data.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'/' | b'=')) {
                return Err(CoreError::InvalidMessage);
            }
        }
        MessageKind::FileAck => {
            valid_transfer_id_field(payload)?;
            let index = payload.get("index").and_then(Value::as_u64).ok_or(CoreError::InvalidMessage)?;
            if index >= MAX_FILE_CHUNKS as u64 {
                return Err(CoreError::InvalidMessage);
            }
        }
        MessageKind::FileFinish | MessageKind::FileComplete => {
            valid_transfer_id_field(payload)?;
            let digest = required_string(payload, "sha256", 64)?;
            if !valid_file_digest(digest) {
                return Err(CoreError::InvalidMessage);
            }
        }
        MessageKind::FileError => {
            valid_transfer_id_field(payload)?;
            let code = required_string(payload, "code", 32)?;
            if !FILE_ERROR_CODES.contains(&code) {
                return Err(CoreError::InvalidMessage);
            }
            if let Some(message) = payload.get("message") {
                let message = message.as_str().ok_or(CoreError::InvalidMessage)?;
                if message.is_empty()
                    || message.len() > 200
                    || message.chars().any(char::is_control)
                {
                    return Err(CoreError::InvalidMessage);
                }
            }
        }
        MessageKind::VideoRequest => {
            if payload.get("active").and_then(Value::as_bool).is_none() {
                return Err(CoreError::InvalidMessage);
            }
        }
        MessageKind::VideoStart => {
            valid_video_stream_id(payload)?;
            let codec = required_string(payload, "codec", 8)?;
            if codec != VIDEO_CODEC_H264 && codec != VIDEO_CODEC_HEVC {
                return Err(CoreError::InvalidMessage);
            }
            let width = payload.get("width").and_then(Value::as_u64).ok_or(CoreError::InvalidMessage)?;
            let height = payload.get("height").and_then(Value::as_u64).ok_or(CoreError::InvalidMessage)?;
            let fps = payload.get("fps").and_then(Value::as_u64).ok_or(CoreError::InvalidMessage)?;
            if !(160..=MAX_VIDEO_DIMENSION as u64).contains(&width)
                || !(120..=MAX_VIDEO_DIMENSION as u64).contains(&height)
                || !(1..=MAX_VIDEO_FPS as u64).contains(&fps)
            {
                return Err(CoreError::InvalidMessage);
            }
        }
        MessageKind::VideoFrame => {
            valid_video_stream_id(payload)?;
            let frame_id = payload.get("frameId").and_then(Value::as_u64).ok_or(CoreError::InvalidMessage)?;
            let chunk_index = payload.get("chunkIndex").and_then(Value::as_u64).ok_or(CoreError::InvalidMessage)?;
            let chunk_count = payload.get("chunkCount").and_then(Value::as_u64).ok_or(CoreError::InvalidMessage)?;
            let timestamp = payload.get("timestampMs").and_then(Value::as_u64).ok_or(CoreError::InvalidMessage)?;
            if frame_id > u32::MAX as u64
                || chunk_count == 0
                || chunk_count > MAX_VIDEO_FRAME_CHUNKS as u64
                || chunk_index >= chunk_count
                || timestamp > 24 * 60 * 60 * 1000
            {
                return Err(CoreError::InvalidMessage);
            }
            if payload.get("keyframe").and_then(Value::as_bool).is_none() {
                return Err(CoreError::InvalidMessage);
            }
            let data = required_string(payload, "data", 32 * 1024 + 64)?;
            if data.len() > 32 * 1024 + 64
                || data.len() % 4 != 0
                || !data.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'/' | b'='))
            {
                return Err(CoreError::InvalidMessage);
            }
        }
        MessageKind::VideoStop => {
            valid_video_stream_id(payload)?;
        }
    }
    Ok(())
}

fn valid_video_stream_id(payload: &Value) -> Result<(), CoreError> {
    let stream_id = required_string(payload, "streamId", MAX_IDENTIFIER_BYTES)?;
    if !valid_identifier(stream_id) {
        return Err(CoreError::InvalidMessage);
    }
    Ok(())
}

/// Serialize one bounded `video.*` envelope for an authenticated sender. The
/// payload is validated with the same rules as inbound video messages before
/// it can be encrypted; the sender ID is derived from the local Noise key.
pub fn encode_video_message(
    message_type: &str,
    message_id: &str,
    local_static_key: &[u8; 32],
    timestamp: i64,
    payload: Value,
) -> Result<Vec<u8>, CoreError> {
    if !matches!(
        message_type,
        "video.request" | "video.start" | "video.frame" | "video.stop"
    ) {
        return Err(CoreError::InvalidMessage);
    }
    let sender = device_id_from_static_key(local_static_key);
    encode_envelope(message_type, message_id, &sender, timestamp, payload)
}

/// Serialize a bounded ecosys/1 text envelope for an authenticated sender.
///
/// The sender ID is derived internally from the local Noise static public key,
/// so callers cannot accidentally substitute a Bluetooth name or display ID.
pub fn encode_text_message(
    message_id: &str,
    local_static_key: &[u8; 32],
    timestamp: i64,
    text: &str,
) -> Result<Vec<u8>, CoreError> {
    let sender = device_id_from_static_key(local_static_key);
    encode_envelope(
        "text",
        message_id,
        &sender,
        timestamp,
        serde_json::json!({ "text": text }),
    )
}

/// Serialize a delivery receipt for one previously received text message.
pub fn encode_delivery_receipt(
    message_id: &str,
    local_static_key: &[u8; 32],
    timestamp: i64,
    received_message_id: &str,
) -> Result<Vec<u8>, CoreError> {
    let sender = device_id_from_static_key(local_static_key);
    encode_envelope(
        "receipt",
        message_id,
        &sender,
        timestamp,
        serde_json::json!({
            "receivedMessageId": received_message_id,
            "status": "delivered"
        }),
    )
}

/// Serialize a bounded `clipboard.set` envelope for an authenticated sender.
/// The sender ID is derived from the local Noise static public key and the
/// hash and byte count are computed here from the UTF-8 text.
pub fn encode_clipboard_set(
    message_id: &str,
    local_static_key: &[u8; 32],
    timestamp: i64,
    text: &str,
) -> Result<Vec<u8>, CoreError> {
    if text.is_empty() || text.chars().count() > MAX_CLIPBOARD_CHARS {
        return Err(CoreError::InvalidMessage);
    }
    let sender = device_id_from_static_key(local_static_key);
    encode_envelope(
        "clipboard.set",
        message_id,
        &sender,
        timestamp,
        serde_json::json!({
            "text": text,
            "format": CLIPBOARD_FORMAT_TEXT_PLAIN,
            "hash": clipboard_hash(text),
            "bytes": text.len(),
        }),
    )
}

/// Serialize a bounded `clipboard.state` envelope for an authenticated sender.
pub fn encode_clipboard_state(
    message_id: &str,
    local_static_key: &[u8; 32],
    timestamp: i64,
    enabled: bool,
    max_chars: u32,
) -> Result<Vec<u8>, CoreError> {
    let state = ClipboardState::new(enabled, max_chars)?;
    let sender = device_id_from_static_key(local_static_key);
    encode_envelope(
        "clipboard.state",
        message_id,
        &sender,
        timestamp,
        serde_json::json!({
            "enabled": state.enabled,
            "maxChars": state.max_chars,
        }),
    )
}

/// Encode a bounded `file.offer` using the local Noise keypair. The SHA-256
/// descriptor is signed with the device signing key derived from the local
/// Noise static private key and bound to the authenticated device ID.
pub fn encode_file_offer(
    message_id: &str,
    local_static_key: &[u8; 32],
    local_noise_private_key: &[u8; 32],
    timestamp: i64,
    offer: &FileOffer,
) -> Result<Vec<u8>, CoreError> {
    offer.validate()?;
    let sender = device_id_from_static_key(local_static_key);
    let (signer, signature) = crate::security::sign_file_descriptor(
        local_noise_private_key,
        &offer.transfer_id,
        &offer.file_name,
        offer.size,
        offer.chunks,
        &offer.sha256,
    )?;
    encode_envelope(
        "file.offer",
        message_id,
        &sender,
        timestamp,
        serde_json::json!({
            "transferId": offer.transfer_id,
            "fileName": offer.file_name,
            "size": offer.size,
            "chunks": offer.chunks,
            "sha256": offer.sha256,
            "signer": signer,
            "signature": signature,
        }),
    )
}

/// Official build claim embedded in a `device.announce` message. The
/// signature is issued by the release workflow with the project key; clients
/// verify it with the embedded project public key.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct OfficialBuildClaim {
    pub version: String,
    pub artifact_sha256: Option<String>,
    pub signature: String,
}

/// Encode the automatic post-authentication `device.announce` message. It
/// carries the device's Ed25519 signing key (bound to the Noise device ID),
/// whether the build is official and the project signature over that claim.
pub fn encode_device_announce(
    message_id: &str,
    local_static_key: &[u8; 32],
    local_noise_private_key: &[u8; 32],
    timestamp: i64,
    device_name: &str,
    platform: &str,
    official: Option<&OfficialBuildClaim>,
) -> Result<Vec<u8>, CoreError> {
    if device_name.is_empty() || device_name.len() > MAX_DEVICE_NAME_BYTES
        || platform.is_empty() || platform.len() > 16
        || device_name.chars().any(char::is_control) || platform.chars().any(char::is_control)
    {
        return Err(CoreError::InvalidMessage);
    }
    let sender = device_id_from_static_key(local_static_key);
    let (signing_key, binding) = crate::security::sign_device_announce(local_noise_private_key, &sender)?;
    let mut payload = serde_json::json!({
        "deviceName": device_name,
        "platform": platform,
        "signingKey": signing_key,
        "signingKeySignature": binding,
        "official": official.is_some(),
    });
    if let Some(claim) = official {
        if claim.version.is_empty() || claim.version.len() > 32
            || !crate::security::is_hex(&claim.signature, 64)
        {
            return Err(CoreError::InvalidMessage);
        }
        payload["officialVersion"] = serde_json::Value::String(claim.version.clone());
        payload["officialSignature"] = serde_json::Value::String(claim.signature.clone());
        if let Some(artifact) = &claim.artifact_sha256 {
            if !artifact.is_empty() && !crate::security::is_hex(artifact, 32) {
                return Err(CoreError::InvalidMessage);
            }
            payload["officialArtifactSha256"] = serde_json::Value::String(artifact.clone());
        }
    }
    encode_envelope("device.announce", message_id, &sender, timestamp, payload)
}

/// Encode the single consent response that accepts an offered file transfer.
pub fn encode_file_accept(
    message_id: &str,
    local_static_key: &[u8; 32],
    timestamp: i64,
    transfer_id: &str,
) -> Result<Vec<u8>, CoreError> {
    encode_file_response("file.accept", message_id, local_static_key, timestamp, transfer_id)
}

/// Encode the single response that declines an offered file transfer.
pub fn encode_file_reject(
    message_id: &str,
    local_static_key: &[u8; 32],
    timestamp: i64,
    transfer_id: &str,
) -> Result<Vec<u8>, CoreError> {
    encode_file_response("file.reject", message_id, local_static_key, timestamp, transfer_id)
}

fn encode_file_response(
    message_type: &str,
    message_id: &str,
    local_static_key: &[u8; 32],
    timestamp: i64,
    transfer_id: &str,
) -> Result<Vec<u8>, CoreError> {
    let sender = device_id_from_static_key(local_static_key);
    encode_envelope(
        message_type,
        message_id,
        &sender,
        timestamp,
        serde_json::json!({ "transferId": transfer_id }),
    )
}

/// Encode one bounded `file.chunk` message. Raw bytes are Base64-encoded with
/// the standard RFC 4648 alphabet and padding expected by the v1 validator.
pub fn encode_file_chunk(
    message_id: &str,
    local_static_key: &[u8; 32],
    timestamp: i64,
    transfer_id: &str,
    index: u32,
    data: &[u8],
) -> Result<Vec<u8>, CoreError> {
    if data.is_empty() || data.len() > MAX_FILE_CHUNK_BYTES || index > 4096 {
        return Err(CoreError::InvalidMessage);
    }
    let sender = device_id_from_static_key(local_static_key);
    encode_envelope(
        "file.chunk",
        message_id,
        &sender,
        timestamp,
        serde_json::json!({
            "transferId": transfer_id,
            "index": index,
            "data": base64_encode(data),
        }),
    )
}

/// Encode the final `file.complete` message carrying the offered digest.
pub fn encode_file_complete(
    message_id: &str,
    local_static_key: &[u8; 32],
    timestamp: i64,
    transfer_id: &str,
    sha256: &str,
) -> Result<Vec<u8>, CoreError> {
    let sender = device_id_from_static_key(local_static_key);
    encode_envelope(
        "file.complete",
        message_id,
        &sender,
        timestamp,
        serde_json::json!({
            "transferId": transfer_id,
            "sha256": sha256,
        }),
    )
}

/// Standard RFC 4648 Base64 with padding for file chunks.
fn base64_encode(input: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut output = String::with_capacity((input.len() + 2) / 3 * 4);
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

/// Serialize one bounded `file.*` control or data envelope for an
/// authenticated sender. The sender ID is derived from the local Noise static
/// public key and the payload is validated with the same rules as inbound
/// messages before it can be encrypted.
pub fn encode_file_message(
    message_type: &str,
    message_id: &str,
    local_static_key: &[u8; 32],
    timestamp: i64,
    payload: Value,
) -> Result<Vec<u8>, CoreError> {
    if !matches!(
        message_type,
        "file.offer"
            | "file.accept"
            | "file.reject"
            | "file.chunk"
            | "file.ack"
            | "file.finish"
            | "file.complete"
            | "file.cancel"
            | "file.error"
    ) {
        return Err(CoreError::InvalidMessage);
    }
    let sender = device_id_from_static_key(local_static_key);
    encode_envelope(message_type, message_id, &sender, timestamp, payload)
}

fn encode_envelope(
    message_type: &str,
    message_id: &str,
    sender: &str,
    timestamp: i64,
    payload: Value,
) -> Result<Vec<u8>, CoreError> {
    if !valid_identifier(message_id) || !valid_identifier(sender) || timestamp < 0 {
        return Err(CoreError::InvalidMessage);
    }
    let envelope = serde_json::json!({
        "protocol": PROTOCOL_V1,
        "type": message_type,
        "messageId": message_id,
        "sender": sender,
        "timestamp": timestamp,
        "payload": payload,
    });
    let encoded = serde_json::to_vec(&envelope).map_err(|_| CoreError::InvalidMessage)?;
    if encoded.len() > MAX_ENVELOPE_BYTES {
        return Err(CoreError::InvalidMessage);
    }
    // Reuse the inbound parser so outbound and inbound schema rules cannot drift.
    ValidatedMessage::parse(&encoded)?;
    Ok(encoded)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn envelope(kind: &str, payload: &str) -> Vec<u8> {
        format!(r#"{{"protocol":"ecosys/1","type":"{kind}","messageId":"m-1","sender":"device_1","timestamp":1770000000000,"payload":{payload}}}"#).into_bytes()
    }

    #[test]
    fn accepts_hello_text_and_delivery_receipt() {
        assert_eq!(ValidatedMessage::parse(&envelope("hello", r#"{"deviceName":"Laptop","platform":"windows","capabilities":["hello","text"]}"#)).unwrap().kind, MessageKind::Hello);
        assert_eq!(ValidatedMessage::parse(&envelope("text", r#"{"text":"Hallo\nWelt 👋"}"#)).unwrap().kind, MessageKind::Text);
        assert_eq!(ValidatedMessage::parse(&envelope("receipt", r#"{"receivedMessageId":"m-1","status":"delivered"}"#)).unwrap().kind, MessageKind::Receipt);
    }

    #[test]
    fn rejects_missing_or_wrong_envelope_fields() {
        assert!(ValidatedMessage::parse(br#"{"protocol":"ecosys/1","type":"ping","messageId":"m","sender":"d","timestamp":1}"#).is_err());
        assert!(ValidatedMessage::parse(&envelope("unknown", "{}")).is_err());
        assert!(ValidatedMessage::parse(&envelope("ping", "[]")).is_err());
        assert!(ValidatedMessage::parse(&envelope("ping", "{}")).is_ok());
    }

    #[test]
    fn rejects_invalid_ids_timestamps_and_protocol_versions() {
        let bad = br#"{"protocol":"ecosys/2","type":"ping","messageId":"m","sender":"d","timestamp":1,"payload":{}}"#;
        assert!(ValidatedMessage::parse(bad).is_err());
        let bad = br#"{"protocol":"ecosys/1","type":"ping","messageId":"m","sender":"d","timestamp":-1,"payload":{}}"#;
        assert!(ValidatedMessage::parse(bad).is_err());
    }

    #[test]
    fn enforces_text_and_capability_bounds() {
        let huge = format!(r#"{{"protocol":"ecosys/1","type":"text","messageId":"m","sender":"d","timestamp":1,"payload":{{"text":"{}"}}}}"#, "x".repeat(MAX_TEXT_BYTES + 1));
        assert!(ValidatedMessage::parse(huge.as_bytes()).is_err());
        let many = format!(r#"{{"protocol":"ecosys/1","type":"hello","messageId":"m","sender":"d","timestamp":1,"payload":{{"deviceName":"Phone","platform":"ios","capabilities":[{}]}}}}"#, (0..=MAX_CAPABILITIES).map(|_| r#""text""#).collect::<Vec<_>>().join(","));
        assert!(ValidatedMessage::parse(many.as_bytes()).is_err());
    }

    fn signed_offer_fields(transfer_id: &str, file_name: &str, size: u64, chunks: u32, digest: &str) -> String {
        let (signer, signature) = crate::security::sign_file_descriptor(
            &[9u8; 32], transfer_id, file_name, size, chunks, digest,
        ).unwrap();
        format!("\"signer\":\"{signer}\",\"signature\":\"{signature}\"")
    }

    #[test]
    fn validates_bounded_file_transfer_envelopes() {
        let digest = "a".repeat(64);
        let signed = signed_offer_fields("transfer-1", "photo.jpg", 32768, 1, &digest);
        let start = format!("{{\"protocol\":\"ecosys/1\",\"type\":\"file.start\",\"messageId\":\"m\",\"sender\":\"d\",\"timestamp\":1,\"payload\":{{\"transferId\":\"transfer-1\",\"fileName\":\"photo.jpg\",\"size\":32768,\"chunks\":1,\"sha256\":\"{digest}\",{signed}}}}}");
        assert_eq!(ValidatedMessage::parse(start.as_bytes()).unwrap().kind, MessageKind::FileOffer);
        let unsigned = br#"{"protocol":"ecosys/1","type":"file.offer","messageId":"m","sender":"d","timestamp":1,"payload":{"transferId":"transfer-1","fileName":"photo.jpg","size":32768,"chunks":1,"sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}"#;
        assert!(ValidatedMessage::parse(unsigned).is_err());

        let chunk = br#"{"protocol":"ecosys/1","type":"file.chunk","messageId":"m2","sender":"d","timestamp":2,"payload":{"transferId":"transfer-1","index":0,"data":"AQID"}}"#;
        assert_eq!(ValidatedMessage::parse(chunk).unwrap().kind, MessageKind::FileChunk);

        let unsafe_name = br#"{"protocol":"ecosys/1","type":"file.start","messageId":"m","sender":"d","timestamp":1,"payload":{"transferId":"transfer-1","fileName":"../photo.jpg","size":0,"chunks":0,"sha256":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}}"#;
        assert!(ValidatedMessage::parse(unsafe_name).is_err());

        let wrong_count = br#"{"protocol":"ecosys/1","type":"file.start","messageId":"m","sender":"d","timestamp":1,"payload":{"transferId":"transfer-1","fileName":"photo.jpg","size":32769,"chunks":1,"sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}"#;
        assert!(ValidatedMessage::parse(wrong_count).is_err());

        let malformed_chunk = br#"{"protocol":"ecosys/1","type":"file.chunk","messageId":"m2","sender":"d","timestamp":2,"payload":{"transferId":"transfer-1","index":0,"data":"not base64!"}}"#;
        assert!(ValidatedMessage::parse(malformed_chunk).is_err());
    }

    #[test]
    fn sender_is_bound_to_the_authenticated_noise_static_key() {
        let key = [7u8; 32];
        let sender = device_id_from_static_key(&key);
        let valid = format!(
            r#"{{"protocol":"ecosys/1","type":"ping","messageId":"m","sender":"{sender}","timestamp":1,"payload":{{}}}}"#
        );
        assert!(ValidatedMessage::parse_for_peer(valid.as_bytes(), &key).is_ok());
        let forged = envelope("ping", "{}");
        assert!(ValidatedMessage::parse_for_peer(&forged, &key).is_err());
        assert_ne!(device_id_from_static_key(&key), device_id_from_static_key(&[8u8; 32]));
    }

    #[test]
    fn rejects_duplicate_message_ids_and_evicts_oldest_with_a_bounded_window() {
        let mut guard = MessageReplayGuard::default();
        let first = ValidatedMessage::parse(&envelope("ping", "{}")).unwrap();
        assert!(guard.accept(&first).is_ok());
        assert!(guard.accept(&first).is_err());

        for index in 0..MAX_RECENT_MESSAGE_IDS {
            let raw = format!(
                r#"{{"protocol":"ecosys/1","type":"ping","messageId":"window-{index}","sender":"device_1","timestamp":1,"payload":{{}}}}"#
            );
            let parsed = ValidatedMessage::parse(raw.as_bytes()).unwrap();
            assert!(guard.accept(&parsed).is_ok());
        }
        assert!(guard.accept(&first).is_ok());
        assert!(guard.seen.len() <= MAX_RECENT_MESSAGE_IDS);
    }

    #[test]
    fn outbound_text_and_receipt_envelopes_round_trip_through_inbound_validator() {
        let local_key = [7u8; 32];
        let expected_sender = device_id_from_static_key(&local_key);
        let text = encode_text_message("out-1", &local_key, 1770000000000, "Hallo\nWelt 👋").unwrap();
        let parsed_text = ValidatedMessage::parse(&text).unwrap();
        assert_eq!(parsed_text.kind, MessageKind::Text);
        assert_eq!(parsed_text.message_id, "out-1");
        assert_eq!(parsed_text.sender, expected_sender);
        assert_eq!(parsed_text.payload["text"], "Hallo\nWelt 👋");

        let receipt = encode_delivery_receipt("out-2", &local_key, 1770000000001, "in-9").unwrap();
        let parsed_receipt = ValidatedMessage::parse(&receipt).unwrap();
        assert_eq!(parsed_receipt.kind, MessageKind::Receipt);
        assert_eq!(parsed_receipt.payload["receivedMessageId"], "in-9");
        assert_eq!(parsed_receipt.payload["status"], "delivered");
    }

    #[test]
    fn outbound_encoders_reject_invalid_metadata_and_oversized_text() {
        let local_key = [8u8; 32];
        assert!(encode_text_message("bad id", &local_key, 1, "hi").is_err());
        assert!(encode_text_message("out-1", &local_key, -1, "hi").is_err());
        assert!(encode_text_message("out-1", &local_key, 1, &"x".repeat(MAX_TEXT_BYTES + 1)).is_err());
        assert!(encode_delivery_receipt("out-2", &local_key, 1, "bad id").is_err());
    }

    #[test]
    fn clipboard_hash_matches_the_documented_prefix() {
        assert_eq!(clipboard_hash("hallo"), "sha256:d3751d33f9cd5049");
        assert_eq!(clipboard_hash("grün"), "sha256:fe263064ba02eaea");
    }

    #[test]
    fn clipboard_encoders_round_trip_through_the_inbound_validator() {
        let key = [11u8; 32];
        let text = "Grüße aus 漢字 👋\nline two";
        let encoded = encode_clipboard_set("clip-1", &key, 1770000000000, text).unwrap();
        let parsed = ValidatedMessage::parse(&encoded).unwrap();
        assert_eq!(parsed.kind, MessageKind::ClipboardSet);
        assert_eq!(parsed.sender, device_id_from_static_key(&key));
        assert_eq!(parsed.payload["text"], text);
        assert_eq!(parsed.payload["format"], "text/plain");
        assert_eq!(parsed.payload["hash"], clipboard_hash(text));
        assert_eq!(parsed.payload["bytes"], text.len());
        assert!(text.chars().count() < text.len());

        let state = encode_clipboard_state("clip-2", &key, 1770000000001, true, MAX_CLIPBOARD_CHARS as u32).unwrap();
        let parsed_state = ValidatedMessage::parse(&state).unwrap();
        assert_eq!(parsed_state.kind, MessageKind::ClipboardState);
        assert_eq!(parsed_state.sender, device_id_from_static_key(&key));
        assert_eq!(parsed_state.payload["enabled"], true);
        assert_eq!(parsed_state.payload["maxChars"], MAX_CLIPBOARD_CHARS);
        assert_eq!(ClipboardState::from_payload(&parsed_state.payload).unwrap(), ClipboardState { enabled: true, max_chars: MAX_CLIPBOARD_CHARS as u32 });
    }

    #[test]
    fn validates_clipboard_set_hash_bytes_and_size() {
        let hash = clipboard_hash("hallo");
        let valid = format!(
            r#"{{"protocol":"ecosys/1","type":"clipboard.set","messageId":"c-1","sender":"device_1","timestamp":1,"payload":{{"text":"hallo","format":"text/plain","hash":"{hash}","bytes":5}}}}"#
        );
        assert_eq!(ValidatedMessage::parse(valid.as_bytes()).unwrap().kind, MessageKind::ClipboardSet);

        let bad_hash = format!(
            r#"{{"protocol":"ecosys/1","type":"clipboard.set","messageId":"c-1","sender":"device_1","timestamp":1,"payload":{{"text":"hallo","format":"text/plain","hash":"sha256:0000000000000000","bytes":5}}}}"#
        );
        assert!(ValidatedMessage::parse(bad_hash.as_bytes()).is_err());
        let upper = format!(
            r#"{{"protocol":"ecosys/1","type":"clipboard.set","messageId":"c-1","sender":"device_1","timestamp":1,"payload":{{"text":"hallo","format":"text/plain","hash":"{}","bytes":5}}}}"#,
            hash.to_uppercase().replace("SHA256:", "sha256:")
        );
        assert!(ValidatedMessage::parse(upper.as_bytes()).is_err());
        let bad_bytes = format!(
            r#"{{"protocol":"ecosys/1","type":"clipboard.set","messageId":"c-1","sender":"device_1","timestamp":1,"payload":{{"text":"hallo","format":"text/plain","hash":"{hash}","bytes":6}}}}"#
        );
        assert!(ValidatedMessage::parse(bad_bytes.as_bytes()).is_err());
        let negative_bytes = format!(
            r#"{{"protocol":"ecosys/1","type":"clipboard.set","messageId":"c-1","sender":"device_1","timestamp":1,"payload":{{"text":"hallo","format":"text/plain","hash":"{hash}","bytes":-1}}}}"#
        );
        assert!(ValidatedMessage::parse(negative_bytes.as_bytes()).is_err());
        let empty_text = format!(
            r#"{{"protocol":"ecosys/1","type":"clipboard.set","messageId":"c-1","sender":"device_1","timestamp":1,"payload":{{"text":"","format":"text/plain","hash":"{}","bytes":0}}}}"#,
            clipboard_hash("")
        );
        assert!(ValidatedMessage::parse(empty_text.as_bytes()).is_err());
        let mut missing_format = serde_json::json!({
            "protocol": PROTOCOL_V1, "type": "clipboard.set", "messageId": "c-1",
            "sender": "device_1", "timestamp": 1,
            "payload": {"text": "hallo", "hash": hash, "bytes": 5}
        });
        assert!(ValidatedMessage::parse(&serde_json::to_vec(&missing_format).unwrap()).is_err());
        missing_format["payload"]["format"] = serde_json::json!("text/plain");
        assert!(ValidatedMessage::parse(&serde_json::to_vec(&missing_format).unwrap()).is_ok());
    }

    #[test]
    fn unknown_clipboard_formats_remain_valid_for_forward_compatible_ignoring() {
        let hash = clipboard_hash("hallo");
        let unknown = format!(
            r#"{{"protocol":"ecosys/1","type":"clipboard.set","messageId":"c-1","sender":"device_1","timestamp":1,"payload":{{"text":"hallo","format":"application/x-custom","hash":"{hash}","bytes":5}}}}"#
        );
        assert_eq!(ValidatedMessage::parse(unknown.as_bytes()).unwrap().kind, MessageKind::ClipboardSet);
        let bad_format = format!(
            r#"{{"protocol":"ecosys/1","type":"clipboard.set","messageId":"c-1","sender":"device_1","timestamp":1,"payload":{{"text":"hallo","format":"text\u0007plain","hash":"{hash}","bytes":5}}}}"#
        );
        assert!(ValidatedMessage::parse(bad_format.as_bytes()).is_err());
        let long_format = format!(
            r#"{{"protocol":"ecosys/1","type":"clipboard.set","messageId":"c-1","sender":"device_1","timestamp":1,"payload":{{"text":"hallo","format":"{}","hash":"{hash}","bytes":5}}}}"#,
            "a".repeat(MAX_CLIPBOARD_FORMAT_BYTES + 1)
        );
        assert!(ValidatedMessage::parse(long_format.as_bytes()).is_err());
    }

    #[test]
    fn validates_clipboard_state_bounds_and_types() {
        assert!(ValidatedMessage::parse(&envelope("clipboard.state", r#"{"enabled":true,"maxChars":65536}"#)).is_ok());
        assert!(ValidatedMessage::parse(&envelope("clipboard.state", r#"{"enabled":false,"maxChars":0}"#)).is_ok());
        assert!(ValidatedMessage::parse(&envelope("clipboard.state", r#"{"enabled":true,"maxChars":65537}"#)).is_err());
        assert!(ValidatedMessage::parse(&envelope("clipboard.state", r#"{"enabled":true,"maxChars":-1}"#)).is_err());
        assert!(ValidatedMessage::parse(&envelope("clipboard.state", r#"{"enabled":1,"maxChars":10}"#)).is_err());
        assert!(ValidatedMessage::parse(&envelope("clipboard.state", r#"{"maxChars":10}"#)).is_err());
        assert!(ValidatedMessage::parse(&envelope("clipboard.state", r#"{"enabled":true}"#)).is_err());
        assert!(ClipboardState::new(true, MAX_CLIPBOARD_CHARS as u32 + 1).is_err());
    }

    #[test]
    fn clipboard_encoders_enforce_char_and_envelope_limits() {
        let key = [12u8; 32];
        assert!(encode_clipboard_set("c", &key, 1, "").is_err());
        assert!(encode_clipboard_set("c", &key, 1, &"x".repeat(MAX_CLIPBOARD_CHARS)).is_err());
        assert!(encode_clipboard_set("c", &key, 1, &"x".repeat(MAX_CLIPBOARD_CHARS + 1)).is_err());
        assert!(encode_clipboard_set("c", &key, 1, &"界".repeat(21_000)).is_err());
        assert!(encode_clipboard_set("bad id", &key, 1, "hallo").is_err());
        assert!(encode_clipboard_set("c", &key, -1, "hallo").is_err());
        assert!(encode_clipboard_state("c", &key, 1, true, MAX_CLIPBOARD_CHARS as u32 + 1).is_err());
        assert!(encode_clipboard_state("bad id", &key, 1, true, 10).is_err());
        assert!(encode_clipboard_state("c", &key, -1, true, 10).is_err());
    }

    #[test]
    fn base64_encoder_matches_rfc4648_vectors() {
        assert_eq!(base64_encode(b""), "");
        assert_eq!(base64_encode(b"f"), "Zg==");
        assert_eq!(base64_encode(b"fo"), "Zm8=");
        assert_eq!(base64_encode(b"foo"), "Zm9v");
        assert_eq!(base64_encode(b"foob"), "Zm9vYg==");
        assert_eq!(base64_encode(b"fooba"), "Zm9vYmE=");
        assert_eq!(base64_encode(b"foobar"), "Zm9vYmFy");
    }

    #[test]
    fn file_encoders_round_trip_through_the_inbound_validator() {
        use sha2::{Digest as _, Sha256};
        let key = [9u8; 32];
        let data = vec![1u8, 2, 3];
        let digest = Sha256::digest(&data).iter().map(|b| format!("{b:02x}")).collect::<String>();
        let offer = FileOffer {
            transfer_id: "t-1".into(),
            file_name: "foto.jpg".into(),
            size: data.len() as u64,
            chunks: 1,
            sha256: digest.clone(),
        };

        let start = encode_file_offer("m1", &key, &key, 1, &offer).unwrap();
        let parsed = ValidatedMessage::parse(&start).unwrap();
        assert_eq!(parsed.kind, MessageKind::FileOffer);
        assert_eq!(parsed.sender, device_id_from_static_key(&key));
        assert_eq!(parsed.payload["transferId"], "t-1");
        assert_eq!(parsed.payload["fileName"], "foto.jpg");
        assert_eq!(parsed.payload["size"], 3);
        assert_eq!(parsed.payload["chunks"], 1);
        assert_eq!(parsed.payload["sha256"], digest);

        let accept = encode_file_accept("m2", &key, 2, "t-1").unwrap();
        assert_eq!(ValidatedMessage::parse(&accept).unwrap().kind, MessageKind::FileAccept);
        let reject = encode_file_reject("m3", &key, 3, "t-1").unwrap();
        assert_eq!(ValidatedMessage::parse(&reject).unwrap().kind, MessageKind::FileReject);

        let chunk = encode_file_chunk("m4", &key, 4, "t-1", 0, &data).unwrap();
        let parsed_chunk = ValidatedMessage::parse(&chunk).unwrap();
        assert_eq!(parsed_chunk.kind, MessageKind::FileChunk);
        assert_eq!(parsed_chunk.payload["index"], 0);
        assert_eq!(parsed_chunk.payload["data"], "AQID");

        let complete = encode_file_complete("m5", &key, 5, "t-1", &digest).unwrap();
        assert_eq!(ValidatedMessage::parse(&complete).unwrap().kind, MessageKind::FileComplete);
    }

    #[test]
    fn file_encoders_reject_invalid_offers_and_chunks() {
        let key = [9u8; 32];
        let empty_digest = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
        let mut offer = FileOffer {
            transfer_id: "t-1".into(),
            file_name: "foto.jpg".into(),
            size: 0,
            chunks: 0,
            sha256: empty_digest.into(),
        };
        assert!(encode_file_offer("m", &key, &key, 1, &offer).is_ok());
        offer.file_name = "../foto.jpg".into();
        assert!(encode_file_offer("m", &key, &key, 1, &offer).is_err());

        assert!(encode_file_chunk("m", &key, 1, "t-1", 0, &[]).is_err());
        assert!(encode_file_chunk("m", &key, 1, "t-1", 0, &vec![7u8; MAX_FILE_CHUNK_BYTES + 1]).is_err());
        assert!(encode_file_chunk("m", &key, 1, "bad id", 0, &[1]).is_err());
        assert!(encode_file_accept("m", &key, 1, "bad id").is_err());
        assert!(encode_file_complete("m", &key, 1, "t-1", "not-a-digest").is_err());
        let valid = FileOffer {
            transfer_id: "t-1".into(),
            file_name: "a.txt".into(),
            size: 0,
            chunks: 0,
            sha256: empty_digest.into(),
        };
        assert!(encode_file_offer("bad id", &key, &key, 1, &valid).is_err());
    }

    #[test]
    fn permits_multiline_text_but_rejects_other_control_characters_and_bad_receipts() {
        assert!(ValidatedMessage::parse(&envelope("text", r#"{"text":"line one\nline two\tindented"}"#)).is_ok());
        assert!(ValidatedMessage::parse(&envelope("text", r#"{"text":"bad\rtext"}"#)).is_err());
        assert!(ValidatedMessage::parse(&envelope("receipt", r#"{"receivedMessageId":"m","status":"read"}"#)).is_err());
    }

    #[test]
    fn validates_new_file_protocol_messages_and_legacy_aliases() {
        let digest = "a".repeat(64);
        let signed = signed_offer_fields("transfer-1", "photo.jpg", 32768, 1, &digest);
        let payload = format!("{{\"transferId\":\"transfer-1\",\"fileName\":\"photo.jpg\",\"size\":32768,\"chunks\":1,\"sha256\":\"{digest}\",{signed}}}");
        let offer = envelope("file.offer", &payload);
        assert_eq!(ValidatedMessage::parse(&offer).unwrap().kind, MessageKind::FileOffer);
        let legacy_start = envelope("file.start", &payload);
        assert_eq!(ValidatedMessage::parse(&legacy_start).unwrap().kind, MessageKind::FileOffer);

        let accept = envelope("file.accept", r#"{"transferId":"transfer-1"}"#);
        assert_eq!(ValidatedMessage::parse(&accept).unwrap().kind, MessageKind::FileAccept);
        let ack = envelope("file.ack", r#"{"transferId":"transfer-1","index":0}"#);
        assert_eq!(ValidatedMessage::parse(&ack).unwrap().kind, MessageKind::FileAck);
        let finish = envelope(
            "file.finish",
            r#"{"transferId":"transfer-1","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}"#,
        );
        assert_eq!(ValidatedMessage::parse(&finish).unwrap().kind, MessageKind::FileFinish);
        let complete = envelope(
            "file.complete",
            r#"{"transferId":"transfer-1","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}"#,
        );
        assert_eq!(ValidatedMessage::parse(&complete).unwrap().kind, MessageKind::FileComplete);
        let cancel = envelope("file.cancel", r#"{"transferId":"transfer-1"}"#);
        assert_eq!(ValidatedMessage::parse(&cancel).unwrap().kind, MessageKind::FileCancel);
        let reject = envelope("file.reject", r#"{"transferId":"transfer-1"}"#);
        assert_eq!(ValidatedMessage::parse(&reject).unwrap().kind, MessageKind::FileReject);
        let error = envelope("file.error", r#"{"transferId":"transfer-1","code":"hash_mismatch","message":"digest mismatch"}"#);
        assert_eq!(ValidatedMessage::parse(&error).unwrap().kind, MessageKind::FileError);
    }

    #[test]
    fn rejects_malformed_file_control_messages() {
        assert!(ValidatedMessage::parse(&envelope("file.ack", r#"{"transferId":"transfer-1"}"#)).is_err());
        assert!(ValidatedMessage::parse(&envelope("file.ack", r#"{"transferId":"transfer-1","index":3200}"#)).is_err());
        assert!(ValidatedMessage::parse(&envelope("file.error", r#"{"transferId":"transfer-1","code":"unknown"}"#)).is_err());
        assert!(ValidatedMessage::parse(&envelope("file.error", r#"{"transferId":"transfer-1","code":"busy","message":7}"#)).is_err());
        let bad_control = format!(r#"{{"transferId":"transfer-1","code":"busy","message":"bad\u0007"}}"#);
        assert!(ValidatedMessage::parse(&envelope("file.error", &bad_control)).is_err());
        assert!(ValidatedMessage::parse(&envelope("file.cancel", r#"{"transferId":"../bad"}"#)).is_err());
        assert!(ValidatedMessage::parse(&envelope("file.finish", r#"{"transferId":"transfer-1","sha256":"nothex"}"#)).is_err());
        let too_many_chunks = envelope(
            "file.offer",
            r#"{"transferId":"transfer-1","fileName":"photo.jpg","size":104857600,"chunks":3201,"sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}"#,
        );
        assert!(ValidatedMessage::parse(&too_many_chunks).is_err());
    }

    #[test]
    fn outbound_file_encoder_derives_sender_and_round_trips_through_validator() {
        let local_key = [9u8; 32];
        let expected_sender = device_id_from_static_key(&local_key);
        let digest = "a".repeat(64);
        let (signer, signature) = crate::security::sign_file_descriptor(
            &local_key, "transfer-1", "photo.jpg", 32768, 1, &digest,
        ).unwrap();
        let offer = encode_file_message(
            "file.offer",
            "f-1",
            &local_key,
            1770000000000,
            serde_json::json!({
                "transferId": "transfer-1",
                "fileName": "photo.jpg",
                "size": 32768,
                "chunks": 1,
                "sha256": digest,
                "signer": signer,
                "signature": signature
            }),
        )
        .unwrap();
        let parsed = ValidatedMessage::parse(&offer).unwrap();
        assert_eq!(parsed.kind, MessageKind::FileOffer);
        assert_eq!(parsed.sender, expected_sender);

        let chunk = encode_file_message(
            "file.chunk",
            "f-2",
            &local_key,
            1770000000001,
            serde_json::json!({"transferId": "transfer-1", "index": 0, "data": "AQID"}),
        )
        .unwrap();
        assert_eq!(ValidatedMessage::parse(&chunk).unwrap().kind, MessageKind::FileChunk);

        let reject = encode_file_message(
            "file.reject",
            "f-6",
            &local_key,
            1770000000002,
            serde_json::json!({"transferId": "transfer-1"}),
        )
        .unwrap();
        assert_eq!(ValidatedMessage::parse(&reject).unwrap().kind, MessageKind::FileReject);

        assert!(encode_file_message("file.unknown", "f-3", &local_key, 1, serde_json::json!({})).is_err());
        assert!(encode_file_message("file.error", "f-4", &local_key, 1, serde_json::json!({"transferId": "transfer-1", "code": "nope"})).is_err());
        assert!(encode_text_message("f-5", &local_key, 1, &"x".repeat(MAX_TEXT_BYTES + 1)).is_err());
    }
    #[test]
    fn validates_bounded_video_messages() {
        let request = br#"{"protocol":"ecosys/1","type":"video.request","messageId":"m","sender":"d","timestamp":1,"payload":{"active":true}}"#;
        assert_eq!(ValidatedMessage::parse(request).unwrap().kind, MessageKind::VideoRequest);
        let start = br#"{"protocol":"ecosys/1","type":"video.start","messageId":"m","sender":"d","timestamp":1,"payload":{"streamId":"v-1","codec":"h264","width":1280,"height":720,"fps":15}}"#;
        assert_eq!(ValidatedMessage::parse(start).unwrap().kind, MessageKind::VideoStart);
        let frame = br#"{"protocol":"ecosys/1","type":"video.frame","messageId":"m","sender":"d","timestamp":1,"payload":{"streamId":"v-1","frameId":0,"chunkIndex":0,"chunkCount":1,"keyframe":true,"timestampMs":10,"data":"AQID"}}"#;
        assert_eq!(ValidatedMessage::parse(frame).unwrap().kind, MessageKind::VideoFrame);
        let stop = br#"{"protocol":"ecosys/1","type":"video.stop","messageId":"m","sender":"d","timestamp":1,"payload":{"streamId":"v-1"}}"#;
        assert_eq!(ValidatedMessage::parse(stop).unwrap().kind, MessageKind::VideoStop);

        let bad_codec = br#"{"protocol":"ecosys/1","type":"video.start","messageId":"m","sender":"d","timestamp":1,"payload":{"streamId":"v-1","codec":"vp9","width":1280,"height":720,"fps":15}}"#;
        assert!(ValidatedMessage::parse(bad_codec).is_err());
        let bad_chunk = br#"{"protocol":"ecosys/1","type":"video.frame","messageId":"m","sender":"d","timestamp":1,"payload":{"streamId":"v-1","frameId":0,"chunkIndex":1,"chunkCount":1,"keyframe":false,"timestampMs":10,"data":"AQID"}}"#;
        assert!(ValidatedMessage::parse(bad_chunk).is_err());
        let bad_data = br#"{"protocol":"ecosys/1","type":"video.frame","messageId":"m","sender":"d","timestamp":1,"payload":{"streamId":"v-1","frameId":0,"chunkIndex":0,"chunkCount":1,"keyframe":false,"timestampMs":10,"data":"not base64!"}}"#;
        assert!(ValidatedMessage::parse(bad_data).is_err());
    }

    #[test]
    fn encodes_video_messages_with_peer_bound_sender() {
        let key = [9u8; 32];
        let encoded = encode_video_message(
            "video.request",
            "m-v1",
            &key,
            1,
            serde_json::json!({ "active": true }),
        )
        .unwrap();
        let parsed = ValidatedMessage::parse_for_peer(&encoded, &key).unwrap();
        assert_eq!(parsed.kind, MessageKind::VideoRequest);
        assert!(encode_video_message("video.bad", "m", &key, 1, serde_json::json!({})).is_err());
    }

}
