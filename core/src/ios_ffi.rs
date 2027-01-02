//! Narrow C ABI for the iOS Swift shell.
//!
//! The platform owns persistence and UI. This module owns the Noise protocol
//! state machine and never exposes plaintext before authenticated decryption.

use std::{
    panic::{catch_unwind, AssertUnwindSafe},
    ptr,
    slice,
};

use zeroize::{Zeroize, Zeroizing};

use crate::{
    ble_fragment::{BleFrameReassembler, BleFrameWriter},
    file_transfer::{ChunkDisposition, FileOffer, FileTransferReceiver},
    generate_static_keypair,
    message::{
        device_id_from_static_key, encode_clipboard_set, encode_clipboard_state,
        encode_delivery_receipt, encode_device_announce,
        encode_file_accept, encode_file_chunk, encode_file_complete, encode_file_message,
        encode_file_offer, encode_file_reject, encode_text_message, encode_video_message,
        OfficialBuildClaim,
    },
    noise::{HandshakeRole, NoiseHandshake, PendingSession},
    security,
    session::SecureSession,
    CoreError, InMemoryTrustStore,
};

const OK: i32 = 0;
const INVALID_ARGUMENT: i32 = 1;
const CORE_FAILURE: i32 = 2;
const PANIC: i32 = 3;
const MAX_PINNED_KEYS: usize = 128;

#[repr(C)]
pub struct EcosysIOSBuffer {
    pub data: *mut u8,
    pub len: usize,
}

impl Default for EcosysIOSBuffer {
    fn default() -> Self {
        Self {
            data: ptr::null_mut(),
            len: 0,
        }
    }
}

pub struct EcosysIOSHandshake {
    inner: NoiseHandshake,
}

pub struct EcosysIOSPending {
    inner: PendingSession,
}

pub struct EcosysIOSSession {
    inner: SecureSession,
}

pub struct EcosysIOSFileReceiver {
    inner: FileTransferReceiver,
}

pub struct EcosysIOSBleWriter {
    inner: BleFrameWriter,
}

pub struct EcosysIOSBleReassembler {
    inner: BleFrameReassembler,
}

fn status<F>(operation: F) -> i32
where
    F: FnOnce() -> Result<(), i32>,
{
    match catch_unwind(AssertUnwindSafe(operation)) {
        Ok(Ok(())) => OK,
        Ok(Err(code)) => code,
        Err(_) => PANIC,
    }
}

unsafe fn input<'a>(data: *const u8, len: usize) -> Result<&'a [u8], i32> {
    if len == 0 {
        return Ok(&[]);
    }
    if data.is_null() {
        return Err(INVALID_ARGUMENT);
    }
    Ok(slice::from_raw_parts(data, len))
}

fn into_buffer(bytes: Vec<u8>) -> EcosysIOSBuffer {
    if bytes.is_empty() {
        return EcosysIOSBuffer::default();
    }
    let boxed = bytes.into_boxed_slice();
    let len = boxed.len();
    let data = Box::into_raw(boxed) as *mut u8;
    EcosysIOSBuffer { data, len }
}

fn core_status<T>(result: Result<T, CoreError>) -> Result<T, i32> {
    result.map_err(|_| CORE_FAILURE)
}

/// ABI version for Swift/C compatibility checks.
#[no_mangle]
pub extern "C" fn ecosys_ios_abi_version() -> u32 {
    2
}

/// Generate a long-term Noise identity. The caller must persist the private
/// key in Keychain immediately and zeroize its temporary copy.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_identity_generate(
    public_key_out: *mut u8,
    private_key_out: *mut u8,
) -> i32 {
    status(|| unsafe {
        if public_key_out.is_null() || private_key_out.is_null() {
            return Err(INVALID_ARGUMENT);
        }
        let identity = core_status(generate_static_keypair())?;
        ptr::copy_nonoverlapping(identity.public_key().as_ptr(), public_key_out, 32);
        ptr::copy_nonoverlapping(identity.private_key().as_ptr(), private_key_out, 32);
        Ok(())
    })
}

/// Create a handshake. role=0 is initiator; role=1 is responder.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_handshake_new(
    role: u32,
    private_key: *const u8,
    private_key_len: usize,
) -> *mut EcosysIOSHandshake {
    match catch_unwind(AssertUnwindSafe(|| unsafe {
        if private_key_len != 32 || private_key.is_null() || role > 1 {
            return None;
        }
        let mut key = Zeroizing::new([0u8; 32]);
        key.copy_from_slice(input(private_key, private_key_len).ok()?);
        let role = if role == 0 {
            HandshakeRole::Initiator
        } else {
            HandshakeRole::Responder
        };
        let inner = NoiseHandshake::new(role, &key).ok()?;
        Some(Box::into_raw(Box::new(EcosysIOSHandshake { inner })))
    })) {
        Ok(Some(handle)) => handle,
        _ => ptr::null_mut(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_handshake_is_finished(
    handle: *const EcosysIOSHandshake,
) -> u8 {
    catch_unwind(AssertUnwindSafe(|| unsafe {
        handle.as_ref().map(|value| value.inner.is_finished() as u8).unwrap_or(0)
    }))
    .unwrap_or(0)
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_handshake_write(
    handle: *mut EcosysIOSHandshake,
    payload: *const u8,
    payload_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() || output.is_null() {
            return Err(INVALID_ARGUMENT);
        }
        *output = EcosysIOSBuffer::default();
        let payload = input(payload, payload_len)?;
        let result = core_status((*handle).inner.write_message(payload))?;
        *output = into_buffer(result);
        Ok(())
    })
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_handshake_read(
    handle: *mut EcosysIOSHandshake,
    message: *const u8,
    message_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() || output.is_null() {
            return Err(INVALID_ARGUMENT);
        }
        *output = EcosysIOSBuffer::default();
        let message = input(message, message_len)?;
        let result = core_status((*handle).inner.read_message(message))?;
        *output = into_buffer(result);
        Ok(())
    })
}

/// Consumes the handshake handle whether finish succeeds or fails.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_handshake_finish(
    handle: *mut EcosysIOSHandshake,
    pending_out: *mut *mut EcosysIOSPending,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() || pending_out.is_null() {
            return Err(INVALID_ARGUMENT);
        }
        *pending_out = ptr::null_mut();
        let boxed = Box::from_raw(handle);
        let pending = core_status(boxed.inner.finish())?;
        *pending_out = Box::into_raw(Box::new(EcosysIOSPending { inner: pending }));
        Ok(())
    })
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_handshake_free(handle: *mut EcosysIOSHandshake) {
    if !handle.is_null() {
        drop(Box::from_raw(handle));
    }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_pending_remote_static(
    handle: *const EcosysIOSPending,
    output: *mut u8,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() || output.is_null() {
            return Err(INVALID_ARGUMENT);
        }
        ptr::copy_nonoverlapping((*handle).inner.remote_static_key().as_ptr(), output, 32);
        Ok(())
    })
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_pending_pairing_code(
    handle: *const EcosysIOSPending,
    output: *mut u32,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() || output.is_null() {
            return Err(INVALID_ARGUMENT);
        }
        *output = (*handle).inner.pairing_code().value();
        Ok(())
    })
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_pending_send_confirmation(
    handle: *mut EcosysIOSPending,
    local_confirmed: u8,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() || output.is_null() || local_confirmed > 1 {
            return Err(INVALID_ARGUMENT);
        }
        *output = EcosysIOSBuffer::default();
        let bytes = core_status((*handle).inner.send_pair_confirmation(local_confirmed == 1))?;
        *output = into_buffer(bytes);
        Ok(())
    })
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_pending_send_rejection(
    handle: *mut EcosysIOSPending,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() || output.is_null() {
            return Err(INVALID_ARGUMENT);
        }
        *output = EcosysIOSBuffer::default();
        let bytes = core_status((*handle).inner.send_pair_rejection())?;
        *output = into_buffer(bytes);
        Ok(())
    })
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_pending_receive_confirmation(
    handle: *mut EcosysIOSPending,
    message: *const u8,
    message_len: usize,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() {
            return Err(INVALID_ARGUMENT);
        }
        let message = input(message, message_len)?;
        core_status((*handle).inner.receive_pair_confirmation(message))?;
        Ok(())
    })
}

/// The Swift shell supplies its Keychain-pinned remote public keys as a
/// concatenated list of 32-byte values. Rust performs the key comparison and
/// still requires both encrypted confirmations for an unknown peer.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_pending_authorize(
    handle: *mut EcosysIOSPending,
    pinned_keys: *const u8,
    pinned_keys_len: usize,
    session_out: *mut *mut EcosysIOSSession,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() || session_out.is_null()
            || pinned_keys_len % 32 != 0
            || pinned_keys_len / 32 > MAX_PINNED_KEYS
        {
            return Err(INVALID_ARGUMENT);
        }
        *session_out = ptr::null_mut();
        let pins = input(pinned_keys, pinned_keys_len)?;
        let mut trust = InMemoryTrustStore::default();
        for key in pins.chunks_exact(32) {
            let mut pin = [0u8; 32];
            pin.copy_from_slice(key);
            core_status(crate::TrustStore::remember(&mut trust, pin))?;
        }

        let boxed = Box::from_raw(handle);
        let session = core_status(boxed.inner.authorize(&mut trust))?;
        *session_out = Box::into_raw(Box::new(EcosysIOSSession { inner: session }));
        Ok(())
    })
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_pending_free(handle: *mut EcosysIOSPending) {
    if !handle.is_null() {
        drop(Box::from_raw(handle));
    }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_session_remote_static(
    handle: *const EcosysIOSSession,
    output: *mut u8,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() || output.is_null() {
            return Err(INVALID_ARGUMENT);
        }
        ptr::copy_nonoverlapping((*handle).inner.remote_static_key().as_ptr(), output, 32);
        Ok(())
    })
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_session_encrypt_frame(
    handle: *mut EcosysIOSSession,
    plaintext: *const u8,
    plaintext_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() || output.is_null() {
            return Err(INVALID_ARGUMENT);
        }
        *output = EcosysIOSBuffer::default();
        let plaintext = input(plaintext, plaintext_len)?;
        let encrypted = core_status((*handle).inner.encrypt_frame(plaintext))?;
        *output = into_buffer(encrypted);
        Ok(())
    })
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_session_decrypt_frame(
    handle: *mut EcosysIOSSession,
    frame: *const u8,
    frame_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() || output.is_null() {
            return Err(INVALID_ARGUMENT);
        }
        *output = EcosysIOSBuffer::default();
        let frame = input(frame, frame_len)?;
        let plaintext = core_status((*handle).inner.decrypt_frame(frame))?;
        *output = into_buffer(plaintext);
        Ok(())
    })
}

/// Encode a bounded ecosys/1 text envelope using the local Noise public key.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_encode_text_message(
    local_static_key: *const u8,
    message_id: *const u8,
    message_id_len: usize,
    timestamp_ms: i64,
    text: *const u8,
    text_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if local_static_key.is_null() || output.is_null() { return Err(INVALID_ARGUMENT); }
        *output = EcosysIOSBuffer::default();
        let key: &[u8; 32] = slice::from_raw_parts(local_static_key, 32).try_into().map_err(|_| INVALID_ARGUMENT)?;
        let id = std::str::from_utf8(input(message_id, message_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let body = std::str::from_utf8(input(text, text_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let encoded = core_status(encode_text_message(id, key, timestamp_ms, body))?;
        *output = into_buffer(encoded);
        Ok(())
    })
}

/// Encode a bounded `clipboard.set` envelope using the local Noise public key.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_encode_clipboard_set(
    local_static_key: *const u8,
    message_id: *const u8,
    message_id_len: usize,
    timestamp_ms: i64,
    text: *const u8,
    text_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if local_static_key.is_null() || output.is_null() { return Err(INVALID_ARGUMENT); }
        *output = EcosysIOSBuffer::default();
        let key: &[u8; 32] = slice::from_raw_parts(local_static_key, 32).try_into().map_err(|_| INVALID_ARGUMENT)?;
        let id = std::str::from_utf8(input(message_id, message_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let body = std::str::from_utf8(input(text, text_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let encoded = core_status(encode_clipboard_set(id, key, timestamp_ms, body))?;
        *output = into_buffer(encoded);
        Ok(())
    })
}

/// Encode a bounded `clipboard.state` envelope using the local Noise public key.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_encode_clipboard_state(
    local_static_key: *const u8,
    message_id: *const u8,
    message_id_len: usize,
    timestamp_ms: i64,
    enabled: u8,
    max_chars: u32,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if local_static_key.is_null() || output.is_null() { return Err(INVALID_ARGUMENT); }
        *output = EcosysIOSBuffer::default();
        let enabled = match enabled {
            0 => false,
            1 => true,
            _ => return Err(INVALID_ARGUMENT),
        };
        let key: &[u8; 32] = slice::from_raw_parts(local_static_key, 32).try_into().map_err(|_| INVALID_ARGUMENT)?;
        let id = std::str::from_utf8(input(message_id, message_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let encoded = core_status(encode_clipboard_state(id, key, timestamp_ms, enabled, max_chars))?;
        *output = into_buffer(encoded);
        Ok(())
    })
}

/// Derives the protocol `noise-...` device ID from a 32-byte Noise static public key.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_device_id_from_static_key(
    static_key: *const u8,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if static_key.is_null() || output.is_null() { return Err(INVALID_ARGUMENT); }
        *output = EcosysIOSBuffer::default();
        let key: &[u8; 32] = slice::from_raw_parts(static_key, 32).try_into().map_err(|_| INVALID_ARGUMENT)?;
        let id = device_id_from_static_key(key);
        *output = into_buffer(id.into_bytes());
        Ok(())
    })
}

/// Encode a bounded delivery receipt using the local Noise public key.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_encode_delivery_receipt(
    local_static_key: *const u8,
    message_id: *const u8,
    message_id_len: usize,
    timestamp_ms: i64,
    received_message_id: *const u8,
    received_message_id_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if local_static_key.is_null() || output.is_null() { return Err(INVALID_ARGUMENT); }
        *output = EcosysIOSBuffer::default();
        let key: &[u8; 32] = slice::from_raw_parts(local_static_key, 32).try_into().map_err(|_| INVALID_ARGUMENT)?;
        let id = std::str::from_utf8(input(message_id, message_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let received = std::str::from_utf8(input(received_message_id, received_message_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let encoded = core_status(encode_delivery_receipt(id, key, timestamp_ms, received))?;
        *output = into_buffer(encoded);
        Ok(())
    })
}

/// Encode a bounded `file.start` offer using the local Noise public key.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_encode_file_offer(
    local_static_key: *const u8,
    local_noise_private_key: *const u8,
    message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64,
    transfer_id: *const u8, transfer_id_len: usize,
    file_name: *const u8, file_name_len: usize,
    size: u64, chunks: u32,
    sha256: *const u8, sha256_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if local_static_key.is_null() || local_noise_private_key.is_null() || output.is_null() { return Err(INVALID_ARGUMENT); }
        *output = EcosysIOSBuffer::default();
        let key: &[u8; 32] = slice::from_raw_parts(local_static_key, 32).try_into().map_err(|_| INVALID_ARGUMENT)?;
        let private: &[u8; 32] = slice::from_raw_parts(local_noise_private_key, 32).try_into().map_err(|_| INVALID_ARGUMENT)?;
        let id = std::str::from_utf8(input(message_id, message_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let transfer = std::str::from_utf8(input(transfer_id, transfer_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let name = std::str::from_utf8(input(file_name, file_name_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let digest = std::str::from_utf8(input(sha256, sha256_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let offer = FileOffer {
            transfer_id: transfer.to_owned(),
            file_name: name.to_owned(),
            size,
            chunks,
            sha256: digest.to_owned(),
        };
        let encoded = core_status(encode_file_offer(id, key, private, timestamp_ms, &offer))?;
        *output = into_buffer(encoded);
        Ok(())
    })
}

/// Encode the automatic post-authentication `device.announce` message.
/// An empty `official_version` announces an unofficial build.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_encode_device_announce(
    local_static_key: *const u8,
    local_noise_private_key: *const u8,
    message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64,
    device_name: *const u8, device_name_len: usize,
    platform: *const u8, platform_len: usize,
    official_version: *const u8, official_version_len: usize,
    official_artifact_sha256: *const u8, official_artifact_sha256_len: usize,
    official_signature: *const u8, official_signature_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if local_static_key.is_null() || local_noise_private_key.is_null() || output.is_null() { return Err(INVALID_ARGUMENT); }
        *output = EcosysIOSBuffer::default();
        let key: &[u8; 32] = slice::from_raw_parts(local_static_key, 32).try_into().map_err(|_| INVALID_ARGUMENT)?;
        let private: &[u8; 32] = slice::from_raw_parts(local_noise_private_key, 32).try_into().map_err(|_| INVALID_ARGUMENT)?;
        let id = std::str::from_utf8(input(message_id, message_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let name = std::str::from_utf8(input(device_name, device_name_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let platform = std::str::from_utf8(input(platform, platform_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let version = std::str::from_utf8(input(official_version, official_version_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let artifact = std::str::from_utf8(input(official_artifact_sha256, official_artifact_sha256_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let signature = std::str::from_utf8(input(official_signature, official_signature_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let claim = if version.is_empty() {
            None
        } else {
            Some(OfficialBuildClaim {
                version: version.to_owned(),
                artifact_sha256: if artifact.is_empty() { None } else { Some(artifact.to_owned()) },
                signature: signature.to_owned(),
            })
        };
        let encoded = core_status(encode_device_announce(
            id, key, private, timestamp_ms, name, platform, claim.as_ref(),
        ))?;
        *output = into_buffer(encoded);
        Ok(())
    })
}

/// 64 lowercase hex characters: the device Ed25519 signing public key derived
/// from the local Noise static private key.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_device_signing_public_key(
    local_noise_private_key: *const u8,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if local_noise_private_key.is_null() || output.is_null() { return Err(INVALID_ARGUMENT); }
        *output = EcosysIOSBuffer::default();
        let private: &[u8; 32] = slice::from_raw_parts(local_noise_private_key, 32).try_into().map_err(|_| INVALID_ARGUMENT)?;
        *output = into_buffer(security::device_signing_public_key_hex(private).into_bytes());
        Ok(())
    })
}

/// Generic Ed25519 verification (lowercase hex public key and signature).
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_verify_ed25519(
    public_key_hex: *const u8, public_key_hex_len: usize,
    message: *const u8, message_len: usize,
    signature_hex: *const u8, signature_hex_len: usize,
) -> i32 {
    status(|| unsafe {
        let key = std::str::from_utf8(input(public_key_hex, public_key_hex_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let message = input(message, message_len)?;
        let signature = std::str::from_utf8(input(signature_hex, signature_hex_len)?).map_err(|_| INVALID_ARGUMENT)?;
        if security::verify_ed25519_hex(key, message, signature).is_ok() { Ok(()) } else { Err(CORE_FAILURE) }
    })
}

/// Verify an official build claim against the project public key embedded in
/// the shared core.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_verify_official_claim(
    platform: *const u8, platform_len: usize,
    version: *const u8, version_len: usize,
    artifact_sha256: *const u8, artifact_sha256_len: usize,
    signature_hex: *const u8, signature_hex_len: usize,
) -> i32 {
    status(|| unsafe {
        let platform = std::str::from_utf8(input(platform, platform_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let version = std::str::from_utf8(input(version, version_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let artifact = std::str::from_utf8(input(artifact_sha256, artifact_sha256_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let signature = std::str::from_utf8(input(signature_hex, signature_hex_len)?).map_err(|_| INVALID_ARGUMENT)?;
        if security::verify_official_claim(platform, version, artifact, signature).is_ok() { Ok(()) } else { Err(CORE_FAILURE) }
    })
}

/// Verify the device signature over a file offer descriptor. The caller must
/// also compare `signer_hex` with the pinned signing key of the Noise peer.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_verify_file_signature(
    signer_hex: *const u8, signer_hex_len: usize,
    transfer_id: *const u8, transfer_id_len: usize,
    file_name: *const u8, file_name_len: usize,
    size: u64, chunks: u32,
    sha256: *const u8, sha256_len: usize,
    signature_hex: *const u8, signature_hex_len: usize,
) -> i32 {
    status(|| unsafe {
        let signer = std::str::from_utf8(input(signer_hex, signer_hex_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let transfer = std::str::from_utf8(input(transfer_id, transfer_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let name = std::str::from_utf8(input(file_name, file_name_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let digest = std::str::from_utf8(input(sha256, sha256_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let signature = std::str::from_utf8(input(signature_hex, signature_hex_len)?).map_err(|_| INVALID_ARGUMENT)?;
        if security::verify_file_descriptor_signature(signer, transfer, name, size, chunks, digest, signature).is_ok() { Ok(()) } else { Err(CORE_FAILURE) }
    })
}

/// Verify the binding signature of a `device.announce` message.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_verify_device_announce(
    device_id: *const u8, device_id_len: usize,
    signing_key_hex: *const u8, signing_key_hex_len: usize,
    signature_hex: *const u8, signature_hex_len: usize,
) -> i32 {
    status(|| unsafe {
        let device_id = std::str::from_utf8(input(device_id, device_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let signing_key = std::str::from_utf8(input(signing_key_hex, signing_key_hex_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let signature = std::str::from_utf8(input(signature_hex, signature_hex_len)?).map_err(|_| INVALID_ARGUMENT)?;
        if security::verify_device_announce(device_id, signing_key, signature).is_ok() { Ok(()) } else { Err(CORE_FAILURE) }
    })
}

/// Verify a detached project signature (for update manifests and packages).
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_verify_project_signature(
    data: *const u8, data_len: usize,
    signature_text: *const u8, signature_text_len: usize,
) -> i32 {
    status(|| unsafe {
        let data = input(data, data_len)?;
        let signature = std::str::from_utf8(input(signature_text, signature_text_len)?).map_err(|_| INVALID_ARGUMENT)?;
        if security::verify_detached_signature(security::PROJECT_PUBLIC_KEY_HEX, data, signature).is_ok() { Ok(()) } else { Err(CORE_FAILURE) }
    })
}

/// 64 lowercase hex characters: the project signing public key embedded in
/// the shared core.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_project_public_key(output: *mut EcosysIOSBuffer) -> i32 {
    status(|| unsafe {
        if output.is_null() { return Err(INVALID_ARGUMENT); }
        *output = into_buffer(security::PROJECT_PUBLIC_KEY_HEX.as_bytes().to_vec());
        Ok(())
    })
}

/// Encode the single consent response that accepts an offered file transfer.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_encode_file_accept(
    local_static_key: *const u8,
    message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64,
    transfer_id: *const u8, transfer_id_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if local_static_key.is_null() || output.is_null() { return Err(INVALID_ARGUMENT); }
        *output = EcosysIOSBuffer::default();
        let key: &[u8; 32] = slice::from_raw_parts(local_static_key, 32).try_into().map_err(|_| INVALID_ARGUMENT)?;
        let id = std::str::from_utf8(input(message_id, message_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let transfer = std::str::from_utf8(input(transfer_id, transfer_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let encoded = core_status(encode_file_accept(id, key, timestamp_ms, transfer))?;
        *output = into_buffer(encoded);
        Ok(())
    })
}

/// Encode the single response that declines an offered file transfer.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_encode_file_reject(
    local_static_key: *const u8,
    message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64,
    transfer_id: *const u8, transfer_id_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if local_static_key.is_null() || output.is_null() { return Err(INVALID_ARGUMENT); }
        *output = EcosysIOSBuffer::default();
        let key: &[u8; 32] = slice::from_raw_parts(local_static_key, 32).try_into().map_err(|_| INVALID_ARGUMENT)?;
        let id = std::str::from_utf8(input(message_id, message_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let transfer = std::str::from_utf8(input(transfer_id, transfer_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let encoded = core_status(encode_file_reject(id, key, timestamp_ms, transfer))?;
        *output = into_buffer(encoded);
        Ok(())
    })
}

/// Base64-encode one plaintext chunk into a bounded `file.chunk` envelope.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_encode_file_chunk(
    local_static_key: *const u8,
    message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64,
    transfer_id: *const u8, transfer_id_len: usize,
    index: u32,
    data: *const u8, data_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if local_static_key.is_null() || output.is_null() { return Err(INVALID_ARGUMENT); }
        *output = EcosysIOSBuffer::default();
        let key: &[u8; 32] = slice::from_raw_parts(local_static_key, 32).try_into().map_err(|_| INVALID_ARGUMENT)?;
        let id = std::str::from_utf8(input(message_id, message_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let transfer = std::str::from_utf8(input(transfer_id, transfer_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let data = input(data, data_len)?;
        let encoded = core_status(encode_file_chunk(id, key, timestamp_ms, transfer, index, data))?;
        *output = into_buffer(encoded);
        Ok(())
    })
}

/// Encode the final `file.complete` message with the offered SHA-256 digest.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_encode_file_complete(
    local_static_key: *const u8,
    message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64,
    transfer_id: *const u8, transfer_id_len: usize,
    sha256: *const u8, sha256_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if local_static_key.is_null() || output.is_null() { return Err(INVALID_ARGUMENT); }
        *output = EcosysIOSBuffer::default();
        let key: &[u8; 32] = slice::from_raw_parts(local_static_key, 32).try_into().map_err(|_| INVALID_ARGUMENT)?;
        let id = std::str::from_utf8(input(message_id, message_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let transfer = std::str::from_utf8(input(transfer_id, transfer_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let digest = std::str::from_utf8(input(sha256, sha256_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let encoded = core_status(encode_file_complete(id, key, timestamp_ms, transfer, digest))?;
        *output = into_buffer(encoded);
        Ok(())
    })
}

/// Record a successfully sent text ID in this session's bounded receipt ledger.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_session_track_outgoing_text(
    handle: *mut EcosysIOSSession,
    message_id: *const u8,
    message_id_len: usize,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() { return Err(INVALID_ARGUMENT); }
        let id = std::str::from_utf8(input(message_id, message_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        core_status((*handle).inner.record_outgoing_text(id))?;
        Ok(())
    })
}

/// Validates a decrypted application envelope and binds its sender to this
/// session's authenticated remote Noise static key.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_session_validate_message(
    handle: *mut EcosysIOSSession,
    message: *const u8,
    message_len: usize,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() {
            return Err(INVALID_ARGUMENT);
        }
        let message = input(message, message_len)?;
        core_status((*handle).inner.validate_message(message))?;
        Ok(())
    })
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_session_close(handle: *mut EcosysIOSSession) {
    if let Some(session) = handle.as_mut() {
        session.inner.close();
    }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_session_free(handle: *mut EcosysIOSSession) {
    if !handle.is_null() {
        drop(Box::from_raw(handle));
    }
}


/// Construct a bounded file receiver from an already authenticated file.start offer.
/// The platform MUST ask the user before calling accept or creating a quarantine file.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_file_receiver_new(
    transfer_id: *const u8, transfer_id_len: usize,
    file_name: *const u8, file_name_len: usize,
    size: u64, chunks: u32,
    sha256: *const u8, sha256_len: usize,
) -> *mut EcosysIOSFileReceiver {
    match catch_unwind(AssertUnwindSafe(|| unsafe {
        let transfer_id = std::str::from_utf8(input(transfer_id, transfer_id_len).ok()?).ok()?;
        let file_name = std::str::from_utf8(input(file_name, file_name_len).ok()?).ok()?;
        let sha256 = std::str::from_utf8(input(sha256, sha256_len).ok()?).ok()?;
        let offer = FileOffer {
            transfer_id: transfer_id.to_owned(),
            file_name: file_name.to_owned(),
            size,
            chunks,
            sha256: sha256.to_owned(),
        };
        let inner = FileTransferReceiver::new(offer).ok()?;
        Some(Box::into_raw(Box::new(EcosysIOSFileReceiver { inner })))
    })) {
        Ok(Some(handle)) => handle,
        _ => ptr::null_mut(),
    }
}

/// Open the receiver state only after explicit local user consent.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_file_receiver_accept(handle: *mut EcosysIOSFileReceiver) -> i32 {
    status(|| unsafe {
        if handle.is_null() { return Err(INVALID_ARGUMENT); }
        core_status((*handle).inner.accept())?;
        Ok(())
    })
}

/// Validate and hash the next plaintext chunk before the platform writes it to quarantine.
/// Kept for ABI compatibility; new callers use the `_ex` variant to distinguish a safe
/// duplicate retransmission from a newly accepted chunk.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_file_receiver_accept_chunk(
    handle: *mut EcosysIOSFileReceiver,
    index: u32,
    data: *const u8,
    data_len: usize,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() { return Err(INVALID_ARGUMENT); }
        let data = input(data, data_len)?;
        core_status((*handle).inner.accept_chunk(index, data))?;
        Ok(())
    })
}

/// Validate a chunk and report whether it is new (0, write to quarantine) or an
/// exact retransmission of the previous chunk (1, acknowledge again without writing).
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_file_receiver_accept_chunk_ex(
    handle: *mut EcosysIOSFileReceiver,
    index: u32,
    data: *const u8,
    data_len: usize,
    disposition_out: *mut u8,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() || disposition_out.is_null() {
            return Err(INVALID_ARGUMENT);
        }
        *disposition_out = 0;
        let data = input(data, data_len)?;
        let disposition = core_status((*handle).inner.accept_chunk(index, data))?;
        *disposition_out = match disposition {
            ChunkDisposition::Accepted => 0,
            ChunkDisposition::Duplicate => 1,
        };
        Ok(())
    })
}

/// Encode a bounded `file.ack` for one received chunk index.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_encode_file_ack(
    local_static_key: *const u8,
    message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64,
    transfer_id: *const u8, transfer_id_len: usize,
    index: u32,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if local_static_key.is_null() || output.is_null() { return Err(INVALID_ARGUMENT); }
        *output = EcosysIOSBuffer::default();
        let key: &[u8; 32] = slice::from_raw_parts(local_static_key, 32).try_into().map_err(|_| INVALID_ARGUMENT)?;
        let id = std::str::from_utf8(input(message_id, message_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let transfer = std::str::from_utf8(input(transfer_id, transfer_id_len)?).map_err(|_| INVALID_ARGUMENT)?;
        let encoded = core_status(encode_file_message(
            "file.ack",
            id,
            key,
            timestamp_ms,
            serde_json::json!({ "transferId": transfer, "index": index }),
        ))?;
        *output = into_buffer(encoded);
        Ok(())
    })
}

/// Encode one bounded `file.*` envelope from a local Noise static public key,
/// a whitelisted file message type and a JSON payload object. The sender field
/// is derived inside Rust and the payload is validated with the inbound parser.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_encode_file_message(
    local_static_key: *const u8,
    message_id: *const u8,
    message_id_len: usize,
    timestamp_ms: i64,
    message_type: *const u8,
    message_type_len: usize,
    payload_json: *const u8,
    payload_json_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if local_static_key.is_null() || output.is_null() || payload_json_len > 60 * 1024 {
            return Err(INVALID_ARGUMENT);
        }
        *output = EcosysIOSBuffer::default();
        let key: &[u8; 32] = slice::from_raw_parts(local_static_key, 32)
            .try_into()
            .map_err(|_| INVALID_ARGUMENT)?;
        let id = std::str::from_utf8(input(message_id, message_id_len)?)
            .map_err(|_| INVALID_ARGUMENT)?;
        let kind = std::str::from_utf8(input(message_type, message_type_len)?)
            .map_err(|_| INVALID_ARGUMENT)?;
        let payload: serde_json::Value = serde_json::from_slice(input(payload_json, payload_json_len)?)
            .map_err(|_| INVALID_ARGUMENT)?;
        let encoded = core_status(encode_file_message(kind, id, key, timestamp_ms, payload))?;
        *output = into_buffer(encoded);
        Ok(())
    })
}

/// Encode one bounded `video.*` envelope from a local Noise static public key,
/// a whitelisted video message type and a JSON payload object.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_encode_video_message(
    local_static_key: *const u8,
    message_id: *const u8,
    message_id_len: usize,
    timestamp_ms: i64,
    message_type: *const u8,
    message_type_len: usize,
    payload_json: *const u8,
    payload_json_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if local_static_key.is_null() || output.is_null() || payload_json_len > 60 * 1024 {
            return Err(INVALID_ARGUMENT);
        }
        *output = EcosysIOSBuffer::default();
        let key: &[u8; 32] = slice::from_raw_parts(local_static_key, 32)
            .try_into()
            .map_err(|_| INVALID_ARGUMENT)?;
        let id = std::str::from_utf8(input(message_id, message_id_len)?)
            .map_err(|_| INVALID_ARGUMENT)?;
        let kind = std::str::from_utf8(input(message_type, message_type_len)?)
            .map_err(|_| INVALID_ARGUMENT)?;
        let payload: serde_json::Value = serde_json::from_slice(input(payload_json, payload_json_len)?)
            .map_err(|_| INVALID_ARGUMENT)?;
        let encoded = core_status(encode_video_message(kind, id, key, timestamp_ms, payload))?;
        *output = into_buffer(encoded);
        Ok(())
    })
}

/// Verify exact length and SHA-256 after all chunks have been written.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_file_receiver_finish(handle: *mut EcosysIOSFileReceiver) -> i32 {
    status(|| unsafe {
        if handle.is_null() { return Err(INVALID_ARGUMENT); }
        core_status((*handle).inner.finish())?;
        Ok(())
    })
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_file_receiver_free(handle: *mut EcosysIOSFileReceiver) {
    if !handle.is_null() { drop(Box::from_raw(handle)); }
}

/// Create a bounded BLE packet writer for one complete encrypted frame.
/// Transport-only: the frame is already authenticated ciphertext framing.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_ble_writer_new(
    frame: *const u8,
    frame_len: usize,
) -> *mut EcosysIOSBleWriter {
    match catch_unwind(AssertUnwindSafe(|| unsafe {
        let frame = input(frame, frame_len).ok()?;
        let inner = BleFrameWriter::new(frame).ok()?;
        Some(Box::into_raw(Box::new(EcosysIOSBleWriter { inner })))
    })) {
        Ok(Some(handle)) => handle,
        _ => ptr::null_mut(),
    }
}

/// Return the next BLE packet for this frame. Status OK with an empty output
/// buffer means the complete frame was already emitted. `max_packet` is the
/// complete ATT payload size including the fragment header.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_ble_writer_next(
    handle: *mut EcosysIOSBleWriter,
    max_packet: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() || output.is_null() {
            return Err(INVALID_ARGUMENT);
        }
        *output = EcosysIOSBuffer::default();
        let packet = core_status((*handle).inner.next_packet(max_packet))?;
        if let Some(packet) = packet {
            *output = into_buffer(packet);
        }
        Ok(())
    })
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_ble_writer_free(handle: *mut EcosysIOSBleWriter) {
    if !handle.is_null() {
        drop(Box::from_raw(handle));
    }
}

/// Create a BLE packet reassembler that yields exactly one complete frame at a
/// time. Callers must still decrypt and authenticate that frame through the
/// authorized Noise session.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_ble_reassembler_new() -> *mut EcosysIOSBleReassembler {
    match catch_unwind(AssertUnwindSafe(|| {
        Box::into_raw(Box::new(EcosysIOSBleReassembler { inner: BleFrameReassembler::new() }))
    })) {
        Ok(handle) => handle,
        _ => ptr::null_mut(),
    }
}

/// Feed one BLE packet. Status OK with an empty output buffer means more
/// fragments are needed; status OK with a non-empty output buffer returns one
/// complete encrypted frame. Any error clears the partial state.
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_ble_reassembler_push(
    handle: *mut EcosysIOSBleReassembler,
    packet: *const u8,
    packet_len: usize,
    output: *mut EcosysIOSBuffer,
) -> i32 {
    status(|| unsafe {
        if handle.is_null() || output.is_null() {
            return Err(INVALID_ARGUMENT);
        }
        *output = EcosysIOSBuffer::default();
        let packet = input(packet, packet_len)?;
        if packet.is_empty() {
            return Err(INVALID_ARGUMENT);
        }
        let frame = core_status((*handle).inner.push(packet))?;
        if let Some(frame) = frame {
            *output = into_buffer(frame);
        }
        Ok(())
    })
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_ble_reassembler_free(handle: *mut EcosysIOSBleReassembler) {
    if !handle.is_null() {
        drop(Box::from_raw(handle));
    }
}

/// All buffers returned by this ABI must be released with this function.
/// The memory is zeroized before it is freed (including decrypted plaintext).
#[no_mangle]
pub unsafe extern "C" fn ecosys_ios_buffer_free(buffer: EcosysIOSBuffer) {
    if !buffer.data.is_null() {
        let raw = ptr::slice_from_raw_parts_mut(buffer.data, buffer.len);
        let mut boxed = Box::from_raw(raw);
        boxed.as_mut().zeroize();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::file_transfer::MAX_FILE_CHUNK_BYTES;
    use crate::message::{MessageKind, ValidatedMessage};
    use sha2::{Digest as _, Sha256};

    fn digest_hex(data: &[u8]) -> String {
        Sha256::digest(data).iter().map(|b| format!("{b:02x}")).collect()
    }

    unsafe fn buffer_bytes(buffer: EcosysIOSBuffer) -> Vec<u8> {
        let result = if buffer.len == 0 {
            Vec::new()
        } else {
            slice::from_raw_parts(buffer.data, buffer.len).to_vec()
        };
        ecosys_ios_buffer_free(buffer);
        result
    }

    #[test]
    fn file_receiver_ffi_requires_consent_and_verifies_digest() {
        let data = b"encrypted file payload";
        let digest = digest_hex(data);
        let transfer = b"t-1";
        let name = b"bericht.txt";
        let make = || unsafe {
            ecosys_ios_file_receiver_new(
                transfer.as_ptr(), transfer.len(), name.as_ptr(), name.len(),
                data.len() as u64, 1, digest.as_ptr(), digest.len(),
            )
        };

        let handle = make();
        assert!(!handle.is_null());
        assert_eq!(
            unsafe { ecosys_ios_file_receiver_accept_chunk(handle, 0, data.as_ptr(), data.len()) },
            CORE_FAILURE
        );
        assert_eq!(unsafe { ecosys_ios_file_receiver_accept(handle) }, OK);
        assert_eq!(
            unsafe { ecosys_ios_file_receiver_accept_chunk(handle, 0, data.as_ptr(), data.len()) },
            OK
        );
        assert_eq!(unsafe { ecosys_ios_file_receiver_finish(handle) }, OK);
        unsafe { ecosys_ios_file_receiver_free(handle); }

        let mut tampered = data.to_vec();
        tampered[0] ^= 0x01;
        let handle = make();
        assert_eq!(unsafe { ecosys_ios_file_receiver_accept(handle) }, OK);
        assert_eq!(
            unsafe { ecosys_ios_file_receiver_accept_chunk(handle, 0, tampered.as_ptr(), tampered.len()) },
            OK
        );
        assert_eq!(unsafe { ecosys_ios_file_receiver_finish(handle) }, CORE_FAILURE);
        unsafe { ecosys_ios_file_receiver_free(handle); }

        let unsafe_name = b"../x";
        let rejected = unsafe {
            ecosys_ios_file_receiver_new(
                transfer.as_ptr(), transfer.len(), unsafe_name.as_ptr(), unsafe_name.len(),
                data.len() as u64, 1, digest.as_ptr(), digest.len(),
            )
        };
        assert!(rejected.is_null());
    }

    #[test]
    fn ble_fragment_ffi_round_trips_and_rejects_bad_packet() {
        let frame: Vec<u8> = (0..=200u16).map(|value| (value % 251) as u8).collect();
        let writer = unsafe { ecosys_ios_ble_writer_new(frame.as_ptr(), frame.len()) };
        assert!(!writer.is_null());
        let mut packets = Vec::new();
        loop {
            let mut output = EcosysIOSBuffer::default();
            let status = unsafe { ecosys_ios_ble_writer_next(writer, 20, &mut output) };
            assert_eq!(status, OK);
            if output.len == 0 {
                break;
            }
            assert!(output.len <= 20);
            let packet = unsafe { slice::from_raw_parts(output.data, output.len).to_vec() };
            unsafe { ecosys_ios_buffer_free(output); }
            packets.push(packet);
        }
        unsafe { ecosys_ios_ble_writer_free(writer); }
        assert!(packets.len() > 1);

        let reassembler = unsafe { ecosys_ios_ble_reassembler_new() };
        assert!(!reassembler.is_null());
        for (index, packet) in packets.iter().enumerate() {
            let mut output = EcosysIOSBuffer::default();
            let status = unsafe {
                ecosys_ios_ble_reassembler_push(
                    reassembler, packet.as_ptr(), packet.len(), &mut output,
                )
            };
            assert_eq!(status, OK);
            if index + 1 == packets.len() {
                let completed = unsafe { slice::from_raw_parts(output.data, output.len).to_vec() };
                assert_eq!(completed, frame);
                unsafe { ecosys_ios_buffer_free(output); }
            } else {
                assert_eq!(output.len, 0);
            }
        }
        let invalid = [0x7fu8, 1, 2, 3];
        let mut output = EcosysIOSBuffer::default();
        let status = unsafe {
            ecosys_ios_ble_reassembler_push(
                reassembler, invalid.as_ptr(), invalid.len(), &mut output,
            )
        };
        assert_eq!(status, CORE_FAILURE);
        assert_eq!(output.len, 0);
        unsafe { ecosys_ios_ble_reassembler_free(reassembler); }
    }

    #[test]
    fn ffi_clipboard_encoders_validate_and_round_trip() {
        let key = [6u8; 32];
        let id = b"clip-1";
        let text = "Grüße 👋";
        let mut output = EcosysIOSBuffer::default();
        let status = unsafe {
            ecosys_ios_encode_clipboard_set(
                key.as_ptr(), id.as_ptr(), id.len(), 7,
                text.as_ptr(), text.len(), &mut output,
            )
        };
        assert_eq!(status, OK);
        let encoded = unsafe { buffer_bytes(output) };
        let parsed = crate::ValidatedMessage::parse(&encoded).unwrap();
        assert_eq!(parsed.kind, crate::MessageKind::ClipboardSet);
        assert_eq!(parsed.payload["text"], text);
        assert_eq!(parsed.payload["format"], "text/plain");
        assert_eq!(parsed.payload["bytes"], text.len());

        let mut output = EcosysIOSBuffer::default();
        let status = unsafe {
            ecosys_ios_encode_clipboard_state(
                key.as_ptr(), id.as_ptr(), id.len(), 8, 1, 65_536, &mut output,
            )
        };
        assert_eq!(status, OK);
        let encoded = unsafe { buffer_bytes(output) };
        let parsed = crate::ValidatedMessage::parse(&encoded).unwrap();
        assert_eq!(parsed.kind, crate::MessageKind::ClipboardState);
        assert_eq!(parsed.payload["enabled"], true);
        assert_eq!(parsed.payload["maxChars"], 65_536);

        let mut output = EcosysIOSBuffer::default();
        let status = unsafe {
            ecosys_ios_encode_clipboard_state(
                key.as_ptr(), id.as_ptr(), id.len(), 9, 2, 10, &mut output,
            )
        };
        assert_eq!(status, INVALID_ARGUMENT);
        assert!(output.data.is_null());
        let mut output = EcosysIOSBuffer::default();
        let status = unsafe {
            ecosys_ios_encode_clipboard_set(
                key.as_ptr(), id.as_ptr(), id.len(), 10,
                [0xffu8].as_ptr(), 1, &mut output,
            )
        };
        assert_eq!(status, INVALID_ARGUMENT);
        assert!(output.data.is_null());
    }

    #[test]
    fn ffi_device_id_from_static_key_derives_noise_id_and_rejects_null() {
        let key = [9u8; 32];
        let mut output = EcosysIOSBuffer::default();
        let status = unsafe { ecosys_ios_device_id_from_static_key(key.as_ptr(), &mut output) };
        assert_eq!(status, OK);
        let id = String::from_utf8(unsafe { buffer_bytes(output) }).unwrap();
        assert_eq!(id, crate::message::device_id_from_static_key(&key));
        assert!(id.starts_with("noise-"));
        assert_eq!(id.len(), 70);
        assert!(id[6..].bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)));

        let mut output = EcosysIOSBuffer::default();
        let status = unsafe { ecosys_ios_device_id_from_static_key(ptr::null(), &mut output) };
        assert_eq!(status, INVALID_ARGUMENT);
        assert!(output.data.is_null());
        let status = unsafe { ecosys_ios_device_id_from_static_key(key.as_ptr(), ptr::null_mut()) };
        assert_eq!(status, INVALID_ARGUMENT);
    }

    #[test]
    fn file_chunk_encoder_returns_a_valid_bounded_envelope() {
        let key = [5u8; 32];
        let id = b"m1";
        let transfer = b"t-1";
        let data = [1u8, 2, 3];
        let mut output = EcosysIOSBuffer::default();
        let status = unsafe {
            ecosys_ios_encode_file_chunk(
                key.as_ptr(), id.as_ptr(), id.len(), 42,
                transfer.as_ptr(), transfer.len(), 0, data.as_ptr(), data.len(), &mut output,
            )
        };
        assert_eq!(status, OK);
        assert!(!output.data.is_null());
        let encoded = unsafe { slice::from_raw_parts(output.data, output.len).to_vec() };
        unsafe { ecosys_ios_buffer_free(output); }
        let parsed = ValidatedMessage::parse(&encoded).unwrap();
        assert_eq!(parsed.kind, MessageKind::FileChunk);
        assert_eq!(parsed.payload["data"], "AQID");
        assert_eq!(parsed.payload["index"], 0);
        assert_eq!(parsed.payload["transferId"], "t-1");
    }

    #[test]
    fn ffi_file_encoder_derives_sender_and_validates_payload() {
        let key = [3u8; 32];
        let id = b"file-1";
        let kind = b"file.offer";
        let digest = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
        let (signer, signature) = crate::security::sign_file_descriptor(
            &key, "transfer-1", "foto.jpg", 0, 0, digest,
        ).unwrap();
        let payload = format!(
            "{{\"transferId\":\"transfer-1\",\"fileName\":\"foto.jpg\",\"size\":0,\"chunks\":0,\"sha256\":\"{digest}\",\"signer\":\"{signer}\",\"signature\":\"{signature}\"}}"
        );
        let payload = payload.as_bytes();
        let mut output = EcosysIOSBuffer::default();
        unsafe {
            let result = ecosys_ios_encode_file_message(
                key.as_ptr(), id.as_ptr(), id.len(), 1,
                kind.as_ptr(), kind.len(), payload.as_ptr(), payload.len(), &mut output,
            );
            assert_eq!(result, 0);
            let encoded = buffer_bytes(output);
            let parsed = crate::ValidatedMessage::parse(&encoded).unwrap();
            assert_eq!(parsed.kind, crate::MessageKind::FileOffer);
            assert!(parsed.message_id == "file-1");
        }

        let bad = br#"{"transferId":"transfer-1","code":"not-allowed"}"#;
        let mut output = EcosysIOSBuffer::default();
        unsafe {
            let result = ecosys_ios_encode_file_message(
                key.as_ptr(), id.as_ptr(), id.len(), 1,
                b"file.error".as_ptr(), 10, bad.as_ptr(), bad.len(), &mut output,
            );
            assert_ne!(result, 0);
        }
    }

    #[test]
    fn ffi_receiver_reports_duplicate_and_verifies_hash() {
        let data = b"hello file";
        let digest = digest_hex(data);
        let transfer = b"transfer-1";
        let name = b"hello.txt";
        unsafe {
            let receiver = ecosys_ios_file_receiver_new(
                transfer.as_ptr(), transfer.len(), name.as_ptr(), name.len(),
                data.len() as u64, 1, digest.as_ptr(), digest.len(),
            );
            assert!(!receiver.is_null());
            assert_eq!(ecosys_ios_file_receiver_accept(receiver), 0);
            let mut disposition: u8 = 9;
            assert_eq!(ecosys_ios_file_receiver_accept_chunk_ex(
                receiver, 0, data.as_ptr(), data.len(), &mut disposition
            ), 0);
            assert_eq!(disposition, 0);
            disposition = 9;
            assert_eq!(ecosys_ios_file_receiver_accept_chunk_ex(
                receiver, 0, data.as_ptr(), data.len(), &mut disposition
            ), 0);
            assert_eq!(disposition, 1);
            assert_eq!(ecosys_ios_file_receiver_finish(receiver), 0);
            ecosys_ios_file_receiver_free(receiver);
        }
    }

    #[test]
    fn ffi_receiver_rejects_tampered_last_chunk() {
        let data = vec![1u8; MAX_FILE_CHUNK_BYTES + 1];
        let digest = digest_hex(&data);
        let transfer = b"transfer-1";
        let name = b"large.bin";
        unsafe {
            let receiver = ecosys_ios_file_receiver_new(
                transfer.as_ptr(), transfer.len(), name.as_ptr(), name.len(),
                data.len() as u64, 2, digest.as_ptr(), digest.len(),
            );
            assert!(!receiver.is_null());
            assert_eq!(ecosys_ios_file_receiver_accept(receiver), 0);
            let mut disposition: u8 = 0;
            assert_eq!(ecosys_ios_file_receiver_accept_chunk_ex(
                receiver, 0, data.as_ptr(), MAX_FILE_CHUNK_BYTES, &mut disposition
            ), 0);
            let tampered = [2u8; 1];
            assert_ne!(ecosys_ios_file_receiver_accept_chunk_ex(
                receiver, 0, tampered.as_ptr(), tampered.len(), &mut disposition
            ), 0);
            ecosys_ios_file_receiver_free(receiver);
        }
    }
}
