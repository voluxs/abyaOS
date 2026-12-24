import HarnessClient
import SwiftUI

public struct RuntimeRecoveryView: View {
    @Bindable var coordinator: AppLifecycleCoordinator
    let context: RuntimeFailureContext

    public init(coordinator: AppLifecycleCoordinator, context: RuntimeFailureContext) {
        self.coordinator = coordinator
        self.context = context
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Label(context.title, systemImage: "bolt.horizontal.circle.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.red)

                Text(context.message)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

                GroupBox("Recovery Options") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("The application will not silently fall back to simulated inference when the local Rust runtime is unavailable.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        if context.binaryMissing {
                            Text("To run with the live local daemon, launch the bundled AgentHarness .app or set HARNESS_RUNTIME_BIN.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                HStack(spacing: 12) {
                    Button("Retry Connection") {
                        Task { await coordinator.retryInitialization() }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)

                    Spacer()

                    Button("Open Offline Development Simulation") {
                        Task {
                            await coordinator.enterExplicitDevelopmentSimulation(
                                mockClient: HarnessAppModel.makeDefaultSeedClient()
                            )
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(36)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
