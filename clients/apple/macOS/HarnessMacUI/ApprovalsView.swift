import HarnessContracts
import SwiftUI

public struct ApprovalsView: View {
    @Bindable var model: HarnessAppModel

    public init(model: HarnessAppModel) {
        self.model = model
    }

    public var body: some View {
        Group {
            if model.approvals.isEmpty {
                ContentUnavailableView(
                    "Approval Inbox Empty",
                    systemImage: "checkmark.shield",
                    description: Text("Sensitive operations requiring owner approval (SE-03) will appear here.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.approvals) { request in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(request.operation)
                                .font(.headline)
                            Spacer()
                            Text(request.status.rawValue)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                        }

                        Text(request.reason)
                            .font(.callout)
                        Text("Agent: \(request.agentId) (rev \(request.agentRevision)) · Scope: \(request.scope) · Execution: \(request.executionId)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !request.operationHash.isEmpty {
                            Text("Binding Hash: \(request.operationHash)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }

                        if request.status == .pending {
                            HStack(spacing: 10) {
                                Button("Approve Once") {
                                    Task {
                                        _ = await model.decideApproval(id: request.id, decision: "approve")
                                    }
                                }
                                .buttonStyle(.borderedProminent)

                                Button("Deny", role: .destructive) {
                                    Task {
                                        _ = await model.decideApproval(id: request.id, decision: "deny")
                                    }
                                }
                                .buttonStyle(.bordered)
                            }
                            .padding(.top, 4)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}
