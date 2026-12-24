import HarnessClient
import HarnessContracts
import SwiftUI

public struct ProviderSelectionView: View {
    @Bindable var coordinator: AppLifecycleCoordinator

    public init(coordinator: AppLifecycleCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Intelligence Provider")
                        .font(.title.weight(.semibold))
                    Text("Choose how this workspace connects to intelligence. Provider availability is reported directly by the local Rust runtime.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                VStack(spacing: 12) {
                    ForEach(coordinator.providers) { provider in
                        providerCard(for: provider)
                    }
                }

                GroupBox {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Local Operation Without an AI Provider")
                                .font(.headline)
                            Text("Organize agents, knowledge, and workspaces locally. Live AI inference remains unavailable until you connect a provider in Settings.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Continue Locally") {
                            coordinator.selectLocalOnlyInProviderSelection()
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 4)
                }

                HStack {
                    Button("Back") {
                        coordinator.goBackToWelcome()
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)

                    Spacer()

                    Button("Refresh Availability") {
                        Task { await coordinator.refreshProviderStatus() }
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(32)
            .frame(maxWidth: 700, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func providerCard(for provider: ProviderDescriptor) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(provider.displayName)
                        .font(.headline)
                    Spacer()
                    Text(categoryLabel(for: provider))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(categoryColor(for: provider))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }

                Text("Auth: \(provider.authState) · Verification: \(provider.verificationState) · Vault: \(provider.vaultBackend)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if let disabledReason = provider.disabledReason, !disabledReason.isEmpty {
                    Text(disabledReason)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if let authError = provider.lastAuthError, !authError.isEmpty {
                    Text(authError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if !provider.limitations.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(provider.limitations, id: \.self) { note in
                            Text("• \(note)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                HStack(spacing: 10) {
                    if provider.isSimulated {
                        Button("Use Development Simulation") {
                            coordinator.selectExplicitSimulationInProviderSelection()
                        }
                        .buttonStyle(.bordered)
                    } else if !provider.enabled {
                        Text("Unavailable / Gated")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if provider.authState == "authorized" && provider.inferenceEligible {
                        Button("Continue with Connected Provider") {
                            coordinator.proceedFromProviderAuthToWorkspace()
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("Continue with ChatGPT") {
                            Task {
                                await coordinator.startProviderSignIn(providerId: provider.id, inOnboarding: true)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.top, 4)
            }
            .padding(.vertical, 4)
        }
    }

    private func categoryLabel(for provider: ProviderDescriptor) -> String {
        switch provider.availabilityCategory {
        case "connected": return "Connected"
        case "available": return "Available"
        case "disconnected": return "Disconnected"
        case "reconnection_required": return "Reconnection Required"
        case "disabled_gated": return "Disabled (Gated)"
        case "development_simulation": return "Development Simulation"
        default: return provider.status
        }
    }

    private func categoryColor(for provider: ProviderDescriptor) -> Color {
        switch provider.availabilityCategory {
        case "connected": return .green
        case "available": return .accentColor
        case "reconnection_required", "disabled_gated": return .orange
        default: return .secondary
        }
    }
}
