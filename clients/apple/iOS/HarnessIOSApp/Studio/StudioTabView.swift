import HarnessContracts
import HarnessIOSCore
import SwiftUI

struct StudioTabView: View {
    @Bindable var viewModel: IOSCompanionViewModel

    private var groupedWorkspaces: [String] {
        Array(Set(viewModel.agents.map(\.workspaceId))).sorted()
    }

    private var currentMode: IOSRuntimeMode? {
        if case .ready(let mode) = viewModel.lifecycle.state { return mode }
        return nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SimulationModeBanner(mode: currentMode, isEmergencyStopped: viewModel.isEmergencyStopped)

                List {
                    ForEach(groupedWorkspaces, id: \.self) { workspaceId in
                        Section("Workspace · \(workspaceId)") {
                            ForEach(viewModel.agents.filter { $0.workspaceId == workspaceId }, id: \.id) { agent in
                                NavigationLink {
                                    AgentDetailView(viewModel: viewModel, agentId: agent.id)
                                } label: {
                                    HStack(spacing: 12) {
                                        Circle()
                                            .fill(agent.availability == .active ? Color.green : Color.secondary)
                                            .frame(width: 10, height: 10)
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Text(agent.name)
                                                    .font(.headline)
                                                if agent.isOrchestrator {
                                                    Text("Administrator")
                                                        .font(.caption2)
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(.secondary.opacity(0.15))
                                                        .clipShape(Capsule())
                                                }
                                            }
                                            Text(agent.role)
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                            Text("\(agent.availability.rawValue.capitalized) · \(agent.modelPolicy)")
                                                .font(.caption)
                                                .foregroundStyle(.tertiary)
                                        }
                                        Spacer()
                                        let activeCount = viewModel.activeExecutionCount(for: agent.id)
                                        if activeCount > 0 {
                                            Text("\(activeCount) active")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.orange)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }

                    Section {
                        Text("Full organization graph editing and advanced workspace management remain desktop-first on macOS.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .refreshable {
                    await viewModel.refreshAll()
                }
            }
            .navigationTitle("Agents")
        }
    }
}
