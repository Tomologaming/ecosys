//! Windows-named exports for the shared C ABI.
//!
//! The implementation deliberately forwards to the same audited FFI state
//! machine used by iOS. This keeps Noise behavior identical across shells;
//! Windows only owns persistence, UI and transport orchestration.

use crate::ios_ffi::{
    self, EcosysIOSBuffer, EcosysIOSHandshake, EcosysIOSPending, EcosysIOSSession,
};

pub type EcosysWindowsBuffer = EcosysIOSBuffer;
pub type EcosysWindowsHandshake = EcosysIOSHandshake;
pub type EcosysWindowsPending = EcosysIOSPending;
pub type EcosysWindowsSession = EcosysIOSSession;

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

/// Zeroizes and releases a buffer returned from this ABI.
#[no_mangle]
pub unsafe extern "C" fn ecosys_windows_buffer_free(buffer: EcosysWindowsBuffer) {
    unsafe { ios_ffi::ecosys_ios_buffer_free(buffer) }
}
