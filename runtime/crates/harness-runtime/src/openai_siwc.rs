//! Official OpenAI Sign in with ChatGPT (OAuth 2.0 + PKCE `S256`) + Direct Responses API adapter
//! (`TDR-AGENTS-001` / `EXP-001`).
//!
//! Security & billing invariants:
//! - Uses official `https://auth.openai.com` OAuth 2.0 + PKCE `S256` with loopback redirect.
//! - Stores OAuth tokens exclusively in `CredentialVault` (macOS Keychain in production).
//! - Sends `POST https://api.openai.com/v1/responses` with `store: false`, `stream: true`.
//! - ZERO automatic fallback to simulated inference or separately billed API keys.
//! - ZERO idle inference or network calls on startup or agent CRUD (IF-05).

use std::fs::File;
use std::io::Read as _;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use futures_util::StreamExt;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio::sync::mpsc;

use crate::inference::{
    estimate_tokens, BoxFuture, InferenceCompletion, InferenceError, InferenceProvider,
    InferenceRequest, ModelDescriptor, OpenAISiwcPreparedProvider, ProviderAuthState,
    ProviderStatus, ProviderVerificationState, ResponsesSseEvent, StreamChunk, UsageQuality,
};
use crate::persistence::{now_ms, AgentInferencePolicy};
use crate::vault::CredentialVault;

pub const OPENAI_AUTH_URL: &str = "https://auth.openai.com/api/accounts/authorize";
pub const OPENAI_TOKEN_URL: &str = "https://auth.openai.com/api/accounts/oauth/token";
pub const OPENAI_MODELS_URL: &str = "https://api.openai.com/v1/models";
pub const OPENAI_RESPONSES_URL: &str = "https://api.openai.com/v1/responses";
pub const OPENAI_RESOURCE: &str = "https://api.openai.com/v1";
pub const OPENAI_DYNAMIC_CLIENT_ID: &str = "dynamic_agent_client";
pub const OPENAI_AGENT_NAME_HINT: &str = "AbyaOS";
pub const OPENAI_ISSUER: &str = "https://auth.openai.com";
pub const OPENAI_SCOPES: &str =
    "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct";

const OPENAI_REQUIRED_DIRECT_SCOPE: &str = "chatgpt.tokens.use.direct";
const VAULT_TOKEN_ACCOUNT: &str = "openai_siwc:tokens";
const VAULT_HOST_ID_ACCOUNT: &str = "openai_siwc:ext_agent_host_id";
const VAULT_CLIENT_ID_ACCOUNT: &str = "openai_siwc:client_id";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StoredOAuthTokens {
    pub access_token: String,
    pub refresh_token: Option<String>,
    #[serde(default)]
    pub id_token: Option<String>,
    pub client_id: String,
    pub expires_at_ms: u64,
    pub scope: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OAuthStartInfo {
    pub authorize_url: String,
    pub redirect_uri: String,
    pub state: String,
    pub expires_in_secs: u64,
}

#[derive(Debug, Deserialize)]
struct TokenEndpointResponse {
    access_token: String,
    #[serde(default)]
    refresh_token: Option<String>,
    #[serde(default)]
    id_token: Option<String>,
    #[serde(default)]
    expires_in: Option<u64>,
    #[serde(default)]
    client_id: Option<String>,
    #[serde(default)]
    scope: Option<String>,
}

#[derive(Debug, Deserialize)]
struct ModelsListResponse {
    #[serde(default)]
    models: Vec<SiwcModelListItem>,
    #[serde(default)]
    data: Vec<ModelListItem>,
}

#[derive(Debug, Deserialize)]
struct SiwcModelListItem {
    slug: String,
    #[serde(default)]
    display_name: Option<String>,
    #[serde(default)]
    visibility: Option<String>,
}

#[derive(Debug, Deserialize)]
struct ModelListItem {
    id: String,
}

fn summarize_http_error_body(body: &str) -> Option<String> {
    let trimmed = body.trim();
    if trimmed.is_empty() {
        return None;
    }
    let summary = if let Ok(val) = serde_json::from_str::<serde_json::Value>(trimmed) {
        if let Some(err) = val.get("error") {
            let code = err.get("code").and_then(|v| v.as_str()).unwrap_or("");
            let msg = err.get("message").and_then(|v| v.as_str()).unwrap_or("");
            match (code.is_empty(), msg.is_empty()) {
                (false, false) => format!("{code}: {msg}"),
                (false, true) => code.to_string(),
                (true, false) => msg.to_string(),
                (true, true) => trimmed.to_string(),
            }
        } else if let Some(detail) = val.get("detail").and_then(|v| v.as_str()) {
            detail.to_string()
        } else {
            trimmed.to_string()
        }
    } else {
        trimmed.to_string()
    };
    let clean: String = summary
        .chars()
        .map(|c| if c == '\n' || c == '\r' { ' ' } else { c })
        .take(240)
        .collect();
    let clean = clean.trim().to_string();
    if clean.is_empty() {
        None
    } else {
        Some(clean)
    }
}

fn parse_models_catalog(body: &str) -> Result<Vec<ModelDescriptor>, String> {
    let list: ModelsListResponse =
        serde_json::from_str(body).map_err(|e| format!("invalid models response: {e}"))?;

    let mut discovered: Vec<ModelDescriptor> = if !list.models.is_empty() {
        let listed: Vec<&SiwcModelListItem> = list
            .models
            .iter()
            .filter(|m| {
                !m.slug.trim().is_empty()
                    && m.visibility.as_deref().map(|v| v == "list").unwrap_or(true)
            })
            .collect();
        let chosen: Vec<&SiwcModelListItem> = if listed.is_empty() {
            list.models
                .iter()
                .filter(|m| !m.slug.trim().is_empty())
                .collect()
        } else {
            listed
        };
        chosen
            .into_iter()
            .map(|m| ModelDescriptor {
                display_name: m
                    .display_name
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(String::from)
                    .unwrap_or_else(|| format!("OpenAI {}", m.slug)),
                id: m.slug.clone(),
                provider_id: "openai_siwc".to_string(),
                supported_reasoning_efforts: vec![
                    "low".to_string(),
                    "medium".to_string(),
                    "high".to_string(),
                ],
                max_output_tokens: 16384,
                default_latency_ms: 500,
                is_simulated: false,
            })
            .collect()
    } else {
        let mut legacy: Vec<ModelDescriptor> = list
            .data
            .into_iter()
            .filter(|m| {
                m.id.starts_with("gpt-")
                    || m.id.starts_with("o1")
                    || m.id.starts_with("o3")
                    || m.id.starts_with("o4")
            })
            .map(|m| ModelDescriptor {
                display_name: format!("OpenAI {}", m.id),
                id: m.id,
                provider_id: "openai_siwc".to_string(),
                supported_reasoning_efforts: vec![
                    "low".to_string(),
                    "medium".to_string(),
                    "high".to_string(),
                ],
                max_output_tokens: 16384,
                default_latency_ms: 500,
                is_simulated: false,
            })
            .collect();
        legacy.sort_by(|a, b| a.id.cmp(&b.id));
        legacy
    };

    if discovered.is_empty() {
        discovered = default_openai_models();
    }
    Ok(discovered)
}

fn random_bytes(num_bytes: usize) -> Vec<u8> {
    let mut buf = vec![0u8; num_bytes];
    if let Ok(mut f) = File::open("/dev/urandom") {
        let _ = f.read_exact(&mut buf);
    } else {
        let ts = now_ms();
        for (i, b) in buf.iter_mut().enumerate() {
            *b = ((ts.wrapping_mul(6364136223846793005).wrapping_add(i as u64)) >> 24) as u8;
        }
    }
    buf
}

fn random_url_safe(num_bytes: usize) -> String {
    URL_SAFE_NO_PAD.encode(random_bytes(num_bytes))
}

/// Generates a standards-compliant RFC 9562 UUIDv4 formatted as `urn:uuid:<uuid>`.
pub fn generate_urn_uuid_v4() -> String {
    let mut bytes = random_bytes(16);
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    format!(
        "urn:uuid:{:02x}{:02x}{:02x}{:02x}-{:02x}{:02x}-{:02x}{:02x}-{:02x}{:02x}-{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}",
        bytes[0],
        bytes[1],
        bytes[2],
        bytes[3],
        bytes[4],
        bytes[5],
        bytes[6],
        bytes[7],
        bytes[8],
        bytes[9],
        bytes[10],
        bytes[11],
        bytes[12],
        bytes[13],
        bytes[14],
        bytes[15],
    )
}

/// Validates that `ext_agent_host_id` uses an OpenAI-accepted URI format:
/// `urn:uuid:<UUID>`, `urn:ietf:params:oauth:jwk-thumbprint:<...>`, or `did:key:<...>`.
pub fn is_valid_ext_agent_host_id(value: &str) -> bool {
    if let Some(uuid) = value.strip_prefix("urn:uuid:") {
        let bytes = uuid.as_bytes();
        if bytes.len() != 36 {
            return false;
        }
        return bytes.iter().enumerate().all(|(idx, b)| {
            if matches!(idx, 8 | 13 | 18 | 23) {
                *b == b'-'
            } else {
                b.is_ascii_hexdigit()
            }
        });
    }
    if let Some(rest) = value.strip_prefix("urn:ietf:params:oauth:jwk-thumbprint:") {
        return !rest.is_empty() && !rest.chars().any(char::is_whitespace);
    }
    if let Some(rest) = value.strip_prefix("did:key:") {
        return !rest.is_empty() && !rest.chars().any(char::is_whitespace);
    }
    false
}

fn is_valid_issued_client_id(value: &str) -> bool {
    let trimmed = value.trim();
    !trimmed.is_empty() && trimmed != OPENAI_DYNAMIC_CLIENT_ID
}

fn scope_contains(scope: &str, required: &str) -> bool {
    scope.split_ascii_whitespace().any(|s| s == required)
}

pub struct AuthorizeUrlParams<'a> {
    pub issued_client_id: Option<&'a str>,
    pub redirect_uri: &'a str,
    pub state: &'a str,
    pub nonce: &'a str,
    pub code_challenge: &'a str,
    pub ext_agent_host_id: &'a str,
    pub id_token_hint: Option<&'a str>,
}

/// Builds the official OpenAI Sign in with ChatGPT OAuth 2.0 + PKCE authorize URL.
///
/// For initial dynamic registration (`issued_client_id == None`), sends
/// `client_id=dynamic_agent_client` with `agent_name_hint` and omits `id_token_hint`.
/// For returning reauthorization (`issued_client_id == Some(id)`), reuses the issued
/// `client_id`, omits `agent_name_hint`, and optionally includes `id_token_hint`.
pub fn build_authorize_url(params: &AuthorizeUrlParams<'_>) -> String {
    let valid_issued = params
        .issued_client_id
        .map(str::trim)
        .filter(|id| is_valid_issued_client_id(id));
    let client_id = valid_issued.unwrap_or(OPENAI_DYNAMIC_CLIENT_ID);

    let mut url = format!(
        "{OPENAI_AUTH_URL}?response_type=code&client_id={}&redirect_uri={}&scope={}&state={}&nonce={}&code_challenge={}&code_challenge_method=S256&resource={}&ext_agent_host_id={}",
        url_encode(client_id),
        url_encode(params.redirect_uri),
        url_encode(OPENAI_SCOPES),
        url_encode(params.state),
        url_encode(params.nonce),
        url_encode(params.code_challenge),
        url_encode(OPENAI_RESOURCE),
        url_encode(params.ext_agent_host_id),
    );

    if valid_issued.is_none() {
        url.push_str("&agent_name_hint=");
        url.push_str(&url_encode(OPENAI_AGENT_NAME_HINT));
    } else if let Some(hint) = params
        .id_token_hint
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        url.push_str("&id_token_hint=");
        url.push_str(&url_encode(hint));
    }

    url
}

#[derive(Debug, Default, PartialEq, Eq)]
struct OAuthCallbackParams {
    code: Option<String>,
    state: Option<String>,
    client_id: Option<String>,
    scope: Option<String>,
    error: Option<String>,
    error_description: Option<String>,
}

fn parse_oauth_callback_query(query: &str) -> OAuthCallbackParams {
    let mut parsed = OAuthCallbackParams::default();
    for pair in query.split('&') {
        if let Some((k, v)) = pair.split_once('=') {
            match k {
                "code" => parsed.code = Some(url_decode(v)),
                "state" => parsed.state = Some(url_decode(v)),
                "client_id" => parsed.client_id = Some(url_decode(v)),
                "scope" => parsed.scope = Some(url_decode(v)),
                "error" => parsed.error = Some(url_decode(v)),
                "error_description" => parsed.error_description = Some(url_decode(v)),
                _ => {}
            }
        }
    }
    parsed
}

fn resolve_callback_client_id(
    expected_issued_client_id: Option<&str>,
    returned_client_id: Option<&str>,
) -> Result<String, String> {
    match expected_issued_client_id
        .map(str::trim)
        .filter(|id| is_valid_issued_client_id(id))
    {
        None => match returned_client_id
            .map(str::trim)
            .filter(|id| is_valid_issued_client_id(id))
        {
            Some(issued) => Ok(issued.to_string()),
            None => Err(
                "OAuth registration incomplete: callback did not include an issued client_id."
                    .to_string(),
            ),
        },
        Some(saved) => {
            if let Some(returned) = returned_client_id
                .map(str::trim)
                .filter(|id| !id.is_empty())
            {
                if returned != saved {
                    return Err("OAuth callback returned a mismatched client_id.".to_string());
                }
            }
            Ok(saved.to_string())
        }
    }
}

fn validate_id_token_claims(
    id_token: &str,
    expected_client_id: &str,
    expected_nonce: &str,
    now_secs: u64,
) -> Result<(), String> {
    let mut parts = id_token.split('.');
    let _header = parts
        .next()
        .ok_or_else(|| "ID token is malformed".to_string())?;
    let payload_b64 = parts
        .next()
        .ok_or_else(|| "ID token is missing payload".to_string())?;
    let _sig = parts
        .next()
        .ok_or_else(|| "ID token is missing signature".to_string())?;
    if parts.next().is_some() {
        return Err("ID token has unexpected extra segments".to_string());
    }

    let decoded = URL_SAFE_NO_PAD
        .decode(payload_b64.trim_end_matches('='))
        .map_err(|e| format!("failed to base64url-decode ID token payload: {e}"))?;
    let claims: serde_json::Value = serde_json::from_slice(&decoded)
        .map_err(|e| format!("invalid ID token payload JSON: {e}"))?;

    let iss = claims.get("iss").and_then(|v| v.as_str()).unwrap_or("");
    if iss != OPENAI_ISSUER {
        return Err(format!("ID token issuer mismatch: {iss}"));
    }

    let aud_matches = match claims.get("aud") {
        Some(serde_json::Value::String(s)) => s == expected_client_id,
        Some(serde_json::Value::Array(arr)) => {
            arr.iter().any(|v| v.as_str() == Some(expected_client_id))
        }
        _ => false,
    };
    if !aud_matches {
        return Err("ID token audience does not match issued client_id".to_string());
    }

    let nonce = claims.get("nonce").and_then(|v| v.as_str()).unwrap_or("");
    if nonce != expected_nonce {
        return Err("ID token nonce mismatch".to_string());
    }

    if let Some(exp) = claims.get("exp").and_then(|v| v.as_u64()) {
        if exp <= now_secs.saturating_sub(60) {
            return Err("ID token is expired".to_string());
        }
    }

    Ok(())
}

pub fn pkce_s256_challenge(verifier: &str) -> String {
    let digest = Sha256::digest(verifier.as_bytes());
    URL_SAFE_NO_PAD.encode(digest)
}

fn url_encode(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for b in input.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char);
            }
            _ => {
                use std::fmt::Write as _;
                let _ = write!(&mut out, "%{b:02X}");
            }
        }
    }
    out
}

fn html_escape(input: &str) -> String {
    input
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&#39;")
}

fn url_decode(input: &str) -> String {
    let mut bytes = Vec::with_capacity(input.len());
    let raw = input.as_bytes();
    let mut i = 0;
    while i < raw.len() {
        if raw[i] == b'%' && i + 2 < raw.len() {
            let hi = (raw[i + 1] as char).to_digit(16);
            let lo = (raw[i + 2] as char).to_digit(16);
            if let (Some(h), Some(l)) = (hi, lo) {
                bytes.push(((h << 4) | l) as u8);
                i += 3;
                continue;
            }
        } else if raw[i] == b'+' {
            bytes.push(b' ');
            i += 1;
            continue;
        }
        bytes.push(raw[i]);
        i += 1;
    }
    String::from_utf8_lossy(&bytes).to_string()
}

/// Live OpenAI Sign in with ChatGPT provider backed by `CredentialVault` and `reqwest` (`rustls-tls`).
pub struct OpenAISiwcProvider {
    vault: Arc<dyn CredentialVault>,
    http: reqwest::Client,
    status: Mutex<ProviderStatus>,
    auth_state: Mutex<ProviderAuthState>,
    verification_state: Mutex<ProviderVerificationState>,
    last_auth_error: Mutex<Option<String>>,
    active_oauth_cancel: Mutex<Option<Arc<tokio::sync::Notify>>>,
    models: Mutex<Vec<ModelDescriptor>>,
    refresh_lock: tokio::sync::Mutex<()>,
    // TEMPORARY TESTING CAP: default ON for live OpenAI
    lowest_model_cap: AtomicBool,
}

impl OpenAISiwcProvider {
    pub fn new(vault: Arc<dyn CredentialVault>) -> Self {
        let (initial_auth, initial_error) = match vault.get_secret(VAULT_TOKEN_ACCOUNT) {
            Ok(Some(_)) => (ProviderAuthState::Authorized, None),
            Ok(None) => (ProviderAuthState::NotConfigured, None),
            Err(err) => (
                ProviderAuthState::VaultUnavailable,
                Some(format!("Credential vault unavailable: {err}")),
            ),
        };
        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(120))
            .build()
            .unwrap_or_else(|_| reqwest::Client::new());

        Self {
            vault,
            http,
            status: Mutex::new(if initial_auth == ProviderAuthState::Authorized {
                ProviderStatus::Online
            } else {
                ProviderStatus::Disconnected
            }),
            auth_state: Mutex::new(initial_auth),
            verification_state: Mutex::new(ProviderVerificationState::Unverified),
            last_auth_error: Mutex::new(initial_error),
            active_oauth_cancel: Mutex::new(None),
            models: Mutex::new(default_openai_models()),
            refresh_lock: tokio::sync::Mutex::new(()),
            // TEMPORARY TESTING CAP: default ON for live OpenAI
            lowest_model_cap: AtomicBool::new(true),
        }
    }

    pub fn auth_state(&self) -> ProviderAuthState {
        *self.auth_state.lock().unwrap()
    }

    pub fn verification_state(&self) -> ProviderVerificationState {
        *self.verification_state.lock().unwrap()
    }

    pub fn is_inference_eligible(&self) -> bool {
        self.auth_state() == ProviderAuthState::Authorized
            && self.verification_state() == ProviderVerificationState::Verified
    }

    pub fn last_auth_error(&self) -> Option<String> {
        self.last_auth_error.lock().unwrap().clone()
    }

    pub fn vault_backend(&self) -> &'static str {
        self.vault.backend_name()
    }

    pub fn is_authorized(&self) -> bool {
        self.auth_state() == ProviderAuthState::Authorized
    }

    pub fn revoke(&self) {
        if let Some(cancel) = self.active_oauth_cancel.lock().unwrap().take() {
            cancel.notify_waiters();
        }
        let _ = self.vault.delete_secret(VAULT_TOKEN_ACCOUNT);
        *self.auth_state.lock().unwrap() = ProviderAuthState::Revoked;
        *self.verification_state.lock().unwrap() = ProviderVerificationState::Unverified;
        *self.status.lock().unwrap() = ProviderStatus::Disconnected;
        *self.last_auth_error.lock().unwrap() = None;
    }

    /// Cancels any in-progress browser OAuth loopback listener without producing an authorized state.
    pub fn cancel_oauth_flow(&self) -> bool {
        let had_active = if let Some(cancel) = self.active_oauth_cancel.lock().unwrap().take() {
            cancel.notify_waiters();
            true
        } else {
            false
        };
        let mut auth = self.auth_state.lock().unwrap();
        if *auth == ProviderAuthState::Authorizing {
            *auth = ProviderAuthState::NotConfigured;
            *self.verification_state.lock().unwrap() = ProviderVerificationState::Unverified;
            *self.last_auth_error.lock().unwrap() =
                Some("Authorization cancelled by user.".to_string());
        }
        had_active
    }

    /// Validates OAuth callback query parameters deterministically.
    /// Returns `Ok(authorization_code)` or `Err((html_response, sanitized_error))` after updating state.
    #[cfg(test)]
    pub(crate) fn validate_oauth_callback_params(
        &self,
        code: Option<String>,
        returned_state: Option<String>,
        expected_state: &str,
        oauth_error: Option<String>,
    ) -> Result<String, (String, String)> {
        if let Some(err) = oauth_error {
            let reason = format!("Authorization cancelled or rejected in browser ({err}).");
            *self.auth_state.lock().unwrap() = ProviderAuthState::AuthFailed;
            *self.verification_state.lock().unwrap() = ProviderVerificationState::Unverified;
            *self.last_auth_error.lock().unwrap() = Some(reason.clone());
            let html = format!(
                "<html><body><h2>Sign in with ChatGPT cancelled or failed</h2><p>{}</p><p>You may close this tab.</p></body></html>",
                html_escape(&err)
            );
            return Err((html, reason));
        }
        if returned_state.as_deref() != Some(expected_state) {
            let reason = "OAuth state mismatch; authorization rejected.".to_string();
            *self.auth_state.lock().unwrap() = ProviderAuthState::AuthFailed;
            *self.verification_state.lock().unwrap() = ProviderVerificationState::Unverified;
            *self.last_auth_error.lock().unwrap() = Some(reason.clone());
            let html = "<html><body><h2>OAuth state mismatch</h2><p>Please retry from Settings.</p></body></html>".to_string();
            return Err((html, reason));
        }
        if let Some(auth_code) = code.filter(|c| !c.trim().is_empty()) {
            Ok(auth_code)
        } else {
            let reason = "Missing authorization code in OAuth callback.".to_string();
            *self.auth_state.lock().unwrap() = ProviderAuthState::AuthFailed;
            *self.verification_state.lock().unwrap() = ProviderVerificationState::Unverified;
            *self.last_auth_error.lock().unwrap() = Some(reason.clone());
            let html = "<html><body><h2>Missing authorization code</h2></body></html>".to_string();
            Err((html, reason))
        }
    }

    fn get_or_create_host_id(&self) -> String {
        if let Ok(Some(existing)) = self.vault.get_secret(VAULT_HOST_ID_ACCOUNT) {
            if is_valid_ext_agent_host_id(&existing) {
                return existing;
            }
        }
        let generated = generate_urn_uuid_v4();
        let _ = self.vault.set_secret(VAULT_HOST_ID_ACCOUNT, &generated);
        generated
    }

    fn stored_issued_client_id(&self) -> Option<String> {
        if let Ok(Some(id)) = self.vault.get_secret(VAULT_CLIENT_ID_ACCOUNT) {
            if is_valid_issued_client_id(&id) {
                return Some(id.trim().to_string());
            }
        }
        if let Ok(Some(raw)) = self.vault.get_secret(VAULT_TOKEN_ACCOUNT) {
            if let Ok(tokens) = serde_json::from_str::<StoredOAuthTokens>(&raw) {
                if is_valid_issued_client_id(&tokens.client_id) {
                    return Some(tokens.client_id.trim().to_string());
                }
            }
        }
        None
    }

    fn stored_id_token(&self) -> Option<String> {
        let raw = self.vault.get_secret(VAULT_TOKEN_ACCOUNT).ok()??;
        let tokens: StoredOAuthTokens = serde_json::from_str(&raw).ok()?;
        tokens
            .id_token
            .map(|t| t.trim().to_string())
            .filter(|t| !t.is_empty())
    }

    /// Starts an interactive Sign in with ChatGPT OAuth 2.0 + PKCE (`S256`) flow on an ephemeral
    /// loopback port (`127.0.0.1:0`). The background task waits up to 180 seconds for the browser
    /// callback, exchanges the authorization code for tokens, and stores them in `CredentialVault`.
    pub async fn start_oauth_flow(self: &Arc<Self>) -> Result<OAuthStartInfo, String> {
        let listener = TcpListener::bind("127.0.0.1:0")
            .await
            .map_err(|e| format!("failed to bind OAuth loopback listener: {e}"))?;
        let port = listener
            .local_addr()
            .map_err(|e| format!("loopback addr error: {e}"))?
            .port();
        let redirect_uri = format!("http://127.0.0.1:{port}/callback");
        let verifier = random_url_safe(48);
        let challenge = pkce_s256_challenge(&verifier);
        let state = random_url_safe(24);
        let nonce = random_url_safe(24);
        let host_id = self.get_or_create_host_id();
        let existing_client_id = self.stored_issued_client_id();
        let id_token_hint = self.stored_id_token();

        let authorize_url = build_authorize_url(&AuthorizeUrlParams {
            issued_client_id: existing_client_id.as_deref(),
            redirect_uri: &redirect_uri,
            state: &state,
            nonce: &nonce,
            code_challenge: &challenge,
            ext_agent_host_id: &host_id,
            id_token_hint: id_token_hint.as_deref(),
        });

        // Cancel any prior pending OAuth loopback listener before starting a new flow.
        if let Some(prev_cancel) = self.active_oauth_cancel.lock().unwrap().take() {
            prev_cancel.notify_waiters();
        }
        let cancel_notify = Arc::new(tokio::sync::Notify::new());
        *self.active_oauth_cancel.lock().unwrap() = Some(Arc::clone(&cancel_notify));
        *self.auth_state.lock().unwrap() = ProviderAuthState::Authorizing;
        *self.verification_state.lock().unwrap() = ProviderVerificationState::Unverified;
        *self.last_auth_error.lock().unwrap() = None;

        let provider = Arc::clone(self);
        let expected_state = state.clone();
        let expected_nonce = nonce.clone();
        let redirect_clone = redirect_uri.clone();
        tokio::spawn(async move {
            let deadline = tokio::time::Instant::now() + Duration::from_secs(180);
            loop {
                let accept_res = tokio::select! {
                    _ = cancel_notify.notified() => {
                        return;
                    }
                    res = tokio::time::timeout_at(deadline, listener.accept()) => res,
                };
                let Ok(Ok((mut socket, _))) = accept_res else {
                    let mut auth = provider.auth_state.lock().unwrap();
                    if *auth == ProviderAuthState::Authorizing {
                        *auth = ProviderAuthState::AuthFailed;
                        *provider.last_auth_error.lock().unwrap() = Some(
                            "Authorization timed out after 180 seconds without receiving a browser callback."
                                .to_string(),
                        );
                    }
                    return;
                };
                let mut buf = vec![0u8; 8192];
                let Ok(n) = socket.read(&mut buf).await else {
                    continue;
                };
                if n == 0 {
                    continue;
                }
                let req_text = String::from_utf8_lossy(&buf[..n]);
                let first_line = req_text.lines().next().unwrap_or("");
                let target = first_line.split_whitespace().nth(1).unwrap_or("");
                let (route_path, query) = target.split_once('?').unwrap_or((target, ""));

                if route_path != "/callback" {
                    let not_found =
                        "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
                    let _ = socket.write_all(not_found.as_bytes()).await;
                    let _ = socket.shutdown().await;
                    continue;
                }
                let _ = provider.active_oauth_cancel.lock().unwrap().take();

                let cb = parse_oauth_callback_query(query);

                let html = if cb.state.as_deref() != Some(expected_state.as_str()) {
                    *provider.auth_state.lock().unwrap() = ProviderAuthState::AuthFailed;
                    *provider.last_auth_error.lock().unwrap() =
                        Some("OAuth state mismatch.".to_string());
                    "<html><body><h2>OAuth state mismatch</h2><p>Please retry from AbyaOS Settings.</p></body></html>".to_string()
                } else if let Some(err) = cb.error {
                    if err == "invalid_client" {
                        let _ = provider.vault.delete_secret(VAULT_CLIENT_ID_ACCOUNT);
                    }
                    *provider.auth_state.lock().unwrap() = ProviderAuthState::AuthFailed;
                    *provider.last_auth_error.lock().unwrap() = Some(err.clone());
                    let detail = cb
                        .error_description
                        .map(|d| format!("<p>{}</p>", html_escape(&d)))
                        .unwrap_or_default();
                    format!(
                        "<html><body><h2>Sign in with ChatGPT cancelled or failed</h2><p>{}</p>{}<p>You may close this tab.</p></body></html>",
                        html_escape(&err),
                        detail
                    )
                } else {
                    match resolve_callback_client_id(
                        existing_client_id.as_deref(),
                        cb.client_id.as_deref(),
                    ) {
                        Err(err) => {
                            *provider.auth_state.lock().unwrap() = ProviderAuthState::AuthFailed;
                            *provider.last_auth_error.lock().unwrap() = Some(err.clone());
                            format!(
                                "<html><body><h2>Registration incomplete</h2><p>{}</p><p>You may close this tab and retry from AbyaOS Settings.</p></body></html>",
                                html_escape(&err)
                            )
                        }
                        Ok(issued_client_id) => {
                            if let Some(auth_code) = cb.code {
                                match provider
                                    .exchange_authorization_code(
                                        &auth_code,
                                        &issued_client_id,
                                        &verifier,
                                        &redirect_clone,
                                        &expected_nonce,
                                    )
                                    .await
                                {
                                    Ok(()) => {
                                        *provider.verification_state.lock().unwrap() =
                                            ProviderVerificationState::Verifying;
                                        match provider.refresh_models().await {
                                            Ok(_) => "<html><body><h2>Connected to OpenAI (Sign in with ChatGPT)</h2><p>Tokens stored in macOS Keychain and model eligibility verified. You may close this tab and return to AbyaOS.</p></body></html>".to_string(),
                                            Err(err) => {
                                                if provider.auth_state() == ProviderAuthState::Authorized {
                                                    *provider.verification_state.lock().unwrap() =
                                                        ProviderVerificationState::VerificationFailed;
                                                    *provider.last_auth_error.lock().unwrap() = Some(format!(
                                                        "Signed in, but inference eligibility verification failed: {err}"
                                                    ));
                                                }
                                                format!(
                                                    "<html><body><h2>Signed in — Verification Incomplete</h2><p>{}</p><p>You may close this tab and retry verification in the app.</p></body></html>",
                                                    html_escape(&err)
                                                )
                                            }
                                        }
                                    }
                                    Err(err) => {
                                        if err.contains("keychain") || err.contains("vault") {
                                            *provider.auth_state.lock().unwrap() =
                                                ProviderAuthState::VaultUnavailable;
                                        } else {
                                            *provider.auth_state.lock().unwrap() =
                                                ProviderAuthState::AuthFailed;
                                        }
                                        *provider.verification_state.lock().unwrap() =
                                            ProviderVerificationState::Unverified;
                                        *provider.last_auth_error.lock().unwrap() =
                                            Some(err.clone());
                                        format!(
                                            "<html><body><h2>Token exchange failed</h2><p>{}</p><p>You may close this tab.</p></body></html>",
                                            html_escape(&err)
                                        )
                                    }
                                }
                            } else {
                                *provider.auth_state.lock().unwrap() =
                                    ProviderAuthState::AuthFailed;
                                *provider.last_auth_error.lock().unwrap() =
                                    Some("Missing authorization code.".to_string());
                                "<html><body><h2>Missing authorization code</h2></body></html>"
                                    .to_string()
                            }
                        }
                    }
                };

                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    html.len(),
                    html
                );
                let _ = socket.write_all(response.as_bytes()).await;
                let _ = socket.shutdown().await;
                break;
            }
        });

        Ok(OAuthStartInfo {
            authorize_url,
            redirect_uri,
            state,
            expires_in_secs: 180,
        })
    }

    async fn exchange_authorization_code(
        &self,
        code: &str,
        issued_client_id: &str,
        code_verifier: &str,
        redirect_uri: &str,
        expected_nonce: &str,
    ) -> Result<(), String> {
        if !is_valid_issued_client_id(issued_client_id) {
            return Err("invalid issued client_id for token exchange".to_string());
        }
        let form = [
            ("grant_type", "authorization_code"),
            ("client_id", issued_client_id),
            ("code", code),
            ("code_verifier", code_verifier),
            ("redirect_uri", redirect_uri),
            ("resource", OPENAI_RESOURCE),
        ];
        let resp = self
            .http
            .post(OPENAI_TOKEN_URL)
            .form(&form)
            .send()
            .await
            .map_err(|e| format!("token endpoint request failed: {e}"))?;

        if !resp.status().is_success() {
            let status = resp.status();
            let body = resp.text().await.unwrap_or_default();
            return Err(format!("token endpoint returned HTTP {status}: {body}"));
        }

        let parsed: TokenEndpointResponse = resp
            .json()
            .await
            .map_err(|e| format!("invalid token endpoint JSON: {e}"))?;

        if let Some(id_tok) = parsed.id_token.as_deref() {
            validate_id_token_claims(id_tok, issued_client_id, expected_nonce, now_ms() / 1000)?;
        }

        if let Some(scope) = parsed.scope.as_deref() {
            if !scope_contains(scope, OPENAI_REQUIRED_DIRECT_SCOPE) {
                return Err(
                    "Sign-in succeeded, but ChatGPT plan usage permission (chatgpt.tokens.use.direct) was not granted. Please authorize ChatGPT plan usage and retry."
                        .to_string(),
                );
            }
        }

        let final_client_id = parsed
            .client_id
            .filter(|id| is_valid_issued_client_id(id))
            .unwrap_or_else(|| issued_client_id.to_string());

        let expires_in_ms = parsed.expires_in.unwrap_or(3600).saturating_mul(1000);
        let stored = StoredOAuthTokens {
            access_token: parsed.access_token,
            refresh_token: parsed.refresh_token,
            id_token: parsed.id_token,
            client_id: final_client_id.clone(),
            expires_at_ms: now_ms().saturating_add(expires_in_ms),
            scope: parsed.scope,
        };
        let json =
            serde_json::to_string(&stored).map_err(|e| format!("serialize token bundle: {e}"))?;
        let _ = self
            .vault
            .set_secret(VAULT_CLIENT_ID_ACCOUNT, &final_client_id);
        self.vault.set_secret(VAULT_TOKEN_ACCOUNT, &json)?;
        *self.auth_state.lock().unwrap() = ProviderAuthState::Authorized;
        *self.status.lock().unwrap() = ProviderStatus::Online;
        Ok(())
    }

    async fn ensure_valid_access_token(&self) -> Result<String, InferenceError> {
        let _guard = self.refresh_lock.lock().await;
        let raw = self
            .vault
            .get_secret(VAULT_TOKEN_ACCOUNT)
            .map_err(|e| InferenceError::ProviderNotAuthorized(format!("vault error: {e}")))?
            .ok_or_else(|| {
                InferenceError::ProviderNotAuthorized(
                    "Sign in with ChatGPT is not connected. Authorize in Settings.".to_string(),
                )
            })?;

        let tokens: StoredOAuthTokens = serde_json::from_str(&raw).map_err(|_| {
            InferenceError::ProviderNotAuthorized(
                "Stored OAuth token bundle is invalid; please sign in again.".to_string(),
            )
        })?;

        // Refresh if within 60 seconds of expiry.
        if now_ms().saturating_add(60_000) < tokens.expires_at_ms {
            return Ok(tokens.access_token);
        }

        if !is_valid_issued_client_id(&tokens.client_id) {
            return Err(InferenceError::ProviderNotAuthorized(
                "Stored OAuth client registration is invalid; please sign in again.".to_string(),
            ));
        }

        let Some(refresh_token) = tokens.refresh_token.as_deref() else {
            let msg = "OAuth access token expired and no refresh token is available; please sign in again.".to_string();
            *self.auth_state.lock().unwrap() = ProviderAuthState::Expired;
            *self.verification_state.lock().unwrap() = ProviderVerificationState::Unverified;
            *self.status.lock().unwrap() = ProviderStatus::Disconnected;
            *self.last_auth_error.lock().unwrap() = Some(msg.clone());
            return Err(InferenceError::ProviderNotAuthorized(msg));
        };

        let form = [
            ("grant_type", "refresh_token"),
            ("client_id", tokens.client_id.as_str()),
            ("refresh_token", refresh_token),
            ("resource", OPENAI_RESOURCE),
        ];
        let resp = self
            .http
            .post(OPENAI_TOKEN_URL)
            .form(&form)
            .send()
            .await
            .map_err(|_| InferenceError::ProviderDisconnected)?;

        if !resp.status().is_success() {
            let body = resp.text().await.unwrap_or_default();
            if body.contains("invalid_client") {
                let _ = self.vault.delete_secret(VAULT_CLIENT_ID_ACCOUNT);
                self.revoke();
                return Err(InferenceError::ProviderNotAuthorized(
                    "OpenAI OAuth client registration is no longer valid; please sign in again."
                        .to_string(),
                ));
            }
            if body.contains("chatpass_v2_scope_not_authorized")
                || body.contains("invalid_grant")
                || body.contains("invalid_refresh_token")
                || body.contains("token_expired")
                || body.contains("refresh_token_expired")
                || body.contains("refresh_token_invalidated")
                || body.contains("refresh_token_reused")
            {
                self.revoke();
                return Err(InferenceError::ProviderNotAuthorized(
                    "OpenAI authorization was revoked or expired; please sign in again."
                        .to_string(),
                ));
            }
            return Err(InferenceError::ProviderDisconnected);
        }

        let parsed: TokenEndpointResponse = resp
            .json()
            .await
            .map_err(|_| InferenceError::MalformedStream)?;
        let expires_in_ms = parsed.expires_in.unwrap_or(3600).saturating_mul(1000);
        let updated = StoredOAuthTokens {
            access_token: parsed.access_token.clone(),
            refresh_token: parsed.refresh_token.or(tokens.refresh_token),
            id_token: parsed.id_token.or(tokens.id_token),
            client_id: parsed
                .client_id
                .filter(|id| is_valid_issued_client_id(id))
                .unwrap_or(tokens.client_id),
            expires_at_ms: now_ms().saturating_add(expires_in_ms),
            scope: parsed.scope.or(tokens.scope),
        };
        if let Ok(json) = serde_json::to_string(&updated) {
            if let Err(err) = self.vault.set_secret(VAULT_TOKEN_ACCOUNT, &json) {
                let msg = format!("Failed to persist refreshed credentials in vault: {err}");
                *self.auth_state.lock().unwrap() = ProviderAuthState::VaultUnavailable;
                *self.verification_state.lock().unwrap() = ProviderVerificationState::Unverified;
                *self.last_auth_error.lock().unwrap() = Some(msg.clone());
                return Err(InferenceError::ProviderNotAuthorized(msg));
            }
        }
        Ok(parsed.access_token)
    }

    /// Discovers eligible models via `GET https://api.openai.com/v1/models` using the OAuth token.
    pub async fn refresh_models(&self) -> Result<Vec<ModelDescriptor>, String> {
        let token = self
            .ensure_valid_access_token()
            .await
            .map_err(|e| e.to_string())?;
        let resp = self
            .http
            .get(OPENAI_MODELS_URL)
            .bearer_auth(&token)
            .send()
            .await
            .map_err(|e| format!("models request failed: {e}"))?;

        if !resp.status().is_success() {
            let status = resp.status();
            let body = resp.text().await.unwrap_or_default();
            if body.contains("chatpass_v2_scope_not_authorized") {
                self.revoke();
            }
            if let Some(detail) = summarize_http_error_body(&body) {
                return Err(format!("models endpoint returned HTTP {status}: {detail}"));
            }
            return Err(format!("models endpoint returned HTTP {status}"));
        }

        let body = resp
            .text()
            .await
            .map_err(|e| format!("failed to read models response: {e}"))?;
        let discovered = parse_models_catalog(&body)?;
        *self.models.lock().unwrap() = discovered.clone();
        *self.verification_state.lock().unwrap() = ProviderVerificationState::Verified;
        *self.status.lock().unwrap() = ProviderStatus::Online;
        *self.last_auth_error.lock().unwrap() = None;
        Ok(discovered)
    }
}

fn default_openai_models() -> Vec<ModelDescriptor> {
    vec![
        ModelDescriptor {
            id: "gpt-4.1-mini".to_string(),
            provider_id: "openai_siwc".to_string(),
            display_name: "OpenAI gpt-4.1-mini".to_string(),
            supported_reasoning_efforts: vec![
                "low".to_string(),
                "medium".to_string(),
                "high".to_string(),
            ],
            max_output_tokens: 16384,
            default_latency_ms: 500,
            is_simulated: false,
        },
        ModelDescriptor {
            id: "gpt-4.1".to_string(),
            provider_id: "openai_siwc".to_string(),
            display_name: "OpenAI gpt-4.1".to_string(),
            supported_reasoning_efforts: vec![
                "low".to_string(),
                "medium".to_string(),
                "high".to_string(),
            ],
            max_output_tokens: 16384,
            default_latency_ms: 700,
            is_simulated: false,
        },
    ]
}

// TEMPORARY TESTING CAP: deterministically pick the lowest/cheapest text model available
fn is_dated_model_snapshot(id: &str) -> bool {
    let bytes = id.as_bytes();
    if bytes.len() < 11 {
        return false;
    }
    let suffix = &bytes[bytes.len() - 11..];
    suffix[0] == b'-'
        && suffix[1..5].iter().all(u8::is_ascii_digit)
        && suffix[5] == b'-'
        && suffix[6..8].iter().all(u8::is_ascii_digit)
        && suffix[8] == b'-'
        && suffix[9..11].iter().all(u8::is_ascii_digit)
}

pub fn select_lowest_openai_model(models: &[ModelDescriptor]) -> Option<ModelDescriptor> {
    if models.is_empty() {
        return default_openai_models().into_iter().next();
    }
    const EXCLUDED_SUBSTRINGS: &[&str] = &[
        "audio",
        "realtime",
        "transcribe",
        "tts",
        "image",
        "search",
        "embedding",
        "moderation",
        "whisper",
        "dall-e",
        "instruct",
    ];
    let filtered: Vec<&ModelDescriptor> = models
        .iter()
        .filter(|m| {
            let lower = m.id.to_ascii_lowercase();
            !EXCLUDED_SUBSTRINGS.iter().any(|bad| lower.contains(bad))
        })
        .collect();
    let candidates: Vec<&ModelDescriptor> = if filtered.is_empty() {
        models.iter().collect()
    } else {
        filtered
    };

    let rank = |m: &ModelDescriptor| -> (u8, bool, usize, String) {
        let lower = m.id.to_ascii_lowercase();
        let tier = if lower == "gpt-4.1-nano" || lower.starts_with("gpt-4.1-nano-") {
            0
        } else if lower == "gpt-5-nano" || lower.starts_with("gpt-5-nano-") {
            1
        } else if lower.contains("-nano") {
            2
        } else if lower == "gpt-4o-mini" || lower.starts_with("gpt-4o-mini-") {
            3
        } else if lower == "gpt-4.1-mini" || lower.starts_with("gpt-4.1-mini-") {
            4
        } else if lower == "gpt-5-mini" || lower.starts_with("gpt-5-mini-") {
            5
        } else if lower.starts_with("gpt-") && lower.contains("-mini") {
            6
        } else if lower.contains("-mini") {
            7
        } else if lower.starts_with("gpt-3.5") {
            8
        } else if lower == "gpt-4.1" || lower.starts_with("gpt-4.1-") {
            9
        } else if lower == "gpt-4o" || lower.starts_with("gpt-4o-") {
            10
        } else {
            11
        };
        (
            tier,
            is_dated_model_snapshot(&m.id),
            m.id.len(),
            m.id.clone(),
        )
    };

    candidates.into_iter().min_by_key(|m| rank(m)).cloned()
}

impl InferenceProvider for OpenAISiwcProvider {
    fn provider_id(&self) -> &'static str {
        "openai_siwc"
    }

    fn list_models(&self) -> Vec<ModelDescriptor> {
        self.models.lock().unwrap().clone()
    }

    fn lowest_model(&self) -> Option<ModelDescriptor> {
        let models = self.models.lock().unwrap();
        select_lowest_openai_model(&models)
    }

    fn lowest_model_cap_enabled(&self) -> bool {
        self.lowest_model_cap.load(Ordering::SeqCst)
    }

    fn set_lowest_model_cap_enabled(&self, enabled: bool) {
        self.lowest_model_cap.store(enabled, Ordering::SeqCst);
    }

    fn validate_policy(
        &self,
        policy: &AgentInferencePolicy,
    ) -> Result<ModelDescriptor, InferenceError> {
        if !self.is_authorized() {
            return Err(InferenceError::ProviderNotAuthorized(
                "Sign in with ChatGPT is not authorized. Connect in Settings.".to_string(),
            ));
        }
        let models = self.models.lock().unwrap();
        if let Some(m) = models.iter().find(|m| m.id == policy.model_id) {
            return Ok(m.clone());
        }
        // Allow user-selected OpenAI model slugs even before refresh_models runs,
        // while rejecting simulated fixture IDs.
        let model_id = policy.model_id.trim();
        if !model_id.is_empty() && !model_id.starts_with("sim/") {
            return Ok(ModelDescriptor {
                id: model_id.to_string(),
                provider_id: "openai_siwc".to_string(),
                display_name: format!("OpenAI {model_id}"),
                supported_reasoning_efforts: vec![
                    "low".to_string(),
                    "medium".to_string(),
                    "high".to_string(),
                ],
                max_output_tokens: 16384,
                default_latency_ms: 500,
                is_simulated: false,
            });
        }
        Err(InferenceError::UnsupportedModel(policy.model_id.clone()))
    }

    fn status(&self) -> ProviderStatus {
        *self.status.lock().unwrap()
    }

    fn set_status(&self, status: ProviderStatus) {
        *self.status.lock().unwrap() = status;
    }

    fn execute_streaming<'a>(
        &'a self,
        request: InferenceRequest,
        cancel_flag: Arc<AtomicBool>,
        chunk_tx: mpsc::Sender<StreamChunk>,
    ) -> BoxFuture<'a, Result<InferenceCompletion, InferenceError>> {
        Box::pin(async move {
            let started = Instant::now();
            let token = self.ensure_valid_access_token().await?;
            // TEMPORARY TESTING CAP: clamp outgoing OpenAI model when cap is enabled
            let mut effective_request = request;
            effective_request.policy.model_id =
                self.effective_model_id(&effective_request.policy.model_id);
            let payload =
                OpenAISiwcPreparedProvider::build_responses_api_payload(&effective_request);

            let resp = self
                .http
                .post(OPENAI_RESPONSES_URL)
                .bearer_auth(&token)
                .header("Accept", "text/event-stream")
                .json(&payload)
                .send()
                .await
                .map_err(|_| InferenceError::ProviderDisconnected)?;

            if resp.status().as_u16() == 429 {
                return Err(InferenceError::RateLimited {
                    retry_after_ms: 5000,
                });
            }
            if !resp.status().is_success() {
                let status = resp.status();
                let body = resp.text().await.unwrap_or_default();
                if body.contains("chatpass_v2_scope_not_authorized") || status.as_u16() == 401 {
                    self.revoke();
                    return Err(InferenceError::ProviderNotAuthorized(
                        "OpenAI authorization expired or revoked; please sign in again."
                            .to_string(),
                    ));
                }
                let detail = summarize_http_error_body(&body)
                    .map(|d| format!(": {d}"))
                    .unwrap_or_default();
                return Err(InferenceError::SimulatedFailure(format!(
                    "OpenAI Responses API HTTP {status}{detail}"
                )));
            }

            let mut stream = resp.bytes_stream();
            let mut buffer = String::new();
            let mut current_event = String::new();
            let mut full_output = String::new();
            let mut seq: usize = 0;
            let mut reported_input: Option<u64> = None;
            let mut reported_output: Option<u64> = None;
            let mut saw_completed = false;

            while let Some(item) = stream.next().await {
                if cancel_flag.load(Ordering::SeqCst) {
                    return Err(InferenceError::Cancelled {
                        partial_tokens: estimate_tokens(&full_output),
                        uncertain_external_effect: true,
                    });
                }
                let bytes = item.map_err(|_| InferenceError::ProviderDisconnected)?;
                buffer.push_str(&String::from_utf8_lossy(&bytes));

                while let Some(pos) = buffer.find('\n') {
                    let line = buffer[..pos].trim_end_matches('\r').to_string();
                    buffer.drain(..=pos);
                    if line.is_empty() {
                        current_event.clear();
                        continue;
                    }
                    if let Some(ev) = line.strip_prefix("event:") {
                        current_event = ev.trim().to_string();
                        continue;
                    }
                    let Some(raw_data) = line.strip_prefix("data:") else {
                        continue;
                    };
                    let data = raw_data.trim();
                    if data.is_empty() || data == "[DONE]" {
                        continue;
                    }
                    let event_name = if current_event.is_empty() {
                        serde_json::from_str::<serde_json::Value>(data)
                            .ok()
                            .and_then(|v| v.get("type").and_then(|t| t.as_str()).map(String::from))
                            .unwrap_or_default()
                    } else {
                        current_event.clone()
                    };
                    match OpenAISiwcPreparedProvider::parse_responses_sse_event(&event_name, data) {
                        ResponsesSseEvent::OutputTextDelta(delta) => {
                            full_output.push_str(&delta);
                            seq += 1;
                            let _ = chunk_tx
                                .send(StreamChunk {
                                    sequence: seq,
                                    estimated_tokens: estimate_tokens(&delta),
                                    text: delta,
                                })
                                .await;
                        }
                        ResponsesSseEvent::Completed {
                            input_tokens,
                            output_tokens,
                        } => {
                            saw_completed = true;
                            reported_input = input_tokens;
                            reported_output = output_tokens;
                        }
                        ResponsesSseEvent::ScopeRevoked(msg) => {
                            self.revoke();
                            return Err(InferenceError::ProviderNotAuthorized(msg));
                        }
                        ResponsesSseEvent::Error(msg) => {
                            if msg.contains("subscription_sharing_usage_limit_exceeded") {
                                return Err(InferenceError::RateLimited {
                                    retry_after_ms: 5000,
                                });
                            }
                            return Err(InferenceError::SimulatedFailure(msg));
                        }
                        ResponsesSseEvent::Ignored => {}
                    }
                }
            }

            if !saw_completed {
                return Err(InferenceError::SimulatedFailure(
                    "OpenAI response stream ended before response.completed".to_string(),
                ));
            }

            let estimated_tokens = estimate_tokens(&full_output);
            let usage_quality = if reported_input.is_some() || reported_output.is_some() {
                UsageQuality::Reported
            } else {
                UsageQuality::Estimated
            };

            Ok(InferenceCompletion {
                full_output,
                model_id: effective_request.policy.model_id,
                input_tokens: reported_input,
                output_tokens: reported_output,
                estimated_tokens,
                usage_quality,
                latency_ms: started.elapsed().as_millis() as u64,
            })
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::vault::InMemoryVault;

    #[test]
    fn pkce_s256_matches_rfc7636_test_vector() {
        // RFC 7636 Appendix B test vector
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk";
        let expected = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM";
        assert_eq!(pkce_s256_challenge(verifier), expected);
    }

    #[test]
    fn unauthenticated_provider_fails_closed_without_network() {
        let vault = Arc::new(InMemoryVault::new());
        let provider = OpenAISiwcProvider::new(vault);
        assert_eq!(provider.auth_state(), ProviderAuthState::NotConfigured);
        assert!(!provider.is_authorized());

        let policy = AgentInferencePolicy {
            provider_id: "openai_siwc".into(),
            model_id: "gpt-4.1-mini".into(),
            ..AgentInferencePolicy::default()
        };
        let err = provider.validate_policy(&policy).unwrap_err();
        assert_eq!(err.code(), "provider_not_authorized");
    }

    #[test]
    fn revocation_clears_vault_and_marks_revoked() {
        let vault = Arc::new(InMemoryVault::new());
        let host_id = "urn:uuid:550e8400-e29b-41d4-a716-446655440000";
        vault.set_secret(VAULT_HOST_ID_ACCOUNT, host_id).unwrap();
        vault
            .set_secret(VAULT_CLIENT_ID_ACCOUNT, "oaiapp_test123")
            .unwrap();
        vault
            .set_secret(
                VAULT_TOKEN_ACCOUNT,
                "{\"access_token\":\"synthetic\",\"refresh_token\":null,\"client_id\":\"oaiapp_test123\",\"expires_at_ms\":9999999999999,\"scope\":null}",
            )
            .unwrap();
        let provider = OpenAISiwcProvider::new(vault.clone());
        assert_eq!(provider.auth_state(), ProviderAuthState::Authorized);

        provider.revoke();
        assert_eq!(provider.auth_state(), ProviderAuthState::Revoked);
        assert_eq!(vault.get_secret(VAULT_TOKEN_ACCOUNT).unwrap(), None);
        assert_eq!(
            vault.get_secret(VAULT_HOST_ID_ACCOUNT).unwrap().as_deref(),
            Some(host_id)
        );
        assert_eq!(
            vault
                .get_secret(VAULT_CLIENT_ID_ACCOUNT)
                .unwrap()
                .as_deref(),
            Some("oaiapp_test123")
        );
    }

    #[test]
    fn urn_uuid_v4_generation_and_host_id_validation() {
        let id = generate_urn_uuid_v4();
        assert!(id.starts_with("urn:uuid:"));
        assert!(is_valid_ext_agent_host_id(&id));
        let uuid_part = id.strip_prefix("urn:uuid:").unwrap();
        assert_eq!(uuid_part.as_bytes()[14], b'4');
        assert!(matches!(
            uuid_part.as_bytes()[19],
            b'8' | b'9' | b'a' | b'b'
        ));

        assert!(is_valid_ext_agent_host_id(
            "urn:ietf:params:oauth:jwk-thumbprint:sha-256:abc123"
        ));
        assert!(is_valid_ext_agent_host_id("did:key:z6MkpTHR8VNsBxYAA"));
        assert!(!is_valid_ext_agent_host_id("abyaos-legacy1234567890"));
        assert!(!is_valid_ext_agent_host_id("urn:uuid:not-a-uuid"));
        assert!(!is_valid_ext_agent_host_id(""));
    }

    #[test]
    fn legacy_host_id_in_vault_is_migrated_to_urn_uuid() {
        let vault = Arc::new(InMemoryVault::new());
        vault
            .set_secret(VAULT_HOST_ID_ACCOUNT, "abyaos-legacy12345")
            .unwrap();
        let provider = OpenAISiwcProvider::new(vault.clone());

        let first = provider.get_or_create_host_id();
        assert!(is_valid_ext_agent_host_id(&first));
        assert!(first.starts_with("urn:uuid:"));
        assert_eq!(
            vault.get_secret(VAULT_HOST_ID_ACCOUNT).unwrap().as_deref(),
            Some(first.as_str())
        );

        let second = provider.get_or_create_host_id();
        assert_eq!(first, second);
    }

    #[test]
    fn authorize_url_for_initial_registration_includes_agent_name_hint_and_urn_host_id() {
        let url = build_authorize_url(&AuthorizeUrlParams {
            issued_client_id: None,
            redirect_uri: "http://127.0.0.1:54321/callback",
            state: "st-1",
            nonce: "nn-1",
            code_challenge: "ch-1",
            ext_agent_host_id: "urn:uuid:550e8400-e29b-41d4-a716-446655440000",
            id_token_hint: Some("should-be-omitted"),
        });

        assert!(url.starts_with(OPENAI_AUTH_URL));
        assert!(url.contains("client_id=dynamic_agent_client"));
        assert!(url.contains("agent_name_hint=AbyaOS"));
        assert!(url.contains("ext_agent_host_id=urn%3Auuid%3A550e8400-e29b-41d4-a716-446655440000"));
        assert!(url.contains("code_challenge_method=S256"));
        assert!(url.contains("resource=https%3A%2F%2Fapi.openai.com%2Fv1"));
        assert!(!url.contains("id_token_hint="));
    }

    #[test]
    fn authorize_url_for_reauthorization_uses_issued_client_id_and_omits_agent_name_hint() {
        let url = build_authorize_url(&AuthorizeUrlParams {
            issued_client_id: Some("oaiapp_test123"),
            redirect_uri: "http://127.0.0.1:54321/callback",
            state: "st-2",
            nonce: "nn-2",
            code_challenge: "ch-2",
            ext_agent_host_id: "urn:uuid:550e8400-e29b-41d4-a716-446655440000",
            id_token_hint: Some("eyJ.id.tok"),
        });

        assert!(url.contains("client_id=oaiapp_test123"));
        assert!(!url.contains("agent_name_hint="));
        assert!(url.contains("id_token_hint=eyJ.id.tok"));
    }

    #[test]
    fn resolve_callback_client_id_enforces_issued_id_and_rejects_dynamic_or_mismatch() {
        assert_eq!(
            resolve_callback_client_id(None, Some("oaiapp_new123")).unwrap(),
            "oaiapp_new123"
        );
        assert!(resolve_callback_client_id(None, None).is_err());
        assert!(resolve_callback_client_id(None, Some(OPENAI_DYNAMIC_CLIENT_ID)).is_err());

        assert_eq!(
            resolve_callback_client_id(Some("oaiapp_saved"), None).unwrap(),
            "oaiapp_saved"
        );
        assert_eq!(
            resolve_callback_client_id(Some("oaiapp_saved"), Some("oaiapp_saved")).unwrap(),
            "oaiapp_saved"
        );
        assert!(resolve_callback_client_id(Some("oaiapp_saved"), Some("oaiapp_other")).is_err());
    }

    #[test]
    fn validate_id_token_claims_checks_iss_aud_nonce_and_exp() {
        let make_jwt = |payload: serde_json::Value| -> String {
            let hdr = URL_SAFE_NO_PAD.encode(b"{\"alg\":\"RS256\"}");
            let body = URL_SAFE_NO_PAD.encode(payload.to_string().as_bytes());
            format!("{hdr}.{body}.sig")
        };

        let valid = make_jwt(serde_json::json!({
            "iss": OPENAI_ISSUER,
            "aud": "oaiapp_test123",
            "nonce": "nonce-ok",
            "exp": 2_000_000_000u64,
        }));
        assert!(
            validate_id_token_claims(&valid, "oaiapp_test123", "nonce-ok", 1_900_000_000).is_ok()
        );

        let wrong_iss = make_jwt(serde_json::json!({
            "iss": "https://evil.example",
            "aud": "oaiapp_test123",
            "nonce": "nonce-ok",
            "exp": 2_000_000_000u64,
        }));
        assert!(
            validate_id_token_claims(&wrong_iss, "oaiapp_test123", "nonce-ok", 1_900_000_000)
                .is_err()
        );

        let wrong_aud = make_jwt(serde_json::json!({
            "iss": OPENAI_ISSUER,
            "aud": "oaiapp_other",
            "nonce": "nonce-ok",
            "exp": 2_000_000_000u64,
        }));
        assert!(
            validate_id_token_claims(&wrong_aud, "oaiapp_test123", "nonce-ok", 1_900_000_000)
                .is_err()
        );

        let wrong_nonce = make_jwt(serde_json::json!({
            "iss": OPENAI_ISSUER,
            "aud": "oaiapp_test123",
            "nonce": "nonce-bad",
            "exp": 2_000_000_000u64,
        }));
        assert!(validate_id_token_claims(
            &wrong_nonce,
            "oaiapp_test123",
            "nonce-ok",
            1_900_000_000
        )
        .is_err());

        let expired = make_jwt(serde_json::json!({
            "iss": OPENAI_ISSUER,
            "aud": "oaiapp_test123",
            "nonce": "nonce-ok",
            "exp": 1_000_000_000u64,
        }));
        assert!(
            validate_id_token_claims(&expired, "oaiapp_test123", "nonce-ok", 1_900_000_000)
                .is_err()
        );
    }

    #[test]
    fn select_lowest_openai_model_prefers_nano_then_mini_and_excludes_specialized() {
        let mk = |id: &str| ModelDescriptor {
            id: id.to_string(),
            provider_id: "openai_siwc".to_string(),
            display_name: format!("OpenAI {id}"),
            supported_reasoning_efforts: vec!["low".to_string()],
            max_output_tokens: 16384,
            default_latency_ms: 500,
            is_simulated: false,
        };

        let mixed = vec![
            mk("gpt-5"),
            mk("gpt-4.1"),
            mk("gpt-4.1-mini"),
            mk("gpt-4.1-nano-2025-04-14"),
            mk("gpt-4.1-nano"),
            mk("gpt-4o-mini-audio-preview"),
            mk("gpt-4o-mini-realtime-preview"),
            mk("gpt-3.5-turbo-instruct"),
        ];
        assert_eq!(
            select_lowest_openai_model(&mixed).unwrap().id,
            "gpt-4.1-nano"
        );

        let mini_only = vec![
            mk("gpt-4.1"),
            mk("gpt-4o-mini-audio-preview"),
            mk("gpt-4o-mini-search-preview"),
            mk("gpt-4.1-mini"),
            mk("o4-mini"),
        ];
        assert_eq!(
            select_lowest_openai_model(&mini_only).unwrap().id,
            "gpt-4.1-mini"
        );

        let vault = Arc::new(InMemoryVault::new());
        let provider = OpenAISiwcProvider::new(vault);
        assert!(provider.lowest_model_cap_enabled());
        assert_eq!(provider.effective_model_id("gpt-4.1"), "gpt-4.1-mini");
        provider.set_lowest_model_cap_enabled(false);
        assert!(!provider.lowest_model_cap_enabled());
        assert_eq!(provider.effective_model_id("gpt-4.1"), "gpt-4.1");
    }

    #[test]
    fn parse_models_catalog_supports_siwc_models_array_and_legacy_data_fallback() {
        let siwc_json = r#"{
            "models": [
                {"slug": "gpt-6.2-sol", "display_name": "GPT-6.2 Sol", "visibility": "list"},
                {"slug": "internal-hidden", "display_name": "Hidden", "visibility": "hide"},
                {"slug": "gpt-5.4-mini", "display_name": "GPT-5.4 Mini", "visibility": "list"}
            ]
        }"#;
        let models = parse_models_catalog(siwc_json).unwrap();
        assert_eq!(models.len(), 2);
        assert_eq!(models[0].id, "gpt-6.2-sol");
        assert_eq!(models[0].display_name, "GPT-6.2 Sol");
        assert_eq!(models[1].id, "gpt-5.4-mini");

        let legacy_json =
            r#"{"data":[{"id":"gpt-4.1"},{"id":"text-embedding-3-small"},{"id":"gpt-4.1-mini"}]}"#;
        let legacy = parse_models_catalog(legacy_json).unwrap();
        assert_eq!(legacy.len(), 2);
        assert_eq!(legacy[0].id, "gpt-4.1");
        assert_eq!(legacy[1].id, "gpt-4.1-mini");
    }

    #[test]
    fn validate_policy_accepts_openai_slugs_and_rejects_simulated_fixtures() {
        let vault = Arc::new(InMemoryVault::new());
        vault
            .set_secret(
                VAULT_TOKEN_ACCOUNT,
                "{\"access_token\":\"synthetic\",\"refresh_token\":null,\"client_id\":\"oaiapp_test\",\"expires_at_ms\":9999999999999,\"scope\":null}",
            )
            .unwrap();
        let provider = OpenAISiwcProvider::new(vault);

        let ok_policy = AgentInferencePolicy {
            provider_id: "openai_siwc".into(),
            model_id: "gpt-6.2-sol".into(),
            ..AgentInferencePolicy::default()
        };
        assert_eq!(
            provider.validate_policy(&ok_policy).unwrap().id,
            "gpt-6.2-sol"
        );

        let bad_policy = AgentInferencePolicy {
            provider_id: "openai_siwc".into(),
            model_id: "sim/economical-v1".into(),
            ..AgentInferencePolicy::default()
        };
        assert!(provider.validate_policy(&bad_policy).is_err());
    }

    #[test]
    fn summarize_http_error_body_extracts_error_code_and_detail() {
        let api_err =
            r#"{"error":{"code":"model_not_found","message":"The model does not exist"}}"#;
        assert_eq!(
            summarize_http_error_body(api_err).as_deref(),
            Some("model_not_found: The model does not exist")
        );
        let detail_err = r#"{"detail":"Direct routing denied"}"#;
        assert_eq!(
            summarize_http_error_body(detail_err).as_deref(),
            Some("Direct routing denied")
        );
    }

    struct FailingVault;
    impl CredentialVault for FailingVault {
        fn backend_name(&self) -> &'static str {
            "failing_test_vault"
        }
        fn set_secret(&self, _account: &str, _secret: &str) -> Result<(), String> {
            Err("keychain locked".to_string())
        }
        fn get_secret(&self, _account: &str) -> Result<Option<String>, String> {
            Err("keychain locked".to_string())
        }
        fn delete_secret(&self, _account: &str) -> Result<(), String> {
            Err("keychain locked".to_string())
        }
    }

    #[test]
    fn oauth_callback_access_denied_sets_auth_failed_never_authorized() {
        let provider = OpenAISiwcProvider::new(Arc::new(InMemoryVault::new()));
        let res = provider.validate_oauth_callback_params(
            None,
            Some("expected-state".to_string()),
            "expected-state",
            Some("access_denied".to_string()),
        );
        assert!(res.is_err());
        assert_eq!(provider.auth_state(), ProviderAuthState::AuthFailed);
        assert!(!provider.is_authorized());
        assert!(!provider.is_inference_eligible());
        assert!(provider
            .last_auth_error()
            .unwrap_or_default()
            .contains("access_denied"));
    }

    #[test]
    fn oauth_callback_state_mismatch_sets_auth_failed_never_authorized() {
        let provider = OpenAISiwcProvider::new(Arc::new(InMemoryVault::new()));
        let res = provider.validate_oauth_callback_params(
            Some("valid-code".to_string()),
            Some("wrong-state".to_string()),
            "expected-state",
            None,
        );
        assert!(res.is_err());
        assert_eq!(provider.auth_state(), ProviderAuthState::AuthFailed);
        assert!(!provider.is_authorized());
        assert!(!provider.is_inference_eligible());
    }

    #[test]
    fn oauth_cancel_clears_authorizing_state_cleanly() {
        let provider = OpenAISiwcProvider::new(Arc::new(InMemoryVault::new()));
        *provider.auth_state.lock().unwrap() = ProviderAuthState::Authorizing;
        *provider.active_oauth_cancel.lock().unwrap() = Some(Arc::new(tokio::sync::Notify::new()));

        let was_active = provider.cancel_oauth_flow();
        assert!(was_active);
        assert_eq!(provider.auth_state(), ProviderAuthState::NotConfigured);
        assert!(!provider.is_authorized());
        assert!(!provider.is_inference_eligible());
    }

    #[test]
    fn authorized_without_verification_is_not_inference_eligible() {
        let vault = Arc::new(InMemoryVault::new());
        vault
            .set_secret(
                VAULT_TOKEN_ACCOUNT,
                "{\"access_token\":\"synthetic\",\"refresh_token\":null,\"client_id\":\"dynamic_agent_client\",\"expires_at_ms\":9999999999999,\"scope\":null}",
            )
            .unwrap();
        let provider = OpenAISiwcProvider::new(vault);
        assert_eq!(provider.auth_state(), ProviderAuthState::Authorized);
        assert_eq!(
            provider.verification_state(),
            ProviderVerificationState::Unverified
        );
        assert!(!provider.is_inference_eligible());
    }

    #[test]
    fn vault_unavailable_surfaces_explicit_vault_unavailable_state() {
        let provider = OpenAISiwcProvider::new(Arc::new(FailingVault));
        assert_eq!(provider.auth_state(), ProviderAuthState::VaultUnavailable);
        assert!(!provider.is_authorized());
        assert!(!provider.is_inference_eligible());
        assert!(provider
            .last_auth_error()
            .unwrap_or_default()
            .contains("keychain locked"));
    }

    #[tokio::test]
    async fn expired_token_without_refresh_transitions_to_expired() {
        let vault = Arc::new(InMemoryVault::new());
        vault
            .set_secret(
                VAULT_TOKEN_ACCOUNT,
                "{\"access_token\":\"expired\",\"refresh_token\":null,\"client_id\":\"app_issued_client_test\",\"expires_at_ms\":1,\"scope\":null}",
            )
            .unwrap();
        let provider = OpenAISiwcProvider::new(vault);
        let err = provider.ensure_valid_access_token().await.unwrap_err();
        assert_eq!(err.code(), "provider_not_authorized");
        assert_eq!(provider.auth_state(), ProviderAuthState::Expired);
        assert!(!provider.is_inference_eligible());
    }
}
