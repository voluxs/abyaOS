import Foundation
import HarnessContracts

private struct AgentsListEnvelope: Decodable {
    let agents: [AgentSummary]
    let cursor: UInt64?
}

private struct RevisionsListEnvelope: Decodable {
    let revisions: [AgentRevisionSnapshot]
}

private struct EdgesListEnvelope: Decodable {
    let edges: [GraphEdge]
}

private struct GraphLayoutEnvelope: Codable {
    let positions: [String: NodePosition]
}

private struct KnowledgeListEnvelope: Decodable {
    let documents: [KnowledgeDocument]
}

private struct ModelsListEnvelope: Decodable {
    let models: [ModelDescriptor]
}

private struct ProvidersListEnvelope: Decodable {
    let providers: [ProviderDescriptor]
}

private struct ConversationsListEnvelope: Decodable {
    let conversations: [ConversationRecord]
}

private struct ProviderStateEnvelope: Decodable {
    let providerStatus: String

    private enum CodingKeys: String, CodingKey {
        case providerStatus = "provider_status"
    }
}

private struct ExecutionsListEnvelope: Decodable {
    let executions: [ExecutionRecord]
}

private struct ApprovalsListEnvelope: Decodable {
    let approvals: [ApprovalRequest]
}

private struct AuditListEnvelope: Decodable {
    let events: [AuditEntry]
}

/// Native Apple `URLSession` client communicating 1-to-1 with the local Rust `harness-runtime --serve` daemon.
public actor HTTPRuntimeClient: RuntimeClientProtocol {
    public let baseURL: String
    private let token: String
    private let session: URLSession

    public init(baseURL: String, token: String, session: URLSession? = nil) {
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        self.token = token
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 300
            self.session = URLSession(configuration: config)
        }
    }

    public func health() async throws -> RuntimeHealth {
        try await sendJSON(path: "/v1/health", method: "GET")
    }

    public func diagnostics() async throws -> RuntimeDiagnostics? {
        try await sendJSON(path: "/v1/diagnostics", method: "GET")
    }

    public func listProviders() async throws -> [ProviderDescriptor] {
        let env: ProvidersListEnvelope = try await sendJSON(path: "/v1/inference/providers", method: "GET")
        return env.providers
    }

    public func startProviderOAuth(providerId: String) async throws -> OAuthStartResponse {
        try await sendJSON(
            path: "/v1/inference/providers/\(urlEncode(providerId))/oauth/start",
            method: "POST",
            bodyObject: [:]
        )
    }

    public func cancelProviderOAuth(providerId: String) async throws -> OAuthCancelResponse {
        try await sendJSON(
            path: "/v1/inference/providers/\(urlEncode(providerId))/oauth/cancel",
            method: "POST",
            bodyObject: [:]
        )
    }

    public func refreshProviderModels(providerId: String) async throws -> [ModelDescriptor] {
        let resp: RefreshModelsResponse = try await sendJSON(
            path: "/v1/inference/providers/\(urlEncode(providerId))/refresh-models",
            method: "POST",
            bodyObject: [:]
        )
        return resp.models
    }

    public func listWorkspaces() async throws -> WorkspacesResponse {
        try await sendJSON(path: "/v1/workspaces", method: "GET")
    }

    public func configureWorkspace(
        id: String,
        name: String,
        description: String? = nil,
        setAsDefault: Bool = true
    ) async throws -> WorkspaceSummary {
        var body: [String: Any] = [
            "id": id,
            "name": name,
            "set_as_default": setAsDefault
        ]
        if let description {
            body["description"] = description
        }
        return try await sendJSON(
            path: "/v1/workspaces",
            method: "POST",
            bodyObject: body,
            idempotencyKey: "ws-\(UUID().uuidString)"
        )
    }

    public func createRuntimeBackup() async throws -> BackupReport {
        try await sendJSON(
            path: "/v1/runtime/backup",
            method: "POST",
            bodyObject: [:]
        )
    }

    public func revokeProviderCredentials(providerId: String) async throws {
        let req = try buildRequest(
            path: "/v1/inference/providers/\(urlEncode(providerId))/revoke",
            method: "POST",
            bodyData: Data("{}".utf8)
        )
        let (data, response) = try await session.data(for: req)
        try validateStatus(response: response, data: data)
    }

    // TEMPORARY TESTING CAP: toggle provider-level lowest-model cap
    public func updateProviderSettings(providerId: String, lowestModelCapEnabled: Bool) async throws -> ProviderDescriptor {
        try await sendJSON(
            path: "/v1/inference/providers/\(urlEncode(providerId))/settings",
            method: "POST",
            bodyObject: ["lowest_model_cap_enabled": lowestModelCapEnabled]
        )
    }

    public func listConversations(agentId: String?, includeArchived: Bool) async throws -> [ConversationRecord] {
        var items: [String] = []
        if let agentId, !agentId.isEmpty { items.append("agent_id=\(urlQueryEncode(agentId))") }
        if includeArchived { items.append("include_archived=true") }
        let suffix = items.isEmpty ? "" : "?\(items.joined(separator: "&"))"
        let env: ConversationsListEnvelope = try await sendJSON(path: "/v1/conversations\(suffix)", method: "GET")
        return env.conversations
    }

    public func createConversation(agentId: String, title: String?) async throws -> ConversationRecord {
        var body: [String: Any] = ["agent_id": agentId]
        if let title, !title.isEmpty { body["title"] = title }
        return try await sendJSON(
            path: "/v1/conversations",
            method: "POST",
            bodyObject: body,
            idempotencyKey: "create-conv-\(UUID().uuidString)"
        )
    }

    public func getConversation(id: String) async throws -> ConversationDetail {
        try await sendJSON(path: "/v1/conversations/\(urlEncode(id))", method: "GET")
    }

    public func renameConversation(id: String, title: String) async throws -> ConversationRecord {
        try await sendJSON(
            path: "/v1/conversations/\(urlEncode(id))",
            method: "PATCH",
            bodyObject: ["title": title]
        )
    }

    public func archiveConversation(id: String) async throws -> ConversationRecord {
        try await sendJSON(
            path: "/v1/conversations/\(urlEncode(id))/archive",
            method: "POST",
            bodyObject: [:]
        )
    }

    public func restoreConversation(id: String) async throws -> ConversationRecord {
        try await sendJSON(
            path: "/v1/conversations/\(urlEncode(id))/restore",
            method: "POST",
            bodyObject: [:]
        )
    }

    public func deleteConversation(id: String) async throws {
        let req = try buildRequest(path: "/v1/conversations/\(urlEncode(id))", method: "DELETE")
        let (data, response) = try await session.data(for: req)
        try validateStatus(response: response, data: data)
    }

    public func sendConversationMessage(
        conversationId: String,
        content: String,
        routeViaOrchestrator: Bool,
        requireApproval: Bool,
        simulateBehavior: String?
    ) async throws -> ExecutionRecord {
        var body: [String: Any] = [
            "content": content,
            "use_orchestrator": routeViaOrchestrator,
            "require_approval": requireApproval
        ]
        if let simulateBehavior, !simulateBehavior.isEmpty {
            body["simulate_behavior"] = simulateBehavior
        }
        return try await sendJSON(
            path: "/v1/conversations/\(urlEncode(conversationId))/messages",
            method: "POST",
            bodyObject: body,
            idempotencyKey: "msg-\(UUID().uuidString)"
        )
    }

    public func listModels() async throws -> [ModelDescriptor] {
        let env: ModelsListEnvelope = try await sendJSON(path: "/v1/inference/models", method: "GET")
        return env.models
    }

    public func setProviderState(status: String) async throws -> String {
        let env: ProviderStateEnvelope = try await sendJSON(
            path: "/v1/inference/provider-state",
            method: "POST",
            bodyObject: ["status": status]
        )
        return env.providerStatus
    }

    public func listAgents() async throws -> [AgentSummary] {
        let env: AgentsListEnvelope = try await sendJSON(path: "/v1/agents", method: "GET")
        return env.agents
    }

    public func agentRevisions(id: String) async throws -> [AgentRevisionSnapshot] {
        let env: RevisionsListEnvelope = try await sendJSON(
            path: "/v1/agents/\(urlEncode(id))/revisions",
            method: "GET"
        )
        return env.revisions
    }

    public func createAgent(
        id: String,
        name: String,
        role: String,
        workspaceId: String
    ) async throws -> AgentSummary {
        let body: [String: Any] = [
            "id": id,
            "name": name,
            "role": role,
            "workspace_id": workspaceId
        ]
        return try await sendJSON(
            path: "/v1/agents",
            method: "POST",
            bodyObject: body,
            idempotencyKey: "create-agent-\(UUID().uuidString)"
        )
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
        var body: [String: Any] = ["expected_revision": expectedRevision]
        if let name { body["name"] = name }
        if let role { body["role"] = role }
        if let description { body["description"] = description }
        if let availability { body["availability"] = availability.rawValue }
        if let instructions { body["instructions"] = instructions }
        if let modelPolicy { body["model_policy"] = modelPolicy }
        if let inferencePolicy,
           let policyData = try? JSONEncoder().encode(inferencePolicy),
           let policyObj = try? JSONSerialization.jsonObject(with: policyData) {
            body["inference_policy"] = policyObj
        }
        if let capabilities { body["capabilities"] = capabilities }
        if let knowledgeIds { body["knowledge_ids"] = knowledgeIds }
        if let isOrchestrator { body["is_orchestrator"] = isOrchestrator }

        return try await sendJSON(
            path: "/v1/agents/\(urlEncode(id))",
            method: "PATCH",
            bodyObject: body
        )
    }

    public func archiveAgent(id: String, expectedRevision: UInt64) async throws -> AgentSummary {
        try await sendJSON(
            path: "/v1/agents/\(urlEncode(id))/archive",
            method: "POST",
            bodyObject: ["expected_revision": expectedRevision]
        )
    }

    public func restoreAgent(id: String, expectedRevision: UInt64) async throws -> AgentSummary {
        try await sendJSON(
            path: "/v1/agents/\(urlEncode(id))/restore",
            method: "POST",
            bodyObject: ["expected_revision": expectedRevision]
        )
    }

    public func deleteAgent(id: String) async throws {
        let req = try buildRequest(path: "/v1/agents/\(urlEncode(id))", method: "DELETE")
        let (data, response) = try await session.data(for: req)
        try validateStatus(response: response, data: data)
    }

    public func addGraphEdge(_ edge: GraphEdge) async throws -> GraphEdge {
        let data = try JSONEncoder().encode(edge)
        return try await sendRawJSON(
            path: "/v1/graph/edges",
            method: "POST",
            bodyData: data,
            idempotencyKey: "create-edge-\(UUID().uuidString)"
        )
    }

    public func updateGraphEdge(
        fromAgentId: String,
        toAgentId: String,
        enabled: Bool?,
        allowDelegation: Bool?,
        maxDepth: UInt32?
    ) async throws -> GraphEdge {
        var body: [String: Any] = [
            "from_agent_id": fromAgentId,
            "to_agent_id": toAgentId
        ]
        if let enabled { body["enabled"] = enabled }
        if let allowDelegation { body["allow_delegation"] = allowDelegation }
        if let maxDepth { body["max_depth"] = maxDepth }
        return try await sendJSON(
            path: "/v1/graph/edges",
            method: "PATCH",
            bodyObject: body
        )
    }

    public func removeGraphEdge(fromAgentId: String, toAgentId: String) async throws {
        let req = try buildRequest(
            path: "/v1/graph/edges?from=\(urlQueryEncode(fromAgentId))&to=\(urlQueryEncode(toAgentId))",
            method: "DELETE"
        )
        let (data, response) = try await session.data(for: req)
        try validateStatus(response: response, data: data)
    }

    public func listGraphEdges() async throws -> [GraphEdge] {
        let env: EdgesListEnvelope = try await sendJSON(path: "/v1/graph/edges", method: "GET")
        return env.edges
    }

    public func getGraphLayout() async throws -> [String: NodePosition] {
        let env: GraphLayoutEnvelope = try await sendJSON(path: "/v1/graph/layout", method: "GET")
        return env.positions
    }

    public func saveGraphLayout(_ positions: [String: NodePosition]) async throws {
        let data = try JSONEncoder().encode(GraphLayoutEnvelope(positions: positions))
        let _: GraphLayoutEnvelope = try await sendRawJSON(
            path: "/v1/graph/layout",
            method: "PUT",
            bodyData: data
        )
    }

    public func listKnowledge(scope: String?, query: String?) async throws -> [KnowledgeDocument] {
        var items: [String] = []
        if let scope, !scope.isEmpty { items.append("scope=\(urlQueryEncode(scope))") }
        if let query, !query.isEmpty { items.append("query=\(urlQueryEncode(query))") }
        let suffix = items.isEmpty ? "" : "?\(items.joined(separator: "&"))"
        let env: KnowledgeListEnvelope = try await sendJSON(path: "/v1/knowledge\(suffix)", method: "GET")
        return env.documents
    }

    public func createKnowledge(
        title: String,
        content: String,
        scope: KnowledgeScope,
        workspaceId: String?,
        agentId: String?,
        sourceAuthority: SourceAuthority
    ) async throws -> KnowledgeDocument {
        var body: [String: Any] = [
            "title": title,
            "content": content,
            "scope": scope.rawValue,
            "source_authority": sourceAuthority.rawValue
        ]
        if let workspaceId { body["workspace_id"] = workspaceId }
        if let agentId { body["agent_id"] = agentId }
        return try await sendJSON(
            path: "/v1/knowledge",
            method: "POST",
            bodyObject: body,
            idempotencyKey: "create-knowledge-\(UUID().uuidString)"
        )
    }

    public func createMemory(title: String, content: String, scope: KnowledgeScope, ownerID: String) async throws -> KnowledgeDocument {
        guard scope != .global, !ownerID.isEmpty else { throw RuntimeClientError.invalidInput("Choose an agent or workspace.") }
        let document: KnowledgeDocument = try await sendJSON(path: "/v1/memories", method: "POST",
            bodyObject: ["title": title, "content": content, "scope": scope.rawValue, "owner_id": ownerID,
                         "source_authority": "owner", "use_as_memory": true])
        guard document.useAsMemory, document.sourceAuthority == .owner, document.scope == scope,
              document.ownerId == ownerID else { throw RuntimeClientError.transport("Memory not confirmed. Check knowledge before retrying.") }
        return document
    }

    public func deleteKnowledge(id: String) async throws {
        let req = try buildRequest(path: "/v1/knowledge/\(urlEncode(id))", method: "DELETE")
        let (data, response) = try await session.data(for: req)
        try validateStatus(response: response, data: data)
    }

    public func listExecutions() async throws -> [ExecutionRecord] {
        let env: ExecutionsListEnvelope = try await sendJSON(path: "/v1/executions", method: "GET")
        return env.executions
    }

    public func submitExecution(
        agentId: String,
        prompt: String,
        routeViaOrchestrator: Bool,
        requireApproval: Bool,
        simulateBehavior: String? = nil
    ) async throws -> ExecutionRecord {
        var body: [String: Any] = [
            "agent_id": agentId,
            "prompt": prompt,
            "use_orchestrator": routeViaOrchestrator,
            "require_approval": requireApproval
        ]
        if let simulateBehavior, !simulateBehavior.isEmpty {
            body["simulate_behavior"] = simulateBehavior
        }
        return try await sendJSON(
            path: "/v1/executions",
            method: "POST",
            bodyObject: body,
            idempotencyKey: "exec-\(UUID().uuidString)"
        )
    }

    public func cancelExecution(id: String) async throws -> ExecutionRecord {
        try await sendJSON(
            path: "/v1/executions/\(urlEncode(id))/cancel",
            method: "POST",
            idempotencyKey: "cancel-\(UUID().uuidString)"
        )
    }

    public func listApprovals() async throws -> [ApprovalRequest] {
        let env: ApprovalsListEnvelope = try await sendJSON(path: "/v1/approvals", method: "GET")
        return env.approvals
    }

    public func decideApproval(
        id: String,
        decision: String,
        expectedExecutionId: String? = nil,
        expectedOperation: String? = nil,
        expectedAgentRevision: UInt64? = nil
    ) async throws -> ApprovalRequest {
        var body: [String: Any] = ["decision": decision]
        if let expectedExecutionId { body["expected_execution_id"] = expectedExecutionId }
        if let expectedOperation { body["expected_operation"] = expectedOperation }
        if let expectedAgentRevision { body["expected_agent_revision"] = expectedAgentRevision }
        return try await sendJSON(
            path: "/v1/approvals/\(urlEncode(id))/decide",
            method: "POST",
            bodyObject: body,
            idempotencyKey: "decide-\(UUID().uuidString)"
        )
    }

    public func usageSummary() async throws -> UsageSummary {
        try await sendJSON(path: "/v1/usage", method: "GET")
    }

    public func listAuditEvents() async throws -> [AuditEntry] {
        let env: AuditListEnvelope = try await sendJSON(path: "/v1/audit", method: "GET")
        return env.events
    }

    public func emergencyStop() async throws -> EmergencyStopResult {
        try await sendJSON(
            path: "/v1/emergency-stop",
            method: "POST",
            bodyObject: [:],
            idempotencyKey: "estop-\(UUID().uuidString)"
        )
    }

    public func resetEmergencyStop() async throws {
        let req = try buildRequest(path: "/v1/emergency-stop/reset", method: "POST", bodyData: Data("{}".utf8))
        let (data, response) = try await session.data(for: req)
        try validateStatus(response: response, data: data)
    }

    public func shutdownDaemon() async throws {
        let req = try buildRequest(path: "/v1/runtime/shutdown", method: "POST", bodyData: Data("{}".utf8))
        let (data, response) = try await session.data(for: req)
        try validateStatus(response: response, data: data)
    }

    public nonisolated func eventStream(afterCursor: UInt64 = 0) -> AsyncThrowingStream<SSEEvent, Error> {
        let urlString = "\(baseURL)/v1/events?after_cursor=\(afterCursor)"
        let bearer = token
        let urlSession = session

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let url = URL(string: urlString) else {
                        throw RuntimeClientError.transport("Invalid SSE URL: \(urlString)")
                    }
                    var request = URLRequest(url: url)
                    request.httpMethod = "GET"
                    request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")

                    let (bytes, response) = try await urlSession.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw RuntimeClientError.transport("Non-HTTP SSE response")
                    }
                    if http.statusCode == 410 {
                        throw RuntimeClientError.cursorExpired
                    }
                    if http.statusCode == 401 {
                        throw RuntimeClientError.unauthorized
                    }
                    guard http.statusCode == 200 else {
                        throw RuntimeClientError.transport("SSE connection rejected: HTTP \(http.statusCode)")
                    }

                    var parser = SSEFrameParser()
                    for try await byte in bytes {
                        if Task.isCancelled { break }
                        let events = try parser.feed([byte])
                        for event in events {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch {
                    if Task.isCancelled {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func sendJSON<T: Decodable>(
        path: String,
        method: String,
        bodyObject: [String: Any]? = nil,
        idempotencyKey: String? = nil
    ) async throws -> T {
        let bodyData = try bodyObject.map { try JSONSerialization.data(withJSONObject: $0) }
        return try await sendRawJSON(
            path: path,
            method: method,
            bodyData: bodyData,
            idempotencyKey: idempotencyKey
        )
    }

    private func sendRawJSON<T: Decodable>(
        path: String,
        method: String,
        bodyData: Data?,
        idempotencyKey: String? = nil
    ) async throws -> T {
        let req = try buildRequest(
            path: path,
            method: method,
            bodyData: bodyData,
            idempotencyKey: idempotencyKey
        )
        let (data, response) = try await session.data(for: req)
        try validateStatus(response: response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func buildRequest(
        path: String,
        method: String,
        bodyData: Data? = nil,
        idempotencyKey: String? = nil
    ) throws -> URLRequest {
        guard let url = URL(string: baseURL + path) else {
            throw RuntimeClientError.transport("Invalid URL: \(baseURL + path)")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let idempotencyKey {
            req.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        }
        if let bodyData {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
        }
        return req
    }

    private func validateStatus(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw RuntimeClientError.transport("Non-HTTP response")
        }
        if (200...299).contains(http.statusCode) {
            return
        }
        if http.statusCode == 401 {
            throw RuntimeClientError.unauthorized
        }
        if http.statusCode == 410 {
            throw RuntimeClientError.cursorExpired
        }
        if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) {
            switch envelope.code {
            case "revision_conflict":
                throw RuntimeClientError.revisionConflict(expected: 0, actual: 0)
            case "self_loop_not_allowed":
                throw RuntimeClientError.selfLoopNotAllowed
            case "invalid_max_depth":
                throw RuntimeClientError.invalidMaxDepth
            case "agent_not_found", "edge_not_found", "execution_not_found", "approval_not_found", "knowledge_not_found", "not_found":
                throw RuntimeClientError.notFound(envelope.message)
            case "invalid_input", "invalid_json", "unsupported_model", "unsupported_reasoning_effort", "output_limit_exceeded":
                throw RuntimeClientError.invalidInput(envelope.message)
            case "emergency_stopped":
                throw RuntimeClientError.emergencyStopped
            case "quota_exhausted":
                throw RuntimeClientError.quotaExhausted(envelope.message)
            case "queue_full":
                throw RuntimeClientError.queueFull
            case "delegation_unauthorized", "knowledge_scope_denied", "knowledge_write_denied", "authority_violation", "provider_disabled", "provider_not_authorized":
                throw RuntimeClientError.forbidden(envelope.message)
            default:
                throw RuntimeClientError.transport("\(http.statusCode) \(envelope.code): \(envelope.message)")
            }
        }
        throw RuntimeClientError.transport("HTTP \(http.statusCode)")
    }

    private func urlEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
    }

    private func urlQueryEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
    }
}

#if os(macOS)
extension HTTPRuntimeClient {
    public func companionSnapshot(conversation: ConversationRecord, agent: AgentSummary) async throws -> CompanionSnapshot {
        guard conversation.agentId == agent.id, conversation.workspaceId == agent.workspaceId,
              let url = URL(string: baseURL), url.host == "127.0.0.1", url.scheme == "http" else {
            throw RuntimeClientError.unauthorized
        }
        return try await sendJSON(path: "/v1/companion/snapshot", method: "POST", bodyObject: [
            "conversation_id": conversation.id, "agent_id": agent.id, "workspace_id": agent.workspaceId,
            "agent_revision": agent.revision, "created_at_ms": conversation.createdAtMs
        ])
    }
}
#endif
