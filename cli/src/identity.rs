//! Local Noise identity persisted outside the repository (mode 0600).

use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

use ecosys_core::generate_static_keypair;
use zeroize::Zeroizing;

use crate::error::CliError;
use crate::i18n::Lang;

pub struct CliIdentity {
    public_key: [u8; 32],
    private_key: Zeroizing<[u8; 32]>,
}

impl CliIdentity {
    pub fn public_key(&self) -> &[u8; 32] {
        &self.public_key
    }

    pub fn private_key(&self) -> &[u8; 32] {
        &self.private_key
    }

    /// Construct an in-memory identity from raw keys (tests and embeddings).
    pub fn from_keys(public_key: [u8; 32], private_key: [u8; 32]) -> Self {
        Self {
            public_key,
            private_key: Zeroizing::new(private_key),
        }
    }

    /// Load the identity from disk or create it once. A corrupt file fails
    /// closed instead of silently replacing the device identity.
    pub fn load_or_create(lang: Lang) -> Result<Self, CliError> {
        let path = identity_path();
        if path.exists() {
            let contents = fs::read_to_string(&path).map_err(|error| {
                CliError::error(format!(
                    "{}: {} ({error})",
                    lang.t("Identität konnte nicht gelesen werden", "Could not read identity"),
                    path.display()
                ))
            })?;
            return Self::parse(&contents, lang);
        }
        let identity = generate_static_keypair().map_err(|error| {
            CliError::error(format!(
                "{}: {error}",
                lang.t("Identität konnte nicht erzeugt werden", "Could not generate identity")
            ))
        })?;
        let public = *identity.public_key();
        let private = Zeroizing::new(*identity.private_key());
        let result = Self { public_key: public, private_key: private };
        result.save(&path, lang)?;
        Ok(result)
    }

    fn parse(contents: &str, lang: Lang) -> Result<Self, CliError> {
        let value: serde_json::Value = serde_json::from_str(contents).map_err(|_| {
            CliError::error(lang.t(
                "Gespeicherte Identität ist beschädigt. Sie wird nicht still ersetzt.",
                "Stored identity is corrupt. It is not replaced silently.",
            ))
        })?;
        let public = value.get("publicKey").and_then(|v| v.as_str()).and_then(hex32);
        let private = value.get("privateKey").and_then(|v| v.as_str()).and_then(hex32);
        match (public, private) {
            (Some(public_key), Some(private_key)) => Ok(Self {
                public_key,
                private_key: Zeroizing::new(private_key),
            }),
            _ => Err(CliError::error(lang.t(
                "Gespeicherte Identität ist beschädigt. Sie wird nicht still ersetzt.",
                "Stored identity is corrupt. It is not replaced silently.",
            ))),
        }
    }

    fn save(&self, path: &Path, lang: Lang) -> Result<(), CliError> {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(|error| {
                CliError::error(format!(
                    "{}: {} ({error})",
                    lang.t("Konfigurationsordner konnte nicht angelegt werden", "Could not create config directory"),
                    parent.display()
                ))
            })?;
        }
        let body = serde_json::json!({
            "publicKey": hex(&self.public_key),
            "privateKey": hex(&self.private_key[..]),
        });
        let temporary = path.with_extension("json.tmp");
        let mut options = OpenOptions::new();
        options.write(true).create(true).truncate(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&temporary).map_err(|error| {
            CliError::error(format!(
                "{}: {} ({error})",
                lang.t("Identität konnte nicht gespeichert werden", "Could not store identity"),
                temporary.display()
            ))
        })?;
        file.write_all(body.to_string().as_bytes()).and_then(|_| file.sync_all()).map_err(|error| {
            CliError::error(format!(
                "{}: {error}",
                lang.t("Identität konnte nicht gespeichert werden", "Could not store identity")
            ))
        })?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&temporary, fs::Permissions::from_mode(0o600));
        }
        fs::rename(&temporary, path).map_err(|error| {
            CliError::error(format!(
                "{}: {error}",
                lang.t("Identität konnte nicht gespeichert werden", "Could not store identity")
            ))
        })?;
        Ok(())
    }
}

fn identity_path() -> PathBuf {
    if let Ok(dir) = std::env::var("ECOSYS_CONFIG_DIR") {
        if !dir.is_empty() {
            return PathBuf::from(dir).join("cli-identity.json");
        }
    }
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .filter(|path| !path.as_os_str().is_empty())
        .or_else(|| std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".config")))
        .unwrap_or_else(|| PathBuf::from("."));
    base.join("ecosys").join("cli-identity.json")
}

fn hex(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        use std::fmt::Write as _;
        let _ = write!(out, "{byte:02x}");
    }
    out
}

fn hex32(value: &str) -> Option<[u8; 32]> {
    if value.len() != 64 {
        return None;
    }
    let mut out = [0u8; 32];
    for (index, slot) in out.iter_mut().enumerate() {
        *slot = u8::from_str_radix(&value[index * 2..index * 2 + 2], 16).ok()?;
    }
    Some(out)
}
