import Foundation
import HarnessContracts
import HarnessClient
import Observation

/// Primary iOS companion state model across Command, Studio, and System surfaces.
///
/// Maintains derived client state only; authoritative state, permissions, and approvals
/// remain owned by the injected `RuntimeClientProtocol`.
@MainActor
@Observable
public final class IOSCompanionViewModel {
    public let lifecycle: IOSLifecycleCoordinator
    public let appInfo: IOSAppInfo
    private var client: any RuntimeClientProtocol
    private let preferencesStore: any IOSPreferencesStoring

    public var isConnectedToLiveMac: Bool {
        client is CompanionRuntimeClient
    }

    public var isLiveProviderActive: Bool {
        isConnectedToLiveMac && (health?.isSimulated == false)
    }

    public var connectedMacName: String? {
        (client as? CompanionRuntimeClient)?.hostName
    }

    // Navigation & preferences
    public var selectedTab: IOSAppTab {
        didSet { persistPreferences() }
    }
    public private(set) var selectedAgentId: String? {
        didSet { persistPreferences() }
    }
    public private(set) var selectedConversationId: String? {
        didSet { persistPreferences() }
    }

    // Command state
    public private(set) var memories: [KnowledgeDocument] = []
    public private(set) var memoryBusy = false

    public func remember(_ text: String, for agent: AgentSummary, workspace: Bool) async throws {
        guard canMutate, !memoryBusy, agents.contains(agent) else { throw RuntimeClientError.unauthorized }
        memoryBusy = true
        defer { memoryBusy = false }
        let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = try await client.createMemory(title: "About me", content: note,
            scope: workspace ? .workspace : .agent, ownerID: workspace ? agent.workspaceId : agent.id)
        if canMutate, saved.isMemory(for: agent) { await refreshAll() }
    }

    public func forget(_ document: KnowledgeDocument, for agent: AgentSummary) async throws {
        guard canMutate, !memoryBusy, agents.contains(agent), memories.contains(document),
              document.isMemory(for: agent) else { throw RuntimeClientError.unauthorized }
        memoryBusy = true
        defer { memoryBusy = false }
        try await client.deleteKnowledge(id: document.id)
        memories.removeAll { $0.id == document.id }
        await refreshAll()
    }

    public private(set) var agents: [AgentSummary] = []
    public private(set) var conversations: [ConversationRecord] = []
    private struct Route: Hashable {
        let workspace, agent, conversation: String
        init(_ record: ConversationRecord) {
            workspace = record.workspaceId
            agent = record.agentId
            conversation = record.id
        }
        func matches(_ execution: ExecutionRecord) -> Bool {
            execution.workspaceId == workspace && execution.agentId == agent && execution.conversationId == conversation
        }
    }

    public enum Submission: Equatable {
        case unsent, pending, rejected, unknown, accepted(String)
    }
    private struct Session {
        var draft = ""
        var approval = false
        var request = UUID()
        var prompt = ""
        var requiresApproval = false
        var orchestrated = false
        var state = Submission.unsent
        var error: String?
    }
    private var sessions: [Route: Session] = [:]
    private var partial: [String: String] = [:]
    private var route: Route? {
        guard let record = conversations.first(where: {
            $0.id == selectedConversationId && $0.agentId == selectedAgentId && $0.workspaceId == selectedAgent?.workspaceId
        }) else { return nil }
        return Route(record)
    }
    private var session: Session { route.flatMap { sessions[$0] } ?? Session() }
    public var uncertainConversations: [ConversationRecord] {
        conversations.filter { sessions[Route($0)]?.state == .unknown }
    }
    public var submission: Submission { session.state }
    public var composerText: String {
        get { session.draft }
        set { if let route { sessions[route, default: Session()].draft = newValue } }
    }
    public var requireApprovalForNextSend: Bool {
        get { session.approval }
        set { if let route { sessions[route, default: Session()].approval = newValue } }
    }
    public var isSending: Bool { submission == .pending || submission == .unknown }
    public var activeStreamingExecutionId: String? {
        guard let route else { return nil }
        return executions.first { route.matches($0) && $0.status == .running }?.id
    }
    public var streamingDraftText: String {
        guard let id = activeStreamingExecutionId else { return "" }
        return partial[id] ?? executions.first { $0.id == id }?.output ?? ""
    }
    public var lastFailedPrompt: String? {
        guard session.state == .unsent, !session.prompt.isEmpty, session.requiresApproval == session.approval,
              session.prompt == composerText.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return session.prompt
    }
    public var sendErrorMessage: String? { session.error }
    public private(set) var activeConversation: ConversationDetail?
    private var openedCommand = false
    public func openCommand() async {
        guard !openedCommand, current, commandPath.isEmpty else { return }
        openedCommand = true
        if let route { commandPath = [route.conversation] }
        else if filteredConversations.isEmpty, selectedAgent != nil { await startChat() }
    }

    public func startChat(with agent: String? = nil) async {
        if let agent { await selectAgent(agent) }
        if let id = await createNewConversation() {
            commandPath = [id]
            selectedTab = .command
        }
    }

    public var commandPath: [String] = []
    private var generation = 0
    private var navigation = 0
    private var foreground = true
    public private(set) var current = false
    private var cursor: UInt64 = 0
    public private(set) var interruptionNotice: String?

    // Studio state
    public private(set) var edges: [GraphEdge] = []
    public private(set) var models: [ModelDescriptor] = []
    public private(set) var configErrors: [String: String] = [:]
    public private(set) var configUpdates: [String: String] = [:]

    // System state
    public private(set) var health: RuntimeHealth?
    public private(set) var providers: [ProviderDescriptor] = []
    public private(set) var executions: [ExecutionRecord] = []
    public private(set) var approvals: [ApprovalRequest] = []
    public private(set) var usage: UsageSummary?
    public private(set) var auditEvents: [AuditEntry] = []
    public private(set) var systemErrorMessage: String?
    public private(set) var isLoadingSnapshot: Bool = false

    private var eventStreamTask: Task<Void, Never>?

    public init(
        client: any RuntimeClientProtocol,
        lifecycle: IOSLifecycleCoordinator,
        preferencesStore: any IOSPreferencesStoring,
        appInfo: IOSAppInfo = .fromBundle()
    ) {
        self.client = client
        self.lifecycle = lifecycle
        self.preferencesStore = preferencesStore
        self.appInfo = appInfo

        let prefs = preferencesStore.load()
        self.selectedTab = prefs.selectedTab
        self.selectedAgentId = prefs.selectedAgentId
        self.selectedConversationId = prefs.selectedConversationId
    }

    public var selectedAgent: AgentSummary? {
        if let selectedAgentId, let match = agents.first(where: { $0.id == selectedAgentId }) {
            return match
        }
        return nil
    }

    public var filteredConversations: [ConversationRecord] {
        guard let agentId = selectedAgent?.id else { return conversations }
        return conversations.filter { $0.agentId == agentId }.sorted { $0.updatedAtMs > $1.updatedAtMs }
    }

    public var isEmergencyStopped: Bool {
        health?.emergencyStopped == true
    }

    public var pendingActionableApprovals: [ApprovalRequest] {
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        return approvals.filter { isApprovalActionable($0, nowMs: now) }
    }

    public var nonActionableApprovals: [ApprovalRequest] {
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        return approvals.filter { !isApprovalActionable($0, nowMs: now) }
    }

    private var canMutate: Bool {
        foreground && current && lifecycle.state.isReady && (client is SimulatedIOSRuntimeClient || client is CompanionRuntimeClient)
    }

    public func isApprovalActionable(_ approval: ApprovalRequest, nowMs: UInt64? = nil) -> Bool {
        guard canMutate, !isEmergencyStopped, approval.status == .pending, agents.contains(where: { $0.id == approval.agentId && $0.revision == approval.agentRevision }) else { return false }
        let now = nowMs ?? UInt64(Date().timeIntervalSince1970 * 1000)
        if approval.expiresAtMs > 0 && now >= approval.expiresAtMs {
            return false
        }
        return true
    }

    public func outgoingEdges(for agentId: String) -> [GraphEdge] {
        edges.filter { $0.fromAgentId == agentId }
    }

    public func incomingEdges(for agentId: String) -> [GraphEdge] {
        edges.filter { $0.toAgentId == agentId }
    }

    public func activeExecutionCount(for agentId: String) -> Int {
        executions.filter {
            $0.agentId == agentId && ($0.status == .queued || $0.status == .running || $0.status == .waiting)
        }.count
    }

    public func agentName(for agentId: String) -> String {
        agents.first(where: { $0.id == agentId })?.name ?? agentId
    }

    // MARK: - Lifecycle & Snapshot

    public func bootstrap() async {
        await lifecycle.start()
        if lifecycle.state.isReady {
            await refreshAll()
            startEventStreamIfNeeded()
        }
    }

    public func completeSetupAndLoad(mode: IOSConnectionMode) async {
        await lifecycle.completeFirstTimeSetup(mode: mode)
        if lifecycle.state.isReady {
            await refreshAll()
            startEventStreamIfNeeded()
        }
    }

    public func reconnectAndRefresh() async {
        stopEventStream()
        interruptionNotice = nil
        await lifecycle.reconnect()
        if lifecycle.state.isReady {
            await refreshAll()
            startEventStreamIfNeeded()
        }
    }

    public func connectToLiveMac(client remoteClient: CompanionRuntimeClient, hostLabel: String) async {
        stopEventStream()
        generation += 1
        navigation += 1
        current = false
        finishLoading()
        sessions.removeAll()
        partial.removeAll()
        cursor = 0
        commandPath = []
        openedCommand = false
        interruptionNotice = nil

        self.client = remoteClient
        await remoteClient.setOnDisconnect { [weak self] reason in
            Task { @MainActor in
                guard let self, self.client is CompanionRuntimeClient else { return }
                self.stopEventStream()
                self.current = false
                self.lifecycle.handleNetworkInterruption(
                    reason: reason,
                    activeExecutionId: self.executions.first { $0.status == .running }?.id
                )
                self.interruptionNotice = reason
            }
        }
        await lifecycle.switchClient(remoteClient, hostLabel: hostLabel)
        if lifecycle.state.isReady {
            await refreshAll()
            startEventStreamIfNeeded()
        }
    }

    public func disconnectLiveMacToSimulation() async {
        stopEventStream()
        if let remote = client as? CompanionRuntimeClient {
            await remote.disconnect(reason: "Disconnected by iPhone.")
        }
        generation += 1
        navigation += 1
        current = false
        finishLoading()
        sessions.removeAll()
        partial.removeAll()
        cursor = 0
        commandPath = []
        openedCommand = false
        interruptionNotice = nil

        let sim = SimulatedIOSRuntimeClient.makeStarter()
        self.client = sim
        await lifecycle.switchClient(sim, hostLabel: nil)
        if lifecycle.state.isReady {
            await refreshAll()
            startEventStreamIfNeeded()
        }
    }

    public func switchToSimulatedDevelopment() async {
        if client is CompanionRuntimeClient {
            await disconnectLiveMacToSimulation()
            return
        }
        interruptionNotice = nil
        if let sim = client as? SimulatedIOSRuntimeClient {
            await sim.setFaultMode(.none)
        }
        await lifecycle.enterSimulatedDevelopmentMode()
        if lifecycle.state.isReady {
            await refreshAll()
            startEventStreamIfNeeded()
        }
    }

    public func handleScenePhaseChange(_ phase: IOSSceneLifecyclePhase) async {
        if phase == .active { foreground = true }
        if phase == .background {
            foreground = false
            generation += 1
            current = false
            finishLoading()
            stopEventStream()
        }
        await lifecycle.handleScenePhaseChange(phase, hasActiveExecution: activeStreamingExecutionId != nil)
        if phase == .active && lifecycle.state.isReady {
            await refreshAll()
            startEventStreamIfNeeded()
        }
    }

    // A caller waiting for a refresh also waits for any newer snapshot that superseded it.
    private var refreshWaiters: [CheckedContinuation<Void, Never>] = []

    public func refreshAll() async {
        await readSnapshot()
        if isLoadingSnapshot {
            await withCheckedContinuation { refreshWaiters.append($0) }
        }
    }

    private func finishLoading() {
        isLoadingSnapshot = false
        let waiting = refreshWaiters
        refreshWaiters.removeAll()
        for waiter in waiting { waiter.resume() }
    }

    private func readSnapshot() async {
        guard foreground, lifecycle.state.isReady else { return }
        generation += 1
        let ticket = generation
        isLoadingSnapshot = true
        defer { if ticket == generation { finishLoading() } }
        do {
            let health = try await client.health()
            guard ticket == generation else { return }
            let isCompatibleMode = (client is CompanionRuntimeClient) || health.isSimulated
            guard health.contractVersion == ContractVersion.v1Draft, isCompatibleMode else {
                stopEventStream()
                current = false
                systemErrorMessage = "Incompatible host. Reconnect to simulation."
                return
            }
            if (health.cursor ?? 0) < cursor {
                partial.removeAll()
                cursor = health.cursor ?? 0
                interruptionNotice = "Event history reset. Reloading host state."
            }
            async let a = client.listAgents()
            async let e = client.listGraphEdges()
            async let m = client.listModels()
            async let c = ConversationHistory(client: client).recent()
            async let x = client.listExecutions()
            async let ap = client.listApprovals()
            async let u = client.usageSummary()
            async let p = client.listProviders()
            async let au = client.listAuditEvents()

            // Only the isolated fixture may use the broad owner listing. A paired
            // client needs host-filtered, device-authorized reads before delivery.
            let saved = try await (client as? SimulatedIOSRuntimeClient)?.listKnowledge(scope: nil, query: nil) ?? []
            let snapshot = try await (a, e, m, c, x, ap, u, p, au)
            guard ticket == generation else { return }
            memories = saved.filter { $0.useAsMemory && $0.sourceAuthority == .owner }
            self.health = health
            if interruptionNotice != nil && lifecycle.state.isReady { interruptionNotice = nil }
            (agents, edges, models, conversations, executions, approvals, usage, providers, auditEvents) = snapshot
            partial = partial.filter { id, _ in executions.contains { $0.id == id && $0.status == .running } }
            if selectedAgent == nil {
                let admins = agents.filter(\.isOrchestrator)
                selectedAgentId = admins.count == 1 ? admins[0].id : nil
            }
            if route == nil {
                if selectedConversationId != nil { commandPath = [] }
                selectedConversationId = nil
                activeConversation = nil
            }
            systemErrorMessage = nil
            current = lifecycle.state.isReady
            if let route { await load(route, ticket: ticket) }
            guard ticket == generation else { return }
            if let sim = client as? SimulatedIOSRuntimeClient {
                for (key, item) in sessions where item.state == .unknown {
                    let record = try await sim.receipt(item.request)
                    guard ticket == generation else { return }
                    resolve(key, item.request, record)
                }
            }
        } catch {
            guard ticket == generation else { return }
            current = false
            systemErrorMessage = "Snapshot unavailable. Refresh to reconcile."
        }
    }

    private func load(_ key: Route, ticket: Int) async {
        let visit = navigation
        do {
            guard let row = conversations.first(where: { Route($0) == key }) else { return }
            let detail = try await ConversationHistory(client: client).restore(row)
            guard visit == navigation, ticket == generation, route == key else { return }
            if let index = conversations.firstIndex(where: { Route($0) == key }) {
                conversations[index] = detail.conversation
            }
            activeConversation = detail
        } catch {
            guard visit == navigation, ticket == generation, route == key else { return }
            activeConversation = nil
            systemErrorMessage = "Conversation unavailable. Refresh to retry."
        }
    }

    public func selectAgent(_ agentId: String) async {
        guard agents.contains(where: { $0.id == agentId }) else { return }
        navigation += 1
        selectedConversationId = nil
        activeConversation = nil
        selectedAgentId = agentId
    }

    public func selectConversation(_ conversationId: String) async {
        guard !Task.isCancelled, let record = conversations.first(where: { $0.id == conversationId }) else { return }
        navigation += 1
        activeConversation = nil
        selectedAgentId = record.agentId
        selectedConversationId = record.id
        if let route { await load(route, ticket: generation) }
    }

    @discardableResult
    public func createNewConversation() async -> String? {
        guard let agent = selectedAgent, agent.availability == .active, canMutate, !isEmergencyStopped else { return nil }
        navigation += 1
        let visit = navigation
        do {
            let created = try await client.createConversation(agentId: agent.id, title: nil)
            guard visit == navigation, selectedAgent == agent, foreground, !Task.isCancelled,
                  created.agentId == agent.id, created.workspaceId == agent.workspaceId else { return nil }
            generation += 1
            finishLoading()
            conversations.removeAll { $0.id == created.id }
            conversations.insert(created, at: 0)
            await selectConversation(created.id)
            return selectedConversationId == created.id ? created.id : nil
        } catch {
            if visit == navigation { systemErrorMessage = "Could not open conversation. Refresh history." }
            return nil
        }
    }

    public func archiveConversation(_ conversationId: String) async {
        guard canMutate else { return }
        do {
            _ = try await client.archiveConversation(id: conversationId)
            await refreshAll()
        } catch { systemErrorMessage = "Archive failed. Refresh history." }
    }

    public func setDraft(_ text: String, in conversation: String) {
        guard selectedConversationId == conversation, !isSending else { return }
        composerText = text
    }

    public func sendMessage(in conversation: String? = nil) async {
        if let conversation, conversation != selectedConversationId { return }
        guard let key = route, let agent = selectedAgent, !isSending,
              activeStreamingExecutionId == nil else { return }
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        var item = session
        if item.state != .unsent || item.prompt != text || item.requiresApproval != item.approval ||
            item.orchestrated != agent.isOrchestrator { item.request = UUID() }
        item.prompt = text
        item.requiresApproval = item.approval
        item.orchestrated = agent.isOrchestrator
        guard foreground, current, lifecycle.state.isReady, !isEmergencyStopped,
              agent.availability == .active,
              (client is SimulatedIOSRuntimeClient || client is CompanionRuntimeClient) else {
            item.state = .unsent
            item.error = "Not sent. Check connection and agent availability."
            sessions[key] = item
            return
        }
        item.state = .pending
        item.error = nil
        sessions[key] = item
        startEventStreamIfNeeded()
        do {
            let record: ExecutionRecord
            if let sim = client as? SimulatedIOSRuntimeClient {
                record = try await sim.submit(id: item.request, conversationId: key.conversation,
                    content: text, routeViaOrchestrator: item.orchestrated,
                    requireApproval: item.approval, simulateBehavior: item.approval ? nil : "stream")
            } else {
                record = try await client.sendConversationMessage(
                    conversationId: key.conversation,
                    content: text,
                    routeViaOrchestrator: item.orchestrated,
                    requireApproval: item.approval,
                    simulateBehavior: nil
                )
            }
            resolve(key, item.request, record)
        } catch let error as RuntimeClientError {
            switch error {
            case .transport, .cursorExpired:
                markUnknown(key)
                if let sim = client as? SimulatedIOSRuntimeClient {
                    do { resolve(key, item.request, try await sim.receipt(item.request)) } catch { return }
                } else {
                    return
                }
            default:
                sessions[key]?.state = .rejected
                sessions[key]?.error = "Runtime rejected this message. Review before sending again."
                return
            }
        } catch { markUnknown(key); return }
        await refreshAll()
    }

    private func markUnknown(_ key: Route) {
        sessions[key]?.state = .unknown
        sessions[key]?.error = "Outcome unknown. Refresh to check the receipt before sending."
    }

    private func resolve(_ key: Route, _ request: UUID, _ record: ExecutionRecord?) {
        guard var item = sessions[key], item.request == request,
              item.state == .pending || item.state == .unknown else { return }
        if let record {
            guard key.matches(record) else { markUnknown(key); return }
            item.state = .accepted(record.id)
            item.error = nil
            if item.draft.trimmingCharacters(in: .whitespacesAndNewlines) == item.prompt { item.draft = "" }
            item.approval = false
            if !executions.contains(where: { $0.id == record.id }) { executions.insert(record, at: 0) }
        } else {
            item.state = .unsent
            item.error = "Host confirmed no submission. Retry when ready."
        }
        sessions[key] = item
    }

    public func retryLastFailedPrompt() async {
        guard lastFailedPrompt == composerText.trimmingCharacters(in: .whitespacesAndNewlines),
              session.requiresApproval == session.approval else { return }
        await sendMessage()
    }

    public func dismissFailedPrompt() {
        guard let route, !isSending else { return }
        sessions[route]?.prompt = ""
        sessions[route]?.error = nil
    }

    public func cancelActiveExecution() async {
        guard let execId = activeStreamingExecutionId else { return }
        await cancelExecution(id: execId)
    }

    // MARK: - Studio Quick Configuration (Zero Inference)

    public func toggleAgentAvailability(_ agent: AgentSummary) async {
        guard canMutate else { return }
        configErrors[agent.id] = nil
        configUpdates[agent.id] = nil
        let target: AgentAvailability = (agent.availability == .active) ? .paused : .active
        do {
            _ = try await client.updateAgent(
                id: agent.id,
                expectedRevision: agent.revision,
                availability: target
            )
            configUpdates[agent.id] = "\(agent.name) is now \(target.rawValue)."
            await refreshAll()
        } catch RuntimeClientError.revisionConflict {
            configErrors[agent.id] = "Agent was updated elsewhere. Refreshed latest revision."
            await refreshAll()
        } catch {
            configErrors[agent.id] = IOSRedactor.redact(String(describing: error))
        }
    }

    public func updateAgentQuickConfig(agent: AgentSummary, modelPolicy: String, instructions: String) async {
        guard canMutate else { return }
        configErrors[agent.id] = nil
        configUpdates[agent.id] = nil
        do {
            _ = try await client.updateAgent(
                id: agent.id,
                expectedRevision: agent.revision,
                instructions: instructions,
                modelPolicy: modelPolicy
            )
            configUpdates[agent.id] = "Saved configuration for \(agent.name) (zero inference)."
            await refreshAll()
        } catch RuntimeClientError.revisionConflict {
            configErrors[agent.id] = "Revision conflict detected. Refreshed latest agent settings."
            await refreshAll()
        } catch {
            configErrors[agent.id] = IOSRedactor.redact(String(describing: error))
        }
    }

    // MARK: - System, Approvals & Emergency Controls

    public func decideApproval(_ approval: ApprovalRequest, approve: Bool) async {
        systemErrorMessage = nil
        guard isApprovalActionable(approval) else {
            systemErrorMessage = "Approval \(approval.id) is expired or already resolved and cannot be acted on."
            return
        }
        do {
            let decision = try await client.decideApproval(
                id: approval.id,
                decision: approve ? "approve" : "deny",
                expectedExecutionId: approval.executionId,
                expectedOperation: approval.operation,
                expectedAgentRevision: approval.agentRevision
            )
            if let index = approvals.firstIndex(where: { $0.id == decision.id }) { approvals[index] = decision }
            await refreshAll()
        } catch {
            await refreshAll()
            systemErrorMessage = "Decision not confirmed. Check current approval status."
        }
    }

    public func cancelExecution(id: String) async {
        guard canMutate else { return }
        systemErrorMessage = nil
        do {
            let cancelled = try await client.cancelExecution(id: id)
            if let index = executions.firstIndex(where: { $0.id == id }) { executions[index] = cancelled }
            partial[id] = nil
            await refreshAll()
        } catch {
            systemErrorMessage = IOSRedactor.redact(String(describing: error))
        }
    }

    public func triggerEmergencyStop() async {
        guard client is SimulatedIOSRuntimeClient || client is CompanionRuntimeClient else { return }
        systemErrorMessage = nil
        do {
            _ = try await client.emergencyStop()
            partial.removeAll()
            await refreshAll()
        } catch {
            systemErrorMessage = IOSRedactor.redact(String(describing: error))
        }
    }

    public func resetEmergencyStop() async {
        guard canMutate else { return }
        systemErrorMessage = nil
        do {
            try await client.resetEmergencyStop()
            await refreshAll()
        } catch {
            systemErrorMessage = IOSRedactor.redact(String(describing: error))
        }
    }

    // MARK: - Development Fault Simulation & Diagnostics

    public func simulateFault(_ mode: SimulatedFaultMode) async {
        guard let sim = client as? SimulatedIOSRuntimeClient else { return }
        await sim.setFaultMode(mode)
        switch mode {
        case .none:
            await switchToSimulatedDevelopment()
        case .disconnected, .unauthorized, .revoked, .incompatibleContract:
            current = false
            stopEventStream()
            await lifecycle.connect()
        case .loseNextReceiptAndDisconnect, .loseNextReceipt, .failNextMessageSend, .dropStreamMidFlight:
            break
        }
    }

    public func buildRedactedDiagnostics() -> String {
        let lines = [
            "App: \(appInfo.versionSummary)",
            "Bundle ID: \(appInfo.bundleIdentifier)",
            "Lifecycle: \(lifecycle.state.shortLabel)",
            "Contract: \(health?.contractVersion ?? "unknown")",
            "Runtime: \(health?.runtimeVersion ?? "unavailable")",
            "Simulated Mode: \(health?.isSimulated ?? true)",
            "Idle Inference Calls: \(health?.idleInferenceCalls ?? 0)",
            "Agents: \(agents.count) · Conversations: \(conversations.count)",
            "Executions: \(executions.count) · Pending Approvals: \(pendingActionableApprovals.count)",
            "Emergency Stopped: \(isEmergencyStopped)"
        ]
        return IOSRedactor.redact(lines.joined(separator: "\n"))
    }

    public func buildUsabilityIssueReport(userNote: String) -> String {
        let sanitizedNote = IOSRedactor.redact(userNote.trimmingCharacters(in: .whitespacesAndNewlines))
        let noteBody = sanitizedNote.isEmpty ? "(No additional note provided)" : sanitizedNote
        return """
        # abya iOS Dogfooding Report (Redacted)

        ## Note
        \(noteBody)

        ## Diagnostics
        \(buildRedactedDiagnostics())
        """
    }

    // MARK: - SSE Event Stream

    public func resetSetup() {
        stopEventStream()
        generation += 1
        navigation += 1
        current = false
        finishLoading()
        commandPath = []
        openedCommand = false
        memories.removeAll()
        sessions.removeAll()
        partial.removeAll()
        lifecycle.resetSetup()
    }

    public func startEventStreamIfNeeded() {
        guard eventStreamTask == nil, foreground, lifecycle.state.isReady, current else { return }
        let client = client
        eventStreamTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.eventStreamTask = nil } }
            for attempt in 0...3 {
                guard !Task.isCancelled, self?.foreground == true else { return }
                if attempt > 0 {
                    try? await Task.sleep(for: .milliseconds(300 << (attempt - 1)))
                    guard !Task.isCancelled, let self, self.foreground else { return }
                    if !self.lifecycle.state.isReady { await self.lifecycle.reconnect() }
                    guard !Task.isCancelled else { return }
                    if case .disconnected = self.lifecycle.state { continue }
                    guard self.lifecycle.state.isReady else { return }
                    await self.refreshAll()
                    guard !Task.isCancelled else { return }
                    guard self.current else { continue }
                    self.interruptionNotice = nil
                }
                guard let after = self?.cursor else { return }
                do {
                    for try await event in client.eventStream(afterCursor: after) {
                        guard !Task.isCancelled, let self else { return }
                        try await self.consume(event)
                    }
                } catch RuntimeClientError.cursorExpired {
                    guard !Task.isCancelled, let self else { return }
                    self.partial.removeAll()
                    await self.refreshAll()
                    guard !Task.isCancelled else { return }
                    if self.current { self.cursor = self.health?.cursor ?? 0 }
                } catch {}
                guard !Task.isCancelled, let self else { return }
                self.current = false
                self.lifecycle.handleNetworkInterruption(reason: "Event stream interrupted",
                    activeExecutionId: self.executions.first { $0.status == .running }?.id)
                self.interruptionNotice = "Updates interrupted. Host work may continue."
            }
        }
    }

    public func stopEventStream() {
        eventStreamTask?.cancel()
        eventStreamTask = nil
    }

    func consume(_ event: SSEEvent) async throws {
        if event.event == "resync_required" {
            throw RuntimeClientError.cursorExpired
        }
        // Live Rust runtime emits `output_fragment` with `{"execution_id":..., "text":...}`
        if event.event == "output_fragment",
           let json = try? JSONSerialization.jsonObject(with: Data(event.data.utf8)) as? [String: Any],
           let id = json["execution_id"] as? String,
           let text = json["text"] as? String {
            if let seq = UInt64(event.id ?? "") {
                cursor = max(cursor, seq)
            }
            partial[id, default: ""].append(text)
            return
        }
        if client is CompanionRuntimeClient {
            if let seq = UInt64(event.id ?? "") {
                cursor = max(cursor, seq)
            }
            await refreshAll()
            return
        }
        guard let sequence = UInt64(event.id ?? "") else { throw RuntimeClientError.cursorExpired }
        guard sequence > cursor else { return }
        guard sequence - cursor == 1 else { throw RuntimeClientError.cursorExpired }
        cursor = sequence
        if event.event == "execution.delta" {
            guard let json = try JSONSerialization.jsonObject(with: Data(event.data.utf8)) as? [String: String],
                  let id = json["execution_id"], let text = json["accumulated"],
                  executions.contains(where: { $0.id == id && $0.status == .running && $0.conversationId == json["conversation_id"] })
            else { return }
            partial[id] = text
        } else {
            await refreshAll()
        }
    }

    private func persistPreferences() {
        var prefs = preferencesStore.load()
        prefs.selectedTab = selectedTab
        prefs.selectedAgentId = selectedAgentId
        prefs.selectedConversationId = selectedConversationId
        preferencesStore.save(prefs)
    }
}

extension KnowledgeDocument {
    public func isMemory(for agent: AgentSummary) -> Bool {
        useAsMemory && sourceAuthority == .owner &&
        ((scope == .agent && ownerId == agent.id) || (scope == .workspace && ownerId == agent.workspaceId))
    }
}
