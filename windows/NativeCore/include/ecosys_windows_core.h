#ifndef ECOSYS_WINDOWS_CORE_H
#define ECOSYS_WINDOWS_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct EcosysWindowsHandshake EcosysWindowsHandshake;
typedef struct EcosysWindowsPending EcosysWindowsPending;
typedef struct EcosysWindowsSession EcosysWindowsSession;

typedef struct EcosysWindowsBuffer {
    uint8_t *data;
    size_t len;
} EcosysWindowsBuffer;

uint32_t ecosys_windows_abi_version(void);
int32_t ecosys_windows_identity_generate(uint8_t *public_key_out, uint8_t *private_key_out);

EcosysWindowsHandshake *ecosys_windows_handshake_new(
    uint32_t role, const uint8_t *private_key, size_t private_key_len);
uint8_t ecosys_windows_handshake_is_finished(const EcosysWindowsHandshake *handle);
int32_t ecosys_windows_handshake_write(
    EcosysWindowsHandshake *handle, const uint8_t *payload, size_t payload_len,
    EcosysWindowsBuffer *output);
int32_t ecosys_windows_handshake_read(
    EcosysWindowsHandshake *handle, const uint8_t *message, size_t message_len,
    EcosysWindowsBuffer *output);
int32_t ecosys_windows_handshake_finish(
    EcosysWindowsHandshake *handle, EcosysWindowsPending **pending_out);
void ecosys_windows_handshake_free(EcosysWindowsHandshake *handle);

int32_t ecosys_windows_pending_remote_static(const EcosysWindowsPending *handle, uint8_t *output);
int32_t ecosys_windows_pending_pairing_code(const EcosysWindowsPending *handle, uint32_t *output);
int32_t ecosys_windows_pending_send_confirmation(
    EcosysWindowsPending *handle, uint8_t local_confirmed, EcosysWindowsBuffer *output);
int32_t ecosys_windows_pending_receive_confirmation(
    EcosysWindowsPending *handle, const uint8_t *message, size_t message_len);
int32_t ecosys_windows_pending_authorize(
    EcosysWindowsPending *handle, const uint8_t *pinned_keys, size_t pinned_keys_len,
    EcosysWindowsSession **session_out);
void ecosys_windows_pending_free(EcosysWindowsPending *handle);

int32_t ecosys_windows_session_remote_static(const EcosysWindowsSession *handle, uint8_t *output);
int32_t ecosys_windows_session_encrypt_frame(
    EcosysWindowsSession *handle, const uint8_t *plaintext, size_t plaintext_len,
    EcosysWindowsBuffer *output);
int32_t ecosys_windows_session_decrypt_frame(
    EcosysWindowsSession *handle, const uint8_t *frame, size_t frame_len,
    EcosysWindowsBuffer *output);
int32_t ecosys_windows_encode_text_message(
    const uint8_t *local_static_key, const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms, const uint8_t *text, size_t text_len, EcosysWindowsBuffer *output);
int32_t ecosys_windows_device_id_from_static_key(
    const uint8_t *static_key, EcosysWindowsBuffer *output);
int32_t ecosys_windows_encode_clipboard_set(
    const uint8_t *local_static_key, const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms, const uint8_t *text, size_t text_len, EcosysWindowsBuffer *output);
int32_t ecosys_windows_encode_clipboard_state(
    const uint8_t *local_static_key, const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms, uint8_t enabled, uint32_t max_chars, EcosysWindowsBuffer *output);
int32_t ecosys_windows_encode_delivery_receipt(
    const uint8_t *local_static_key, const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms, const uint8_t *received_message_id, size_t received_message_id_len,
    EcosysWindowsBuffer *output);
int32_t ecosys_windows_encode_video_message(
    const uint8_t *local_static_key,
    const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms,
    const uint8_t *message_type, size_t message_type_len,
    const uint8_t *payload_json, size_t payload_json_len,
    EcosysWindowsBuffer *output);

int32_t ecosys_windows_session_track_outgoing_text(
    EcosysWindowsSession *handle, const uint8_t *message_id, size_t message_id_len);
int32_t ecosys_windows_session_validate_message(
    EcosysWindowsSession *handle, const uint8_t *message, size_t message_len);
void ecosys_windows_session_close(EcosysWindowsSession *handle);
void ecosys_windows_session_free(EcosysWindowsSession *handle);

/* File receiver with retained duplicate disposition and resume offset query. */
int32_t ecosys_windows_encode_file_accept_offset(
    const uint8_t *local_static_key, const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms, const uint8_t *transfer_id, size_t transfer_id_len,
    uint32_t offset_chunks, EcosysWindowsBuffer *output);
int32_t ecosys_windows_file_receiver_received_chunks(
    const void *handle, uint32_t *chunks_out);

/* Zeroizes and releases buffers returned by this ABI. */
void ecosys_windows_buffer_free(EcosysWindowsBuffer buffer);

#ifdef __cplusplus
}
#endif

#endif /* ECOSYS_WINDOWS_CORE_H */
