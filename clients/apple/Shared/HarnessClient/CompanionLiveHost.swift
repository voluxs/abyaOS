#if os(macOS)
import CryptoKit
import Foundation
import HarnessContracts
import Network
import Observation
import Security

/// Serializes outbound TLS 1.3 frames so RPC responses and SSE events never interleave.
private actor CompanionFrameWriter {
    private let connection: NWConnection

    init(connection: NWConnection) {
        self.connection = connection
    }

    func send(_ packet: CompanionWirePacket) async throws {
        let data = try JSONEncoder().encode(packet)
        try await ShareTransport.send(data, to: connection)
    }
}

/// Host-side TLS 1.3 private Wi-Fi bridge allowing an explicitly approved iPhone to interact
/// with this MacBook's local `harness-runtime` (including live OpenAI Sign in with ChatGPT)
/// without exposing the loopback daemon or transferring any provider credentials.
@MainActor @Observable
public final class CompanionLiveHost {
    public private(set) var invitation: String?
    public private(set) var confirmation: String?
    public private(set) var approvalID: UUID?
    public private(set) var connected = false
    public private(set) var handledRequests: Int = 0
    public private(set) var notice: String?

    private var listener: NWListener?
    private var peer: NWConnection?
    private var writer: CompanionFrameWriter?
    private var expiry: Task<Void, Never>?
    private var sseTask: Task<Void, Never>?
    private var rpcTask: Task<Void, Never>?
    private var runtimeClient: (any RuntimeClientProtocol)?
    private var challenge: Data?
    private var deadline: ContinuousClock.Instant?

    public init() {}

    public func startPrivateLiveSession(client: any RuntimeClientProtocol) throws {
        try start(client: client, loopback: false)
    }

    func start(client: any RuntimeClientProtocol, loopback: Bool) throws {
        stop()
        guard let address = loopback ? "127.0.0.1" : CompanionHost.wifiAddress(),
              let ip = IPv4Address(address)
        else { throw ShareFailure.invalid }

        let credentials = try ShareIdentity.issue()
        let fingerprint = credentials.fingerprint
        let params = try ShareTransport.parameters(identity: credentials.identity, loopback: loopback)
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(ip), port: .any)

        let server = try NWListener(using: params)
        let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let hostName = Host.current().localizedName ?? "MacBook"

        runtimeClient = client
        challenge = secret
        listener = server
        handledRequests = 0
        setDeadline(120)

        server.stateUpdateHandler = { [weak self, weak server] state in
            Task { @MainActor in
                guard let self, let server, self.listener === server else { return }
                switch state {
                case .ready:
                    guard let port = server.port else {
                        self.stop("No private Wi-Fi port available.")
                        return
                    }
                    let ticket = CompanionLiveTicket(
                        version: 2,
                        address: address,
                        port: port.rawValue,
                        fingerprint: fingerprint,
                        challenge: secret,
                        expiry: Date().addingTimeInterval(120),
                        hostName: hostName
                    )
                    self.invitation = try? ticket.encode()
                case .failed, .waiting:
                    self.stop("Could not start private Wi-Fi companion listener.")
                default:
                    break
                }
            }
        }

        server.newConnectionHandler = { [weak self, weak server] link in
            Task { @MainActor in
                guard let self, let server, self.listener === server, self.peer == nil else {
                    link.cancel()
                    return
                }
                guard case .hostPort(.ipv4(let remote), _) = link.endpoint else {
                    link.cancel()
                    return
                }
                let remoteAddress = remote.rawValue.map(String.init).joined(separator: ".")
                guard loopback ? remoteAddress == "127.0.0.1" : ShareTicket.privateAddress(remoteAddress) else {
                    link.cancel()
                    return
                }
                self.acceptHandshake(link)
            }
        }

        server.start(queue: ShareTransport.queue)
    }

    private func acceptHandshake(_ link: NWConnection) {
        peer = link
        link.start(queue: ShareTransport.queue)

        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            if let self, self.peer === link, self.challenge != nil {
                link.cancel()
            }
        }

        Task { [weak self] in
            do {
                let data = try await ShareTransport.receive(link, limit: 256)
                let hello = try JSONDecoder().decode(ShareHello.self, from: data)
                guard let self, self.peer === link, self.challenge == hello.challenge,
                      self.deadline.map({ ContinuousClock.now < $0 }) == true,
                      hello.version == 2, (100000...999999).contains(hello.code)
                else { throw ShareFailure.invalid }

                self.challenge = nil
                self.invitation = nil
                self.listener?.cancel()
                self.listener = nil
                self.approvalID = UUID()
                self.confirmation = String(hello.code)
            } catch {
                link.cancel()
                guard let self, self.peer === link else { return }
                if self.challenge == nil {
                    self.stop("iPhone disconnected.")
                } else {
                    self.peer = nil
                }
            }
        }
    }

    public func approve(_ id: UUID) {
        guard approvalID == id, confirmation != nil, let peer, let client = runtimeClient,
              deadline.map({ ContinuousClock.now < $0 }) == true
        else { return }

        approvalID = nil
        confirmation = nil
        connected = true
        setDeadline(1800)

        let frameWriter = CompanionFrameWriter(connection: peer)
        self.writer = frameWriter
        let hostName = Host.current().localizedName ?? "MacBook"

        // Start SSE event forwarder from Mac daemon -> iPhone
        sseTask = Task { [weak self] in
            do {
                try await frameWriter.send(.approved(hostName: hostName))
                for try await event in client.eventStream(afterCursor: 0) {
                    if Task.isCancelled { break }
                    try await frameWriter.send(.event(SSEEventWire(event)))
                }
            } catch {
                // Stream ended or connection closed; RPC loop handles disconnect cleanup.
            }
            _ = self
        }

        // Start bounded allowlisted RPC dispatch loop
        rpcTask = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let bytes = try await ShareTransport.receive(peer, limit: 65_536)
                    let request = try JSONDecoder().decode(CompanionRPCRequest.self, from: bytes)
                    let response = await Self.dispatch(request: request, client: client)
                    try await frameWriter.send(response)
                    await MainActor.run {
                        if self?.peer === peer {
                            self?.handledRequests += 1
                        }
                    }
                }
            } catch {
                await MainActor.run {
                    if self?.peer === peer {
                        self?.stop("iPhone disconnected.")
                    }
                }
            }
        }
    }

    private static func dispatch(
        request: CompanionRPCRequest,
        client: any RuntimeClientProtocol
    ) async -> CompanionWirePacket {
        do {
            let encoder = JSONEncoder()
            let decoder = JSONDecoder()

            func decodeParams<T: Decodable>(_ type: T.Type) throws -> T {
                guard let data = request.payload else {
                    throw RuntimeClientError.invalidInput("Missing payload for \(request.method)")
                }
                return try decoder.decode(T.self, from: data)
            }

            let responsePayload: Data
            switch request.method {
            case "health":
                responsePayload = try encoder.encode(try await client.health())
            case "listProviders":
                responsePayload = try encoder.encode(try await client.listProviders())
            case "listModels":
                responsePayload = try encoder.encode(try await client.listModels())
            case "listConversations":
                let p = try decodeParams(RPCListConversationsParams.self)
                responsePayload = try encoder.encode(try await client.listConversations(agentId: p.agentId, includeArchived: p.includeArchived))
            case "createConversation":
                let p = try decodeParams(RPCCreateConversationParams.self)
                responsePayload = try encoder.encode(try await client.createConversation(agentId: p.agentId, title: p.title))
            case "getConversation":
                let p = try decodeParams(RPCIdParams.self)
                responsePayload = try encoder.encode(try await client.getConversation(id: p.id))
            case "renameConversation":
                let p = try decodeParams(RPCRenameParams.self)
                responsePayload = try encoder.encode(try await client.renameConversation(id: p.id, title: p.title))
            case "archiveConversation":
                let p = try decodeParams(RPCIdParams.self)
                responsePayload = try encoder.encode(try await client.archiveConversation(id: p.id))
            case "restoreConversation":
                let p = try decodeParams(RPCIdParams.self)
                responsePayload = try encoder.encode(try await client.restoreConversation(id: p.id))
            case "deleteConversation":
                let p = try decodeParams(RPCIdParams.self)
                try await client.deleteConversation(id: p.id)
                responsePayload = try encoder.encode(RPCEmpty())
            case "sendConversationMessage":
                let p = try decodeParams(RPCSendMessageParams.self)
                let exec = try await client.sendConversationMessage(
                    conversationId: p.conversationId,
                    content: p.content,
                    routeViaOrchestrator: p.routeViaOrchestrator,
                    requireApproval: p.requireApproval,
                    simulateBehavior: nil
                )
                responsePayload = try encoder.encode(exec)
            case "listAgents":
                responsePayload = try encoder.encode(try await client.listAgents())
            case "agentRevisions":
                let p = try decodeParams(RPCIdParams.self)
                responsePayload = try encoder.encode(try await client.agentRevisions(id: p.id))
            case "updateAgent":
                let p = try decodeParams(RPCUpdateAgentParams.self)
                let updated = try await client.updateAgent(
                    id: p.id,
                    expectedRevision: p.expectedRevision,
                    name: p.name,
                    role: p.role,
                    description: p.description,
                    availability: p.availability,
                    instructions: p.instructions,
                    modelPolicy: p.modelPolicy,
                    inferencePolicy: p.inferencePolicy,
                    capabilities: p.capabilities,
                    knowledgeIds: p.knowledgeIds,
                    isOrchestrator: p.isOrchestrator
                )
                responsePayload = try encoder.encode(updated)
            case "listGraphEdges":
                responsePayload = try encoder.encode(try await client.listGraphEdges())
            case "listKnowledge":
                let all = try await client.listKnowledge(scope: nil, query: nil)
                let memoriesOnly = all.filter { $0.useAsMemory && $0.sourceAuthority == .owner }
                responsePayload = try encoder.encode(memoriesOnly)
            case "createMemory":
                let p = try decodeParams(RPCCreateMemoryParams.self)
                responsePayload = try encoder.encode(try await client.createMemory(title: p.title, content: p.content, scope: p.scope, ownerID: p.ownerID))
            case "deleteKnowledge":
                let p = try decodeParams(RPCIdParams.self)
                try await client.deleteKnowledge(id: p.id)
                responsePayload = try encoder.encode(RPCEmpty())
            case "listExecutions":
                responsePayload = try encoder.encode(try await client.listExecutions())
            case "submitExecution":
                let p = try decodeParams(RPCSubmitExecutionParams.self)
                let exec = try await client.submitExecution(
                    agentId: p.agentId,
                    prompt: p.prompt,
                    routeViaOrchestrator: p.routeViaOrchestrator,
                    requireApproval: p.requireApproval,
                    simulateBehavior: nil
                )
                responsePayload = try encoder.encode(exec)
            case "cancelExecution":
                let p = try decodeParams(RPCIdParams.self)
                responsePayload = try encoder.encode(try await client.cancelExecution(id: p.id))
            case "listApprovals":
                responsePayload = try encoder.encode(try await client.listApprovals())
            case "decideApproval":
                let p = try decodeParams(RPCDecideApprovalParams.self)
                let decided = try await client.decideApproval(
                    id: p.id,
                    decision: p.decision,
                    expectedExecutionId: p.expectedExecutionId,
                    expectedOperation: p.expectedOperation,
                    expectedAgentRevision: p.expectedAgentRevision
                )
                responsePayload = try encoder.encode(decided)
            case "usageSummary":
                responsePayload = try encoder.encode(try await client.usageSummary())
            case "listAuditEvents":
                responsePayload = try encoder.encode(try await client.listAuditEvents())
            case "emergencyStop":
                responsePayload = try encoder.encode(try await client.emergencyStop())
            case "resetEmergencyStop":
                try await client.resetEmergencyStop()
                responsePayload = try encoder.encode(RPCEmpty())
            default:
                return .response(
                    id: request.id,
                    ok: false,
                    payload: nil,
                    errorCode: "forbidden",
                    errorMessage: "Method '\(request.method)' is not permitted from mobile."
                )
            }

            return .response(id: request.id, ok: true, payload: responsePayload, errorCode: nil, errorMessage: nil)
        } catch let err as RuntimeClientError {
            let (code, msg) = Self.encodeError(err)
            return .response(id: request.id, ok: false, payload: nil, errorCode: code, errorMessage: msg)
        } catch {
            return .response(id: request.id, ok: false, payload: nil, errorCode: "transport", errorMessage: error.localizedDescription)
        }
    }

    private static func encodeError(_ error: RuntimeClientError) -> (String, String) {
        switch error {
        case .unauthorized: return ("unauthorized", "Unauthorized")
        case .emergencyStopped: return ("emergency_stopped", "Emergency stop is active")
        case .revisionConflict: return ("revision_conflict", "Revision conflict")
        case .notFound(let msg): return ("not_found", msg)
        case .invalidInput(let msg): return ("invalid_input", msg)
        case .quotaExhausted(let msg): return ("quota_exhausted", msg)
        case .queueFull: return ("queue_full", "Runtime queue is full")
        case .cursorExpired: return ("cursor_expired", "Event cursor expired")
        case .forbidden(let msg): return ("forbidden", msg)
        case .transport(let msg): return ("transport", msg)
        case .selfLoopNotAllowed: return ("invalid_input", "Self loop not allowed")
        case .invalidMaxDepth: return ("invalid_input", "Invalid max depth")
        }
    }

    private func setDeadline(_ seconds: Int) {
        deadline = .now.advanced(by: .seconds(seconds))
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled {
                self?.stop("Session expired.")
            }
        }
    }

    public func stop(_ reason: String? = nil) {
        expiry?.cancel()
        sseTask?.cancel()
        rpcTask?.cancel()
        listener?.cancel()
        peer?.cancel()
        expiry = nil
        sseTask = nil
        rpcTask = nil
        listener = nil
        peer = nil
        writer = nil
        approvalID = nil
        confirmation = nil
        invitation = nil
        challenge = nil
        runtimeClient = nil
        deadline = nil
        connected = false
        notice = reason
    }
}
#endif
