#if os(macOS)
import Foundation
import CryptoKit
import Network
import Security
import SystemConfiguration
import Observation

struct ShareIdentity {
    let identity: SecIdentity
    let fingerprint: Data

    // One ephemeral signing key per invitation. Only public certificate configuration
    // touches disk. No shell, arguments from the phone, user identity or trust-store edits.
    static func issue() throws -> ShareIdentity {
        let key = P256.Signing.PrivateKey()
        let config = """
        [req]
        distinguished_name=dn
        prompt=no
        x509_extensions=server
        [dn]
        CN=abya-pair.local
        [server]
        basicConstraints=critical,CA:FALSE
        keyUsage=critical,digitalSignature
        extendedKeyUsage=serverAuth
        subjectAltName=DNS:abya-pair.local
        """
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data((config + "\n").utf8).write(to: path, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: path) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = ["req", "-new", "-x509", "-sha256", "-days", "1", "-key", "/dev/stdin",
                             "-config", path.path, "-outform", "DER"]
        process.environment = ["PATH": "/usr/bin:/bin"]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data((key.pemRepresentation + "\n").utf8))
        try input.fileHandleForWriting.close()
        let bytes = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                          kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary
        guard process.terminationStatus == 0,
              let cert = SecCertificateCreateWithData(nil, bytes as CFData),
              let signing = SecKeyCreateWithData(key.x963Representation as CFData, attributes, nil),
              let identity = SecIdentityCreate(nil, cert, signing) else { throw ShareFailure.identity }
        return Self(identity: identity, fingerprint: Data(SHA256.hash(data: bytes)))
    }
}

@MainActor @Observable
public final class CompanionHost {
    public private(set) var invitation: String?
    public private(set) var confirmation: String?
    public private(set) var approvalID: UUID?
    public private(set) var sharing = false
    public private(set) var notice: String?
    private var listener: NWListener?
    private var peer: NWConnection?
    private var expiry: Task<Void, Never>?
    private var reader: (@Sendable () async throws -> CompanionSnapshot)?
    private var challenge: Data?
    private var refreshing = false
    private var deadline: ContinuousClock.Instant?
    public init() {}

    public static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let list else { return nil }
        defer { freeifaddrs(list) }
        let interfaces = (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [])
            .filter { SCNetworkInterfaceGetInterfaceType($0) == kSCNetworkInterfaceTypeIEEE80211 }
            .compactMap { SCNetworkInterfaceGetBSDName($0) as String? }
        for cursor in sequence(first: list, next: { $0.pointee.ifa_next }) {
            let element = cursor.pointee
            guard let addr = element.ifa_addr, addr.pointee.sa_family == AF_INET,
                  interfaces.contains(String(cString: element.ifa_name)) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let value = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if ShareTicket.privateAddress(value) { return value }
            }
        }
        return nil
    }

    public func startPrivateShare(read: @escaping @Sendable () async throws -> CompanionSnapshot) throws {
        try start(loopback: false, read: read)
    }

    func start(loopback: Bool, read: @escaping @Sendable () async throws -> CompanionSnapshot) throws {
        stop()
        guard let address = loopback ? "127.0.0.1" : Self.wifiAddress(), let ip = IPv4Address(address)
        else { throw ShareFailure.invalid }
        let credentials = try ShareIdentity.issue()
        let fingerprint = credentials.fingerprint
        let params = try ShareTransport.parameters(identity: credentials.identity, loopback: loopback)
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(ip), port: .any)
        let server = try NWListener(using: params)
        let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        reader = read
        challenge = secret
        listener = server
        setDeadline(120)
        server.stateUpdateHandler = { [weak self, weak server] state in
            Task { @MainActor in
                guard let self, let server, self.listener === server else { return }
                switch state {
                case .ready:
                    guard let port = server.port else { self.stop("No private port available."); return }
                    let ticket = ShareTicket(version: 1, address: address, port: port.rawValue,
                        fingerprint: fingerprint, challenge: secret, expiry: Date().addingTimeInterval(120))
                    self.invitation = try? ticket.encode()
                case .failed, .waiting: self.stop("Could not start private sharing.")
                default: break
                }
            }
        }
        server.newConnectionHandler = { [weak self, weak server] link in
            Task { @MainActor in
                guard let self, let server, self.listener === server, self.peer == nil else { link.cancel(); return }
                guard case .hostPort(.ipv4(let remote), _) = link.endpoint else { link.cancel(); return }
                let remoteAddress = remote.rawValue.map(String.init).joined(separator: ".")
                guard loopback ? remoteAddress == "127.0.0.1" : ShareTicket.privateAddress(remoteAddress) else {
                    link.cancel()
                    return
                }
                self.accept(link)
            }
        }
        server.start(queue: ShareTransport.queue)
    }

    private func accept(_ link: NWConnection) {
        peer = link
        link.start(queue: ShareTransport.queue)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if let self, self.peer === link, self.challenge != nil { link.cancel() }
        }
        Task { [weak self] in
            do {
                let data = try await ShareTransport.receive(link, limit: 256)
                let hello = try JSONDecoder().decode(ShareHello.self, from: data)
                guard let self, self.peer === link, self.challenge == hello.challenge,
                      self.deadline.map({ ContinuousClock.now < $0 }) == true,
                      hello.version == 1, (100000...999999).contains(hello.code) else { throw ShareFailure.invalid }
                self.challenge = nil
                self.invitation = nil
                self.listener?.cancel()
                self.listener = nil
                self.approvalID = UUID()
                self.confirmation = String(hello.code)
                // No phone-supplied RPC, path, filters or mutation after authentication.
                _ = try await ShareTransport.receive(link, limit: 1)
                self.stopIfCurrent(link)
            } catch {
                link.cancel()
                guard let self, self.peer === link else { return }
                if self.challenge == nil { self.stop("iPhone disconnected.") } else { self.peer = nil }
            }
        }
    }

    private func stopIfCurrent(_ link: NWConnection) {
        if peer === link { stop("Session closed.") }
    }

    public func approve(_ id: UUID) {
        guard approvalID == id, confirmation != nil, peer != nil, deadline.map({ ContinuousClock.now < $0 }) == true else { return }
        approvalID = nil
        confirmation = nil
        sharing = true
        setDeadline(600)
        refresh()
    }

    public func refresh() {
        guard sharing, !refreshing, let peer, let reader else { return }
        refreshing = true
        Task { [weak self] in
            do {
                let data = try JSONEncoder().encode(try await reader())
                guard let self, self.peer === peer, self.sharing,
                      self.deadline.map({ ContinuousClock.now < $0 }) == true else { return }
                try await ShareTransport.send(data, to: peer)
                if self.peer === peer { self.refreshing = false }
            } catch { self?.stopIfCurrent(peer) }
        }
    }

    private func setDeadline(_ seconds: Int) {
        deadline = .now.advanced(by: .seconds(seconds))
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.stop("Session expired.") }
        }
    }

    public func stop(_ reason: String? = nil) {
        expiry?.cancel()
        listener?.cancel()
        peer?.cancel()
        listener = nil
        peer = nil
        approvalID = nil
        confirmation = nil
        invitation = nil
        challenge = nil
        reader = nil
        deadline = nil
        sharing = false
        refreshing = false
        notice = reason
    }
}
#endif
