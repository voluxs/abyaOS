import Foundation
import HarnessClient
import HarnessContracts
@testable import HarnessIOSCore
import Testing

@Suite("IOS-01A HarnessIOSCore Companion Tests")
struct HarnessIOSCoreTests {
    @MainActor
    private func makeHarness(
        hasCompletedSetup: Bool = true,
        streamChunkDelayNs: UInt64 = 5_000_000
    ) async -> (SimulatedIOSRuntimeClient, InMemoryIOSPreferencesStore, IOSLifecycleCoordinator, IOSCompanionViewModel) {
        let client = SimulatedIOSRuntimeClient(streamChunkDelayNs: streamChunkDelayNs)
        await client.seedStarterFixtures()
        let prefs = InMemoryIOSPreferencesStore(initial: IOSPreferences(hasCompletedSetup: hasCompletedSetup))
        let lifecycle = IOSLifecycleCoordinator(client: client, preferencesStore: prefs)
        let vm = IOSCompanionViewModel(
            client: client,
            lifecycle: lifecycle,
            preferencesStore: prefs,
            appInfo: IOSAppInfo()
        )
        return (client, prefs, lifecycle, vm)
    }

    @Test("Zero idle inference during setup, navigation, agent inspection, and quick config")
    @MainActor
    func zeroIdleInferenceInvariant() async throws {
        let (client, _, _, vm) = await makeHarness(hasCompletedSetup: false)
        await vm.bootstrap()
        #expect(vm.lifecycle.state == .firstTimeSetup)

        await vm.completeSetupAndLoad(mode: .simulatedDevelopment)
        #expect(vm.lifecycle.state == .ready(.simulatedDevelopment))

        vm.selectedTab = .studio
        if let firstAgent = vm.agents.first {
            await vm.selectAgent(firstAgent.id)
            await vm.toggleAgentAvailability(firstAgent)
            if let refreshed = vm.agents.first(where: { $0.id == firstAgent.id }) {
                await vm.updateAgentQuickConfig(
                    agent: refreshed,
                    modelPolicy: "sim/general-v1",
                    instructions: "Updated mobile instructions."
                )
            }
        }
        vm.selectedTab = .system
        await vm.refreshAll()

        let submissions = await client.recordedInferenceSubmissionCount()
        #expect(submissions == 0)
        #expect(vm.health?.idleInferenceCalls == 0)
    }

    @Test("Agent selection, conversation navigation, and simulated multi-turn conversation")
    @MainActor
    func multiTurnConversationFlow() async throws {
        let (client, _, _, vm) = await makeHarness(streamChunkDelayNs: 1_000_000)
        await vm.bootstrap()

        await vm.selectAgent("agent-assistant")
        await vm.createNewConversation()
        let convId = try #require(vm.selectedConversationId)

        vm.composerText = "First mobile turn"
        await vm.sendMessage()
        try await Task.sleep(nanoseconds: 40_000_000)
        await vm.selectConversation(convId)

        vm.composerText = "Second mobile turn"
        await vm.sendMessage()
        try await Task.sleep(nanoseconds: 40_000_000)
        await vm.selectConversation(convId)

        let detail = try #require(vm.activeConversation)
        #expect(detail.messages.count == 4)
        #expect(detail.messages[0].role == "user")
        #expect(detail.messages[0].content == "First mobile turn")
        #expect(detail.messages[2].content == "Second mobile turn")
        let submissions = await client.recordedInferenceSubmissionCount()
        #expect(submissions == 2)
    }

    @Test("Observable streaming and active execution cancellation")
    @MainActor
    func streamingAndCancellation() async throws {
        let (_, _, _, vm) = await makeHarness(streamChunkDelayNs: 40_000_000)
        await vm.bootstrap()
        await vm.selectAgent("agent-assistant")
        await vm.createNewConversation()

        vm.composerText = "Stream this response and cancel"
        await vm.sendMessage()

        let execId = try #require(vm.activeStreamingExecutionId)
        await vm.cancelActiveExecution()

        #expect(vm.activeStreamingExecutionId == nil)
        #expect(vm.executions.first(where: { $0.id == execId })?.status == .cancelled)
    }

    @Test("Background and foreground lifecycle transitions without unauthorized inference")
    @MainActor
    func backgroundForegroundTransitions() async throws {
        let (client, _, lifecycle, vm) = await makeHarness()
        await vm.bootstrap()
        #expect(lifecycle.state == .ready(.simulatedDevelopment))

        await vm.handleScenePhaseChange(.background)
        #expect(lifecycle.isInBackground == true)

        await vm.handleScenePhaseChange(.active)
        #expect(lifecycle.isInBackground == false)
        #expect(lifecycle.state == .ready(.simulatedDevelopment))

        let submissions = await client.recordedInferenceSubmissionCount()
        #expect(submissions == 0)
    }

    @Test("Lifecycle states: unpaired, disconnected, incompatible version, unauthorized, and revoked")
    @MainActor
    func lifecycleFailureAndEdgeStates() async throws {
        let (_, _, lifecycle, vm) = await makeHarness(hasCompletedSetup: false)
        await vm.bootstrap()
        #expect(lifecycle.state == .firstTimeSetup)

        await vm.completeSetupAndLoad(mode: .remoteUnconfigured)
        #expect(lifecycle.state == .unpaired)

        await vm.switchToSimulatedDevelopment()
        #expect(lifecycle.state == .ready(.simulatedDevelopment))

        await vm.simulateFault(.disconnected("Host unreachable"))
        if case .disconnected(let reason, _) = lifecycle.state {
            #expect(reason.contains("Host unreachable"))
        } else {
            Issue.record("Expected disconnected state, got \(lifecycle.state)")
        }

        await vm.simulateFault(.unauthorized)
        if case .unauthorized = lifecycle.state {
            // expected
        } else {
            Issue.record("Expected unauthorized state, got \(lifecycle.state)")
        }

        await vm.simulateFault(.revoked)
        if case .revoked = lifecycle.state {
            // expected
        } else {
            Issue.record("Expected revoked state, got \(lifecycle.state)")
        }

        await vm.simulateFault(.incompatibleContract("agents/v99"))
        if case .versionIncompatible(_, let actual, let required) = lifecycle.state {
            #expect(actual == "agents/v99")
            #expect(required == ContractVersion.v1Draft)
        } else {
            Issue.record("Expected versionIncompatible state, got \(lifecycle.state)")
        }
    }

    @Test("Failed message send does not auto-resubmit; manual retry works explicitly")
    @MainActor
    func failedSendNoAutoResubmit() async throws {
        let (client, _, _, vm) = await makeHarness(streamChunkDelayNs: 1_000_000)
        await vm.bootstrap()
        await vm.selectAgent("agent-assistant")
        await vm.createNewConversation()

        await client.setFaultMode(.failNextMessageSend("Temporary transport timeout"))
        vm.composerText = "Important prompt"
        await vm.sendMessage()

        #expect(vm.lastFailedPrompt == "Important prompt")
        #expect(vm.sendErrorMessage != nil)
        let countAfterFailure = await client.recordedInferenceSubmissionCount()
        #expect(countAfterFailure == 0)

        await vm.retryLastFailedPrompt()
        try await Task.sleep(nanoseconds: 40_000_000)
        #expect(vm.lastFailedPrompt == nil)
        let countAfterManualRetry = await client.recordedInferenceSubmissionCount()
        #expect(countAfterManualRetry == 1)
    }

    @Test("Mid-stream disconnect does not cancel host execution or duplicate submission")
    @MainActor
    func midStreamDisconnectPreservesHostExecution() async throws {
        let (client, _, lifecycle, vm) = await makeHarness(streamChunkDelayNs: 15_000_000)
        await vm.bootstrap()
        await vm.selectAgent("agent-assistant")
        await vm.createNewConversation()

        await client.setFaultMode(.dropStreamMidFlight)
        vm.composerText = "Continue on host if network drops"
        await vm.sendMessage()

        try await Task.sleep(nanoseconds: 120_000_000)

        if case .disconnected(_, let hadActive) = lifecycle.state {
            #expect(hadActive == true)
        } else {
            Issue.record("Expected disconnected state with hadActiveExecution == true, got \(lifecycle.state)")
        }

        // Reconnect and verify the host execution finished (was NOT cancelled) and only 1 submission occurred.
        await vm.reconnectAndRefresh()
        #expect(lifecycle.state == .ready(.simulatedDevelopment))
        let hostExecs = try await client.listExecutions()
        #expect(hostExecs.first?.status == .completed)
        let submissions = await client.recordedInferenceSubmissionCount()
        #expect(submissions == 1)
    }

    @Test("Expired approvals are non-actionable and rejected by authoritative client")
    @MainActor
    func approvalExpiryAndBindingNegativeTests() async throws {
        let (client, _, _, vm) = await makeHarness()
        await vm.bootstrap()

        let expired = try #require(vm.approvals.first(where: { $0.id == "appr-starter-expired" }))
        #expect(vm.isApprovalActionable(expired) == false)

        await #expect(throws: RuntimeClientError.self) {
            _ = try await client.decideApproval(
                id: expired.id,
                decision: "approve",
                expectedExecutionId: expired.executionId,
                expectedOperation: expired.operation,
                expectedAgentRevision: expired.agentRevision
            )
        }

        let pending = try #require(vm.approvals.first(where: { $0.id == "appr-starter-pending" }))
        #expect(vm.isApprovalActionable(pending) == true)

        // Binding mismatch must fail closed.
        await #expect(throws: RuntimeClientError.self) {
            _ = try await client.decideApproval(
                id: pending.id,
                decision: "approve",
                expectedExecutionId: "exec-wrong-id",
                expectedOperation: pending.operation,
                expectedAgentRevision: pending.agentRevision
            )
        }

        // Valid approval succeeds.
        await vm.decideApproval(pending, approve: true)
        #expect(vm.approvals.first(where: { $0.id == pending.id })?.status == .approved)
    }

    @Test("Credential redaction and preference persistence across app restarts")
    @MainActor
    func redactionAndPreferencePersistence() async throws {
        let suite = "local.abya.abyaAgent.ios.tests.\(UUID().uuidString)"
        let store1 = UserDefaultsIOSPreferencesStore(suiteName: suite)
        defer {
            store1.reset()
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }

        let dirty = IOSPreferences(
            hasCompletedSetup: true,
            selectedTab: .studio,
            selectedAgentId: "agent-engineer",
            selectedConversationId: "conv-starter-1",
            connectionMode: .simulatedDevelopment,
            configuredHostLabel: "Bearer " + "secret_token_1234567890abcdef"
        )
        store1.save(dirty)

        // Simulate app relaunch / in-place update reading from same UserDefaults suite.
        let store2 = UserDefaultsIOSPreferencesStore(suiteName: suite)
        let loaded = store2.load()
        #expect(loaded.hasCompletedSetup == true)
        #expect(loaded.selectedTab == .studio)
        #expect(loaded.selectedAgentId == "agent-engineer")
        #expect(loaded.configuredHostLabel.isEmpty)

        let rawNote = "Token " + "sk-" + "1234567890abcdefghij at /Users/exampleuser/secret"
        #expect(IOSRedactor.containsSensitiveMaterial(rawNote) == true)
        let redacted = IOSRedactor.redact(rawNote)
        #expect(!redacted.contains("sk-1234567890"))
        #expect(!redacted.contains("/Users/exampleuser/"))
    }
}

@MainActor
extension HarnessIOSCoreTests {
    @Test func switchesDuringConcurrentStreams() async throws {
        let (client, _, _, vm) = await makeHarness(streamChunkDelayNs: 30_000_000_000)
        await vm.bootstrap()
        await vm.openCommand()
        let admin = try #require(vm.selectedConversationId)
        #expect(vm.selectedAgent?.isOrchestrator == true)
        #expect(await client.recordedInferenceSubmissionCount() == 0)
        vm.composerText = "admin"
        await vm.sendMessage()
        let first = try #require(vm.activeStreamingExecutionId)
        vm.composerText = "private"
        await vm.startChat(with: "agent-assistant")
        #expect(vm.composerText.isEmpty && vm.activeStreamingExecutionId == nil)
        vm.setDraft("late edit", in: admin)
        await vm.sendMessage(in: admin)
        #expect(vm.composerText.isEmpty)
        vm.composerText = "specialist"
        await vm.sendMessage()
        let second = try #require(vm.activeStreamingExecutionId)
        #expect(first != second)
        vm.composerText = "second draft"
        await vm.selectConversation(admin)
        #expect(vm.composerText == "private")
        #expect(vm.activeStreamingExecutionId == first)
        await vm.cancelActiveExecution()
        #expect(try await client.listExecutions().first { $0.id == second }?.status == .running)
        await vm.cancelExecution(id: second)
        #expect(await client.recordedInferenceSubmissionCount() == 2)
        vm.stopEventStream()
    }

    @Test func staleDetailCannotReplaceNavigation() async throws {
        let (client, _, _, vm) = await makeHarness()
        await vm.bootstrap()
        await vm.openCommand()
        let admin = try #require(vm.selectedConversationId)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        await client.delayNextDetail {
            signal.finish()
            for await _ in resume {}
        }
        let stale = Task { await vm.selectConversation("conv-starter-1") }
        for await _ in started {}
        await vm.selectConversation(admin)
        release.finish()
        await stale.value
        #expect(vm.activeConversation?.conversation.id == admin)
        #expect(await client.recordedInferenceSubmissionCount() == 0)
        vm.stopEventStream()
    }

    @Test func timeoutRequiresReceiptReconciliation() async throws {
        let (client, _, _, vm) = await makeHarness()
        await vm.bootstrap()
        await vm.openCommand()
        await client.setFaultMode(.loseNextReceiptAndDisconnect)
        vm.composerText = "once"
        await vm.sendMessage()
        #expect(vm.submission == .unknown)
        await vm.retryLastFailedPrompt()
        await vm.sendMessage()
        await vm.handleScenePhaseChange(.background)
        #expect(!vm.current)
        await client.setFaultMode(.none)
        await vm.handleScenePhaseChange(.active)
        let id = try #require(try await client.listExecutions().first?.id)
        #expect(vm.submission == .accepted(id))
        #expect(vm.composerText.isEmpty)
        #expect(await client.recordedInferenceSubmissionCount() == 1)
        vm.stopEventStream()
    }

    @Test func replayAndCursorBounds() async throws {
        let (client, _, _, vm) = await makeHarness()
        await vm.bootstrap()
        vm.stopEventStream()
        let event = SSEEvent(id: "1", event: "execution.delta", data: "{}")
        try await vm.consume(event)
        try await vm.consume(event)
        try await vm.consume(SSEEvent(id: "0", event: "execution.delta", data: "{}"))
        await #expect(throws: RuntimeClientError.cursorExpired) {
            try await vm.consume(SSEEvent(id: "3", event: "execution.delta", data: "{}"))
        }
        var stream = client.eventStream(afterCursor: 99).makeAsyncIterator()
        do {
            _ = try await stream.next()
            Issue.record("Expected cursor reset")
        } catch { #expect(error as? RuntimeClientError == .cursorExpired) }
        #expect(await client.recordedInferenceSubmissionCount() == 0)
    }

    @Test func receiptReplayAndCancellationFinality() async throws {
        let (client, _, _, vm) = await makeHarness()
        let id = UUID()
        func submit() async throws -> ExecutionRecord {
            try await client.submit(id: id, conversationId: "conv-starter-1", content: "one",
                routeViaOrchestrator: false, requireApproval: true, simulateBehavior: nil)
        }
        let work = try await submit()
        #expect(try await submit().id == work.id)
        #expect(await client.recordedInferenceSubmissionCount() == 1)
        let approval = try #require(work.approvalId)
        _ = try await client.cancelExecution(id: work.id)
        await #expect(throws: RuntimeClientError.self) {
            try await client.decideApproval(id: approval, decision: "approve")
        }
        _ = try await client.emergencyStop()
        await #expect(throws: RuntimeClientError.self) {
            try await client.decideApproval(id: "appr-starter-pending", decision: "approve")
        }
        await vm.bootstrap()
        #expect(vm.pendingActionableApprovals.isEmpty)
        #expect(vm.executions.allSatisfy { $0.status == .cancelled })
        vm.stopEventStream()
    }

    @Test func conflictsAndDenials() async throws {
        let (client, _, _, vm) = await makeHarness()
        await vm.bootstrap()
        let pending = try #require(vm.pendingActionableApprovals.first)
        await vm.decideApproval(pending, approve: false)
        #expect(vm.approvals.first { $0.id == pending.id }?.status == .denied)
        let old = try #require(vm.selectedAgent)
        await vm.toggleAgentAvailability(old)
        await vm.updateAgentQuickConfig(agent: old, modelPolicy: old.modelPolicy, instructions: "conflict")
        #expect(vm.configErrors[old.id] != nil)
        await vm.simulateFault(.incompatibleContract("unsupported"))
        let revision = vm.selectedAgent?.revision
        await vm.toggleAgentAvailability(try #require(vm.selectedAgent))
        #expect(try await client.listAgents().first { $0.id == old.id }?.revision == revision)
        #expect(await client.recordedInferenceSubmissionCount() == 0)
        vm.stopEventStream()
    }
}

@MainActor
extension HarnessIOSCoreTests {
    @Test func approvalResultAndLatestPreview() async throws {
        let (client, _, _, vm) = await makeHarness()
        await vm.bootstrap()
        await vm.openCommand()
        let conversation = try #require(vm.selectedConversationId)
        for approved in [true, false] {
            vm.requireApprovalForNextSend = true
            vm.composerText = "approval"
            await vm.sendMessage()
            let request = try #require(vm.pendingActionableApprovals.first { $0.operation == "simulated_mobile_action" })
            await vm.decideApproval(request, approve: approved)
            let detail = try await client.getConversation(id: conversation)
            let result = try #require(detail.messages.last)
            #expect(result.status == (approved ? "complete" : "cancelled"))
            #expect(detail.conversation.lastMessagePreview == result.content)
            #expect(vm.activeConversation?.messages.last?.content == result.content)
        }
        vm.stopEventStream()
    }

    @Test func automaticResumeAfterInterruption() async throws {
        let (client, _, _, vm) = await makeHarness()
        await vm.bootstrap()
        for _ in 0..<1000 where !(await client.hasSubscriber) { await Task.yield() }
        #expect(await client.hasSubscriber)
        await client.interruptUpdates()
        for _ in 0..<100 where !(await client.hasSubscriber) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await client.hasSubscriber)
        #expect(vm.current && vm.interruptionNotice == nil)
        #expect(await client.recordedInferenceSubmissionCount() == 0)
        vm.stopEventStream()
    }

    @Test func noImplicitAdministrator() async throws {
        let (client, _, _, vm) = await makeHarness()
        let admin = try #require(try await client.listAgents().first { $0.isOrchestrator })
        _ = try await client.updateAgent(id: admin.id, expectedRevision: admin.revision, name: nil,
            role: nil, description: nil, availability: nil, instructions: nil, modelPolicy: nil,
            inferencePolicy: nil, capabilities: nil, knowledgeIds: nil, isOrchestrator: false)
        await vm.bootstrap()
        await vm.openCommand()
        #expect(vm.selectedAgent == nil && vm.commandPath.isEmpty)
        #expect(await client.recordedInferenceSubmissionCount() == 0)
        vm.stopEventStream()
    }
}

@MainActor
extension HarnessIOSCoreTests {
    @Test func olderDecisionPreservesLaterTurn() async throws {
        let (client, _, _, vm) = await makeHarness()
        let first = try await client.sendConversationMessage(conversationId: "conv-starter-1",
            content: "first", requireApproval: true)
        let next = try await client.sendConversationMessage(conversationId: "conv-starter-1", content: "latest")
        let id = try #require(first.approvalId)
        _ = try await client.decideApproval(id: id, decision: "approve")
        let detail = try await client.getConversation(id: "conv-starter-1")
        #expect(detail.conversation.lastMessagePreview == next.output)
        #expect(detail.messages.last?.executionId == next.id)
        await #expect(throws: RuntimeClientError.self) { try await client.cancelExecution(id: first.id) }
        vm.stopEventStream()
    }

    @Test func boundedReplayExpiresAndResumes() async throws {
        let (client, _, _, _) = await makeHarness()
        for _ in 0..<129 {
            let work = try await client.sendConversationMessage(conversationId: "conv-starter-1",
                content: "fixture", requireApproval: true)
            _ = try await client.cancelExecution(id: work.id)
        }
        let cursor = try #require(try await client.health().cursor)
        var expired = client.eventStream(afterCursor: 0).makeAsyncIterator()
        do {
            _ = try await expired.next()
            Issue.record("Expected replay eviction")
        } catch { #expect(error as? RuntimeClientError == .cursorExpired) }
        var replay = client.eventStream(afterCursor: cursor - 1).makeAsyncIterator()
        #expect(try await replay.next()?.id == String(cursor))
    }
}

@MainActor
extension HarnessIOSCoreTests {
    @Test func explicitOwnerMemoryIsScopedAndReversible() async throws {
        let (client, _, _, vm) = await makeHarness()
        await vm.bootstrap()
        let admin = try #require(vm.selectedAgent)
        let peer = try #require(vm.agents.first { $0.id == "agent-assistant" })
        let other = try #require(vm.agents.first { $0.id == "agent-engineer" })
        try await vm.remember("I prefer concise answers", for: admin, workspace: false)
        try await vm.remember("Use Portuguese", for: admin, workspace: true)
        #expect(vm.memories.filter { $0.isMemory(for: admin) }.count == 2)
        #expect(vm.memories.filter { $0.isMemory(for: other) }.isEmpty)
        let shared = try #require(vm.memories.first { $0.isMemory(for: peer) })
        let personal = try #require(vm.memories.first { $0.scope == .agent })
        await #expect(throws: RuntimeClientError.self) { try await vm.forget(personal, for: peer) }
        await #expect(throws: RuntimeClientError.self) { try await vm.remember("", for: peer, workspace: false) }
        #expect(await client.recordedInferenceSubmissionCount() == 0)
        await vm.startChat(with: peer.id)
        vm.composerText = "Hello"
        await vm.sendMessage()
        #expect(vm.executions.first?.retrievedKnowledgeIds == [shared.id])
        try await vm.forget(shared, for: admin)
        #expect(vm.memories == [personal])
        vm.stopEventStream()
    }

    @Test func makeStarterSeedsSynchronouslyWithoutRace() async throws {
        let client = SimulatedIOSRuntimeClient.makeStarter(streamChunkDelayNs: 1_000_000)
        let agents = try await client.listAgents()
        #expect(agents.count == 3)
    }

    @Test func consumeHandlesLiveRustOutputFragmentEvents() async throws {
        let (_, _, _, vm) = await makeHarness(streamChunkDelayNs: 40_000_000)
        await vm.bootstrap()
        await vm.selectAgent("agent-assistant")
        _ = await vm.createNewConversation()
        vm.composerText = "Test output_fragment"
        await vm.sendMessage()
        let execId = try #require(vm.activeStreamingExecutionId)

        let frag1 = SSEEvent(id: "10", event: "output_fragment", data: "{\"execution_id\":\"\(execId)\",\"text\":\"Hello \"}")
        let frag2 = SSEEvent(id: "11", event: "output_fragment", data: "{\"execution_id\":\"\(execId)\",\"text\":\"OpenAI\"}")
        try await vm.consume(frag1)
        try await vm.consume(frag2)
        #expect(vm.streamingDraftText.contains("Hello OpenAI"))
        await vm.cancelActiveExecution()
        vm.stopEventStream()
    }
}
