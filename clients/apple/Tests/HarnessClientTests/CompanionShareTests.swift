#if os(macOS)
import Foundation
import Testing
import HarnessContracts
@testable import HarnessClient

@MainActor
@Suite(.serialized)
struct CompanionShareTests {
    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<250 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw ShareFailure.closed
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ABYA_TEST_PRIVATE_WIFI"] == "1"))
    func privateInvitationBindsAndStops() async throws {
        let host = CompanionHost()
        defer { host.stop() }
        let address = try #require(CompanionHost.wifiAddress())
        try host.startPrivateShare { throw ShareFailure.invalid }
        try await until { host.invitation != nil || host.notice != nil }
        let ticket = try ShareTicket.parse(try #require(host.invitation))
        #expect(ticket.address == address)
        #expect(host.confirmation == nil && !host.sharing)
        host.stop()
        #expect(host.invitation == nil && !host.sharing)
    }

    @Test func ticketRestrictions() throws {
        for address in ["127.0.0.1","0.0.0.0","169.254.1.5","8.8.8.8","172.32.0.1","10.1.1.1.example"] {
            #expect(!ShareTicket.privateAddress(address))
        }
        let bytes = Data(repeating: 1, count: 32)
        for (version, expiry) in [(1, -1.0), (2, 60.0), (1, 600.0)] {
            let code = try ShareTicket(version: version, address: "192.168.1.4", port: 5555,
                fingerprint: bytes, challenge: bytes, expiry: .now.addingTimeInterval(expiry)).encode()
            #expect(throws: ShareFailure.self) { try ShareTicket.parse(code) }
        }
    }

    @Test func oversizedSnapshotAndStoppedRead() async throws {
        let large = CompanionSnapshot(version: "abya-read-1", agent: "A",
            title: String(repeating: "x", count: 1_048_577), messages: [], memories: [])
        #expect(throws: ShareFailure.self) { try CompanionSnapshot.decode(JSONEncoder().encode(large)) }
        let host = CompanionHost(), phone = CompanionReceiver()
        defer { host.stop(); phone.close() }
        let (pending, entered) = AsyncStream<Void>.makeStream()
        let (resume, allow) = AsyncStream<Void>.makeStream()
        defer { allow.finish() }
        try host.start(loopback: true) {
            entered.finish()
            for await _ in resume {}
            return CompanionSnapshot(version: "abya-read-1", agent:"A", title:"revoked", messages:[], memories:[])
        }
        try await until { host.invitation != nil }
        phone.connect(try #require(host.invitation), loopback: true)
        try await until { host.approvalID != nil }
        host.approve(try #require(host.approvalID))
        for await _ in pending {}
        host.stop()
        allow.finish()
        try await until { !phone.connected }
        #expect(phone.snapshot == nil && phone.receivedAt == nil)
    }

    @Test func approvalAndRevocation() async throws {
        let host = CompanionHost(), phone = CompanionReceiver()
        defer { host.stop(); phone.close() }
        try host.start(loopback: true) {
            CompanionSnapshot(version: "abya-read-1", agent: "A", title: "Private", messages: [], memories: [])
        }
        try await until { host.invitation != nil }
        let original = try #require(host.invitation)
        let ticket = try ShareTicket.parse(original, loopback: true)
        for wrongHost in [true, false] {
            let bad = Data(repeating: 0, count: 32)
            let code = try ShareTicket(version: 1, address: ticket.address, port: ticket.port,
                fingerprint: wrongHost ? bad : ticket.fingerprint,
                challenge: wrongHost ? ticket.challenge : bad, expiry: ticket.expiry).encode()
            phone.connect(code, loopback: true)
            try await until { !phone.connected }
            #expect(phone.snapshot == nil && host.confirmation == nil)
        }
        phone.connect(original, loopback: true)
        try await until { host.confirmation != nil }
        #expect(host.confirmation == phone.confirmation && phone.snapshot == nil)
        #expect(host.invitation == nil)
        host.approve(UUID())
        #expect(!host.sharing)
        let replay = CompanionReceiver()
        replay.connect(original, loopback: true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(replay.snapshot == nil && replay.confirmation == nil && host.confirmation == phone.confirmation)
        replay.close()
        host.approve(try #require(host.approvalID))
        try await until { phone.snapshot != nil }
        #expect(phone.snapshot?.title == "Private")
        host.stop()
        try await until { !phone.connected }
        #expect(phone.snapshot == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HARNESS_RUNTIME_BIN"] != nil))
    func rustSnapshotOverTLS() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let daemon = try #require(try await LocalDaemonLauncher(stateDirectoryOverride: dir).connectOrLaunch())
        let client = daemon.client
        let host = CompanionHost(), phone = CompanionReceiver()
        defer { host.stop(); phone.close(); try? FileManager.default.removeItem(at: dir) }
        do {
            let agent = try await client.createAgent(id:"fixture",name:"Test",role:"test",workspaceId:"home")
            let reader = try await client.updateAgent(id:agent.id,expectedRevision:agent.revision,capabilities:["knowledge.read"])
            let row = try await client.createConversation(agentId:reader.id,title:"Read only")
            let memory = try await client.createMemory(title:"Language",content:"Portuguese",scope:.agent,ownerID:reader.id)
            let client = try #require(daemon.client as? HTTPRuntimeClient)
            try host.start(loopback:true) { try await client.companionSnapshot(conversation:row,agent:reader) }
            try await until { host.invitation != nil }
            phone.connect(try #require(host.invitation),loopback:true)
            try await until { host.confirmation != nil }
            #expect(phone.snapshot == nil)
            host.approve(try #require(host.approvalID))
            try await until { phone.snapshot != nil }
            #expect(phone.snapshot?.memories.first?.content == "Portuguese")
            try await client.deleteKnowledge(id:memory.id)
            host.refresh()
            try await until { phone.snapshot?.memories.isEmpty == true }
            #expect(try await client.listExecutions().isEmpty)
            _ = try await client.archiveConversation(id:row.id)
            host.refresh()
            try await until { !phone.connected }
            #expect(phone.snapshot == nil)
        } catch {
            try? await client.shutdownDaemon()
            throw error
        }
        try await client.shutdownDaemon()
    }

    @Test func liveCompanionBridgeRoundTripAndLeastPrivilege() async throws {
        let mock = MockRuntimeClient(
            initialAgents: [
                AgentSummary(id: "agent-1", name: "Assistant", role: "helper", workspaceId: "ws-1", availability: .active, revision: 1)
            ]
        )
        let host = CompanionLiveHost()
        let connector = CompanionLiveConnector()
        defer {
            host.stop()
            connector.cancelPending()
        }

        try host.start(client: mock, loopback: true)
        try await until { host.invitation != nil }
        let invite = try #require(host.invitation)
        #expect(invite.hasPrefix("abya-live:"))

        connector.connect(invite, loopback: true)
        try await until { host.confirmation != nil && connector.confirmation != nil }
        #expect(host.confirmation == connector.confirmation)

        host.approve(try #require(host.approvalID))
        try await until { connector.activeClient != nil }
        let remote = try #require(connector.activeClient)

        let health = try await remote.health()
        #expect(health.contractVersion == ContractVersion.v1Draft)

        let agents = try await remote.listAgents()
        #expect(agents.count == 1)
        #expect(agents[0].id == "agent-1")

        let conv = try await remote.createConversation(agentId: "agent-1", title: "Live Wi-Fi Chat")
        let exec = try await remote.sendConversationMessage(
            conversationId: conv.id,
            content: "Hello over TLS 1.3",
            routeViaOrchestrator: false,
            requireApproval: false,
            simulateBehavior: nil
        )
        #expect(exec.conversationId == conv.id)

        // Least privilege: host-admin methods must fail closed on mobile.
        await #expect(throws: RuntimeClientError.self) {
            try await remote.shutdownDaemon()
        }
        await #expect(throws: RuntimeClientError.self) {
            _ = try await remote.startProviderOAuth(providerId: "openai_siwc")
        }

        host.stop("Test complete")
        await remote.disconnect()
    }
}
#endif
