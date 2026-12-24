import HarnessClient
import SwiftUI

public struct ProviderReconnectionView: View {
    @Bindable var coordinator: AppLifecycleCoordinator
    let context: ProviderReconnectionContext

    public init(coordinator: AppLifecycleCoordinator, context: ProviderReconnectionContext) {
        self.coordinator = coordinator
        self.context = context
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Label("Provider Reconnection Required", systemImage: "exclamationmark.triangle.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.orange)

                Text(context.reason)
                    .font(.body)
                    .foregroundStyle(.secondary)

                GroupBox("Your Local Workspace Is Safe") {
                    Text("Your agents, conversations, Studio graph, knowledge documents, and historical usage remain intact in the local Rust runtime. You can reconnect now or continue in local mode.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                }

                if coordinator.authFlowState != .idle {
                    ProviderAuthProgressView(
                        coordinator: coordinator,
                        providerId: context.providerId,
                        inOnboarding: false
                    )
                } else {
                    HStack(spacing: 12) {
                        Button("Reconnect with ChatGPT") {
                            Task {
                                await coordinator.startProviderSignIn(providerId: context.providerId, inOnboarding: false)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)

                        if context.authState == "authorized" {
                            Button("Retry Verification") {
                                Task {
                                    await coordinator.verifyProviderEligibility(providerId: context.providerId, inOnboarding: false)
                                }
                            }
                            .buttonStyle(.bordered)
                        }

                        Button("Refresh Status") {
                            Task { await coordinator.refreshProviderStatus() }
                        }
                        .buttonStyle(.bordered)

                        Spacer()

                        Button("Continue in Local Mode") {
                            coordinator.continueLocallyDespiteReconnection()
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            .padding(36)
            .frame(maxWidth: 660, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
