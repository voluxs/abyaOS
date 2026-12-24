import Foundation
import HarnessContracts
import HarnessClient

public enum SimulatedFaultMode: Equatable, Sendable {
    case none
    case disconnected(String)
    case unauthorized
    case revoked
    case incompatibleContract(String)
    case failNextMessageSend(String)
    case loseNextReceiptAndDisconnect
    case loseNextReceipt
    case dropStreamMidFlight
}

/// Deterministic simulated runtime client for iOS companion development and automated tests.
///
/// Reuses `HarnessContracts` and `RuntimeClientProtocol` so an approved remote client
/// can be injected later without rewriting the iOS UI. Provides observable SSE streaming,
/// cooperative cancellation, authoritative approval expiry/binding enforcement, and
/// deterministic fault injection while guaranteeing zero idle inference.
public actor SimulatedIOSRuntimeClient: RuntimeClientProtocol {
    private let runtimeVersion: String
    private let streamChunkDelayNs: UInt64
    private let autoSeedStarter: Bool
    private var didAutoSeed: Bool = false

    private var faultMode: SimulatedFaultMode = .none
    private var agentsById: [String: AgentSummary] = [:]
    private var agentOrder: [String] = []
    private var edges: [GraphEdge] = []
    private var layout: [String: NodePosition] = [:]
    private var knowledge: [KnowledgeDocument] = []
    private var conversations: [ConversationRecord] = []
    private var messagesByConversation: [String: [ConversationMessage]] = [:]
    private var executions: [ExecutionRecord] = []
    private var approvals: [ApprovalRequest] = []
    private var audit: [AuditEntry] = []
    private var emergencyStopped: Bool = false
    private var providerStatus: String = "simulated_online"
    private var nextSeq: UInt64 = 100
    private var eventCursor: UInt64 = 0
    private var inferenceSubmissionCount: Int = 0

    private var streamTasks: [String: Task<Void, Never>] = [:]
    private var eventContinuations: [UUID: AsyncThrowingStream<SSEEvent, Error>.Continuation] = [:]

    public init(
        runtimeVersion: String = "0.4.0-ios-sim",
        streamChunkDelayNs: UInt64 = 55_000_000,
        seedStarter: Bool = false
    ) {
        self.runtimeVersion = runtimeVersion
        self.streamChunkDelayNs = streamChunkDelayNs
        self.autoSeedStarter = seedStarter
    }

    public static func makeStarter(streamChunkDelayNs: UInt64 = 55_000_000) -> SimulatedIOSRuntimeClient {
        SimulatedIOSRuntimeClient(streamChunkDelayNs: streamChunkDelayNs, seedStarter: true)
    }

    private func ensureSeededIfNeeded() {
        if autoSeedStarter && !didAutoSeed {
            didAutoSeed = true
            seedStarterFixtures()
        }
    }

    public func seedStarterFixtures() {
        guard agentOrder.isEmpty else { return }
        let now = currentTimeMs()

        let orchestrator = AgentSummary(
            id: "agent-orchestrator",
            name: "Orchestrator",
            role: "Task coordinator",
            description: "Routes multi-step personal requests to authorized specialists.",
            workspaceId: "ws-personal",
            availability: .active,
            revision: 1,
            instructions: "Coordinate tasks concisely and delegate only along enabled graph edges.",
            modelPolicy: "sim/general-v1",
            inferencePolicy: AgentInferencePolicy(modelId: "sim/general-v1", reasoningEffort: "medium"),
            capabilities: ["delegate.outbound", "knowledge.read"],
            isOrchestrator: true,
            createdAtMs: now - 86_400_000,
            updatedAtMs: now - 3_600_000
        )

        let assistant = AgentSummary(
            id: "agent-assistant",
            name: "Personal Assistant",
            role: "Daily planning & notes",
            description: "Handles everyday questions, summaries, and personal organization.",
            workspaceId: "ws-personal",
            availability: .active,
            revision: 1,
            instructions: "Respond clearly and concisely for mobile reading.",
            modelPolicy: "sim/economical-v1",
            inferencePolicy: AgentInferencePolicy(modelId: "sim/economical-v1", reasoningEffort: "low"),
            capabilities: ["knowledge.read"],
            isOrchestrator: false,
            createdAtMs: now - 86_400_000,
            updatedAtMs: now - 1_800_000
        )

        let engineer = AgentSummary(
            id: "agent-engineer",
            name: "Apple Specialist",
            role: "Native iOS & SwiftUI review",
            description: "Assists with native Apple platform architecture and accessibility.",
            workspaceId: "ws-abya",
            availability: .paused,
            revision: 1,
            instructions: "Prioritize native SwiftUI conventions, VoiceOver, and Dynamic Type.",
            modelPolicy: "sim/advanced-v1",
            inferencePolicy: AgentInferencePolicy(modelId: "sim/advanced-v1", reasoningEffort: "high"),
            capabilities: ["knowledge.read"],
            isOrchestrator: false,
            createdAtMs: now - 86_400_000,
            updatedAtMs: now - 900_000
        )

        for agent in [orchestrator, assistant, engineer] {
            agentsById[agent.id] = agent
            agentOrder.append(agent.id)
        }

        edges = [
            GraphEdge(
                fromAgentId: orchestrator.id,
                toAgentId: assistant.id,
                allowDelegation: true,
                allowContextSharing: true,
                requireApproval: false,
                maxDepth: 2,
                enabled: true
            ),
            GraphEdge(
                fromAgentId: orchestrator.id,
                toAgentId: engineer.id,
                allowDelegation: true,
                allowContextSharing: true,
                requireApproval: true,
                maxDepth: 2,
                enabled: true
            )
        ]

        let starterConvId = "conv-starter-1"
        let starterUserMsg = ConversationMessage(
            id: "msg-starter-1",
            conversationId: starterConvId,
            role: "user",
            agentId: assistant.id,
            content: "Summarize what this iOS companion build can do today.",
            status: "complete",
            isSimulated: true,
            createdAtMs: now - 600_000
        )
        let starterAssistantMsg = ConversationMessage(
            id: "msg-starter-2",
            conversationId: starterConvId,
            role: "assistant",
            agentId: assistant.id,
            content: "[Simulated] You can browse agents, run multi-turn simulated chats with live streaming and cancellation, inspect approvals and usage, and test mobile lifecycle recovery. Live Mac pairing awaits remote security review.",
            modelId: "sim/economical-v1",
            providerId: "simulated",
            status: "complete",
            usageQuality: .simulated,
            estimatedTokens: 48,
            isSimulated: true,
            createdAtMs: now - 595_000
        )
        conversations = [
            ConversationRecord(
                id: starterConvId,
                title: "iOS Companion Overview",
                agentId: assistant.id,
                workspaceId: assistant.workspaceId,
                status: .active,
                createdAtMs: now - 600_000,
                updatedAtMs: now - 595_000,
                messageCount: 2,
                lastMessagePreview: String(starterAssistantMsg.content.prefix(80))
            )
        ]
        messagesByConversation[starterConvId] = [starterUserMsg, starterAssistantMsg]

        let pendingExecId = "exec-starter-pending"
        executions = [
            ExecutionRecord(
                id: pendingExecId,
                conversationId: nil,
                agentId: orchestrator.id,
                agentRevision: orchestrator.revision,
                workspaceId: orchestrator.workspaceId,
                prompt: "Delegate iOS accessibility checklist to Apple Specialist",
                status: .waiting,
                output: "[Simulated · Waiting Approval] Pending owner approval before delegating.",
                modelId: orchestrator.modelPolicy,
                delegatedFrom: orchestrator.id,
                delegatedTo: engineer.id,
                approvalId: "appr-starter-pending",
                estimatedTokens: 32,
                usageQuality: .simulated,
                isSimulated: true,
                createdAtMs: now - 120_000
            )
        ]

        approvals = [
            ApprovalRequest(
                id: "appr-starter-pending",
                agentId: orchestrator.id,
                agentRevision: orchestrator.revision,
                executionId: pendingExecId,
                operation: "delegate.specialist_task",
                operationHash: "sha256:sim-delegate-01",
                reason: "Orchestrator requests permission to delegate accessibility review to Apple Specialist.",
                scope: "workspace:ws-abya · agent:agent-engineer",
                status: .pending,
                createdAtMs: now - 120_000,
                expiresAtMs: now + 1_800_000
            ),
            ApprovalRequest(
                id: "appr-starter-expired",
                agentId: assistant.id,
                agentRevision: assistant.revision,
                executionId: "exec-starter-old",
                operation: "knowledge.write_note",
                operationHash: "sha256:sim-expired-02",
                reason: "Expired synthetic approval fixture demonstrating non-actionable stale state.",
                scope: "workspace:ws-personal",
                status: .pending,
                createdAtMs: now - 3_600_000,
                expiresAtMs: now - 300_000
            )
        ]

        recordAudit(
            action: "ios.simulator.seeded",
            target: "simulated_runtime",
            outcome: "ok",
            detail: "Starter deterministic fixtures loaded with 0 idle inference calls"
        )
    }

    public func setFaultMode(_ mode: SimulatedFaultMode) {
        faultMode = mode
    }

    public func currentFaultMode() -> SimulatedFaultMode {
        faultMode
    }

    public func recordedInferenceSubmissionCount() -> Int {
        inferenceSubmissionCount
    }

    private func checkConnectionFault() throws {
        switch faultMode {
        case .none, .loseNextReceiptAndDisconnect, .loseNextReceipt, .failNextMessageSend, .dropStreamMidFlight:
            return
        case .disconnected(let reason):
            throw RuntimeClientError.transport(reason)
        case .unauthorized:
            throw RuntimeClientError.unauthorized
        case .revoked:
            throw RuntimeClientError.forbidden("Device access has been revoked by the host runtime.")
        case .incompatibleContract:
            return
        }
    }

    public func health() async throws -> RuntimeHealth {
        ensureSeededIfNeeded()
        try checkConnectionFault()
        let contractVersion: String
        if case .incompatibleContract(let badVersion) = faultMode {
            contractVersion = badVersion
        } else {
            contractVersion = ContractVersion.v1Draft
        }
        return RuntimeHealth(
            contractVersion: contractVersion,
            status: emergencyStopped ? .degraded : .ok,
            runtimeVersion: runtimeVersion,
            isSimulated: true,
            idleInferenceCalls: 0,
            emergencyStopped: emergencyStopped,
            activeExecutions: executions.filter { $0.status == .running }.count,
            queuedExecutions: executions.filter { $0.status == .queued || $0.status == .waiting }.count,
            maxConcurrentJobs: 4,
            queueCapacity: 16,
            persistenceStatus: "in_memory_simulated",
            providerStatus: providerStatus,
            cursor: eventCursor
        )
    }

    public func diagnostics() async throws -> RuntimeDiagnostics? {
        try checkConnectionFault()
        return nil
    }

    public func listProviders() async throws -> [ProviderDescriptor] {
        try checkConnectionFault()
        return [
            ProviderDescriptor(
                id: "simulated",
                displayName: "Simulated Local Provider (Deterministic Fixtures)",
                isSimulated: true,
                enabled: true,
                status: providerStatus,
                authState: "simulated_no_auth",
                models: try await listModels()
            ),
            ProviderDescriptor(
                id: "openai_siwc",
                displayName: "OpenAI — Sign in with ChatGPT (Host-Controlled)",
                isSimulated: false,
                enabled: false,
                status: "remote_pairing_required",
                authState: "host_managed_not_on_ios",
                disabledReason: "Provider credentials never reside on iOS. Live access requires approved encrypted Mac pairing."
            )
        ]
    }

    public func revokeProviderCredentials(providerId: String) async throws {
        try checkConnectionFault()
        recordAudit(action: "inference.revoke_credentials", target: providerId, outcome: "ok", detail: "simulated")
    }

    public func updateProviderSettings(providerId: String, lowestModelCapEnabled: Bool) async throws -> ProviderDescriptor {
        try checkConnectionFault()
        let providers = try await listProviders()
        guard let existing = providers.first(where: { $0.id == providerId }) else {
            throw RuntimeClientError.notFound(providerId)
        }
        return existing
    }

    public func listModels() async throws -> [ModelDescriptor] {
        try checkConnectionFault()
        return [
            ModelDescriptor(id: "sim/economical-v1", displayName: "Simulated Economical", supportedReasoningEfforts: ["low"], maxOutputTokens: 1024),
            ModelDescriptor(id: "sim/general-v1", displayName: "Simulated General", supportedReasoningEfforts: ["low", "medium"], maxOutputTokens: 4096),
            ModelDescriptor(id: "sim/advanced-v1", displayName: "Simulated Advanced", supportedReasoningEfforts: ["low", "medium", "high"], maxOutputTokens: 8192)
        ]
    }

    public func setProviderState(status: String) async throws -> String {
        try checkConnectionFault()
        providerStatus = status.hasPrefix("simulated_") ? status : "simulated_\(status)"
        return providerStatus
    }

    public func listConversations(agentId: String? = nil, includeArchived: Bool = false) async throws -> [ConversationRecord] {
        try checkConnectionFault()
        return conversations.filter { conv in
            if conv.status == .deleted { return false }
            if !includeArchived && conv.status == .archived { return false }
            if let agentId, !agentId.isEmpty, conv.agentId != agentId { return false }
            return true
        }
    }

    public func createConversation(agentId: String, title: String? = nil) async throws -> ConversationRecord {
        try checkConnectionFault()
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

    // One-shot suspension point for deterministic stale-response tests.
    private var beforeDetail: (@Sendable () async -> Void)?
    func delayNextDetail(_ pause: @escaping @Sendable () async -> Void) { beforeDetail = pause }

    public func getConversation(id: String) async throws -> ConversationDetail {
        try checkConnectionFault()
        guard let conv = conversations.first(where: { $0.id == id && $0.status != .deleted }) else {
            throw RuntimeClientError.notFound(id)
        }
        let pause = beforeDetail
        beforeDetail = nil
        await pause?()
        return ConversationDetail(
            conversation: conv,
            messages: messagesByConversation[id] ?? [],
            executions: executions.filter { $0.conversationId == id }
        )
    }

    public func renameConversation(id: String, title: String) async throws -> ConversationRecord {
        try checkConnectionFault()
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
        try checkConnectionFault()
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
        try checkConnectionFault()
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
        try checkConnectionFault()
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
        try submit(id: UUID(), conversationId: conversationId, content: content,
                   routeViaOrchestrator: routeViaOrchestrator, requireApproval: requireApproval,
                   simulateBehavior: simulateBehavior)
    }

    // Actor-isolated, no suspension between acceptance and recording the receipt.
    private var receipts: [UUID: ExecutionRecord] = [:]

    func receipt(_ id: UUID) throws -> ExecutionRecord? {
        try checkConnectionFault()
        return receipts[id]
    }

    func submit(id: UUID, conversationId: String, content: String,
                routeViaOrchestrator: Bool, requireApproval: Bool,
                simulateBehavior: String?) throws -> ExecutionRecord {
        try checkConnectionFault()
        if let prior = receipts[id] {
            guard prior.conversationId == conversationId, prior.prompt == content,
                  (prior.approvalId != nil) == requireApproval,
                  (prior.delegatedFrom != nil) == routeViaOrchestrator else {
                throw RuntimeClientError.invalidInput("Request identity conflict")
            }
            return prior
        }
        let accepted = try accept(conversationId: conversationId, content: content,
                                  routeViaOrchestrator: routeViaOrchestrator,
                                  requireApproval: requireApproval, simulateBehavior: simulateBehavior)
        receipts[id] = accepted
        if faultMode == .loseNextReceiptAndDisconnect {
            faultMode = .disconnected("Host unavailable")
            throw RuntimeClientError.transport("Timeout")
        }
        if faultMode == .loseNextReceipt {
            faultMode = .none
            throw RuntimeClientError.transport("Receipt timeout")
        }
        return accepted
    }

    private func accept(conversationId: String, content: String, routeViaOrchestrator: Bool,
                        requireApproval: Bool, simulateBehavior: String?) throws -> ExecutionRecord {
        try checkConnectionFault()
        if case .failNextMessageSend(let reason) = faultMode {
            faultMode = .none
            throw RuntimeClientError.transport(reason)
        }
        if emergencyStopped {
            throw RuntimeClientError.emergencyStopped
        }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RuntimeClientError.invalidInput("Message must not be empty.")
        }
        guard let convIdx = conversations.firstIndex(where: { $0.id == conversationId && $0.status == .active }) else {
            throw RuntimeClientError.notFound(conversationId)
        }
        let conv = conversations[convIdx]
        guard let agent = agentsById[conv.agentId] else {
            throw RuntimeClientError.notFound(conv.agentId)
        }

        guard agent.availability == .active else { throw RuntimeClientError.forbidden("Agent unavailable") }
        inferenceSubmissionCount += 1
        let now = currentTimeMs()
        let execId = "exec-\(nextId())"
        let estimatedTokens = UInt64(max(18, trimmed.count / 2 + 12))
        let delegatedTo: String? = routeViaOrchestrator
            ? edges.first(where: { $0.fromAgentId == agent.id && $0.enabled && $0.allowDelegation })?.toAgentId
            : nil

        let userMsg = ConversationMessage(
            id: "msg-\(nextId())",
            conversationId: conversationId,
            role: "user",
            agentId: agent.id,
            content: trimmed,
            executionId: execId,
            status: "complete",
            isSimulated: true,
            createdAtMs: now
        )
        messagesByConversation[conversationId, default: []].append(userMsg)

        if requireApproval {
            let approvalId = "appr-\(nextId())"
            let approval = ApprovalRequest(
                id: approvalId,
                agentId: agent.id,
                agentRevision: agent.revision,
                executionId: execId,
                operation: "simulated_mobile_action",
                operationHash: "sha256:sim-\(execId)",
                reason: "Owner requested approval checkpoint for: \"\(String(trimmed.prefix(64)))\"",
                scope: "workspace:\(agent.workspaceId) · agent:\(agent.id)",
                status: .pending,
                createdAtMs: now,
                expiresAtMs: now + 1_800_000
            )
            approvals.insert(approval, at: 0)

            let waitingRecord = ExecutionRecord(
                id: execId,
                conversationId: conversationId,
                agentId: agent.id,
                agentRevision: agent.revision,
                workspaceId: agent.workspaceId,
                prompt: trimmed,
                status: .waiting,
                output: "[Simulated · Waiting Approval] Pending approval \(approvalId)",
                modelId: agent.modelPolicy,
                delegatedFrom: routeViaOrchestrator ? agent.id : nil,
                delegatedTo: delegatedTo,
                approvalId: approvalId,
                estimatedTokens: estimatedTokens,
                usageQuality: .simulated,
                isSimulated: true,
                createdAtMs: now
            )
            executions.insert(waitingRecord, at: 0)

            let asstMsg = ConversationMessage(
                id: "msg-\(nextId())",
                conversationId: conversationId,
                role: "assistant",
                agentId: agent.id,
                content: waitingRecord.output,
                executionId: execId,
                modelId: agent.modelPolicy,
                providerId: "simulated",
                status: "waiting",
                usageQuality: .simulated,
                estimatedTokens: estimatedTokens,
                isSimulated: true,
                createdAtMs: now
            )
            messagesByConversation[conversationId, default: []].append(asstMsg)
            updateConversationMeta(convId: conversationId, firstPrompt: trimmed, preview: waitingRecord.output, now: now)
            recordAudit(action: "execution.submit", target: execId, outcome: "waiting_approval", detail: approvalId)
            return waitingRecord
        }

        if simulateBehavior == "stream" {
            let runningRecord = ExecutionRecord(
                id: execId,
                conversationId: conversationId,
                agentId: agent.id,
                agentRevision: agent.revision,
                workspaceId: agent.workspaceId,
                prompt: trimmed,
                status: .running,
                output: "",
                modelId: agent.modelPolicy,
                delegatedFrom: routeViaOrchestrator ? agent.id : nil,
                delegatedTo: delegatedTo,
                estimatedTokens: estimatedTokens,
                usageQuality: .simulated,
                isSimulated: true,
                retrievedKnowledgeIds: recalledIDs(for: agent),
                createdAtMs: now
            )
            executions.insert(runningRecord, at: 0)
            let asstMsgId = "msg-\(nextId())"
            let placeholderMsg = ConversationMessage(
                id: asstMsgId,
                conversationId: conversationId,
                role: "assistant",
                agentId: agent.id,
                content: "",
                executionId: execId,
                modelId: agent.modelPolicy,
                providerId: "simulated",
                status: "streaming",
                usageQuality: .simulated,
                estimatedTokens: estimatedTokens,
                isSimulated: true,
                createdAtMs: now
            )
            messagesByConversation[conversationId, default: []].append(placeholderMsg)
            updateConversationMeta(convId: conversationId, firstPrompt: trimmed, preview: "Streaming simulated response…", now: now)
            recordAudit(action: "execution.submit", target: execId, outcome: "running", detail: agent.id)

            let chunks = [
                "[Simulated] ",
                "\(agent.name) received: \"\(String(trimmed.prefix(80)))\". ",
                "Saved memories in context: \(runningRecord.retrievedKnowledgeIds.count). ",
                "with zero live provider calls."
            ]
            let shouldDropStream = (faultMode == .dropStreamMidFlight)
            if shouldDropStream {
                faultMode = .none
            }

            let delay = streamChunkDelayNs
            streamTasks[execId] = Task { [weak self] in
                guard let self else { return }
                await self.runSimulatedStream(
                    execId: execId,
                    conversationId: conversationId,
                    assistantMessageId: asstMsgId,
                    chunks: chunks,
                    delayNs: delay,
                    dropClientStreamMidFlight: shouldDropStream
                )
            }
            return runningRecord
        }

        let output = "[Simulated] \(agent.name) (\(agent.role)) acknowledged: \"\(trimmed)\""
        let completedRecord = ExecutionRecord(
            id: execId,
            conversationId: conversationId,
            agentId: agent.id,
            agentRevision: agent.revision,
            workspaceId: agent.workspaceId,
            prompt: trimmed,
            status: .completed,
            output: output,
            modelId: agent.modelPolicy,
            delegatedFrom: routeViaOrchestrator ? agent.id : nil,
            delegatedTo: delegatedTo,
            estimatedTokens: estimatedTokens,
            usageQuality: .simulated,
            isSimulated: true,
            retrievedKnowledgeIds: recalledIDs(for: agent),
            createdAtMs: now
        )
        executions.insert(completedRecord, at: 0)
        let asstMsg = ConversationMessage(
            id: "msg-\(nextId())",
            conversationId: conversationId,
            role: "assistant",
            agentId: agent.id,
            content: output,
            executionId: execId,
            modelId: agent.modelPolicy,
            providerId: "simulated",
            status: "complete",
            usageQuality: .simulated,
            estimatedTokens: estimatedTokens,
            isSimulated: true,
            createdAtMs: now
        )
        messagesByConversation[conversationId, default: []].append(asstMsg)
        updateConversationMeta(convId: conversationId, firstPrompt: trimmed, preview: output, now: now)
        recordAudit(action: "execution.submit", target: execId, outcome: "completed", detail: agent.id)
        return completedRecord
    }

    private func runSimulatedStream(
        execId: String,
        conversationId: String,
        assistantMessageId: String,
        chunks: [String],
        delayNs: UInt64,
        dropClientStreamMidFlight: Bool
    ) async {
        emitSSE(event: "execution.started", payload: ["execution_id": execId, "conversation_id": conversationId])

        var accumulated = ""
        for (idx, chunk) in chunks.enumerated() {
            if Task.isCancelled { return }
            if delayNs > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            if Task.isCancelled { return }

            if dropClientStreamMidFlight && idx == 1 {
                // Simulate network interruption on the client SSE stream while host execution continues.
                failActiveStreams(with: RuntimeClientError.transport("Simulated network drop mid-stream"))
            }

            accumulated += chunk
            updateStreamingState(
                execId: execId,
                conversationId: conversationId,
                assistantMessageId: assistantMessageId,
                content: accumulated,
                status: .running,
                messageStatus: "streaming"
            )
            emitSSE(
                event: "execution.delta",
                payload: [
                    "execution_id": execId,
                    "conversation_id": conversationId,
                    "delta": chunk,
                    "accumulated": accumulated
                ]
            )
        }

        if Task.isCancelled { return }
        updateStreamingState(
            execId: execId,
            conversationId: conversationId,
            assistantMessageId: assistantMessageId,
            content: accumulated,
            status: .completed,
            messageStatus: "complete"
        )
        streamTasks.removeValue(forKey: execId)
        emitSSE(
            event: "execution.completed",
            payload: [
                "execution_id": execId,
                "conversation_id": conversationId,
                "output": accumulated
            ]
        )
    }

    private func updateStreamingState(
        execId: String,
        conversationId: String,
        assistantMessageId: String,
        content: String,
        status: ExecutionStatus,
        messageStatus: String
    ) {
        if let eIdx = executions.firstIndex(where: { $0.id == execId }) {
            let e = executions[eIdx]
            executions[eIdx] = ExecutionRecord(
                id: e.id,
                rootExecutionId: e.rootExecutionId,
                parentExecutionId: e.parentExecutionId,
                conversationId: e.conversationId,
                providerId: e.providerId,
                depth: e.depth,
                agentId: e.agentId,
                agentRevision: e.agentRevision,
                workspaceId: e.workspaceId,
                prompt: e.prompt,
                status: status,
                output: content,
                modelId: e.modelId,
                delegatedFrom: e.delegatedFrom,
                delegatedTo: e.delegatedTo,
                approvalId: e.approvalId,
                estimatedTokens: e.estimatedTokens,
                usageQuality: e.usageQuality,
                isSimulated: true,
                retrievedKnowledgeIds: e.retrievedKnowledgeIds,
                createdAtMs: e.createdAtMs
            )
        }
        if var msgs = messagesByConversation[conversationId],
           let mIdx = msgs.firstIndex(where: { $0.id == assistantMessageId }) {
            let m = msgs[mIdx]
            msgs[mIdx] = ConversationMessage(
                id: m.id,
                conversationId: m.conversationId,
                role: m.role,
                agentId: m.agentId,
                content: content,
                executionId: m.executionId,
                modelId: m.modelId,
                providerId: m.providerId,
                status: messageStatus,
                usageQuality: m.usageQuality,
                estimatedTokens: m.estimatedTokens,
                isSimulated: true,
                createdAtMs: m.createdAtMs
            )
            messagesByConversation[conversationId] = msgs
        }
        if (status == .completed || status == .cancelled), messagesByConversation[conversationId]?.last?.id == assistantMessageId {
            updateConversationMeta(convId: conversationId, firstPrompt: nil, preview: content, now: currentTimeMs())
        }
    }

    private func updateConversationMeta(convId: String, firstPrompt: String?, preview: String, now: UInt64) {
        guard let idx = conversations.firstIndex(where: { $0.id == convId }) else { return }
        let c = conversations[idx]
        let msgsCount = messagesByConversation[convId]?.count ?? c.messageCount
        let resolvedTitle: String
        if let firstPrompt, c.messageCount == 0 && c.title.hasPrefix("Conversation with ") {
            resolvedTitle = String(firstPrompt.prefix(48))
        } else {
            resolvedTitle = c.title
        }
        conversations[idx] = ConversationRecord(
            id: c.id,
            title: resolvedTitle,
            agentId: c.agentId,
            workspaceId: c.workspaceId,
            status: c.status,
            createdAtMs: c.createdAtMs,
            updatedAtMs: now,
            messageCount: msgsCount,
            lastMessagePreview: String(preview.prefix(80))
        )
    }

    public func listAgents() async throws -> [AgentSummary] {
        ensureSeededIfNeeded()
        try checkConnectionFault()
        return agentOrder.compactMap { agentsById[$0] }.filter { $0.availability != .deleted }
    }

    public func agentRevisions(id: String) async throws -> [AgentRevisionSnapshot] {
        try checkConnectionFault()
        return []
    }

    public func createAgent(id: String, name: String, role: String, workspaceId: String) async throws -> AgentSummary {
        try checkConnectionFault()
        let trimmedId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { throw RuntimeClientError.invalidInput("agent id must not be empty") }
        guard agentsById[trimmedId] == nil else { throw RuntimeClientError.invalidInput("agent id already exists") }
        let agent = AgentSummary(id: trimmedId, name: name, role: role, workspaceId: workspaceId, availability: .created, revision: 1)
        agentsById[trimmedId] = agent
        agentOrder.append(trimmedId)
        recordAudit(action: "agent.create", target: trimmedId, outcome: "ok", detail: "created")
        return agent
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
        try checkConnectionFault()
        guard let existing = agentsById[id] else { throw RuntimeClientError.notFound(id) }
        guard existing.revision == expectedRevision else {
            throw RuntimeClientError.revisionConflict(expected: expectedRevision, actual: existing.revision)
        }
        if let modelPolicy, !["sim/general-v1", "sim/economical-v1", "sim/advanced-v1"].contains(modelPolicy) {
            throw RuntimeClientError.invalidInput("Unknown simulated model")
        }
        if let instructions, instructions.contains("\0") || instructions.utf8.count > 16384 {
            throw RuntimeClientError.invalidInput("Invalid simulated instructions")
        }
        let updated = AgentSummary(
            id: existing.id,
            name: name ?? existing.name,
            role: role ?? existing.role,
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
            isOrchestrator: isOrchestrator ?? existing.isOrchestrator,
            createdAtMs: existing.createdAtMs,
            updatedAtMs: currentTimeMs()
        )
        agentsById[id] = updated
        recordAudit(action: "agent.update", target: id, outcome: "ok", detail: "rev=\(updated.revision)")
        return updated
    }

    public func archiveAgent(id: String, expectedRevision: UInt64) async throws -> AgentSummary {
        try await updateAgent(id: id, expectedRevision: expectedRevision, availability: .archived)
    }

    public func restoreAgent(id: String, expectedRevision: UInt64) async throws -> AgentSummary {
        try await updateAgent(id: id, expectedRevision: expectedRevision, availability: .paused)
    }

    public func deleteAgent(id: String) async throws {
        try checkConnectionFault()
        guard let existing = agentsById[id] else { throw RuntimeClientError.notFound(id) }
        agentsById[id] = AgentSummary(
            id: existing.id,
            name: existing.name,
            role: existing.role,
            workspaceId: existing.workspaceId,
            availability: .deleted,
            revision: existing.revision + 1
        )
    }

    public func addGraphEdge(_ edge: GraphEdge) async throws -> GraphEdge {
        try checkConnectionFault()
        edges.append(edge)
        return edge
    }

    public func updateGraphEdge(fromAgentId: String, toAgentId: String, enabled: Bool?, allowDelegation: Bool?, maxDepth: UInt32?) async throws -> GraphEdge {
        try checkConnectionFault()
        guard let idx = edges.firstIndex(where: { $0.fromAgentId == fromAgentId && $0.toAgentId == toAgentId }) else {
            throw RuntimeClientError.notFound("\(fromAgentId)->\(toAgentId)")
        }
        let e = edges[idx]
        let updated = GraphEdge(
            fromAgentId: e.fromAgentId,
            toAgentId: e.toAgentId,
            allowDelegation: allowDelegation ?? e.allowDelegation,
            allowContextSharing: e.allowContextSharing,
            requireApproval: e.requireApproval,
            maxDepth: maxDepth ?? e.maxDepth,
            enabled: enabled ?? e.enabled
        )
        edges[idx] = updated
        return updated
    }

    public func removeGraphEdge(fromAgentId: String, toAgentId: String) async throws {
        try checkConnectionFault()
        edges.removeAll { $0.fromAgentId == fromAgentId && $0.toAgentId == toAgentId }
    }

    public func listGraphEdges() async throws -> [GraphEdge] {
        try checkConnectionFault()
        return edges
    }

    public func getGraphLayout() async throws -> [String: NodePosition] {
        try checkConnectionFault()
        return layout
    }

    public func saveGraphLayout(_ positions: [String: NodePosition]) async throws {
        try checkConnectionFault()
        layout = positions
    }

    public func listKnowledge(scope: String?, query: String?) async throws -> [KnowledgeDocument] {
        try checkConnectionFault()
        return knowledge.filter { doc in
            (scope == nil || scope == doc.scope.rawValue) &&
            (query.map { $0.isEmpty || doc.title.localizedCaseInsensitiveContains($0) || doc.content.localizedCaseInsensitiveContains($0) } ?? true)
        }
    }

    public func createKnowledge(title: String, content: String, scope: KnowledgeScope, workspaceId: String?, agentId: String?, sourceAuthority: SourceAuthority) async throws -> KnowledgeDocument {
        try checkConnectionFault()
        let doc = KnowledgeDocument(id: "know-\(nextId())", title: title, content: content, scope: scope, workspaceId: workspaceId, agentId: agentId, sourceAuthority: sourceAuthority, createdAtMs: currentTimeMs())
        knowledge.insert(doc, at: 0)
        return doc
    }

    public func createMemory(title: String, content: String, scope: KnowledgeScope, ownerID: String) async throws -> KnowledgeDocument {
        try checkConnectionFault()
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 128,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, content.utf8.count <= 1024,
              (scope == .agent && agentsById[ownerID] != nil) ||
                (scope == .workspace && agentsById.values.contains { $0.workspaceId == ownerID })
        else { throw RuntimeClientError.invalidInput("Invalid memory or scope.") }
        let item = KnowledgeDocument(id: "memory-" + UUID().uuidString, title: title, content: content,
            useAsMemory: true, scope: scope, ownerId: ownerID, sourceAuthority: .owner, createdAtMs: currentTimeMs())
        knowledge.insert(item, at: 0)
        return item
    }

    private func recalledIDs(for agent: AgentSummary) -> [String] {
        return knowledge.filter { item in
            guard item.isMemory(for: agent) else { return false }
            let resource = item.scope.rawValue + ":" + item.ownerId
            let grants = agent.permissions.filter {
                $0.capability == "knowledge.read" && ($0.resource == resource || $0.resource == "*")
            }
            return !grants.contains(where: \.revoked) &&
                (agent.capabilities.contains("knowledge.read") || !grants.isEmpty)
        }.prefix(4).map(\.id)
    }

    public func deleteKnowledge(id: String) async throws {
        try checkConnectionFault()
        knowledge.removeAll { $0.id == id }
    }

    public func listExecutions() async throws -> [ExecutionRecord] {
        try checkConnectionFault()
        return executions
    }

    public func submitExecution(
        agentId: String,
        prompt: String,
        routeViaOrchestrator: Bool = false,
        requireApproval: Bool = false,
        simulateBehavior: String? = nil
    ) async throws -> ExecutionRecord {
        try checkConnectionFault()
        if emergencyStopped { throw RuntimeClientError.emergencyStopped }
        let conv = try await createConversation(agentId: agentId, title: String(prompt.prefix(48)))
        return try await sendConversationMessage(
            conversationId: conv.id,
            content: prompt,
            routeViaOrchestrator: routeViaOrchestrator,
            requireApproval: requireApproval,
            simulateBehavior: simulateBehavior
        )
    }

    public func cancelExecution(id: String) async throws -> ExecutionRecord {
        try checkConnectionFault()
        return try cancelWork(id: id)
    }

    private func cancelWork(id: String) throws -> ExecutionRecord {
        streamTasks[id]?.cancel()
        streamTasks.removeValue(forKey: id)

        guard let idx = executions.firstIndex(where: { $0.id == id }) else {
            throw RuntimeClientError.notFound(id)
        }
        let existing = executions[idx]
        guard [.waiting, .running, .queued].contains(existing.status) else {
            throw RuntimeClientError.forbidden("Execution already finished")
        }
        if let index = approvals.firstIndex(where: { $0.executionId == id && $0.status == .pending }) {
            let a = approvals[index]
            approvals[index] = ApprovalRequest(id: a.id, agentId: a.agentId, agentRevision: a.agentRevision,
                executionId: id, operation: a.operation, operationHash: a.operationHash, reason: a.reason,
                scope: a.scope, status: .cancelled, createdAtMs: a.createdAtMs, expiresAtMs: a.expiresAtMs)
        }
        let cancelledText = existing.output.isEmpty
            ? "[Simulated · Cancelled] Execution cancelled by owner."
            : "\(existing.output)\n[Simulated · Cancelled]"
        let cancelled = ExecutionRecord(
            id: existing.id,
            rootExecutionId: existing.rootExecutionId,
            parentExecutionId: existing.parentExecutionId,
            conversationId: existing.conversationId,
            providerId: existing.providerId,
            depth: existing.depth,
            agentId: existing.agentId,
            agentRevision: existing.agentRevision,
            workspaceId: existing.workspaceId,
            prompt: existing.prompt,
            status: .cancelled,
            output: cancelledText,
            modelId: existing.modelId,
            delegatedFrom: existing.delegatedFrom,
            delegatedTo: existing.delegatedTo,
            approvalId: existing.approvalId,
            estimatedTokens: existing.estimatedTokens,
            usageQuality: existing.usageQuality,
            isSimulated: true,
            retrievedKnowledgeIds: existing.retrievedKnowledgeIds,
            createdAtMs: existing.createdAtMs
        )
        executions[idx] = cancelled

        if let convId = existing.conversationId,
           var msgs = messagesByConversation[convId],
           let mIdx = msgs.lastIndex(where: { $0.executionId == id && $0.role == "assistant" }) {
            let m = msgs[mIdx]
            msgs[mIdx] = ConversationMessage(
                id: m.id,
                conversationId: m.conversationId,
                role: m.role,
                agentId: m.agentId,
                content: cancelledText,
                executionId: m.executionId,
                modelId: m.modelId,
                providerId: m.providerId,
                status: "cancelled",
                usageQuality: m.usageQuality,
                estimatedTokens: m.estimatedTokens,
                isSimulated: true,
                createdAtMs: m.createdAtMs
            )
            messagesByConversation[convId] = msgs
            if mIdx == msgs.count - 1 {
                updateConversationMeta(convId: convId, firstPrompt: nil, preview: cancelledText, now: currentTimeMs())
            }
        }

        recordAudit(action: "execution.cancel", target: id, outcome: "cancelled", detail: existing.agentId)
        emitSSE(event: "execution.cancelled", payload: ["execution_id": id, "conversation_id": existing.conversationId ?? ""])
        return cancelled
    }

    public func listApprovals() async throws -> [ApprovalRequest] {
        try checkConnectionFault()
        return approvals
    }

    public func decideApproval(
        id: String,
        decision: String,
        expectedExecutionId: String? = nil,
        expectedOperation: String? = nil,
        expectedAgentRevision: UInt64? = nil
    ) async throws -> ApprovalRequest {
        try checkConnectionFault()
        guard let idx = approvals.firstIndex(where: { $0.id == id }) else {
            throw RuntimeClientError.notFound(id)
        }
        let existing = approvals[idx]
        guard existing.status == .pending else {
            throw RuntimeClientError.forbidden("Approval \(id) is already \(existing.status.rawValue) and cannot be decided again.")
        }
        let now = currentTimeMs()
        if existing.expiresAtMs > 0 && now >= existing.expiresAtMs {
            approvals[idx] = ApprovalRequest(
                id: existing.id,
                agentId: existing.agentId,
                agentRevision: existing.agentRevision,
                executionId: existing.executionId,
                operation: existing.operation,
                operationHash: existing.operationHash,
                reason: existing.reason,
                scope: existing.scope,
                status: .expired,
                createdAtMs: existing.createdAtMs,
                expiresAtMs: existing.expiresAtMs
            )
            throw RuntimeClientError.forbidden("Approval \(id) has expired and is no longer actionable.")
        }
        if let expectedExecutionId, expectedExecutionId != existing.executionId {
            throw RuntimeClientError.forbidden("Approval execution binding mismatch.")
        }
        if let expectedOperation, expectedOperation != existing.operation {
            throw RuntimeClientError.forbidden("Approval operation binding mismatch.")
        }
        if let expectedAgentRevision, expectedAgentRevision != existing.agentRevision {
            throw RuntimeClientError.forbidden("Approval agent revision mismatch.")
        }

        guard !emergencyStopped, ["approve", "deny"].contains(decision),
              let work = executions.first(where: { $0.id == existing.executionId }),
              work.status == .waiting, work.approvalId == id, work.agentId == existing.agentId,
              work.agentRevision == existing.agentRevision,
              agentsById[existing.agentId]?.revision == existing.agentRevision else {
            throw RuntimeClientError.forbidden("Stale approval")
        }
        let newStatus: ApprovalStatus = decision == "approve" ? .approved : .denied
        let updated = ApprovalRequest(
            id: existing.id,
            agentId: existing.agentId,
            agentRevision: existing.agentRevision,
            executionId: existing.executionId,
            operation: existing.operation,
            operationHash: existing.operationHash,
            reason: existing.reason,
            scope: existing.scope,
            status: newStatus,
            createdAtMs: existing.createdAtMs,
            expiresAtMs: existing.expiresAtMs
        )
        approvals[idx] = updated

        if let execIdx = executions.firstIndex(where: { $0.id == existing.executionId }) {
            let e = executions[execIdx]
            let newExecStatus: ExecutionStatus = newStatus == .approved ? .completed : .cancelled
            let newOutput = newStatus == .approved
                ? "[Simulated · Approved] Completed after owner approval."
                : "[Simulated · Denied] Execution denied by owner."
            executions[execIdx] = ExecutionRecord(
                id: e.id,
                rootExecutionId: e.rootExecutionId,
                parentExecutionId: e.parentExecutionId,
                conversationId: e.conversationId,
                providerId: e.providerId,
                depth: e.depth,
                agentId: e.agentId,
                agentRevision: e.agentRevision,
                workspaceId: e.workspaceId,
                prompt: e.prompt,
                status: newExecStatus,
                output: newOutput,
                modelId: e.modelId,
                delegatedFrom: e.delegatedFrom,
                delegatedTo: e.delegatedTo,
                approvalId: e.approvalId,
                estimatedTokens: e.estimatedTokens,
                usageQuality: e.usageQuality,
                isSimulated: true,
                createdAtMs: e.createdAtMs
            )
        }

        if let resolved = executions.first(where: { $0.id == existing.executionId }) {
            if let conversation = resolved.conversationId,
               let message = messagesByConversation[conversation]?.first(where: {
                   $0.role == "assistant" && $0.executionId == resolved.id
               }) {
                updateStreamingState(execId: resolved.id, conversationId: conversation,
                    assistantMessageId: message.id, content: resolved.output, status: resolved.status,
                    messageStatus: resolved.status == .completed ? "complete" : "cancelled")
            }
            emitSSE(event: "execution." + resolved.status.rawValue, payload: ["execution_id": resolved.id])
        }
        recordAudit(action: "approval.decide", target: id, outcome: newStatus.rawValue, detail: existing.executionId)
        return updated
    }

    public func usageSummary() async throws -> UsageSummary {
        try checkConnectionFault()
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

    public func listAuditEvents() async throws -> [AuditEntry] {
        try checkConnectionFault()
        return audit
    }

    public func emergencyStop() async throws -> EmergencyStopResult {
        try checkConnectionFault()
        emergencyStopped = true
        for (_, task) in streamTasks { task.cancel() }
        streamTasks.removeAll()

        var cancelledCount: UInt64 = 0
        for idx in executions.indices {
            if executions[idx].status == .queued || executions[idx].status == .running || executions[idx].status == .waiting {
                _ = try cancelWork(id: executions[idx].id)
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
                    description: existing.description,
                    workspaceId: existing.workspaceId,
                    availability: .paused,
                    revision: existing.revision + 1,
                    instructions: existing.instructions,
                    modelPolicy: existing.modelPolicy,
                    inferencePolicy: existing.inferencePolicy,
                    capabilities: existing.capabilities,
                    permissions: existing.permissions,
                    knowledgeIds: existing.knowledgeIds,
                    isOrchestrator: existing.isOrchestrator
                )
                pausedCount += 1
            }
        }
        recordAudit(action: "system.emergency_stop", target: "runtime", outcome: "ok", detail: "cancelled=\(cancelledCount), paused=\(pausedCount)")
        return EmergencyStopResult(cancelledExecutions: cancelledCount, pausedAgents: pausedCount)
    }

    public func resetEmergencyStop() async throws {
        try checkConnectionFault()
        emergencyStopped = false
        recordAudit(action: "system.emergency_stop_reset", target: "runtime", outcome: "ok", detail: "resumed")
    }

    public func shutdownDaemon() async throws {
        throw RuntimeClientError.forbidden("iOS companion cannot shut down a host runtime daemon directly.")
    }

    public nonisolated func eventStream(afterCursor: UInt64 = 0) -> AsyncThrowingStream<SSEEvent, Error> {
        let token = UUID()
        return AsyncThrowingStream { continuation in
            Task {
                await self.registerEventStream(id: token, after: afterCursor, continuation: continuation)
            }
            continuation.onTermination = { _ in
                Task {
                    await self.unregisterEventStream(id: token)
                }
            }
        }
    }

    private var replay: [SSEEvent] = []

    private func registerEventStream(id: UUID, after: UInt64, continuation: AsyncThrowingStream<SSEEvent, Error>.Continuation) {
        guard after <= eventCursor, eventCursor - after <= UInt64(replay.count) else {
            continuation.finish(throwing: RuntimeClientError.cursorExpired)
            return
        }
        for event in replay.suffix(Int(eventCursor - after)) {
            if case .terminated = continuation.yield(event) { return }
        }
        eventContinuations[id] = continuation
    }

    private func unregisterEventStream(id: UUID) {
        eventContinuations.removeValue(forKey: id)
    }

    private func emitSSE(event: String, payload: [String: String]) {
        eventCursor += 1
        let dataBytes = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        let dataString = String(decoding: dataBytes, as: UTF8.self)
        let sse = SSEEvent(id: "\(eventCursor)", event: event, data: dataString)
        replay.append(sse)
        if replay.count > 128 { replay.removeFirst() }
        for continuation in eventContinuations.values {
            continuation.yield(sse)
        }
    }

    func interruptUpdates() {
        failActiveStreams(with: RuntimeClientError.transport("Interrupted"))
    }

    var hasSubscriber: Bool { !eventContinuations.isEmpty }

    private func failActiveStreams(with error: Error) {
        let active = eventContinuations
        eventContinuations.removeAll()
        for continuation in active.values {
            continuation.finish(throwing: error)
        }
    }

    private func nextId() -> UInt64 {
        let val = nextSeq
        nextSeq += 1
        return val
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
                detail: IOSRedactor.redact(detail)
            ),
            at: 0
        )
    }
}
