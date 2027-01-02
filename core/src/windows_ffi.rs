//! Windows-named exports for the shared C ABI.
//!
//! The implementation deliberately forwards to the same audited FFI state
//! machine used by iOS. This keeps Noise behavior identical across shells;
//! Windows only owns persistence, UI and transport orchestration.

use crate::ios_ffi::{
    self, EcosysIOSBleReassembler, EcosysIOSBleWriter, EcosysIOSBuffer, EcosysIOSFileReceiver,
    EcosysIOSHandshake, EcosysIOSPending, EcosysIOSSession,
};

pub type EcosysWindowsBuffer = EcosysIOSBuffer;
pub type EcosysWindowsHandshake = EcosysIOSHandshake;
pub type EcosysWindowsPending = EcosysIOSPending;
pub type EcosysWindowsSession = EcosysIOSSession;
pub type EcosysWindowsFileReceiver = EcosysIOSFileReceiver;
pub type EcosysWindowsBleWriter = EcosysIOSBleWriter;
pub type EcosysWindowsBleReassembler = EcosysIOSBleReassembler;

#[no_mangle]
pub extern "C" fn ecosys_windows_abi_version() -> u32 {
    ios_ffi::ecosys_ios_abi_version()
}

/// Generate a 32-byte public/private Noise static keypair into caller buffers.
#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_identity_generate(
    public_key_out: *mut u8,
    private_key_out: *mut u8,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_identity_generate(public_key_out, private_key_out) }
}

/// role=0 is initiator; role=1 is responder.
#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_handshake_new(
    role: u32,
    private_key: *const u8,
    private_key_len: usize,
) -> *mut EcosysWindowsHandshake {
    unsafe { ios_ffi::ecosys_ios_handshake_new(role, private_key, private_key_len) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_handshake_is_finished(
    handle: *const EcosysWindowsHandshake,
) -> u8 {
    unsafe { ios_ffi::ecosys_ios_handshake_is_finished(handle) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_handshake_write(
    handle: *mut EcosysWindowsHandshake,
    payload: *const u8,
    payload_len: usize,
    output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_handshake_write(handle, payload, payload_len, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_handshake_read(
    handle: *mut EcosysWindowsHandshake,
    message: *const u8,
    message_len: usize,
    output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_handshake_read(handle, message, message_len, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_handshake_finish(
    handle: *mut EcosysWindowsHandshake,
    pending_out: *mut *mut EcosysWindowsPending,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_handshake_finish(handle, pending_out) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_handshake_free(
    handle: *mut EcosysWindowsHandshake,
) {
    unsafe { ios_ffi::ecosys_ios_handshake_free(handle) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_pending_remote_static(
    handle: *const EcosysWindowsPending,
    output: *mut u8,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_pending_remote_static(handle, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_pending_pairing_code(
    handle: *const EcosysWindowsPending,
    output: *mut u32,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_pending_pairing_code(handle, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_pending_send_confirmation(
    handle: *mut EcosysWindowsPending,
    local_confirmed: u8,
    output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_pending_send_confirmation(handle, local_confirmed, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_pending_send_rejection(
    handle: *mut EcosysWindowsPending,
    output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_pending_send_rejection(handle, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_pending_receive_confirmation(
    handle: *mut EcosysWindowsPending,
    message: *const u8,
    message_len: usize,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_pending_receive_confirmation(handle, message, message_len) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_pending_authorize(
    handle: *mut EcosysWindowsPending,
    pinned_keys: *const u8,
    pinned_keys_len: usize,
    session_out: *mut *mut EcosysWindowsSession,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_pending_authorize(handle, pinned_keys, pinned_keys_len, session_out) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_pending_free(handle: *mut EcosysWindowsPending) {
    unsafe { ios_ffi::ecosys_ios_pending_free(handle) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_session_remote_static(
    handle: *const EcosysWindowsSession,
    output: *mut u8,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_session_remote_static(handle, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_session_encrypt_frame(
    handle: *mut EcosysWindowsSession,
    plaintext: *const u8,
    plaintext_len: usize,
    output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_session_encrypt_frame(handle, plaintext, plaintext_len, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_session_decrypt_frame(
    handle: *mut EcosysWindowsSession,
    frame: *const u8,
    frame_len: usize,
    output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_session_decrypt_frame(handle, frame, frame_len, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_session_validate_message(
    handle: *mut EcosysWindowsSession,
    message: *const u8,
    message_len: usize,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_session_validate_message(handle, message, message_len) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_session_close(handle: *mut EcosysWindowsSession) {
    unsafe { ios_ffi::ecosys_ios_session_close(handle) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_session_free(handle: *mut EcosysWindowsSession) {
    unsafe { ios_ffi::ecosys_ios_session_free(handle) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_encode_text_message(
    local_static_key: *const u8, message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64, text: *const u8, text_len: usize, output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_encode_text_message(local_static_key, message_id, message_id_len, timestamp_ms, text, text_len, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_encode_clipboard_set(
    local_static_key: *const u8, message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64, text: *const u8, text_len: usize, output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_encode_clipboard_set(local_static_key, message_id, message_id_len, timestamp_ms, text, text_len, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_encode_clipboard_state(
    local_static_key: *const u8, message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64, enabled: u8, max_chars: u32, output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_encode_clipboard_state(local_static_key, message_id, message_id_len, timestamp_ms, enabled, max_chars, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_device_id_from_static_key(
    static_key: *const u8, output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_device_id_from_static_key(static_key, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_encode_delivery_receipt(
    local_static_key: *const u8, message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64, received_message_id: *const u8, received_message_id_len: usize,
    output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_encode_delivery_receipt(local_static_key, message_id, message_id_len, timestamp_ms, received_message_id, received_message_id_len, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_session_track_outgoing_text(
    handle: *mut EcosysWindowsSession, message_id: *const u8, message_id_len: usize,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_session_track_outgoing_text(handle, message_id, message_id_len) }
}

/// Encode a bounded `file.start` offer using the local Noise public key.
#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_encode_file_offer(
    local_static_key: *const u8, local_noise_private_key: *const u8,
    message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64, transfer_id: *const u8, transfer_id_len: usize,
    file_name: *const u8, file_name_len: usize, size: u64, chunks: u32,
    sha256: *const u8, sha256_len: usize, output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe {
        ios_ffi::ecosys_ios_encode_file_offer(
            local_static_key, local_noise_private_key, message_id, message_id_len, timestamp_ms,
            transfer_id, transfer_id_len, file_name, file_name_len, size, chunks,
            sha256, sha256_len, output,
        )
    }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_encode_device_announce(
    local_static_key: *const u8, local_noise_private_key: *const u8,
    message_id: *const u8, message_id_len: usize, timestamp_ms: i64,
    device_name: *const u8, device_name_len: usize,
    platform: *const u8, platform_len: usize,
    official_version: *const u8, official_version_len: usize,
    official_artifact_sha256: *const u8, official_artifact_sha256_len: usize,
    official_signature: *const u8, official_signature_len: usize,
    output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe {
        ios_ffi::ecosys_ios_encode_device_announce(
            local_static_key, local_noise_private_key,
            message_id, message_id_len, timestamp_ms,
            device_name, device_name_len, platform, platform_len,
            official_version, official_version_len,
            official_artifact_sha256, official_artifact_sha256_len,
            official_signature, official_signature_len, output,
        )
    }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_device_signing_public_key(
    local_noise_private_key: *const u8, output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_device_signing_public_key(local_noise_private_key, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_verify_ed25519(
    public_key_hex: *const u8, public_key_hex_len: usize,
    message: *const u8, message_len: usize,
    signature_hex: *const u8, signature_hex_len: usize,
) -> i32 {
    unsafe {
        ios_ffi::ecosys_ios_verify_ed25519(
            public_key_hex, public_key_hex_len, message, message_len, signature_hex, signature_hex_len,
        )
    }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_verify_official_claim(
    platform: *const u8, platform_len: usize,
    version: *const u8, version_len: usize,
    artifact_sha256: *const u8, artifact_sha256_len: usize,
    signature_hex: *const u8, signature_hex_len: usize,
) -> i32 {
    unsafe {
        ios_ffi::ecosys_ios_verify_official_claim(
            platform, platform_len, version, version_len,
            artifact_sha256, artifact_sha256_len, signature_hex, signature_hex_len,
        )
    }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_verify_file_signature(
    signer_hex: *const u8, signer_hex_len: usize,
    transfer_id: *const u8, transfer_id_len: usize,
    file_name: *const u8, file_name_len: usize,
    size: u64, chunks: u32,
    sha256: *const u8, sha256_len: usize,
    signature_hex: *const u8, signature_hex_len: usize,
) -> i32 {
    unsafe {
        ios_ffi::ecosys_ios_verify_file_signature(
            signer_hex, signer_hex_len, transfer_id, transfer_id_len, file_name, file_name_len,
            size, chunks, sha256, sha256_len, signature_hex, signature_hex_len,
        )
    }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_verify_device_announce(
    device_id: *const u8, device_id_len: usize,
    signing_key_hex: *const u8, signing_key_hex_len: usize,
    signature_hex: *const u8, signature_hex_len: usize,
) -> i32 {
    unsafe {
        ios_ffi::ecosys_ios_verify_device_announce(
            device_id, device_id_len, signing_key_hex, signing_key_hex_len, signature_hex, signature_hex_len,
        )
    }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_verify_project_signature(
    data: *const u8, data_len: usize,
    signature_text: *const u8, signature_text_len: usize,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_verify_project_signature(data, data_len, signature_text, signature_text_len) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_project_public_key(output: *mut EcosysWindowsBuffer) -> i32 {
    unsafe { ios_ffi::ecosys_ios_project_public_key(output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_encode_file_accept(
    local_static_key: *const u8, message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64, transfer_id: *const u8, transfer_id_len: usize,
    output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe {
        ios_ffi::ecosys_ios_encode_file_accept(
            local_static_key, message_id, message_id_len, timestamp_ms,
            transfer_id, transfer_id_len, output,
        )
    }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_encode_file_reject(
    local_static_key: *const u8, message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64, transfer_id: *const u8, transfer_id_len: usize,
    output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe {
        ios_ffi::ecosys_ios_encode_file_reject(
            local_static_key, message_id, message_id_len, timestamp_ms,
            transfer_id, transfer_id_len, output,
        )
    }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_encode_file_chunk(
    local_static_key: *const u8, message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64, transfer_id: *const u8, transfer_id_len: usize,
    index: u32, data: *const u8, data_len: usize, output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe {
        ios_ffi::ecosys_ios_encode_file_chunk(
            local_static_key, message_id, message_id_len, timestamp_ms,
            transfer_id, transfer_id_len, index, data, data_len, output,
        )
    }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_encode_file_complete(
    local_static_key: *const u8, message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64, transfer_id: *const u8, transfer_id_len: usize,
    sha256: *const u8, sha256_len: usize, output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe {
        ios_ffi::ecosys_ios_encode_file_complete(
            local_static_key, message_id, message_id_len, timestamp_ms,
            transfer_id, transfer_id_len, sha256, sha256_len, output,
        )
    }
}

/// Encode one bounded `video.*` envelope from a local Noise static public key,
/// a whitelisted video message type and a JSON payload object.
#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_encode_video_message(
    local_static_key: *const u8,
    message_id: *const u8,
    message_id_len: usize,
    timestamp_ms: i64,
    message_type: *const u8,
    message_type_len: usize,
    payload_json: *const u8,
    payload_json_len: usize,
    output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe {
        ios_ffi::ecosys_ios_encode_video_message(
            local_static_key, message_id, message_id_len, timestamp_ms,
            message_type, message_type_len, payload_json, payload_json_len, output,
        )
    }
}

/// Encode a bounded `file.ack` for one received chunk index. iOS senders use
/// this as the flow-control confirmation for the next chunk.
#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_encode_file_ack(
    local_static_key: *const u8, message_id: *const u8, message_id_len: usize,
    timestamp_ms: i64, transfer_id: *const u8, transfer_id_len: usize,
    index: u32, output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe {
        ios_ffi::ecosys_ios_encode_file_ack(
            local_static_key, message_id, message_id_len, timestamp_ms,
            transfer_id, transfer_id_len, index, output,
        )
    }
}

/// Construct a consent-gated file receiver from an authenticated file.start offer.
#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_file_receiver_new(
    transfer_id: *const u8, transfer_id_len: usize,
    file_name: *const u8, file_name_len: usize,
    size: u64, chunks: u32,
    sha256: *const u8, sha256_len: usize,
) -> *mut EcosysWindowsFileReceiver {
    unsafe {
        ios_ffi::ecosys_ios_file_receiver_new(
            transfer_id, transfer_id_len, file_name, file_name_len,
            size, chunks, sha256, sha256_len,
        )
    }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_file_receiver_accept(
    handle: *mut EcosysWindowsFileReceiver,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_file_receiver_accept(handle) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_file_receiver_accept_chunk(
    handle: *mut EcosysWindowsFileReceiver,
    index: u32, data: *const u8, data_len: usize,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_file_receiver_accept_chunk(handle, index, data, data_len) }
}

/// Like `accept_chunk`, but reports whether the chunk was new (0) or an exact
/// retransmission of the last chunk (1) that must only be acknowledged again.
#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_file_receiver_accept_chunk_ex(
    handle: *mut EcosysWindowsFileReceiver,
    index: u32, data: *const u8, data_len: usize, disposition_out: *mut u8,
) -> i32 {
    unsafe {
        ios_ffi::ecosys_ios_file_receiver_accept_chunk_ex(
            handle, index, data, data_len, disposition_out,
        )
    }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_file_receiver_finish(
    handle: *mut EcosysWindowsFileReceiver,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_file_receiver_finish(handle) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_file_receiver_free(
    handle: *mut EcosysWindowsFileReceiver,
) {
    unsafe { ios_ffi::ecosys_ios_file_receiver_free(handle) }
}

/// Create a bounded BLE packet writer for one complete encrypted frame.
#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_ble_writer_new(
    frame: *const u8,
    frame_len: usize,
) -> *mut EcosysWindowsBleWriter {
    unsafe { ios_ffi::ecosys_ios_ble_writer_new(frame, frame_len) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_ble_writer_next(
    handle: *mut EcosysWindowsBleWriter,
    max_packet: usize,
    output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_ble_writer_next(handle, max_packet, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_ble_writer_free(handle: *mut EcosysWindowsBleWriter) {
    unsafe { ios_ffi::ecosys_ios_ble_writer_free(handle) }
}

/// Create a BLE packet reassembler that yields one complete encrypted frame.
#[no_mangle]
pub extern "C" fn ecosys_windows_ble_reassembler_new() -> *mut EcosysWindowsBleReassembler {
    unsafe { ios_ffi::ecosys_ios_ble_reassembler_new() }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_ble_reassembler_push(
    handle: *mut EcosysWindowsBleReassembler,
    packet: *const u8,
    packet_len: usize,
    output: *mut EcosysWindowsBuffer,
) -> i32 {
    unsafe { ios_ffi::ecosys_ios_ble_reassembler_push(handle, packet, packet_len, output) }
}

#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_ble_reassembler_free(
    handle: *mut EcosysWindowsBleReassembler,
) {
    unsafe { ios_ffi::ecosys_ios_ble_reassembler_free(handle) }
}

/// Zeroizes and releases a buffer returned from this ABI.
#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_buffer_free(buffer: EcosysWindowsBuffer) {
    unsafe { ios_ffi::ecosys_ios_buffer_free(buffer) }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::message::{MessageKind, ValidatedMessage};
    use sha2::{Digest as _, Sha256};

    fn digest_hex(data: &[u8]) -> String {
        Sha256::digest(data).iter().map(|b| format!("{b:02x}")).collect()
    }

    #[test]
    fn windows_file_exports_reach_the_shared_receiver() {
        let data = b"windows file";
        let digest = digest_hex(data);
        let transfer = b"t-win";
        let name = b"a.txt";
        let handle = unsafe {
            ecosys_windows_file_receiver_new(
                transfer.as_ptr(), transfer.len(), name.as_ptr(), name.len(),
                data.len() as u64, 1, digest.as_ptr(), digest.len(),
            )
        };
        assert!(!handle.is_null());
        assert_eq!(unsafe { ecosys_windows_file_receiver_accept(handle) }, 0);
        assert_eq!(
            unsafe { ecosys_windows_file_receiver_accept_chunk(handle, 0, data.as_ptr(), data.len()) },
            0
        );
        assert_eq!(unsafe { ecosys_windows_file_receiver_finish(handle) }, 0);
        unsafe { ecosys_windows_file_receiver_free(handle); }
    }

    #[test]
    fn windows_encoded_file_offer_and_chunk_are_valid() {
        let key = [3u8; 32];
        let id = b"m1";
        let transfer = b"t-1";
        let name = b"a.txt";
        let data = [1u8, 2, 3];
        let digest = digest_hex(&data);
        let mut output = EcosysWindowsBuffer::default();
        let status = unsafe {
            ecosys_windows_encode_file_offer(
                key.as_ptr(), key.as_ptr(), id.as_ptr(), id.len(), 1,
                transfer.as_ptr(), transfer.len(), name.as_ptr(), name.len(),
                data.len() as u64, 1, digest.as_ptr(), digest.len(), &mut output,
            )
        };
        assert_eq!(status, 0);
        let encoded = unsafe { std::slice::from_raw_parts(output.data, output.len).to_vec() };
        unsafe { ecosys_windows_buffer_free(output); }
        let parsed = ValidatedMessage::parse(&encoded).unwrap();
        assert_eq!(parsed.kind, MessageKind::FileOffer);
        assert_eq!(parsed.payload["fileName"], "a.txt");
        assert_eq!(parsed.payload["sha256"], digest);

        let mut output = EcosysWindowsBuffer::default();
        let status = unsafe {
            ecosys_windows_encode_file_chunk(
                key.as_ptr(), id.as_ptr(), id.len(), 2,
                transfer.as_ptr(), transfer.len(), 0, data.as_ptr(), data.len(), &mut output,
            )
        };
        assert_eq!(status, 0);
        let encoded = unsafe { std::slice::from_raw_parts(output.data, output.len).to_vec() };
        unsafe { ecosys_windows_buffer_free(output); }
        let parsed = ValidatedMessage::parse(&encoded).unwrap();
        assert_eq!(parsed.kind, MessageKind::FileChunk);
        assert_eq!(parsed.payload["data"], "AQID");
    }

    #[test]
    fn windows_clipboard_exports_forward_to_the_shared_encoders() {
        let key = [7u8; 32];
        let id = b"clip-win";
        let text = "Hallo von Windows";
        let mut output = EcosysWindowsBuffer::default();
        let status = unsafe {
            ecosys_windows_encode_clipboard_set(
                key.as_ptr(), id.as_ptr(), id.len(), 11,
                text.as_ptr(), text.len(), &mut output,
            )
        };
        assert_eq!(status, 0);
        let encoded = unsafe { std::slice::from_raw_parts(output.data, output.len).to_vec() };
        unsafe { ecosys_windows_buffer_free(output); }
        let parsed = ValidatedMessage::parse(&encoded).unwrap();
        assert_eq!(parsed.kind, MessageKind::ClipboardSet);
        assert_eq!(parsed.payload["text"], text);

        let mut output = EcosysWindowsBuffer::default();
        let status = unsafe {
            ecosys_windows_encode_clipboard_state(
                key.as_ptr(), id.as_ptr(), id.len(), 12, 0, 65_536, &mut output,
            )
        };
        assert_eq!(status, 0);
        let encoded = unsafe { std::slice::from_raw_parts(output.data, output.len).to_vec() };
        unsafe { ecosys_windows_buffer_free(output); }
        let parsed = ValidatedMessage::parse(&encoded).unwrap();
        assert_eq!(parsed.kind, MessageKind::ClipboardState);
        assert_eq!(parsed.payload["enabled"], false);
        assert_eq!(parsed.payload["maxChars"], 65_536);
    }

    #[test]
    fn windows_device_id_export_forwards_and_rejects_null() {
        let key = [13u8; 32];
        let mut output = EcosysWindowsBuffer::default();
        let status = unsafe { ecosys_windows_device_id_from_static_key(key.as_ptr(), &mut output) };
        assert_eq!(status, 0);
        let id = String::from_utf8(unsafe { std::slice::from_raw_parts(output.data, output.len).to_vec() }).unwrap();
        unsafe { ecosys_windows_buffer_free(output); }
        assert_eq!(id, crate::message::device_id_from_static_key(&key));
        assert!(id.starts_with("noise-"));
        assert_eq!(id.len(), 70);

        let mut output = EcosysWindowsBuffer::default();
        let status = unsafe { ecosys_windows_device_id_from_static_key(std::ptr::null(), &mut output) };
        assert_eq!(status, 1);
        assert!(output.data.is_null());
        let status = unsafe { ecosys_windows_device_id_from_static_key(key.as_ptr(), std::ptr::null_mut()) };
        assert_eq!(status, 1);
    }

    #[test]
    fn windows_encode_file_ack_and_chunk_disposition() {
        let key = [5u8; 32];
        let id = b"m-ack";
        let transfer = b"t-ack";
        let mut output = EcosysWindowsBuffer::default();
        let status = unsafe {
            ecosys_windows_encode_file_ack(
                key.as_ptr(), id.as_ptr(), id.len(), 7,
                transfer.as_ptr(), transfer.len(), 3, &mut output,
            )
        };
        assert_eq!(status, 0);
        let encoded = unsafe { std::slice::from_raw_parts(output.data, output.len).to_vec() };
        unsafe { ecosys_windows_buffer_free(output); }
        let parsed = ValidatedMessage::parse(&encoded).unwrap();
        assert_eq!(parsed.kind, MessageKind::FileAck);
        assert_eq!(parsed.payload["transferId"], "t-ack");
        assert_eq!(parsed.payload["index"], 3);

        let data = b"windows duplicate";
        let digest = digest_hex(data);
        let handle = unsafe {
            ecosys_windows_file_receiver_new(
                transfer.as_ptr(), transfer.len(), b"a.txt".as_ptr(), 5,
                data.len() as u64, 1, digest.as_ptr(), digest.len(),
            )
        };
        assert!(!handle.is_null());
        assert_eq!(unsafe { ecosys_windows_file_receiver_accept(handle) }, 0);
        let mut disposition = 9u8;
        assert_eq!(
            unsafe {
                ecosys_windows_file_receiver_accept_chunk_ex(
                    handle, 0, data.as_ptr(), data.len(), &mut disposition,
                )
            },
            0
        );
        assert_eq!(disposition, 0);
        assert_eq!(
            unsafe {
                ecosys_windows_file_receiver_accept_chunk_ex(
                    handle, 0, data.as_ptr(), data.len(), &mut disposition,
                )
            },
            0
        );
        assert_eq!(disposition, 1);
        assert_eq!(unsafe { ecosys_windows_file_receiver_finish(handle) }, 0);
        unsafe { ecosys_windows_file_receiver_free(handle); }
    }
}
