//! Client integrity primitives: project-signed builds and updates, device
//! signing keys bound to the Noise static key, and signed file digests.
//!
//! Project signatures use Ed25519 with a release key whose public half is
//! committed in `security/ecosys-release-public-key.txt`. The private key is
//! never stored in the repository; release workflows read it from a secret.
//!
//! Device signing keys are derived deterministically from the device's Noise
//! static private key. The derived Ed25519 public key is announced inside the
//! authenticated Noise session (`device.announce`) and pinned per peer, so a
//! file checksum stays bound to the device key exchanged during pairing.

use ed25519_dalek::{Signature, Signer, SigningKey, VerifyingKey};
use sha2::{Digest, Sha256};

use crate::CoreError;

pub const FILE_SIGNATURE_DOMAIN: &str = "ecosys/file-sha256/1";
pub const BUILD_ATTESTATION_DOMAIN: &str = "ecosys/build-attestation/1";
pub const DEVICE_SIGNING_KEY_DOMAIN: &str = "ecosys/device-signing-key/1";
pub const DEVICE_ANNOUNCE_DOMAIN: &str = "ecosys/device-announce/1";
pub const FILE_MANIFEST_FORMAT: &str = "ecosys-file-manifest/1";
pub const UPDATE_MANIFEST_FORMAT: &str = "ecosys-update/1";

/// Public half of the Ecosys release signing key. Keep in sync with
/// `security/ecosys-release-public-key.txt`.
pub const PROJECT_PUBLIC_KEY_HEX: &str =
    "34bac4f74c176229ed8fa8bab42838301bf59700483b8cfd123b1ebe02ab6d4d";

pub fn hex_decode(value: &str, expected_bytes: usize) -> Result<Vec<u8>, CoreError> {
    if value.len() != expected_bytes * 2 {
        return Err(CoreError::InvalidMessage);
    }
    let mut output = Vec::with_capacity(expected_bytes);
    let bytes = value.as_bytes();
    for pair in bytes.chunks_exact(2) {
        let high = hex_nibble(pair[0]).ok_or(CoreError::InvalidMessage)?;
        let low = hex_nibble(pair[1]).ok_or(CoreError::InvalidMessage)?;
        output.push((high << 4) | low);
    }
    Ok(output)
}

pub fn hex_encode(bytes: &[u8]) -> String {
    let mut output = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        use std::fmt::Write as _;
        let _ = write!(output, "{byte:02x}");
    }
    output
}

fn hex_nibble(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        _ => None,
    }
}

pub fn is_hex(value: &str, bytes: usize) -> bool {
    value.len() == bytes * 2 && value.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// Derive the deterministic Ed25519 device signing key from the 32-byte Noise
/// static private key. Both sides of a paired session can recompute the public
/// half from the announced public key only by asking the device; the binding to
/// the Noise identity comes from the authenticated `device.announce` message.
pub fn device_signing_key(noise_static_private_key: &[u8; 32]) -> SigningKey {
    let mut hasher = Sha256::new();
    hasher.update(DEVICE_SIGNING_KEY_DOMAIN.as_bytes());
    hasher.update([0u8]);
    hasher.update(noise_static_private_key);
    let seed: [u8; 32] = hasher.finalize().into();
    SigningKey::from_bytes(&seed)
}

/// 64 lowercase hex characters: the Ed25519 public key derived from a Noise key.
pub fn device_signing_public_key_hex(noise_static_private_key: &[u8; 32]) -> String {
    let signing = device_signing_key(noise_static_private_key);
    hex_encode(signing.verifying_key().as_bytes())
}

/// Canonical bytes covered by a device signature for one file offer.
pub fn file_descriptor_message(
    transfer_id: &str,
    file_name: &str,
    size: u64,
    chunks: u32,
    sha256: &str,
) -> Vec<u8> {
    format!(
        "{FILE_SIGNATURE_DOMAIN}\n{transfer_id}\n{file_name}\n{size}\n{chunks}\n{sha256}"
    )
    .into_bytes()
}

/// Sign the file descriptor (transfer ID, name, size, chunk count, SHA-256)
/// with the device signing key derived from the Noise private key.
pub fn sign_file_descriptor(
    noise_static_private_key: &[u8; 32],
    transfer_id: &str,
    file_name: &str,
    size: u64,
    chunks: u32,
    sha256: &str,
) -> Result<(String, String), CoreError> {
    let signing = device_signing_key(noise_static_private_key);
    let message = file_descriptor_message(transfer_id, file_name, size, chunks, sha256);
    let signature = signing.sign(&message);
    Ok((
        hex_encode(signing.verifying_key().as_bytes()),
        hex_encode(&signature.to_bytes()),
    ))
}

/// Verify a device signature over one file descriptor. Both values are 64/128
/// lowercase hex characters. This proves the signer signed the digest; binding
/// the signer to the paired device ID is checked by the caller against its
/// pinned device signing keys.
pub fn verify_file_descriptor_signature(
    signer_hex: &str,
    transfer_id: &str,
    file_name: &str,
    size: u64,
    chunks: u32,
    sha256: &str,
    signature_hex: &str,
) -> Result<(), CoreError> {
    let message = file_descriptor_message(transfer_id, file_name, size, chunks, sha256);
    verify_ed25519_hex(signer_hex, &message, signature_hex)
}

/// Canonical bytes covered by a project signature for one official build.
pub fn build_attestation_message(platform: &str, version: &str, artifact_sha256: &str) -> Vec<u8> {
    format!("{BUILD_ATTESTATION_DOMAIN}\n{platform}\n{version}\n{artifact_sha256}").into_bytes()
}

/// Canonical bytes covered by a device signature that binds the announced
/// Ed25519 signing key to the Noise-derived device ID.
pub fn device_announce_message(device_id: &str, signing_key_hex: &str) -> Vec<u8> {
    format!("{DEVICE_ANNOUNCE_DOMAIN}\n{device_id}\n{signing_key_hex}").into_bytes()
}

/// Generic Ed25519 verification over lowercase hex-encoded key and signature.
/// Used for update manifests, update packages, build attestations and the
/// device-announce binding.
pub fn verify_ed25519_hex(public_key_hex: &str, message: &[u8], signature_hex: &str) -> Result<(), CoreError> {
    let key_bytes: [u8; 32] = hex_decode(public_key_hex, 32)?
        .try_into()
        .map_err(|_| CoreError::InvalidMessage)?;
    let signature_bytes: [u8; 64] = hex_decode(signature_hex, 64)?
        .try_into()
        .map_err(|_| CoreError::InvalidMessage)?;
    verify_ed25519(key_bytes, message, signature_bytes)
}

fn verify_ed25519(public_key: [u8; 32], message: &[u8], signature: [u8; 64]) -> Result<(), CoreError> {
    let verifying = VerifyingKey::from_bytes(&public_key).map_err(|_| CoreError::InvalidMessage)?;
    let signature = Signature::from_bytes(&signature);
    verifying
        .verify_strict(message, &signature)
        .map_err(|_| CoreError::InvalidMessage)
}

/// Verify an official build claim against the embedded project public key.
pub fn verify_official_claim(
    platform: &str,
    version: &str,
    artifact_sha256: &str,
    signature_hex: &str,
) -> Result<(), CoreError> {
    if platform.is_empty() || platform.len() > 16
        || version.is_empty() || version.len() > 32
        || !(artifact_sha256.is_empty() || is_hex(artifact_sha256, 32))
    {
        return Err(CoreError::InvalidMessage);
    }
    let message = build_attestation_message(platform, version, artifact_sha256);
    verify_ed25519_hex(PROJECT_PUBLIC_KEY_HEX, &message, signature_hex)
}

/// Verify the device-announce binding signature with the announced key.
pub fn verify_device_announce(
    device_id: &str,
    signing_key_hex: &str,
    signature_hex: &str,
) -> Result<(), CoreError> {
    if !is_hex(signing_key_hex, 32) || !is_hex(signature_hex, 64) {
        return Err(CoreError::InvalidMessage);
    }
    let message = device_announce_message(device_id, signing_key_hex);
    verify_ed25519_hex(signing_key_hex, &message, signature_hex)
}

/// Sign a device announce binding with the device signing key.
pub fn sign_device_announce(noise_static_private_key: &[u8; 32], device_id: &str) -> Result<(String, String), CoreError> {
    let signing = device_signing_key(noise_static_private_key);
    let signing_key_hex = hex_encode(signing.verifying_key().as_bytes());
    let message = device_announce_message(device_id, &signing_key_hex);
    let signature = signing.sign(&message);
    Ok((signing_key_hex, hex_encode(&signature.to_bytes())))
}

/// Verify a signed project artifact (update manifest, update package, file
/// provided by the release workflow) whose detached signature is a separate
/// file containing 128 lowercase hex characters. Trailing whitespace and an
/// optional leading `ed25519:` prefix are tolerated; any other byte changes
/// the signed message.
pub fn verify_detached_signature(
    public_key_hex: &str,
    data: &[u8],
    signature_text: &str,
) -> Result<(), CoreError> {
    let trimmed = signature_text.trim();
    let signature_hex = trimmed.strip_prefix("ed25519:").unwrap_or(trimmed);
    verify_ed25519_hex(public_key_hex, data, signature_hex)
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FileManifest {
    pub transfer_id: String,
    pub file_name: String,
    pub size: u64,
    pub chunks: u32,
    pub sha256: String,
    pub sender_device_id: String,
    pub signer: String,
    pub signature: String,
}

/// Offline companion manifest (`ecosys-file-manifest/1`) for a file copied by
/// USB or another out-of-band channel. It reuses the exact wire descriptor so
/// a file verified offline has the same signature as the online offer.
pub fn encode_file_manifest(manifest: &FileManifest) -> Result<Vec<u8>, CoreError> {
    if !crate::message::is_valid_device_id(&manifest.sender_device_id)
        || !manifest.sender_device_id.starts_with("noise-")
        || !is_hex(&manifest.signer, 32)
        || !is_hex(&manifest.signature, 64)
        || !is_hex(&manifest.sha256, 32)
        || manifest.file_name.is_empty()
        || manifest.file_name.len() > 255
        || manifest.file_name.chars().any(|c| c.is_control() || matches!(c, '/' | '\\' | ':'))
        || manifest.transfer_id.is_empty()
        || manifest.transfer_id.len() > 128
    {
        return Err(CoreError::InvalidMessage);
    }
    verify_file_descriptor_signature(
        &manifest.signer,
        &manifest.transfer_id,
        &manifest.file_name,
        manifest.size,
        manifest.chunks,
        &manifest.sha256,
        &manifest.signature,
    )?;
    let value = serde_json::json!({
        "format": FILE_MANIFEST_FORMAT,
        "fileName": manifest.file_name,
        "size": manifest.size,
        "chunks": manifest.chunks,
        "sha256": manifest.sha256,
        "transferId": manifest.transfer_id,
        "senderDeviceId": manifest.sender_device_id,
        "signer": manifest.signer,
        "signature": manifest.signature,
    });
    Ok(serde_json::to_vec(&value).map_err(|_| CoreError::InvalidMessage)?)
}

/// Parse and cryptographically verify an offline file manifest. The caller
/// must still compare `sender_device_id` and `signer` with its locally stored
/// known device signing key and recompute the SHA-256 of the file bytes.
pub fn decode_file_manifest(input: &[u8]) -> Result<FileManifest, CoreError> {
    let value: serde_json::Value =
        serde_json::from_slice(input).map_err(|_| CoreError::InvalidMessage)?;
    if value.get("format").and_then(|v| v.as_str()) != Some(FILE_MANIFEST_FORMAT) {
        return Err(CoreError::InvalidMessage);
    }
    let text = |key: &str| -> Result<String, CoreError> {
        value
            .get(key)
            .and_then(|v| v.as_str())
            .map(str::to_owned)
            .ok_or(CoreError::InvalidMessage)
    };
    let number = |key: &str| -> Result<u64, CoreError> {
        value.get(key).and_then(|v| v.as_u64()).ok_or(CoreError::InvalidMessage)
    };
    let manifest = FileManifest {
        transfer_id: text("transferId")?,
        file_name: text("fileName")?,
        size: number("size")?,
        chunks: u32::try_from(number("chunks")?).map_err(|_| CoreError::InvalidMessage)?,
        sha256: text("sha256")?,
        sender_device_id: text("senderDeviceId")?,
        signer: text("signer")?,
        signature: text("signature")?,
    };
    verify_file_descriptor_signature(
        &manifest.signer,
        &manifest.transfer_id,
        &manifest.file_name,
        manifest.size,
        manifest.chunks,
        &manifest.sha256,
        &manifest.signature,
    )?;
    Ok(manifest)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn device_signature_round_trips_and_rejects_tampering() {
        let key = [9u8; 32];
        let digest = "a".repeat(64);
        let (signer, signature) =
            sign_file_descriptor(&key, "t-1", "report.pdf", 42, 1, &digest).unwrap();
        assert_eq!(signer, device_signing_public_key_hex(&key));
        verify_file_descriptor_signature(&signer, "t-1", "report.pdf", 42, 1, &digest, &signature).unwrap();
        assert!(verify_file_descriptor_signature(&signer, "t-2", "report.pdf", 42, 1, &digest, &signature).is_err());
        assert!(verify_file_descriptor_signature(&signer, "t-1", "report.pdf", 43, 1, &digest, &signature).is_err());
        assert!(verify_file_descriptor_signature(&signer, "t-1", "report.pdf", 42, 1, &"b".repeat(64), &signature).is_err());
        let other = device_signing_public_key_hex(&[10u8; 32]);
        assert!(verify_file_descriptor_signature(&other, "t-1", "report.pdf", 42, 1, &digest, &signature).is_err());
    }

    #[test]
    fn device_announce_binds_signing_key_to_device_id() {
        let key = [4u8; 32];
        let device_id = crate::message::device_id_from_static_key(&crate::noise::generate_static_keypair().unwrap().public_key().clone());
        let (signing_key, signature) = sign_device_announce(&key, &device_id).unwrap();
        verify_device_announce(&device_id, &signing_key, &signature).unwrap();
        assert!(verify_device_announce("noise-other", &signing_key, &signature).is_err());
    }

    #[test]
    fn official_claim_requires_project_signature() {
        // Forged signatures and malformed claims must fail closed against the
        // embedded project public key.
        assert!(verify_official_claim("windows", "1.0.0", "", &"0".repeat(128)).is_err());
        assert!(verify_official_claim("", "1.0.0", "", &"0".repeat(128)).is_err());
        // A device key signature is not a project build signature.
        let key = [1u8; 32];
        let (_, device_sig) = sign_device_announce(&key, "noise-test").unwrap();
        assert!(verify_official_claim("windows", "1.0.0", "", &device_sig).is_err());
    }

    #[test]
    fn offline_manifest_round_trips() {
        let key = [5u8; 32];
        let digest = "c".repeat(64);
        let (signer, signature) = sign_file_descriptor(&key, "t-offline", "urlaub.jpg", 7, 1, &digest).unwrap();
        let manifest = FileManifest {
            transfer_id: "t-offline".into(),
            file_name: "urlaub.jpg".into(),
            size: 7,
            chunks: 1,
            sha256: digest.clone(),
            sender_device_id: "noise-".to_owned() + &"1".repeat(64),
            signer,
            signature: signature.clone(),
        };
        let encoded = encode_file_manifest(&manifest).unwrap();
        assert_eq!(decode_file_manifest(&encoded).unwrap(), manifest);
        let tampered = String::from_utf8(encoded).unwrap().replace("urlaub.jpg", "urlaub.jp2");
        assert!(decode_file_manifest(tampered.as_bytes()).is_err());
        let tampered = String::from_utf8(encode_file_manifest(&manifest).unwrap())
            .unwrap()
            .replace(&digest, &"d".repeat(64));
        assert!(decode_file_manifest(tampered.as_bytes()).is_err());
    }
}
