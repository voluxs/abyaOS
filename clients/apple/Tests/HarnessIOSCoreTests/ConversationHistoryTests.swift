import Foundation
import Testing
import HarnessClient
import HarnessContracts
@testable import HarnessIOSCore

@Suite struct ConversationHistoryTests {
    @Test func rejectMixedOrIncompleteHistory() throws {
        let row = ConversationRecord(id: "thread", title: "Chat", agentId: "agent", workspaceId: "one", messageCount: 2)
        let one = ConversationMessage(id: "1", conversationId: "thread", role: "user", agentId: "agent", content: "one")
        let two = ConversationMessage(id: "2", conversationId: "thread", role: "assistant", agentId: "agent", content: "two")
        func read(_ messages: [ConversationMessage], as target: ConversationRecord) throws -> ConversationDetail {
            try ConversationHistory.validate(.init(conversation: row, messages: messages, executions: []), for: target)
        }
        #expect(try read([one, two], as: row).messages == [one, two])
        #expect(throws: RuntimeClientError.self) { try read([one, one], as: row) }
        #expect(throws: RuntimeClientError.self) { try read([one], as: row) }
        let other = ConversationRecord(id: "thread", title: "Other", agentId: "agent", workspaceId: "two")
        #expect(throws: RuntimeClientError.self) { try read([one, two], as: other) }
        let unrelated = ConversationMessage(id: "3", conversationId: "other", role: "user", agentId: "agent", content: "private")
        #expect(throws: RuntimeClientError.self) { try read([one, unrelated], as: row) }
    }

    @Test func onlyBoundSpecialistResultsCanFollowAdministratorHistory() throws {
        let row = ConversationRecord(id: "thread", title: "Chat", agentId: "admin")
        let root = ExecutionRecord(id: "root", conversationId: row.id, agentId: "admin",
            prompt: "question", status: .completed, delegatedTo: "specialist")
        let child = ExecutionRecord(id: "child", rootExecutionId: root.id, parentExecutionId: root.id,
            conversationId: row.id, depth: 1, agentId: "specialist", prompt: "task", status: .completed)
        func validate(_ work: [ExecutionRecord]) throws -> ConversationDetail {
            try ConversationHistory.validate(.init(conversation: row, messages: [], executions: work), for: row)
        }
        #expect(try validate([child, root]).executions.count == 2)
        #expect(throws: RuntimeClientError.self) { try validate([child]) }
    }

    #if os(macOS)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HARNESS_LIVE_DAEMON_TESTS"] == "1"))
    func restoreDesktopThreadFromIsolatedRustHost() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let desktop = try #require(try await LocalDaemonLauncher(stateDirectoryOverride: dir).connectOrLaunch())
        let client = desktop.client
        do {
            let agent = try await client.createAgent(id: "specialist", name: "Specialist", role: "test", workspaceId: "personal")
            try #require(agent.inferencePolicy.providerId == "simulated")
            let thread = try await client.createConversation(agentId: agent.id, title: "From Mac")
            let companion = try #require(try await LocalDaemonLauncher(stateDirectoryOverride: dir).connectOrLaunch())
            guard companion.reconnected, desktop.port == companion.port else {
                try? await companion.client.shutdownDaemon()
                throw RuntimeClientError.transport("Second client did not reconnect")
            }
            let reader = ConversationHistory(client: companion.client)
            let memory = try await companion.client.createMemory(title: "Language", content: "Prefer Portuguese",
                scope: .agent, ownerID: agent.id)
            let stored = try await client.listKnowledge(scope: "agent", query: nil)
            #expect(stored.contains { $0.id == memory.id && $0.isMemory(for: agent) && $0.content == memory.content })
            #expect(try await client.listExecutions().isEmpty)
            for (index, author) in [client, companion.client].enumerated() {
                let work = try await author.sendConversationMessage(conversationId: thread.id,
                    content: "Turn \(index)", routeViaOrchestrator: false, requireApproval: false, simulateBehavior: nil)
                for _ in 0..<100 {
                    if try await client.listExecutions().contains(where: { $0.id == work.id && $0.status == .completed }) { break }
                    try await Task.sleep(for: .milliseconds(40))
                }
                let rows = try await reader.recent()
                let row = try #require(rows.first { $0.id == thread.id })
                let restored = try await reader.restore(row)
                #expect(restored.messages.count == (index + 1) * 2)
                #expect(restored.messages.last?.executionId == work.id)
                #expect(restored.executions.contains { $0.id == work.id && $0.status == .completed })
                #expect(try await client.getConversation(id: thread.id) == restored)
                #expect(try await reader.restore(row) == restored)
                #expect(try await client.listExecutions().count == index + 1)
            }
            try await client.deleteKnowledge(id: memory.id)
            #expect(try await companion.client.listKnowledge(scope: "agent", query: nil).isEmpty)
            #expect(try await client.health().idleInferenceCalls == 0)
        } catch {
            try? await client.shutdownDaemon()
            throw error
        }
        try await client.shutdownDaemon()
    }
    #endif
}
