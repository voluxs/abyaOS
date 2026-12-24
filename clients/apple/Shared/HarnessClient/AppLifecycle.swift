import Foundation
import HarnessContracts
import Observation

/// Non-sensitive onboarding step marker persisted so interrupted setup can resume safely.
public enum OnboardingStep: String, Codable, Equatable, Sendable {
    case welcome
    case providerSelection
    case workspaceConfiguration
}

/// Non-sensitive presentation and setup preferences persisted locally.
/// Invariant: NEVER stores OAuth tokens, API keys, passwords, or provider secrets.
public struct LifecyclePreferences: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var onboardingCompleted: Bool
    public var lastCompletedStep: OnboardingStep?
    public var selectedProviderPreference: String?
    public var preferredWorkspaceId: String?
    public var explicitSimulationModeEnabled: Bool

    public init(
        schemaVersion: Int = 1,
        onboardingCompleted: Bool = false,
        lastCompletedStep: OnboardingStep? = nil,
        selectedProviderPreference: String? = nil,
        preferredWorkspaceId: String? = nil,
        explicitSimulationModeEnabled: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.onboardingCompleted = onboardingCompleted
        self.lastCompletedStep = lastCompletedStep
        self.selectedProviderPreference = selectedProviderPreference
        self.preferredWorkspaceId = preferredWorkspaceId
        self.explicitSimulationModeEnabled = explicitSimulationModeEnabled
    }
}

public protocol LifecyclePreferencesStoring: Sendable {
    func load() -> LifecyclePreferences
    func save(_ preferences: LifecyclePreferences)
    func reset()
}

public final class UserDefaultsLifecyclePreferencesStore: LifecyclePreferencesStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(
        suiteName: String? = nil,
        key: String = "local.abya.agent-harness.lifecycle-preferences.v1"
    ) {
        self.defaults = suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        self.key = key
    }

    public func load() -> LifecyclePreferences {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(LifecyclePreferences.self, from: data)
        else {
            return LifecyclePreferences()
        }
        return decoded
    }

    public func save(_ preferences: LifecyclePreferences) {
        if let data = try? JSONEncoder().encode(preferences) {
            defaults.set(data, forKey: key)
        }
    }

    public func reset() {
        defaults.removeObject(forKey: key)
    }
}

public final class InMemoryLifecyclePreferencesStore: LifecyclePreferencesStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: LifecyclePreferences

    public init(initial: LifecyclePreferences = LifecyclePreferences()) {
        self.stored = initial
    }

    public func load() -> LifecyclePreferences {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    public func save(_ preferences: LifecyclePreferences) {
        lock.lock()
        defer { lock.unlock() }
        stored = preferences
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        stored = LifecyclePreferences()
    }
}

public enum OperationalReadiness: Equatable, Sendable {
    case liveProviderConnected(providerId: String)
    case explicitDevelopmentSimulation
    case localOnlyNoProvider
    case providerReconnectionRequired(ProviderReconnectionContext)
}

public struct ProviderReconnectionContext: Equatable, Sendable {
    public let providerId: String
    public let authState: String
    public let verificationState: String
    public let reason: String

    public init(
        providerId: String,
        authState: String,
        verificationState: String,
        reason: String
    ) {
        self.providerId = providerId
        self.authState = authState
        self.verificationState = verificationState
        self.reason = reason
    }
}

public struct RuntimeFailureContext: Equatable, Sendable {
    public let title: String
    public let message: String
    public let isRecoverable: Bool
    public let binaryMissing: Bool

    public init(
        title: String,
        message: String,
        isRecoverable: Bool,
        binaryMissing: Bool = false
    ) {
        self.title = title
        self.message = message
        self.isRecoverable = isRecoverable
        self.binaryMissing = binaryMissing
    }
}

public enum AppLifecycleState: Equatable, Sendable {
    case initializing
    case connectingRuntime
    case onboardingWelcome
    case onboardingProviderSelection
    case onboardingProviderAuthInProgress(providerId: String)
    case onboardingProviderVerification(providerId: String)
    case onboardingWorkspaceSetup
    case onboardingCompletion
    case ready(OperationalReadiness)
    case localOnlyNoProvider
    case providerReconnectionRequired(ProviderReconnectionContext)
    case runtimeUnavailable(RuntimeFailureContext)
    case recoverableInitFailure(RuntimeFailureContext)
}

public enum ProviderAuthFlowState: Equatable, Sendable {
    case idle
    case starting
    case waitingForBrowser(authorizeURL: URL, expiresInSecs: UInt64)
    case verifyingEligibility
    case connectedVerified(modelCount: Int)
    case authenticatedUnverified(reason: String)
    case cancelled
    case failed(reason: String, isVaultError: Bool)
}

/// Platform-agnostic application lifecycle coordinator shared across macOS and future iOS clients.
///
/// The Rust runtime remains the sole operational authority for health, credentials, provider
/// eligibility, and workspace data. This coordinator derives presentation states and manages
/// non-sensitive onboarding progress without storing any credentials.
@MainActor
@Observable
public final class AppLifecycleCoordinator {
    public private(set) var state: AppLifecycleState = .initializing
    public private(set) var authFlowState: ProviderAuthFlowState = .idle
    public private(set) var preferences: LifecyclePreferences
    public private(set) var providers: [ProviderDescriptor] = []
    public private(set) var workspaces: [WorkspaceSummary] = []
    public private(set) var defaultWorkspaceId: String = "ws-default"
    public private(set) var hasExistingWorkspaceData: Bool = false
    public private(set) var isUsingExplicitSimulation: Bool = false
    public private(set) var isLiveDaemon: Bool = false
    public private(set) var daemonPort: UInt16? = nil
    public private(set) var activeClient: (any RuntimeClientProtocol)? = nil
    public private(set) var lastNotice: String? = nil

    public var onClientReady: (@MainActor (any RuntimeClientProtocol, Bool, UInt16?) async -> Void)?
    public var onCreateOptionalStarterAgents: (@MainActor (String, String) async -> Void)?

    private let launcher: any DaemonConnecting
    private let preferencesStore: any LifecyclePreferencesStoring
    private let browserOpener: @MainActor @Sendable (URL) -> Bool
    private let pollIntervalNs: UInt64
    private let maxPollDurationSecs: UInt64?
    private var authPollingTask: Task<Void, Never>?

    #if os(macOS)
    public init(
        launcher: any DaemonConnecting = LocalDaemonLauncher(),
        preferencesStore: any LifecyclePreferencesStoring = UserDefaultsLifecyclePreferencesStore(),
        browserOpener: @escaping @MainActor @Sendable (URL) -> Bool = { _ in false },
        pollIntervalNs: UInt64 = 1_000_000_000,
        maxPollDurationSecs: UInt64? = nil
    ) {
        self.launcher = launcher
        self.preferencesStore = preferencesStore
        self.preferences = preferencesStore.load()
        self.browserOpener = browserOpener
        self.pollIntervalNs = pollIntervalNs
        self.maxPollDurationSecs = maxPollDurationSecs
    }
    #else
    public init(
        launcher: any DaemonConnecting,
        preferencesStore: any LifecyclePreferencesStoring = UserDefaultsLifecyclePreferencesStore(),
        browserOpener: @escaping @MainActor @Sendable (URL) -> Bool = { _ in false },
        pollIntervalNs: UInt64 = 1_000_000_000,
        maxPollDurationSecs: UInt64? = nil
    ) {
        self.launcher = launcher
        self.preferencesStore = preferencesStore
        self.preferences = preferencesStore.load()
        self.browserOpener = browserOpener
        self.pollIntervalNs = pollIntervalNs
        self.maxPollDurationSecs = maxPollDurationSecs
    }
    #endif

    public var openAIProvider: ProviderDescriptor? {
        providers.first(where: { $0.id == "openai_siwc" })
    }

    public var isWorkspaceActive: Bool {
        switch state {
        case .ready, .localOnlyNoProvider:
            return true
        default:
            return false
        }
    }

    // MARK: - Startup & Initialization

    public func start() async {
        authPollingTask?.cancel()
        authPollingTask = nil
        authFlowState = .idle
        lastNotice = nil
        state = .initializing
        preferences = preferencesStore.load()

        state = .connectingRuntime
        do {
            let launched = try await launcher.connectOrLaunchDaemon()
            self.activeClient = launched.client
            self.isLiveDaemon = true
            self.daemonPort = launched.port
            self.isUsingExplicitSimulation = false
            await onClientReady?(launched.client, true, launched.port)
            await evaluateAuthoritativeStartupState(client: launched.client)
        } catch let launchError as RuntimeLaunchError {
            switch launchError {
            case .binaryNotFound:
                state = .runtimeUnavailable(
                    RuntimeFailureContext(
                        title: "Local Runtime Not Found",
                        message: "The embedded Rust runtime binary (harness-runtime) could not be located. Reinstall or build the app bundle, or explicitly open Development Simulation mode.",
                        isRecoverable: true,
                        binaryMissing: true
                    )
                )
            case .startupTimedOut:
                state = .recoverableInitFailure(
                    RuntimeFailureContext(
                        title: "Runtime Startup Timed Out",
                        message: "The local Rust runtime did not become ready within the startup window. Retry connecting or restart the runtime.",
                        isRecoverable: true
                    )
                )
            case .healthCheckFailed(let detail), .launchFailed(let detail):
                state = .runtimeUnavailable(
                    RuntimeFailureContext(
                        title: "Local Runtime Unavailable",
                        message: detail,
                        isRecoverable: true
                    )
                )
            }
        } catch {
            state = .recoverableInitFailure(
                RuntimeFailureContext(
                    title: "Initialization Failed",
                    message: error.localizedDescription,
                    isRecoverable: true
                )
            )
        }
    }

    public func retryInitialization() async {
        await start()
    }

    /// Explicitly opt into offline development simulation. Never invoked silently.
    public func enterExplicitDevelopmentSimulation(
        mockClient: any RuntimeClientProtocol = MockRuntimeClient()
    ) async {
        authPollingTask?.cancel()
        authPollingTask = nil
        self.activeClient = mockClient
        self.isLiveDaemon = false
        self.daemonPort = nil
        self.isUsingExplicitSimulation = true
        preferences.explicitSimulationModeEnabled = true
        preferences.selectedProviderPreference = "simulated"
        preferences.onboardingCompleted = true
        preferences.lastCompletedStep = nil
        preferencesStore.save(preferences)

        await onClientReady?(mockClient, false, nil)
        if let fetchedProviders = try? await mockClient.listProviders() {
            self.providers = fetchedProviders
        }
        if let wsResp = try? await mockClient.listWorkspaces() {
            self.workspaces = wsResp.workspaces
            self.defaultWorkspaceId = wsResp.defaultWorkspaceId
            self.hasExistingWorkspaceData = wsResp.hasExistingData
        }
        state = .ready(.explicitDevelopmentSimulation)
    }

    private func evaluateAuthoritativeStartupState(client: any RuntimeClientProtocol) async {
        do {
            _ = try await client.health()
            let fetchedProviders = try await client.listProviders()
            let wsResp = try await client.listWorkspaces()
            let fetchedAgents = (try? await client.listAgents()) ?? []

            self.providers = fetchedProviders
            self.workspaces = wsResp.workspaces
            self.defaultWorkspaceId = wsResp.defaultWorkspaceId
            self.hasExistingWorkspaceData = wsResp.hasExistingData || !fetchedAgents.isEmpty

            // Pre-SLICE-05 migration: existing workspace data with no prior onboarding record
            // must be preserved and must NOT be mistaken for a new empty installation.
            if !preferences.onboardingCompleted && hasExistingWorkspaceData && preferences.lastCompletedStep == nil {
                preferences.onboardingCompleted = true
                preferences.preferredWorkspaceId = wsResp.defaultWorkspaceId
                if let openAI = fetchedProviders.first(where: { $0.id == "openai_siwc" }),
                   openAI.authState == "authorized" && openAI.inferenceEligible {
                    preferences.selectedProviderPreference = "openai_siwc"
                } else if fetchedAgents.contains(where: { $0.inferencePolicy.providerId == "openai_siwc" }) {
                    preferences.selectedProviderPreference = "openai_siwc"
                }
                preferencesStore.save(preferences)
            }

            if !preferences.onboardingCompleted {
                resumeOrBeginOnboarding()
                return
            }

            state = resolveReturningUserState(providers: fetchedProviders, agents: fetchedAgents)
        } catch {
            state = .recoverableInitFailure(
                RuntimeFailureContext(
                    title: "Could Not Read Runtime State",
                    message: "Connected to the local runtime, but reading initial status failed: \(error.localizedDescription)",
                    isRecoverable: true
                )
            )
        }
    }

    private func resumeOrBeginOnboarding() {
        switch preferences.lastCompletedStep {
        case nil:
            state = .onboardingWelcome
        case .welcome:
            state = .onboardingProviderSelection
        case .providerSelection:
            state = .onboardingWorkspaceSetup
        case .workspaceConfiguration:
            state = .onboardingCompletion
        }
    }

    private func resolveReturningUserState(
        providers: [ProviderDescriptor],
        agents: [AgentSummary]
    ) -> AppLifecycleState {
        let openAI = providers.first(where: { $0.id == "openai_siwc" })
        let wantsOpenAI = preferences.selectedProviderPreference == "openai_siwc"
            || agents.contains(where: { $0.inferencePolicy.providerId == "openai_siwc" })

        if let openAI, openAI.authState == "authorized", openAI.inferenceEligible {
            return .ready(.liveProviderConnected(providerId: openAI.id))
        }

        if let openAI, wantsOpenAI {
            let needsReconnectStates: Set<String> = [
                "revoked", "expired", "auth_failed", "vault_unavailable", "authorized"
            ]
            if needsReconnectStates.contains(openAI.authState) {
                let reason = openAI.lastAuthError
                    ?? defaultReconnectionReason(authState: openAI.authState, verificationState: openAI.verificationState)
                return .providerReconnectionRequired(
                    ProviderReconnectionContext(
                        providerId: openAI.id,
                        authState: openAI.authState,
                        verificationState: openAI.verificationState,
                        reason: reason
                    )
                )
            }
        }

        if preferences.explicitSimulationModeEnabled {
            isUsingExplicitSimulation = true
            return .ready(.explicitDevelopmentSimulation)
        }

        return .localOnlyNoProvider
    }

    private func defaultReconnectionReason(authState: String, verificationState: String) -> String {
        switch authState {
        case "revoked":
            return "OpenAI authorization was revoked. Reconnect with ChatGPT to restore live inference, or continue using your local workspace."
        case "expired":
            return "Your OpenAI session expired. Reconnect with ChatGPT to restore live inference."
        case "vault_unavailable":
            return "macOS Keychain credential vault is currently unavailable. Unlock Keychain and retry, or continue in local mode."
        case "auth_failed":
            return "The previous OpenAI authorization attempt did not complete. Retry signing in or continue locally."
        case "authorized":
            if verificationState == "verification_failed" || verificationState == "unverified" {
                return "OpenAI sign-in exists, but inference eligibility has not been verified yet. Verify models or reconnect."
            }
            return "OpenAI provider is currently unavailable."
        default:
            return "OpenAI provider requires reconnection before live inference can run."
        }
    }

    // MARK: - Onboarding Navigation

    public func beginOnboardingSetup() {
        preferences.lastCompletedStep = .welcome
        preferencesStore.save(preferences)
        state = .onboardingProviderSelection
    }

    public func chooseLocalOnlyFromWelcome() {
        preferences.selectedProviderPreference = "local_only"
        preferences.explicitSimulationModeEnabled = false
        preferences.lastCompletedStep = .providerSelection
        preferencesStore.save(preferences)
        state = .onboardingWorkspaceSetup
    }

    public func goBackToWelcome() {
        state = .onboardingWelcome
    }

    public func goBackToProviderSelection() {
        authFlowState = .idle
        state = .onboardingProviderSelection
    }

    public func selectLocalOnlyInProviderSelection() {
        preferences.selectedProviderPreference = "local_only"
        preferences.explicitSimulationModeEnabled = false
        preferences.lastCompletedStep = .providerSelection
        preferencesStore.save(preferences)
        state = .onboardingWorkspaceSetup
    }

    public func selectExplicitSimulationInProviderSelection() {
        preferences.selectedProviderPreference = "simulated"
        preferences.explicitSimulationModeEnabled = true
        preferences.lastCompletedStep = .providerSelection
        preferencesStore.save(preferences)
        isUsingExplicitSimulation = true
        state = .onboardingWorkspaceSetup
    }

    public func proceedFromProviderAuthToWorkspace() {
        preferences.lastCompletedStep = .providerSelection
        preferencesStore.save(preferences)
        state = .onboardingWorkspaceSetup
    }

    public func configureInitialWorkspace(
        id: String,
        name: String,
        description: String = "",
        createStarterSamples: Bool = false
    ) async -> Bool {
        guard let client = activeClient else { return false }
        do {
            let configured = try await client.configureWorkspace(
                id: id,
                name: name,
                description: description,
                setAsDefault: true
            )
            let wsResp = try await client.listWorkspaces()
            self.workspaces = wsResp.workspaces
            self.defaultWorkspaceId = configured.id
            preferences.preferredWorkspaceId = configured.id

            // Only create optional development starter agents if explicitly opted in AND workspace is empty.
            if createStarterSamples && !hasExistingWorkspaceData {
                let targetProvider = (openAIProvider?.inferenceEligible == true) ? "openai_siwc" : "simulated"
                await onCreateOptionalStarterAgents?(configured.id, targetProvider)
            }

            preferences.lastCompletedStep = .workspaceConfiguration
            preferencesStore.save(preferences)
            state = .onboardingCompletion
            return true
        } catch {
            lastNotice = "Could not configure workspace: \(error.localizedDescription)"
            return false
        }
    }

    public func completeOnboarding() async {
        preferences.onboardingCompleted = true
        preferences.lastCompletedStep = nil
        preferencesStore.save(preferences)

        if let client = activeClient {
            if let latestProviders = try? await client.listProviders() {
                self.providers = latestProviders
            }
            let agents = (try? await client.listAgents()) ?? []
            state = resolveReturningUserState(providers: providers, agents: agents)
        } else {
            state = .localOnlyNoProvider
        }
    }

    public func reopenOnboardingNonDestructively() {
        authFlowState = .idle
        state = .onboardingProviderSelection
    }

    // MARK: - Shared Provider Authentication & Management (Onboarding + Reconnection + Settings)

    public func startProviderSignIn(providerId: String = "openai_siwc", inOnboarding: Bool) async {
        guard let client = activeClient else {
            authFlowState = .failed(reason: "Local runtime is not connected.", isVaultError: false)
            return
        }
        authPollingTask?.cancel()
        authFlowState = .starting
        if inOnboarding {
            state = .onboardingProviderAuthInProgress(providerId: providerId)
        }

        do {
            let start = try await client.startProviderOAuth(providerId: providerId)
            guard let url = URL(string: start.authorizeURL) else {
                authFlowState = .failed(reason: "Runtime returned an invalid authorization URL.", isVaultError: false)
                return
            }

            let opened = browserOpener(url)
            if !opened {
                authFlowState = .failed(
                    reason: "Could not open the system browser for Sign in with ChatGPT. Retry or check default browser settings.",
                    isVaultError: false
                )
                return
            }

            authFlowState = .waitingForBrowser(authorizeURL: url, expiresInSecs: start.expiresInSecs)
            let timeoutSecs = maxPollDurationSecs ?? start.expiresInSecs
            let pollInterval = max(10_000_000, pollIntervalNs)
            let maxAttempts = max(1, Int((timeoutSecs * 1_000_000_000) / pollInterval))

            authPollingTask = Task { @MainActor [weak self] in
                guard let self else { return }
                for _ in 0..<maxAttempts {
                    if Task.isCancelled { return }
                    try? await Task.sleep(nanoseconds: pollInterval)
                    if Task.isCancelled { return }
                    guard let currentClient = self.activeClient else { return }
                    guard let latest = try? await currentClient.listProviders() else { continue }
                    self.providers = latest
                    guard let provider = latest.first(where: { $0.id == providerId }) else { continue }

                    if provider.authState == "vault_unavailable" {
                        self.authFlowState = .failed(
                            reason: provider.lastAuthError ?? "macOS Keychain vault is unavailable.",
                            isVaultError: true
                        )
                        return
                    }
                    if provider.authState == "auth_failed" || provider.authState == "revoked" {
                        self.authFlowState = .failed(
                            reason: provider.lastAuthError ?? "Authorization did not complete.",
                            isVaultError: false
                        )
                        return
                    }
                    if provider.authState == "authorized" {
                        if provider.verificationState == "verifying" {
                            self.authFlowState = .verifyingEligibility
                            if inOnboarding {
                                self.state = .onboardingProviderVerification(providerId: providerId)
                            }
                            continue
                        }
                        if provider.inferenceEligible && provider.verificationState == "verified" {
                            self.preferences.selectedProviderPreference = providerId
                            self.preferences.explicitSimulationModeEnabled = false
                            self.preferencesStore.save(self.preferences)
                            self.authFlowState = .connectedVerified(modelCount: provider.models.count)
                            if !inOnboarding && self.preferences.onboardingCompleted {
                                self.state = .ready(.liveProviderConnected(providerId: providerId))
                            }
                            return
                        }
                        if provider.verificationState == "verification_failed" {
                            self.authFlowState = .authenticatedUnverified(
                                reason: provider.lastAuthError ?? "Signed in, but inference eligibility could not be verified."
                            )
                            if inOnboarding {
                                self.state = .onboardingProviderVerification(providerId: providerId)
                            }
                            return
                        }
                        // Authenticated but still unverified: explicitly run GET /v1/models verification (zero inference).
                        await self.verifyProviderEligibility(providerId: providerId, inOnboarding: inOnboarding)
                        return
                    }
                }
                if !Task.isCancelled {
                    self.authFlowState = .failed(
                        reason: "Authorization timed out waiting for browser callback. You can retry signing in.",
                        isVaultError: false
                    )
                }
            }
            await authPollingTask?.value
        } catch {
            authFlowState = .failed(reason: error.localizedDescription, isVaultError: false)
        }
    }

    public func cancelProviderSignIn(providerId: String = "openai_siwc", inOnboarding: Bool) async {
        authPollingTask?.cancel()
        authPollingTask = nil
        if let client = activeClient {
            _ = try? await client.cancelProviderOAuth(providerId: providerId)
            if let latest = try? await client.listProviders() {
                self.providers = latest
            }
        }
        authFlowState = .cancelled
        if inOnboarding {
            state = .onboardingProviderSelection
        }
    }

    public func verifyProviderEligibility(providerId: String = "openai_siwc", inOnboarding: Bool) async {
        guard let client = activeClient else { return }
        authFlowState = .verifyingEligibility
        if inOnboarding {
            state = .onboardingProviderVerification(providerId: providerId)
        }
        do {
            let models = try await client.refreshProviderModels(providerId: providerId)
            let latest = try await client.listProviders()
            self.providers = latest
            if let provider = latest.first(where: { $0.id == providerId }),
               provider.authState == "authorized",
               provider.inferenceEligible {
                preferences.selectedProviderPreference = providerId
                preferences.explicitSimulationModeEnabled = false
                preferencesStore.save(preferences)
                authFlowState = .connectedVerified(modelCount: models.count)
                if !inOnboarding && preferences.onboardingCompleted {
                    state = .ready(.liveProviderConnected(providerId: providerId))
                }
            } else {
                let reason = latest.first(where: { $0.id == providerId })?.lastAuthError
                    ?? "Signed in, but inference eligibility could not be verified."
                authFlowState = .authenticatedUnverified(reason: reason)
            }
        } catch {
            if let latest = try? await client.listProviders() {
                self.providers = latest
            }
            authFlowState = .authenticatedUnverified(
                reason: "Signed in, but model verification failed: \(error.localizedDescription)"
            )
        }
    }

    public func refreshProviderStatus() async {
        guard let client = activeClient else { return }
        if let latest = try? await client.listProviders() {
            self.providers = latest
            if preferences.onboardingCompleted {
                let agents = (try? await client.listAgents()) ?? []
                state = resolveReturningUserState(providers: latest, agents: agents)
            }
        }
    }

    public func disconnectProvider(providerId: String = "openai_siwc") async {
        authPollingTask?.cancel()
        authPollingTask = nil
        guard let client = activeClient else { return }
        do {
            try await client.revokeProviderCredentials(providerId: providerId)
            let latest = try await client.listProviders()
            self.providers = latest
            self.authFlowState = .idle
            if preferences.selectedProviderPreference == providerId {
                preferences.selectedProviderPreference = "local_only"
                preferencesStore.save(preferences)
            }
            if preferences.onboardingCompleted {
                state = preferences.explicitSimulationModeEnabled
                    ? .ready(.explicitDevelopmentSimulation)
                    : .localOnlyNoProvider
            }
            lastNotice = "Disconnected \(providerId). Local workspace data, agents, and conversations were preserved."
        } catch {
            lastNotice = "Failed to disconnect provider: \(error.localizedDescription)"
        }
    }

    public func continueLocallyDespiteReconnection() {
        authFlowState = .idle
        state = .localOnlyNoProvider
    }
}
