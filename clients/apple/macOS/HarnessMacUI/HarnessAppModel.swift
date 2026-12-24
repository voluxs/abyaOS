import CoreGraphics
import Foundation
import HarnessClient
import HarnessContracts
import Observation
#if canImport(AppKit)
import AppKit
#endif

public enum HarnessSection: String, CaseIterable, Identifiable, Sendable {
    case command = "Command"
    case studio = "Studio"
    case knowledge = "Knowledge"
    case tasks = "Tasks"
    case approvals = "Approvals"
    case usage = "Usage"
    case audit = "Audit"
    case settings = "Settings"

    public var id: String { rawValue }

    public static var workspaceSections: [HarnessSection] {
        [.command, .studio, .knowledge]
    }

    public static var operationsSections: [HarnessSection] {
        [.tasks, .approvals, .usage, .audit, .settings]
    }

    public var systemImage: String {
        switch self {
        case .command: "bubble.left.and.bubble.right"
        case .studio: "point.3.connected.trianglepath.dotted"
        case .knowledge: "books.vertical"
        case .tasks: "checklist"
        case .approvals: "checkmark.shield"
        case .usage: "gauge.with.dots.needle.33percent"
        case .audit: "list.bullet.rectangle"
        case .settings: "gearshape"
        }
    }
}

public struct SimulatedMessage: Identifiable, Sendable, Equatable {
    public enum Sender: String, Sendable, Equatable {
        case user
        case agentSimulated
    }

    public let id: UUID
    public let agentId: String
    public let sender: Sender
    public let text: String
    public let timestamp: Date
    public let isSimulated: Bool

    public init(
        id: UUID = UUID(),
        agentId: String,
        sender: Sender,
        text: String,
        timestamp: Date = Date(),
        isSimulated: Bool = true
    ) {
        self.id = id
        self.agentId = agentId
        self.sender = sender
        self.text = text
        self.timestamp = timestamp
        self.isSimulated = isSimulated
    }
}

public struct SimulatedTaskRecord: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let agentId: String
    public let summary: String
    public let status: ExecutionStatus
    public let isSimulated: Bool

    public init(
        id: UUID = UUID(),
        agentId: String,
        summary: String,
        status: ExecutionStatus,
        isSimulated: Bool = true
    ) {
        self.id = id
        self.agentId = agentId
        self.summary = summary
        self.status = status
        self.isSimulated = isSimulated
    }
}

@MainActor
@Observable
public final class HarnessAppModel {
    public var selectedSection: HarnessSection = .command
    public var isInspectorPresented: Bool = false
    private var studioInspectorPreferredOpen: Bool = true
    public var health: RuntimeHealth?
    public var diagnostics: RuntimeDiagnostics?
    public var providers: [ProviderDescriptor] = []
    public var availableModels: [ModelDescriptor] = []
    public var agents: [AgentSummary] = []
    public var selectedAgentRevisions: [AgentRevisionSnapshot] = []
    public var edges: [GraphEdge] = []
    public var knowledgeDocuments: [KnowledgeDocument] = []
    public var conversations: [ConversationRecord] = []
    public var selectedConversationId: String?
    public var activeMessages: [ConversationMessage] = []
    public var executions: [ExecutionRecord] = []
    public var approvals: [ApprovalRequest] = []
    public var usage: UsageSummary?
    public var auditEntries: [AuditEntry] = []

    /// Incremental streaming text buffers keyed by `execution_id`, updated directly from SSE `output_fragment`.
    public var streamingBuffers: [String: String] = [:]

    public var nodePositions: [String: CGPoint] = [:]
    public var selectedAgentId: String?
    public var messages: [SimulatedMessage] = []
    public var taskRecords: [SimulatedTaskRecord] = []
    public var activeSimulatedTaskId: UUID?

    public var routeViaOrchestrator: Bool = false
    public var requireApproval: Bool = false
    public var simulateBehavior: String = "normal"

    public var isLiveDaemon: Bool = false
    public var daemonPort: UInt16?
    public var connectionState: RuntimeConnectionState = .disconnected
    public var isSigningInOpenAI: Bool = false
    public var lastBackupReport: BackupReport? = nil
    public var sseConnected: Bool = false
    public var lastEventCursor: UInt64 = 0

    public var errorBanner: String?
    public var statusMessage: String?
    public var isLoading: Bool = false

    private var client: any RuntimeClientProtocol
    private var daemonLauncher: LocalDaemonLauncher?
    private var sseTask: Task<Void, Never>?

    public init(
        client: any RuntimeClientProtocol = MockRuntimeClient(),
        isLiveDaemon: Bool = false,
        daemonPort: UInt16? = nil,
        daemonLauncher: LocalDaemonLauncher? = nil
    ) {
        self.client = client
        self.isLiveDaemon = isLiveDaemon
        self.daemonPort = daemonPort
        self.daemonLauncher = daemonLauncher
        self.connectionState = isLiveDaemon ? .connecting : .connected
    }

    public var selectedAgent: AgentSummary? {
        guard let selectedAgentId else { return nil }
        return agents.first { $0.id == selectedAgentId }
    }

    public var isSimulatedRuntime: Bool {
        health?.isSimulated ?? true
    }

    public var isEmergencyStopped: Bool {
        health?.emergencyStopped ?? false
    }

    public var providerStatus: String {
        health?.providerStatus ?? "simulated_online"
    }

    public var idleInferenceCalls: UInt64 {
        health?.idleInferenceCalls ?? 0
    }

    public var openAIProvider: ProviderDescriptor? {
        providers.first(where: { $0.id == "openai_siwc" })
    }

    public var isLiveOpenAIReady: Bool {
        openAIProvider?.authState == "authorized" && openAIProvider?.inferenceEligible == true
    }

    public var providerNeedsReconnection: Bool {
        guard let openAI = openAIProvider else { return false }
        return openAI.availabilityCategory == "reconnection_required"
    }

    public var operationalStatusLabel: String {
        if isEmergencyStopped {
            return "Emergency Stop"
        }
        if !isLiveDaemon {
            return "Offline Simulation (Dev)"
        }
        if connectionState != .connected {
            return "Rust Daemon · \(connectionState.rawValue)"
        }
        if isLiveOpenAIReady {
            return "Rust Daemon · OpenAI Live"
        }
        if providerNeedsReconnection {
            return "Rust Daemon · Reconnect Provider"
        }
        return sseConnected ? "Rust Daemon · Local Mode" : "Rust Daemon · \(connectionState.rawValue)"
    }

    public var operationalStatusAccessibilityLabel: String {
        if isEmergencyStopped {
            return "Emergency Stop active, Idle inference calls \(idleInferenceCalls)"
        }
        if !isLiveDaemon {
            return "Offline Development Simulation, Idle inference calls \(idleInferenceCalls)"
        }
        if isLiveOpenAIReady {
            return "Rust Daemon, OpenAI Live connected, Idle inference calls \(idleInferenceCalls)"
        }
        if providerNeedsReconnection {
            return "Rust Daemon, Provider reconnection required, Idle inference calls \(idleInferenceCalls)"
        }
        return "Rust Daemon, Local Mode, \(sseConnected ? "Live SSE" : connectionState.rawValue), Idle inference calls \(idleInferenceCalls)"
    }

    /// Attaches a newly connected runtime client from `AppLifecycleCoordinator` and loads its snapshot.
    public func attachClient(
        _ newClient: any RuntimeClientProtocol,
        isLiveDaemon: Bool,
        daemonPort: UInt16?
    ) async {
        stopEventStream()
        self.client = newClient
        self.isLiveDaemon = isLiveDaemon
        self.daemonPort = daemonPort
        self.connectionState = isLiveDaemon ? .connecting : .connected
        await loadSnapshot()
        startEventStreamIfLive()
    }

    /// Explicit opt-in development sample seeding (never invoked automatically on startup).
    public func createOptionalStarterAgents(workspaceId: String, providerId: String) async {
        await loadSnapshot()
        guard agents.isEmpty else { return }
        let modelId = providerId == "openai_siwc" ? "gpt-4.1-mini" : "sim/economical-v1"
        _ = await createAgent(id: "agent-orchestrator", name: "Orchestrator", role: "coordinator", workspaceId: workspaceId)
        _ = await createAgent(id: "agent-rust", name: "Rust Specialist", role: "runtime-engineer", workspaceId: workspaceId)
        _ = await createAgent(id: "agent-apple", name: "Apple Specialist", role: "client-engineer", workspaceId: workspaceId)

        if let orch = agents.first(where: { $0.id == "agent-orchestrator" }) {
            _ = await updateAgent(
                id: orch.id,
                expectedRevision: orch.revision,
                name: orch.name,
                role: orch.role,
                description: "Routes complex tasks across authorized specialists.",
                availability: .active,
                instructions: "Coordinate work across specialists while enforcing owner approvals.",
                modelPolicy: modelId,
                inferencePolicy: AgentInferencePolicy(providerId: providerId, modelId: modelId),
                capabilities: ["knowledge.read", "delegate.outbound"],
                isOrchestrator: true
            )
        }
        _ = await addGraphEdge(fromAgentId: "agent-orchestrator", toAgentId: "agent-rust", allowDelegation: true, maxDepth: 2, enabled: true)
        _ = await addGraphEdge(fromAgentId: "agent-orchestrator", toAgentId: "agent-apple", allowDelegation: true, maxDepth: 2, enabled: true)
        _ = await createKnowledge(
            title: "Workspace Operating Principles",
            content: "# Operating Principles\n- Authoritative state stays in the Rust runtime.\n- Zero idle inference during setup or configuration.",
            scope: .workspace,
            workspaceId: workspaceId,
            agentId: nil,
            sourceAuthority: .owner
        )
    }

    public var pendingApprovalCount: Int {
        approvals.filter { $0.status == .pending }.count
    }

    public var totalStreamingCharacterCount: Int {
        streamingBuffers.values.reduce(0) { $0 + $1.count }
    }

    public func selectSection(_ section: HarnessSection) {
        guard selectedSection != section else { return }
        selectedSection = section
        if section == .studio {
            isInspectorPresented = studioInspectorPreferredOpen
        } else {
            isInspectorPresented = false
        }
    }

    public func setInspectorPresented(_ presented: Bool) {
        isInspectorPresented = presented
        if selectedSection == .studio {
            studioInspectorPreferredOpen = presented
        }
    }

    public func toggleInspector() {
        setInspectorPresented(!isInspectorPresented)
    }

    public func openInspector(for agentId: String? = nil) {
        if let agentId {
            selectedAgentId = agentId
        }
        setInspectorPresented(true)
    }

    public func agentDisplayName(for agentId: String) -> String {
        agents.first(where: { $0.id == agentId })?.name ?? agentId
    }

    public func displayedOutput(for record: ExecutionRecord) -> String {
        if let streamed = streamingBuffers[record.id], streamed.count > record.output.count {
            return streamed
        }
        return record.output
    }

    public func loadSnapshot() async {
        isLoading = true
        defer { isLoading = false }

        do {
            let fetchedHealth = try await client.health()
            let fetchedDiag = try? await client.diagnostics()
            let fetchedProviders = (try? await client.listProviders()) ?? []
            let fetchedModels = (try? await client.listModels()) ?? []
            let fetchedAgents = try await client.listAgents()
            let fetchedEdges = try await client.listGraphEdges()
            let fetchedLayout = (try? await client.getGraphLayout()) ?? [:]
            let fetchedKnowledge = try await client.listKnowledge(scope: nil, query: nil)
            let fetchedConversations = (try? await client.listConversations(agentId: nil, includeArchived: false)) ?? []
            let fetchedExecutions = try await client.listExecutions()
            let fetchedApprovals = try await client.listApprovals()
            let fetchedUsage = try await client.usageSummary()
            let fetchedAudit = try await client.listAuditEvents()

            self.health = fetchedHealth
            self.diagnostics = fetchedDiag
            if !fetchedProviders.isEmpty {
                self.providers = fetchedProviders
            }
            if !fetchedModels.isEmpty {
                self.availableModels = fetchedModels
            }
            self.agents = fetchedAgents
            self.edges = fetchedEdges
            self.knowledgeDocuments = fetchedKnowledge
            self.conversations = fetchedConversations
            self.executions = fetchedExecutions
            self.approvals = fetchedApprovals
            self.usage = fetchedUsage
            self.auditEntries = fetchedAudit
            self.connectionState = .connected
            if let c = fetchedHealth.cursor {
                self.lastEventCursor = max(self.lastEventCursor, c)
            }
            self.errorBanner = nil

            // Merge persisted graph layout from daemon
            for (agentId, pos) in fetchedLayout {
                nodePositions[agentId] = CGPoint(x: pos.x, y: pos.y)
            }
            assignDefaultPositionsIfNeeded(for: fetchedAgents)

            // Clear streaming buffers for terminal executions
            for exec in fetchedExecutions where exec.status == .completed || exec.status == .failed || exec.status == .cancelled {
                streamingBuffers.removeValue(forKey: exec.id)
            }

            if let selectedAgentId, !fetchedAgents.contains(where: { $0.id == selectedAgentId }) {
                self.selectedAgentId = fetchedAgents.first?.id
            } else if self.selectedAgentId == nil {
                self.selectedAgentId = fetchedAgents.first?.id
            }

            if let selectedId = self.selectedAgentId {
                await loadRevisions(for: selectedId)
            }
            if let convId = self.selectedConversationId,
               fetchedConversations.contains(where: { $0.id == convId }) {
                await loadConversationDetail(id: convId)
            } else {
                let matching = fetchedConversations.first(where: { $0.agentId == self.selectedAgentId })
                    ?? fetchedConversations.first
                self.selectedConversationId = matching?.id
                if let cid = matching?.id {
                    await loadConversationDetail(id: cid)
                } else {
                    self.activeMessages = []
                }
            }
        } catch {
            self.connectionState = isLiveDaemon ? .disconnected : .connected
            self.errorBanner = formatError(error)
        }
    }

    public func loadRevisions(for agentId: String) async {
        if let revs = try? await client.agentRevisions(id: agentId) {
            self.selectedAgentRevisions = revs
        }
    }

    public func startEventStreamIfLive() {
        guard isLiveDaemon, sseTask == nil else { return }
        sseTask = Task { [weak self] in
            var backoffNs: UInt64 = 500_000_000
            while !Task.isCancelled {
                guard let self else { return }
                let cursor = self.lastEventCursor
                self.connectionState = self.sseConnected ? .connected : .connecting
                let stream = self.client.eventStream(afterCursor: cursor)

                do {
                    self.sseConnected = true
                    self.connectionState = .connected
                    backoffNs = 500_000_000
                    for try await event in stream {
                        if Task.isCancelled { break }
                        if let idStr = event.id, let parsed = UInt64(idStr) {
                            self.lastEventCursor = max(self.lastEventCursor, parsed)
                        }
                        await self.handleSSEEvent(event)
                    }
                } catch RuntimeClientError.cursorExpired {
                    self.lastEventCursor = 0
                    await self.loadSnapshot()
                } catch {
                    // Reconnect with bounded backoff
                }

                self.sseConnected = false
                if Task.isCancelled { break }
                self.connectionState = .reconnecting
                try? await Task.sleep(nanoseconds: backoffNs)
                backoffNs = min(backoffNs * 2, 5_000_000_000)
                await self.loadSnapshot()
            }
            if let self {
                self.sseConnected = false
                self.sseTask = nil
            }
        }
    }

    private func handleSSEEvent(_ event: SSEEvent) async {
        let name = event.event ?? ""
        if name == "output_fragment",
           let data = event.data.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let execId = obj["execution_id"] as? String,
           let text = obj["text"] as? String {
            streamingBuffers[execId, default: ""].append(text)
            return
        }
        if name == "resync_required" {
            lastEventCursor = 0
        }
        await loadSnapshot()
    }

    public func stopEventStream() {
        sseTask?.cancel()
        sseTask = nil
        sseConnected = false
    }

    public func reconnectDaemon() async {
        stopEventStream()
        connectionState = .reconnecting
        if let launcher = daemonLauncher, let launched = try? await launcher.connectOrLaunch() {
            self.client = launched.client
            self.isLiveDaemon = true
            self.daemonPort = launched.port
            self.statusMessage = launched.reconnected
                ? "Reconnected to independent Rust daemon on 127.0.0.1:\(launched.port)."
                : "Launched Rust daemon on 127.0.0.1:\(launched.port)."
        }
        await loadSnapshot()
        startEventStreamIfLive()
    }

    public func restartDaemon() async {
        stopEventStream()
        connectionState = .reconnecting
        try? await client.shutdownDaemon()
        try? await Task.sleep(nanoseconds: 300_000_000)
        await reconnectDaemon()
    }

    public func stopBackgroundDaemon() async {
        liveCompanionHost.stop("Mac runtime daemon stopped.")
        stopEventStream()
        do {
            try await client.shutdownDaemon()
            connectionState = .disconnected
            statusMessage = "Background Rust daemon stopped gracefully."
        } catch {
            errorBanner = formatError(error)
        }
    }

    public func setSimulatedProviderState(_ status: String) async {
        do {
            let updated = try await client.setProviderState(status: status)
            statusMessage = "Simulated provider state set to \(updated)."
            await loadSnapshot()
        } catch {
            errorBanner = formatError(error)
        }
    }

    public var isOpenAIAuthorized: Bool {
        providers.first(where: { $0.id == "openai_siwc" })?.authState == "authorized"
    }

    public var openAIModels: [ModelDescriptor] {
        providers.first(where: { $0.id == "openai_siwc" })?.models ?? []
    }

    public func setAgentProviderAndModel(
        agentId: String,
        providerId: String,
        modelId: String
    ) async -> Bool {
        guard let agent = agents.first(where: { $0.id == agentId }) else { return false }
        let policy = AgentInferencePolicy(
            providerId: providerId,
            modelId: modelId,
            reasoningEffort: agent.inferencePolicy.reasoningEffort,
            maxOutputTokens: agent.inferencePolicy.maxOutputTokens,
            timeoutMs: agent.inferencePolicy.timeoutMs,
            latencyMs: agent.inferencePolicy.latencyMs,
            maxCallsPerRoot: agent.inferencePolicy.maxCallsPerRoot,
            maxDelegationDepth: agent.inferencePolicy.maxDelegationDepth,
            quotaTokens: agent.inferencePolicy.quotaTokens,
            simulatedMode: agent.inferencePolicy.simulatedMode
        )
        let ok = await updateAgent(
            id: agent.id,
            expectedRevision: agent.revision,
            modelPolicy: modelId,
            inferencePolicy: policy
        )
        if ok {
            let label = providerId == "openai_siwc" ? "OpenAI (\(modelId))" : "Simulated (\(modelId))"
            statusMessage = "Switched \(agent.name) to \(label)."
        }
        return ok
    }

    public func switchSimulatedAgentsToOpenAI(preferredModelId: String? = nil) async -> Int {
        if isLiveDaemon {
            _ = try? await client.refreshProviderModels(providerId: "openai_siwc")
            await loadSnapshot()
        }
        guard isOpenAIAuthorized else { return 0 }
        let targetModel = preferredModelId ?? openAIModels.first?.id ?? "gpt-4.1-mini"
        let candidates = agents.filter {
            $0.availability != .archived
                && ($0.inferencePolicy.providerId.isEmpty || $0.inferencePolicy.providerId == "simulated")
        }
        var updatedCount = 0
        for agent in candidates {
            if await setAgentProviderAndModel(
                agentId: agent.id,
                providerId: "openai_siwc",
                modelId: targetModel
            ) {
                updatedCount += 1
            }
        }
        if updatedCount > 0 {
            statusMessage = "Switched \(updatedCount) agent(s) to OpenAI (\(targetModel))."
        }
        return updatedCount
    }

    public func startOpenAISignIn() async {
        guard !isSigningInOpenAI else { return }
        isSigningInOpenAI = true
        errorBanner = nil
        defer { isSigningInOpenAI = false }
        do {
            let start = try await client.startProviderOAuth(providerId: "openai_siwc")
            #if canImport(AppKit)
            if let url = URL(string: start.authorizeURL) {
                NSWorkspace.shared.open(url)
            }
            #endif
            statusMessage = "Opened Sign in with ChatGPT in your browser. Waiting for authorization…"
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                let latest = try await client.listProviders()
                self.providers = latest
                if latest.first(where: { $0.id == "openai_siwc" })?.authState == "authorized" {
                    await loadSnapshot()
                    let switched = await switchSimulatedAgentsToOpenAI()
                    if switched > 0 {
                        statusMessage = "Connected to OpenAI (Sign in with ChatGPT). Switched \(switched) agent(s) to OpenAI."
                    } else {
                        statusMessage = "Connected to OpenAI (Sign in with ChatGPT). Tokens stored in macOS Keychain."
                    }
                    return
                }
            }
            statusMessage = "OAuth window timed out. You can retry Sign in with ChatGPT from Settings."
        } catch {
            errorBanner = formatError(error)
        }
    }

    public func refreshOpenAIModels() async {
        errorBanner = nil
        do {
            let models = try await client.refreshProviderModels(providerId: "openai_siwc")
            statusMessage = "Discovered \(models.count) OpenAI model(s)."
            await loadSnapshot()
        } catch {
            errorBanner = formatError(error)
        }
    }

    public func createVerifiedBackup() async {
        errorBanner = nil
        do {
            let report = try await client.createRuntimeBackup()
            lastBackupReport = report
            statusMessage = "Verified SQLite backup created (\(report.bytes) bytes, integrity_ok=\(report.integrityOK))."
        } catch {
            errorBanner = formatError(error)
        }
    }

    public func revokeProviderCredentials(providerId: String) async {
        do {
            try await client.revokeProviderCredentials(providerId: providerId)
            statusMessage = "Local credentials revoked for provider \(providerId)."
            await loadSnapshot()
        } catch {
            errorBanner = formatError(error)
        }
    }

    // TEMPORARY TESTING CAP: toggle provider-level lowest-model cap
    public func setProviderLowestModelCap(providerId: String, enabled: Bool) async {
        errorBanner = nil
        do {
            let updated = try await client.updateProviderSettings(
                providerId: providerId,
                lowestModelCapEnabled: enabled
            )
            if updated.lowestModelCapEnabled, let capped = updated.cappedModelId {
                statusMessage = "Temporary testing cap enabled for \(updated.displayName): forcing \(capped)."
            } else {
                statusMessage = "Temporary testing cap disabled for \(updated.displayName)."
            }
            await loadSnapshot()
        } catch {
            errorBanner = formatError(error)
        }
    }

    public func loadConversationDetail(id: String) async {
        do {
            let detail = try await client.getConversation(id: id)
            self.activeMessages = detail.messages
        } catch {
            // Keep existing messages if transient fetch fails
        }
    }

    public func selectConversation(_ id: String?) async {
        selectedConversationId = id
        if let id {
            if let conv = conversations.first(where: { $0.id == id }) {
                selectedAgentId = conv.agentId
            }
            await loadConversationDetail(id: id)
        } else {
            activeMessages = []
        }
    }

    @discardableResult
    public func createNewConversation(for agentId: String? = nil, title: String? = nil) async -> ConversationRecord? {
        guard let targetAgentId = agentId ?? selectedAgentId else {
            errorBanner = "Select an agent before creating a conversation."
            return nil
        }
        do {
            let created = try await client.createConversation(agentId: targetAgentId, title: title)
            await loadSnapshot()
            selectedConversationId = created.id
            await loadConversationDetail(id: created.id)
            errorBanner = nil
            return created
        } catch {
            errorBanner = formatError(error)
            return nil
        }
    }

    public func archiveConversation(id: String) async {
        do {
            _ = try await client.archiveConversation(id: id)
            if selectedConversationId == id {
                selectedConversationId = nil
                activeMessages = []
            }
            await loadSnapshot()
        } catch {
            errorBanner = formatError(error)
        }
    }

    public func deleteConversation(id: String) async {
        do {
            try await client.deleteConversation(id: id)
            if selectedConversationId == id {
                selectedConversationId = nil
                activeMessages = []
            }
            await loadSnapshot()
        } catch {
            errorBanner = formatError(error)
        }
    }

    public func sendConversationMessage(prompt: String) async -> ExecutionRecord? {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let agent = selectedAgent else {
            errorBanner = "Select an agent before sending a message."
            return nil
        }

        let convId: String
        if let existing = selectedConversationId,
           conversations.contains(where: { $0.id == existing && $0.agentId == agent.id && $0.status == .active }) {
            convId = existing
        } else if let created = await createNewConversation(for: agent.id) {
            convId = created.id
        } else {
            return nil
        }

        do {
            let record = try await client.sendConversationMessage(
                conversationId: convId,
                content: trimmed,
                routeViaOrchestrator: routeViaOrchestrator,
                requireApproval: requireApproval,
                simulateBehavior: simulateBehavior == "normal" ? nil : simulateBehavior
            )
            await loadSnapshot()
            await loadConversationDetail(id: convId)
            errorBanner = nil
            return record
        } catch {
            errorBanner = formatError(error)
            return nil
        }
    }

    public func seedStarterDataIfEmpty() async {
        await loadSnapshot()
        guard agents.isEmpty else { return }

        _ = await createAgent(id: "agent-orchestrator", name: "Orchestrator", role: "coordinator", workspaceId: "ws-default")
        _ = await createAgent(id: "agent-rust", name: "Rust Specialist", role: "runtime-engineer", workspaceId: "ws-default")
        _ = await createAgent(id: "agent-apple", name: "Apple Specialist", role: "client-engineer", workspaceId: "ws-default")

        if let orch = agents.first(where: { $0.id == "agent-orchestrator" }) {
            _ = await updateAgent(
                id: orch.id,
                expectedRevision: orch.revision,
                name: orch.name,
                role: orch.role,
                description: "Routes complex tasks across authorized specialists.",
                availability: .active,
                instructions: "Coordinate work across specialists while enforcing owner approvals.",
                modelPolicy: "sim/general-v1",
                capabilities: ["knowledge.read", "delegate.outbound"],
                isOrchestrator: true
            )
        }
        _ = await addGraphEdge(fromAgentId: "agent-orchestrator", toAgentId: "agent-rust", allowDelegation: true, maxDepth: 2, enabled: true)
        _ = await addGraphEdge(fromAgentId: "agent-orchestrator", toAgentId: "agent-apple", allowDelegation: true, maxDepth: 2, enabled: true)
        _ = await createKnowledge(
            title: "Workspace Operating Principles",
            content: "# Operating Principles\n- Authoritative state stays in the Rust runtime.\n- Zero live inference without owner approval.",
            scope: .workspace,
            workspaceId: "ws-default",
            agentId: nil,
            sourceAuthority: .owner
        )
    }

    public func createAgent(
        id: String,
        name: String,
        role: String,
        workspaceId: String
    ) async -> Bool {
        do {
            let created = try await client.createAgent(
                id: id,
                name: name,
                role: role,
                workspaceId: workspaceId
            )
            await loadSnapshot()
            selectedAgentId = created.id
            errorBanner = nil
            return true
        } catch {
            errorBanner = formatError(error)
            return false
        }
    }

    public func updateAgent(
        id: String,
        expectedRevision: UInt64,
        name: String? = nil,
        role: String? = nil,
        description: String? = nil,
        availability: AgentAvailability? = nil,
        instructions: String? = nil,
        modelPolicy: String? = nil,
        inferencePolicy: AgentInferencePolicy? = nil,
        capabilities: [String]? = nil,
        knowledgeIds: [String]? = nil,
        isOrchestrator: Bool? = nil
    ) async -> Bool {
        do {
            _ = try await client.updateAgent(
                id: id,
                expectedRevision: expectedRevision,
                name: name,
                role: role,
                description: description,
                availability: availability,
                instructions: instructions,
                modelPolicy: modelPolicy,
                inferencePolicy: inferencePolicy,
                capabilities: capabilities,
                knowledgeIds: knowledgeIds,
                isOrchestrator: isOrchestrator
            )
            await loadSnapshot()
            errorBanner = nil
            return true
        } catch {
            errorBanner = formatError(error)
            return false
        }
    }

    public func archiveAgent(id: String, expectedRevision: UInt64) async -> Bool {
        do {
            _ = try await client.archiveAgent(id: id, expectedRevision: expectedRevision)
            await loadSnapshot()
            errorBanner = nil
            return true
        } catch {
            errorBanner = formatError(error)
            return false
        }
    }

    public func restoreAgent(id: String, expectedRevision: UInt64) async -> Bool {
        do {
            _ = try await client.restoreAgent(id: id, expectedRevision: expectedRevision)
            await loadSnapshot()
            errorBanner = nil
            return true
        } catch {
            errorBanner = formatError(error)
            return false
        }
    }

    public func deleteAgent(id: String) async -> Bool {
        do {
            try await client.deleteAgent(id: id)
            await loadSnapshot()
            errorBanner = nil
            return true
        } catch {
            errorBanner = formatError(error)
            return false
        }
    }

    public func addGraphEdge(
        fromAgentId: String,
        toAgentId: String,
        allowDelegation: Bool = true,
        maxDepth: UInt32 = 2,
        enabled: Bool = true
    ) async -> Bool {
        let edge = GraphEdge(
            fromAgentId: fromAgentId,
            toAgentId: toAgentId,
            allowDelegation: allowDelegation,
            maxDepth: maxDepth,
            enabled: enabled
        )
        do {
            _ = try await client.addGraphEdge(edge)
            await loadSnapshot()
            errorBanner = nil
            return true
        } catch {
            errorBanner = formatError(error)
            return false
        }
    }

    public func updateGraphEdge(
        fromAgentId: String,
        toAgentId: String,
        enabled: Bool? = nil,
        allowDelegation: Bool? = nil,
        maxDepth: UInt32? = nil
    ) async -> Bool {
        do {
            _ = try await client.updateGraphEdge(
                fromAgentId: fromAgentId,
                toAgentId: toAgentId,
                enabled: enabled,
                allowDelegation: allowDelegation,
                maxDepth: maxDepth
            )
            await loadSnapshot()
            errorBanner = nil
            return true
        } catch {
            errorBanner = formatError(error)
            return false
        }
    }

    public func removeGraphEdge(fromAgentId: String, toAgentId: String) async -> Bool {
        do {
            try await client.removeGraphEdge(fromAgentId: fromAgentId, toAgentId: toAgentId)
            await loadSnapshot()
            errorBanner = nil
            return true
        } catch {
            errorBanner = formatError(error)
            return false
        }
    }

    public let liveCompanionHost = CompanionLiveHost()

    public func sharingClient() -> HTTPRuntimeClient? {
        guard isLiveDaemon, !isEmergencyStopped else { return nil }
        return client as? HTTPRuntimeClient
    }

    public func startLiveCompanionPairing() throws {
        guard let liveClient = sharingClient() else {
            throw RuntimeClientError.transport("Live Mac runtime must be active before pairing iPhone.")
        }
        try liveCompanionHost.startPrivateLiveSession(client: liveClient)
    }

    public func createKnowledge(
        title: String,
        content: String,
        scope: KnowledgeScope,
        workspaceId: String? = nil,
        agentId: String? = nil,
        sourceAuthority: SourceAuthority = .owner,
        useAsMemory: Bool = false
    ) async -> Bool {
        do {
            if useAsMemory {
                guard let owner = scope == .agent ? agentId : workspaceId, scope != .global else {
                    throw RuntimeClientError.invalidInput("Select an agent or workspace.")
                }
                _ = try await client.createMemory(title: title, content: content, scope: scope, ownerID: owner)
            } else {
                _ = try await client.createKnowledge(
                    title: title,
                    content: content,
                    scope: scope,
                    workspaceId: workspaceId,
                    agentId: agentId,
                    sourceAuthority: sourceAuthority
                )
            }
            await loadSnapshot()
            errorBanner = nil
            return true
        } catch {
            errorBanner = formatError(error)
            return false
        }
    }

    public func deleteKnowledge(id: String) async -> Bool {
        do {
            try await client.deleteKnowledge(id: id)
            await loadSnapshot()
            errorBanner = nil
            return true
        } catch {
            errorBanner = formatError(error)
            return false
        }
    }

    public func submitCommandExecution(prompt: String) async -> ExecutionRecord? {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let agent = selectedAgent else {
            errorBanner = "Select an agent before submitting a Command prompt."
            return nil
        }

        do {
            let record = try await client.submitExecution(
                agentId: agent.id,
                prompt: trimmed,
                routeViaOrchestrator: routeViaOrchestrator,
                requireApproval: requireApproval,
                simulateBehavior: simulateBehavior == "normal" ? nil : simulateBehavior
            )
            await loadSnapshot()
            errorBanner = nil
            return record
        } catch {
            errorBanner = formatError(error)
            return nil
        }
    }

    public func cancelExecution(id: String) async -> Bool {
        do {
            _ = try await client.cancelExecution(id: id)
            await loadSnapshot()
            errorBanner = nil
            return true
        } catch {
            errorBanner = formatError(error)
            return false
        }
    }

    public func decideApproval(id: String, decision: String) async -> Bool {
        let bound = approvals.first { $0.id == id }
        do {
            _ = try await client.decideApproval(
                id: id,
                decision: decision,
                expectedExecutionId: bound?.executionId,
                expectedOperation: bound?.operation,
                expectedAgentRevision: bound?.agentRevision
            )
            await loadSnapshot()
            errorBanner = nil
            return true
        } catch {
            errorBanner = formatError(error)
            return false
        }
    }

    public func triggerEmergencyStop() async -> EmergencyStopResult? {
        do {
            let result = try await client.emergencyStop()
            await loadSnapshot()
            statusMessage = "Emergency Stop active: cancelled \(result.cancelledExecutions) execution(s), paused \(result.pausedAgents) agent(s)."
            errorBanner = nil
            return result
        } catch {
            errorBanner = formatError(error)
            return nil
        }
    }

    public func clearEmergencyStop() async {
        do {
            try await client.resetEmergencyStop()
            statusMessage = "Emergency Stop cleared. Activate agents in Inspector to resume work."
            await loadSnapshot()
        } catch {
            errorBanner = formatError(error)
        }
    }

    public func updateNodePosition(agentId: String, position: CGPoint) {
        nodePositions[agentId] = position
        persistLayoutToDaemon()
    }

    public func resetNodeLayout() {
        nodePositions.removeAll()
        assignDefaultPositionsIfNeeded(for: agents)
        persistLayoutToDaemon()
    }

    private func persistLayoutToDaemon() {
        let snapshot = nodePositions.mapValues { NodePosition(x: Double($0.x), y: Double($0.y)) }
        let currentClient = client
        Task {
            try? await currentClient.saveGraphLayout(snapshot)
        }
    }

    // Legacy local simulated Command helpers retained for unit-test backward compatibility.
    @discardableResult
    public func startSimulatedCommand(text: String) -> UUID? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let agent = selectedAgent else {
            errorBanner = "Select an agent before sending a simulated command."
            return nil
        }

        messages.append(
            SimulatedMessage(agentId: agent.id, sender: .user, text: trimmed, isSimulated: true)
        )
        let taskId = UUID()
        taskRecords.insert(
            SimulatedTaskRecord(id: taskId, agentId: agent.id, summary: trimmed, status: .running, isSimulated: true),
            at: 0
        )
        activeSimulatedTaskId = taskId
        errorBanner = nil
        return taskId
    }

    public func completeSimulatedTask(id: UUID) {
        guard let index = taskRecords.firstIndex(where: { $0.id == id }) else { return }
        let record = taskRecords[index]
        guard record.status == .running || record.status == .queued else { return }

        taskRecords[index] = SimulatedTaskRecord(
            id: record.id,
            agentId: record.agentId,
            summary: record.summary,
            status: .completed,
            isSimulated: true
        )
        if activeSimulatedTaskId == id { activeSimulatedTaskId = nil }

        let agentName = agents.first(where: { $0.id == record.agentId })?.name ?? record.agentId
        let agentRole = agents.first(where: { $0.id == record.agentId })?.role ?? "agent"
        messages.append(
            SimulatedMessage(
                agentId: record.agentId,
                sender: .agentSimulated,
                text: "[Simulated · Zero Inference] \(agentName) (\(agentRole)) acknowledged: \"\(record.summary)\"",
                isSimulated: true
            )
        )
    }

    public func cancelActiveSimulatedTask() {
        guard let taskId = activeSimulatedTaskId else { return }
        cancelSimulatedTask(id: taskId)
    }

    public func cancelSimulatedTask(id: UUID) {
        guard let index = taskRecords.firstIndex(where: { $0.id == id }) else { return }
        let record = taskRecords[index]
        guard record.status == .running || record.status == .queued else { return }

        taskRecords[index] = SimulatedTaskRecord(
            id: record.id,
            agentId: record.agentId,
            summary: record.summary,
            status: .cancelled,
            isSimulated: true
        )
        if activeSimulatedTaskId == id { activeSimulatedTaskId = nil }

        messages.append(
            SimulatedMessage(
                agentId: record.agentId,
                sender: .agentSimulated,
                text: "[Simulated · Cancelled] Local simulated execution was cancelled before completion.",
                isSimulated: true
            )
        )
    }

    public func sendSimulatedCommand(text: String) {
        guard let taskId = startSimulatedCommand(text: text) else { return }
        completeSimulatedTask(id: taskId)
    }

    public func clearSimulatedConversation() {
        guard let selectedAgentId else {
            messages.removeAll()
            return
        }
        messages.removeAll { $0.agentId == selectedAgentId }
    }

    public func dismissErrorBanner() {
        errorBanner = nil
    }

    public func dismissStatusMessage() {
        statusMessage = nil
    }

    public func loadStressFixture(count: Int = 100) async {
        let safeCount = max(1, count)
        var fixtureAgents: [AgentSummary] = []
        fixtureAgents.reserveCapacity(safeCount)

        for index in 1...safeCount {
            let role: String
            switch index % 4 {
            case 1: role = "orchestrator"
            case 2: role = "rust-specialist"
            case 3: role = "apple-specialist"
            default: role = "reviewer"
            }
            fixtureAgents.append(
                AgentSummary(
                    id: String(format: "agent-%03d", index),
                    name: "Agent \(index)",
                    role: role,
                    workspaceId: "ws-stress-\((index - 1) / 25 + 1)",
                    availability: index % 5 == 0 ? .paused : .active,
                    revision: 1,
                    modelPolicy: index % 3 == 0 ? "sim/general-v1" : "sim/economical-v1",
                    isOrchestrator: index == 1
                )
            )
        }

        var fixtureEdges: [GraphEdge] = []
        if safeCount > 1 {
            for index in 2...safeCount {
                let parentIndex = max(1, index / 2)
                fixtureEdges.append(
                    GraphEdge(
                        fromAgentId: String(format: "agent-%03d", parentIndex),
                        toAgentId: String(format: "agent-%03d", index),
                        allowDelegation: true,
                        maxDepth: 3,
                        enabled: true
                    )
                )
            }
        }

        self.client = MockRuntimeClient(
            initialAgents: fixtureAgents,
            initialEdges: fixtureEdges
        )
        self.isLiveDaemon = false
        self.nodePositions.removeAll()
        self.selectedAgentId = fixtureAgents.first?.id
        await loadSnapshot()
    }

    public static func makeDefaultSeedClient() -> MockRuntimeClient {
        let seedAgents = [
            AgentSummary(
                id: "agent-orchestrator",
                name: "Orchestrator",
                role: "coordinator",
                workspaceId: "ws-default",
                availability: .active,
                revision: 1,
                instructions: "Coordinate specialist agents and enforce owner approval policies.",
                modelPolicy: "sim/general-v1",
                capabilities: ["knowledge.read", "delegate.outbound"],
                isOrchestrator: true
            ),
            AgentSummary(
                id: "agent-rust",
                name: "Rust Specialist",
                role: "runtime-engineer",
                workspaceId: "ws-default",
                availability: .active,
                revision: 1,
                instructions: "Maintain authoritative runtime state and security enforcement.",
                modelPolicy: "sim/economical-v1",
                capabilities: ["knowledge.read", "knowledge.write"]
            ),
            AgentSummary(
                id: "agent-apple",
                name: "Apple Specialist",
                role: "client-engineer",
                workspaceId: "ws-default",
                availability: .active,
                revision: 1,
                instructions: "Deliver native SwiftUI experiences backed by derived state.",
                modelPolicy: "sim/economical-v1",
                capabilities: ["knowledge.read"]
            )
        ]
        let seedEdges = [
            GraphEdge(fromAgentId: "agent-orchestrator", toAgentId: "agent-rust", allowDelegation: true, maxDepth: 2, enabled: true),
            GraphEdge(fromAgentId: "agent-orchestrator", toAgentId: "agent-apple", allowDelegation: true, maxDepth: 2, enabled: true)
        ]
        let seedKnowledge = [
            KnowledgeDocument(
                id: "know-seed-1",
                title: "Harness Security Baseline",
                content: "# Security Baseline\n- All mutations require bearer auth.\n- Zero live inference without owner approval.",
                scope: .global,
                sourceAuthority: .owner
            )
        ]
        return MockRuntimeClient(
            initialAgents: seedAgents,
            initialEdges: seedEdges,
            initialKnowledge: seedKnowledge
        )
    }

    private func assignDefaultPositionsIfNeeded(for agents: [AgentSummary]) {
        let columns = max(1, min(5, Int(ceil(sqrt(Double(max(agents.count, 1)))))))
        let horizontalSpacing: CGFloat = 240
        let verticalSpacing: CGFloat = 155
        let originX: CGFloat = 160
        let originY: CGFloat = 120

        for (index, agent) in agents.enumerated() where nodePositions[agent.id] == nil {
            let col = index % columns
            let row = index / columns
            nodePositions[agent.id] = CGPoint(
                x: originX + CGFloat(col) * horizontalSpacing,
                y: originY + CGFloat(row) * verticalSpacing
            )
        }
    }

    private func formatError(_ error: Error) -> String {
        if let clientError = error as? RuntimeClientError {
            switch clientError {
            case .invalidInput(let detail):
                return "Invalid input: \(detail)"
            case .revisionConflict(let expected, let actual):
                return "Revision conflict: expected \(expected), actual \(actual). Reload and retry."
            case .selfLoopNotAllowed:
                return "Self-loop graph edges are not allowed."
            case .invalidMaxDepth:
                return "Graph edge max_depth must be greater than 0."
            case .notFound(let id):
                return "Not found: \(id)"
            case .unauthorized:
                return "Unauthorized runtime request (401)."
            case .cursorExpired:
                return "Event stream cursor expired; resyncing snapshot."
            case .emergencyStopped:
                return "Runtime is in Emergency Stop mode. Clear Emergency Stop to admit new tasks."
            case .quotaExhausted(let detail):
                return "Quota exhausted: \(detail)"
            case .queueFull:
                return "Runtime task queue is full. Retry shortly."
            case .forbidden(let detail):
                return "Operation denied by runtime policy: \(detail)"
            case .transport(let detail):
                return "Runtime transport error: \(detail)"
            }
        }
        return error.localizedDescription
    }
}
