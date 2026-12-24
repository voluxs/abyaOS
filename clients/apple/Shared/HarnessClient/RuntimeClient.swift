import Foundation
import HarnessContracts

public enum RuntimeConnectionState: String, Sendable, Equatable {
    case disconnected
    case connecting
    case connected
    case reconnecting
}

public enum RuntimeClientError: Error, Sendable, Equatable {
    case invalidInput(String)
    case revisionConflict(expected: UInt64, actual: UInt64)
    case selfLoopNotAllowed
    case invalidMaxDepth
    case notFound(String)
    case unauthorized
    case cursorExpired
    case emergencyStopped
    case quotaExhausted(String)
    case queueFull
    case forbidden(String)
    case transport(String)
}

public protocol RuntimeClientProtocol: Sendable {
    func health() async throws -> RuntimeHealth
    func diagnostics() async throws -> RuntimeDiagnostics?
    func listProviders() async throws -> [ProviderDescriptor]
    func startProviderOAuth(providerId: String) async throws -> OAuthStartResponse
    func cancelProviderOAuth(providerId: String) async throws -> OAuthCancelResponse
    func refreshProviderModels(providerId: String) async throws -> [ModelDescriptor]
    func revokeProviderCredentials(providerId: String) async throws
    // TEMPORARY TESTING CAP: toggle provider-level lowest-model cap
    func updateProviderSettings(providerId: String, lowestModelCapEnabled: Bool) async throws -> ProviderDescriptor
    func listWorkspaces() async throws -> WorkspacesResponse
    func configureWorkspace(
        id: String,
        name: String,
        description: String?,
        setAsDefault: Bool
    ) async throws -> WorkspaceSummary
    func createRuntimeBackup() async throws -> BackupReport
    func listModels() async throws -> [ModelDescriptor]
    func setProviderState(status: String) async throws -> String

    func listConversations(agentId: String?, includeArchived: Bool) async throws -> [ConversationRecord]
    func createConversation(agentId: String, title: String?) async throws -> ConversationRecord
    func getConversation(id: String) async throws -> ConversationDetail
    func renameConversation(id: String, title: String) async throws -> ConversationRecord
    func archiveConversation(id: String) async throws -> ConversationRecord
    func restoreConversation(id: String) async throws -> ConversationRecord
    func deleteConversation(id: String) async throws
    func sendConversationMessage(
        conversationId: String,
        content: String,
        routeViaOrchestrator: Bool,
        requireApproval: Bool,
        simulateBehavior: String?
    ) async throws -> ExecutionRecord

    func listAgents() async throws -> [AgentSummary]
    func agentRevisions(id: String) async throws -> [AgentRevisionSnapshot]
    func createAgent(
        id: String,
        name: String,
        role: String,
        workspaceId: String
    ) async throws -> AgentSummary
    func updateAgent(
        id: String,
        expectedRevision: UInt64,
        name: String?,
        role: String?,
        description: String?,
        availability: AgentAvailability?,
        instructions: String?,
        modelPolicy: String?,
        inferencePolicy: AgentInferencePolicy?,
        capabilities: [String]?,
        knowledgeIds: [String]?,
        isOrchestrator: Bool?
    ) async throws -> AgentSummary
    func archiveAgent(id: String, expectedRevision: UInt64) async throws -> AgentSummary
    func restoreAgent(id: String, expectedRevision: UInt64) async throws -> AgentSummary
    func deleteAgent(id: String) async throws

    func addGraphEdge(_ edge: GraphEdge) async throws -> GraphEdge
    func updateGraphEdge(
        fromAgentId: String,
        toAgentId: String,
        enabled: Bool?,
        allowDelegation: Bool?,
        maxDepth: UInt32?
    ) async throws -> GraphEdge
    func removeGraphEdge(fromAgentId: String, toAgentId: String) async throws
    func listGraphEdges() async throws -> [GraphEdge]
    func getGraphLayout() async throws -> [String: NodePosition]
    func saveGraphLayout(_ positions: [String: NodePosition]) async throws

    func listKnowledge(scope: String?, query: String?) async throws -> [KnowledgeDocument]
    func createKnowledge(
        title: String,
        content: String,
        scope: KnowledgeScope,
        workspaceId: String?,
        agentId: String?,
        sourceAuthority: SourceAuthority
    ) async throws -> KnowledgeDocument
    func createMemory(title: String, content: String, scope: KnowledgeScope, ownerID: String) async throws -> KnowledgeDocument
    func deleteKnowledge(id: String) async throws

    func listExecutions() async throws -> [ExecutionRecord]
    func submitExecution(
        agentId: String,
        prompt: String,
        routeViaOrchestrator: Bool,
        requireApproval: Bool,
        simulateBehavior: String?
    ) async throws -> ExecutionRecord
    func cancelExecution(id: String) async throws -> ExecutionRecord

    func listApprovals() async throws -> [ApprovalRequest]
    func decideApproval(
        id: String,
        decision: String,
        expectedExecutionId: String?,
        expectedOperation: String?,
        expectedAgentRevision: UInt64?
    ) async throws -> ApprovalRequest

    func usageSummary() async throws -> UsageSummary
    func listAuditEvents() async throws -> [AuditEntry]
    func emergencyStop() async throws -> EmergencyStopResult
    func resetEmergencyStop() async throws
    func shutdownDaemon() async throws
    nonisolated func eventStream(afterCursor: UInt64) -> AsyncThrowingStream<SSEEvent, Error>
}

public extension RuntimeClientProtocol {
    func startProviderOAuth(providerId: String) async throws -> OAuthStartResponse {
        throw RuntimeClientError.forbidden("OAuth sign-in requires the live Rust runtime daemon.")
    }

    func cancelProviderOAuth(providerId: String) async throws -> OAuthCancelResponse {
        OAuthCancelResponse(providerID: providerId, cancelled: false, authState: "not_configured")
    }

    func refreshProviderModels(providerId: String) async throws -> [ModelDescriptor] {
        try await listModels()
    }

    func listWorkspaces() async throws -> WorkspacesResponse {
        WorkspacesResponse(
            workspaces: [WorkspaceSummary(id: "ws-default", name: "Personal Workspace", isDefault: true)],
            defaultWorkspaceId: "ws-default",
            hasExistingData: false
        )
    }

    func configureWorkspace(
        id: String,
        name: String,
        description: String? = nil,
        setAsDefault: Bool = true
    ) async throws -> WorkspaceSummary {
        WorkspaceSummary(id: id, name: name, description: description ?? "", isDefault: setAsDefault)
    }

    func createRuntimeBackup() async throws -> BackupReport {
        throw RuntimeClientError.forbidden("Verified SQLite backup requires the live Rust runtime daemon.")
    }

    func updateAgent(
        id: String,
        expectedRevision: UInt64,
        name: String? = nil,
        role: String? = nil,
        availability: AgentAvailability? = nil,
        instructions: String? = nil,
        modelPolicy: String? = nil,
        capabilities: [String]? = nil,
        isOrchestrator: Bool? = nil
    ) async throws -> AgentSummary {
        try await updateAgent(
            id: id,
            expectedRevision: expectedRevision,
            name: name,
            role: role,
            description: nil,
            availability: availability,
            instructions: instructions,
            modelPolicy: modelPolicy,
            inferencePolicy: nil,
            capabilities: capabilities,
            knowledgeIds: nil,
            isOrchestrator: isOrchestrator
        )
    }

    func submitExecution(
        agentId: String,
        prompt: String,
        routeViaOrchestrator: Bool = false,
        requireApproval: Bool = false
    ) async throws -> ExecutionRecord {
        try await submitExecution(
            agentId: agentId,
            prompt: prompt,
            routeViaOrchestrator: routeViaOrchestrator,
            requireApproval: requireApproval,
            simulateBehavior: nil
        )
    }

    func decideApproval(id: String, decision: String) async throws -> ApprovalRequest {
        try await decideApproval(
            id: id,
            decision: decision,
            expectedExecutionId: nil,
            expectedOperation: nil,
            expectedAgentRevision: nil
        )
    }
}

/// Deterministic in-memory mock runtime client for offline contract and client-state tests.
public actor MockRuntimeClient: RuntimeClientProtocol {
    public private(set) var connectionState: RuntimeConnectionState
    private let runtimeVersion: String
    private var agentsById: [String: AgentSummary]
    private var agentOrder: [String]
    private var edges: [GraphEdge]
    private var layout: [String: NodePosition] = [:]
    private var knowledge: [KnowledgeDocument]
    private var conversations: [ConversationRecord] = []
    private var messagesByConversation: [String: [ConversationMessage]] = [:]
    private var executions: [ExecutionRecord]
    private var approvals: [ApprovalRequest]
    private var audit: [AuditEntry]
    private var emergencyStopped: Bool = false
    private var providerStatus: String = "simulated_online"
    // TEMPORARY TESTING CAP: default live OpenAI to lowest available model
    private var providerLowestModelCaps: [String: Bool] = ["openai_siwc": true]
    private var openAIProviderOverride: ProviderDescriptor?
    private var configuredWorkspaces: [String: WorkspaceSummary] = [:]
    private var defaultWorkspaceId: String = "ws-default"
    private var nextSeq: UInt64 = 1

    public init(
        runtimeVersion: String = "0.2.0-mock",
        connectionState: RuntimeConnectionState = .connected,
        initialAgents: [AgentSummary] = [],
        initialEdges: [GraphEdge] = [],
        initialKnowledge: [KnowledgeDocument] = [],
        openAIProviderOverride: ProviderDescriptor? = nil
    ) {
        self.runtimeVersion = runtimeVersion
        self.connectionState = connectionState
        self.agentsById = Dictionary(uniqueKeysWithValues: initialAgents.map { ($0.id, $0) })
        self.agentOrder = initialAgents.map(\.id)
        self.edges = initialEdges
        self.knowledge = initialKnowledge
        self.openAIProviderOverride = openAIProviderOverride
        self.executions = []
        self.approvals = []
        self.audit = []
    }

    public func setOpenAIProviderOverride(_ descriptor: ProviderDescriptor?) {
        self.openAIProviderOverride = descriptor
    }

    public func health() async throws -> RuntimeHealth {
        RuntimeHealth(
            contractVersion: ContractVersion.v1Draft,
            status: emergencyStopped ? .degraded : .ok,
            runtimeVersion: runtimeVersion,
            isSimulated: true,
            idleInferenceCalls: 0,
            emergencyStopped: emergencyStopped,
            persistenceStatus: "in_memory",
            providerStatus: providerStatus
        )
    }

    public func diagnostics() async throws -> RuntimeDiagnostics? { nil }

    public func listProviders() async throws -> [ProviderDescriptor] {
        let simCap = providerLowestModelCaps["simulated"] ?? false
        let openaiCap = providerLowestModelCaps["openai_siwc"] ?? true
        let openAI = openAIProviderOverride ?? ProviderDescriptor(
            id: "openai_siwc",
            displayName: "OpenAI — Sign in with ChatGPT (OAuth + Responses API)",
            isSimulated: false,
            enabled: false,
            status: "disabled_gated",
            authState: "gate_blocked",
            disabledReason: "Offline mock client; connect to the local Rust runtime to authorize OpenAI.",
            lowestModelCapEnabled: openaiCap,
            cappedModelId: openaiCap ? "gpt-4.1-mini" : nil,
            availabilityCategory: "disabled_gated",
            inferenceEligible: false,
            verificationState: "unverified"
        )
        return [
            ProviderDescriptor(
                id: "simulated",
                displayName: "Simulated Local Provider (Deterministic Fixtures)",
                isSimulated: true,
                enabled: true,
                status: providerStatus,
                authState: "simulated_no_auth",
                models: try await listModels(),
                lowestModelCapEnabled: simCap,
                cappedModelId: simCap ? "sim/economical-v1" : nil,
                availabilityCategory: "development_simulation",
                inferenceEligible: providerStatus.contains("online"),
                verificationState: "not_applicable",
                limitations: ["Deterministic local simulation only; no live AI model is contacted."]
            ),
            openAI
        ]
    }

    public func updateProviderSettings(providerId: String, lowestModelCapEnabled: Bool) async throws -> ProviderDescriptor {
        guard providerId == "simulated" || providerId == "openai_siwc" else {
            throw RuntimeClientError.notFound(providerId)
        }
        providerLowestModelCaps[providerId] = lowestModelCapEnabled
        recordAudit(
            action: "inference.update_provider_settings",
            target: providerId,
            outcome: "ok",
            detail: "lowest_model_cap_enabled=\(lowestModelCapEnabled)"
        )
        guard let updated = try await listProviders().first(where: { $0.id == providerId }) else {
            throw RuntimeClientError.notFound(providerId)
        }
        return updated
    }

    public func revokeProviderCredentials(providerId: String) async throws {
        if providerId == "openai_siwc", let existing = openAIProviderOverride {
            openAIProviderOverride = ProviderDescriptor(
                id: existing.id,
                displayName: existing.displayName,
                isSimulated: false,
                enabled: existing.enabled,
                status: "revoked",
                authState: "revoked",
                disabledReason: existing.disabledReason,
                supportsStreaming: existing.supportsStreaming,
                vaultBackend: existing.vaultBackend,
                models: existing.models,
                availabilityCategory: "reconnection_required",
                inferenceEligible: false,
                verificationState: "unverified",
                lastAuthError: nil,
                limitations: existing.limitations,
                accountLabel: nil
            )
        }
        recordAudit(action: "inference.revoke_credentials", target: providerId, outcome: "ok", detail: "revoked")
    }

    public func listWorkspaces() async throws -> WorkspacesResponse {
        var ids = Set<String>([defaultWorkspaceId])
        for id in configuredWorkspaces.keys { ids.insert(id) }
        for agent in agentsById.values where agent.availability != .deleted { ids.insert(agent.workspaceId) }
        for conv in conversations where conv.status != .deleted { ids.insert(conv.workspaceId) }
        for doc in knowledge where doc.scope == .workspace {
            if let ws = doc.workspaceId { ids.insert(ws) }
        }

        let summaries: [WorkspaceSummary] = ids.sorted().map { wsId in
            let stored = configuredWorkspaces[wsId]
            let agCount = agentsById.values.filter { $0.availability != .deleted && $0.workspaceId == wsId }.count
            let convCount = conversations.filter { $0.status != .deleted && $0.workspaceId == wsId }.count
            let knowCount = knowledge.filter { $0.scope == .workspace && ($0.workspaceId == wsId || $0.ownerId == wsId) }.count
            return WorkspaceSummary(
                id: wsId,
                name: stored?.name ?? (wsId == "ws-default" ? "Personal Workspace" : wsId),
                description: stored?.description ?? "",
                agentCount: agCount,
                conversationCount: convCount,
                knowledgeCount: knowCount,
                isDefault: wsId == defaultWorkspaceId,
                createdAtMs: stored?.createdAtMs ?? 0,
                updatedAtMs: stored?.updatedAtMs ?? 0
            )
        }

        let hasExisting = agentsById.values.contains(where: { $0.availability != .deleted })
            || conversations.contains(where: { $0.status != .deleted })
            || !knowledge.isEmpty
            || !executions.isEmpty

        return WorkspacesResponse(
            workspaces: summaries,
            defaultWorkspaceId: defaultWorkspaceId,
            hasExistingData: hasExisting
        )
    }

    public func configureWorkspace(
        id: String,
        name: String,
        description: String? = nil,
        setAsDefault: Bool = true
    ) async throws -> WorkspaceSummary {
        let trimmedId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty, !trimmedName.isEmpty else {
            throw RuntimeClientError.invalidInput("workspace id and name must not be empty")
        }
        let now = currentTimeMs()
        if setAsDefault {
            defaultWorkspaceId = trimmedId
        }
        let agCount = agentsById.values.filter { $0.availability != .deleted && $0.workspaceId == trimmedId }.count
        let convCount = conversations.filter { $0.status != .deleted && $0.workspaceId == trimmedId }.count
        let knowCount = knowledge.filter { $0.scope == .workspace && ($0.workspaceId == trimmedId || $0.ownerId == trimmedId) }.count
        let summary = WorkspaceSummary(
            id: trimmedId,
            name: trimmedName,
            description: description ?? "",
            agentCount: agCount,
            conversationCount: convCount,
            knowledgeCount: knowCount,
            isDefault: trimmedId == defaultWorkspaceId,
            createdAtMs: configuredWorkspaces[trimmedId]?.createdAtMs ?? now,
            updatedAtMs: now
        )
        configuredWorkspaces[trimmedId] = summary
        recordAudit(action: "workspace.configure", target: trimmedId, outcome: "ok", detail: trimmedName)
        return summary
    }

    public func listConversations(agentId: String? = nil, includeArchived: Bool = false) async throws -> [ConversationRecord] {
        conversations.filter { conv in
            if conv.status == .deleted { return false }
            if !includeArchived && conv.status == .archived { return false }
            if let agentId, !agentId.isEmpty, conv.agentId != agentId { return false }
            return true
        }
    }

    public func createConversation(agentId: String, title: String? = nil) async throws -> ConversationRecord {
        guard let agent = agentsById[agentId] else { throw RuntimeClientError.notFound(agentId) }
        let now = currentTimeMs()
        let conv = ConversationRecord(
            id: "conv-\(nextId())",
            title: title?.isEmpty == false ? title! : "Conversation with \(agent.name)",
            agentId: agent.id,
            workspaceId: agent.workspaceId,
            status: .active,
            createdAtMs: now,
            updatedAtMs: now
        )
        conversations.insert(conv, at: 0)
        messagesByConversation[conv.id] = []
        recordAudit(action: "conversation.create", target: conv.id, outcome: "ok", detail: agent.id)
        return conv
    }

    public func getConversation(id: String) async throws -> ConversationDetail {
        guard let conv = conversations.first(where: { $0.id == id && $0.status != .deleted }) else {
            throw RuntimeClientError.notFound(id)
        }
        let msgs = messagesByConversation[id] ?? []
        let execs = executions.filter { $0.conversationId == id }
        return ConversationDetail(conversation: conv, messages: msgs, executions: execs)
    }

    public func renameConversation(id: String, title: String) async throws -> ConversationRecord {
        guard let idx = conversations.firstIndex(where: { $0.id == id }) else {
            throw RuntimeClientError.notFound(id)
        }
        let c = conversations[idx]
        let updated = ConversationRecord(
            id: c.id,
            title: title,
            agentId: c.agentId,
            workspaceId: c.workspaceId,
            status: c.status,
            createdAtMs: c.createdAtMs,
            updatedAtMs: currentTimeMs(),
            messageCount: c.messageCount,
            lastMessagePreview: c.lastMessagePreview
        )
        conversations[idx] = updated
        return updated
    }

    public func archiveConversation(id: String) async throws -> ConversationRecord {
        guard let idx = conversations.firstIndex(where: { $0.id == id }) else {
            throw RuntimeClientError.notFound(id)
        }
        let c = conversations[idx]
        let updated = ConversationRecord(
            id: c.id,
            title: c.title,
            agentId: c.agentId,
            workspaceId: c.workspaceId,
            status: .archived,
            createdAtMs: c.createdAtMs,
            updatedAtMs: currentTimeMs(),
            messageCount: c.messageCount,
            lastMessagePreview: c.lastMessagePreview
        )
        conversations[idx] = updated
        return updated
    }

    public func restoreConversation(id: String) async throws -> ConversationRecord {
        guard let idx = conversations.firstIndex(where: { $0.id == id }) else {
            throw RuntimeClientError.notFound(id)
        }
        let c = conversations[idx]
        let updated = ConversationRecord(
            id: c.id,
            title: c.title,
            agentId: c.agentId,
            workspaceId: c.workspaceId,
            status: .active,
            createdAtMs: c.createdAtMs,
            updatedAtMs: currentTimeMs(),
            messageCount: c.messageCount,
            lastMessagePreview: c.lastMessagePreview
        )
        conversations[idx] = updated
        return updated
    }

    public func deleteConversation(id: String) async throws {
        guard let idx = conversations.firstIndex(where: { $0.id == id }) else {
            throw RuntimeClientError.notFound(id)
        }
        let c = conversations[idx]
        conversations[idx] = ConversationRecord(
            id: c.id,
            title: c.title,
            agentId: c.agentId,
            workspaceId: c.workspaceId,
            status: .deleted,
            createdAtMs: c.createdAtMs,
            updatedAtMs: currentTimeMs(),
            messageCount: c.messageCount,
            lastMessagePreview: c.lastMessagePreview
        )
    }

    public func sendConversationMessage(
        conversationId: String,
        content: String,
        routeViaOrchestrator: Bool = false,
        requireApproval: Bool = false,
        simulateBehavior: String? = nil
    ) async throws -> ExecutionRecord {
        guard let idx = conversations.firstIndex(where: { $0.id == conversationId && $0.status == .active }) else {
            throw RuntimeClientError.notFound(conversationId)
        }
        let conv = conversations[idx]
        let exec = try await submitExecution(
            agentId: conv.agentId,
            prompt: content,
            routeViaOrchestrator: routeViaOrchestrator,
            requireApproval: requireApproval,
            simulateBehavior: simulateBehavior
        )
        let linked = ExecutionRecord(
            id: exec.id,
            rootExecutionId: exec.rootExecutionId,
            parentExecutionId: exec.parentExecutionId,
            conversationId: conversationId,
            providerId: exec.providerId,
            depth: exec.depth,
            agentId: exec.agentId,
            agentRevision: exec.agentRevision,
            workspaceId: exec.workspaceId,
            prompt: exec.prompt,
            status: exec.status,
            output: exec.output,
            modelId: exec.modelId,
            delegatedFrom: exec.delegatedFrom,
            delegatedTo: exec.delegatedTo,
            approvalId: exec.approvalId,
            estimatedTokens: exec.estimatedTokens,
            usageQuality: exec.usageQuality,
            isSimulated: exec.isSimulated,
            createdAtMs: exec.createdAtMs
        )
        if let eIdx = executions.firstIndex(where: { $0.id == exec.id }) {
            executions[eIdx] = linked
        }
        let now = currentTimeMs()
        let userMsg = ConversationMessage(
            id: "msg-\(nextId())",
            conversationId: conversationId,
            role: "user",
            agentId: conv.agentId,
            content: content,
            executionId: linked.id,
            status: "complete",
            createdAtMs: now
        )
        let asstMsg = ConversationMessage(
            id: "msg-\(nextId())",
            conversationId: conversationId,
            role: "assistant",
            agentId: conv.agentId,
            content: linked.output,
            executionId: linked.id,
            modelId: linked.modelId,
            providerId: linked.providerId,
            status: linked.status == .completed ? "complete" : linked.status.rawValue,
            usageQuality: linked.usageQuality,
            estimatedTokens: linked.estimatedTokens,
            isSimulated: true,
            createdAtMs: now
        )
        messagesByConversation[conversationId, default: []].append(contentsOf: [userMsg, asstMsg])
        conversations[idx] = ConversationRecord(
            id: conv.id,
            title: conv.messageCount == 0 && conv.title.hasPrefix("Conversation with ") ? String(content.prefix(48)) : conv.title,
            agentId: conv.agentId,
            workspaceId: conv.workspaceId,
            status: conv.status,
            createdAtMs: conv.createdAtMs,
            updatedAtMs: now,
            messageCount: conv.messageCount + 2,
            lastMessagePreview: String(linked.output.prefix(80))
        )
        return linked
    }

    public func listModels() async throws -> [ModelDescriptor] {
        [
            ModelDescriptor(id: "sim/economical-v1", displayName: "Simulated Economical", supportedReasoningEfforts: ["low"], maxOutputTokens: 1024),
            ModelDescriptor(id: "sim/general-v1", displayName: "Simulated General", supportedReasoningEfforts: ["low", "medium"], maxOutputTokens: 4096),
            ModelDescriptor(id: "sim/advanced-v1", displayName: "Simulated Advanced", supportedReasoningEfforts: ["low", "medium", "high"], maxOutputTokens: 8192)
        ]
    }

    public func setProviderState(status: String) async throws -> String {
        providerStatus = status.hasPrefix("simulated_") ? status : "simulated_\(status)"
        return providerStatus
    }

    public func listAgents() async throws -> [AgentSummary] {
        agentOrder.compactMap { agentsById[$0] }.filter { $0.availability != .deleted }
    }

    public func agentRevisions(id: String) async throws -> [AgentRevisionSnapshot] { [] }

    public func createAgent(
        id: String,
        name: String,
        role: String,
        workspaceId: String
    ) async throws -> AgentSummary {
        let trimmedId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else {
            throw RuntimeClientError.invalidInput("agent id must not be empty")
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw RuntimeClientError.invalidInput("agent name must not be empty")
        }
        let trimmedWorkspaceId = workspaceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWorkspaceId.isEmpty else {
            throw RuntimeClientError.invalidInput("workspace_id must not be empty")
        }
        guard agentsById[trimmedId] == nil else {
            throw RuntimeClientError.invalidInput("agent id already exists: \(trimmedId)")
        }

        let created = AgentSummary(
            id: trimmedId,
            name: trimmedName,
            role: role.trimmingCharacters(in: .whitespacesAndNewlines),
            workspaceId: trimmedWorkspaceId,
            availability: .created,
            revision: 1
        )
        agentsById[trimmedId] = created
        agentOrder.append(trimmedId)
        recordAudit(action: "agent.create", target: trimmedId, outcome: "ok", detail: "created")
        return created
    }

    public func updateAgent(
        id: String,
        expectedRevision: UInt64,
        name: String?,
        role: String?,
        description: String?,
        availability: AgentAvailability?,
        instructions: String?,
        modelPolicy: String?,
        inferencePolicy: AgentInferencePolicy?,
        capabilities: [String]?,
        knowledgeIds: [String]?,
        isOrchestrator: Bool?
    ) async throws -> AgentSummary {
        let trimmedId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else {
            throw RuntimeClientError.invalidInput("agent id must not be empty")
        }
        guard let existing = agentsById[trimmedId] else {
            throw RuntimeClientError.notFound(trimmedId)
        }
        guard existing.revision == expectedRevision else {
            throw RuntimeClientError.revisionConflict(expected: expectedRevision, actual: existing.revision)
        }

        let resolvedName: String
        if let name {
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                throw RuntimeClientError.invalidInput("agent name must not be empty")
            }
            resolvedName = trimmedName
        } else {
            resolvedName = existing.name
        }

        let updated = AgentSummary(
            id: existing.id,
            name: resolvedName,
            role: role?.trimmingCharacters(in: .whitespacesAndNewlines) ?? existing.role,
            description: description ?? existing.description,
            workspaceId: existing.workspaceId,
            availability: availability ?? existing.availability,
            revision: existing.revision + 1,
            instructions: instructions ?? existing.instructions,
            modelPolicy: modelPolicy ?? existing.modelPolicy,
            inferencePolicy: inferencePolicy ?? existing.inferencePolicy,
            capabilities: capabilities ?? existing.capabilities,
            permissions: existing.permissions,
            knowledgeIds: knowledgeIds ?? existing.knowledgeIds,
            isOrchestrator: isOrchestrator ?? existing.isOrchestrator
        )
        agentsById[trimmedId] = updated
        recordAudit(action: "agent.update", target: trimmedId, outcome: "ok", detail: "rev=\(updated.revision)")
        return updated
    }

    public func archiveAgent(id: String, expectedRevision: UInt64) async throws -> AgentSummary {
        try await updateAgent(id: id, expectedRevision: expectedRevision, availability: .archived)
    }

    public func restoreAgent(id: String, expectedRevision: UInt64) async throws -> AgentSummary {
        try await updateAgent(id: id, expectedRevision: expectedRevision, availability: .paused)
    }

    public func deleteAgent(id: String) async throws {
        guard let existing = agentsById[id] else { throw RuntimeClientError.notFound(id) }
        agentsById[id] = AgentSummary(
            id: existing.id,
            name: existing.name,
            role: existing.role,
            workspaceId: existing.workspaceId,
            availability: .deleted,
            revision: existing.revision + 1
        )
        edges.removeAll { $0.fromAgentId == id || $0.toAgentId == id }
        recordAudit(action: "agent.delete", target: id, outcome: "ok", detail: "tombstoned")
    }

    public func addGraphEdge(_ edge: GraphEdge) async throws -> GraphEdge {
        let fromId = edge.fromAgentId.trimmingCharacters(in: .whitespacesAndNewlines)
        let toId = edge.toAgentId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fromId.isEmpty, !toId.isEmpty else {
            throw RuntimeClientError.invalidInput("graph edge agent ids must not be empty")
        }
        guard fromId != toId else { throw RuntimeClientError.selfLoopNotAllowed }
        guard edge.maxDepth > 0 else { throw RuntimeClientError.invalidMaxDepth }

        let normalized = GraphEdge(
            fromAgentId: fromId,
            toAgentId: toId,
            allowDelegation: edge.allowDelegation,
            allowContextSharing: edge.allowContextSharing,
            requireApproval: edge.requireApproval,
            maxDepth: edge.maxDepth,
            enabled: edge.enabled
        )
        edges.append(normalized)
        recordAudit(action: "edge.create", target: "\(fromId)->\(toId)", outcome: "ok", detail: "max_depth=\(edge.maxDepth)")
        return normalized
    }

    public func updateGraphEdge(
        fromAgentId: String,
        toAgentId: String,
        enabled: Bool? = nil,
        allowDelegation: Bool? = nil,
        maxDepth: UInt32? = nil
    ) async throws -> GraphEdge {
        guard let index = edges.firstIndex(where: { $0.fromAgentId == fromAgentId && $0.toAgentId == toAgentId }) else {
            throw RuntimeClientError.notFound("\(fromAgentId)->\(toAgentId)")
        }
        let existing = edges[index]
        let resolvedMaxDepth = maxDepth ?? existing.maxDepth
        guard resolvedMaxDepth > 0 else { throw RuntimeClientError.invalidMaxDepth }

        let updated = GraphEdge(
            fromAgentId: existing.fromAgentId,
            toAgentId: existing.toAgentId,
            allowDelegation: allowDelegation ?? existing.allowDelegation,
            allowContextSharing: existing.allowContextSharing,
            requireApproval: existing.requireApproval,
            maxDepth: resolvedMaxDepth,
            enabled: enabled ?? existing.enabled
        )
        edges[index] = updated
        return updated
    }

    public func removeGraphEdge(fromAgentId: String, toAgentId: String) async throws {
        guard let index = edges.firstIndex(where: { $0.fromAgentId == fromAgentId && $0.toAgentId == toAgentId }) else {
            throw RuntimeClientError.notFound("\(fromAgentId)->\(toAgentId)")
        }
        edges.remove(at: index)
    }

    public func listGraphEdges() async throws -> [GraphEdge] { edges }
    public func getGraphLayout() async throws -> [String: NodePosition] { layout }
    public func saveGraphLayout(_ positions: [String: NodePosition]) async throws { layout = positions }

    public func listKnowledge(scope: String? = nil, query: String? = nil) async throws -> [KnowledgeDocument] {
        knowledge.filter { doc in
            if let scope, !scope.isEmpty, doc.scope.rawValue != scope { return false }
            if let query, !query.isEmpty {
                let q = query.lowercased()
                return doc.title.lowercased().contains(q) || doc.content.lowercased().contains(q)
            }
            return true
        }
    }

    public func createKnowledge(
        title: String,
        content: String,
        scope: KnowledgeScope,
        workspaceId: String? = nil,
        agentId: String? = nil,
        sourceAuthority: SourceAuthority = .owner
    ) async throws -> KnowledgeDocument {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw RuntimeClientError.invalidInput("knowledge title must not be empty")
        }
        let doc = KnowledgeDocument(
            id: "know-\(nextId())",
            title: trimmedTitle,
            content: content,
            scope: scope,
            workspaceId: workspaceId,
            agentId: agentId,
            sourceAuthority: sourceAuthority,
            createdAtMs: currentTimeMs()
        )
        knowledge.insert(doc, at: 0)
        recordAudit(action: "knowledge.create", target: doc.id, outcome: "ok", detail: scope.rawValue)
        return doc
    }

    public func deleteKnowledge(id: String) async throws {
        knowledge.removeAll { $0.id == id }
    }

    public func listExecutions() async throws -> [ExecutionRecord] { executions }

    public func submitExecution(
        agentId: String,
        prompt: String,
        routeViaOrchestrator: Bool = false,
        requireApproval: Bool = false,
        simulateBehavior: String? = nil
    ) async throws -> ExecutionRecord {
        if emergencyStopped { throw RuntimeClientError.emergencyStopped }
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            throw RuntimeClientError.invalidInput("prompt must not be empty")
        }
        guard let agent = agentsById[agentId] else {
            throw RuntimeClientError.notFound(agentId)
        }

        let execId = "exec-\(nextId())"
        let delegatedTo: String? = routeViaOrchestrator
            ? edges.first(where: { $0.fromAgentId == agentId && $0.enabled && $0.allowDelegation })?.toAgentId
            : nil

        if requireApproval {
            let approvalId = "appr-\(nextId())"
            let approval = ApprovalRequest(
                id: approvalId,
                agentId: agentId,
                agentRevision: agent.revision,
                executionId: execId,
                operation: "simulated_privileged_action",
                reason: "Explicit approval requested for Command prompt",
                scope: "agent:\(agentId)",
                status: .pending,
                createdAtMs: currentTimeMs()
            )
            approvals.insert(approval, at: 0)

            let waitingRecord = ExecutionRecord(
                id: execId,
                agentId: agentId,
                prompt: trimmedPrompt,
                status: .waiting,
                output: "[Simulated · Waiting Approval] Pending approval \(approvalId)",
                delegatedFrom: routeViaOrchestrator ? agentId : nil,
                delegatedTo: delegatedTo,
                approvalId: approvalId,
                estimatedTokens: UInt64(max(12, trimmedPrompt.count / 3)),
                isSimulated: true,
                createdAtMs: currentTimeMs()
            )
            executions.insert(waitingRecord, at: 0)
            recordAudit(action: "execution.submit", target: execId, outcome: "waiting_approval", detail: approvalId)
            return waitingRecord
        }

        let record = ExecutionRecord(
            id: execId,
            agentId: agentId,
            prompt: trimmedPrompt,
            status: .completed,
            output: "[Simulated · Zero Inference] \(agent.name) (\(agent.role)) acknowledged: \"\(trimmedPrompt)\"",
            delegatedFrom: routeViaOrchestrator ? agentId : nil,
            delegatedTo: delegatedTo,
            approvalId: nil,
            estimatedTokens: UInt64(max(16, trimmedPrompt.count / 2)),
            isSimulated: true,
            createdAtMs: currentTimeMs()
        )
        executions.insert(record, at: 0)
        recordAudit(action: "execution.submit", target: execId, outcome: "completed", detail: agentId)
        return record
    }

    public func cancelExecution(id: String) async throws -> ExecutionRecord {
        guard let index = executions.firstIndex(where: { $0.id == id }) else {
            throw RuntimeClientError.notFound(id)
        }
        let existing = executions[index]
        let cancelled = ExecutionRecord(
            id: existing.id,
            agentId: existing.agentId,
            prompt: existing.prompt,
            status: .cancelled,
            output: "[Simulated · Cancelled] Execution cancelled.",
            delegatedFrom: existing.delegatedFrom,
            delegatedTo: existing.delegatedTo,
            approvalId: existing.approvalId,
            estimatedTokens: existing.estimatedTokens,
            isSimulated: true,
            createdAtMs: existing.createdAtMs
        )
        executions[index] = cancelled
        recordAudit(action: "execution.cancel", target: id, outcome: "cancelled", detail: existing.agentId)
        return cancelled
    }

    public func listApprovals() async throws -> [ApprovalRequest] { approvals }

    public func decideApproval(
        id: String,
        decision: String,
        expectedExecutionId: String? = nil,
        expectedOperation: String? = nil,
        expectedAgentRevision: UInt64? = nil
    ) async throws -> ApprovalRequest {
        guard let index = approvals.firstIndex(where: { $0.id == id }) else {
            throw RuntimeClientError.notFound(id)
        }
        let existing = approvals[index]
        let newStatus: ApprovalStatus = decision == "approve" ? .approved : .denied
        let updated = ApprovalRequest(
            id: existing.id,
            agentId: existing.agentId,
            agentRevision: existing.agentRevision,
            executionId: existing.executionId,
            operation: existing.operation,
            reason: existing.reason,
            scope: existing.scope,
            status: newStatus,
            createdAtMs: existing.createdAtMs
        )
        approvals[index] = updated

        if let execIdx = executions.firstIndex(where: { $0.id == existing.executionId }) {
            let exec = executions[execIdx]
            let execStatus: ExecutionStatus = newStatus == .approved ? .completed : .cancelled
            let execOutput = newStatus == .approved
                ? "[Simulated · Approved] Completed after owner approval."
                : "[Simulated · Denied] Execution denied by owner."
            executions[execIdx] = ExecutionRecord(
                id: exec.id,
                agentId: exec.agentId,
                prompt: exec.prompt,
                status: execStatus,
                output: execOutput,
                delegatedFrom: exec.delegatedFrom,
                delegatedTo: exec.delegatedTo,
                approvalId: exec.approvalId,
                estimatedTokens: exec.estimatedTokens,
                isSimulated: true,
                createdAtMs: exec.createdAtMs
            )
        }

        recordAudit(action: "approval.decide", target: id, outcome: newStatus.rawValue, detail: existing.executionId)
        return updated
    }

    public func usageSummary() async throws -> UsageSummary {
        var countsByAgent: [String: (UInt64, UInt64)] = [:]
        var totalTokens: UInt64 = 0
        for exec in executions {
            totalTokens += exec.estimatedTokens
            let prev = countsByAgent[exec.agentId] ?? (0, 0)
            countsByAgent[exec.agentId] = (prev.0 + 1, prev.1 + exec.estimatedTokens)
        }
        let rows = countsByAgent.keys.sorted().map { agentId in
            let pair = countsByAgent[agentId] ?? (0, 0)
            return AgentUsageRow(agentId: agentId, executions: pair.0, estimatedTokens: pair.1, isSimulated: true)
        }
        return UsageSummary(
            totalExecutions: UInt64(executions.count),
            totalEstimatedTokens: totalTokens,
            simulatedTokens: totalTokens,
            quotaLimitTokens: 100_000,
            idleInferenceCalls: 0,
            isSimulated: true,
            byAgent: rows
        )
    }

    public func listAuditEvents() async throws -> [AuditEntry] { audit }

    public func emergencyStop() async throws -> EmergencyStopResult {
        emergencyStopped = true
        var cancelledCount: UInt64 = 0
        for idx in executions.indices {
            if executions[idx].status == .queued || executions[idx].status == .running || executions[idx].status == .waiting {
                let e = executions[idx]
                executions[idx] = ExecutionRecord(
                    id: e.id,
                    agentId: e.agentId,
                    prompt: e.prompt,
                    status: .cancelled,
                    output: "[Simulated · Emergency Stop]",
                    delegatedFrom: e.delegatedFrom,
                    delegatedTo: e.delegatedTo,
                    approvalId: e.approvalId,
                    estimatedTokens: e.estimatedTokens,
                    isSimulated: true,
                    createdAtMs: e.createdAtMs
                )
                cancelledCount += 1
            }
        }

        var pausedCount: UInt64 = 0
        for id in agentOrder {
            if let existing = agentsById[id], existing.availability == .active {
                agentsById[id] = AgentSummary(
                    id: existing.id,
                    name: existing.name,
                    role: existing.role,
                    workspaceId: existing.workspaceId,
                    availability: .paused,
                    revision: existing.revision + 1,
                    instructions: existing.instructions,
                    modelPolicy: existing.modelPolicy,
                    capabilities: existing.capabilities,
                    isOrchestrator: existing.isOrchestrator
                )
                pausedCount += 1
            }
        }

        recordAudit(action: "system.emergency_stop", target: "runtime", outcome: "ok", detail: "cancelled=\(cancelledCount), paused=\(pausedCount)")
        return EmergencyStopResult(cancelledExecutions: cancelledCount, pausedAgents: pausedCount)
    }

    public func resetEmergencyStop() async throws {
        emergencyStopped = false
        recordAudit(action: "system.emergency_stop_reset", target: "runtime", outcome: "ok", detail: "resumed")
    }

    public func shutdownDaemon() async throws {}

    public nonisolated func eventStream(afterCursor: UInt64) -> AsyncThrowingStream<SSEEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish()
        }
    }

    private func nextId() -> UInt64 {
        let value = nextSeq
        nextSeq += 1
        return value
    }

    private func currentTimeMs() -> UInt64 {
        UInt64(Date().timeIntervalSince1970 * 1000)
    }

    private func recordAudit(action: String, target: String, outcome: String, detail: String) {
        audit.insert(
            AuditEntry(
                id: "audit-\(nextId())",
                timestampMs: currentTimeMs(),
                action: action,
                actor: "owner",
                target: target,
                outcome: outcome,
                detail: detail
            ),
            at: 0
        )
    }
}

extension RuntimeClientProtocol {
    public func createMemory(title: String, content: String, scope: KnowledgeScope, ownerID: String) async throws -> KnowledgeDocument {
        throw RuntimeClientError.forbidden("This runtime does not support owner memory.")
    }
}
