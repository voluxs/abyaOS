import Foundation

// Unified native wire contracts aligned 1-to-1 with `runtime/crates/harness-runtime` (TDR-AGENTS-004).

public enum ContractVersion {
    public static let v1Draft = "agents/v1-draft"
}

public enum RuntimeStatus: String, Sendable, Codable, Equatable {
    case ok
    case degraded
    case starting
}

public struct RuntimeHealth: Sendable, Codable, Equatable {
    public let contractVersion: String
    public let status: RuntimeStatus
    public let runtimeVersion: String
    public let isSimulated: Bool
    public let idleInferenceCalls: UInt64
    public let pid: UInt32?
    public let uptimeMs: UInt64?
    public let emergencyStopped: Bool?
    public let activeExecutions: Int?
    public let queuedExecutions: Int?
    public let maxConcurrentJobs: Int?
    public let queueCapacity: Int?
    public let persistenceStatus: String?
    public let providerStatus: String?
    public let reconciledOnStartup: Int?
    public let cursor: UInt64?

    public init(
        contractVersion: String,
        status: RuntimeStatus,
        runtimeVersion: String,
        isSimulated: Bool,
        idleInferenceCalls: UInt64,
        pid: UInt32? = nil,
        uptimeMs: UInt64? = nil,
        emergencyStopped: Bool? = nil,
        activeExecutions: Int? = nil,
        queuedExecutions: Int? = nil,
        maxConcurrentJobs: Int? = nil,
        queueCapacity: Int? = nil,
        persistenceStatus: String? = nil,
        providerStatus: String? = nil,
        reconciledOnStartup: Int? = nil,
        cursor: UInt64? = nil
    ) {
        self.contractVersion = contractVersion
        self.status = status
        self.runtimeVersion = runtimeVersion
        self.isSimulated = isSimulated
        self.idleInferenceCalls = idleInferenceCalls
        self.pid = pid
        self.uptimeMs = uptimeMs
        self.emergencyStopped = emergencyStopped
        self.activeExecutions = activeExecutions
        self.queuedExecutions = queuedExecutions
        self.maxConcurrentJobs = maxConcurrentJobs
        self.queueCapacity = queueCapacity
        self.persistenceStatus = persistenceStatus
        self.providerStatus = providerStatus
        self.reconciledOnStartup = reconciledOnStartup
        self.cursor = cursor
    }

    private enum CodingKeys: String, CodingKey {
        case contractVersion = "contract_version"
        case status
        case runtimeVersion = "runtime_version"
        case isSimulated = "is_simulated"
        case idleInferenceCalls = "idle_inference_calls"
        case pid
        case uptimeMs = "uptime_ms"
        case emergencyStopped = "emergency_stopped"
        case activeExecutions = "active_executions"
        case queuedExecutions = "queued_executions"
        case maxConcurrentJobs = "max_concurrent_jobs"
        case queueCapacity = "queue_capacity"
        case persistenceStatus = "persistence_status"
        case providerStatus = "provider_status"
        case reconciledOnStartup = "reconciled_on_startup"
        case cursor
    }
}

public struct RuntimeDiagnostics: Sendable, Codable, Equatable {
    public let pid: UInt32
    public let uptimeMs: UInt64
    public let runtimeVersion: String
    public let contractVersion: String
    public let isSimulated: Bool
    public let idleInferenceCalls: UInt64
    public let providerId: String
    public let providerStatus: String
    public let providerTotalRequests: UInt64
    public let emergencyStopped: Bool
    public let acceptingJobs: Bool
    public let activeExecutions: Int
    public let queuedExecutions: Int
    public let maxConcurrentJobs: Int
    public let queueCapacity: Int
    public let persistenceStatus: String
    public let persistenceMode: String
    public let persistenceWarnings: [String]
    public let reconciledOnStartup: Int
    public let quotaLimitTokens: UInt64
    public let activeReservedTokens: UInt64
    public let activeReservations: Int
    public let eventCursor: UInt64

    public init(
        pid: UInt32,
        uptimeMs: UInt64,
        runtimeVersion: String,
        contractVersion: String,
        isSimulated: Bool,
        idleInferenceCalls: UInt64,
        providerId: String,
        providerStatus: String,
        providerTotalRequests: UInt64,
        emergencyStopped: Bool,
        acceptingJobs: Bool,
        activeExecutions: Int,
        queuedExecutions: Int,
        maxConcurrentJobs: Int,
        queueCapacity: Int,
        persistenceStatus: String,
        persistenceMode: String,
        persistenceWarnings: [String],
        reconciledOnStartup: Int,
        quotaLimitTokens: UInt64,
        activeReservedTokens: UInt64,
        activeReservations: Int,
        eventCursor: UInt64
    ) {
        self.pid = pid
        self.uptimeMs = uptimeMs
        self.runtimeVersion = runtimeVersion
        self.contractVersion = contractVersion
        self.isSimulated = isSimulated
        self.idleInferenceCalls = idleInferenceCalls
        self.providerId = providerId
        self.providerStatus = providerStatus
        self.providerTotalRequests = providerTotalRequests
        self.emergencyStopped = emergencyStopped
        self.acceptingJobs = acceptingJobs
        self.activeExecutions = activeExecutions
        self.queuedExecutions = queuedExecutions
        self.maxConcurrentJobs = maxConcurrentJobs
        self.queueCapacity = queueCapacity
        self.persistenceStatus = persistenceStatus
        self.persistenceMode = persistenceMode
        self.persistenceWarnings = persistenceWarnings
        self.reconciledOnStartup = reconciledOnStartup
        self.quotaLimitTokens = quotaLimitTokens
        self.activeReservedTokens = activeReservedTokens
        self.activeReservations = activeReservations
        self.eventCursor = eventCursor
    }

    private enum CodingKeys: String, CodingKey {
        case pid
        case uptimeMs = "uptime_ms"
        case runtimeVersion = "runtime_version"
        case contractVersion = "contract_version"
        case isSimulated = "is_simulated"
        case idleInferenceCalls = "idle_inference_calls"
        case providerId = "provider_id"
        case providerStatus = "provider_status"
        case providerTotalRequests = "provider_total_requests"
        case emergencyStopped = "emergency_stopped"
        case acceptingJobs = "accepting_jobs"
        case activeExecutions = "active_executions"
        case queuedExecutions = "queued_executions"
        case maxConcurrentJobs = "max_concurrent_jobs"
        case queueCapacity = "queue_capacity"
        case persistenceStatus = "persistence_status"
        case persistenceMode = "persistence_mode"
        case persistenceWarnings = "persistence_warnings"
        case reconciledOnStartup = "reconciled_on_startup"
        case quotaLimitTokens = "quota_limit_tokens"
        case activeReservedTokens = "active_reserved_tokens"
        case activeReservations = "active_reservations"
        case eventCursor = "event_cursor"
    }
}

public enum AgentAvailability: String, Sendable, Codable, Equatable {
    case created
    case active
    case paused
    case archived
    case deleted
}

public enum ExecutionStatus: String, Sendable, Codable, Equatable {
    case queued
    case running
    case waiting
    case completed
    case failed
    case cancelled
}

public enum UsageQuality: String, Sendable, Codable, Equatable {
    case simulated
    case estimated
    case reported
    case unavailable
}

public struct ModelDescriptor: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let providerId: String
    public let displayName: String
    public let supportedReasoningEfforts: [String]
    public let maxOutputTokens: UInt64
    public let defaultLatencyMs: UInt64
    public let isSimulated: Bool

    public init(
        id: String,
        providerId: String = "simulated",
        displayName: String,
        supportedReasoningEfforts: [String] = ["low"],
        maxOutputTokens: UInt64 = 1024,
        defaultLatencyMs: UInt64 = 25,
        isSimulated: Bool = true
    ) {
        self.id = id
        self.providerId = providerId
        self.displayName = displayName
        self.supportedReasoningEfforts = supportedReasoningEfforts
        self.maxOutputTokens = maxOutputTokens
        self.defaultLatencyMs = defaultLatencyMs
        self.isSimulated = isSimulated
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case providerId = "provider_id"
        case displayName = "display_name"
        case supportedReasoningEfforts = "supported_reasoning_efforts"
        case maxOutputTokens = "max_output_tokens"
        case defaultLatencyMs = "default_latency_ms"
        case isSimulated = "is_simulated"
    }
}

public struct AgentInferencePolicy: Sendable, Codable, Equatable {
    public let providerId: String
    public let modelId: String
    public let reasoningEffort: String?
    public let maxOutputTokens: UInt64
    public let timeoutMs: UInt64
    public let latencyMs: UInt64
    public let maxCallsPerRoot: UInt32
    public let maxDelegationDepth: UInt32
    public let quotaTokens: UInt64?
    public let simulatedMode: String

    public init(
        providerId: String = "simulated",
        modelId: String = "sim/economical-v1",
        reasoningEffort: String? = "low",
        maxOutputTokens: UInt64 = 1024,
        timeoutMs: UInt64 = 15_000,
        latencyMs: UInt64 = 25,
        maxCallsPerRoot: UInt32 = 6,
        maxDelegationDepth: UInt32 = 3,
        quotaTokens: UInt64? = nil,
        simulatedMode: String = "normal"
    ) {
        self.providerId = providerId
        self.modelId = modelId
        self.reasoningEffort = reasoningEffort
        self.maxOutputTokens = maxOutputTokens
        self.timeoutMs = timeoutMs
        self.latencyMs = latencyMs
        self.maxCallsPerRoot = maxCallsPerRoot
        self.maxDelegationDepth = maxDelegationDepth
        self.quotaTokens = quotaTokens
        self.simulatedMode = simulatedMode
    }

    private enum CodingKeys: String, CodingKey {
        case providerId = "provider_id"
        case modelId = "model_id"
        case reasoningEffort = "reasoning_effort"
        case maxOutputTokens = "max_output_tokens"
        case timeoutMs = "timeout_ms"
        case latencyMs = "latency_ms"
        case maxCallsPerRoot = "max_calls_per_root"
        case maxDelegationDepth = "max_delegation_depth"
        case quotaTokens = "quota_tokens"
        case simulatedMode = "simulated_mode"
    }
}

public struct WireCapabilityGrant: Sendable, Codable, Equatable {
    public let capability: String
    public let resource: String
    public let revoked: Bool

    public init(capability: String, resource: String = "*", revoked: Bool = false) {
        self.capability = capability
        self.resource = resource
        self.revoked = revoked
    }
}

public struct AgentRevisionSnapshot: Sendable, Codable, Equatable, Identifiable {
    public var id: UInt64 { revision }
    public let revision: UInt64
    public let timestampMs: UInt64
    public let summary: String
    public let name: String
    public let role: String
    public let description: String
    public let instructions: String
    public let modelPolicy: String
    public let availability: String

    private enum CodingKeys: String, CodingKey {
        case revision
        case timestampMs = "timestamp_ms"
        case summary
        case name
        case role
        case description
        case instructions
        case modelPolicy = "model_policy"
        case availability
    }
}

public struct AgentSummary: Sendable, Codable, Equatable {
    public let id: String
    public let name: String
    public let role: String
    public let description: String
    public let workspaceId: String
    public let availability: AgentAvailability
    public let revision: UInt64
    public let instructions: String
    public let modelPolicy: String
    public let inferencePolicy: AgentInferencePolicy
    public let capabilities: [String]
    public let permissions: [WireCapabilityGrant]
    public let knowledgeIds: [String]
    public let isOrchestrator: Bool
    public let createdAtMs: UInt64
    public let updatedAtMs: UInt64

    public init(
        id: String,
        name: String,
        role: String,
        description: String = "",
        workspaceId: String,
        availability: AgentAvailability,
        revision: UInt64,
        instructions: String = "",
        modelPolicy: String = "mock/economical",
        inferencePolicy: AgentInferencePolicy? = nil,
        capabilities: [String] = [],
        permissions: [WireCapabilityGrant] = [],
        knowledgeIds: [String] = [],
        isOrchestrator: Bool = false,
        createdAtMs: UInt64 = 0,
        updatedAtMs: UInt64 = 0
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.description = description
        self.workspaceId = workspaceId
        self.availability = availability
        self.revision = revision
        self.instructions = instructions
        self.modelPolicy = modelPolicy
        self.inferencePolicy = inferencePolicy ?? AgentInferencePolicy(modelId: modelPolicy)
        self.capabilities = capabilities
        self.permissions = permissions
        self.knowledgeIds = knowledgeIds
        self.isOrchestrator = isOrchestrator
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.role = try container.decode(String.self, forKey: .role)
        self.description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.workspaceId = try container.decode(String.self, forKey: .workspaceId)
        self.availability = try container.decode(AgentAvailability.self, forKey: .availability)
        self.revision = try container.decode(UInt64.self, forKey: .revision)
        self.instructions = try container.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        let mp = try container.decodeIfPresent(String.self, forKey: .modelPolicy) ?? "mock/economical"
        self.modelPolicy = mp
        self.inferencePolicy = try container.decodeIfPresent(AgentInferencePolicy.self, forKey: .inferencePolicy)
            ?? AgentInferencePolicy(modelId: mp)
        self.capabilities = try container.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        self.permissions = try container.decodeIfPresent([WireCapabilityGrant].self, forKey: .permissions) ?? []
        self.knowledgeIds = try container.decodeIfPresent([String].self, forKey: .knowledgeIds) ?? []
        self.isOrchestrator = try container.decodeIfPresent(Bool.self, forKey: .isOrchestrator) ?? false
        self.createdAtMs = try container.decodeIfPresent(UInt64.self, forKey: .createdAtMs) ?? 0
        self.updatedAtMs = try container.decodeIfPresent(UInt64.self, forKey: .updatedAtMs) ?? 0
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case role
        case description
        case workspaceId = "workspace_id"
        case availability
        case revision
        case instructions
        case modelPolicy = "model_policy"
        case inferencePolicy = "inference_policy"
        case capabilities
        case permissions
        case knowledgeIds = "knowledge_ids"
        case isOrchestrator = "is_orchestrator"
        case createdAtMs = "created_at_ms"
        case updatedAtMs = "updated_at_ms"
    }
}

public struct GraphEdge: Sendable, Codable, Equatable {
    public let fromAgentId: String
    public let toAgentId: String
    public let allowDelegation: Bool
    public let allowContextSharing: Bool
    public let requireApproval: Bool
    public let maxDepth: UInt32
    public let enabled: Bool

    public init(
        fromAgentId: String,
        toAgentId: String,
        allowDelegation: Bool,
        allowContextSharing: Bool = true,
        requireApproval: Bool = false,
        maxDepth: UInt32,
        enabled: Bool
    ) {
        self.fromAgentId = fromAgentId
        self.toAgentId = toAgentId
        self.allowDelegation = allowDelegation
        self.allowContextSharing = allowContextSharing
        self.requireApproval = requireApproval
        self.maxDepth = maxDepth
        self.enabled = enabled
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.fromAgentId = try c.decode(String.self, forKey: .fromAgentId)
        self.toAgentId = try c.decode(String.self, forKey: .toAgentId)
        self.allowDelegation = try c.decode(Bool.self, forKey: .allowDelegation)
        self.allowContextSharing = try c.decodeIfPresent(Bool.self, forKey: .allowContextSharing) ?? true
        self.requireApproval = try c.decodeIfPresent(Bool.self, forKey: .requireApproval) ?? false
        self.maxDepth = try c.decode(UInt32.self, forKey: .maxDepth)
        self.enabled = try c.decode(Bool.self, forKey: .enabled)
    }

    private enum CodingKeys: String, CodingKey {
        case fromAgentId = "from_agent_id"
        case toAgentId = "to_agent_id"
        case allowDelegation = "allow_delegation"
        case allowContextSharing = "allow_context_sharing"
        case requireApproval = "require_approval"
        case maxDepth = "max_depth"
        case enabled
    }
}

public struct NodePosition: Sendable, Codable, Equatable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct ErrorEnvelope: Sendable, Codable, Equatable {
    public let code: String
    public let message: String
    public let retryable: Bool

    public init(code: String, message: String, retryable: Bool) {
        self.code = code
        self.message = message
        self.retryable = retryable
    }

    private enum CodingKeys: String, CodingKey {
        case code
        case message
        case retryable
    }
}

public enum KnowledgeScope: String, Sendable, Codable, Equatable, CaseIterable {
    case global
    case workspace
    case agent
}

public enum SourceAuthority: String, Sendable, Codable, Equatable, CaseIterable {
    case owner
    case agentObservation = "agent_observation"
}

public struct KnowledgeDocument: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let content: String
    public let useAsMemory: Bool
    public let scope: KnowledgeScope
    public let ownerId: String
    public let workspaceId: String?
    public let agentId: String?
    public let sourceAuthority: SourceAuthority
    public let revision: UInt64
    public let createdAtMs: UInt64

    public init(
        id: String,
        title: String,
        content: String,
        useAsMemory: Bool = false,
        scope: KnowledgeScope,
        ownerId: String? = nil,
        workspaceId: String? = nil,
        agentId: String? = nil,
        sourceAuthority: SourceAuthority = .owner,
        revision: UInt64 = 1,
        createdAtMs: UInt64 = 0
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.useAsMemory = useAsMemory
        self.scope = scope
        self.ownerId = ownerId ?? workspaceId ?? agentId ?? "owner"
        self.workspaceId = workspaceId ?? (scope == .workspace ? self.ownerId : nil)
        self.agentId = agentId ?? (scope == .agent ? self.ownerId : nil)
        self.sourceAuthority = sourceAuthority
        self.revision = revision
        self.createdAtMs = createdAtMs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.useAsMemory = try c.decodeIfPresent(Bool.self, forKey: .useAsMemory) ?? false
        self.content = try c.decode(String.self, forKey: .content)
        self.scope = try c.decode(KnowledgeScope.self, forKey: .scope)
        let ws = try c.decodeIfPresent(String.self, forKey: .workspaceId)
        let ag = try c.decodeIfPresent(String.self, forKey: .agentId)
        let owner = try c.decodeIfPresent(String.self, forKey: .ownerId) ?? ws ?? ag ?? "owner"
        self.ownerId = owner
        self.workspaceId = ws ?? (self.scope == .workspace ? owner : nil)
        self.agentId = ag ?? (self.scope == .agent ? owner : nil)
        self.sourceAuthority = try c.decode(SourceAuthority.self, forKey: .sourceAuthority)
        self.revision = try c.decodeIfPresent(UInt64.self, forKey: .revision) ?? 1
        self.createdAtMs = try c.decodeIfPresent(UInt64.self, forKey: .createdAtMs) ?? 0
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case useAsMemory = "use_as_memory"
        case content
        case scope
        case ownerId = "owner_id"
        case workspaceId = "workspace_id"
        case agentId = "agent_id"
        case sourceAuthority = "source_authority"
        case revision
        case createdAtMs = "created_at_ms"
    }
}

public struct ExecutionRecord: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let rootExecutionId: String
    public let parentExecutionId: String?
    public let conversationId: String?
    public let providerId: String
    public let depth: UInt32
    public let agentId: String
    public let agentRevision: UInt64
    public let workspaceId: String
    public let prompt: String
    public let status: ExecutionStatus
    public let output: String
    public let modelId: String
    public let delegatedFrom: String?
    public let delegatedTo: String?
    public let approvalId: String?
    public let inputTokens: UInt64?
    public let outputTokens: UInt64?
    public let estimatedTokens: UInt64
    public let usageQuality: UsageQuality
    public let isSimulated: Bool
    public let retrievedKnowledgeIds: [String]
    public let routingStatus: String?
    public let delegationCandidates: [String]
    public let errorCode: String?
    public let errorMessage: String?
    public let uncertainExternalEffect: Bool
    public let reconciledAfterRestart: Bool
    public let createdAtMs: UInt64

    public init(
        id: String,
        rootExecutionId: String? = nil,
        parentExecutionId: String? = nil,
        conversationId: String? = nil,
        providerId: String = "simulated",
        depth: UInt32 = 0,
        agentId: String,
        agentRevision: UInt64 = 1,
        workspaceId: String = "ws-default",
        prompt: String,
        status: ExecutionStatus,
        output: String = "",
        modelId: String = "sim/economical-v1",
        delegatedFrom: String? = nil,
        delegatedTo: String? = nil,
        approvalId: String? = nil,
        inputTokens: UInt64? = nil,
        outputTokens: UInt64? = nil,
        estimatedTokens: UInt64 = 0,
        usageQuality: UsageQuality = .simulated,
        isSimulated: Bool = true,
        retrievedKnowledgeIds: [String] = [],
        routingStatus: String? = nil,
        delegationCandidates: [String] = [],
        errorCode: String? = nil,
        errorMessage: String? = nil,
        uncertainExternalEffect: Bool = false,
        reconciledAfterRestart: Bool = false,
        createdAtMs: UInt64 = 0
    ) {
        self.id = id
        self.rootExecutionId = rootExecutionId ?? id
        self.parentExecutionId = parentExecutionId
        self.conversationId = conversationId
        self.providerId = providerId
        self.depth = depth
        self.agentId = agentId
        self.agentRevision = agentRevision
        self.workspaceId = workspaceId
        self.prompt = prompt
        self.status = status
        self.output = output
        self.modelId = modelId
        self.delegatedFrom = delegatedFrom ?? parentExecutionId
        self.delegatedTo = delegatedTo
        self.approvalId = approvalId
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.estimatedTokens = estimatedTokens
        self.usageQuality = usageQuality
        self.isSimulated = isSimulated
        self.retrievedKnowledgeIds = retrievedKnowledgeIds
        self.routingStatus = routingStatus
        self.delegationCandidates = delegationCandidates
        self.errorCode = errorCode
        self.errorMessage = errorMessage
        self.uncertainExternalEffect = uncertainExternalEffect
        self.reconciledAfterRestart = reconciledAfterRestart
        self.createdAtMs = createdAtMs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let eid = try c.decodeIfPresent(String.self, forKey: .executionId)
            ?? c.decode(String.self, forKey: .legacyId)
        self.id = eid
        self.rootExecutionId = try c.decodeIfPresent(String.self, forKey: .rootExecutionId) ?? eid
        self.parentExecutionId = try c.decodeIfPresent(String.self, forKey: .parentExecutionId)
        self.conversationId = try c.decodeIfPresent(String.self, forKey: .conversationId)
        self.providerId = try c.decodeIfPresent(String.self, forKey: .providerId) ?? "simulated"
        self.depth = try c.decodeIfPresent(UInt32.self, forKey: .depth) ?? 0
        self.agentId = try c.decode(String.self, forKey: .agentId)
        self.agentRevision = try c.decodeIfPresent(UInt64.self, forKey: .agentRevision) ?? 1
        self.workspaceId = try c.decodeIfPresent(String.self, forKey: .workspaceId) ?? "ws-default"
        self.prompt = try c.decode(String.self, forKey: .prompt)
        self.status = try c.decode(ExecutionStatus.self, forKey: .status)
        self.output = try c.decodeIfPresent(String.self, forKey: .output) ?? ""
        self.modelId = try c.decodeIfPresent(String.self, forKey: .modelId) ?? "sim/economical-v1"
        self.delegatedFrom = try c.decodeIfPresent(String.self, forKey: .delegatedFrom) ?? self.parentExecutionId
        self.delegatedTo = try c.decodeIfPresent(String.self, forKey: .delegatedTo)
        self.approvalId = try c.decodeIfPresent(String.self, forKey: .requiresApprovalId)
            ?? c.decodeIfPresent(String.self, forKey: .legacyApprovalId)
        self.inputTokens = try c.decodeIfPresent(UInt64.self, forKey: .inputTokens)
        self.outputTokens = try c.decodeIfPresent(UInt64.self, forKey: .outputTokens)
        self.estimatedTokens = try c.decodeIfPresent(UInt64.self, forKey: .estimatedTokens) ?? 0
        self.usageQuality = try c.decodeIfPresent(UsageQuality.self, forKey: .usageQuality) ?? .simulated
        self.isSimulated = try c.decodeIfPresent(Bool.self, forKey: .isSimulated) ?? true
        self.retrievedKnowledgeIds = try c.decodeIfPresent([String].self, forKey: .retrievedKnowledgeIds) ?? []
        self.routingStatus = try c.decodeIfPresent(String.self, forKey: .routingStatus)
        self.delegationCandidates = try c.decodeIfPresent([String].self, forKey: .delegationCandidates) ?? []
        self.errorCode = try c.decodeIfPresent(String.self, forKey: .errorCode)
        self.errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        self.uncertainExternalEffect = try c.decodeIfPresent(Bool.self, forKey: .uncertainExternalEffect) ?? false
        self.reconciledAfterRestart = try c.decodeIfPresent(Bool.self, forKey: .reconciledAfterRestart) ?? false
        self.createdAtMs = try c.decodeIfPresent(UInt64.self, forKey: .createdAtMs) ?? 0
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .executionId)
        try c.encode(rootExecutionId, forKey: .rootExecutionId)
        try c.encodeIfPresent(parentExecutionId, forKey: .parentExecutionId)
        try c.encodeIfPresent(conversationId, forKey: .conversationId)
        try c.encode(providerId, forKey: .providerId)
        try c.encode(depth, forKey: .depth)
        try c.encode(agentId, forKey: .agentId)
        try c.encode(agentRevision, forKey: .agentRevision)
        try c.encode(workspaceId, forKey: .workspaceId)
        try c.encode(prompt, forKey: .prompt)
        try c.encode(status, forKey: .status)
        try c.encode(output, forKey: .output)
        try c.encode(modelId, forKey: .modelId)
        try c.encodeIfPresent(delegatedTo, forKey: .delegatedTo)
        try c.encodeIfPresent(approvalId, forKey: .requiresApprovalId)
        try c.encodeIfPresent(inputTokens, forKey: .inputTokens)
        try c.encodeIfPresent(outputTokens, forKey: .outputTokens)
        try c.encode(estimatedTokens, forKey: .estimatedTokens)
        try c.encode(usageQuality, forKey: .usageQuality)
        try c.encode(isSimulated, forKey: .isSimulated)
        try c.encode(retrievedKnowledgeIds, forKey: .retrievedKnowledgeIds)
        try c.encodeIfPresent(routingStatus, forKey: .routingStatus)
        try c.encode(delegationCandidates, forKey: .delegationCandidates)
        try c.encodeIfPresent(errorCode, forKey: .errorCode)
        try c.encodeIfPresent(errorMessage, forKey: .errorMessage)
        try c.encode(uncertainExternalEffect, forKey: .uncertainExternalEffect)
        try c.encode(reconciledAfterRestart, forKey: .reconciledAfterRestart)
        try c.encode(createdAtMs, forKey: .createdAtMs)
    }

    private enum CodingKeys: String, CodingKey {
        case executionId = "execution_id"
        case legacyId = "id"
        case rootExecutionId = "root_execution_id"
        case parentExecutionId = "parent_execution_id"
        case conversationId = "conversation_id"
        case providerId = "provider_id"
        case depth
        case agentId = "agent_id"
        case agentRevision = "agent_revision"
        case workspaceId = "workspace_id"
        case prompt
        case status
        case output
        case modelId = "model_id"
        case delegatedFrom = "delegated_from"
        case delegatedTo = "delegated_to"
        case requiresApprovalId = "requires_approval_id"
        case legacyApprovalId = "approval_id"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case estimatedTokens = "estimated_tokens"
        case usageQuality = "usage_quality"
        case isSimulated = "is_simulated"
        case retrievedKnowledgeIds = "retrieved_knowledge_ids"
        case routingStatus = "routing_status"
        case delegationCandidates = "delegation_candidates"
        case errorCode = "error_code"
        case errorMessage = "error_message"
        case uncertainExternalEffect = "uncertain_external_effect"
        case reconciledAfterRestart = "reconciled_after_restart"
        case createdAtMs = "created_at_ms"
    }
}

public enum ApprovalStatus: String, Sendable, Codable, Equatable {
    case pending
    case approved
    case denied
    case expired
    case cancelled
}

public struct ApprovalRequest: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let agentId: String
    public let agentRevision: UInt64
    public let executionId: String
    public let operation: String
    public let operationHash: String
    public let reason: String
    public let scope: String
    public let status: ApprovalStatus
    public let createdAtMs: UInt64
    public let expiresAtMs: UInt64

    public init(
        id: String,
        agentId: String,
        agentRevision: UInt64 = 1,
        executionId: String,
        operation: String,
        operationHash: String = "",
        reason: String,
        scope: String,
        status: ApprovalStatus,
        createdAtMs: UInt64 = 0,
        expiresAtMs: UInt64 = 0
    ) {
        self.id = id
        self.agentId = agentId
        self.agentRevision = agentRevision
        self.executionId = executionId
        self.operation = operation
        self.operationHash = operationHash
        self.reason = reason
        self.scope = scope
        self.status = status
        self.createdAtMs = createdAtMs
        self.expiresAtMs = expiresAtMs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.agentId = try c.decode(String.self, forKey: .agentId)
        self.agentRevision = try c.decodeIfPresent(UInt64.self, forKey: .agentRevision) ?? 1
        self.executionId = try c.decode(String.self, forKey: .executionId)
        self.operation = try c.decode(String.self, forKey: .operation)
        self.operationHash = try c.decodeIfPresent(String.self, forKey: .operationHash) ?? ""
        self.reason = try c.decode(String.self, forKey: .reason)
        self.scope = try c.decode(String.self, forKey: .scope)
        self.status = try c.decode(ApprovalStatus.self, forKey: .status)
        self.createdAtMs = try c.decodeIfPresent(UInt64.self, forKey: .createdAtMs) ?? 0
        self.expiresAtMs = try c.decodeIfPresent(UInt64.self, forKey: .expiresAtMs) ?? 0
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case agentId = "agent_id"
        case agentRevision = "agent_revision"
        case executionId = "execution_id"
        case operation
        case operationHash = "operation_hash"
        case reason
        case scope
        case status
        case createdAtMs = "created_at_ms"
        case expiresAtMs = "expires_at_ms"
    }
}

public struct AgentUsageRow: Sendable, Codable, Equatable, Identifiable {
    public var id: String { agentId }
    public let agentId: String
    public let executions: UInt64
    public let estimatedTokens: UInt64
    public let isSimulated: Bool

    public init(
        agentId: String,
        executions: UInt64,
        estimatedTokens: UInt64,
        isSimulated: Bool = true
    ) {
        self.agentId = agentId
        self.executions = executions
        self.estimatedTokens = estimatedTokens
        self.isSimulated = isSimulated
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.agentId = try c.decode(String.self, forKey: .agentId)
        self.executions = try c.decode(UInt64.self, forKey: .executions)
        self.estimatedTokens = try c.decode(UInt64.self, forKey: .estimatedTokens)
        self.isSimulated = try c.decodeIfPresent(Bool.self, forKey: .isSimulated) ?? true
    }

    private enum CodingKeys: String, CodingKey {
        case agentId = "agent_id"
        case executions
        case estimatedTokens = "estimated_tokens"
        case isSimulated = "is_simulated"
    }
}

public struct WorkspaceUsageRow: Sendable, Codable, Equatable, Identifiable {
    public var id: String { workspaceId }
    public let workspaceId: String
    public let executions: UInt64
    public let estimatedTokens: UInt64

    public init(workspaceId: String, executions: UInt64, estimatedTokens: UInt64) {
        self.workspaceId = workspaceId
        self.executions = executions
        self.estimatedTokens = estimatedTokens
    }

    private enum CodingKeys: String, CodingKey {
        case workspaceId = "workspace_id"
        case executions
        case estimatedTokens = "estimated_tokens"
    }
}

public struct UsageSummary: Sendable, Codable, Equatable {
    public let totalExecutions: UInt64
    public let totalEstimatedTokens: UInt64
    public let simulatedTokens: UInt64
    public let estimatedTokens: UInt64
    public let reportedTokens: UInt64
    public let unavailableCount: UInt64
    public let reservedTokens: UInt64
    public let quotaLimitTokens: UInt64
    public let idleInferenceCalls: UInt64
    public let isSimulated: Bool
    public let byAgent: [AgentUsageRow]
    public let byWorkspace: [WorkspaceUsageRow]

    public init(
        totalExecutions: UInt64,
        totalEstimatedTokens: UInt64,
        simulatedTokens: UInt64 = 0,
        estimatedTokens: UInt64 = 0,
        reportedTokens: UInt64 = 0,
        unavailableCount: UInt64 = 0,
        reservedTokens: UInt64 = 0,
        quotaLimitTokens: UInt64,
        idleInferenceCalls: UInt64,
        isSimulated: Bool,
        byAgent: [AgentUsageRow],
        byWorkspace: [WorkspaceUsageRow] = []
    ) {
        self.totalExecutions = totalExecutions
        self.totalEstimatedTokens = totalEstimatedTokens
        self.simulatedTokens = simulatedTokens
        self.estimatedTokens = estimatedTokens
        self.reportedTokens = reportedTokens
        self.unavailableCount = unavailableCount
        self.reservedTokens = reservedTokens
        self.quotaLimitTokens = quotaLimitTokens
        self.idleInferenceCalls = idleInferenceCalls
        self.isSimulated = isSimulated
        self.byAgent = byAgent
        self.byWorkspace = byWorkspace
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.totalExecutions = try c.decode(UInt64.self, forKey: .totalExecutions)
        self.totalEstimatedTokens = try c.decode(UInt64.self, forKey: .totalEstimatedTokens)
        self.simulatedTokens = try c.decodeIfPresent(UInt64.self, forKey: .simulatedTokens) ?? 0
        self.estimatedTokens = try c.decodeIfPresent(UInt64.self, forKey: .estimatedTokens) ?? 0
        self.reportedTokens = try c.decodeIfPresent(UInt64.self, forKey: .reportedTokens) ?? 0
        self.unavailableCount = try c.decodeIfPresent(UInt64.self, forKey: .unavailableCount) ?? 0
        self.reservedTokens = try c.decodeIfPresent(UInt64.self, forKey: .reservedTokens) ?? 0
        self.quotaLimitTokens = try c.decode(UInt64.self, forKey: .quotaLimitTokens)
        self.idleInferenceCalls = try c.decode(UInt64.self, forKey: .idleInferenceCalls)
        self.isSimulated = try c.decode(Bool.self, forKey: .isSimulated)
        self.byAgent = try c.decodeIfPresent([AgentUsageRow].self, forKey: .byAgent) ?? []
        self.byWorkspace = try c.decodeIfPresent([WorkspaceUsageRow].self, forKey: .byWorkspace) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case totalExecutions = "total_executions"
        case totalEstimatedTokens = "total_estimated_tokens"
        case simulatedTokens = "simulated_tokens"
        case estimatedTokens = "estimated_tokens"
        case reportedTokens = "reported_tokens"
        case unavailableCount = "unavailable_count"
        case reservedTokens = "reserved_tokens"
        case quotaLimitTokens = "quota_limit_tokens"
        case idleInferenceCalls = "idle_inference_calls"
        case isSimulated = "is_simulated"
        case byAgent = "by_agent"
        case byWorkspace = "by_workspace"
    }
}

public struct AuditEntry: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let timestampMs: UInt64
    public let category: String
    public let action: String
    public let actor: String
    public let target: String
    public let outcome: String
    public let detail: String

    public init(
        id: String,
        timestampMs: UInt64,
        category: String = "runtime",
        action: String,
        actor: String,
        target: String,
        outcome: String,
        detail: String
    ) {
        self.id = id
        self.timestampMs = timestampMs
        self.category = category
        self.action = action
        self.actor = actor
        self.target = target
        self.outcome = outcome
        self.detail = detail
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.timestampMs = try c.decode(UInt64.self, forKey: .timestampMs)
        self.category = try c.decodeIfPresent(String.self, forKey: .category) ?? "runtime"
        self.action = try c.decode(String.self, forKey: .action)
        self.actor = try c.decodeIfPresent(String.self, forKey: .actor) ?? "owner"
        self.target = try c.decodeIfPresent(String.self, forKey: .target) ?? ""
        self.outcome = try c.decode(String.self, forKey: .outcome)
        self.detail = try c.decode(String.self, forKey: .detail)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case timestampMs = "timestamp_ms"
        case category
        case action
        case actor
        case target
        case outcome
        case detail
    }
}

public struct EmergencyStopResult: Sendable, Codable, Equatable {
    public let stopped: Bool
    public let emergencyStopped: Bool
    public let cancelledExecutions: UInt64
    public let pausedAgents: UInt64

    public init(
        stopped: Bool = true,
        emergencyStopped: Bool = true,
        cancelledExecutions: UInt64,
        pausedAgents: UInt64
    ) {
        self.stopped = stopped
        self.emergencyStopped = emergencyStopped
        self.cancelledExecutions = cancelledExecutions
        self.pausedAgents = pausedAgents
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.stopped = try c.decodeIfPresent(Bool.self, forKey: .stopped) ?? true
        self.emergencyStopped = try c.decodeIfPresent(Bool.self, forKey: .emergencyStopped) ?? true
        self.cancelledExecutions = try c.decodeIfPresent(UInt64.self, forKey: .cancelledExecutions) ?? 0
        self.pausedAgents = try c.decodeIfPresent(UInt64.self, forKey: .pausedAgents) ?? 0
    }

    private enum CodingKeys: String, CodingKey {
        case stopped
        case emergencyStopped = "emergency_stopped"
        case cancelledExecutions = "cancelled_executions"
        case pausedAgents = "paused_agents"
    }
}

public enum ConversationStatus: String, Sendable, Codable, Equatable {
    case active
    case archived
    case deleted
}

public struct ConversationRecord: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let agentId: String
    public let workspaceId: String
    public let status: ConversationStatus
    public let createdAtMs: UInt64
    public let updatedAtMs: UInt64
    public let messageCount: Int
    public let lastMessagePreview: String

    public init(
        id: String,
        title: String,
        agentId: String,
        workspaceId: String = "ws-default",
        status: ConversationStatus = .active,
        createdAtMs: UInt64 = 0,
        updatedAtMs: UInt64 = 0,
        messageCount: Int = 0,
        lastMessagePreview: String = ""
    ) {
        self.id = id
        self.title = title
        self.agentId = agentId
        self.workspaceId = workspaceId
        self.status = status
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs
        self.messageCount = messageCount
        self.lastMessagePreview = lastMessagePreview
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case agentId = "agent_id"
        case workspaceId = "workspace_id"
        case status
        case createdAtMs = "created_at_ms"
        case updatedAtMs = "updated_at_ms"
        case messageCount = "message_count"
        case lastMessagePreview = "last_message_preview"
    }
}

public struct ConversationMessage: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let conversationId: String
    public let role: String
    public let agentId: String
    public let content: String
    public let executionId: String?
    public let modelId: String?
    public let providerId: String?
    public let status: String
    public let usageQuality: UsageQuality?
    public let estimatedTokens: UInt64
    public let isSimulated: Bool
    public let createdAtMs: UInt64

    public init(
        id: String,
        conversationId: String,
        role: String,
        agentId: String,
        content: String,
        executionId: String? = nil,
        modelId: String? = nil,
        providerId: String? = nil,
        status: String = "complete",
        usageQuality: UsageQuality? = nil,
        estimatedTokens: UInt64 = 0,
        isSimulated: Bool = true,
        createdAtMs: UInt64 = 0
    ) {
        self.id = id
        self.conversationId = conversationId
        self.role = role
        self.agentId = agentId
        self.content = content
        self.executionId = executionId
        self.modelId = modelId
        self.providerId = providerId
        self.status = status
        self.usageQuality = usageQuality
        self.estimatedTokens = estimatedTokens
        self.isSimulated = isSimulated
        self.createdAtMs = createdAtMs
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case conversationId = "conversation_id"
        case role
        case agentId = "agent_id"
        case content
        case executionId = "execution_id"
        case modelId = "model_id"
        case providerId = "provider_id"
        case status
        case usageQuality = "usage_quality"
        case estimatedTokens = "estimated_tokens"
        case isSimulated = "is_simulated"
        case createdAtMs = "created_at_ms"
    }
}

public struct ConversationDetail: Sendable, Codable, Equatable {
    public let conversation: ConversationRecord
    public let messages: [ConversationMessage]
    public let executions: [ExecutionRecord]

    public init(
        conversation: ConversationRecord,
        messages: [ConversationMessage],
        executions: [ExecutionRecord]
    ) {
        self.conversation = conversation
        self.messages = messages
        self.executions = executions
    }
}

public struct ProviderDescriptor: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let isSimulated: Bool
    public let enabled: Bool
    public let status: String
    public let authState: String
    public let disabledReason: String?
    public let supportsStreaming: Bool
    public let vaultBackend: String
    public let models: [ModelDescriptor]
    // TEMPORARY TESTING CAP: provider-level lowest-model cap status
    public let lowestModelCapEnabled: Bool
    public let cappedModelId: String?
    public let availabilityCategory: String
    public let inferenceEligible: Bool
    public let verificationState: String
    public let lastAuthError: String?
    public let limitations: [String]
    public let accountLabel: String?

    public init(
        id: String,
        displayName: String,
        isSimulated: Bool,
        enabled: Bool,
        status: String,
        authState: String,
        disabledReason: String? = nil,
        supportsStreaming: Bool = true,
        vaultBackend: String = "null_gated_vault_pending_exp005",
        models: [ModelDescriptor] = [],
        lowestModelCapEnabled: Bool = false,
        cappedModelId: String? = nil,
        availabilityCategory: String? = nil,
        inferenceEligible: Bool? = nil,
        verificationState: String? = nil,
        lastAuthError: String? = nil,
        limitations: [String] = [],
        accountLabel: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.isSimulated = isSimulated
        self.enabled = enabled
        self.status = status
        self.authState = authState
        self.disabledReason = disabledReason
        self.supportsStreaming = supportsStreaming
        self.vaultBackend = vaultBackend
        self.models = models
        self.lowestModelCapEnabled = lowestModelCapEnabled
        self.cappedModelId = cappedModelId
        self.availabilityCategory = availabilityCategory ?? (
            isSimulated ? "development_simulation" : (!enabled ? "disabled_gated" : (authState == "authorized" ? "connected" : "available"))
        )
        self.inferenceEligible = inferenceEligible ?? (
            isSimulated ? (enabled && status.contains("online")) : (enabled && authState == "authorized" && (verificationState == nil || verificationState == "verified"))
        )
        self.verificationState = verificationState ?? (isSimulated ? "not_applicable" : "unverified")
        self.lastAuthError = lastAuthError
        self.limitations = limitations
        self.accountLabel = accountLabel
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let displayName = try c.decode(String.self, forKey: .displayName)
        let isSimulated = try c.decode(Bool.self, forKey: .isSimulated)
        let enabled = try c.decode(Bool.self, forKey: .enabled)
        let status = try c.decode(String.self, forKey: .status)
        let authState = try c.decode(String.self, forKey: .authState)
        let disabledReason = try c.decodeIfPresent(String.self, forKey: .disabledReason)
        let supportsStreaming = try c.decodeIfPresent(Bool.self, forKey: .supportsStreaming) ?? true
        let vaultBackend = try c.decodeIfPresent(String.self, forKey: .vaultBackend) ?? "null_gated_vault_pending_exp005"
        let models = try c.decodeIfPresent([ModelDescriptor].self, forKey: .models) ?? []
        let lowestModelCapEnabled = try c.decodeIfPresent(Bool.self, forKey: .lowestModelCapEnabled) ?? false
        let cappedModelId = try c.decodeIfPresent(String.self, forKey: .cappedModelId)
        let availabilityCategory = try c.decodeIfPresent(String.self, forKey: .availabilityCategory)
        let inferenceEligible = try c.decodeIfPresent(Bool.self, forKey: .inferenceEligible)
        let verificationState = try c.decodeIfPresent(String.self, forKey: .verificationState)
        let lastAuthError = try c.decodeIfPresent(String.self, forKey: .lastAuthError)
        let limitations = try c.decodeIfPresent([String].self, forKey: .limitations) ?? []
        let accountLabel = try c.decodeIfPresent(String.self, forKey: .accountLabel)

        self.init(
            id: id,
            displayName: displayName,
            isSimulated: isSimulated,
            enabled: enabled,
            status: status,
            authState: authState,
            disabledReason: disabledReason,
            supportsStreaming: supportsStreaming,
            vaultBackend: vaultBackend,
            models: models,
            lowestModelCapEnabled: lowestModelCapEnabled,
            cappedModelId: cappedModelId,
            availabilityCategory: availabilityCategory,
            inferenceEligible: inferenceEligible,
            verificationState: verificationState,
            lastAuthError: lastAuthError,
            limitations: limitations,
            accountLabel: accountLabel
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
        case isSimulated = "is_simulated"
        case enabled
        case status
        case authState = "auth_state"
        case disabledReason = "disabled_reason"
        case supportsStreaming = "supports_streaming"
        case vaultBackend = "vault_backend"
        case models
        case lowestModelCapEnabled = "lowest_model_cap_enabled"
        case cappedModelId = "capped_model_id"
        case availabilityCategory = "availability_category"
        case inferenceEligible = "inference_eligible"
        case verificationState = "verification_state"
        case lastAuthError = "last_auth_error"
        case limitations
        case accountLabel = "account_label"
    }
}

public struct OAuthStartResponse: Sendable, Codable, Equatable {
    public let authorizeURL: String
    public let redirectURI: String
    public let state: String
    public let expiresInSecs: UInt64

    public init(authorizeURL: String, redirectURI: String, state: String, expiresInSecs: UInt64) {
        self.authorizeURL = authorizeURL
        self.redirectURI = redirectURI
        self.state = state
        self.expiresInSecs = expiresInSecs
    }

    private enum CodingKeys: String, CodingKey {
        case authorizeURL = "authorize_url"
        case redirectURI = "redirect_uri"
        case state
        case expiresInSecs = "expires_in_secs"
    }
}

public struct OAuthCancelResponse: Sendable, Codable, Equatable {
    public let providerID: String
    public let cancelled: Bool
    public let authState: String

    public init(providerID: String, cancelled: Bool, authState: String) {
        self.providerID = providerID
        self.cancelled = cancelled
        self.authState = authState
    }

    private enum CodingKeys: String, CodingKey {
        case providerID = "provider_id"
        case cancelled
        case authState = "auth_state"
    }
}

public struct RefreshModelsResponse: Sendable, Codable, Equatable {
    public let providerID: String
    public let models: [ModelDescriptor]
    public let inferenceEligible: Bool?
    public let verificationState: String?

    public init(
        providerID: String,
        models: [ModelDescriptor],
        inferenceEligible: Bool? = nil,
        verificationState: String? = nil
    ) {
        self.providerID = providerID
        self.models = models
        self.inferenceEligible = inferenceEligible
        self.verificationState = verificationState
    }

    private enum CodingKeys: String, CodingKey {
        case providerID = "provider_id"
        case models
        case inferenceEligible = "inference_eligible"
        case verificationState = "verification_state"
    }
}

public struct WorkspaceSummary: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let description: String
    public let agentCount: Int
    public let conversationCount: Int
    public let knowledgeCount: Int
    public let isDefault: Bool
    public let createdAtMs: UInt64
    public let updatedAtMs: UInt64

    public init(
        id: String,
        name: String,
        description: String = "",
        agentCount: Int = 0,
        conversationCount: Int = 0,
        knowledgeCount: Int = 0,
        isDefault: Bool = false,
        createdAtMs: UInt64 = 0,
        updatedAtMs: UInt64 = 0
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.agentCount = agentCount
        self.conversationCount = conversationCount
        self.knowledgeCount = knowledgeCount
        self.isDefault = isDefault
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case description
        case agentCount = "agent_count"
        case conversationCount = "conversation_count"
        case knowledgeCount = "knowledge_count"
        case isDefault = "is_default"
        case createdAtMs = "created_at_ms"
        case updatedAtMs = "updated_at_ms"
    }
}

public struct WorkspacesResponse: Sendable, Codable, Equatable {
    public let workspaces: [WorkspaceSummary]
    public let defaultWorkspaceId: String
    public let hasExistingData: Bool

    public init(
        workspaces: [WorkspaceSummary],
        defaultWorkspaceId: String,
        hasExistingData: Bool
    ) {
        self.workspaces = workspaces
        self.defaultWorkspaceId = defaultWorkspaceId
        self.hasExistingData = hasExistingData
    }

    private enum CodingKeys: String, CodingKey {
        case workspaces
        case defaultWorkspaceId = "default_workspace_id"
        case hasExistingData = "has_existing_data"
    }
}

public struct BackupReport: Sendable, Codable, Equatable {
    public let path: String
    public let bytes: UInt64
    public let integrityOK: Bool
    public let createdAtMs: UInt64

    public init(path: String, bytes: UInt64, integrityOK: Bool, createdAtMs: UInt64) {
        self.path = path
        self.bytes = bytes
        self.integrityOK = integrityOK
        self.createdAtMs = createdAtMs
    }

    private enum CodingKeys: String, CodingKey {
        case path
        case bytes
        case integrityOK = "integrity_ok"
        case createdAtMs = "created_at_ms"
    }
}
