//! Narrow JNI boundary for the Android shell.
//!
//! The platform owns persistence and UI decisions. This module owns every
//! Noise state transition and never exposes a plaintext fallback.
use jni::{
    objects::{JByteArray, JObject, JString},
    sys::{jboolean, jbyteArray, jint, jlong, jstring},
    JNIEnv,
};
use std::{
    panic::{catch_unwind, AssertUnwindSafe},
    ptr,
};
use zeroize::{Zeroize, Zeroizing};
use crate::{
    file_transfer::{FileOffer, FileTransferReceiver},
    generate_static_keypair,
    known_devices::{KeyStatus, KnownDevice, KnownDevices, RememberOutcome},
    CoreError, HandshakeRole, InMemoryTrustStore,
    NoiseHandshake, PendingSession, SecureSession, TrustStore,
};

fn bytes(env: &mut JNIEnv, value: JByteArray) -> Result<Vec<u8>, CoreError> {
    env.convert_byte_array(&value).map_err(|_| CoreError::InvalidState)
}

fn byte_array(env: &mut JNIEnv, value: &[u8]) -> jbyteArray {
    env.byte_array_from_slice(value)
        .map(|array| array.into_raw())
        .unwrap_or(ptr::null_mut())
}

fn string(env: &mut JNIEnv, value: &str) -> jstring {
    env.new_string(value)
        .map(|value| value.into_raw())
        .unwrap_or(ptr::null_mut())
}

fn with_handshake<R>(handle: jlong, operation: impl FnOnce(&mut NoiseHandshake) -> R) -> Option<R> {
    if handle == 0 { return None; }
    // The JNI owner serializes calls and frees each opaque handle exactly once.
    unsafe { Some(operation(&mut *(handle as *mut NoiseHandshake))) }
}

fn with_pending<R>(handle: jlong, operation: impl FnOnce(&mut PendingSession) -> R) -> Option<R> {
    if handle == 0 { return None; }
    unsafe { Some(operation(&mut *(handle as *mut PendingSession))) }
}

fn with_session<R>(handle: jlong, operation: impl FnOnce(&mut SecureSession) -> R) -> Option<R> {
    if handle == 0 { return None; }
    unsafe { Some(operation(&mut *(handle as *mut SecureSession))) }
}

fn with_file_receiver<R>(handle: jlong, operation: impl FnOnce(&mut FileTransferReceiver) -> R) -> Option<R> {
    if handle == 0 { return None; }
    unsafe { Some(operation(&mut *(handle as *mut FileTransferReceiver))) }
}

fn key32(env: &mut JNIEnv, local_key: JByteArray) -> Option<[u8; 32]> {
    let key = bytes(env, local_key).ok()?;
    key.try_into().ok()
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeGenerateIdentity(
    mut env: JNIEnv,
    _this: JObject,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let identity = generate_static_keypair().ok()?;
        let mut output = Zeroizing::new(Vec::with_capacity(64));
        output.extend_from_slice(identity.public_key());
        output.extend_from_slice(identity.private_key());
        Some(byte_array(&mut env, &output))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeCreateHandshake(
    mut env: JNIEnv,
    _this: JObject,
    role: i32,
    private_key: JByteArray,
) -> jlong {
    catch_unwind(AssertUnwindSafe(|| {
        let mut encoded_key = bytes(&mut env, private_key).ok()?;
        if encoded_key.len() != 32 {
            encoded_key.zeroize();
            return None;
        }
        let key: Zeroizing<[u8; 32]> = Zeroizing::new(encoded_key.as_slice().try_into().ok()?);
        encoded_key.zeroize();
        let role = match role {
            0 => HandshakeRole::Initiator,
            1 => HandshakeRole::Responder,
            _ => return None,
        };
        let handshake = NoiseHandshake::new(role, &key).ok()?;
        Some(Box::into_raw(Box::new(handshake)) as jlong)
    })).ok().flatten().unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeHandshakeWrite(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    payload: JByteArray,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let payload = bytes(&mut env, payload).ok()?;
        let output = with_handshake(handle, |handshake| handshake.write_message(&payload).ok())??;
        Some(byte_array(&mut env, &output))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeHandshakeRead(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    message: JByteArray,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let message = bytes(&mut env, message).ok()?;
        let output = with_handshake(handle, |handshake| handshake.read_message(&message).ok())??;
        Some(byte_array(&mut env, &output))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeHandshakeFinished(
    _env: JNIEnv,
    _this: JObject,
    handle: jlong,
) -> jboolean {
    catch_unwind(AssertUnwindSafe(|| {
        with_handshake(handle, |value| value.is_finished() as jboolean).unwrap_or(0)
    })).unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeFinishHandshake(
    _env: JNIEnv,
    _this: JObject,
    handle: jlong,
) -> jlong {
    catch_unwind(AssertUnwindSafe(|| {
        if handle == 0 { return 0; }
        let handshake = unsafe { Box::from_raw(handle as *mut NoiseHandshake) };
        match handshake.finish() {
            Ok(pending) => Box::into_raw(Box::new(pending)) as jlong,
            Err(_) => 0,
        }
    })).unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativePendingPairingCode(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
) -> jstring {
    catch_unwind(AssertUnwindSafe(|| {
        let pending = with_pending(handle, |value| value.pairing_code().display())?;
        Some(string(&mut env, &pending))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativePendingRemoteStaticKey(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let remote_key = with_pending(handle, |pending| *pending.remote_static_key())?;
        Some(byte_array(&mut env, &remote_key))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeSendPairConfirmation(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    approved: jboolean,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let output = with_pending(handle, |pending| pending.send_pair_confirmation(approved != 0).ok())??;
        Some(byte_array(&mut env, &output))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeSendPairRejection(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let output = with_pending(handle, |pending| pending.send_pair_rejection().ok())??;
        Some(byte_array(&mut env, &output))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeReceivePairConfirmation(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    message: JByteArray,
) -> jboolean {
    catch_unwind(AssertUnwindSafe(|| {
        let message = bytes(&mut env, message).ok()?;
        with_pending(handle, |pending| pending.receive_pair_confirmation(&message).ok())??;
        Some(1)
    })).ok().flatten().unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeAuthorize(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    trusted_keys_flat: JByteArray,
) -> jlong {
    catch_unwind(AssertUnwindSafe(|| {
        if handle == 0 { return None; }
        // Authorization consumes the pending handle on every path, including
        // malformed trust-store input, so the Kotlin owner can never leak it.
        let pending = unsafe { Box::from_raw(handle as *mut PendingSession) };
        let encoded = bytes(&mut env, trusted_keys_flat).ok()?;
        if encoded.len() % 32 != 0 || encoded.len() > 32 * 128 { return None; }

        let mut store = InMemoryTrustStore::default();
        for key in encoded.chunks_exact(32) {
            let key: [u8; 32] = key.try_into().ok()?;
            store.remember(key).ok()?;
        }
        let session = pending.authorize(&mut store).ok()?;
        Some(Box::into_raw(Box::new(session)) as jlong)
    })).ok().flatten().unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeSessionRemoteStaticKey(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let remote_key = with_session(handle, |session| *session.remote_static_key())?;
        Some(byte_array(&mut env, &remote_key))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeEncrypt(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    plaintext: JByteArray,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let plaintext = Zeroizing::new(bytes(&mut env, plaintext).ok()?);
        let ciphertext = with_session(handle, |session| session.encrypt(&plaintext).ok())??;
        Some(byte_array(&mut env, &ciphertext))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeDecrypt(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    ciphertext: JByteArray,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let ciphertext = bytes(&mut env, ciphertext).ok()?;
        let plaintext = Zeroizing::new(with_session(handle, |session| session.decrypt(&ciphertext).ok())??);
        Some(byte_array(&mut env, &plaintext))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeSessionEncryptFrame(
    mut env: JNIEnv, _this: JObject, handle: jlong, plaintext: JByteArray,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let plaintext = Zeroizing::new(bytes(&mut env, plaintext).ok()?);
        let frame = with_session(handle, |session| session.encrypt_frame(&plaintext).ok())??;
        Some(byte_array(&mut env, &frame))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeSessionDecryptFrame(
    mut env: JNIEnv, _this: JObject, handle: jlong, frame: JByteArray,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let frame = bytes(&mut env, frame).ok()?;
        let plaintext = Zeroizing::new(with_session(handle, |session| session.decrypt_frame(&frame).ok())??);
        Some(byte_array(&mut env, &plaintext))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeSessionValidateMessage(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    message: JByteArray,
) -> jboolean {
    catch_unwind(AssertUnwindSafe(|| {
        let message = bytes(&mut env, message).ok()?;
        with_session(handle, |session| {
            session.validate_message(&message).is_ok()
        }).map(|valid| if valid { 1 } else { 0 }).or(Some(0))
    })).ok().flatten().unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeEncodeTextMessage(
    mut env: JNIEnv, _this: JObject, local_key: JByteArray, message_id: JString,
    timestamp_ms: jlong, text: JString,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let key = bytes(&mut env, local_key).ok()?;
        let key: [u8; 32] = key.try_into().ok()?;
        let id: String = env.get_string(&message_id).ok()?.into();
        let body: String = env.get_string(&text).ok()?.into();
        let encoded = crate::message::encode_text_message(&id, &key, timestamp_ms, &body).ok()?;
        Some(byte_array(&mut env, &encoded))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeEncodeClipboardSet(
    mut env: JNIEnv, _this: JObject, local_key: JByteArray, message_id: JString,
    timestamp_ms: jlong, text: JString,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let key = key32(&mut env, local_key)?;
        let id: String = env.get_string(&message_id).ok()?.into();
        let body: String = env.get_string(&text).ok()?.into();
        let encoded = crate::message::encode_clipboard_set(&id, &key, timestamp_ms, &body).ok()?;
        Some(byte_array(&mut env, &encoded))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeEncodeClipboardState(
    mut env: JNIEnv, _this: JObject, local_key: JByteArray, message_id: JString,
    timestamp_ms: jlong, enabled: jboolean, max_chars: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let key = key32(&mut env, local_key)?;
        let id: String = env.get_string(&message_id).ok()?.into();
        let max_chars = u32::try_from(max_chars).ok()?;
        let encoded = crate::message::encode_clipboard_state(&id, &key, timestamp_ms, enabled != 0, max_chars).ok()?;
        Some(byte_array(&mut env, &encoded))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

fn device_id_from_static_key_bytes(static_key: &[u8]) -> Option<String> {
    let key: [u8; 32] = static_key.try_into().ok()?;
    Some(crate::message::device_id_from_static_key(&key))
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeDeviceIdFromStaticKey(
    mut env: JNIEnv, _this: JObject, static_key: JByteArray,
) -> jstring {
    catch_unwind(AssertUnwindSafe(|| {
        let static_key = bytes(&mut env, static_key).ok()?;
        let id = device_id_from_static_key_bytes(&static_key)?;
        Some(string(&mut env, &id))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeEncodeDeliveryReceipt(
    mut env: JNIEnv, _this: JObject, local_key: JByteArray, message_id: JString,
    timestamp_ms: jlong, received_message_id: JString,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let key = bytes(&mut env, local_key).ok()?;
        let key: [u8; 32] = key.try_into().ok()?;
        let id: String = env.get_string(&message_id).ok()?.into();
        let received: String = env.get_string(&received_message_id).ok()?.into();
        let encoded = crate::message::encode_delivery_receipt(&id, &key, timestamp_ms, &received).ok()?;
        Some(byte_array(&mut env, &encoded))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeSessionTrackOutgoingText(
    mut env: JNIEnv, _this: JObject, handle: jlong, message_id: JString,
) -> jboolean {
    catch_unwind(AssertUnwindSafe(|| {
        let id: String = env.get_string(&message_id).ok()?.into();
        with_session(handle, |session| session.record_outgoing_text(&id).is_ok())
            .map(|ok| if ok { 1 } else { 0 }).or(Some(0))
    })).ok().flatten().unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeEncodeFileOffer(
    mut env: JNIEnv,
    _this: JObject,
    local_key: JByteArray,
    message_id: JString,
    timestamp_ms: jlong,
    transfer_id: JString,
    file_name: JString,
    size: jlong,
    chunks: jint,
    sha256: JString,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let key = key32(&mut env, local_key)?;
        let id: String = env.get_string(&message_id).ok()?.into();
        let transfer: String = env.get_string(&transfer_id).ok()?.into();
        let name: String = env.get_string(&file_name).ok()?.into();
        let digest: String = env.get_string(&sha256).ok()?.into();
        if size < 0 || chunks < 0 { return None; }
        let offer = FileOffer {
            transfer_id: transfer,
            file_name: name,
            size: size as u64,
            chunks: chunks as u32,
            sha256: digest,
        };
        let encoded = crate::message::encode_file_offer(&id, &key, timestamp_ms, &offer).ok()?;
        Some(byte_array(&mut env, &encoded))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeEncodeFileAccept(
    mut env: JNIEnv,
    _this: JObject,
    local_key: JByteArray,
    message_id: JString,
    timestamp_ms: jlong,
    transfer_id: JString,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let key = key32(&mut env, local_key)?;
        let id: String = env.get_string(&message_id).ok()?.into();
        let transfer: String = env.get_string(&transfer_id).ok()?.into();
        let encoded = crate::message::encode_file_accept(&id, &key, timestamp_ms, &transfer).ok()?;
        Some(byte_array(&mut env, &encoded))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeEncodeFileReject(
    mut env: JNIEnv,
    _this: JObject,
    local_key: JByteArray,
    message_id: JString,
    timestamp_ms: jlong,
    transfer_id: JString,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let key = key32(&mut env, local_key)?;
        let id: String = env.get_string(&message_id).ok()?.into();
        let transfer: String = env.get_string(&transfer_id).ok()?.into();
        let encoded = crate::message::encode_file_reject(&id, &key, timestamp_ms, &transfer).ok()?;
        Some(byte_array(&mut env, &encoded))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeEncodeFileChunk(
    mut env: JNIEnv,
    _this: JObject,
    local_key: JByteArray,
    message_id: JString,
    timestamp_ms: jlong,
    transfer_id: JString,
    index: jint,
    data: JByteArray,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        if index < 0 { return None; }
        let key = key32(&mut env, local_key)?;
        let id: String = env.get_string(&message_id).ok()?.into();
        let transfer: String = env.get_string(&transfer_id).ok()?.into();
        let data = Zeroizing::new(bytes(&mut env, data).ok()?);
        let encoded = crate::message::encode_file_chunk(
            &id, &key, timestamp_ms, &transfer, index as u32, &data,
        ).ok()?;
        Some(byte_array(&mut env, &encoded))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeEncodeFileComplete(
    mut env: JNIEnv,
    _this: JObject,
    local_key: JByteArray,
    message_id: JString,
    timestamp_ms: jlong,
    transfer_id: JString,
    sha256: JString,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let key = key32(&mut env, local_key)?;
        let id: String = env.get_string(&message_id).ok()?.into();
        let transfer: String = env.get_string(&transfer_id).ok()?.into();
        let digest: String = env.get_string(&sha256).ok()?.into();
        let encoded = crate::message::encode_file_complete(&id, &key, timestamp_ms, &transfer, &digest).ok()?;
        Some(byte_array(&mut env, &encoded))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeFileReceiverNew(
    mut env: JNIEnv,
    _this: JObject,
    transfer_id: JString,
    file_name: JString,
    size: jlong,
    chunks: jint,
    sha256: JString,
) -> jlong {
    catch_unwind(AssertUnwindSafe(|| {
        if size < 0 || chunks < 0 { return None; }
        let transfer: String = env.get_string(&transfer_id).ok()?.into();
        let name: String = env.get_string(&file_name).ok()?.into();
        let digest: String = env.get_string(&sha256).ok()?.into();
        let offer = FileOffer {
            transfer_id: transfer,
            file_name: name,
            size: size as u64,
            chunks: chunks as u32,
            sha256: digest,
        };
        let receiver = FileTransferReceiver::new(offer).ok()?;
        Some(Box::into_raw(Box::new(receiver)) as jlong)
    })).ok().flatten().unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeFileReceiverAccept(
    _env: JNIEnv,
    _this: JObject,
    handle: jlong,
) -> jboolean {
    catch_unwind(AssertUnwindSafe(|| {
        with_file_receiver(handle, |receiver| receiver.accept().is_ok())
            .map(|ok| if ok { 1 } else { 0 })
            .unwrap_or(0)
    })).unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeFileReceiverAcceptChunk(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    index: jint,
    data: JByteArray,
) -> jboolean {
    catch_unwind(AssertUnwindSafe(|| {
        if index < 0 { return 0; }
        let Ok(raw) = bytes(&mut env, data) else { return 0; };
        let data = Zeroizing::new(raw);
        with_file_receiver(handle, |receiver| receiver.accept_chunk(index as u32, &data).is_ok())
            .map(|ok| if ok { 1 } else { 0 })
            .unwrap_or(0)
    })).unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeFileReceiverFinish(
    _env: JNIEnv,
    _this: JObject,
    handle: jlong,
) -> jboolean {
    catch_unwind(AssertUnwindSafe(|| {
        with_file_receiver(handle, |receiver| receiver.finish().is_ok())
            .map(|ok| if ok { 1 } else { 0 })
            .unwrap_or(0)
    })).unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeFileReceiverFree(
    _env: JNIEnv,
    _this: JObject,
    handle: jlong,
) {
    if handle != 0 {
        let _ = catch_unwind(AssertUnwindSafe(|| unsafe {
            drop(Box::from_raw(handle as *mut FileTransferReceiver));
        }));
    }
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeFreeHandshake(
    _env: JNIEnv, _this: JObject, handle: jlong,
) {
    if handle != 0 {
        let _ = catch_unwind(AssertUnwindSafe(|| unsafe {
            drop(Box::from_raw(handle as *mut NoiseHandshake));
        }));
    }
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeFreePending(
    _env: JNIEnv, _this: JObject, handle: jlong,
) {
    if handle != 0 {
        let _ = catch_unwind(AssertUnwindSafe(|| unsafe {
            drop(Box::from_raw(handle as *mut PendingSession));
        }));
    }
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeNoise_nativeFreeSession(
    _env: JNIEnv, _this: JObject, handle: jlong,
) {
    if handle != 0 {
        let _ = catch_unwind(AssertUnwindSafe(|| unsafe {
            drop(Box::from_raw(handle as *mut SecureSession));
        }));
    }
}

// ---------------------------------------------------------- known devices
//
// The Android shell opens the store at an app-private file inside its user
// profile (`filesDir/known-devices.json`). The same Rust store and JSON format
// are used on every platform.

fn with_known_devices<R>(handle: jlong, operation: impl FnOnce(&mut KnownDevices) -> R) -> Option<R> {
    if handle == 0 { return None; }
    unsafe { Some(operation(&mut *(handle as *mut KnownDevices))) }
}

fn jstring_text(env: &mut JNIEnv, value: &JString) -> Option<String> {
    if value.is_null() { return None; }
    let text: String = env.get_string(value).ok()?.into();
    Some(text)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeKnownDevices_nativeOpen(
    mut env: JNIEnv,
    _this: JObject,
    path: JString,
) -> jlong {
    catch_unwind(AssertUnwindSafe(|| {
        let path = jstring_text(&mut env, &path)?;
        let store = if path.trim().is_empty() {
            KnownDevices::in_memory()
        } else {
            KnownDevices::open(path)
        };
        Some(Box::into_raw(Box::new(store)) as jlong)
    })).ok().flatten().unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeKnownDevices_nativeList(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
) -> jstring {
    catch_unwind(AssertUnwindSafe(|| {
        let json = with_known_devices(handle, |store| store.snapshot_json())?;
        Some(string(&mut env, &json))
    })).ok().flatten().unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeKnownDevices_nativeKeyStatus(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    id: JString,
    public_key: JByteArray,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let id = jstring_text(&mut env, &id)?;
        let key_raw = bytes(&mut env, public_key).ok()?;
        let key: [u8; 32] = key_raw.try_into().ok()?;
        let status = with_known_devices(handle, |store| store.key_status(&id, &key))?;
        Some(match status {
            KeyStatus::Unknown => 0,
            KeyStatus::Matches => 1,
            KeyStatus::Changed => 2,
        })
    })).ok().flatten().unwrap_or(-1)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeKnownDevices_nativeRemember(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    id: JString,
    name: JString,
    platform: JString,
    public_key: JByteArray,
    address: JString,
    now_ms: jlong,
    replace_changed_key: jboolean,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let id = jstring_text(&mut env, &id)?;
        let name = jstring_text(&mut env, &name)?;
        let platform = jstring_text(&mut env, &platform)?;
        let address = if address.is_null() { None } else { Some(jstring_text(&mut env, &address)?) };
        let key_raw = bytes(&mut env, public_key).ok()?;
        let key: [u8; 32] = key_raw.try_into().ok()?;
        let device = KnownDevice {
            id,
            name,
            platform,
            public_key: key,
            last_address: address,
            last_connected_at: now_ms,
        };
        let outcome = with_known_devices(handle, |store| store.remember(device, replace_changed_key != 0))?;
        Some(match outcome {
            Ok(RememberOutcome::Added) => 0,
            Ok(RememberOutcome::Updated) => 1,
            Ok(RememberOutcome::Unchanged) => 2,
            Ok(RememberOutcome::KeyChangedRequiresConfirmation) => 3,
            Err(CoreError::TrustStore(_)) => {
                // A full store is reported as a storage failure; the caller
                // must not drop confirmed devices silently.
                return Some(4);
            }
            Err(_) => -2,
        })
    })).ok().flatten().unwrap_or(-1)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeKnownDevices_nativeRename(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    id: JString,
    name: JString,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let id = jstring_text(&mut env, &id)?;
        let name = jstring_text(&mut env, &name)?;
        if id.trim().is_empty() || name.trim().is_empty() { return Some(2); }
        let result = with_known_devices(handle, |store| store.rename(&id, &name))?;
        Some(match result {
            Ok(true) => 0,
            Ok(false) => 1,
            Err(_) => 3,
        })
    })).ok().flatten().unwrap_or(2)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeKnownDevices_nativeForget(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    id: JString,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let id = jstring_text(&mut env, &id)?;
        if id.trim().is_empty() { return Some(2); }
        let result = with_known_devices(handle, |store| store.forget(&id))?;
        Some(match result {
            Ok(true) => 0,
            Ok(false) => 1,
            Err(_) => 3,
        })
    })).ok().flatten().unwrap_or(2)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeKnownDevices_nativeRecordConnection(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    id: JString,
    address: JString,
    now_ms: jlong,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let id = jstring_text(&mut env, &id)?;
        if id.trim().is_empty() { return Some(2); }
        let address = if address.is_null() { None } else { Some(jstring_text(&mut env, &address)?) };
        let result = with_known_devices(handle, |store| store.record_connection(&id, address.as_deref(), now_ms))?;
        Some(match result {
            Ok(true) => 0,
            Ok(false) => 1,
            Err(_) => 3,
        })
    })).ok().flatten().unwrap_or(2)
}

#[no_mangle]
pub extern "system" fn Java_com_tomologaming_ecosys_NativeKnownDevices_nativeFree(
    _env: JNIEnv,
    _this: JObject,
    handle: jlong,
) {
    if handle != 0 {
        let _ = catch_unwind(AssertUnwindSafe(|| unsafe {
            drop(Box::from_raw(handle as *mut KnownDevices));
        }));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn android_device_id_helper_derives_noise_id_and_rejects_wrong_lengths() {
        let key = [17u8; 32];
        let id = device_id_from_static_key_bytes(&key).unwrap();
        assert_eq!(id, crate::message::device_id_from_static_key(&key));
        assert!(id.starts_with("noise-"));
        assert_eq!(id.len(), 70);
        assert!(id[6..].bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)));
        assert!(device_id_from_static_key_bytes(&[]).is_none());
        assert!(device_id_from_static_key_bytes(&[0u8; 31]).is_none());
        assert!(device_id_from_static_key_bytes(&[0u8; 33]).is_none());
    }
}
