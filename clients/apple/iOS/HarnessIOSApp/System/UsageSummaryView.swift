import HarnessContracts
import HarnessIOSCore
import SwiftUI

struct UsageSummaryView: View {
    @Bindable var viewModel: IOSCompanionViewModel

    var body: some View {
        List {
            if let usage = viewModel.usage {
                Section("Summary") {
                    LabeledContent("Mode", value: usage.isSimulated ? "Simulated Only" : "Live")
                    LabeledContent("Total Executions", value: "\(usage.totalExecutions)")
                    LabeledContent("Estimated Tokens", value: "\(usage.estimatedTokens)")
                    LabeledContent("Reported Tokens", value: "\(usage.reportedTokens)")
                    LabeledContent("Reserved Tokens", value: "\(usage.reservedTokens)")
                    LabeledContent("Usage unavailable", value: "\(usage.unavailableCount) executions")
                    LabeledContent("Simulated Tokens", value: "\(usage.simulatedTokens)")
                    LabeledContent("Local Quota Limit", value: "\(usage.quotaLimitTokens)")
                    LabeledContent("Idle Inference Calls", value: "\(usage.idleInferenceCalls)")
                }

                Section("By Agent") {
                    if usage.byAgent.isEmpty {
                        Text("No executions recorded yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(usage.byAgent) { row in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(viewModel.agentName(for: row.agentId))
                                        .font(.headline)
                                    Text("\(row.executions) execution(s)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(row.estimatedTokens) tokens")
                                    .font(.subheadline)
                            }
                        }
                    }
                }

                Section {
                    Text("The local quota is set by abya. Your remaining ChatGPT plan allowance is unavailable here.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                ContentUnavailableView("Usage Unavailable", systemImage: "chart.bar.xaxis")
            }
        }
        .navigationTitle("Usage & Quotas")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await viewModel.refreshAll()
        }
    }
}
