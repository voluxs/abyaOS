import Foundation
import HarnessContracts
import HarnessClient
import Observation

public enum IOSRuntimeMode: Equatable, Sendable {
    case simulatedDevelopment
    case remoteConnected(hostLabel: String, runtimeVersion: String)

    public var isSimulated: Bool {
        if case .simulatedDevelopment = self { return true }
        return false
    }

    public var badgeLabel: String {
        switch self {
        case .simulatedDevelopment:
            return "Simulated Development"
        case .remoteConnected(let hostLabel, _):
            return hostLabel.isEmpty ? "Connected Remote" : "Connected · \(hostLabel)"
        }
    }
}

public enum IOSSceneLifecyclePhase: Equatable, Sendable {
    case active
    case inactive
    case background
}

public enum IOSLifecycleState: Equatable, Sendable {
    case launching
    case firstTimeSetup
    case unpaired
    case disconnected(reason: String, hadActiveExecution: Bool)
    case connecting
    case reconnecting(attempt: Int, reason: String)
    case versionIncompatible(runtimeVersion: String, contractVersion: String, requiredContract: String)
    case unauthorized(reason: String)
    case revoked(reason: String)
    case ready(IOSRuntimeMode)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var shortLabel: String {
        switch self {
        case .launching: return "Launching"
        case .firstTimeSetup: return "First-Time Setup"
        case .unpaired: return "Unpaired Device"
        case .disconnected: return "Disconnected"
        case .connecting: return "Connecting"
        case .reconnecting(let attempt, _): return "Reconnecting (Attempt \(attempt))"
        case .versionIncompatible: return "Incompatible Runtime"
        case .unauthorized: return "Unauthorized"
        case .revoked: return "Device Access Revoked"
        case .ready(let mode): return mode.badgeLabel
        }
    }
}

/// Mobile application lifecycle coordinator for the iOS companion.
///
/// Designed for clean convergence with `SLICE-05`'s `AppLifecycleCoordinator` once integrated,
/// while modeling iOS-specific states (unpaired device, background/foreground transitions,
/// network interruptions distinct from execution cancellation, and revoked device access).
/// Never discovers or launches a local Mac daemon on loopback.
@MainActor
@Observable
public final class IOSLifecycleCoordinator {
    public private(set) var state: IOSLifecycleState = .launching
    public private(set) var isInBackground: Bool = false
    public private(set) var lastHealth: RuntimeHealth?
    public private(set) var lastStatusNote: String?
    public private(set) var reconnectAttempts: Int = 0

    private var client: any RuntimeClientProtocol
    private let preferencesStore: any IOSPreferencesStoring
    public let expectedContractVersion: String

    public init(
        client: any RuntimeClientProtocol,
        preferencesStore: any IOSPreferencesStoring,
        expectedContractVersion: String = ContractVersion.v1Draft
    ) {
        self.client = client
        self.preferencesStore = preferencesStore
        self.expectedContractVersion = expectedContractVersion
    }

    public func start() async {
        let prefs = preferencesStore.load()
        guard prefs.hasCompletedSetup else {
            state = .firstTimeSetup
            lastStatusNote = "Complete first-time setup to begin."
            return
        }

        switch prefs.connectionMode {
        case .remoteUnconfigured:
            state = .unpaired
            lastStatusNote = "Remote pairing is not yet enabled in this development build."
        case .simulatedDevelopment:
            await connect()
        }
    }

    public func completeFirstTimeSetup(mode: IOSConnectionMode) async {
        var prefs = preferencesStore.load()
        prefs.hasCompletedSetup = true
        prefs.connectionMode = mode
        preferencesStore.save(prefs)

        switch mode {
        case .simulatedDevelopment:
            await connect()
        case .remoteUnconfigured:
            state = .unpaired
            lastStatusNote = "Device is unpaired. Remote pairing requires an approved encrypted transport."
        }
    }

    public func enterSimulatedDevelopmentMode() async {
        var prefs = preferencesStore.load()
        prefs.hasCompletedSetup = true
        prefs.connectionMode = .simulatedDevelopment
        preferencesStore.save(prefs)
        await connect()
    }

    public func enterUnpairedState() {
        var prefs = preferencesStore.load()
        prefs.hasCompletedSetup = true
        prefs.connectionMode = .remoteUnconfigured
        preferencesStore.save(prefs)
        state = .unpaired
        lastStatusNote = "Device is unpaired. No remote runtime credentials are configured."
    }

    public func resetSetup() {
        preferencesStore.reset()
        lastHealth = nil
        reconnectAttempts = 0
        state = .firstTimeSetup
        lastStatusNote = "Preferences reset. Ready for first-time setup."
    }

    public func switchClient(_ newClient: any RuntimeClientProtocol, hostLabel: String?) async {
        self.client = newClient
        var prefs = preferencesStore.load()
        prefs.hasCompletedSetup = true
        prefs.configuredHostLabel = hostLabel ?? ""
        prefs.connectionMode = (newClient is CompanionRuntimeClient) ? .simulatedDevelopment : .simulatedDevelopment
        preferencesStore.save(prefs)
        await connect()
    }

    public func connect() async {
        state = .connecting
        reconnectAttempts = 0
        await verifyRuntimeHealth(isReconnect: false)
    }

    public func reconnect() async {
        reconnectAttempts += 1
        state = .reconnecting(attempt: reconnectAttempts, reason: "Checking runtime availability…")
        await verifyRuntimeHealth(isReconnect: true)
    }

    public func handleScenePhaseChange(_ phase: IOSSceneLifecyclePhase, hasActiveExecution: Bool) async {
        switch phase {
        case .background:
            isInBackground = true
            lastStatusNote = hasActiveExecution
                ? "App backgrounded. Any host execution continues independently; no background inference is initiated by iOS."
                : "App backgrounded. Foreground stream paused."
        case .inactive:
            break
        case .active:
            let wasInBackground = isInBackground
            isInBackground = false
            if wasInBackground {
                switch state {
                case .ready, .disconnected:
                    await verifyRuntimeHealth(isReconnect: true)
                default:
                    break
                }
            }
        }
    }

    public func handleNetworkInterruption(reason: String, activeExecutionId: String?) {
        let hadActive = activeExecutionId != nil
        state = .disconnected(reason: reason, hadActiveExecution: hadActive)
        if hadActive {
            lastStatusNote = "Connection interrupted. Active execution on the host is not automatically cancelled, and uncertain messages are not automatically resubmitted."
        } else {
            lastStatusNote = "Connection interrupted: \(reason)"
        }
    }

    private func verifyRuntimeHealth(isReconnect: Bool) async {
        do {
            let health = try await client.health()
            lastHealth = health

            guard health.contractVersion == expectedContractVersion else {
                state = .versionIncompatible(
                    runtimeVersion: health.runtimeVersion,
                    contractVersion: health.contractVersion,
                    requiredContract: expectedContractVersion
                )
                lastStatusNote = "Runtime contract \(health.contractVersion) does not match required \(expectedContractVersion)."
                return
            }

            reconnectAttempts = 0
            if client is CompanionRuntimeClient {
                let hostLabel = preferencesStore.load().configuredHostLabel
                state = .ready(.remoteConnected(hostLabel: hostLabel, runtimeVersion: health.runtimeVersion))
                lastStatusNote = health.isSimulated
                    ? "Connected to Mac (\(hostLabel.isEmpty ? "Private Wi-Fi" : hostLabel)) · Simulated provider."
                    : "Connected to Mac (\(hostLabel.isEmpty ? "Private Wi-Fi" : hostLabel)) · Live OpenAI ready."
            } else if health.isSimulated {
                state = .ready(.simulatedDevelopment)
                lastStatusNote = isReconnect
                    ? "Reconnected to deterministic simulated development runtime."
                    : "Connected to deterministic simulated development runtime (zero live inference)."
            } else {
                let hostLabel = preferencesStore.load().configuredHostLabel
                state = .ready(.remoteConnected(hostLabel: hostLabel, runtimeVersion: health.runtimeVersion))
                lastStatusNote = "Connected to remote runtime \(health.runtimeVersion)."
            }
        } catch let err as RuntimeClientError {
            mapClientError(err)
        } catch {
            state = .disconnected(reason: IOSRedactor.redact(error.localizedDescription), hadActiveExecution: false)
            lastStatusNote = "Unable to reach runtime."
        }
    }

    private func mapClientError(_ error: RuntimeClientError) {
        switch error {
        case .unauthorized:
            state = .unauthorized(reason: "Device credentials are missing, expired, or rejected by the runtime.")
            lastStatusNote = "Authorization required before accessing runtime state."
        case .forbidden(let message) where message.localizedCaseInsensitiveContains("revoked"):
            state = .revoked(reason: IOSRedactor.redact(message))
            lastStatusNote = "This device's access has been revoked on the host runtime."
        case .forbidden(let message):
            state = .unauthorized(reason: IOSRedactor.redact(message))
            lastStatusNote = "Access denied by runtime policy."
        case .transport(let message):
            state = .disconnected(reason: IOSRedactor.redact(message), hadActiveExecution: false)
            lastStatusNote = "Runtime unavailable."
        default:
            state = .disconnected(reason: IOSRedactor.redact(String(describing: error)), hadActiveExecution: false)
            lastStatusNote = "Runtime check failed."
        }
    }
}
