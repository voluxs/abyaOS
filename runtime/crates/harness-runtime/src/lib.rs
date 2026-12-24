//! In-memory runtime state, bounded Tokio supervisor, and `contracts/agents/v1` wire serialization.
//!
//! Enforces IF-05: zero idle inference calls on agent CRUD, graph mutations, and idle supervisor operation.

pub mod inference;
pub mod openai_siwc;
pub mod persistence;
pub mod server;
pub mod sqlite_store;
pub mod supervisor;
pub mod vault;

use std::collections::BTreeMap;
use std::fmt;

use harness_domain::{AgentAvailability, AgentId, DomainError, GraphEdge, Revision, WorkspaceId};

pub const CONTRACT_VERSION: &str = "agents/v1-draft";
pub const RUNTIME_VERSION: &str = env!("CARGO_PKG_VERSION");

/// Runtime-level errors for in-memory CRUD and graph operations.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RuntimeError {
    Domain(DomainError),
    InvalidField {
        field: &'static str,
        reason: &'static str,
    },
    AgentAlreadyExists {
        id: AgentId,
    },
    AgentNotFound {
        id: AgentId,
    },
    StaleRevision {
        id: AgentId,
        expected: Revision,
        actual: Revision,
    },
    DuplicateGraphEdge {
        from: AgentId,
        to: AgentId,
    },
}

impl RuntimeError {
    pub fn to_error_envelope(&self) -> ErrorEnvelope {
        let (code, retryable) = match self {
            RuntimeError::Domain(e) => (e.code(), e.retryable()),
            RuntimeError::InvalidField { .. } => ("INVALID_FIELD", false),
            RuntimeError::AgentAlreadyExists { .. } => ("AGENT_ALREADY_EXISTS", false),
            RuntimeError::AgentNotFound { .. } => ("AGENT_NOT_FOUND", false),
            RuntimeError::StaleRevision { .. } => ("STALE_REVISION", true),
            RuntimeError::DuplicateGraphEdge { .. } => ("DUPLICATE_GRAPH_EDGE", false),
        };
        ErrorEnvelope {
            code: code.to_string(),
            message: self.to_string(),
            retryable,
        }
    }
}

impl From<DomainError> for RuntimeError {
    fn from(err: DomainError) -> Self {
        RuntimeError::Domain(err)
    }
}

impl fmt::Display for RuntimeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            RuntimeError::Domain(e) => write!(f, "{e}"),
            RuntimeError::InvalidField { field, reason } => {
                write!(f, "invalid {field}: {reason}")
            }
            RuntimeError::AgentAlreadyExists { id } => {
                write!(f, "agent '{id}' already exists")
            }
            RuntimeError::AgentNotFound { id } => {
                write!(f, "agent '{id}' not found")
            }
            RuntimeError::StaleRevision {
                id,
                expected,
                actual,
            } => {
                write!(
                    f,
                    "stale revision for agent '{id}': expected {expected}, actual {actual}"
                )
            }
            RuntimeError::DuplicateGraphEdge { from, to } => {
                write!(f, "graph edge from '{from}' to '{to}' already exists")
            }
        }
    }
}

impl std::error::Error for RuntimeError {}

/// Proposed `ErrorEnvelope` wire type (`contracts/agents/v1`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ErrorEnvelope {
    pub code: String,
    pub message: String,
    pub retryable: bool,
}

impl ErrorEnvelope {
    pub fn to_json(&self) -> String {
        format!(
            "{{\"code\":\"{}\",\"message\":\"{}\",\"retryable\":{}}}",
            json_escape(&self.code),
            json_escape(&self.message),
            self.retryable
        )
    }
}

/// Proposed `RuntimeHealth.status` wire enum (`contracts/agents/v1`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HealthStatus {
    Ok,
    Degraded,
    Starting,
}

impl HealthStatus {
    pub fn as_wire_str(self) -> &'static str {
        match self {
            HealthStatus::Ok => "ok",
            HealthStatus::Degraded => "degraded",
            HealthStatus::Starting => "starting",
        }
    }
}

/// Proposed `RuntimeHealth` wire payload (`contracts/agents/v1`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RuntimeHealth {
    pub contract_version: &'static str,
    pub status: HealthStatus,
    pub runtime_version: &'static str,
    pub is_simulated: bool,
    pub idle_inference_calls: u64,
}

impl RuntimeHealth {
    /// Hand-serialized JSON matching `contracts/agents/v1/schema-draft.json` (`std`-only).
    pub fn to_json(&self) -> String {
        format!(
            "{{\"contract_version\":\"{}\",\"status\":\"{}\",\"runtime_version\":\"{}\",\"is_simulated\":{},\"idle_inference_calls\":{}}}",
            json_escape(self.contract_version),
            self.status.as_wire_str(),
            json_escape(self.runtime_version),
            self.is_simulated,
            self.idle_inference_calls
        )
    }
}

/// Stored persistent agent summary matching `AgentSummary` in `contracts/agents/v1`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AgentSummary {
    pub id: AgentId,
    pub name: String,
    pub role: String,
    pub workspace_id: WorkspaceId,
    pub availability: AgentAvailability,
    pub revision: Revision,
}

fn validate_text_field(value: &str, field: &'static str) -> Result<(), RuntimeError> {
    if value.trim().is_empty() {
        return Err(RuntimeError::InvalidField {
            field,
            reason: "must not be empty or whitespace-only",
        });
    }
    if value.chars().any(char::is_control) {
        return Err(RuntimeError::InvalidField {
            field,
            reason: "must not contain control characters",
        });
    }
    Ok(())
}

/// In-memory runtime state for persistent agents and directed delegation edges.
///
/// Invariant (IF-05): `idle_inference_calls` MUST remain `0` across all agent CRUD
/// and graph mutations.
#[derive(Debug, Default)]
pub struct RuntimeState {
    agents: BTreeMap<AgentId, AgentSummary>,
    edges: Vec<GraphEdge>,
    idle_inference_calls: u64,
}

impl RuntimeState {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn idle_inference_calls(&self) -> u64 {
        self.idle_inference_calls
    }

    pub fn health(&self) -> RuntimeHealth {
        RuntimeHealth {
            contract_version: CONTRACT_VERSION,
            status: HealthStatus::Ok,
            runtime_version: RUNTIME_VERSION,
            is_simulated: true,
            idle_inference_calls: self.idle_inference_calls,
        }
    }

    /// Creates a new persistent agent at revision 1 with `AgentAvailability::Created`.
    /// Never triggers inference (IF-05).
    pub fn create_agent(
        &mut self,
        id: AgentId,
        name: impl Into<String>,
        role: impl Into<String>,
        workspace_id: WorkspaceId,
    ) -> Result<AgentSummary, RuntimeError> {
        let name = name.into();
        let role = role.into();
        validate_text_field(&name, "name")?;
        validate_text_field(&role, "role")?;

        if self.agents.contains_key(&id) {
            return Err(RuntimeError::AgentAlreadyExists { id });
        }

        let summary = AgentSummary {
            id: id.clone(),
            name,
            role,
            workspace_id,
            availability: AgentAvailability::Created,
            revision: Revision::initial(),
        };
        self.agents.insert(id, summary.clone());
        Ok(summary)
    }

    pub fn get_agent(&self, id: &AgentId) -> Option<&AgentSummary> {
        self.agents.get(id)
    }

    pub fn list_agents(&self) -> Vec<&AgentSummary> {
        self.agents.values().collect()
    }

    /// Updates an existing agent using optimistic concurrency (`expected_revision`).
    /// Rejects stale revisions and increments revision on success. Never triggers inference.
    pub fn update_agent(
        &mut self,
        id: &AgentId,
        expected_revision: Revision,
        name: impl Into<String>,
        role: impl Into<String>,
        availability: AgentAvailability,
    ) -> Result<AgentSummary, RuntimeError> {
        let name = name.into();
        let role = role.into();
        validate_text_field(&name, "name")?;
        validate_text_field(&role, "role")?;

        let existing = self
            .agents
            .get_mut(id)
            .ok_or_else(|| RuntimeError::AgentNotFound { id: id.clone() })?;

        if existing.revision != expected_revision {
            return Err(RuntimeError::StaleRevision {
                id: id.clone(),
                expected: expected_revision,
                actual: existing.revision,
            });
        }

        existing.name = name;
        existing.role = role;
        existing.availability = availability;
        existing.revision = existing.revision.next()?;
        Ok(existing.clone())
    }

    /// Adds a validated directed edge between two existing agents.
    /// Never triggers inference (IF-05).
    pub fn add_graph_edge(&mut self, edge: GraphEdge) -> Result<(), RuntimeError> {
        if !self.agents.contains_key(&edge.from_agent_id) {
            return Err(RuntimeError::AgentNotFound {
                id: edge.from_agent_id,
            });
        }
        if !self.agents.contains_key(&edge.to_agent_id) {
            return Err(RuntimeError::AgentNotFound {
                id: edge.to_agent_id,
            });
        }
        if self
            .edges
            .iter()
            .any(|e| e.from_agent_id == edge.from_agent_id && e.to_agent_id == edge.to_agent_id)
        {
            return Err(RuntimeError::DuplicateGraphEdge {
                from: edge.from_agent_id,
                to: edge.to_agent_id,
            });
        }
        self.edges.push(edge);
        Ok(())
    }

    pub fn graph_edges(&self) -> &[GraphEdge] {
        &self.edges
    }
}

fn json_escape(input: &str) -> String {
    let mut escaped = String::with_capacity(input.len());
    for ch in input.chars() {
        match ch {
            '"' => escaped.push_str("\\\""),
            '\\' => escaped.push_str("\\\\"),
            '\n' => escaped.push_str("\\n"),
            '\r' => escaped.push_str("\\r"),
            '\t' => escaped.push_str("\\t"),
            c if c.is_control() => {
                escaped.push_str(&format!("\\u{:04x}", c as u32));
            }
            c => escaped.push(c),
        }
    }
    escaped
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn crud_revision_increments_and_zero_idle_inference() {
        let mut state = RuntimeState::new();
        let ws = WorkspaceId::new("ws-main").unwrap();
        let id = AgentId::new("agent-1").unwrap();

        let created = state
            .create_agent(id.clone(), "Rust Engineer", "Systems", ws)
            .expect("create agent");
        assert_eq!(created.revision, Revision::initial());
        assert_eq!(created.availability, AgentAvailability::Created);
        assert_eq!(state.idle_inference_calls(), 0);

        let updated = state
            .update_agent(
                &id,
                created.revision,
                "Rust Systems Engineer",
                "Core Runtime",
                AgentAvailability::Active,
            )
            .expect("update agent");
        assert_eq!(updated.revision.value(), 2);
        assert_eq!(updated.availability, AgentAvailability::Active);
        assert_eq!(state.list_agents().len(), 1);
        assert_eq!(state.idle_inference_calls(), 0);
    }

    #[test]
    fn stale_revision_update_is_rejected() {
        let mut state = RuntimeState::new();
        let ws = WorkspaceId::new("ws-main").unwrap();
        let id = AgentId::new("agent-1").unwrap();

        let created = state
            .create_agent(id.clone(), "Agent", "Role", ws)
            .expect("create");
        let _updated = state
            .update_agent(
                &id,
                created.revision,
                "Agent v2",
                "Role",
                AgentAvailability::Active,
            )
            .expect("first update");

        let stale = state.update_agent(
            &id,
            created.revision,
            "Agent stale",
            "Role",
            AgentAvailability::Paused,
        );
        assert!(matches!(stale, Err(RuntimeError::StaleRevision { .. })));
        assert_eq!(state.get_agent(&id).unwrap().revision.value(), 2);
        assert_eq!(state.idle_inference_calls(), 0);
    }

    #[test]
    fn graph_edge_validation_and_zero_idle_inference() {
        let mut state = RuntimeState::new();
        let ws = WorkspaceId::new("ws-main").unwrap();
        let a = AgentId::new("agent-a").unwrap();
        let b = AgentId::new("agent-b").unwrap();
        let missing = AgentId::new("agent-missing").unwrap();

        state
            .create_agent(a.clone(), "A", "Lead", ws.clone())
            .unwrap();
        state.create_agent(b.clone(), "B", "Worker", ws).unwrap();

        let missing_edge = GraphEdge::new(a.clone(), missing, true, 1, true).unwrap();
        assert!(matches!(
            state.add_graph_edge(missing_edge),
            Err(RuntimeError::AgentNotFound { .. })
        ));

        let edge = GraphEdge::new(a.clone(), b.clone(), true, 2, true).unwrap();
        state.add_graph_edge(edge.clone()).expect("valid edge");
        assert_eq!(state.graph_edges().len(), 1);

        // Duplicate directed edge is rejected
        assert!(matches!(
            state.add_graph_edge(edge),
            Err(RuntimeError::DuplicateGraphEdge { .. })
        ));
        assert_eq!(state.idle_inference_calls(), 0);
    }

    #[test]
    fn health_json_matches_proposed_contract() {
        let state = RuntimeState::new();
        let health = state.health();
        assert!(health.is_simulated);
        assert_eq!(health.idle_inference_calls, 0);

        let expected = format!(
            "{{\"contract_version\":\"agents/v1-draft\",\"status\":\"ok\",\"runtime_version\":\"{}\",\"is_simulated\":true,\"idle_inference_calls\":0}}",
            RUNTIME_VERSION
        );
        assert_eq!(health.to_json(), expected);
    }
}
