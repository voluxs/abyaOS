//! Platform-independent persistent agent domain model.
//!
//! Zero external dependencies (`std`-only) per ADR-015.

use std::fmt;

/// Domain-level validation and invariant errors.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DomainError {
    InvalidIdentifier {
        kind: &'static str,
        reason: &'static str,
    },
    InvalidRevision {
        reason: &'static str,
    },
    InvalidStateTransition {
        from: ExecutionStatus,
        to: ExecutionStatus,
    },
    InvalidCapabilityField {
        field: &'static str,
        reason: &'static str,
    },
    InvalidStatus {
        kind: &'static str,
        value: String,
    },
    AgentUnavailable {
        agent_id: String,
        availability: AgentAvailability,
    },
    SelfLoopEdge {
        agent_id: String,
    },
    ZeroMaxDepth,
    DelegationDenied {
        reason: &'static str,
    },
    CycleDetected {
        agent_id: String,
    },
    DepthExceeded {
        depth: u32,
        max_depth: u32,
    },
}

impl DomainError {
    pub fn code(&self) -> &'static str {
        match self {
            DomainError::InvalidIdentifier { .. } => "INVALID_IDENTIFIER",
            DomainError::InvalidRevision { .. } => "INVALID_REVISION",
            DomainError::InvalidStateTransition { .. } => "INVALID_STATE_TRANSITION",
            DomainError::InvalidCapabilityField { .. } => "INVALID_CAPABILITY_FIELD",
            DomainError::InvalidStatus { .. } => "INVALID_STATUS",
            DomainError::AgentUnavailable { .. } => "AGENT_UNAVAILABLE",
            DomainError::SelfLoopEdge { .. } => "SELF_LOOP_EDGE",
            DomainError::ZeroMaxDepth => "ZERO_MAX_DEPTH",
            DomainError::DelegationDenied { .. } => "DELEGATION_DENIED",
            DomainError::CycleDetected { .. } => "CYCLE_DETECTED",
            DomainError::DepthExceeded { .. } => "DEPTH_EXCEEDED",
        }
    }

    pub fn retryable(&self) -> bool {
        false
    }
}

impl fmt::Display for DomainError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            DomainError::InvalidIdentifier { kind, reason } => {
                write!(f, "invalid {kind}: {reason}")
            }
            DomainError::InvalidRevision { reason } => {
                write!(f, "invalid revision: {reason}")
            }
            DomainError::InvalidStateTransition { from, to } => {
                write!(
                    f,
                    "illegal execution status transition from {} to {}",
                    from.as_wire_str(),
                    to.as_wire_str()
                )
            }
            DomainError::InvalidCapabilityField { field, reason } => {
                write!(f, "invalid capability {field}: {reason}")
            }
            DomainError::InvalidStatus { kind, value } => {
                write!(f, "invalid {kind}: '{value}'")
            }
            DomainError::AgentUnavailable {
                agent_id,
                availability,
            } => {
                write!(
                    f,
                    "agent '{agent_id}' is unavailable (status: {})",
                    availability.as_wire_str()
                )
            }
            DomainError::SelfLoopEdge { agent_id } => {
                write!(
                    f,
                    "graph edge cannot form a self-loop on agent '{agent_id}'"
                )
            }
            DomainError::ZeroMaxDepth => {
                write!(f, "graph edge max_depth must be greater than 0")
            }
            DomainError::DelegationDenied { reason } => {
                write!(f, "delegation denied: {reason}")
            }
            DomainError::CycleDetected { agent_id } => {
                write!(f, "delegation cycle detected for agent '{agent_id}'")
            }
            DomainError::DepthExceeded { depth, max_depth } => {
                write!(f, "delegation depth {depth} exceeds max_depth {max_depth}")
            }
        }
    }
}

impl std::error::Error for DomainError {}

fn validate_non_empty_no_control(value: &str, kind: &'static str) -> Result<(), DomainError> {
    if value.is_empty() {
        return Err(DomainError::InvalidIdentifier {
            kind,
            reason: "must not be empty",
        });
    }
    if value.trim().is_empty() {
        return Err(DomainError::InvalidIdentifier {
            kind,
            reason: "must not be whitespace-only",
        });
    }
    if value.chars().any(char::is_control) {
        return Err(DomainError::InvalidIdentifier {
            kind,
            reason: "must not contain control characters",
        });
    }
    Ok(())
}

/// Stable identifier for a persistent agent.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct AgentId(String);

impl AgentId {
    pub fn new(raw: impl Into<String>) -> Result<Self, DomainError> {
        let value = raw.into();
        validate_non_empty_no_control(&value, "agent_id")?;
        Ok(Self(value))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Display for AgentId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// Stable identifier for a workspace.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct WorkspaceId(String);

impl WorkspaceId {
    pub fn new(raw: impl Into<String>) -> Result<Self, DomainError> {
        let value = raw.into();
        validate_non_empty_no_control(&value, "workspace_id")?;
        Ok(Self(value))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Display for WorkspaceId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// Stable identifier for a task / execution.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct TaskId(String);

impl TaskId {
    pub fn new(raw: impl Into<String>) -> Result<Self, DomainError> {
        let value = raw.into();
        validate_non_empty_no_control(&value, "task_id")?;
        Ok(Self(value))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Display for TaskId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// Monotonically increasing configuration revision (1-based).
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Revision(u64);

impl Revision {
    pub fn initial() -> Self {
        Self(1)
    }

    pub fn new(value: u64) -> Result<Self, DomainError> {
        if value == 0 {
            return Err(DomainError::InvalidRevision {
                reason: "revision must be >= 1",
            });
        }
        Ok(Self(value))
    }

    pub fn value(self) -> u64 {
        self.0
    }

    pub fn next(self) -> Result<Self, DomainError> {
        self.0
            .checked_add(1)
            .map(Self)
            .ok_or(DomainError::InvalidRevision {
                reason: "revision overflow",
            })
    }
}

impl fmt::Display for Revision {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.0)
    }
}

/// Persistent agent availability state (distinct from `ExecutionStatus`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum AgentAvailability {
    Created,
    Active,
    Paused,
    Archived,
    Deleted,
}

impl AgentAvailability {
    pub fn as_wire_str(self) -> &'static str {
        match self {
            AgentAvailability::Created => "created",
            AgentAvailability::Active => "active",
            AgentAvailability::Paused => "paused",
            AgentAvailability::Archived => "archived",
            AgentAvailability::Deleted => "deleted",
        }
    }

    pub fn from_wire_str(raw: &str) -> Result<Self, DomainError> {
        match raw {
            "created" => Ok(AgentAvailability::Created),
            "active" => Ok(AgentAvailability::Active),
            "paused" => Ok(AgentAvailability::Paused),
            "archived" => Ok(AgentAvailability::Archived),
            "deleted" => Ok(AgentAvailability::Deleted),
            other => Err(DomainError::InvalidStatus {
                kind: "agent_availability",
                value: other.to_string(),
            }),
        }
    }

    /// Only `Active` agents may execute new tasks.
    pub fn can_execute(self) -> bool {
        matches!(self, AgentAvailability::Active)
    }

    /// Deleted (tombstoned) agents cannot be modified.
    pub fn can_modify(self) -> bool {
        !matches!(self, AgentAvailability::Deleted)
    }
}

/// Execution / task lifecycle status (distinct from `AgentAvailability`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ExecutionStatus {
    Queued,
    Running,
    Waiting,
    Completed,
    Failed,
    Cancelled,
}

impl ExecutionStatus {
    pub fn as_wire_str(self) -> &'static str {
        match self {
            ExecutionStatus::Queued => "queued",
            ExecutionStatus::Running => "running",
            ExecutionStatus::Waiting => "waiting",
            ExecutionStatus::Completed => "completed",
            ExecutionStatus::Failed => "failed",
            ExecutionStatus::Cancelled => "cancelled",
        }
    }

    pub fn from_wire_str(raw: &str) -> Result<Self, DomainError> {
        match raw {
            "queued" => Ok(ExecutionStatus::Queued),
            "running" => Ok(ExecutionStatus::Running),
            "waiting" => Ok(ExecutionStatus::Waiting),
            "completed" => Ok(ExecutionStatus::Completed),
            "failed" => Ok(ExecutionStatus::Failed),
            "cancelled" => Ok(ExecutionStatus::Cancelled),
            other => Err(DomainError::InvalidStatus {
                kind: "execution_status",
                value: other.to_string(),
            }),
        }
    }

    pub fn is_terminal(self) -> bool {
        matches!(
            self,
            ExecutionStatus::Completed | ExecutionStatus::Failed | ExecutionStatus::Cancelled
        )
    }

    /// Enforces the exact state machine in `AGENTS-DOMAIN.md`:
    /// - `Queued -> Running | Cancelled`
    /// - `Running -> Waiting | Completed | Failed | Cancelled`
    /// - `Waiting -> Running | Failed | Cancelled`
    /// - Terminal states (`Completed`, `Failed`, `Cancelled`) cannot transition.
    pub fn can_transition_to(self, next: ExecutionStatus) -> bool {
        matches!(
            (self, next),
            (ExecutionStatus::Queued, ExecutionStatus::Running)
                | (ExecutionStatus::Queued, ExecutionStatus::Cancelled)
                | (ExecutionStatus::Running, ExecutionStatus::Waiting)
                | (ExecutionStatus::Running, ExecutionStatus::Completed)
                | (ExecutionStatus::Running, ExecutionStatus::Failed)
                | (ExecutionStatus::Running, ExecutionStatus::Cancelled)
                | (ExecutionStatus::Waiting, ExecutionStatus::Running)
                | (ExecutionStatus::Waiting, ExecutionStatus::Failed)
                | (ExecutionStatus::Waiting, ExecutionStatus::Cancelled)
        )
    }

    pub fn transition_to(self, next: ExecutionStatus) -> Result<ExecutionStatus, DomainError> {
        if self.can_transition_to(next) {
            Ok(next)
        } else {
            Err(DomainError::InvalidStateTransition {
                from: self,
                to: next,
            })
        }
    }
}

/// Authorized knowledge scope.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum KnowledgeScope {
    Global,
    Workspace,
    Agent,
}

impl KnowledgeScope {
    pub fn as_wire_str(self) -> &'static str {
        match self {
            KnowledgeScope::Global => "global",
            KnowledgeScope::Workspace => "workspace",
            KnowledgeScope::Agent => "agent",
        }
    }

    pub fn from_wire_str(raw: &str) -> Result<Self, DomainError> {
        match raw {
            "global" => Ok(KnowledgeScope::Global),
            "workspace" => Ok(KnowledgeScope::Workspace),
            "agent" => Ok(KnowledgeScope::Agent),
            other => Err(DomainError::InvalidStatus {
                kind: "knowledge_scope",
                value: other.to_string(),
            }),
        }
    }
}

/// Source authority for knowledge documents.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SourceAuthority {
    Owner,
    AgentObservation,
}

impl SourceAuthority {
    pub fn as_wire_str(self) -> &'static str {
        match self {
            SourceAuthority::Owner => "owner",
            SourceAuthority::AgentObservation => "agent_observation",
        }
    }

    pub fn from_wire_str(raw: &str) -> Result<Self, DomainError> {
        match raw {
            "owner" => Ok(SourceAuthority::Owner),
            "agent_observation" => Ok(SourceAuthority::AgentObservation),
            other => Err(DomainError::InvalidStatus {
                kind: "source_authority",
                value: other.to_string(),
            }),
        }
    }
}

/// Explicit capability grant for an agent on a specific resource.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CapabilityGrant {
    pub agent_id: AgentId,
    pub capability: String,
    pub resource: String,
    pub revoked: bool,
}

impl CapabilityGrant {
    pub fn new(
        agent_id: AgentId,
        capability: impl Into<String>,
        resource: impl Into<String>,
        revoked: bool,
    ) -> Result<Self, DomainError> {
        let capability = capability.into();
        let resource = resource.into();

        if capability.trim().is_empty() || capability.chars().any(char::is_control) {
            return Err(DomainError::InvalidCapabilityField {
                field: "capability",
                reason: "must be non-empty and contain no control characters",
            });
        }
        if resource.trim().is_empty() || resource.chars().any(char::is_control) {
            return Err(DomainError::InvalidCapabilityField {
                field: "resource",
                reason: "must be non-empty and contain no control characters",
            });
        }

        Ok(Self {
            agent_id,
            capability,
            resource,
            revoked,
        })
    }

    fn matches(&self, agent_id: &AgentId, capability: &str, resource: &str) -> bool {
        &self.agent_id == agent_id
            && self.capability == capability
            && (self.resource == resource || self.resource == "*")
    }
}

/// Reason a capability check was denied.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DenialReason {
    NoMatchingGrant,
    RevokedGrant,
    ScopeMismatch,
    AuthorityEscalation,
}

/// Result of deterministic default-deny capability evaluation.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CapabilityDecision {
    Allowed,
    Denied { reason: DenialReason },
}

/// Default-deny capability evaluator.
///
/// - Returns `Denied { reason: NoMatchingGrant }` when no explicit grant matches.
/// - Current revocation always overrides: if any matching grant is revoked,
///   returns `Denied { reason: RevokedGrant }` even if another matching grant is active.
pub fn evaluate_access(
    grants: &[CapabilityGrant],
    agent_id: &AgentId,
    capability: &str,
    resource: &str,
) -> CapabilityDecision {
    let mut has_active_match = false;

    for grant in grants {
        if grant.matches(agent_id, capability, resource) {
            if grant.revoked {
                return CapabilityDecision::Denied {
                    reason: DenialReason::RevokedGrant,
                };
            }
            has_active_match = true;
        }
    }

    if has_active_match {
        CapabilityDecision::Allowed
    } else {
        CapabilityDecision::Denied {
            reason: DenialReason::NoMatchingGrant,
        }
    }
}

/// Evaluates whether an agent is authorized to read a scoped knowledge document.
///
/// Enforces BOTH active `knowledge.read` capability AND scope ownership.
pub fn evaluate_knowledge_read(
    grants: &[CapabilityGrant],
    agent_id: &AgentId,
    agent_workspace: &WorkspaceId,
    doc_scope: KnowledgeScope,
    doc_owner_id: &str,
) -> CapabilityDecision {
    let scope_resource = match doc_scope {
        KnowledgeScope::Global => "global".to_string(),
        KnowledgeScope::Workspace => format!("workspace:{doc_owner_id}"),
        KnowledgeScope::Agent => format!("agent:{doc_owner_id}"),
    };

    let cap_decision = evaluate_access(grants, agent_id, "knowledge.read", &scope_resource);
    if cap_decision != CapabilityDecision::Allowed {
        return cap_decision;
    }

    match doc_scope {
        KnowledgeScope::Global => CapabilityDecision::Allowed,
        KnowledgeScope::Workspace => {
            if doc_owner_id == agent_workspace.as_str() {
                CapabilityDecision::Allowed
            } else {
                CapabilityDecision::Denied {
                    reason: DenialReason::ScopeMismatch,
                }
            }
        }
        KnowledgeScope::Agent => {
            if doc_owner_id == agent_id.as_str() {
                CapabilityDecision::Allowed
            } else {
                CapabilityDecision::Denied {
                    reason: DenialReason::ScopeMismatch,
                }
            }
        }
    }
}

/// Stable identifier for a persistent conversation.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct ConversationId(String);

impl ConversationId {
    pub fn new(raw: impl Into<String>) -> Result<Self, DomainError> {
        let value = raw.into();
        validate_non_empty_no_control(&value, "conversation_id")?;
        Ok(Self(value))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Display for ConversationId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// Stable identifier for a durable conversation message.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct MessageId(String);

impl MessageId {
    pub fn new(raw: impl Into<String>) -> Result<Self, DomainError> {
        let value = raw.into();
        validate_non_empty_no_control(&value, "message_id")?;
        Ok(Self(value))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Display for MessageId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// Persistent conversation lifecycle status.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ConversationStatus {
    Active,
    Archived,
    Deleted,
}

impl ConversationStatus {
    pub fn as_wire_str(self) -> &'static str {
        match self {
            ConversationStatus::Active => "active",
            ConversationStatus::Archived => "archived",
            ConversationStatus::Deleted => "deleted",
        }
    }

    pub fn from_wire_str(raw: &str) -> Result<Self, DomainError> {
        match raw {
            "active" => Ok(ConversationStatus::Active),
            "archived" => Ok(ConversationStatus::Archived),
            "deleted" => Ok(ConversationStatus::Deleted),
            other => Err(DomainError::InvalidStatus {
                kind: "conversation_status",
                value: other.to_string(),
            }),
        }
    }

    pub fn can_accept_messages(self) -> bool {
        matches!(self, ConversationStatus::Active)
    }
}

/// Message role in a persistent multi-turn conversation.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum MessageRole {
    User,
    Assistant,
}

impl MessageRole {
    pub fn as_wire_str(self) -> &'static str {
        match self {
            MessageRole::User => "user",
            MessageRole::Assistant => "assistant",
        }
    }

    pub fn from_wire_str(raw: &str) -> Result<Self, DomainError> {
        match raw {
            "user" => Ok(MessageRole::User),
            "assistant" => Ok(MessageRole::Assistant),
            other => Err(DomainError::InvalidStatus {
                kind: "message_role",
                value: other.to_string(),
            }),
        }
    }
}

/// Bounded conversation history turn for selective context assembly.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ConversationTurnSummary {
    pub role: MessageRole,
    pub content: String,
}

/// Context budget bounds for selective conversation history assembly.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ContextBudget {
    pub max_turns: usize,
    pub max_chars: usize,
}

impl Default for ContextBudget {
    fn default() -> Self {
        Self {
            max_turns: 8,
            max_chars: 4000,
        }
    }
}

/// Deterministically selects the most recent conversation turns that fit within `budget`,
/// preserving chronological order. Never dumps unbounded conversation history.
pub fn select_bounded_history(
    turns: &[ConversationTurnSummary],
    budget: ContextBudget,
) -> Vec<ConversationTurnSummary> {
    if budget.max_turns == 0 || budget.max_chars == 0 || turns.is_empty() {
        return Vec::new();
    }
    let mut selected_rev = Vec::new();
    let mut used_chars = 0usize;
    for turn in turns.iter().rev() {
        if selected_rev.len() >= budget.max_turns {
            break;
        }
        let len = turn.content.chars().count();
        if used_chars.saturating_add(len) > budget.max_chars {
            if selected_rev.is_empty() {
                let truncated: String = turn.content.chars().take(budget.max_chars).collect();
                selected_rev.push(ConversationTurnSummary {
                    role: turn.role,
                    content: truncated,
                });
            }
            break;
        }
        used_chars += len;
        selected_rev.push(turn.clone());
    }
    selected_rev.reverse();
    selected_rev
}

/// Evaluates whether an acting agent is authorized to write or delete a scoped knowledge document.
/// Agents can NEVER forge `SourceAuthority::Owner` and must hold active `knowledge.write`
/// matching the target scope ownership.
pub fn evaluate_knowledge_write(
    grants: &[CapabilityGrant],
    agent_id: &AgentId,
    agent_workspace: &WorkspaceId,
    doc_scope: KnowledgeScope,
    doc_owner_id: &str,
    authority: SourceAuthority,
) -> CapabilityDecision {
    if authority == SourceAuthority::Owner {
        return CapabilityDecision::Denied {
            reason: DenialReason::AuthorityEscalation,
        };
    }

    let scope_resource = match doc_scope {
        KnowledgeScope::Global => "global".to_string(),
        KnowledgeScope::Workspace => format!("workspace:{doc_owner_id}"),
        KnowledgeScope::Agent => format!("agent:{doc_owner_id}"),
    };

    let cap_decision = evaluate_access(grants, agent_id, "knowledge.write", &scope_resource);
    if cap_decision != CapabilityDecision::Allowed {
        return cap_decision;
    }

    match doc_scope {
        KnowledgeScope::Global => CapabilityDecision::Allowed,
        KnowledgeScope::Workspace => {
            if doc_owner_id == agent_workspace.as_str() {
                CapabilityDecision::Allowed
            } else {
                CapabilityDecision::Denied {
                    reason: DenialReason::ScopeMismatch,
                }
            }
        }
        KnowledgeScope::Agent => {
            if doc_owner_id == agent_id.as_str() {
                CapabilityDecision::Allowed
            } else {
                CapabilityDecision::Denied {
                    reason: DenialReason::ScopeMismatch,
                }
            }
        }
    }
}

/// Computes the effective capability intersection when `parent` delegates to `child`.
/// Ensures delegated execution never escalates privileges beyond both agents' active grants.
pub fn intersect_capabilities(
    parent_grants: &[CapabilityGrant],
    parent_id: &AgentId,
    child_grants: &[CapabilityGrant],
    child_id: &AgentId,
) -> Vec<CapabilityGrant> {
    let mut effective = Vec::new();
    for cg in child_grants {
        if &cg.agent_id != child_id || cg.revoked {
            continue;
        }
        let child_allowed = evaluate_access(child_grants, child_id, &cg.capability, &cg.resource)
            == CapabilityDecision::Allowed;
        let parent_allowed =
            evaluate_access(parent_grants, parent_id, &cg.capability, &cg.resource)
                == CapabilityDecision::Allowed;
        if child_allowed && parent_allowed {
            effective.push(cg.clone());
        }
    }
    effective
}

/// Directed delegation edge between two distinct agents.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GraphEdge {
    pub from_agent_id: AgentId,
    pub to_agent_id: AgentId,
    pub allow_delegation: bool,
    pub max_depth: u32,
    pub enabled: bool,
}

impl GraphEdge {
    pub fn new(
        from_agent_id: AgentId,
        to_agent_id: AgentId,
        allow_delegation: bool,
        max_depth: u32,
        enabled: bool,
    ) -> Result<Self, DomainError> {
        if from_agent_id == to_agent_id {
            return Err(DomainError::SelfLoopEdge {
                agent_id: from_agent_id.to_string(),
            });
        }
        if max_depth == 0 {
            return Err(DomainError::ZeroMaxDepth);
        }
        Ok(Self {
            from_agent_id,
            to_agent_id,
            allow_delegation,
            max_depth,
            enabled,
        })
    }
}

/// Validates whether `from_agent` may delegate to `to_agent` given the graph edges,
/// requester grants, visited delegation path, and depth bounds.
pub fn validate_delegation(
    edges: &[GraphEdge],
    requester_grants: &[CapabilityGrant],
    from_agent: &AgentId,
    to_agent: &AgentId,
    visited_path: &[AgentId],
    current_depth: u32,
    root_max_depth: u32,
) -> Result<GraphEdge, DomainError> {
    if visited_path.contains(to_agent) {
        return Err(DomainError::CycleDetected {
            agent_id: to_agent.to_string(),
        });
    }

    let target_resource = format!("agent:{}", to_agent.as_str());
    if evaluate_access(
        requester_grants,
        from_agent,
        "delegate.outbound",
        &target_resource,
    ) != CapabilityDecision::Allowed
    {
        return Err(DomainError::DelegationDenied {
            reason: "requester lacks active delegate.outbound capability",
        });
    }

    let edge = edges
        .iter()
        .find(|e| &e.from_agent_id == from_agent && &e.to_agent_id == to_agent)
        .ok_or(DomainError::DelegationDenied {
            reason: "no directed graph edge exists between requester and target",
        })?;

    if !edge.enabled {
        return Err(DomainError::DelegationDenied {
            reason: "directed graph edge is disabled",
        });
    }
    if !edge.allow_delegation {
        return Err(DomainError::DelegationDenied {
            reason: "directed graph edge does not allow delegation",
        });
    }

    let effective_max_depth = edge.max_depth.min(root_max_depth);
    let next_depth = current_depth.saturating_add(1);
    if next_depth > effective_max_depth {
        return Err(DomainError::DepthExceeded {
            depth: next_depth,
            max_depth: effective_max_depth,
        });
    }

    Ok(edge.clone())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn valid_ids_are_accepted() {
        let agent = AgentId::new("agent-01").expect("valid agent id");
        let workspace = WorkspaceId::new("ws-engineering").expect("valid workspace id");
        let task = TaskId::new("task-42").expect("valid task id");

        assert_eq!(agent.as_str(), "agent-01");
        assert_eq!(workspace.as_str(), "ws-engineering");
        assert_eq!(task.as_str(), "task-42");
    }

    #[test]
    fn invalid_ids_are_rejected() {
        for bad in ["", "   ", "\t", "agent\n01", "agent\0id", "ws\rid"] {
            assert!(
                AgentId::new(bad).is_err(),
                "expected AgentId reject for {bad:?}"
            );
            assert!(
                WorkspaceId::new(bad).is_err(),
                "expected WorkspaceId reject for {bad:?}"
            );
            assert!(
                TaskId::new(bad).is_err(),
                "expected TaskId reject for {bad:?}"
            );
        }
    }

    #[test]
    fn revision_starts_at_one_and_rejects_zero() {
        assert!(Revision::new(0).is_err());
        let r1 = Revision::initial();
        assert_eq!(r1.value(), 1);
        let r2 = r1.next().expect("increment");
        assert_eq!(r2.value(), 2);
        assert!(Revision::new(u64::MAX).unwrap().next().is_err());
    }

    #[test]
    fn availability_wire_strings_and_permissions() {
        assert_eq!(AgentAvailability::Created.as_wire_str(), "created");
        assert_eq!(AgentAvailability::Active.as_wire_str(), "active");
        assert_eq!(AgentAvailability::Paused.as_wire_str(), "paused");
        assert_eq!(AgentAvailability::Archived.as_wire_str(), "archived");
        assert_eq!(AgentAvailability::Deleted.as_wire_str(), "deleted");

        assert_eq!(
            AgentAvailability::from_wire_str("active"),
            Ok(AgentAvailability::Active)
        );
        assert!(AgentAvailability::from_wire_str("unknown").is_err());
        assert!(AgentAvailability::Active.can_execute());
        assert!(!AgentAvailability::Paused.can_execute());
        assert!(!AgentAvailability::Archived.can_execute());
        assert!(!AgentAvailability::Deleted.can_execute());
        assert!(!AgentAvailability::Deleted.can_modify());
        assert!(AgentAvailability::Archived.can_modify());
    }

    #[test]
    fn execution_status_valid_transitions() {
        assert_eq!(
            ExecutionStatus::Queued.transition_to(ExecutionStatus::Running),
            Ok(ExecutionStatus::Running)
        );
        assert_eq!(
            ExecutionStatus::Queued.transition_to(ExecutionStatus::Cancelled),
            Ok(ExecutionStatus::Cancelled)
        );
        assert_eq!(
            ExecutionStatus::Running.transition_to(ExecutionStatus::Waiting),
            Ok(ExecutionStatus::Waiting)
        );
        assert_eq!(
            ExecutionStatus::Running.transition_to(ExecutionStatus::Completed),
            Ok(ExecutionStatus::Completed)
        );
        assert_eq!(
            ExecutionStatus::Running.transition_to(ExecutionStatus::Failed),
            Ok(ExecutionStatus::Failed)
        );
        assert_eq!(
            ExecutionStatus::Running.transition_to(ExecutionStatus::Cancelled),
            Ok(ExecutionStatus::Cancelled)
        );
        assert_eq!(
            ExecutionStatus::Waiting.transition_to(ExecutionStatus::Running),
            Ok(ExecutionStatus::Running)
        );
        assert_eq!(
            ExecutionStatus::Waiting.transition_to(ExecutionStatus::Failed),
            Ok(ExecutionStatus::Failed)
        );
        assert_eq!(
            ExecutionStatus::Waiting.transition_to(ExecutionStatus::Cancelled),
            Ok(ExecutionStatus::Cancelled)
        );
    }

    #[test]
    fn execution_status_forbidden_transitions_are_rejected() {
        let forbidden = [
            (ExecutionStatus::Queued, ExecutionStatus::Waiting),
            (ExecutionStatus::Queued, ExecutionStatus::Completed),
            (ExecutionStatus::Queued, ExecutionStatus::Failed),
            (ExecutionStatus::Queued, ExecutionStatus::Queued),
            (ExecutionStatus::Running, ExecutionStatus::Queued),
            (ExecutionStatus::Running, ExecutionStatus::Running),
            (ExecutionStatus::Waiting, ExecutionStatus::Queued),
            (ExecutionStatus::Waiting, ExecutionStatus::Waiting),
            (ExecutionStatus::Waiting, ExecutionStatus::Completed),
        ];
        for (from, to) in forbidden {
            assert!(!from.can_transition_to(to));
            assert!(from.transition_to(to).is_err());
        }

        let terminals = [
            ExecutionStatus::Completed,
            ExecutionStatus::Failed,
            ExecutionStatus::Cancelled,
        ];
        let all = [
            ExecutionStatus::Queued,
            ExecutionStatus::Running,
            ExecutionStatus::Waiting,
            ExecutionStatus::Completed,
            ExecutionStatus::Failed,
            ExecutionStatus::Cancelled,
        ];
        for terminal in terminals {
            assert!(terminal.is_terminal());
            for target in all {
                assert!(!terminal.can_transition_to(target));
                assert!(terminal.transition_to(target).is_err());
            }
        }
    }

    #[test]
    fn capability_policy_is_default_deny_and_revocation_overrides() {
        let agent = AgentId::new("agent-rust").unwrap();
        let other = AgentId::new("agent-other").unwrap();

        assert_eq!(
            evaluate_access(&[], &agent, "fs.read", "/repo"),
            CapabilityDecision::Denied {
                reason: DenialReason::NoMatchingGrant
            }
        );

        let active_grant = CapabilityGrant::new(agent.clone(), "fs.read", "/repo", false).unwrap();

        assert_eq!(
            evaluate_access(
                std::slice::from_ref(&active_grant),
                &agent,
                "fs.read",
                "/repo"
            ),
            CapabilityDecision::Allowed
        );
        assert_eq!(
            evaluate_access(
                std::slice::from_ref(&active_grant),
                &other,
                "fs.read",
                "/repo"
            ),
            CapabilityDecision::Denied {
                reason: DenialReason::NoMatchingGrant
            }
        );

        let revoked_grant = CapabilityGrant::new(agent.clone(), "fs.read", "/repo", true).unwrap();
        assert_eq!(
            evaluate_access(&[active_grant, revoked_grant], &agent, "fs.read", "/repo"),
            CapabilityDecision::Denied {
                reason: DenialReason::RevokedGrant
            }
        );
    }

    #[test]
    fn knowledge_read_enforces_capability_and_scope() {
        let agent = AgentId::new("agent-1").unwrap();
        let ws = WorkspaceId::new("ws-a").unwrap();
        let grant = CapabilityGrant::new(agent.clone(), "knowledge.read", "*", false).unwrap();

        assert_eq!(
            evaluate_knowledge_read(&[], &agent, &ws, KnowledgeScope::Global, "owner"),
            CapabilityDecision::Denied {
                reason: DenialReason::NoMatchingGrant
            }
        );
        assert_eq!(
            evaluate_knowledge_read(
                std::slice::from_ref(&grant),
                &agent,
                &ws,
                KnowledgeScope::Workspace,
                "ws-a"
            ),
            CapabilityDecision::Allowed
        );
        assert_eq!(
            evaluate_knowledge_read(
                std::slice::from_ref(&grant),
                &agent,
                &ws,
                KnowledgeScope::Workspace,
                "ws-other"
            ),
            CapabilityDecision::Denied {
                reason: DenialReason::ScopeMismatch
            }
        );
        assert_eq!(
            evaluate_knowledge_read(
                std::slice::from_ref(&grant),
                &agent,
                &ws,
                KnowledgeScope::Agent,
                "agent-2"
            ),
            CapabilityDecision::Denied {
                reason: DenialReason::ScopeMismatch
            }
        );
    }

    #[test]
    fn delegation_validation_enforces_edges_permissions_depth_and_cycles() {
        let a = AgentId::new("agent-a").unwrap();
        let b = AgentId::new("agent-b").unwrap();
        let edge = GraphEdge::new(a.clone(), b.clone(), true, 2, true).unwrap();
        let grant = CapabilityGrant::new(a.clone(), "delegate.outbound", "*", false).unwrap();

        assert!(validate_delegation(
            std::slice::from_ref(&edge),
            std::slice::from_ref(&grant),
            &a,
            &b,
            std::slice::from_ref(&a),
            0,
            3
        )
        .is_ok());

        // Cycle rejected
        assert!(matches!(
            validate_delegation(
                std::slice::from_ref(&edge),
                std::slice::from_ref(&grant),
                &a,
                &b,
                &[a.clone(), b.clone()],
                1,
                3
            ),
            Err(DomainError::CycleDetected { .. })
        ));

        // Depth exceeded
        assert!(matches!(
            validate_delegation(
                std::slice::from_ref(&edge),
                std::slice::from_ref(&grant),
                &a,
                &b,
                std::slice::from_ref(&a),
                2,
                3
            ),
            Err(DomainError::DepthExceeded { .. })
        ));

        // Missing grant rejected
        assert!(matches!(
            validate_delegation(
                std::slice::from_ref(&edge),
                &[],
                &a,
                &b,
                std::slice::from_ref(&a),
                0,
                3
            ),
            Err(DomainError::DelegationDenied { .. })
        ));
    }

    #[test]
    fn graph_edge_rejects_self_loops_and_zero_depth() {
        let a = AgentId::new("agent-a").unwrap();
        let b = AgentId::new("agent-b").unwrap();

        let valid = GraphEdge::new(a.clone(), b.clone(), true, 2, true);
        assert!(valid.is_ok());

        let self_loop = GraphEdge::new(a.clone(), a.clone(), true, 1, true);
        assert!(matches!(self_loop, Err(DomainError::SelfLoopEdge { .. })));

        let zero_depth = GraphEdge::new(a, b, true, 0, true);
        assert_eq!(zero_depth, Err(DomainError::ZeroMaxDepth));
    }

    #[test]
    fn conversation_history_selection_is_bounded_and_chronological() {
        let cid = ConversationId::new("conv-001").unwrap();
        let mid = MessageId::new("msg-001").unwrap();
        assert_eq!(cid.as_str(), "conv-001");
        assert_eq!(mid.as_str(), "msg-001");
        assert!(ConversationStatus::Active.can_accept_messages());
        assert!(!ConversationStatus::Archived.can_accept_messages());
        assert!(!ConversationStatus::Deleted.can_accept_messages());

        let turns: Vec<ConversationTurnSummary> = (1..=10)
            .map(|i| ConversationTurnSummary {
                role: if i % 2 == 1 {
                    MessageRole::User
                } else {
                    MessageRole::Assistant
                },
                content: format!("turn-{i:02}-payload"),
            })
            .collect();

        let selected = select_bounded_history(
            &turns,
            ContextBudget {
                max_turns: 3,
                max_chars: 100,
            },
        );
        assert_eq!(selected.len(), 3);
        assert_eq!(selected[0].content, "turn-08-payload");
        assert_eq!(selected[2].content, "turn-10-payload");
    }

    #[test]
    fn knowledge_write_blocks_owner_forgery_and_cross_scope_writes() {
        let agent = AgentId::new("agent-1").unwrap();
        let ws = WorkspaceId::new("ws-a").unwrap();
        let grant = CapabilityGrant::new(agent.clone(), "knowledge.write", "*", false).unwrap();

        assert_eq!(
            evaluate_knowledge_write(
                std::slice::from_ref(&grant),
                &agent,
                &ws,
                KnowledgeScope::Workspace,
                "ws-a",
                SourceAuthority::Owner
            ),
            CapabilityDecision::Denied {
                reason: DenialReason::AuthorityEscalation
            }
        );
        assert_eq!(
            evaluate_knowledge_write(
                std::slice::from_ref(&grant),
                &agent,
                &ws,
                KnowledgeScope::Workspace,
                "ws-other",
                SourceAuthority::AgentObservation
            ),
            CapabilityDecision::Denied {
                reason: DenialReason::ScopeMismatch
            }
        );
        assert_eq!(
            evaluate_knowledge_write(
                std::slice::from_ref(&grant),
                &agent,
                &ws,
                KnowledgeScope::Workspace,
                "ws-a",
                SourceAuthority::AgentObservation
            ),
            CapabilityDecision::Allowed
        );
    }
}
