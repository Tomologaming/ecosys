//! Persistent store of confirmed devices ("known devices").
//!
//! A record holds only public metadata: the Noise-bound device ID, the display
//! name, the platform, the confirmed 32-byte Noise static public key, the last
//! used transport address and the time of the last successful connection.
//! Private keys are never stored here.
//!
//! The platform shell supplies a writable path inside the current user profile
//! (for example `%LOCALAPPDATA%\Ecosys\known-devices.json` on Windows,
//! `Application Support/Ecosys/known-devices.json` on iOS or the app-private
//! files directory on Android). The core never writes into a repository or a
//! shared directory. Writes are atomic (temporary file plus rename) and
//! decoding is tolerant: a damaged entry is skipped instead of dropping the
//! whole list.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use serde::Serialize;

use crate::CoreError;

/// Upper bound for stored known devices. Confirmed devices are not silently
/// pruned; when the store is full, new devices are rejected instead.
pub const MAX_KNOWN_DEVICES: usize = 64;
pub const MAX_DEVICE_ID_LEN: usize = 128;
pub const MAX_NAME_LEN: usize = 64;
pub const MAX_PLATFORM_LEN: usize = 16;
pub const MAX_ADDRESS_LEN: usize = 256;
pub const FORMAT_VERSION: u32 = 1;

static TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

/// One previously confirmed device.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KnownDevice {
    pub id: String,
    pub name: String,
    pub platform: String,
    pub public_key: [u8; 32],
    pub last_address: Option<String>,
    pub last_connected_at: i64,
}

/// Result of comparing a Noise static key with a stored known device.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeyStatus {
    /// No known device with this ID exists.
    Unknown,
    /// The device exists and the key matches the confirmed key.
    Matches,
    /// The device exists but the presented key differs. The caller must warn
    /// the user clearly and require a new SAS confirmation before updating.
    Changed,
}

/// Result of `KnownDevices::remember`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RememberOutcome {
    Added,
    Updated,
    Unchanged,
    /// The device ID exists with a different key and `replace_changed_key`
    /// was false. Nothing was written.
    KeyChangedRequiresConfirmation,
}

#[derive(Debug, Serialize)]
struct Document {
    version: u32,
    devices: Vec<WireDevice>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct WireDevice {
    id: String,
    name: String,
    platform: String,
    public_key: String,
    last_address: Option<String>,
    last_connected_at: i64,
}

/// In-memory known-device list with optional atomic file persistence.
pub struct KnownDevices {
    devices: Vec<KnownDevice>,
    path: Option<PathBuf>,
}

impl Default for KnownDevices {
    fn default() -> Self {
        Self::in_memory()
    }
}

impl KnownDevices {
    /// Creates an in-memory store without file persistence (tests and previews).
    pub fn in_memory() -> Self {
        Self {
            devices: Vec::new(),
            path: None,
        }
    }

    /// Opens the store at `path`. A missing or damaged file yields an empty,
    /// usable store; the next successful write replaces the damaged file.
    pub fn open(path: impl AsRef<Path>) -> Self {
        let path = path.as_ref().to_path_buf();
        let devices = match fs::read_to_string(&path) {
            Ok(json) => decode_devices(&json),
            Err(_) => Vec::new(),
        };
        Self {
            devices,
            path: Some(path),
        }
    }

    /// Replaces the backing file path. Does not load it.
    pub fn set_path(&mut self, path: impl AsRef<Path>) {
        self.path = Some(path.as_ref().to_path_buf());
    }

    pub fn path(&self) -> Option<&Path> {
        self.path.as_deref()
    }

    /// Newest connection first.
    pub fn list(&self) -> Vec<KnownDevice> {
        let mut sorted = self.devices.clone();
        sorted.sort_by(|left, right| {
            right
                .last_connected_at
                .cmp(&left.last_connected_at)
                .then_with(|| left.name.cmp(&right.name))
        });
        sorted
    }

    pub fn len(&self) -> usize {
        self.devices.len()
    }

    pub fn is_empty(&self) -> bool {
        self.devices.is_empty()
    }

    pub fn find(&self, id: &str) -> Option<&KnownDevice> {
        let key = clean_id(id)?;
        self.devices.iter().find(|device| device.id == key)
    }

    /// Compares `public_key` with the confirmed key of `id`.
    pub fn key_status(&self, id: &str, public_key: &[u8; 32]) -> KeyStatus {
        let Some(key) = clean_id(id) else {
            return KeyStatus::Unknown;
        };
        match self.devices.iter().find(|device| device.id == key) {
            None => KeyStatus::Unknown,
            Some(device) if constant_time_eq(&device.public_key, public_key) => KeyStatus::Matches,
            Some(_) => KeyStatus::Changed,
        }
    }

    /// Adds or updates a device after a confirmed Noise session.
    ///
    /// If the ID already exists with a different public key, nothing is written
    /// unless `replace_changed_key` is true. The caller must show a clear warning
    /// and obtain a new SAS confirmation in that case.
    pub fn remember(&mut self, device: KnownDevice, replace_changed_key: bool) -> Result<RememberOutcome, CoreError> {
        let id = clean_id(&device.id)
            .ok_or_else(|| CoreError::TrustStore("known device id is invalid".into()))?;
        let name = clean_name(&device.name, None);
        let platform = clean_platform(&device.platform, None);
        let address = clean_address(device.last_address.as_deref());
        let connected_at = device.last_connected_at.max(0);

        if let Some(index) = self.devices.iter().position(|existing| existing.id == id) {
            let existing = self.devices[index].clone();
            let key_changed = !constant_time_eq(&existing.public_key, &device.public_key);
            if key_changed && !replace_changed_key {
                return Ok(RememberOutcome::KeyChangedRequiresConfirmation);
            }
            let next = KnownDevice {
                id,
                name,
                platform,
                public_key: device.public_key,
                last_address: address.or_else(|| existing.last_address.clone()),
                last_connected_at: if connected_at == 0 {
                    existing.last_connected_at
                } else {
                    connected_at
                },
            };
            if next == existing {
                return Ok(RememberOutcome::Unchanged);
            }
            self.devices[index] = next;
            self.persist()?;
            return Ok(RememberOutcome::Updated);
        }

        if self.devices.len() >= MAX_KNOWN_DEVICES {
            return Err(CoreError::TrustStore(format!(
                "known device store is full (limit {MAX_KNOWN_DEVICES})"
            )));
        }

        self.devices.push(KnownDevice {
            id,
            name,
            platform,
            public_key: device.public_key,
            last_address: address,
            last_connected_at: connected_at,
        });
        self.persist()?;
        Ok(RememberOutcome::Added)
    }

    /// Renames a known device. Returns `Ok(true)` when the name changed.
    /// An empty name is rejected (returns `Ok(false)`).
    pub fn rename(&mut self, id: &str, new_name: &str) -> Result<bool, CoreError> {
        let Some(key) = clean_id(id) else {
            return Ok(false);
        };
        let new_name = clean_name(new_name, Some(""));
        if new_name.is_empty() {
            return Ok(false);
        }
        let Some(index) = self.devices.iter().position(|device| device.id == key) else {
            return Ok(false);
        };
        if self.devices[index].name == new_name {
            return Ok(false);
        }
        self.devices[index].name = new_name;
        self.persist()?;
        Ok(true)
    }

    /// Removes a known device. The local Noise key pin is managed separately
    /// by the platform trust store and is not touched here.
    pub fn forget(&mut self, id: &str) -> Result<bool, CoreError> {
        let Some(key) = clean_id(id) else {
            return Ok(false);
        };
        let Some(index) = self.devices.iter().position(|device| device.id == key) else {
            return Ok(false);
        };
        self.devices.remove(index);
        self.persist()?;
        Ok(true)
    }

    /// Records a successful connection: updates the last connected time and,
    /// when given, the last used address. Returns `Ok(false)` for unknown IDs.
    pub fn record_connection(
        &mut self,
        id: &str,
        last_address: Option<&str>,
        now_ms: i64,
    ) -> Result<bool, CoreError> {
        let Some(key) = clean_id(id) else {
            return Ok(false);
        };
        let Some(index) = self.devices.iter().position(|device| device.id == key) else {
            return Ok(false);
        };
        let address = clean_address(last_address);
        let device = &mut self.devices[index];
        let next_time = now_ms.max(0);
        let next_address = address.or_else(|| device.last_address.clone());
        if device.last_connected_at == next_time && device.last_address == next_address {
            return Ok(false);
        }
        device.last_connected_at = next_time;
        device.last_address = next_address;
        self.persist()?;
        Ok(true)
    }

    /// Serializes the store as the versioned JSON document.
    pub fn snapshot_json(&self) -> String {
        encode_devices(&self.devices)
    }

    /// Replaces the in-memory list from a JSON document (tolerant decode).
    pub fn load_json(&mut self, json: &str) {
        self.devices = decode_devices(json);
    }

    /// Writes the current list to the backing file, if any.
    pub fn save(&self) -> Result<(), CoreError> {
        self.persist()
    }

    fn persist(&self) -> Result<(), CoreError> {
        let Some(path) = &self.path else {
            return Ok(());
        };
        if let Some(parent) = path.parent() {
            if !parent.as_os_str().is_empty() {
                fs::create_dir_all(parent)
                    .map_err(|error| CoreError::TrustStore(format!("create known-device directory: {error}")))?;
            }
        }
        let json = encode_devices(&self.devices);
        let counter = TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
        let file_name = path
            .file_name()
            .and_then(|name| name.to_str())
            .unwrap_or("known-devices.json");
        let temporary = path.with_file_name(format!(
            ".{file_name}.{}.{}.tmp",
            std::process::id(),
            counter
        ));
        let write_result = (|| -> std::io::Result<()> {
            fs::write(&temporary, json.as_bytes())?;
            fs::rename(&temporary, path)?;
            Ok(())
        })();
        if let Err(error) = write_result {
            let _ = fs::remove_file(&temporary);
            return Err(CoreError::TrustStore(format!("write known devices: {error}")));
        }
        Ok(())
    }
}

fn constant_time_eq(left: &[u8; 32], right: &[u8; 32]) -> bool {
    left.iter()
        .zip(right.iter())
        .fold(0u8, |difference, (a, b)| difference | (a ^ b))
        == 0
}

fn clean_id(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let capped: String = trimmed.chars().take(MAX_DEVICE_ID_LEN).collect();
    Some(capped)
}

fn clean_name(raw: &str, fallback: Option<&str>) -> String {
    let trimmed = raw.trim();
    let value = if trimmed.is_empty() {
        fallback.unwrap_or("").trim()
    } else {
        trimmed
    };
    if value.is_empty() {
        return if fallback == Some("") {
            String::new()
        } else {
            "Unbekanntes Gerät".to_owned()
        };
    }
    value.chars().filter(|ch| !ch.is_control()).take(MAX_NAME_LEN).collect()
}

fn clean_platform(raw: &str, fallback: Option<&str>) -> String {
    let trimmed = raw.trim().to_lowercase();
    let value = if trimmed.is_empty() {
        fallback.unwrap_or("").trim().to_lowercase()
    } else {
        trimmed
    };
    if value.is_empty() {
        return "unbekannt".to_owned();
    }
    value.chars().take(MAX_PLATFORM_LEN).collect()
}

fn clean_address(raw: Option<&str>) -> Option<String> {
    let trimmed = raw?.trim();
    if trimmed.is_empty() {
        return None;
    }
    let cleaned: String = trimmed
        .chars()
        .filter(|ch| !ch.is_control())
        .take(MAX_ADDRESS_LEN)
        .collect();
    if cleaned.is_empty() {
        None
    } else {
        Some(cleaned)
    }
}

fn encode_devices(devices: &[KnownDevice]) -> String {
    let sorted = {
        let mut copy = devices.to_vec();
        copy.sort_by(|left, right| {
            right
                .last_connected_at
                .cmp(&left.last_connected_at)
                .then_with(|| left.id.cmp(&right.id))
        });
        copy
    };
    let document = Document {
        version: FORMAT_VERSION,
        devices: sorted
            .into_iter()
            .map(|device| WireDevice {
                id: device.id,
                name: device.name,
                platform: device.platform,
                public_key: hex_encode(&device.public_key),
                last_address: device.last_address,
                last_connected_at: device.last_connected_at,
            })
            .collect(),
    };
    serde_json::to_string(&document).unwrap_or_else(|_| {
        format!("{{\"version\":{FORMAT_VERSION},\"devices\":[]}}")
    })
}

fn decode_devices(json: &str) -> Vec<KnownDevice> {
    if json.trim().is_empty() {
        return Vec::new();
    }
    let Ok(value) = serde_json::from_str::<serde_json::Value>(json) else {
        return Vec::new();
    };
    if value.get("version").and_then(|version| version.as_u64()) != Some(FORMAT_VERSION as u64) {
        return Vec::new();
    }
    let Some(array) = value.get("devices").and_then(|devices| devices.as_array()) else {
        return Vec::new();
    };
    let mut devices: Vec<KnownDevice> = Vec::new();
    for entry in array {
        let Some(object) = entry.as_object() else {
            continue;
        };
        let text = |key: &str| object.get(key).and_then(|value| value.as_str()).unwrap_or("");
        let Some(id) = clean_id(text("id")) else {
            continue;
        };
        let Some(public_key) = hex_decode_32(text("publicKey")) else {
            continue;
        };
        let next = KnownDevice {
            id,
            name: clean_name(text("name"), None),
            platform: clean_platform(text("platform"), None),
            public_key,
            last_address: clean_address(object.get("lastAddress").and_then(|value| value.as_str())),
            last_connected_at: object
                .get("lastConnectedAt")
                .and_then(|value| value.as_i64())
                .unwrap_or(0)
                .max(0),
        };
        if let Some(index) = devices.iter().position(|existing| existing.id == next.id) {
            if devices[index].last_connected_at <= next.last_connected_at {
                devices[index] = next;
            }
        } else {
            devices.push(next);
        }
    }
    devices.sort_by(|left, right| {
        right
            .last_connected_at
            .cmp(&left.last_connected_at)
            .then_with(|| left.id.cmp(&right.id))
    });
    devices.truncate(MAX_KNOWN_DEVICES);
    devices
}

fn hex_encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        use std::fmt::Write as _;
        let _ = write!(&mut out, "{byte:02x}");
    }
    out
}

fn hex_decode_32(hex: &str) -> Option<[u8; 32]> {
    let bytes = hex.as_bytes();
    if bytes.len() != 64 {
        return None;
    }
    let mut out = [0u8; 32];
    for (index, pair) in bytes.chunks_exact(2).enumerate() {
        let high = hex_nibble(pair[0])?;
        let low = hex_nibble(pair[1])?;
        out[index] = (high << 4) | low;
    }
    Some(out)
}

fn hex_nibble(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        b'A'..=b'F' => Some(byte - b'A' + 10),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::message::device_id_from_static_key;

    fn sample(key: [u8; 32], address: Option<&str>, at: i64) -> KnownDevice {
        KnownDevice {
            id: device_id_from_static_key(&key),
            name: "Momos iPhone".into(),
            platform: "ios".into(),
            public_key: key,
            last_address: address.map(str::to_owned),
            last_connected_at: at,
        }
    }

    fn temp_path(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "ecosys-known-devices-test-{}-{}-{}",
            std::process::id(),
            TEMP_COUNTER.fetch_add(1, Ordering::Relaxed),
            name
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir.join("known-devices.json")
    }

    #[test]
    fn remembers_persists_and_counts_a_confirmed_device() {
        let path = temp_path("persist");
        let device = sample([7u8; 32], Some("lan:192.168.1.23:53318"), 1000);
        {
            let mut store = KnownDevices::open(&path);
            assert!(store.is_empty());
            assert_eq!(store.remember(device.clone(), false).unwrap(), RememberOutcome::Added);
            assert_eq!(store.list().len(), 1);
        }
        let reopened = KnownDevices::open(&path);
        assert_eq!(reopened.find(&device.id).unwrap(), &device);
        assert_eq!(reopened.key_status(&device.id, &[7u8; 32]), KeyStatus::Matches);
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn rename_updates_name_and_rejects_empty_names() {
        let mut store = KnownDevices::in_memory();
        let device = sample([9u8; 32], None, 10);
        store.remember(device.clone(), false).unwrap();
        assert!(store.rename(&device.id, "  Arbeits-iPhone  ").unwrap());
        assert_eq!(store.find(&device.id).unwrap().name, "Arbeits-iPhone");
        assert!(!store.rename(&device.id, "   ").unwrap());
        assert!(!store.rename("noise-unknown", "X").unwrap());
        assert_eq!(store.find(&device.id).unwrap().name, "Arbeits-iPhone");
        assert_eq!(store.find(&device.id).unwrap().public_key, [9u8; 32]);
    }

    #[test]
    fn forget_removes_only_the_known_device_entry() {
        let path = temp_path("forget");
        let device = sample([11u8; 32], None, 5);
        let mut store = KnownDevices::open(&path);
        store.remember(device.clone(), false).unwrap();
        assert!(store.forget(&device.id).unwrap());
        assert!(!store.forget(&device.id).unwrap());
        assert!(store.find(&device.id).is_none());
        assert!(KnownDevices::open(&path).is_empty());
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn key_change_requires_confirmation_and_keeps_old_key() {
        let mut store = KnownDevices::in_memory();
        let original = sample([21u8; 32], Some("lan:10.0.0.4:53318"), 100);
        store.remember(original.clone(), false).unwrap();
        assert_eq!(store.key_status(&original.id, &[22u8; 32]), KeyStatus::Changed);
        assert_eq!(store.key_status("noise-other", &[22u8; 32]), KeyStatus::Unknown);

        let mut changed = original.clone();
        changed.name = "Umbenannt".into();
        changed.public_key = [22u8; 32];
        changed.last_connected_at = 200;
        assert_eq!(
            store.remember(changed.clone(), false).unwrap(),
            RememberOutcome::KeyChangedRequiresConfirmation
        );
        assert_eq!(store.find(&original.id).unwrap().public_key, [21u8; 32]);
        assert_eq!(store.find(&original.id).unwrap().name, "Momos iPhone");

        assert_eq!(store.remember(changed, true).unwrap(), RememberOutcome::Updated);
        assert_eq!(store.find(&original.id).unwrap().public_key, [22u8; 32]);
        assert_eq!(store.key_status(&original.id, &[22u8; 32]), KeyStatus::Matches);
        assert_eq!(store.find(&original.id).unwrap().last_connected_at, 200);
    }

    #[test]
    fn record_connection_updates_time_and_address() {
        let mut store = KnownDevices::in_memory();
        let device = sample([31u8; 32], Some("lan:10.0.0.9:53318"), 100);
        store.remember(device.clone(), false).unwrap();
        assert!(store.record_connection(&device.id, Some("lan:10.0.0.15:53318"), 500).unwrap());
        let updated = store.find(&device.id).unwrap();
        assert_eq!(updated.last_connected_at, 500);
        assert_eq!(updated.last_address.as_deref(), Some("lan:10.0.0.15:53318"));
        // Without a new address the old address stays; unknown IDs are ignored.
        assert!(store.record_connection(&device.id, None, 600).unwrap());
        assert_eq!(store.find(&device.id).unwrap().last_address.as_deref(), Some("lan:10.0.0.15:53318"));
        assert!(!store.record_connection("noise-missing", Some("lan:10.0.0.1:1"), 700).unwrap());
    }

    #[test]
    fn decoding_is_tolerant_and_bounded() {
        let mut store = KnownDevices::in_memory();
        let valid = sample([41u8; 32], Some("lan:10.0.0.2:53318"), 42);
        let json = format!(
            "{{\"version\":1,\"devices\":[{{\"id\":\"{}\",\"name\":\"Gültig\",\"platform\":\"ios\",\"publicKey\":\"{}\",\"lastAddress\":\"lan:10.0.0.2:53318\",\"lastConnectedAt\":42}},{{\"id\":\"broken\",\"name\":\"X\",\"platform\":\"ios\",\"publicKey\":\"zz\"}},{{\"id\":\"\",\"publicKey\":\"{}\"}},\"nonsense\"]}}",
            valid.id,
            hex_encode(&valid.public_key),
            hex_encode(&[42u8; 32])
        );
        store.load_json(&json);
        assert_eq!(store.len(), 1);
        assert_eq!(store.find(&valid.id).unwrap().name, "Gültig");
        store.load_json("not json");
        assert!(store.is_empty());
        store.load_json("{\"version\":2,\"devices\":[]}");
        assert!(store.is_empty());
    }

    #[test]
    fn store_is_bounded_and_never_silently_prunes_confirmed_devices() {
        let mut store = KnownDevices::in_memory();
        for index in 0..MAX_KNOWN_DEVICES {
            let mut key = [0u8; 32];
            key[0] = (index + 1) as u8;
            key[1] = (index / 250) as u8;
            let mut device = sample(key, None, index as i64);
            device.name = format!("Gerät {index}");
            store.remember(device, false).unwrap();
        }
        let overflow = sample([250u8; 32], None, 999);
        assert!(store.remember(overflow, false).is_err());
        assert_eq!(store.len(), MAX_KNOWN_DEVICES);
    }

    #[test]
    fn list_is_sorted_newest_first() {
        let mut store = KnownDevices::in_memory();
        let old = sample([51u8; 32], None, 100);
        let newer = sample([52u8; 32], None, 300);
        let middle = sample([53u8; 32], None, 200);
        store.remember(old.clone(), false).unwrap();
        store.remember(newer.clone(), false).unwrap();
        store.remember(middle.clone(), false).unwrap();
        let ids: Vec<String> = store.list().into_iter().map(|device| device.id).collect();
        assert_eq!(ids, vec![newer.id, middle.id, old.id]);
    }
}
