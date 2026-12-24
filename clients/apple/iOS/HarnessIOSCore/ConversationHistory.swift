import Foundation
import HarnessClient
import HarnessContracts

/// Reads only. The authenticated host must independently authorize every query.
/// Never use a provider login or a conversation ID as authorization.
struct ConversationHistory: Sendable {
    let client: any RuntimeClientProtocol

    func recent() async throws -> [ConversationRecord] {
        let rows = try await client.listConversations(agentId: nil, includeArchived: false)
        guard Set(rows.map(\.id)).count == rows.count,
              rows.allSatisfy({ !$0.id.isEmpty && !$0.workspaceId.isEmpty && !$0.agentId.isEmpty && $0.status == .active })
        else { throw RuntimeClientError.invalidInput("Invalid conversation index") }
        return rows.sorted {
            $0.updatedAtMs == $1.updatedAtMs ? $0.id < $1.id : $0.updatedAtMs > $1.updatedAtMs
        }
    }

    func restore(_ row: ConversationRecord) async throws -> ConversationDetail {
        try Self.validate(try await client.getConversation(id: row.id), for: row)
    }

    static func validate(_ detail: ConversationDetail, for row: ConversationRecord) throws -> ConversationDetail {
        let current = detail.conversation
        guard current.id == row.id, current.agentId == row.agentId,
              current.workspaceId == row.workspaceId, current.status == .active, row.status == .active,
              current.createdAtMs == row.createdAtMs, current.updatedAtMs >= row.updatedAtMs,
              current.messageCount >= row.messageCount, current.messageCount == detail.messages.count,
              Set(detail.messages.map(\.id)).count == detail.messages.count,
              Set(detail.executions.map(\.id)).count == detail.executions.count,
              detail.messages.allSatisfy({
                  !$0.id.isEmpty && $0.conversationId == row.id && $0.agentId == row.agentId
              }),
              detail.executions.allSatisfy({
                  !$0.id.isEmpty && $0.conversationId == row.id && $0.workspaceId == row.workspaceId &&
                      !$0.agentId.isEmpty
              }) else { throw RuntimeClientError.invalidInput("Conversation changed or incomplete") }
        // The Rust host may attach a specialist execution to its administrator's thread.
        let byID = Dictionary(uniqueKeysWithValues: detail.executions.map { ($0.id, $0) })
        for work in detail.executions {
            if let parentID = work.parentExecutionId {
                guard let parent = byID[parentID], parent.depth == 0, work.depth == 1,
                      work.rootExecutionId == parent.id, parent.delegatedTo == work.agentId else {
                    throw RuntimeClientError.invalidInput("Unbound specialist result")
                }
            } else {
                guard work.agentId == row.agentId, work.rootExecutionId == work.id, work.depth == 0 else {
                    throw RuntimeClientError.invalidInput("Unbound conversation result")
                }
            }
        }
        // Host ordering is authoritative. Turns may share timestamps.
        return detail
    }
}
