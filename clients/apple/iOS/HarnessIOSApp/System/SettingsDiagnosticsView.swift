import HarnessIOSCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct SettingsDiagnosticsView: View {
    @Bindable var viewModel: IOSCompanionViewModel
    @State private var feedbackNote: String = ""
    @State private var copiedFeedback: Bool = false

    var body: some View {
        Form {
            Section("Application Info") {
                LabeledContent("Product", value: viewModel.appInfo.displayName)
                LabeledContent("Version", value: "\(viewModel.appInfo.marketingVersion) (\(viewModel.appInfo.buildNumber))")
                LabeledContent("Build", value: viewModel.appInfo.buildConfiguration)
                LabeledContent("Bundle ID", value: viewModel.appInfo.bundleIdentifier)
            }

            Section("Personal Device Dogfooding") {
                Text("Free Xcode Personal Team provisioning profiles expire every 7 days. Rebuild from Xcode (Command + R) in place to renew without losing local preferences.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Redacted Diagnostics") {
                Text(viewModel.buildRedactedDiagnostics())
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }

            Section("Report Mobile Usability Issue") {
                TextField("Describe what felt slow, unclear, or broken…", text: $feedbackNote, axis: .vertical)
                    .lineLimit(2...5)

                Button {
                    let report = viewModel.buildUsabilityIssueReport(userNote: feedbackNote)
                    #if canImport(UIKit)
                    UIPasteboard.general.string = report
                    #endif
                    copiedFeedback = true
                } label: {
                    Label(copiedFeedback ? "Copied Redacted Report" : "Copy Redacted Report", systemImage: "doc.on.doc")
                }

                ShareLink(item: viewModel.buildUsabilityIssueReport(userNote: feedbackNote)) {
                    Label("Share Redacted Report", systemImage: "square.and.arrow.up")
                }
            }

            #if DEBUG || ABYA_DEV_BUILD
            Section("Lifecycle State Testing (Development)") {
                Button("Simulate Disconnected Runtime") {
                    Task { await viewModel.simulateFault(.disconnected("Simulated network loss")) }
                }
                Button("Simulate Unauthorized State") {
                    Task { await viewModel.simulateFault(.unauthorized) }
                }
                Button("Simulate Revoked Device") {
                    Task { await viewModel.simulateFault(.revoked) }
                }
                Button("Simulate Incompatible Contract") {
                    Task { await viewModel.simulateFault(.incompatibleContract("agents/v99-incompatible")) }
                }
                Button("Reset First-Time Setup", role: .destructive) {
                    viewModel.resetSetup()
                }
            }
            #endif
        }
        .navigationTitle("Settings & Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }
}
