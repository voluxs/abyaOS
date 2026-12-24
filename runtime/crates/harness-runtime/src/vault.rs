//! Credential storage abstraction (`TDR-AGENTS-005` / `EXP-005`).
//!
//! Secrets (such as OpenAI Sign in with ChatGPT OAuth access/refresh tokens) are stored
//! exclusively in the macOS Keychain via `MacOsKeychainVault` (or `InMemoryVault` in tests),
//! never in SQLite, JSON, `daemon.json`, logs, or ordinary API responses.

use std::collections::BTreeMap;
use std::io::Write;
use std::process::{Command, Stdio};
use std::sync::Mutex;

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;

pub const KEYCHAIN_SERVICE: &str = "com.abyaos.agent-harness";

const CHUNK_MANIFEST_PREFIX: &str = "__abyaos_chunked_v1__:";
const CHUNK_DATA_PREFIX: &str = "c1:";
/// Keeps inline `/usr/bin/security -i` commands well below macOS's 4096-byte line buffer.
const MAX_INLINE_HEX_LEN: usize = 3000;
/// 1200 base64url chars + 3-byte prefix = 1203 bytes -> 2406 hex chars (< 2650-byte command line).
const CHUNK_B64_LEN: usize = 1200;
const MAX_CHUNKS: usize = 1024;

pub trait CredentialVault: Send + Sync {
    fn backend_name(&self) -> &'static str;
    fn set_secret(&self, account: &str, secret: &str) -> Result<(), String>;
    fn get_secret(&self, account: &str) -> Result<Option<String>, String>;
    fn delete_secret(&self, account: &str) -> Result<(), String>;
}

/// Validates account keys so `/usr/bin/security -i` commands cannot be injected.
fn validate_account(account: &str) -> Result<(), String> {
    if account.is_empty() || account.len() > 128 {
        return Err("invalid credential account length".to_string());
    }
    if !account
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.' | ':'))
    {
        return Err("credential account contains disallowed characters".to_string());
    }
    Ok(())
}

fn hex_encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        use std::fmt::Write as _;
        let _ = write!(&mut out, "{b:02x}");
    }
    out
}

fn hex_decode(hex: &str) -> Option<String> {
    let trimmed = hex.trim();
    if trimmed.is_empty() || !trimmed.len().is_multiple_of(2) {
        return None;
    }
    let mut bytes = Vec::with_capacity(trimmed.len() / 2);
    let raw = trimmed.as_bytes();
    for chunk in raw.as_chunks::<2>().0 {
        let hi = (chunk[0] as char).to_digit(16)?;
        let lo = (chunk[1] as char).to_digit(16)?;
        bytes.push(((hi << 4) | lo) as u8);
    }
    String::from_utf8(bytes).ok()
}

/// macOS Keychain backend using `/usr/bin/security -i` (stdin pipe, never passing secrets on argv).
pub struct MacOsKeychainVault {
    service: String,
}

impl MacOsKeychainVault {
    pub fn new() -> Self {
        Self {
            service: KEYCHAIN_SERVICE.to_string(),
        }
    }

    pub fn with_service(service: impl Into<String>) -> Self {
        Self {
            service: service.into(),
        }
    }
}

impl Default for MacOsKeychainVault {
    fn default() -> Self {
        Self::new()
    }
}

trait RawKeychainOps {
    fn write_raw(&self, account: &str, value: &str) -> Result<(), String>;
    fn read_raw(&self, account: &str) -> Result<Option<String>, String>;
    fn delete_raw(&self, account: &str) -> Result<(), String>;
}

fn chunk_account_name(account: &str, index: usize) -> Result<String, String> {
    let key = format!("{account}:chunk:{index}");
    validate_account(&key)?;
    Ok(key)
}

fn parse_chunk_manifest(raw: &str) -> Result<Option<usize>, String> {
    let Some(count_str) = raw.strip_prefix(CHUNK_MANIFEST_PREFIX) else {
        return Ok(None);
    };
    let count: usize = count_str
        .trim()
        .parse()
        .map_err(|_| "corrupt keychain chunk manifest".to_string())?;
    if count == 0 || count > MAX_CHUNKS {
        return Err("invalid keychain chunk count".to_string());
    }
    Ok(Some(count))
}

fn set_chunked_secret<B: RawKeychainOps>(
    backend: &B,
    account: &str,
    secret: &str,
) -> Result<(), String> {
    validate_account(account)?;
    let prev_chunks = backend
        .read_raw(account)
        .ok()
        .flatten()
        .and_then(|raw| parse_chunk_manifest(&raw).ok().flatten());

    let inline_hex_len = secret.len().saturating_mul(2);
    if inline_hex_len <= MAX_INLINE_HEX_LEN && !secret.starts_with(CHUNK_MANIFEST_PREFIX) {
        backend.write_raw(account, secret)?;
        if let Some(old_count) = prev_chunks {
            for idx in 0..old_count {
                if let Ok(key) = chunk_account_name(account, idx) {
                    let _ = backend.delete_raw(&key);
                }
            }
        }
        return Ok(());
    }

    let encoded = URL_SAFE_NO_PAD.encode(secret.as_bytes());
    let slices: Vec<&str> = if encoded.is_empty() {
        vec![""]
    } else {
        encoded
            .as_bytes()
            .chunks(CHUNK_B64_LEN)
            .map(|chunk| std::str::from_utf8(chunk).expect("base64url is ASCII"))
            .collect()
    };
    if slices.len() > MAX_CHUNKS {
        return Err("secret exceeds maximum keychain chunk limit".to_string());
    }

    // Write all chunks first so a mid-write failure never leaves a dangling manifest.
    for (idx, slice) in slices.iter().enumerate() {
        let key = chunk_account_name(account, idx)?;
        let payload = format!("{CHUNK_DATA_PREFIX}{slice}");
        backend.write_raw(&key, &payload)?;
    }

    let manifest = format!("{CHUNK_MANIFEST_PREFIX}{}", slices.len());
    backend.write_raw(account, &manifest)?;

    if let Some(old_count) = prev_chunks {
        for idx in slices.len()..old_count {
            if let Ok(key) = chunk_account_name(account, idx) {
                let _ = backend.delete_raw(&key);
            }
        }
    }
    Ok(())
}

fn get_chunked_secret<B: RawKeychainOps>(
    backend: &B,
    account: &str,
) -> Result<Option<String>, String> {
    validate_account(account)?;
    let Some(raw) = backend.read_raw(account)? else {
        return Ok(None);
    };
    let Some(count) = parse_chunk_manifest(&raw)? else {
        return Ok(Some(raw));
    };

    let mut encoded = String::with_capacity(count * CHUNK_B64_LEN);
    for idx in 0..count {
        let key = chunk_account_name(account, idx)?;
        let chunk = backend
            .read_raw(&key)?
            .ok_or_else(|| format!("missing keychain chunk {idx}"))?;
        let data = chunk
            .strip_prefix(CHUNK_DATA_PREFIX)
            .ok_or_else(|| format!("corrupt keychain chunk {idx}"))?;
        encoded.push_str(data);
    }

    let bytes = URL_SAFE_NO_PAD
        .decode(encoded.as_bytes())
        .map_err(|_| "corrupt base64 in keychain chunks".to_string())?;
    let secret =
        String::from_utf8(bytes).map_err(|_| "non-UTF-8 secret in keychain chunks".to_string())?;
    Ok(Some(secret))
}

fn delete_chunked_secret<B: RawKeychainOps>(backend: &B, account: &str) -> Result<(), String> {
    validate_account(account)?;
    if let Ok(Some(raw)) = backend.read_raw(account) {
        if let Ok(Some(count)) = parse_chunk_manifest(&raw) {
            for idx in 0..count {
                if let Ok(key) = chunk_account_name(account, idx) {
                    let _ = backend.delete_raw(&key);
                }
            }
        }
    }
    backend.delete_raw(account)
}

impl RawKeychainOps for MacOsKeychainVault {
    fn write_raw(&self, account: &str, value: &str) -> Result<(), String> {
        validate_account(account)?;
        let hex_payload = hex_encode(value.as_bytes());
        let mut child = Command::new("/usr/bin/security")
            .arg("-i")
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| format!("failed to spawn /usr/bin/security: {e}"))?;

        if let Some(mut stdin) = child.stdin.take() {
            let cmd = format!(
                "add-generic-password -U -a {} -s {} -X {}\n",
                account, self.service, hex_payload
            );
            stdin
                .write_all(cmd.as_bytes())
                .map_err(|e| format!("failed to write to /usr/bin/security stdin: {e}"))?;
        }

        let output = child
            .wait_with_output()
            .map_err(|e| format!("failed waiting for /usr/bin/security: {e}"))?;
        if !output.status.success() {
            return Err(format!(
                "keychain write failed (exit {:?})",
                output.status.code()
            ));
        }
        Ok(())
    }

    fn read_raw(&self, account: &str) -> Result<Option<String>, String> {
        validate_account(account)?;
        let output = Command::new("/usr/bin/security")
            .args([
                "find-generic-password",
                "-a",
                account,
                "-s",
                &self.service,
                "-w",
            ])
            .output()
            .map_err(|e| format!("failed to run /usr/bin/security: {e}"))?;

        if !output.status.success() {
            // Exit code 44 = errSecItemNotFound
            if output.status.code() == Some(44) {
                return Ok(None);
            }
            return Err(format!(
                "keychain read failed (exit {:?})",
                output.status.code()
            ));
        }

        let raw = String::from_utf8_lossy(&output.stdout).trim().to_string();
        if raw.is_empty() {
            return Ok(None);
        }
        Ok(Some(hex_decode(&raw).unwrap_or(raw)))
    }

    fn delete_raw(&self, account: &str) -> Result<(), String> {
        validate_account(account)?;
        let output = Command::new("/usr/bin/security")
            .args([
                "delete-generic-password",
                "-a",
                account,
                "-s",
                &self.service,
            ])
            .output()
            .map_err(|e| format!("failed to run /usr/bin/security: {e}"))?;
        if !output.status.success() && output.status.code() != Some(44) {
            return Err(format!(
                "keychain delete failed (exit {:?})",
                output.status.code()
            ));
        }
        Ok(())
    }
}

impl CredentialVault for MacOsKeychainVault {
    fn backend_name(&self) -> &'static str {
        "macos_keychain"
    }

    fn set_secret(&self, account: &str, secret: &str) -> Result<(), String> {
        set_chunked_secret(self, account, secret)
    }

    fn get_secret(&self, account: &str) -> Result<Option<String>, String> {
        get_chunked_secret(self, account)
    }

    fn delete_secret(&self, account: &str) -> Result<(), String> {
        delete_chunked_secret(self, account)
    }
}

/// Deterministic in-memory vault for offline tests and non-Keychain environments.
#[derive(Default)]
pub struct InMemoryVault {
    entries: Mutex<BTreeMap<String, String>>,
}

impl InMemoryVault {
    pub fn new() -> Self {
        Self::default()
    }
}

impl CredentialVault for InMemoryVault {
    fn backend_name(&self) -> &'static str {
        "in_memory_test"
    }

    fn set_secret(&self, account: &str, secret: &str) -> Result<(), String> {
        validate_account(account)?;
        self.entries
            .lock()
            .unwrap()
            .insert(account.to_string(), secret.to_string());
        Ok(())
    }

    fn get_secret(&self, account: &str) -> Result<Option<String>, String> {
        validate_account(account)?;
        Ok(self.entries.lock().unwrap().get(account).cloned())
    }

    fn delete_secret(&self, account: &str) -> Result<(), String> {
        validate_account(account)?;
        self.entries.lock().unwrap().remove(account);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn in_memory_vault_roundtrip_and_revocation() {
        let vault = InMemoryVault::new();
        assert_eq!(vault.get_secret("openai_siwc:tokens").unwrap(), None);
        vault
            .set_secret("openai_siwc:tokens", "{\"access\":\"synthetic-tok\"}")
            .unwrap();
        assert_eq!(
            vault.get_secret("openai_siwc:tokens").unwrap().as_deref(),
            Some("{\"access\":\"synthetic-tok\"}")
        );
        vault.delete_secret("openai_siwc:tokens").unwrap();
        assert_eq!(vault.get_secret("openai_siwc:tokens").unwrap(), None);
    }

    #[test]
    fn rejects_invalid_account_names_for_injection_safety() {
        let vault = InMemoryVault::new();
        assert!(vault.set_secret("bad account; rm -rf /", "x").is_err());
        assert!(vault.set_secret("", "x").is_err());
        assert!(vault.set_secret("line\nbreak", "x").is_err());
    }

    #[test]
    fn hex_roundtrip_preserves_json_and_unicode() {
        let payload = "{\"token\":\"abc\",\"note\":\"café 🚀\"}";
        let encoded = hex_encode(payload.as_bytes());
        assert_eq!(hex_decode(&encoded).as_deref(), Some(payload));
    }

    /// Simulates Apple `/usr/bin/security -i` including its strict 4095-byte line buffer limit.
    struct MockSecurityCliBackend {
        service: String,
        items: Mutex<BTreeMap<String, String>>,
    }

    impl MockSecurityCliBackend {
        fn new() -> Self {
            Self {
                service: KEYCHAIN_SERVICE.to_string(),
                items: Mutex::new(BTreeMap::new()),
            }
        }

        fn keys(&self) -> Vec<String> {
            self.items.lock().unwrap().keys().cloned().collect()
        }
    }

    impl RawKeychainOps for MockSecurityCliBackend {
        fn write_raw(&self, account: &str, value: &str) -> Result<(), String> {
            validate_account(account)?;
            let hex_payload = hex_encode(value.as_bytes());
            let cmd = format!(
                "add-generic-password -U -a {} -s {} -X {}\n",
                account, self.service, hex_payload
            );
            if cmd.len() > 4095 {
                return Err("keychain write failed (exit Some(1))".to_string());
            }
            self.items
                .lock()
                .unwrap()
                .insert(account.to_string(), value.to_string());
            Ok(())
        }

        fn read_raw(&self, account: &str) -> Result<Option<String>, String> {
            validate_account(account)?;
            let Some(val) = self.items.lock().unwrap().get(account).cloned() else {
                return Ok(None);
            };
            let trimmed = val.trim().to_string();
            if trimmed.is_empty() {
                return Ok(None);
            }
            Ok(Some(hex_decode(&trimmed).unwrap_or(trimmed)))
        }

        fn delete_raw(&self, account: &str) -> Result<(), String> {
            validate_account(account)?;
            self.items.lock().unwrap().remove(account);
            Ok(())
        }
    }

    #[test]
    fn chunked_vault_handles_large_oauth_bundle_within_security_cli_line_limit() {
        let backend = MockSecurityCliBackend::new();
        let large_bundle = format!(
            "{{\"access_token\":\"{}\",\"refresh_token\":\"{}\",\"id_token\":\"{}\",\"note\":\"café 🚀\\nline2\"}}",
            "a".repeat(2500),
            "r".repeat(600),
            "i".repeat(3000),
        );
        assert!(large_bundle.len() > 6000);

        set_chunked_secret(&backend, "openai_siwc:tokens", &large_bundle).unwrap();
        assert_eq!(
            get_chunked_secret(&backend, "openai_siwc:tokens")
                .unwrap()
                .as_deref(),
            Some(large_bundle.as_str())
        );

        // Overwrite with smaller chunked value -> stale trailing chunks must be cleaned up.
        let medium_bundle = format!("{{\"access_token\":\"{}\"}}", "m".repeat(2200));
        let keys_before = backend.keys().len();
        set_chunked_secret(&backend, "openai_siwc:tokens", &medium_bundle).unwrap();
        assert!(backend.keys().len() < keys_before);
        assert_eq!(
            get_chunked_secret(&backend, "openai_siwc:tokens")
                .unwrap()
                .as_deref(),
            Some(medium_bundle.as_str())
        );

        // Overwrite with short inline value -> all chunk items must be removed.
        set_chunked_secret(&backend, "openai_siwc:tokens", "short-value").unwrap();
        assert_eq!(backend.keys(), vec!["openai_siwc:tokens".to_string()]);
        assert_eq!(
            get_chunked_secret(&backend, "openai_siwc:tokens")
                .unwrap()
                .as_deref(),
            Some("short-value")
        );
    }

    #[test]
    fn chunked_vault_delete_removes_manifest_and_all_chunks() {
        let backend = MockSecurityCliBackend::new();
        let large = "x".repeat(5000);
        set_chunked_secret(&backend, "openai_siwc:tokens", &large).unwrap();
        assert!(backend.keys().len() > 2);

        delete_chunked_secret(&backend, "openai_siwc:tokens").unwrap();
        assert!(backend.keys().is_empty());
        assert_eq!(
            get_chunked_secret(&backend, "openai_siwc:tokens").unwrap(),
            None
        );
    }

    #[test]
    fn literal_manifest_prefix_roundtrips_verbatim() {
        let backend = MockSecurityCliBackend::new();
        let tricky = "__abyaos_chunked_v1__:99";
        set_chunked_secret(&backend, "openai_siwc:test", tricky).unwrap();
        assert_eq!(
            get_chunked_secret(&backend, "openai_siwc:test")
                .unwrap()
                .as_deref(),
            Some(tricky)
        );
    }
}
