import HarnessContracts
import HarnessIOSCore
import SwiftUI

struct ExecutionsListView: View {
    @Bindable var viewModel: IOSCompanionViewModel

    @State private var onlyOpen = false

    var body: some View {
        List {
            NavigationLink("Approvals (\(viewModel.pendingActionableApprovals.count))") {
                ApprovalsInboxView(viewModel: viewModel)
            }
            if !viewModel.current || viewModel.interruptionNotice != nil {
                Text("Updates interrupted · Last observed status only")
                Button("Reconnect") { Task { await viewModel.reconnectAndRefresh() } }
            }
            if let error = viewModel.systemErrorMessage { Text(error) }
            ForEach(viewModel.uncertainConversations) { conversation in
                Button("Unknown submission · " + conversation.title + " · Check receipt") {
                    Task { await viewModel.refreshAll() }
                }
            }
            Toggle("Only active, queued or waiting", isOn: $onlyOpen)
            if viewModel.executions.isEmpty {
                ContentUnavailableView(
                    "No Executions Yet",
                    systemImage: "tray",
                    description: Text("Executions submitted from Command appear here.")
                )
            } else {
                ForEach(viewModel.executions.filter { !onlyOpen || [.queued, .running, .waiting].contains($0.status) }) { exec in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(viewModel.agentName(for: exec.agentId))
                                .font(.headline)
                            Spacer()
                            Text(exec.status.rawValue.capitalized)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(statusColor(exec.status))
                        }

                        DisclosureGroup("Details and result") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(exec.id)
                                Text("Workspace " + exec.workspaceId)
                                Text("Root " + exec.rootExecutionId)
                                if let parent = exec.parentExecutionId { Text("Parent " + parent) }
                                ForEach(viewModel.executions.filter { $0.parentExecutionId == exec.id }) { child in
                                    Text("Child " + child.id + " · " + child.status.rawValue)
                                }
                                if let approval = exec.approvalId { Text("Approval " + approval) }
                                Text(exec.prompt)
                                Text(exec.output.isEmpty ? "No result reported" : exec.output)
                                    .textSelection(.enabled)
                            }
                        }
                        Text(exec.prompt)
                            .font(.subheadline)
                            .lineLimit(2)

                        HStack(spacing: 8) {
                            Text(exec.modelId)
                            Text("·")
                            Text("~\(exec.estimatedTokens) tokens")
                            if exec.isSimulated {
                                Text("· Simulated")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        if exec.status == .queued || exec.status == .running || exec.status == .waiting {
                            Button(role: .destructive) {
                                Task { await viewModel.cancelExecution(id: exec.id) }
                            } label: {
                                Label("Cancel Execution", systemImage: "xmark.circle")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .frame(minHeight: 44)
                            .disabled(!viewModel.current)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("Activity")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await viewModel.refreshAll()
        }
    }

    private func statusColor(_ status: ExecutionStatus) -> Color {
        switch status {
        case .completed: return .green
        case .running, .queued: return .blue
        case .waiting: return .orange
        case .failed: return .red
        case .cancelled: return .secondary
        }
    }
}
