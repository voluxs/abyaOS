import Foundation

public enum RuntimeLaunchError: Error, Sendable, Equatable {
    case binaryNotFound
    case startupTimedOut
    case healthCheckFailed(String)
    case launchFailed(String)
}

public protocol DaemonConnecting: Sendable {
    func connectOrLaunchDaemon() async throws -> LaunchedDaemon
}

public struct LaunchedDaemon: Sendable {
    public let client: any RuntimeClientProtocol
    public let port: UInt16
    public let stateDirectory: String
    public let reconnected: Bool

    public init(
        client: any RuntimeClientProtocol,
        port: UInt16,
        stateDirectory: String,
        reconnected: Bool
    ) {
        self.client = client
        self.port = port
        self.stateDirectory = stateDirectory
        self.reconnected = reconnected
    }
}

private struct DaemonDescriptorFile: Codable {
    let pid: UInt32
    let port: UInt16
    let token: String
}

#if os(macOS)
/// Manages connecting to or launching the independent background `harness-runtime --serve` daemon (RT-01).
///
/// The daemon outlives the macOS application window and process. Reopening the app checks
/// `<stateDir>/daemon.json` and reconnects to the already-running daemon before spawning a new one.
public final class LocalDaemonLauncher: DaemonConnecting, @unchecked Sendable {
    private var lastLaunchedProcess: Process?
    public let stateDirectoryOverride: URL?

    public init(stateDirectoryOverride: URL? = nil) {
        self.stateDirectoryOverride = stateDirectoryOverride
    }

    public func resolveStateDirectory() throws -> URL {
        if let override = stateDirectoryOverride {
            try FileManager.default.createDirectory(at: override, withIntermediateDirectories: true)
            return override
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let stateDir = appSupport.appendingPathComponent("AgentHarness", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        return stateDir
    }

    public func locateBinary() -> URL? {
        #if !ABYA_PAIRING_PREVIEW
        if let envPath = ProcessInfo.processInfo.environment["HARNESS_RUNTIME_BIN"],
           !envPath.isEmpty,
           FileManager.default.isExecutableFile(atPath: envPath) {
            return URL(fileURLWithPath: envPath)
        }

        #endif
        let helperURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/harness-runtime")
        if FileManager.default.isExecutableFile(atPath: helperURL.path) {
            return helperURL
        }

        return nil
    }

    /// Non-blocking async daemon connection/launch for `AppLifecycleCoordinator` (never blocks main thread).
    public func connectOrLaunchDaemon() async throws -> LaunchedDaemon {
        let stateDir = try resolveStateDirectory()
        if let existing = await tryReconnect(stateDir: stateDir) {
            return existing
        }
        guard locateBinary() != nil else {
            throw RuntimeLaunchError.binaryNotFound
        }
        return try await Task.detached(priority: .userInitiated) { [self] in
            guard let launched = try self.launchNew(stateDir: stateDir) else {
                throw RuntimeLaunchError.binaryNotFound
            }
            return launched
        }.value
    }

    /// Reconnects to an already-running independent daemon if healthy; otherwise launches one.
    public func connectOrLaunch() async throws -> LaunchedDaemon? {
        let stateDir = try resolveStateDirectory()
        if let existing = await tryReconnect(stateDir: stateDir) {
            return existing
        }
        return try await Task.detached(priority: .userInitiated) { [self] in
            try self.launchNew(stateDir: stateDir)
        }.value
    }

    /// Synchronous convenience wrapper for app initialization.
    public func launchIfAvailable() throws -> LaunchedDaemon? {
        let stateDir = try resolveStateDirectory()
        if let desc = readDescriptor(stateDir: stateDir), isPortResponsive(port: desc.port, token: desc.token) {
            let client = HTTPRuntimeClient(baseURL: "http://127.0.0.1:\(desc.port)", token: desc.token)
            return LaunchedDaemon(client: client, port: desc.port, stateDirectory: stateDir.path, reconnected: true)
        }
        return try launchNew(stateDir: stateDir)
    }

    private func tryReconnect(stateDir: URL) async -> LaunchedDaemon? {
        guard let desc = readDescriptor(stateDir: stateDir) else { return nil }
        let client = HTTPRuntimeClient(baseURL: "http://127.0.0.1:\(desc.port)", token: desc.token)
        if (try? await client.health()) != nil {
            return LaunchedDaemon(client: client, port: desc.port, stateDirectory: stateDir.path, reconnected: true)
        }
        return nil
    }

    private func readDescriptor(stateDir: URL) -> DaemonDescriptorFile? {
        let url = stateDir.appendingPathComponent("daemon.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(DaemonDescriptorFile.self, from: data)
    }

    private func isPortResponsive(port: UInt16, token: String) -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/v1/health") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.0
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let sem = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var ok = false }
        let box = Box()
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            if let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                box.ok = true
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 1.5)
        return box.ok
    }

    private func launchNew(stateDir: URL) throws -> LaunchedDaemon? {
        guard let binaryURL = locateBinary() else {
            return nil
        }

        let token = UUID().uuidString
        let proc = Process()
        proc.executableURL = binaryURL
        proc.arguments = [
            "--serve",
            "--port", "0",
            "--token", token,
            "--state-dir", stateDir.path
        ]

        let stdoutPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = FileHandle.nullDevice

        try proc.run()
        self.lastLaunchedProcess = proc

        let handle = stdoutPipe.fileHandleForReading
        var buffer = Data()
        var discoveredPort: UInt16?
        let deadline = Date().addingTimeInterval(5.0)

        while Date() < deadline {
            let chunk = handle.availableData
            if chunk.isEmpty {
                break
            }
            buffer.append(chunk)
            if let text = String(data: buffer, encoding: .utf8) {
                for line in text.split(whereSeparator: \.isNewline) {
                    if line.hasPrefix("READY_PORT="),
                       let port = UInt16(line.dropFirst("READY_PORT=".count)) {
                        discoveredPort = port
                        break
                    }
                }
            }
            if discoveredPort != nil {
                break
            }
        }

        guard let port = discoveredPort else {
            terminate()
            throw RuntimeClientError.transport("harness-runtime did not emit READY_PORT within 5s")
        }

        let client = HTTPRuntimeClient(baseURL: "http://127.0.0.1:\(port)", token: token)
        return LaunchedDaemon(client: client, port: port, stateDirectory: stateDir.path, reconnected: false)
    }

    /// Explicitly terminates only when requested by the owner or test harness (NOT on app window close).
    public func terminate() {
        if let proc = lastLaunchedProcess, proc.isRunning {
            proc.terminate()
            proc.waitUntilExit()
        }
        lastLaunchedProcess = nil
    }
}

#endif
