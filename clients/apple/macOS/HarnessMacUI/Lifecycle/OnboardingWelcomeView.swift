import HarnessClient
import SwiftUI

public struct OnboardingWelcomeView: View {
    @Bindable var coordinator: AppLifecycleCoordinator

    public init(coordinator: AppLifecycleCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Personal Agent Harness")
                        .font(.largeTitle.weight(.semibold))

                    Text("A local-first native macOS workspace for persistent agents, scoped knowledge, and governed intelligence backed by an independent Rust runtime.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                GroupBox("What This Setup Configures") {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Connect an optional intelligence provider (such as OpenAI via Sign in with ChatGPT).", systemImage: "person.badge.key")
                        Label("Configure or adopt your local workspace independently of any external provider.", systemImage: "folder")
                        Label("Zero AI inference requests are sent during setup.", systemImage: "checkmark.shield")
                    }
                    .font(.callout)
                    .padding(.vertical, 4)
                }

                HStack(spacing: 12) {
                    Button("Set Up Application") {
                        coordinator.beginOnboardingSetup()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)

                    Button("Continue Locally Without AI Provider") {
                        coordinator.chooseLocalOnlyFromWelcome()
                    }
                    .buttonStyle(.bordered)
                }
                .accessibilityElement(children: .contain)
            }
            .padding(36)
            .frame(maxWidth: 620, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
