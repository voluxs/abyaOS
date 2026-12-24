import HarnessClient
import HarnessContracts
import HarnessIOSCore
import XCTest

final class AbyaAgentIOSTests: XCTestCase {
    @MainActor
    func testAppInfoAndBootstrapZeroIdleInference() async throws {
        let client = SimulatedIOSRuntimeClient(streamChunkDelayNs: 2_000_000)
        await client.seedStarterFixtures()
        let prefs = InMemoryIOSPreferencesStore(initial: IOSPreferences(hasCompletedSetup: true))
        let lifecycle = IOSLifecycleCoordinator(client: client, preferencesStore: prefs)
        let vm = IOSCompanionViewModel(
            client: client,
            lifecycle: lifecycle,
            preferencesStore: prefs,
            appInfo: IOSAppInfo()
        )

        await vm.bootstrap()

        XCTAssertEqual(vm.appInfo.displayName, "abya")
        XCTAssertEqual(vm.lifecycle.state, .ready(.simulatedDevelopment))
        XCTAssertFalse(vm.agents.isEmpty)
        let count = await client.recordedInferenceSubmissionCount()
        XCTAssertEqual(count, 0)
        XCTAssertEqual(vm.health?.idleInferenceCalls, 0)
    }

    @MainActor
    func testSimulatedStreamingAndCancellationOnIOS() async throws {
        let client = SimulatedIOSRuntimeClient(streamChunkDelayNs: 25_000_000)
        await client.seedStarterFixtures()
        let prefs = InMemoryIOSPreferencesStore(initial: IOSPreferences(hasCompletedSetup: true))
        let lifecycle = IOSLifecycleCoordinator(client: client, preferencesStore: prefs)
        let vm = IOSCompanionViewModel(client: client, lifecycle: lifecycle, preferencesStore: prefs)

        await vm.bootstrap()
        await vm.createNewConversation()
        vm.composerText = "Test iOS streaming cancellation"
        await vm.sendMessage()

        XCTAssertNotNil(vm.activeStreamingExecutionId)
        await vm.cancelActiveExecution()
        XCTAssertNil(vm.activeStreamingExecutionId)
        XCTAssertTrue(vm.executions.contains(where: { $0.status == .cancelled }))
    }

    @MainActor
    func testScopedMemoryAcrossChatsAndForeground() async throws {
        let client = SimulatedIOSRuntimeClient(streamChunkDelayNs: 2_000_000)
        await client.seedStarterFixtures()
        let prefs = InMemoryIOSPreferencesStore(initial: IOSPreferences(hasCompletedSetup: true))
        let lifecycle = IOSLifecycleCoordinator(client: client, preferencesStore: prefs)
        let vm = IOSCompanionViewModel(client: client, lifecycle: lifecycle, preferencesStore: prefs)
        await vm.bootstrap()
        defer { vm.stopEventStream() }
        let admin = try XCTUnwrap(vm.selectedAgent)
        let assistant = try XCTUnwrap(vm.agents.first { $0.id == "agent-assistant" })
        let specialist = try XCTUnwrap(vm.agents.first { $0.id == "agent-engineer" })
        try await vm.remember("Fixture: concise replies", for: admin, workspace: false)
        try await vm.remember("Fixture: Portuguese", for: admin, workspace: true)
        await vm.handleScenePhaseChange(.background)
        await vm.handleScenePhaseChange(.active)
        XCTAssertEqual(vm.memories.filter { $0.isMemory(for: admin) }.count, 2)
        XCTAssertFalse(vm.memories.contains { $0.isMemory(for: specialist) })
        let shared = try XCTUnwrap(vm.memories.first { $0.isMemory(for: assistant) })
        let idle = await client.recordedInferenceSubmissionCount()
        XCTAssertEqual(idle, 0)
        await vm.startChat(with: assistant.id)
        vm.composerText = "First fixture turn"
        await vm.sendMessage()
        XCTAssertEqual(vm.executions.first?.retrievedKnowledgeIds, [shared.id])
        try await vm.forget(shared, for: admin)
        await vm.startChat(with: assistant.id)
        vm.composerText = "Second fixture turn"
        await vm.sendMessage()
        XCTAssertEqual(vm.executions.first?.retrievedKnowledgeIds, [])
        XCTAssertEqual(vm.memories.count, 1)
        let total = await client.recordedInferenceSubmissionCount()
        XCTAssertEqual(total, 2)
    }

    @MainActor
    func testPairingRejectsInvalidCodeWithoutConnecting() {
        let receiver = CompanionReceiver()
        receiver.connect("abya-read:invalid")
        XCTAssertNotNil(receiver.notice)
        XCTAssertFalse(receiver.connected)
        XCTAssertNil(receiver.snapshot)
        receiver.close()
        XCTAssertNil(receiver.confirmation)
        XCTAssertNil(receiver.receivedAt)
    }
}
