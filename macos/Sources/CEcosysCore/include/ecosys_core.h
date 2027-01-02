#ifndef ECOSYS_CORE_H
#define ECOSYS_CORE_H

/*
 * C ABI of the shared Ecosys Rust core (core/).
 *
 * This header mirrors the existing `ecosys_ios_*` exports that are compiled
 * into the shared static library for every Apple target. The macOS app links
 * the same Noise XX state machine, SAS derivation, encrypted pairing
 * confirmation, trust authorization, authenticated frame encryption and
 * consent-gated file receiver as the iOS client. The platform shell only owns
 * Keychain storage, UI and TCP transport.
 */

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
int32_t ecosys_ios_device_id_from_static_key(
    const uint8_t *static_key, EcosysIOSBuffer *output);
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

/* Zeroizes and releases every buffer returned by this ABI. */
void ecosys_ios_buffer_free(EcosysIOSBuffer buffer);

#ifdef __cplusplus
}
#endif

#endif /* ECOSYS_CORE_H */
