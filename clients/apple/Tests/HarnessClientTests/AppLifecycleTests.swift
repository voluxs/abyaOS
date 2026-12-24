import Foundation
import HarnessClient
import HarnessContracts
import Testing

private struct StubLauncher: DaemonConnecting {
    let result: Result<LaunchedDaemon, Error>

    func connectOrLaunchDaemon() async throws -> LaunchedDaemon {
        try result.get()
    }
}

/// Deterministic test double for `RuntimeClientProtocol` allowing scripted OAuth/verification/failure sequences.
private actor LifecycleFixtureClient: RuntimeClientProtocol {
    private let base: MockRuntimeClient
    private var openAIState: ProviderDescriptor
    private var nextOAuthBehavior: OAuthScript = .succeedAndVerify
    private var cancelCalls: Int = 0
    private var revokeCalls: Int = 0
    private var startOAuthCalls: Int = 0
    private var refreshModelsCalls: Int = 0
    private var shouldFailHealth: Bool = false

    enum OAuthScript: Sendable {
        case succeedAndVerify
        case succeedButVerificationFails
        case deniedConsent
        case vaultUnavailable
        case stayAuthorizing
    }

    init(
        agents: [AgentSummary] = [],
        knowledge: [KnowledgeDocument] = [],
        openAIState: ProviderDescriptor = ProviderDescriptor(
            id: "openai_siwc",
            displayName: "OpenAI — Sign in with ChatGPT (OAuth + Responses API)",
            isSimulated: false,
            enabled: true,
            status: "awaiting_sign_in",
            authState: "not_configured",
            vaultBackend: "macos_keychain",
            availabilityCategory: "available",
            inferenceEligible: false,
            verificationState: "unverified"
        )
    ) {
        self.base = MockRuntimeClient(initialAgents: agents, initialKnowledge: knowledge)
        self.openAIState = openAIState
    }

    func setOAuthScript(_ script: OAuthScript) { self.nextOAuthBehavior = script }
    func setShouldFailHealth(_ fail: Bool) { self.shouldFailHealth = fail }
    func getCancelCalls() -> Int { cancelCalls }
    func updateProviderSettings(providerId: String, lowestModelCapEnabled: Bool) async throws -> ProviderDescriptor {
        try await base.updateProviderSettings(providerId: providerId, lowestModelCapEnabled: lowestModelCapEnabled)
    }
    func getRevokeCalls() -> Int { revokeCalls }

    func health() async throws -> RuntimeHealth {
        if shouldFailHealth {
            throw RuntimeClientError.transport("simulated health failure")
        }
        return try await base.health()
    }

    func diagnostics() async throws -> RuntimeDiagnostics? { nil }

    func listProviders() async throws -> [ProviderDescriptor] {
        let sim = ProviderDescriptor(
            id: "simulated",
            displayName: "Simulated Local Provider",
            isSimulated: true,
            enabled: true,
            status: "simulated_online",
            authState: "simulated_no_auth",
            models: try await base.listModels(),
            availabilityCategory: "development_simulation",
            inferenceEligible: true,
            verificationState: "not_applicable"
        )
        return [sim, openAIState]
    }

    func startProviderOAuth(providerId: String) async throws -> OAuthStartResponse {
        startOAuthCalls += 1
        switch nextOAuthBehavior {
        case .succeedAndVerify:
            openAIState = ProviderDescriptor(
                id: "openai_siwc",
                displayName: openAIState.displayName,
                isSimulated: false,
                enabled: true,
                status: "authorized_online",
                authState: "authorized",
                vaultBackend: "macos_keychain",
                models: [ModelDescriptor(id: "gpt-4.1-mini", providerId: "openai_siwc", displayName: "OpenAI gpt-4.1-mini", isSimulated: false)],
                availabilityCategory: "connected",
                inferenceEligible: true,
                verificationState: "verified"
            )
        case .succeedButVerificationFails:
            openAIState = ProviderDescriptor(
                id: "openai_siwc",
                displayName: openAIState.displayName,
                isSimulated: false,
                enabled: true,
                status: "verification_failed",
                authState: "authorized",
                vaultBackend: "macos_keychain",
                availabilityCategory: "reconnection_required",
                inferenceEligible: false,
                verificationState: "verification_failed",
                lastAuthError: "Signed in, but model eligibility verification failed (403)."
            )
        case .deniedConsent:
            openAIState = ProviderDescriptor(
                id: "openai_siwc",
                displayName: openAIState.displayName,
                isSimulated: false,
                enabled: true,
                status: "auth_failed",
                authState: "auth_failed",
                vaultBackend: "macos_keychain",
                availabilityCategory: "reconnection_required",
                inferenceEligible: false,
                verificationState: "unverified",
                lastAuthError: "Authorization cancelled or rejected in browser (access_denied)."
            )
        case .vaultUnavailable:
            openAIState = ProviderDescriptor(
                id: "openai_siwc",
                displayName: openAIState.displayName,
                isSimulated: false,
                enabled: true,
                status: "vault_unavailable",
                authState: "vault_unavailable",
                vaultBackend: "macos_keychain",
                availabilityCategory: "reconnection_required",
                inferenceEligible: false,
                verificationState: "unverified",
                lastAuthError: "Credential vault unavailable: keychain locked"
            )
        case .stayAuthorizing:
            openAIState = ProviderDescriptor(
                id: "openai_siwc",
                displayName: openAIState.displayName,
                isSimulated: false,
                enabled: true,
                status: "authorizing",
                authState: "authorizing",
                vaultBackend: "macos_keychain",
                availabilityCategory: "available",
                inferenceEligible: false,
                verificationState: "unverified"
            )
        }
        return OAuthStartResponse(
            authorizeURL: "https://auth.openai.com/api/accounts/authorize?state=test",
            redirectURI: "http://127.0.0.1:43210/callback",
            state: "test",
            expiresInSecs: 180
        )
    }

    func cancelProviderOAuth(providerId: String) async throws -> OAuthCancelResponse {
        cancelCalls += 1
        openAIState = ProviderDescriptor(
            id: "openai_siwc",
            displayName: openAIState.displayName,
            isSimulated: false,
            enabled: true,
            status: "awaiting_sign_in",
            authState: "not_configured",
            vaultBackend: "macos_keychain",
            availabilityCategory: "available",
            inferenceEligible: false,
            verificationState: "unverified"
        )
        return OAuthCancelResponse(providerID: providerId, cancelled: true, authState: "not_configured")
    }

    func refreshProviderModels(providerId: String) async throws -> [ModelDescriptor] {
        refreshModelsCalls += 1
        if nextOAuthBehavior == .succeedButVerificationFails {
            throw RuntimeClientError.forbidden("models eligibility check denied")
        }
        let models = [ModelDescriptor(id: "gpt-4.1-mini", providerId: "openai_siwc", displayName: "OpenAI gpt-4.1-mini", isSimulated: false)]
        openAIState = ProviderDescriptor(
            id: "openai_siwc",
            displayName: openAIState.displayName,
            isSimulated: false,
            enabled: true,
            status: "authorized_online",
            authState: "authorized",
            vaultBackend: "macos_keychain",
            models: models,
            availabilityCategory: "connected",
            inferenceEligible: true,
            verificationState: "verified"
        )
        return models
    }

    func revokeProviderCredentials(providerId: String) async throws {
        revokeCalls += 1
        openAIState = ProviderDescriptor(
            id: "openai_siwc",
            displayName: openAIState.displayName,
            isSimulated: false,
            enabled: true,
            status: "revoked",
            authState: "revoked",
            vaultBackend: "macos_keychain",
            availabilityCategory: "reconnection_required",
            inferenceEligible: false,
            verificationState: "unverified"
        )
    }

    func listWorkspaces() async throws -> WorkspacesResponse { try await base.listWorkspaces() }
    func configureWorkspace(id: String, name: String, description: String?, setAsDefault: Bool) async throws -> WorkspaceSummary {
        try await base.configureWorkspace(id: id, name: name, description: description, setAsDefault: setAsDefault)
    }
    func listModels() async throws -> [ModelDescriptor] { try await base.listModels() }
    func setProviderState(status: String) async throws -> String { try await base.setProviderState(status: status) }
    func listConversations(agentId: String?, includeArchived: Bool) async throws -> [ConversationRecord] { try await base.listConversations(agentId: agentId, includeArchived: includeArchived) }
    func createConversation(agentId: String, title: String?) async throws -> ConversationRecord { try await base.createConversation(agentId: agentId, title: title) }
    func getConversation(id: String) async throws -> ConversationDetail { try await base.getConversation(id: id) }
    func renameConversation(id: String, title: String) async throws -> ConversationRecord { try await base.renameConversation(id: id, title: title) }
    func archiveConversation(id: String) async throws -> ConversationRecord { try await base.archiveConversation(id: id) }
    func restoreConversation(id: String) async throws -> ConversationRecord { try await base.restoreConversation(id: id) }
    func deleteConversation(id: String) async throws { try await base.deleteConversation(id: id) }
    func sendConversationMessage(conversationId: String, content: String, routeViaOrchestrator: Bool, requireApproval: Bool, simulateBehavior: String?) async throws -> ExecutionRecord {
        try await base.sendConversationMessage(conversationId: conversationId, content: content, routeViaOrchestrator: routeViaOrchestrator, requireApproval: requireApproval, simulateBehavior: simulateBehavior)
    }
    func listAgents() async throws -> [AgentSummary] { try await base.listAgents() }
    func agentRevisions(id: String) async throws -> [AgentRevisionSnapshot] { try await base.agentRevisions(id: id) }
    func createAgent(id: String, name: String, role: String, workspaceId: String) async throws -> AgentSummary { try await base.createAgent(id: id, name: name, role: role, workspaceId: workspaceId) }
    func updateAgent(id: String, expectedRevision: UInt64, name: String?, role: String?, description: String?, availability: AgentAvailability?, instructions: String?, modelPolicy: String?, inferencePolicy: AgentInferencePolicy?, capabilities: [String]?, knowledgeIds: [String]?, isOrchestrator: Bool?) async throws -> AgentSummary {
        try await base.updateAgent(id: id, expectedRevision: expectedRevision, name: name, role: role, description: description, availability: availability, instructions: instructions, modelPolicy: modelPolicy, inferencePolicy: inferencePolicy, capabilities: capabilities, knowledgeIds: knowledgeIds, isOrchestrator: isOrchestrator)
    }
    func archiveAgent(id: String, expectedRevision: UInt64) async throws -> AgentSummary { try await base.archiveAgent(id: id, expectedRevision: expectedRevision) }
    func restoreAgent(id: String, expectedRevision: UInt64) async throws -> AgentSummary { try await base.restoreAgent(id: id, expectedRevision: expectedRevision) }
    func deleteAgent(id: String) async throws { try await base.deleteAgent(id: id) }
    func addGraphEdge(_ edge: GraphEdge) async throws -> GraphEdge { try await base.addGraphEdge(edge) }
    func updateGraphEdge(fromAgentId: String, toAgentId: String, enabled: Bool?, allowDelegation: Bool?, maxDepth: UInt32?) async throws -> GraphEdge {
        try await base.updateGraphEdge(fromAgentId: fromAgentId, toAgentId: toAgentId, enabled: enabled, allowDelegation: allowDelegation, maxDepth: maxDepth)
    }
    func removeGraphEdge(fromAgentId: String, toAgentId: String) async throws { try await base.removeGraphEdge(fromAgentId: fromAgentId, toAgentId: toAgentId) }
    func listGraphEdges() async throws -> [GraphEdge] { try await base.listGraphEdges() }
    func getGraphLayout() async throws -> [String: NodePosition] { try await base.getGraphLayout() }
    func saveGraphLayout(_ positions: [String: NodePosition]) async throws { try await base.saveGraphLayout(positions) }
    func listKnowledge(scope: String?, query: String?) async throws -> [KnowledgeDocument] { try await base.listKnowledge(scope: scope, query: query) }
    func createKnowledge(title: String, content: String, scope: KnowledgeScope, workspaceId: String?, agentId: String?, sourceAuthority: SourceAuthority) async throws -> KnowledgeDocument {
        try await base.createKnowledge(title: title, content: content, scope: scope, workspaceId: workspaceId, agentId: agentId, sourceAuthority: sourceAuthority)
    }
    func deleteKnowledge(id: String) async throws { try await base.deleteKnowledge(id: id) }
    func listExecutions() async throws -> [ExecutionRecord] { try await base.listExecutions() }
    func submitExecution(agentId: String, prompt: String, routeViaOrchestrator: Bool, requireApproval: Bool, simulateBehavior: String?) async throws -> ExecutionRecord {
        try await base.submitExecution(agentId: agentId, prompt: prompt, routeViaOrchestrator: routeViaOrchestrator, requireApproval: requireApproval, simulateBehavior: simulateBehavior)
    }
    func cancelExecution(id: String) async throws -> ExecutionRecord { try await base.cancelExecution(id: id) }
    func listApprovals() async throws -> [ApprovalRequest] { try await base.listApprovals() }
    func decideApproval(id: String, decision: String, expectedExecutionId: String?, expectedOperation: String?, expectedAgentRevision: UInt64?) async throws -> ApprovalRequest {
        try await base.decideApproval(id: id, decision: decision, expectedExecutionId: expectedExecutionId, expectedOperation: expectedOperation, expectedAgentRevision: expectedAgentRevision)
    }
    func usageSummary() async throws -> UsageSummary { try await base.usageSummary() }
    func listAuditEvents() async throws -> [AuditEntry] { try await base.listAuditEvents() }
    func emergencyStop() async throws -> EmergencyStopResult { try await base.emergencyStop() }
    func resetEmergencyStop() async throws { try await base.resetEmergencyStop() }
    func shutdownDaemon() async throws { try await base.shutdownDaemon() }
    nonisolated func eventStream(afterCursor: UInt64) -> AsyncThrowingStream<SSEEvent, Error> { base.eventStream(afterCursor: afterCursor) }
}

@Suite("SLICE-05 Application Lifecycle, Onboarding & Provider Auth Tests")
@MainActor
struct AppLifecycleTests {
    @Test("Fresh installation presents onboarding welcome and completes full verified OpenAI setup with zero idle inference")
    func freshInstallFullOnboardingToLiveReady() async throws {
        let client = LifecycleFixtureClient()
        let prefs = InMemoryLifecyclePreferencesStore()
        let launcher = StubLauncher(result: .success(LaunchedDaemon(client: client, port: 55100, stateDirectory: "/tmp", reconnected: false)))
        let coordinator = AppLifecycleCoordinator(
            launcher: launcher,
            preferencesStore: prefs,
            browserOpener: { _ in true },
            pollIntervalNs: 10_000_000,
            maxPollDurationSecs: 1
        )

        await coordinator.start()
        #expect(coordinator.state == .onboardingWelcome)

        coordinator.beginOnboardingSetup()
        #expect(coordinator.state == .onboardingProviderSelection)

        await coordinator.startProviderSignIn(providerId: "openai_siwc", inOnboarding: true)
        #expect(coordinator.authFlowState == .connectedVerified(modelCount: 1))

        coordinator.proceedFromProviderAuthToWorkspace()
        #expect(coordinator.state == .onboardingWorkspaceSetup)

        let saved = await coordinator.configureInitialWorkspace(id: "ws-personal", name: "Personal", createStarterSamples: false)
        #expect(saved == true)
        #expect(coordinator.state == .onboardingCompletion)

        await coordinator.completeOnboarding()
        #expect(coordinator.state == .ready(.liveProviderConnected(providerId: "openai_siwc")))
        #expect(prefs.load().onboardingCompleted == true)
        let health = try await client.health()
        #expect(health.idleInferenceCalls == 0)
    }

    @Test("Fresh installation local-only path enters localOnlyNoProvider without claiming live AI")
    func freshInstallLocalOnlyPath() async {
        let client = LifecycleFixtureClient()
        let prefs = InMemoryLifecyclePreferencesStore()
        let launcher = StubLauncher(result: .success(LaunchedDaemon(client: client, port: 55101, stateDirectory: "/tmp", reconnected: false)))
        let coordinator = AppLifecycleCoordinator(launcher: launcher, preferencesStore: prefs)

        await coordinator.start()
        #expect(coordinator.state == .onboardingWelcome)

        coordinator.chooseLocalOnlyFromWelcome()
        #expect(coordinator.state == .onboardingWorkspaceSetup)

        _ = await coordinator.configureInitialWorkspace(id: "ws-default", name: "Local Only", createStarterSamples: false)
        await coordinator.completeOnboarding()
        #expect(coordinator.state == .localOnlyNoProvider)
    }

    @Test("Interrupted onboarding resumes safely at the next incomplete step")
    func interruptedOnboardingResumesSafely() async {
        let client = LifecycleFixtureClient()
        let prefs = InMemoryLifecyclePreferencesStore(
            initial: LifecyclePreferences(onboardingCompleted: false, lastCompletedStep: .providerSelection)
        )
        let launcher = StubLauncher(result: .success(LaunchedDaemon(client: client, port: 55102, stateDirectory: "/tmp", reconnected: true)))
        let coordinator = AppLifecycleCoordinator(launcher: launcher, preferencesStore: prefs)

        await coordinator.start()
        #expect(coordinator.state == .onboardingWorkspaceSetup)
    }

    @Test("Pre-SLICE-05 installation with existing agents migrates without repeating onboarding or modifying data")
    func preSlice05ExistingWorkspaceMigratesAutomatically() async throws {
        let existingAgent = AgentSummary(id: "agent-legacy", name: "Legacy Agent", role: "engineer", workspaceId: "ws-legacy", availability: .active, revision: 2)
        let client = LifecycleFixtureClient(agents: [existingAgent])
        let prefs = InMemoryLifecyclePreferencesStore(initial: LifecyclePreferences(onboardingCompleted: false, lastCompletedStep: nil))
        let launcher = StubLauncher(result: .success(LaunchedDaemon(client: client, port: 55103, stateDirectory: "/tmp", reconnected: true)))
        let coordinator = AppLifecycleCoordinator(launcher: launcher, preferencesStore: prefs)

        await coordinator.start()
        #expect(coordinator.state == .localOnlyNoProvider)
        #expect(prefs.load().onboardingCompleted == true)
        let agents = try await client.listAgents()
        #expect(agents.count == 1)
        #expect(agents.first?.id == "agent-legacy")
    }

    @Test("Returning user with revoked OpenAI enters providerReconnectionRequired and can continue locally without losing data")
    func returningUserRevokedProviderRequiresReconnection() async throws {
        let existingAgent = AgentSummary(
            id: "agent-1",
            name: "Assistant",
            role: "general",
            workspaceId: "ws-default",
            availability: .active,
            revision: 1,
            inferencePolicy: AgentInferencePolicy(providerId: "openai_siwc", modelId: "gpt-4.1-mini")
        )
        let revokedOpenAI = ProviderDescriptor(
            id: "openai_siwc",
            displayName: "OpenAI",
            isSimulated: false,
            enabled: true,
            status: "revoked",
            authState: "revoked",
            availabilityCategory: "reconnection_required",
            inferenceEligible: false,
            verificationState: "unverified"
        )
        let client = LifecycleFixtureClient(agents: [existingAgent], openAIState: revokedOpenAI)
        let prefs = InMemoryLifecyclePreferencesStore(
            initial: LifecyclePreferences(onboardingCompleted: true, selectedProviderPreference: "openai_siwc")
        )
        let launcher = StubLauncher(result: .success(LaunchedDaemon(client: client, port: 55104, stateDirectory: "/tmp", reconnected: true)))
        let coordinator = AppLifecycleCoordinator(launcher: launcher, preferencesStore: prefs)

        await coordinator.start()
        guard case .providerReconnectionRequired(let ctx) = coordinator.state else {
            Issue.record("Expected providerReconnectionRequired, got \(coordinator.state)")
            return
        }
        #expect(ctx.authState == "revoked")

        coordinator.continueLocallyDespiteReconnection()
        #expect(coordinator.state == .localOnlyNoProvider)
        #expect((try await client.listAgents()).count == 1)
    }

    @Test("Auth failure paths: denied consent, vault unavailable, browser open failure, cancellation, and unverified login never claim connected")
    func providerAuthFailureAndUnverifiedPaths() async {
        let client = LifecycleFixtureClient()
        let prefs = InMemoryLifecyclePreferencesStore()
        let launcher = StubLauncher(result: .success(LaunchedDaemon(client: client, port: 55105, stateDirectory: "/tmp", reconnected: false)))

        // 1. Browser open failure
        let failingBrowserCoordinator = AppLifecycleCoordinator(
            launcher: launcher,
            preferencesStore: prefs,
            browserOpener: { _ in false },
            pollIntervalNs: 10_000_000,
            maxPollDurationSecs: 1
        )
        await failingBrowserCoordinator.start()
        await failingBrowserCoordinator.startProviderSignIn(providerId: "openai_siwc", inOnboarding: true)
        guard case .failed = failingBrowserCoordinator.authFlowState else {
            Issue.record("Expected failed state when browser fails to open")
            return
        }

        // 2. Denied consent
        await client.setOAuthScript(.deniedConsent)
        let coordinator = AppLifecycleCoordinator(
            launcher: launcher,
            preferencesStore: prefs,
            browserOpener: { _ in true },
            pollIntervalNs: 10_000_000,
            maxPollDurationSecs: 1
        )
        await coordinator.start()
        await coordinator.startProviderSignIn(providerId: "openai_siwc", inOnboarding: true)
        guard case .failed(let deniedReason, let isVault) = coordinator.authFlowState else {
            Issue.record("Expected failed state on denied consent")
            return
        }
        #expect(deniedReason.contains("access_denied"))
        #expect(isVault == false)

        // 3. Vault unavailable
        await client.setOAuthScript(.vaultUnavailable)
        await coordinator.startProviderSignIn(providerId: "openai_siwc", inOnboarding: true)
        guard case .failed(_, let isVaultErr) = coordinator.authFlowState else {
            Issue.record("Expected failed state on vault unavailable")
            return
        }
        #expect(isVaultErr == true)

        // 4. Authenticated but verification failed -> NEVER connectedVerified
        await client.setOAuthScript(.succeedButVerificationFails)
        await coordinator.startProviderSignIn(providerId: "openai_siwc", inOnboarding: true)
        guard case .authenticatedUnverified = coordinator.authFlowState else {
            Issue.record("Expected authenticatedUnverified, got \(coordinator.authFlowState)")
            return
        }

        // 5. Cancellation calls runtime cancel endpoint
        await coordinator.cancelProviderSignIn(providerId: "openai_siwc", inOnboarding: true)
        #expect(coordinator.authFlowState == .cancelled)
        #expect(await client.getCancelCalls() == 1)
    }

    @Test("Runtime unavailable does not silently fall back to simulation; explicit opt-in works")
    func runtimeUnavailableNeverSilentlyFallsBack() async {
        let prefs = InMemoryLifecyclePreferencesStore()
        let failingLauncher = StubLauncher(result: .failure(RuntimeLaunchError.binaryNotFound))
        let coordinator = AppLifecycleCoordinator(launcher: failingLauncher, preferencesStore: prefs)

        await coordinator.start()
        guard case .runtimeUnavailable(let ctx) = coordinator.state else {
            Issue.record("Expected runtimeUnavailable, got \(coordinator.state)")
            return
        }
        #expect(ctx.binaryMissing == true)
        #expect(coordinator.isUsingExplicitSimulation == false)

        await coordinator.enterExplicitDevelopmentSimulation(mockClient: MockRuntimeClient())
        #expect(coordinator.state == .ready(.explicitDevelopmentSimulation))
        #expect(coordinator.isUsingExplicitSimulation == true)
    }

    @Test("Disconnecting OpenAI revokes credentials via runtime and preserves local agents and knowledge")
    func disconnectProviderPreservesLocalWorkspace() async throws {
        let agent = AgentSummary(id: "agent-keep", name: "Keep Me", role: "worker", workspaceId: "ws-default", availability: .active, revision: 1)
        let doc = KnowledgeDocument(id: "know-keep", title: "Important Note", content: "Do not delete", scope: .workspace, workspaceId: "ws-default")
        let connectedOpenAI = ProviderDescriptor(
            id: "openai_siwc",
            displayName: "OpenAI",
            isSimulated: false,
            enabled: true,
            status: "authorized_online",
            authState: "authorized",
            availabilityCategory: "connected",
            inferenceEligible: true,
            verificationState: "verified"
        )
        let client = LifecycleFixtureClient(agents: [agent], knowledge: [doc], openAIState: connectedOpenAI)
        let prefs = InMemoryLifecyclePreferencesStore(
            initial: LifecyclePreferences(onboardingCompleted: true, selectedProviderPreference: "openai_siwc")
        )
        let launcher = StubLauncher(result: .success(LaunchedDaemon(client: client, port: 55106, stateDirectory: "/tmp", reconnected: true)))
        let coordinator = AppLifecycleCoordinator(launcher: launcher, preferencesStore: prefs)

        await coordinator.start()
        #expect(coordinator.state == .ready(.liveProviderConnected(providerId: "openai_siwc")))

        await coordinator.disconnectProvider(providerId: "openai_siwc")
        #expect(await client.getRevokeCalls() == 1)
        #expect(coordinator.state == .localOnlyNoProvider)
        #expect((try await client.listAgents()).count == 1)
        #expect((try await client.listKnowledge(scope: nil, query: nil)).count == 1)
    }

    @Test("Legacy and SLICE-05 ProviderDescriptor and WorkspacesResponse JSON decode cleanly")
    func contractParityForSlice05() throws {
        let legacyProviderJSON = """
        {
          "id": "openai_siwc",
          "display_name": "OpenAI",
          "is_simulated": false,
          "enabled": false,
          "status": "disabled_gated",
          "auth_state": "gate_blocked",
          "supports_streaming": true,
          "vault_backend": "macos_keychain",
          "models": []
        }
        """
        let decoded = try JSONDecoder().decode(ProviderDescriptor.self, from: Data(legacyProviderJSON.utf8))
        #expect(decoded.availabilityCategory == "disabled_gated")
        #expect(decoded.inferenceEligible == false)

        let wsJSON = """
        {
          "workspaces": [
            {
              "id": "ws-default",
              "name": "Personal Workspace",
              "description": "",
              "agent_count": 2,
              "conversation_count": 1,
              "knowledge_count": 3,
              "is_default": true,
              "created_at_ms": 100,
              "updated_at_ms": 200
            }
          ],
          "default_workspace_id": "ws-default",
          "has_existing_data": true
        }
        """
        let wsResp = try JSONDecoder().decode(WorkspacesResponse.self, from: Data(wsJSON.utf8))
        #expect(wsResp.hasExistingData == true)
        #expect(wsResp.workspaces.first?.agentCount == 2)
    }
}
