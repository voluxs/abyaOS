import Foundation
import CryptoKit
import Network
import Security
import Observation

/// Intentionally smaller than ConversationDetail. The phone never receives host
/// credentials, tool records, internal instructions or unrelated knowledge.
public struct CompanionSnapshot: Codable, Sendable {
    public struct Message: Codable, Identifiable, Sendable {
        public let id, role, content, status: String
    }
    public struct Memory: Codable, Identifiable, Sendable {
        public let id, scope, content: String
    }
    public let version, agent, title: String
    public let messages: [Message]
    public let memories: [Memory]

    static func decode(_ data: Data) throws -> Self {
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard data.count <= 1_048_576, value.version == "abya-read-1",
              value.messages.count <= 100, value.memories.count <= 40,
              Set(value.messages.map(\.id)).count == value.messages.count,
              Set(value.memories.map(\.id)).count == value.memories.count,
              value.messages.allSatisfy({ ["user", "assistant"].contains($0.role) }),
              value.memories.allSatisfy({ ["workspace", "agent"].contains($0.scope) })
        else { throw ShareFailure.invalid }
        return value
    }
}

enum ShareFailure: Error { case invalid, closed, identity }

struct ShareTicket: Codable, Sendable {
    let version: Int
    let address: String
    let port: UInt16
    let fingerprint: Data
    let challenge: Data
    let expiry: Date

    static func privateAddress(_ address: String) -> Bool {
        guard let ip = IPv4Address(address), ip.rawValue.count == 4 else { return false }
        let bytes = Array(ip.rawValue)
        guard address == bytes.map({ String($0) }).joined(separator: ".") else { return false }
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1]))
            || (bytes[0] == 192 && bytes[1] == 168)
    }

    func encode() throws -> String {
        "abya-read:" + (try JSONEncoder().encode(self)).base64EncodedString()
    }

    static func parse(_ code: String, loopback: Bool = false) throws -> ShareTicket {
        guard code.utf8.count < 1024, code.hasPrefix("abya-read:"),
              let bytes = Data(base64Encoded: String(code.dropFirst("abya-read:".count))) else { throw ShareFailure.invalid }
        let ticket = try JSONDecoder().decode(ShareTicket.self, from: bytes)
        guard ticket.version == 1, ticket.port > 1023, ticket.challenge.count == 32,
              ticket.fingerprint.count == 32, ticket.expiry.timeIntervalSinceNow > 0,
              ticket.expiry.timeIntervalSinceNow <= 150,
              loopback ? ticket.address == "127.0.0.1" : privateAddress(ticket.address)
        else { throw ShareFailure.invalid }
        return ticket
    }
}

enum ShareTransport {
    static let queue = DispatchQueue(label: "abya.private-share")
    static let hostname = "abya-pair.local"

    static func parameters(identity: SecIdentity? = nil, fingerprint: Data? = nil, loopback: Bool) throws -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        if let identity, let local = sec_identity_create(identity) {
            sec_protocol_options_set_local_identity(options, local)
        } else if let fingerprint {
            sec_protocol_options_set_tls_server_name(options, hostname)
            sec_protocol_options_set_verify_block(options, { _, trust, complete in
                let peer = sec_trust_copy_ref(trust).takeRetainedValue()
                guard let leaf = (SecTrustCopyCertificateChain(peer) as? [SecCertificate])?.first,
                      Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data)) == fingerprint,
                      SecTrustSetPolicies(peer, SecPolicyCreateSSL(true, hostname as CFString)) == errSecSuccess,
                      SecTrustSetAnchorCertificates(peer, [leaf] as CFArray) == errSecSuccess,
                      SecTrustSetAnchorCertificatesOnly(peer, true) == errSecSuccess,
                      SecTrustSetNetworkFetchAllowed(peer, false) == errSecSuccess
                else { complete(false); return }
                complete(SecTrustEvaluateWithError(peer, nil))
            }, queue)
        } else { throw ShareFailure.identity }
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        if !loopback { parameters.requiredInterfaceType = .wifi }
        return parameters
    }

    static func send(_ payload: Data, to connection: NWConnection) async throws {
        guard !payload.isEmpty, payload.count <= 1_048_576 else { throw ShareFailure.invalid }
        var count = UInt32(payload.count).bigEndian
        let framed = withUnsafeBytes(of: &count) { Data($0) } + payload
        try await withCheckedThrowingContinuation { (resume: CheckedContinuation<Void, Error>) in
            connection.send(content: framed, completion: .contentProcessed { error in
                if let error { resume.resume(throwing: error) } else { resume.resume() }
            })
        }
    }

    static func receive(_ connection: NWConnection, limit: Int) async throws -> Data {
        func exact(_ length: Int) async throws -> Data {
            var bytes = Data()
            while bytes.count < length {
                let remaining = length - bytes.count
                let piece: Data = try await withCheckedThrowingContinuation { resume in
                    connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, _, error in
                        guard error == nil, let data, !data.isEmpty else {
                            resume.resume(throwing: ShareFailure.closed); return
                        }
                        resume.resume(returning: data)
                    }
                }
                bytes.append(piece)
            }
            return bytes
        }
        let length = try await exact(4).reduce(0) { ($0 << 8) | Int($1) }
        guard length > 0, length <= limit else { throw ShareFailure.invalid }
        return try await exact(length)
    }
}

struct ShareHello: Codable, Sendable {
    let challenge: Data
    let code: Int
    let version: Int
}

@MainActor @Observable
public final class CompanionReceiver {
    public private(set) var snapshot: CompanionSnapshot?
    public private(set) var receivedAt: Date?
    public private(set) var confirmation: String?
    public private(set) var notice: String?
    public private(set) var connected = false
    private var connection: NWConnection?
    private var expiry: Task<Void, Never>?
    public init() {}

    public func connect(_ invitation: String) { connect(invitation, loopback: false) }

    func connect(_ invitation: String, loopback: Bool) {
        close()
        do {
            let ticket = try ShareTicket.parse(invitation, loopback: loopback)
            let params = try ShareTransport.parameters(fingerprint: ticket.fingerprint, loopback: loopback)
            guard let ip = IPv4Address(ticket.address), let port = NWEndpoint.Port(rawValue: ticket.port)
            else { throw ShareFailure.invalid }
            let link = NWConnection(host: .ipv4(ip), port: port, using: params)
            connection = link
            connected = true
            notice = "Verifying Mac…"
            link.start(queue: ShareTransport.queue)
            setDeadline(120, link)
            Task { [weak self] in
                do {
                    let code = Int.random(in: 100000...999999)
                    let hello = ShareHello(challenge: ticket.challenge, code: code, version: 1)
                    try await ShareTransport.send(JSONEncoder().encode(hello), to: link)
                    guard let self, self.connection === link else { return }
                    self.confirmation = String(code)
                    self.notice = "Approve on your Mac only if both codes match."
                    while self.connection === link {
                        let packet = try await ShareTransport.receive(link, limit: 1_048_576)
                        guard self.connection === link else { return }
                        let value = try CompanionSnapshot.decode(packet)
                        if self.snapshot == nil { self.setDeadline(600, link) }
                        self.receivedAt = Date()
                        self.snapshot = value
                        self.notice = nil
                        self.confirmation = nil
                    }
                } catch {
                    if self?.connection === link { self?.close("Sharing ended. Scan a new code to reconnect.") }
                }
            }
        } catch { notice = "Invalid or expired invitation. Create a new code on your Mac." }
    }

    private func setDeadline(_ seconds: Int, _ link: NWConnection) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, self?.connection === link else { return }
            self?.close("Session expired.")
        }
    }

    public func close(_ reason: String? = nil) {
        expiry?.cancel()
        connection?.cancel()
        connection = nil
        receivedAt = nil
        snapshot = nil
        confirmation = nil
        notice = reason
        connected = false
    }
}
