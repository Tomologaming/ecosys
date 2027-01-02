//! Persistent Noise identity and trusted peer keys for the Linux app.
//!
//! The identity and the pinned remote static keys are stored in
//! `$XDG_DATA_HOME/ecosys-linux` (default `~/.local/share/ecosys-linux`) with
//! mode 0600. They are not hardware protected; see `docs/linux-app.md`.

use std::fs::{self, OpenOptions};
use std::io::Write;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};

use ecosys_core::{generate_static_keypair, CoreError, TrustStore};
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

const MAX_PINNED_KEYS: usize = 128;

#[derive(Clone)]
pub struct DeviceIdentity {
    private_key: Zeroizing<[u8; 32]>,
    public_key: [u8; 32],
    pub display_name: String,
}

impl DeviceIdentity {
    pub fn public_key(&self) -> &[u8; 32] {
        &self.public_key
    }

    pub fn private_key(&self) -> &[u8; 32] {
        &self.private_key
    }

    /// Loads the saved identity or creates a new one once. A corrupt or
    /// incomplete record is reported as an error and never silently replaced.
    pub fn load_or_create(data_dir: &Path, display_name: Option<&str>) -> Result<Self, String> {
        let path = data_dir.join("identity.json");
        let default_name = display_name
            .map(str::to_owned)
            .unwrap_or_else(default_display_name);

        let identity = if path.exists() {
            let raw = fs::read_to_string(&path)
                .map_err(|error| format!("identity record cannot be read: {error}"))?;
            let record: IdentityRecord = serde_json::from_str(&raw)
                .map_err(|_| "identity record is corrupt".to_owned())?;
            if record.version != 1 {
                return Err("identity record has an unsupported version".into());
            }
            let private_key = Zeroizing::new(
                decode_key(&record.private_key).ok_or("identity record has no valid private key")?,
            );
            let public_key =
                decode_key(&record.public_key).ok_or("identity record has no valid public key")?;
            let name = record
                .display_name
                .filter(|value| !value.trim().is_empty())
                .unwrap_or(default_name);
            DeviceIdentity { private_key, public_key, display_name: sanitize_name(&name) }
        } else {
            let generated = generate_static_keypair()
                .map_err(|error| format!("identity generation failed: {error}"))?;
            let record = IdentityRecord {
                version: 1,
                private_key: encode_key(generated.private_key()),
                public_key: encode_key(generated.public_key()),
                display_name: Some(default_name.clone()),
            };
            write_private_json(&path, &record)?;
            DeviceIdentity {
                private_key: Zeroizing::new(*generated.private_key()),
                public_key: *generated.public_key(),
                display_name: default_name,
            }
        };

        Ok(identity)
    }
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct IdentityRecord {
    version: u32,
    private_key: String,
    public_key: String,
    #[serde(default)]
    display_name: Option<String>,
}

#[derive(Serialize, Deserialize, Default)]
struct TrustRecord {
    version: u32,
    keys: Vec<String>,
}

/// File-backed trust store with atomic 0600 writes.
pub struct FileTrustStore {
    path: PathBuf,
    keys: Vec<[u8; 32]>,
}

impl FileTrustStore {
    pub fn open(data_dir: &Path) -> Result<Self, String> {
        fs::create_dir_all(data_dir)
            .map_err(|error| format!("data directory cannot be created: {error}"))?;
        let _ = fs::set_permissions(data_dir, fs::Permissions::from_mode(0o700));
        let path = data_dir.join("trusted_peers.json");
        let mut keys = Vec::new();
        if path.exists() {
            let raw = fs::read_to_string(&path)
                .map_err(|error| format!("trust record cannot be read: {error}"))?;
            let record: TrustRecord =
                serde_json::from_str(&raw).map_err(|_| "trust record is corrupt".to_owned())?;
            if record.version != 1 {
                return Err("trust record has an unsupported version".into());
            }
            for entry in record.keys.iter().take(MAX_PINNED_KEYS) {
                if let Some(key) = decode_key(entry) {
                    if !keys.contains(&key) {
                        keys.push(key);
                    }
                }
            }
        }
        Ok(Self { path, keys })
    }

    fn save(&self) -> Result<(), CoreError> {
        let record = TrustRecord {
            version: 1,
            keys: self.keys.iter().map(encode_key).collect(),
        };
        write_private_json(&self.path, &record).map_err(CoreError::TrustStore)
    }
}

impl TrustStore for FileTrustStore {
    fn contains(&self, remote_static_key: &[u8; 32]) -> Result<bool, CoreError> {
        Ok(self.keys.contains(remote_static_key))
    }

    fn remember(&mut self, remote_static_key: [u8; 32]) -> Result<(), CoreError> {
        if self.keys.contains(&remote_static_key) {
            return Ok(());
        }
        if self.keys.len() >= MAX_PINNED_KEYS {
            return Err(CoreError::TrustStore("too many pinned peers".into()));
        }
        self.keys.push(remote_static_key);
        self.save()
    }
}

pub fn data_directory() -> PathBuf {
    if let Some(value) = std::env::var_os("XDG_DATA_HOME") {
        if !value.is_empty() {
            return PathBuf::from(value).join("ecosys-linux");
        }
    }
    home_directory().join(".local").join("share").join("ecosys-linux")
}

pub fn home_directory() -> PathBuf {
    std::env::var_os("HOME")
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."))
}

/// Default receive folder: `$XDG_DOWNLOAD_DIR/Ecosys` or `~/Downloads/Ecosys`.
pub fn default_receive_directory() -> PathBuf {
    if let Some(value) = std::env::var_os("XDG_DOWNLOAD_DIR") {
        let path = PathBuf::from(value);
        if !path.as_os_str().is_empty() {
            return path.join("Ecosys");
        }
    }
    let user_dirs = home_directory().join(".config").join("user-dirs.dirs");
    if let Ok(raw) = fs::read_to_string(&user_dirs) {
        for line in raw.lines() {
            let line = line.trim();
            if let Some(rest) = line.strip_prefix("XDG_DOWNLOAD_DIR=") {
                let value = rest.trim().trim_matches('"');
                if let Some(relative) = value.strip_prefix("$HOME/") {
                    return home_directory().join(relative).join("Ecosys");
                }
                if value.starts_with('/') {
                    return PathBuf::from(value).join("Ecosys");
                }
            }
        }
    }
    home_directory().join("Downloads").join("Ecosys")
}

fn default_display_name() -> String {
    let host = std::env::var("HOSTNAME")
        .ok()
        .or_else(|| fs::read_to_string("/proc/sys/kernel/hostname").ok())
        .map(|value| value.trim().trim_end_matches(".local").to_owned())
        .filter(|value| !value.is_empty());
    sanitize_name(&host.unwrap_or_else(|| "Ecosys Linux".to_owned()))
}

/// Bounds the unauthenticated discovery/display name to 64 UTF-8 bytes.
pub fn sanitize_name(raw: &str) -> String {
    let cleaned: String = raw
        .chars()
        .filter(|character| !character.is_control())
        .collect();
    let trimmed = cleaned.trim();
    let mut result = String::new();
    for character in trimmed.chars() {
        let mut buffer = [0u8; 4];
        let piece = character.encode_utf8(&mut buffer);
        if result.len() + piece.len() > 64 {
            break;
        }
        result.push(character);
    }
    if result.is_empty() {
        "Ecosys Linux".to_owned()
    } else {
        result
    }
}

fn write_private_json<T: Serialize>(path: &Path, value: &T) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)
            .map_err(|error| format!("data directory cannot be created: {error}"))?;
    }
    let encoded = serde_json::to_vec_pretty(value)
        .map_err(|error| format!("record cannot be encoded: {error}"))?;
    let temporary = path.with_extension("tmp");
    {
        let mut file = OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(&temporary)
            .map_err(|error| format!("temporary record cannot be created: {error}"))?;
        file.write_all(&encoded)
            .map_err(|error| format!("record cannot be written: {error}"))?;
        file.sync_all()
            .map_err(|error| format!("record cannot be flushed: {error}"))?;
    }
    fs::rename(&temporary, path).map_err(|error| format!("record cannot be replaced: {error}"))?;
    let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o600));
    Ok(())
}

fn encode_key(key: &[u8; 32]) -> String {
    let mut output = String::with_capacity(64);
    for byte in key {
        use std::fmt::Write as _;
        let _ = write!(output, "{byte:02x}");
    }
    output
}

fn decode_key(value: &str) -> Option<[u8; 32]> {
    if value.len() != 64 {
        return None;
    }
    let bytes = value.as_bytes();
    let mut key = [0u8; 32];
    for (index, slot) in key.iter_mut().enumerate() {
        let high = hex_digit(bytes[index * 2])?;
        let low = hex_digit(bytes[index * 2 + 1])?;
        *slot = (high << 4) | low;
    }
    Some(key)
}

fn hex_digit(byte: u8) -> Option<u8> {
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

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "ecosys-linux-test-{name}-{}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn identity_is_created_once_and_persists() {
        let dir = temp_dir("identity");
        let first = DeviceIdentity::load_or_create(&dir, Some("Testgerät")).unwrap();
        let second = DeviceIdentity::load_or_create(&dir, Some("Anderer Name")).unwrap();
        assert_eq!(first.public_key(), second.public_key());
        assert_eq!(first.private_key(), second.private_key());
        let mode = fs::metadata(dir.join("identity.json")).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o600);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn corrupt_identity_is_not_silently_replaced() {
        let dir = temp_dir("corrupt");
        fs::write(dir.join("identity.json"), b"{not json").unwrap();
        assert!(DeviceIdentity::load_or_create(&dir, None).is_err());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn trust_store_pins_keys_without_duplicates() {
        let dir = temp_dir("trust");
        let mut store = FileTrustStore::open(&dir).unwrap();
        let key = [7u8; 32];
        assert!(!store.contains(&key).unwrap());
        store.remember(key).unwrap();
        store.remember(key).unwrap();
        assert!(store.contains(&key).unwrap());
        let reopened = FileTrustStore::open(&dir).unwrap();
        assert!(reopened.contains(&key).unwrap());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn names_are_bounded_and_sanitized() {
        assert_eq!(sanitize_name("  Momo\nLaptop  "), "MomoLaptop");
        assert_eq!(sanitize_name(""), "Ecosys Linux");
        assert!(sanitize_name(&"ä".repeat(100)).len() <= 64);
    }
}
