import HarnessClient
import SwiftUI

public struct OnboardingCompletionView: View {
    @Bindable var coordinator: AppLifecycleCoordinator

    public init(coordinator: AppLifecycleCoordinator) {
        self.coordinator = coordinator
    }

    private var isLiveConnected: Bool {
        coordinator.openAIProvider?.authState == "authorized"
            && coordinator.openAIProvider?.inferenceEligible == true
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Label("Setup Complete", systemImage: "checkmark.circle.fill")
                    .font(.title.weight(.semibold))
                    .foregroundStyle(.green)

                GroupBox("Configuration Summary") {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("Local Runtime", value: coordinator.isLiveDaemon ? "Connected (127.0.0.1:\(coordinator.daemonPort ?? 0))" : "Offline Development Simulation")
                        LabeledContent("Workspace", value: coordinator.defaultWorkspaceId)
                        LabeledContent("Intelligence Provider", value: providerSummary)
                        LabeledContent("Inference Requests Sent", value: "0")
                    }
                    .padding(.vertical, 4)
                }

                if !isLiveConnected && !coordinator.isUsingExplicitSimulation {
                    GroupBox {
                        Label(
                            "Local functionality (agents, Studio, knowledge, settings, and history) is ready. Live AI inference remains unavailable until you connect an eligible provider in Settings.",
                            systemImage: "info.circle"
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                } else if coordinator.isUsingExplicitSimulation {
                    GroupBox {
                        Label(
                            "Explicit Development Simulation mode is active. Responses are deterministic local fixtures and no external AI provider is called.",
                            systemImage: "wrench.and.screwdriver"
                        )
                        .font(.callout)
                        .foregroundStyle(.orange)
                    }
                }

                HStack {
                    Spacer()
                    Button("Open Workspace") {
                        Task {
                            await coordinator.completeOnboarding()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(36)
            .frame(maxWidth: 620, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var providerSummary: String {
        if isLiveConnected {
            let count = coordinator.openAIProvider?.models.count ?? 0
            return "OpenAI (Sign in with ChatGPT · Verified · \(count) models)"
        }
        if coordinator.isUsingExplicitSimulation {
            return "Explicit Development Simulation (Not Live AI)"
        }
        return "None Connected (Local Operation Only)"
    }
}
