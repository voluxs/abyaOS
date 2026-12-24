import HarnessContracts
import HarnessIOSCore
import SwiftUI

struct ApprovalsInboxView: View {
    @Bindable var viewModel: IOSCompanionViewModel

    var body: some View {
        List {
            if let error = viewModel.systemErrorMessage { Text(error) }
            Section("Pending Actionable") {
                if viewModel.pendingActionableApprovals.isEmpty {
                    Text("No actionable approval requests pending.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.pendingActionableApprovals) { approval in
                        approvalCard(approval, actionable: true)
                    }
                }
            }

            Section("Expired & Resolved (Non-Actionable)") {
                if viewModel.nonActionableApprovals.isEmpty {
                    Text("No historical or expired approvals.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.nonActionableApprovals) { approval in
                        approvalCard(approval, actionable: false)
                    }
                }
            }
        }
        .navigationTitle("Approval Inbox")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await viewModel.refreshAll()
        }
    }

    private func approvalCard(_ approval: ApprovalRequest, actionable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(approval.operation)
                    .font(.headline)
                Spacer()
                Text(actionable ? "Pending" : nonActionableLabel(approval))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(actionable ? .orange : .secondary)
            }

            Text("Agent: \(viewModel.agentName(for: approval.agentId)) (rev \(approval.agentRevision))")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("Scope: \(approval.scope)")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(approval.reason)
                .font(.subheadline)

            if approval.expiresAtMs > 0 {
                let expiryDate = Date(timeIntervalSince1970: TimeInterval(approval.expiresAtMs) / 1000)
                Text(actionable ? "Expires \(expiryDate, style: .relative)" : "Expired \(expiryDate, style: .date)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if actionable {
                HStack(spacing: 12) {
                    Button {
                        Task { await viewModel.decideApproval(approval, approve: true) }
                    } label: {
                        Text("Approve Once")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)

                    Button(role: .destructive) {
                        Task { await viewModel.decideApproval(approval, approve: false) }
                    } label: {
                        Text("Deny")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 4)
            }
        }
        .padding(.vertical, 4)
    }

    private func nonActionableLabel(_ approval: ApprovalRequest) -> String {
        if approval.status == .pending {
            let now = UInt64(Date().timeIntervalSince1970 * 1000)
            return approval.expiresAtMs > 0 && now >= approval.expiresAtMs ? "Expired" : "Unavailable"
        }
        return approval.status.rawValue.capitalized
    }
}
