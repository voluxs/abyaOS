import CryptoKit
import Foundation
import HarnessContracts
import Network
import Observation
import Security

/// Short-lived encrypted private Wi-Fi invitation for live MacBook <-> iPhone companion sessions.
struct CompanionLiveTicket: Codable, Sendable {
    let version: Int
    let address: String
    let port: UInt16
    let fingerprint: Data
    let challenge: Data
    let expiry: Date
    let hostName: String

    func encode() throws -> String {
        "abya-live:" + (try JSONEncoder().encode(self)).base64EncodedString()
    }

    static func parse(_ code: String, loopback: Bool = false) throws -> CompanionLiveTicket {
        guard code.utf8.count < 1536, code.hasPrefix("abya-live:"),
              let bytes = Data(base64Encoded: String(code.dropFirst("abya-live:".count)))
        else { throw ShareFailure.invalid }
        let ticket = try JSONDecoder().decode(CompanionLiveTicket.self, from: bytes)
        guard ticket.version == 2, ticket.port > 1023, ticket.challenge.count == 32,
              ticket.fingerprint.count == 32, ticket.expiry.timeIntervalSinceNow > 0,
              ticket.expiry.timeIntervalSinceNow <= 150,
              loopback ? ticket.address == "127.0.0.1" : ShareTicket.privateAddress(ticket.address)
        else { throw ShareFailure.invalid }
        return ticket
    }
}

struct CompanionRPCRequest: Codable, Sendable {
    let id: UUID
    let method: String
    let payload: Data?
}

struct SSEEventWire: Codable, Sendable {
    let id: String?
    let event: String?
    let data: String
    let retry: Int?

    init(_ sse: SSEEvent) {
        self.id = sse.id
        self.event = sse.event
        self.data = sse.data
        self.retry = sse.retry
    }

    var sseEvent: SSEEvent {
        SSEEvent(id: id, event: event, data: data, retry: retry)
    }
}

enum CompanionWirePacket: Codable, Sendable {
    case approved(hostName: String)
    case response(id: UUID, ok: Bool, payload: Data?, errorCode: String?, errorMessage: String?)
    case event(SSEEventWire)
    case closed(reason: String)
}

// MARK: - Typed RPC Parameter Payloads

struct RPCListConversationsParams: Codable, Sendable {
    let agentId: String?
    let includeArchived: Bool
}

struct RPCCreateConversationParams: Codable, Sendable {
    let agentId: String
    let title: String?
}

struct RPCIdParams: Codable, Sendable {
    let id: String
}

struct RPCRenameParams: Codable, Sendable {
    let id: String
    let title: String
}

struct RPCSendMessageParams: Codable, Sendable {
    let conversationId: String
    let content: String
    let routeViaOrchestrator: Bool
    let requireApproval: Bool
}

struct RPCUpdateAgentParams: Codable, Sendable {
    let id: String
    let expectedRevision: UInt64
    let name: String?
    let role: String?
    let description: String?
    let availability: AgentAvailability?
    let instructions: String?
    let modelPolicy: String?
    let inferencePolicy: AgentInferencePolicy?
    let capabilities: [String]?
    let knowledgeIds: [String]?
    let isOrchestrator: Bool?
}

struct RPCCreateMemoryParams: Codable, Sendable {
    let title: String
    let content: String
    let scope: KnowledgeScope
    let ownerID: String
}

struct RPCSubmitExecutionParams: Codable, Sendable {
    let agentId: String
    let prompt: String
    let routeViaOrchestrator: Bool
    let requireApproval: Bool
}

struct RPCDecideApprovalParams: Codable, Sendable {
    let id: String
    let decision: String
    let expectedExecutionId: String?
    let expectedOperation: String?
    let expectedAgentRevision: UInt64?
}

struct RPCEmpty: Codable, Sendable {}

/// Live `RuntimeClientProtocol` implementation over an approved TLS 1.3 pinned private Wi-Fi
/// connection to the Owner's MacBook. Zero OpenAI credentials ever leave the MacBook.
public actor CompanionRuntimeClient: RuntimeClientProtocol {
    public nonisolated let hostName: String
    private var connection: NWConnection?
    private var pending: [UUID: CheckedContinuation<Data, Error>] = [:]
    private var eventContinuations: [UUID: AsyncThrowingStream<SSEEvent, Error>.Continuation] = [:]
    private var receiveTask: Task<Void, Never>?
    private var onDisconnectHandler: (@Sendable (String) -> Void)?

    init(connection: NWConnection, hostName: String) {
        self.connection = connection
        self.hostName = hostName
    }

    func startReceiving() {
        guard receiveTask == nil, let connection else { return }
        receiveTask = Task { [weak self] in
            await self?.runReceiveLoop(connection: connection)
        }
    }

    public func setOnDisconnect(_ handler: @escaping @Sendable (String) -> Void) {
        self.onDisconnectHandler = handler
    }

    public func disconnect(reason: String = "Disconnected from Mac.") {
        receiveTask?.cancel()
        receiveTask = nil
        connection?.cancel()
        connection = nil
        let waiting = pending
        pending.removeAll()
        for (_, cont) in waiting {
            cont.resume(throwing: RuntimeClientError.transport(reason))
        }
        let streams = eventContinuations
        eventContinuations.removeAll()
        for (_, stream) in streams {
            stream.finish(throwing: RuntimeClientError.transport(reason))
        }
    }

    private func runReceiveLoop(connection: NWConnection) async {
        do {
            while !Task.isCancelled {
                let bytes = try await ShareTransport.receive(connection, limit: 1_048_576)
                let packet = try JSONDecoder().decode(CompanionWirePacket.self, from: bytes)
                switch packet {
                case .approved:
                    break
                case .response(let id, let ok, let payload, let errorCode, let errorMessage):
                    guard let cont = pending.removeValue(forKey: id) else { continue }
                    if ok {
                        cont.resume(returning: payload ?? Data())
                    } else {
                        cont.resume(throwing: Self.mapError(code: errorCode, message: errorMessage))
                    }
                case .event(let wire):
                    let sse = wire.sseEvent
                    for (_, stream) in eventContinuations {
                        stream.yield(sse)
                    }
                case .closed(let reason):
                    disconnect(reason: reason)
                    onDisconnectHandler?(reason)
                    return
                }
            }
        } catch {
            if !Task.isCancelled {
                let reason = "Mac companion connection ended."
                disconnect(reason: reason)
                onDisconnectHandler?(reason)
            }
        }
    }

    private func call<Res: Decodable>(method: String) async throws -> Res {
        try await call(method: method, params: Optional<RPCEmpty>.none)
    }

    private func call<Req: Encodable, Res: Decodable>(method: String, params: Req?) async throws -> Res {
        guard let connection else {
            throw RuntimeClientError.transport("Not connected to Mac.")
        }
        let id = UUID()
        let payload = try params.map { try JSONEncoder().encode($0) }
        let request = CompanionRPCRequest(id: id, method: method, payload: payload)
        let encoded = try JSONEncoder().encode(request)

        let responseData: Data = try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            Task {
                do {
                    try await ShareTransport.send(encoded, to: connection)
                } catch {
                    self.failPending(id: id, error: RuntimeClientError.transport("Failed to send request to Mac."))
                }
            }
        }
        return try JSONDecoder().decode(Res.self, from: responseData)
    }

    private func callVoid<Req: Encodable>(method: String, params: Req?) async throws {
        let _: RPCEmpty = try await call(method: method, params: params)
    }

    private func failPending(id: UUID, error: Error) {
        if let cont = pending.removeValue(forKey: id) {
            cont.resume(throwing: error)
        }
    }

    private static func mapError(code: String?, message: String?) -> RuntimeClientError {
        let msg = message ?? "Mac runtime error"
        switch code {
        case "unauthorized": return .unauthorized
        case "emergency_stopped": return .emergencyStopped
        case "revision_conflict": return .revisionConflict(expected: 0, actual: 0)
        case "not_found": return .notFound(msg)
        case "invalid_input": return .invalidInput(msg)
        case "quota_exhausted": return .quotaExhausted(msg)
        case "queue_full": return .queueFull
        case "cursor_expired": return .cursorExpired
        case "forbidden": return .forbidden(msg)
        default: return .transport(msg)
        }
    }

    // MARK: - RuntimeClientProtocol (Allowed Mobile Surface)

    public func health() async throws -> RuntimeHealth {
        try await call(method: "health")
    }

    public func diagnostics() async throws -> RuntimeDiagnostics? {
        nil
    }

    public func listProviders() async throws -> [ProviderDescriptor] {
        try await call(method: "listProviders")
    }

    public func listModels() async throws -> [ModelDescriptor] {
        try await call(method: "listModels")
    }

    public func listConversations(agentId: String?, includeArchived: Bool) async throws -> [ConversationRecord] {
        try await call(
            method: "listConversations",
            params: RPCListConversationsParams(agentId: agentId, includeArchived: includeArchived)
        )
    }

    public func createConversation(agentId: String, title: String?) async throws -> ConversationRecord {
        try await call(
            method: "createConversation",
            params: RPCCreateConversationParams(agentId: agentId, title: title)
        )
    }

    public func getConversation(id: String) async throws -> ConversationDetail {
        try await call(method: "getConversation", params: RPCIdParams(id: id))
    }

    public func renameConversation(id: String, title: String) async throws -> ConversationRecord {
        try await call(method: "renameConversation", params: RPCRenameParams(id: id, title: title))
    }

    public func archiveConversation(id: String) async throws -> ConversationRecord {
        try await call(method: "archiveConversation", params: RPCIdParams(id: id))
    }

    public func restoreConversation(id: String) async throws -> ConversationRecord {
        try await call(method: "restoreConversation", params: RPCIdParams(id: id))
    }

    public func deleteConversation(id: String) async throws {
        try await callVoid(method: "deleteConversation", params: RPCIdParams(id: id))
    }

    public func sendConversationMessage(
        conversationId: String,
        content: String,
        routeViaOrchestrator: Bool,
        requireApproval: Bool,
        simulateBehavior: String?
    ) async throws -> ExecutionRecord {
        // Live Mac companion never forces simulateBehavior; the Mac's configured provider runs.
        try await call(
            method: "sendConversationMessage",
            params: RPCSendMessageParams(
                conversationId: conversationId,
                content: content,
                routeViaOrchestrator: routeViaOrchestrator,
                requireApproval: requireApproval
            )
        )
    }

    public func listAgents() async throws -> [AgentSummary] {
        try await call(method: "listAgents")
    }

    public func agentRevisions(id: String) async throws -> [AgentRevisionSnapshot] {
        try await call(method: "agentRevisions", params: RPCIdParams(id: id))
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
        try await call(
            method: "updateAgent",
            params: RPCUpdateAgentParams(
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
        )
    }

    public func listGraphEdges() async throws -> [GraphEdge] {
        try await call(method: "listGraphEdges")
    }

    public func listKnowledge(scope: String?, query: String?) async throws -> [KnowledgeDocument] {
        try await call(method: "listKnowledge")
    }

    public func createMemory(title: String, content: String, scope: KnowledgeScope, ownerID: String) async throws -> KnowledgeDocument {
        try await call(
            method: "createMemory",
            params: RPCCreateMemoryParams(title: title, content: content, scope: scope, ownerID: ownerID)
        )
    }

    public func deleteKnowledge(id: String) async throws {
        try await callVoid(method: "deleteKnowledge", params: RPCIdParams(id: id))
    }

    public func listExecutions() async throws -> [ExecutionRecord] {
        try await call(method: "listExecutions")
    }

    public func submitExecution(
        agentId: String,
        prompt: String,
        routeViaOrchestrator: Bool,
        requireApproval: Bool,
        simulateBehavior: String?
    ) async throws -> ExecutionRecord {
        try await call(
            method: "submitExecution",
            params: RPCSubmitExecutionParams(
                agentId: agentId,
                prompt: prompt,
                routeViaOrchestrator: routeViaOrchestrator,
                requireApproval: requireApproval
            )
        )
    }

    public func cancelExecution(id: String) async throws -> ExecutionRecord {
        try await call(method: "cancelExecution", params: RPCIdParams(id: id))
    }

    public func listApprovals() async throws -> [ApprovalRequest] {
        try await call(method: "listApprovals")
    }

    public func decideApproval(
        id: String,
        decision: String,
        expectedExecutionId: String?,
        expectedOperation: String?,
        expectedAgentRevision: UInt64?
    ) async throws -> ApprovalRequest {
        try await call(
            method: "decideApproval",
            params: RPCDecideApprovalParams(
                id: id,
                decision: decision,
                expectedExecutionId: expectedExecutionId,
                expectedOperation: expectedOperation,
                expectedAgentRevision: expectedAgentRevision
            )
        )
    }

    public func usageSummary() async throws -> UsageSummary {
        try await call(method: "usageSummary")
    }

    public func listAuditEvents() async throws -> [AuditEntry] {
        try await call(method: "listAuditEvents")
    }

    public func emergencyStop() async throws -> EmergencyStopResult {
        try await call(method: "emergencyStop")
    }

    public func resetEmergencyStop() async throws {
        try await callVoid(method: "resetEmergencyStop", params: Optional<RPCEmpty>.none)
    }

    // MARK: - Explicitly Denied Host-Admin Operations on Mobile

    public func startProviderOAuth(providerId: String) async throws -> OAuthStartResponse {
        throw RuntimeClientError.forbidden("Provider authentication is managed exclusively on your Mac.")
    }

    public func cancelProviderOAuth(providerId: String) async throws {
        throw RuntimeClientError.forbidden("Provider authentication is managed exclusively on your Mac.")
    }

    public func refreshProviderModels(providerId: String) async throws -> [ModelDescriptor] {
        try await listModels()
    }

    public func revokeProviderCredentials(providerId: String) async throws {
        throw RuntimeClientError.forbidden("Provider credentials are managed exclusively on your Mac.")
    }

    public func updateProviderSettings(providerId: String, lowestModelCapEnabled: Bool) async throws -> ProviderDescriptor {
        throw RuntimeClientError.forbidden("Provider settings are managed exclusively on your Mac.")
    }

    public func createRuntimeBackup() async throws -> BackupReport {
        throw RuntimeClientError.forbidden("Runtime backups are managed exclusively on your Mac.")
    }

    public func setProviderState(status: String) async throws -> String {
        throw RuntimeClientError.forbidden("Provider state is managed exclusively on your Mac.")
    }

    public func createAgent(id: String, name: String, role: String, workspaceId: String) async throws -> AgentSummary {
        throw RuntimeClientError.forbidden("Agent creation is desktop-first on your Mac.")
    }

    public func archiveAgent(id: String, expectedRevision: UInt64) async throws -> AgentSummary {
        throw RuntimeClientError.forbidden("Agent archival is desktop-first on your Mac.")
    }

    public func restoreAgent(id: String, expectedRevision: UInt64) async throws -> AgentSummary {
        throw RuntimeClientError.forbidden("Agent restoration is desktop-first on your Mac.")
    }

    public func deleteAgent(id: String) async throws {
        throw RuntimeClientError.forbidden("Agent deletion is desktop-first on your Mac.")
    }

    public func addGraphEdge(_ edge: GraphEdge) async throws -> GraphEdge {
        throw RuntimeClientError.forbidden("Graph editing is desktop-first on your Mac.")
    }

    public func updateGraphEdge(fromAgentId: String, toAgentId: String, enabled: Bool?, allowDelegation: Bool?, maxDepth: UInt32?) async throws -> GraphEdge {
        throw RuntimeClientError.forbidden("Graph editing is desktop-first on your Mac.")
    }

    public func removeGraphEdge(fromAgentId: String, toAgentId: String) async throws {
        throw RuntimeClientError.forbidden("Graph editing is desktop-first on your Mac.")
    }

    public func getGraphLayout() async throws -> [String: NodePosition] { [:] }
    public func saveGraphLayout(_ positions: [String: NodePosition]) async throws {
        throw RuntimeClientError.forbidden("Graph layout is desktop-first on your Mac.")
    }

    public func createKnowledge(title: String, content: String, scope: KnowledgeScope, workspaceId: String?, agentId: String?, sourceAuthority: SourceAuthority) async throws -> KnowledgeDocument {
        throw RuntimeClientError.forbidden("Use scoped owner memory on mobile.")
    }

    public func shutdownDaemon() async throws {
        throw RuntimeClientError.forbidden("iPhone cannot shut down the Mac runtime daemon.")
    }

    public nonisolated func eventStream(afterCursor: UInt64) -> AsyncThrowingStream<SSEEvent, Error> {
        let token = UUID()
        return AsyncThrowingStream { continuation in
            Task {
                await self.registerEventStream(id: token, continuation: continuation)
            }
            continuation.onTermination = { _ in
                Task {
                    await self.unregisterEventStream(id: token)
                }
            }
        }
    }

    private func registerEventStream(id: UUID, continuation: AsyncThrowingStream<SSEEvent, Error>.Continuation) {
        eventContinuations[id] = continuation
    }

    private func unregisterEventStream(id: UUID) {
        eventContinuations.removeValue(forKey: id)
    }
}

/// Manages scanning/connecting to a MacBook's `abya-live:` QR ticket and completing
/// 6-digit human verification before handing off a `CompanionRuntimeClient`.
@MainActor @Observable
public final class CompanionLiveConnector {
    public private(set) var confirmation: String?
    public private(set) var notice: String?
    public private(set) var connecting = false
    public private(set) var activeClient: CompanionRuntimeClient?
    public private(set) var connectedHostName: String?

    private var pendingConnection: NWConnection?
    private var handshakeTimeout: Task<Void, Never>?

    public init() {}

    public func connect(_ invitation: String) {
        connect(invitation, loopback: false)
    }

    func connect(_ invitation: String, loopback: Bool) {
        cancelPending()
        do {
            let ticket = try CompanionLiveTicket.parse(invitation, loopback: loopback)
            let params = try ShareTransport.parameters(fingerprint: ticket.fingerprint, loopback: loopback)
            guard let ip = IPv4Address(ticket.address), let port = NWEndpoint.Port(rawValue: ticket.port) else {
                throw ShareFailure.invalid
            }
            let link = NWConnection(host: .ipv4(ip), port: port, using: params)
            pendingConnection = link
            connecting = true
            notice = "Verifying \(ticket.hostName)…"
            link.start(queue: ShareTransport.queue)

            handshakeTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled, self?.pendingConnection === link else { return }
                self?.cancelPending("Pairing timed out. Create a fresh code on your Mac.")
            }

            Task { [weak self] in
                do {
                    let code = Int.random(in: 100000...999999)
                    let hello = ShareHello(challenge: ticket.challenge, code: code, version: 2)
                    try await ShareTransport.send(JSONEncoder().encode(hello), to: link)
                    guard let self, self.pendingConnection === link else { return }
                    self.confirmation = String(code)
                    self.notice = "Approve on your Mac only if both codes match."

                    let replyBytes = try await ShareTransport.receive(link, limit: 16_384)
                    let packet = try JSONDecoder().decode(CompanionWirePacket.self, from: replyBytes)
                    guard self.pendingConnection === link else { return }

                    switch packet {
                    case .approved(let hostName):
                        self.handshakeTimeout?.cancel()
                        self.handshakeTimeout = nil
                        self.pendingConnection = nil
                        self.confirmation = nil
                        self.connecting = false
                        self.notice = nil
                        let runtimeClient = CompanionRuntimeClient(connection: link, hostName: hostName)
                        await runtimeClient.startReceiving()
                        self.connectedHostName = hostName
                        self.activeClient = runtimeClient
                    case .closed(let reason):
                        self.cancelPending(reason)
                    default:
                        self.cancelPending("Unexpected handshake response from Mac.")
                    }
                } catch {
                    if self?.pendingConnection === link {
                        self?.cancelPending("Pairing cancelled or Mac unreachable.")
                    }
                }
            }
        } catch {
            notice = "Invalid or expired invitation. Create a new code on your Mac."
        }
    }

    public func cancelPending(_ reason: String? = nil) {
        handshakeTimeout?.cancel()
        handshakeTimeout = nil
        pendingConnection?.cancel()
        pendingConnection = nil
        confirmation = nil
        connecting = false
        notice = reason
    }

    public func resetActive() {
        activeClient = nil
        connectedHostName = nil
    }
}
