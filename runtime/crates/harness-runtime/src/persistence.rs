//! Permanent SQLite WAL + FTS5 persistence (`sqlite_store`) with human-readable Markdown mirrors
//! (`knowledge/*.md`, `agents/<id>/SOUL.md`) and zero-loss legacy `store.json` migration.

use std::collections::BTreeMap;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};

pub const CURRENT_SCHEMA_VERSION: u32 = 3;

static TMP_SEQ: AtomicU64 = AtomicU64::new(1);

pub fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

/// Deterministic 64-bit FNV-1a hex digest (`std`-only) for file/metadata integrity checks.
pub fn content_hash(input: &str) -> String {
    let mut hash: u64 = 0xcbf29ce484222325;
    for byte in input.as_bytes() {
        hash ^= *byte as u64;
        hash = hash.wrapping_mul(0x100000001b3);
    }
    format!("{hash:016x}")
}

/// Scrubs bearer tokens and secret-like patterns across spaces, newlines, JSON, and key-value delimiters.
pub fn redact_sensitive(input: &str, runtime_token: &str) -> String {
    let mut out = input.to_string();
    if !runtime_token.is_empty() {
        out = out.replace(runtime_token, "[REDACTED_TOKEN]");
    }
    if out.contains(concat!("BEGIN ", "PRIVATE KEY"))
        || out.contains(concat!("BEGIN RSA ", "PRIVATE KEY"))
        || out.contains(concat!("BEGIN EC ", "PRIVATE KEY"))
        || out.contains(concat!("BEGIN OPENSSH ", "PRIVATE KEY"))
    {
        return "[REDACTED_PRIVATE_KEY]".to_string();
    }

    // Scan tokens split by whitespace, JSON, and punctuation delimiters while preserving structure.
    let mut result = String::with_capacity(out.len());
    let mut token = String::new();
    let flush_token = |tok: &mut String, dst: &mut String| {
        if tok.is_empty() {
            return;
        }
        if tok.starts_with("sk-") && tok.len() >= 16 {
            dst.push_str("[REDACTED_API_KEY]");
        } else if tok.starts_with("ghp_") && tok.len() >= 16 {
            dst.push_str("[REDACTED_GH_TOKEN]");
        } else {
            dst.push_str(tok);
        }
        tok.clear();
    };

    for ch in out.chars() {
        if ch.is_ascii_alphanumeric() || ch == '-' || ch == '_' || ch == '.' {
            token.push(ch);
        } else {
            flush_token(&mut token, &mut result);
            result.push(ch);
        }
    }
    flush_token(&mut token, &mut result);
    result
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PersistenceHealth {
    Healthy,
    InMemory,
    RecoveredFromBackup,
    CorruptedQuarantined,
    Unavailable,
}

impl PersistenceHealth {
    pub fn as_wire_str(self) -> &'static str {
        match self {
            PersistenceHealth::Healthy => "healthy",
            PersistenceHealth::InMemory => "in_memory",
            PersistenceHealth::RecoveredFromBackup => "recovered_from_backup",
            PersistenceHealth::CorruptedQuarantined => "corrupted_quarantined",
            PersistenceHealth::Unavailable => "unavailable",
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct AgentInferencePolicy {
    #[serde(default = "default_provider_id")]
    pub provider_id: String,
    #[serde(default = "default_model_id")]
    pub model_id: String,
    #[serde(default)]
    pub reasoning_effort: Option<String>,
    #[serde(default = "default_max_output_tokens")]
    pub max_output_tokens: u64,
    #[serde(default = "default_timeout_ms")]
    pub timeout_ms: u64,
    #[serde(default = "default_latency_ms")]
    pub latency_ms: u64,
    #[serde(default = "default_max_calls_per_root")]
    pub max_calls_per_root: u32,
    #[serde(default = "default_max_delegation_depth")]
    pub max_delegation_depth: u32,
    #[serde(default)]
    pub quota_tokens: Option<u64>,
    #[serde(default = "default_simulated_mode")]
    pub simulated_mode: String,
}

impl Default for AgentInferencePolicy {
    fn default() -> Self {
        Self {
            provider_id: default_provider_id(),
            model_id: default_model_id(),
            reasoning_effort: Some("low".to_string()),
            max_output_tokens: default_max_output_tokens(),
            timeout_ms: default_timeout_ms(),
            latency_ms: default_latency_ms(),
            max_calls_per_root: default_max_calls_per_root(),
            max_delegation_depth: default_max_delegation_depth(),
            quota_tokens: None,
            simulated_mode: default_simulated_mode(),
        }
    }
}

fn default_provider_id() -> String {
    "simulated".to_string()
}

fn default_model_id() -> String {
    "sim/economical-v1".to_string()
}

fn default_max_output_tokens() -> u64 {
    1024
}

fn default_timeout_ms() -> u64 {
    15_000
}

fn default_latency_ms() -> u64 {
    25
}

fn default_max_calls_per_root() -> u32 {
    6
}

fn default_max_delegation_depth() -> u32 {
    3
}

fn default_simulated_mode() -> String {
    "normal".to_string()
}

fn default_model_policy() -> String {
    "sim/economical-v1".to_string()
}

fn default_true() -> bool {
    true
}

fn default_usage_quality() -> String {
    "simulated".to_string()
}

fn default_schema_version() -> u32 {
    CURRENT_SCHEMA_VERSION
}

// TEMPORARY TESTING CAP: default live OpenAI to lowest available model
fn default_provider_lowest_model_caps() -> BTreeMap<String, bool> {
    let mut caps = BTreeMap::new();
    caps.insert("openai_siwc".to_string(), true);
    caps
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct WireCapabilityGrant {
    pub capability: String,
    #[serde(default = "default_wildcard_resource")]
    pub resource: String,
    #[serde(default)]
    pub revoked: bool,
}

fn default_wildcard_resource() -> String {
    "*".to_string()
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct AgentRevisionSnapshot {
    pub revision: u64,
    pub timestamp_ms: u64,
    pub summary: String,
    pub name: String,
    pub role: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub instructions: String,
    #[serde(default = "default_model_policy")]
    pub model_policy: String,
    #[serde(default)]
    pub inference_policy: AgentInferencePolicy,
    pub availability: String,
    #[serde(default)]
    pub capabilities: Vec<String>,
    #[serde(default)]
    pub permissions: Vec<WireCapabilityGrant>,
    #[serde(default)]
    pub knowledge_ids: Vec<String>,
    #[serde(default)]
    pub is_orchestrator: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct WireAgentSummary {
    pub id: String,
    pub name: String,
    pub role: String,
    #[serde(default)]
    pub description: String,
    pub workspace_id: String,
    pub availability: String,
    pub revision: u64,
    #[serde(default)]
    pub instructions: String,
    #[serde(default = "default_model_policy")]
    pub model_policy: String,
    #[serde(default)]
    pub inference_policy: AgentInferencePolicy,
    #[serde(default)]
    pub capabilities: Vec<String>,
    #[serde(default)]
    pub permissions: Vec<WireCapabilityGrant>,
    #[serde(default)]
    pub knowledge_ids: Vec<String>,
    #[serde(default)]
    pub is_orchestrator: bool,
    #[serde(default)]
    pub created_at_ms: u64,
    #[serde(default)]
    pub updated_at_ms: u64,
}

impl WireAgentSummary {
    pub fn snapshot(&self, summary: impl Into<String>) -> AgentRevisionSnapshot {
        AgentRevisionSnapshot {
            revision: self.revision,
            timestamp_ms: now_ms(),
            summary: summary.into(),
            name: self.name.clone(),
            role: self.role.clone(),
            description: self.description.clone(),
            instructions: self.instructions.clone(),
            model_policy: self.model_policy.clone(),
            inference_policy: self.inference_policy.clone(),
            availability: self.availability.clone(),
            capabilities: self.capabilities.clone(),
            permissions: self.permissions.clone(),
            knowledge_ids: self.knowledge_ids.clone(),
            is_orchestrator: self.is_orchestrator,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct WireGraphEdge {
    pub from_agent_id: String,
    pub to_agent_id: String,
    pub allow_delegation: bool,
    #[serde(default = "default_true")]
    pub allow_context_sharing: bool,
    #[serde(default)]
    pub require_approval: bool,
    pub max_depth: u32,
    pub enabled: bool,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
pub struct NodePosition {
    pub x: f64,
    pub y: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct KnowledgeDocument {
    #[serde(default)]
    pub use_as_memory: bool,
    pub id: String,
    pub title: String,
    pub scope: String, // "global" | "workspace" | "agent"
    pub owner_id: String,
    pub source_authority: String, // "owner" | "agent_observation"
    pub content: String,
    pub revision: u64,
    #[serde(default)]
    pub created_at_ms: u64,
    #[serde(default)]
    pub updated_at_ms: u64,
    #[serde(default)]
    pub deleted: bool,
    #[serde(default)]
    pub content_hash: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ConversationRecord {
    pub id: String,
    pub title: String,
    pub agent_id: String,
    pub workspace_id: String,
    pub status: String, // "active" | "archived" | "deleted"
    pub created_at_ms: u64,
    pub updated_at_ms: u64,
    #[serde(default)]
    pub message_count: usize,
    #[serde(default)]
    pub last_message_preview: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ConversationMessage {
    pub id: String,
    pub conversation_id: String,
    pub role: String, // "user" | "assistant"
    pub agent_id: String,
    pub content: String,
    #[serde(default)]
    pub execution_id: Option<String>,
    #[serde(default)]
    pub model_id: Option<String>,
    #[serde(default)]
    pub provider_id: Option<String>,
    #[serde(default = "default_complete_status")]
    pub status: String, // "complete" | "streaming" | "waiting" | "failed" | "cancelled"
    #[serde(default)]
    pub usage_quality: Option<String>,
    #[serde(default)]
    pub estimated_tokens: u64,
    #[serde(default = "default_true")]
    pub is_simulated: bool,
    #[serde(default)]
    pub created_at_ms: u64,
}

fn default_complete_status() -> String {
    "complete".to_string()
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ExecutionRecord {
    pub execution_id: String,
    pub root_execution_id: String,
    pub parent_execution_id: Option<String>,
    #[serde(default)]
    pub conversation_id: Option<String>,
    #[serde(default = "default_provider_id")]
    pub provider_id: String,
    #[serde(default)]
    pub depth: u32,
    #[serde(default)]
    pub delegation_path: Vec<String>,
    #[serde(default)]
    pub delegated_to: Option<String>,
    pub agent_id: String,
    #[serde(default)]
    pub agent_revision: u64,
    #[serde(default)]
    pub workspace_id: String,
    pub prompt: String,
    pub status: String,
    pub output: String,
    #[serde(default = "default_model_id")]
    pub model_id: String,
    #[serde(default)]
    pub input_tokens: Option<u64>,
    #[serde(default)]
    pub output_tokens: Option<u64>,
    pub estimated_tokens: u64,
    #[serde(default = "default_usage_quality")]
    pub usage_quality: String,
    pub is_simulated: bool,
    pub requires_approval_id: Option<String>,
    #[serde(default)]
    pub retrieved_knowledge_ids: Vec<String>,
    #[serde(default)]
    pub routing_status: Option<String>,
    #[serde(default)]
    pub delegation_candidates: Vec<String>,
    #[serde(default)]
    pub error_code: Option<String>,
    #[serde(default)]
    pub error_message: Option<String>,
    #[serde(default)]
    pub uncertain_external_effect: bool,
    #[serde(default)]
    pub reconciled_after_restart: bool,
    #[serde(default)]
    pub created_at_ms: u64,
    #[serde(default)]
    pub started_at_ms: Option<u64>,
    #[serde(default)]
    pub completed_at_ms: Option<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ApprovalRequest {
    pub id: String,
    pub execution_id: String,
    pub agent_id: String,
    #[serde(default)]
    pub agent_revision: u64,
    pub operation: String,
    #[serde(default)]
    pub operation_hash: String,
    pub reason: String,
    pub scope: String,
    pub status: String, // "pending" | "approved" | "denied" | "expired" | "cancelled"
    #[serde(default)]
    pub created_at_ms: u64,
    #[serde(default)]
    pub expires_at_ms: u64,
    #[serde(default)]
    pub decided_at_ms: Option<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct AuditEvent {
    pub id: String,
    pub timestamp_ms: u64,
    pub category: String,
    pub action: String,
    #[serde(default = "default_actor")]
    pub actor: String,
    #[serde(default)]
    pub target: String,
    pub outcome: String,
    pub detail: String,
}

fn default_actor() -> String {
    "owner".to_string()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EventRecord {
    pub cursor: u64,
    pub event_type: String,
    pub data: serde_json::Value,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct WorkspaceRecord {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub created_at_ms: u64,
    #[serde(default)]
    pub updated_at_ms: u64,
}

fn default_workspace_id_str() -> String {
    "ws-default".to_string()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PersistedStore {
    #[serde(default = "default_schema_version")]
    pub schema_version: u32,
    #[serde(default)]
    pub emergency_stopped: bool,
    #[serde(default)]
    pub workspaces: BTreeMap<String, WorkspaceRecord>,
    #[serde(default = "default_workspace_id_str")]
    pub default_workspace_id: String,
    #[serde(default)]
    pub agents: BTreeMap<String, WireAgentSummary>,
    #[serde(default)]
    pub agent_revisions: BTreeMap<String, Vec<AgentRevisionSnapshot>>,
    #[serde(default)]
    pub edges: Vec<WireGraphEdge>,
    #[serde(default)]
    pub graph_layout: BTreeMap<String, NodePosition>,
    #[serde(default)]
    pub knowledge: BTreeMap<String, KnowledgeDocument>,
    #[serde(default)]
    pub conversations: BTreeMap<String, ConversationRecord>,
    #[serde(default)]
    pub messages: BTreeMap<String, Vec<ConversationMessage>>,
    #[serde(default)]
    pub executions: BTreeMap<String, ExecutionRecord>,
    #[serde(default)]
    pub approvals: BTreeMap<String, ApprovalRequest>,
    #[serde(default)]
    pub audit: Vec<AuditEvent>,
    #[serde(default)]
    pub events: Vec<EventRecord>,
    #[serde(default)]
    pub next_cursor: u64,
    #[serde(default)]
    pub exec_seq: u64,
    #[serde(default)]
    pub conv_seq: u64,
    #[serde(default)]
    pub msg_seq: u64,
    #[serde(default)]
    pub approval_seq: u64,
    #[serde(default)]
    pub audit_seq: u64,
    #[serde(default)]
    pub workspace_quotas: BTreeMap<String, u64>,
    // TEMPORARY TESTING CAP: persisted per-provider lowest-model cap flags
    #[serde(default = "default_provider_lowest_model_caps")]
    pub provider_lowest_model_caps: BTreeMap<String, bool>,
}

impl Default for PersistedStore {
    fn default() -> Self {
        Self {
            schema_version: CURRENT_SCHEMA_VERSION,
            emergency_stopped: false,
            workspaces: BTreeMap::new(),
            default_workspace_id: default_workspace_id_str(),
            agents: BTreeMap::new(),
            agent_revisions: BTreeMap::new(),
            edges: Vec::new(),
            graph_layout: BTreeMap::new(),
            knowledge: BTreeMap::new(),
            conversations: BTreeMap::new(),
            messages: BTreeMap::new(),
            executions: BTreeMap::new(),
            approvals: BTreeMap::new(),
            audit: Vec::new(),
            events: Vec::new(),
            next_cursor: 0,
            exec_seq: 0,
            conv_seq: 0,
            msg_seq: 0,
            approval_seq: 0,
            audit_seq: 0,
            workspace_quotas: BTreeMap::new(),
            provider_lowest_model_caps: default_provider_lowest_model_caps(),
        }
    }
}

/// Connection descriptor written to `<state_dir>/daemon.json` with `0600` permissions
/// so native clients can reconnect to an independently running background daemon (RT-01).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DaemonDescriptor {
    pub pid: u32,
    pub port: u16,
    pub token: String,
    pub started_at_ms: u64,
    pub runtime_version: String,
}

pub fn write_daemon_descriptor(state_dir: &Path, desc: &DaemonDescriptor) -> std::io::Result<()> {
    fs::create_dir_all(state_dir)?;
    let path = state_dir.join("daemon.json");
    let json = serde_json::to_string_pretty(desc)
        .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidData, e))?;
    write_atomic_with_mode(&path, &json, Some(0o600))
}

pub fn remove_daemon_descriptor_if_owned(state_dir: &Path, pid: u32) {
    let path = state_dir.join("daemon.json");
    if let Ok(raw) = fs::read_to_string(&path) {
        if let Ok(desc) = serde_json::from_str::<DaemonDescriptor>(&raw) {
            if desc.pid == pid {
                let _ = fs::remove_file(&path);
            }
        }
    }
}

pub fn load_store(state_dir: &Path) -> PersistedStore {
    load_store_checked(state_dir).0
}

/// Loads persisted state from SQLite WAL + FTS5 (`runtime.sqlite`), automatically migrating
/// legacy `store.json` on first boot, quarantining corruption, and recovering from `.bak`.
pub fn load_store_checked(state_dir: &Path) -> (PersistedStore, PersistenceHealth, Vec<String>) {
    let (mut store, health, mut warnings) = crate::sqlite_store::load_sqlite_checked(state_dir);

    // Hydrate markdown content from knowledge/<id>.md if present and check hash consistency.
    let k_dir = state_dir.join("knowledge");
    for (id, doc) in store.knowledge.iter_mut() {
        if doc.deleted || doc.use_as_memory {
            continue;
        }
        let md_path = k_dir.join(format!("{}.md", sanitize_filename(id)));
        match fs::read_to_string(&md_path) {
            Ok(md) => {
                let disk_hash = content_hash(&md);
                if !doc.content_hash.is_empty() && doc.content_hash != disk_hash {
                    warnings.push(format!(
                        "knowledge file {} differed from recorded hash; hydrated disk content",
                        id
                    ));
                }
                doc.content = md;
                doc.content_hash = disk_hash;
            }
            Err(_) => {
                warnings.push(format!(
                    "missing knowledge mirror file for {}; restored state is incomplete",
                    id
                ));
            }
        }
    }

    // Hydrate per-agent SOUL.md if present.
    let agents_dir = state_dir.join("agents");
    for (id, agent) in store.agents.iter_mut() {
        let soul_path = agents_dir.join(sanitize_filename(id)).join("SOUL.md");
        if let Ok(soul) = fs::read_to_string(&soul_path) {
            if !soul.is_empty() && agent.instructions.is_empty() {
                agent.instructions = soul;
            }
        }
    }

    (store, health, warnings)
}

/// Legacy JSON loader retained strictly for zero-loss migration of pre-SLICE-04 `store.json`.
pub fn load_legacy_json_checked(
    state_dir: &Path,
) -> (PersistedStore, PersistenceHealth, Vec<String>) {
    let mut warnings = Vec::new();
    let store_path = state_dir.join("store.json");
    let bak_path = state_dir.join("store.json.bak");

    let (mut store, health) = if store_path.exists() {
        match fs::read_to_string(&store_path)
            .ok()
            .and_then(|raw| serde_json::from_str::<PersistedStore>(&raw).ok())
        {
            Some(parsed) => (parsed, PersistenceHealth::Healthy),
            None => {
                let corrupt_name = format!("store.json.corrupt.{}", now_ms());
                let corrupt_path = state_dir.join(corrupt_name);
                let _ = fs::rename(&store_path, &corrupt_path);
                warnings.push(format!(
                    "corrupted store.json quarantined to {}",
                    corrupt_path.display()
                ));

                if let Some(recovered) = fs::read_to_string(&bak_path)
                    .ok()
                    .and_then(|raw| serde_json::from_str::<PersistedStore>(&raw).ok())
                {
                    warnings.push("recovered state from store.json.bak".to_string());
                    (recovered, PersistenceHealth::RecoveredFromBackup)
                } else {
                    warnings.push("no valid backup available; initialized clean store".to_string());
                    (
                        PersistedStore::default(),
                        PersistenceHealth::CorruptedQuarantined,
                    )
                }
            }
        }
    } else if bak_path.exists() {
        match fs::read_to_string(&bak_path)
            .ok()
            .and_then(|raw| serde_json::from_str::<PersistedStore>(&raw).ok())
        {
            Some(recovered) => {
                warnings.push("store.json missing; recovered from store.json.bak".to_string());
                (recovered, PersistenceHealth::RecoveredFromBackup)
            }
            None => (
                PersistedStore::default(),
                PersistenceHealth::CorruptedQuarantined,
            ),
        }
    } else {
        (PersistedStore::default(), PersistenceHealth::Healthy)
    };

    store.schema_version = CURRENT_SCHEMA_VERSION;
    (store, health, warnings)
}

pub fn save_store(state_dir: &Path, store: &PersistedStore) -> std::io::Result<()> {
    fs::create_dir_all(state_dir)?;
    let k_dir = state_dir.join("knowledge");
    fs::create_dir_all(&k_dir)?;
    let agents_dir = state_dir.join("agents");
    fs::create_dir_all(&agents_dir)?;

    for (id, doc) in &store.knowledge {
        if doc.use_as_memory {
            continue;
        }
        let md_path = k_dir.join(format!("{}.md", sanitize_filename(id)));
        if doc.deleted {
            let _ = fs::remove_file(&md_path);
        } else {
            write_atomic_with_mode(&md_path, &doc.content, None)?;
        }
    }

    for (id, agent) in &store.agents {
        if agent.availability == "deleted" {
            continue;
        }
        let dir = agents_dir.join(sanitize_filename(id));
        fs::create_dir_all(&dir)?;
        write_atomic_with_mode(&dir.join("SOUL.md"), &agent.instructions, None)?;
    }

    crate::sqlite_store::save_sqlite(state_dir, store)?;
    Ok(())
}

fn write_atomic_with_mode(path: &Path, content: &str, mode: Option<u32>) -> std::io::Result<()> {
    let seq = TMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let tmp_name = format!(
        "{}.tmp.{}.{}",
        path.file_name().and_then(|s| s.to_str()).unwrap_or("state"),
        std::process::id(),
        seq
    );
    let tmp = path.with_file_name(tmp_name);

    let mut file = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .open(&tmp)?;

    #[cfg(unix)]
    if let Some(m) = mode {
        use std::os::unix::fs::PermissionsExt;
        file.set_permissions(fs::Permissions::from_mode(m))?;
    }
    #[cfg(not(unix))]
    let _ = mode;

    file.write_all(content.as_bytes())?;
    file.sync_all()?;
    drop(file);
    fs::rename(&tmp, path)?;
    Ok(())
}

fn sanitize_filename(raw: &str) -> String {
    raw.chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                c
            } else {
                '_'
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn store_and_markdown_knowledge_survive_restart() {
        let dir = std::env::temp_dir().join(format!("harness-m2-p-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);

        let mut store = PersistedStore::default();
        let body = "# Architecture\nLocal-first Rust + SwiftUI.";
        store.knowledge.insert(
            "doc-1".into(),
            KnowledgeDocument {
                id: "doc-1".into(),
                title: "Architecture".into(),
                scope: "global".into(),
                owner_id: "owner".into(),
                source_authority: "owner".into(),
                use_as_memory: false,
                content: body.into(),
                revision: 1,
                created_at_ms: 1,
                updated_at_ms: 1,
                deleted: false,
                content_hash: content_hash(body),
            },
        );
        save_store(&dir, &store).expect("save store");
        assert!(dir.join("knowledge/doc-1.md").exists());

        let (reloaded, health, warnings) = load_store_checked(&dir);
        assert_eq!(health, PersistenceHealth::Healthy);
        assert!(warnings.is_empty());
        assert_eq!(reloaded.knowledge.len(), 1);
        assert!(reloaded.knowledge["doc-1"]
            .content
            .contains("Local-first Rust"));

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn corrupted_store_is_quarantined_and_recovered_from_backup() {
        let dir = std::env::temp_dir().join(format!("harness-m2-corrupt-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);

        let mut store = PersistedStore {
            next_cursor: 7,
            ..PersistedStore::default()
        };
        save_store(&dir, &store).expect("save v1");
        store.next_cursor = 8;
        save_store(&dir, &store).expect("save v2 creates backup");

        // Corrupt primary runtime.sqlite
        fs::write(dir.join("runtime.sqlite"), "not a valid sqlite database")
            .expect("corrupt primary");

        let (recovered, health, warnings) = load_store_checked(&dir);
        assert_eq!(health, PersistenceHealth::RecoveredFromBackup);
        assert!(!warnings.is_empty());
        assert_eq!(recovered.next_cursor, 8);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn redact_sensitive_scrubs_runtime_token_and_api_keys() {
        let synthetic_key = format!("sk-{}", "a".repeat(24));
        let input = format!("{{\"auth\":\"my-secret-token\",\"key\":\"{synthetic_key}\"}}\nline2");
        let redacted = redact_sensitive(&input, "my-secret-token");
        assert!(!redacted.contains("my-secret-token"));
        assert!(!redacted.contains(&synthetic_key));
        assert!(redacted.contains("[REDACTED_TOKEN]"));
        assert!(redacted.contains("[REDACTED_API_KEY]"));
    }
}
