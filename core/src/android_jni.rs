//! Narrow JNI boundary for the Android shell.
//!
//! The platform owns persistence and UI decisions. This module owns every
//! Noise state transition and never exposes a plaintext fallback.
use jni::{
    objects::{JByteArray, JObject, JString},
    sys::{jboolean, jbyteArray, jlong, jstring},
    JNIEnv,
};
use std::{
    panic::{catch_unwind, AssertUnwindSafe},
    ptr,
};
use zeroize::{Zeroize, Zeroizing};
use crate::{
    generate_static_keypair, CoreError, HandshakeRole, InMemoryTrustStore,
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
