import HarnessClient
import HarnessContracts
import SwiftUI

/// Top-level native macOS router driven exclusively by `AppLifecycleCoordinator.state`.
/// Provisional views are modular and decoupled from lifecycle logic so future Figma designs
/// can replace individual screens without rewriting state management or runtime communication.
public struct AppLifecycleRootView: View {
    @Bindable var coordinator: AppLifecycleCoordinator
    @Bindable var appModel: HarnessAppModel

    public init(coordinator: AppLifecycleCoordinator, appModel: HarnessAppModel) {
        self.coordinator = coordinator
        self.appModel = appModel
    }

    public var body: some View {
        Group {
            switch coordinator.state {
            case .initializing:
                LaunchInitializationView(
                    title: "Initializing Personal Agent Harness",
                    subtitle: "Preparing application state…"
                )
            case .connectingRuntime:
                LaunchInitializationView(
                    title: "Connecting to Local Runtime",
                    subtitle: "Discovering or starting the independent Rust background service…"
                )
            case .onboardingWelcome:
                OnboardingWelcomeView(coordinator: coordinator)
            case .onboardingProviderSelection:
                ProviderSelectionView(coordinator: coordinator)
            case .onboardingProviderAuthInProgress(let providerId),
                 .onboardingProviderVerification(let providerId):
                ProviderAuthProgressView(
                    coordinator: coordinator,
                    providerId: providerId,
                    inOnboarding: true
                )
            case .onboardingWorkspaceSetup:
                WorkspaceConfigurationView(coordinator: coordinator)
            case .onboardingCompletion:
                OnboardingCompletionView(coordinator: coordinator)
            case .providerReconnectionRequired(let context):
                ProviderReconnectionView(coordinator: coordinator, context: context)
            case .runtimeUnavailable(let context),
                 .recoverableInitFailure(let context):
                RuntimeRecoveryView(coordinator: coordinator, context: context)
            case .ready, .localOnlyNoProvider:
                RootSplitView(model: appModel, coordinator: coordinator)
            }
        }
        .frame(minWidth: 640, minHeight: 480)
        .task {
            coordinator.onClientReady = { client, isLive, port in
                await appModel.attachClient(client, isLiveDaemon: isLive, daemonPort: port)
            }
            coordinator.onCreateOptionalStarterAgents = { workspaceId, providerId in
                await appModel.createOptionalStarterAgents(workspaceId: workspaceId, providerId: providerId)
            }
            if coordinator.state == .initializing {
                await coordinator.start()
            }
        }
    }
}
