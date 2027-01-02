#ifndef ECOSYS_CORE_H
#define ECOSYS_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct EcosysIOSHandshake EcosysIOSHandshake;
typedef struct EcosysIOSPending EcosysIOSPending;
typedef struct EcosysIOSSession EcosysIOSSession;
typedef struct EcosysIOSFileReceiver EcosysIOSFileReceiver;
typedef struct EcosysIOSBleWriter EcosysIOSBleWriter;
typedef struct EcosysIOSBleReassembler EcosysIOSBleReassembler;

typedef struct EcosysIOSBuffer {
    uint8_t *data;
    size_t len;
} EcosysIOSBuffer;

uint32_t ecosys_ios_abi_version(void);
int32_t ecosys_ios_identity_generate(uint8_t *public_key_out, uint8_t *private_key_out);

EcosysIOSHandshake *ecosys_ios_handshake_new(
    uint32_t role,
    const uint8_t *private_key,
    size_t private_key_len
);
uint8_t ecosys_ios_handshake_is_finished(const EcosysIOSHandshake *handle);
int32_t ecosys_ios_handshake_write(
    EcosysIOSHandshake *handle,
    const uint8_t *payload,
    size_t payload_len,
    EcosysIOSBuffer *output
);
int32_t ecosys_ios_handshake_read(
    EcosysIOSHandshake *handle,
    const uint8_t *message,
    size_t message_len,
    EcosysIOSBuffer *output
);
int32_t ecosys_ios_handshake_finish(
    EcosysIOSHandshake *handle,
    EcosysIOSPending **pending_out
);
void ecosys_ios_handshake_free(EcosysIOSHandshake *handle);

int32_t ecosys_ios_pending_remote_static(const EcosysIOSPending *handle, uint8_t *output);
int32_t ecosys_ios_pending_pairing_code(const EcosysIOSPending *handle, uint32_t *output);
int32_t ecosys_ios_pending_send_confirmation(
    EcosysIOSPending *handle,
    uint8_t local_confirmed,
    EcosysIOSBuffer *output
);
int32_t ecosys_ios_pending_send_rejection(
    EcosysIOSPending *handle,
    EcosysIOSBuffer *output
);
int32_t ecosys_ios_pending_receive_confirmation(
    EcosysIOSPending *handle,
    const uint8_t *message,
    size_t message_len
);
int32_t ecosys_ios_pending_authorize(
    EcosysIOSPending *handle,
    const uint8_t *pinned_keys,
    size_t pinned_keys_len,
    EcosysIOSSession **session_out
);
void ecosys_ios_pending_free(EcosysIOSPending *handle);

int32_t ecosys_ios_session_remote_static(const EcosysIOSSession *handle, uint8_t *output);
int32_t ecosys_ios_session_encrypt_frame(
    EcosysIOSSession *handle,
    const uint8_t *plaintext,
    size_t plaintext_len,
    EcosysIOSBuffer *output
);
int32_t ecosys_ios_session_decrypt_frame(
    EcosysIOSSession *handle,
    const uint8_t *frame,
    size_t frame_len,
    EcosysIOSBuffer *output
);
int32_t ecosys_ios_encode_text_message(
    const uint8_t *local_static_key, const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms, const uint8_t *text, size_t text_len, EcosysIOSBuffer *output);
int32_t ecosys_ios_device_id_from_static_key(
    const uint8_t *static_key, EcosysIOSBuffer *output);
int32_t ecosys_ios_encode_clipboard_set(
    const uint8_t *local_static_key, const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms, const uint8_t *text, size_t text_len, EcosysIOSBuffer *output);
int32_t ecosys_ios_encode_clipboard_state(
    const uint8_t *local_static_key, const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms, uint8_t enabled, uint32_t max_chars, EcosysIOSBuffer *output);
int32_t ecosys_ios_encode_delivery_receipt(
    const uint8_t *local_static_key, const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms, const uint8_t *received_message_id, size_t received_message_id_len,
    EcosysIOSBuffer *output);
int32_t ecosys_ios_encode_file_offer(
    const uint8_t *local_static_key, const uint8_t *local_noise_private_key,
    const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms, const uint8_t *transfer_id, size_t transfer_id_len,
    const uint8_t *file_name, size_t file_name_len, uint64_t size, uint32_t chunks,
    const uint8_t *sha256, size_t sha256_len, EcosysIOSBuffer *output);
int32_t ecosys_ios_encode_device_announce(
    const uint8_t *local_static_key, const uint8_t *local_noise_private_key,
    const uint8_t *message_id, size_t message_id_len, int64_t timestamp_ms,
    const uint8_t *device_name, size_t device_name_len,
    const uint8_t *platform, size_t platform_len,
    const uint8_t *official_version, size_t official_version_len,
    const uint8_t *official_artifact_sha256, size_t official_artifact_sha256_len,
    const uint8_t *official_signature, size_t official_signature_len,
    EcosysIOSBuffer *output);
int32_t ecosys_ios_device_signing_public_key(
    const uint8_t *local_noise_private_key, EcosysIOSBuffer *output);
int32_t ecosys_ios_verify_ed25519(
    const uint8_t *public_key_hex, size_t public_key_hex_len,
    const uint8_t *message, size_t message_len,
    const uint8_t *signature_hex, size_t signature_hex_len);
int32_t ecosys_ios_verify_official_claim(
    const uint8_t *platform, size_t platform_len,
    const uint8_t *version, size_t version_len,
    const uint8_t *artifact_sha256, size_t artifact_sha256_len,
    const uint8_t *signature_hex, size_t signature_hex_len);
int32_t ecosys_ios_verify_file_signature(
    const uint8_t *signer_hex, size_t signer_hex_len,
    const uint8_t *transfer_id, size_t transfer_id_len,
    const uint8_t *file_name, size_t file_name_len,
    uint64_t size, uint32_t chunks,
    const uint8_t *sha256, size_t sha256_len,
    const uint8_t *signature_hex, size_t signature_hex_len);
int32_t ecosys_ios_verify_device_announce(
    const uint8_t *device_id, size_t device_id_len,
    const uint8_t *signing_key_hex, size_t signing_key_hex_len,
    const uint8_t *signature_hex, size_t signature_hex_len);
int32_t ecosys_ios_verify_project_signature(
    const uint8_t *data, size_t data_len,
    const uint8_t *signature_text, size_t signature_text_len);
int32_t ecosys_ios_project_public_key(EcosysIOSBuffer *output);
int32_t ecosys_ios_encode_file_accept(
    const uint8_t *local_static_key, const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms, const uint8_t *transfer_id, size_t transfer_id_len,
    EcosysIOSBuffer *output);
int32_t ecosys_ios_encode_file_reject(
    const uint8_t *local_static_key, const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms, const uint8_t *transfer_id, size_t transfer_id_len,
    EcosysIOSBuffer *output);
int32_t ecosys_ios_encode_file_chunk(
    const uint8_t *local_static_key, const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms, const uint8_t *transfer_id, size_t transfer_id_len,
    uint32_t index, const uint8_t *data, size_t data_len, EcosysIOSBuffer *output);
int32_t ecosys_ios_encode_file_complete(
    const uint8_t *local_static_key, const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms, const uint8_t *transfer_id, size_t transfer_id_len,
    const uint8_t *sha256, size_t sha256_len, EcosysIOSBuffer *output);
int32_t ecosys_ios_session_track_outgoing_text(
    EcosysIOSSession *handle, const uint8_t *message_id, size_t message_id_len);
int32_t ecosys_ios_session_validate_message(
    EcosysIOSSession *handle,
    const uint8_t *message,
    size_t message_len
);
int32_t ecosys_ios_encode_file_message(
    const uint8_t *local_static_key,
    const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms,
    const uint8_t *message_type, size_t message_type_len,
    const uint8_t *payload_json, size_t payload_json_len,
    EcosysIOSBuffer *output);
int32_t ecosys_ios_encode_video_message(
    const uint8_t *local_static_key,
    const uint8_t *message_id, size_t message_id_len,
    int64_t timestamp_ms,
    const uint8_t *message_type, size_t message_type_len,
    const uint8_t *payload_json, size_t payload_json_len,
    EcosysIOSBuffer *output);

void ecosys_ios_session_close(EcosysIOSSession *handle);
void ecosys_ios_session_free(EcosysIOSSession *handle);

/* Consent-gated, bounded file receiver state. The caller owns quarantine I/O. */
EcosysIOSFileReceiver *ecosys_ios_file_receiver_new(
    const uint8_t *transfer_id, size_t transfer_id_len,
    const uint8_t *file_name, size_t file_name_len,
    uint64_t size, uint32_t chunks,
    const uint8_t *sha256, size_t sha256_len
);
int32_t ecosys_ios_file_receiver_accept(EcosysIOSFileReceiver *handle);
int32_t ecosys_ios_file_receiver_accept_chunk(
    EcosysIOSFileReceiver *handle, uint32_t index,
    const uint8_t *data, size_t data_len
);
/* Reports 0 for a newly accepted chunk and 1 for an identical retransmission
 * of the previous chunk that must be acknowledged without writing again. */
int32_t ecosys_ios_file_receiver_accept_chunk_ex(
    EcosysIOSFileReceiver *handle, uint32_t index,
    const uint8_t *data, size_t data_len, uint8_t *disposition_out
);
int32_t ecosys_ios_file_receiver_finish(EcosysIOSFileReceiver *handle);
void ecosys_ios_file_receiver_free(EcosysIOSFileReceiver *handle);

/* Transport-only BLE fragmentation for complete encrypted Noise frames. */
EcosysIOSBleWriter *ecosys_ios_ble_writer_new(const uint8_t *frame, size_t frame_len);
int32_t ecosys_ios_ble_writer_next(
    EcosysIOSBleWriter *handle, size_t max_packet, EcosysIOSBuffer *output);
void ecosys_ios_ble_writer_free(EcosysIOSBleWriter *handle);
EcosysIOSBleReassembler *ecosys_ios_ble_reassembler_new(void);
int32_t ecosys_ios_ble_reassembler_push(
    EcosysIOSBleReassembler *handle, const uint8_t *packet, size_t packet_len,
    EcosysIOSBuffer *output);
void ecosys_ios_ble_reassembler_free(EcosysIOSBleReassembler *handle);

/* Zeroizes and releases every buffer returned by this ABI. */
void ecosys_ios_buffer_free(EcosysIOSBuffer buffer);

#ifdef __cplusplus
}
#endif

#endif /* ECOSYS_CORE_H */
