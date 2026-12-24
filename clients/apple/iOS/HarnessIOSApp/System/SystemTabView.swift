import HarnessClient
import VisionKit
import AVFoundation
import HarnessContracts
import HarnessIOSCore
import SwiftUI

struct SystemTabView: View {
    @Bindable var viewModel: IOSCompanionViewModel

    var body: some View {
        NavigationStack {
            List {
                Section("Account") {
                    NavigationLink {
                        MacReaderView(viewModel: viewModel)
                    } label: {
                        HStack {
                            Label("Pair with your Mac", systemImage: "qrcode.viewfinder")
                            Spacer()
                            if viewModel.isConnectedToLiveMac {
                                Text("Connected")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                    NavigationLink {
                        OpenAIAccountView(viewModel: viewModel)
                    } label: {
                        HStack {
                            Label("OpenAI account", systemImage: "person.crop.circle")
                            Spacer()
                            if viewModel.isLiveProviderActive {
                                Text("Live on Mac")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                }
                Section("Runtime & Connection") {
                    LabeledContent("State", value: viewModel.lifecycle.state.shortLabel)
                    LabeledContent("Runtime Version", value: viewModel.health?.runtimeVersion ?? "Unavailable")
                    LabeledContent("Contract", value: viewModel.health?.contractVersion ?? "Unknown")
                    LabeledContent("Idle Inference Calls", value: "\(viewModel.health?.idleInferenceCalls ?? 0)")

                    if viewModel.isEmergencyStopped {
                        Button("Resume from Emergency Stop") {
                            Task { await viewModel.resetEmergencyStop() }
                        }
                        .foregroundStyle(.green)
                    } else {
                        Button(role: .destructive) {
                            Task { await viewModel.triggerEmergencyStop() }
                        } label: {
                            Label("Emergency Stop", systemImage: "exclamationmark.octagon")
                        }
                    }
                }

                Section("Operations") {
                    NavigationLink {
                        ApprovalsInboxView(viewModel: viewModel)
                    } label: {
                        HStack {
                            Label("Approval Inbox", systemImage: "checkmark.shield")
                            Spacer()
                            if !viewModel.pendingActionableApprovals.isEmpty {
                                Text("\(viewModel.pendingActionableApprovals.count) pending")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                            }
                        }
                    }

                    NavigationLink {
                        ExecutionsListView(viewModel: viewModel)
                    } label: {
                        HStack {
                            Label("Executions & Active Tasks", systemImage: "list.bullet.rectangle")
                            Spacer()
                            Text("\(viewModel.executions.count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    NavigationLink {
                        UsageSummaryView(viewModel: viewModel)
                    } label: {
                        Label("Usage & Quotas", systemImage: "chart.bar")
                    }
                }

                Section("Application") {
                    NavigationLink {
                        SettingsDiagnosticsView(viewModel: viewModel)
                    } label: {
                        Label("Settings, Diagnostics & Feedback", systemImage: "gear")
                    }
                }

                if let error = viewModel.systemErrorMessage {
                    Section("Last Error") {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .refreshable {
                await viewModel.refreshAll()
            }
            .navigationTitle("Settings")
        }
    }
}

struct OpenAIAccountView: View {
    @Bindable var viewModel: IOSCompanionViewModel

    private var openAIProvider: ProviderDescriptor? {
        viewModel.providers.first(where: { $0.id == "openai_siwc" })
    }

    var body: some View {
        List {
            Section {
                if viewModel.isLiveProviderActive {
                    Label("Live OpenAI active via \(viewModel.connectedMacName ?? "your Mac")", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text("Messages sent from Command execute through your Mac's runtime using your Mac's OpenAI Sign in with ChatGPT session. No OpenAI credentials are stored on this iPhone.")
                } else if viewModel.isConnectedToLiveMac {
                    Label("Connected to \(viewModel.connectedMacName ?? "Mac") (Simulated provider)", systemImage: "laptopcomputer")
                    Text("Your Mac runtime is currently using its simulated provider. Sign in with ChatGPT on your Mac to enable live OpenAI models.")
                } else {
                    Label("Live inference is off", systemImage: "lock")
                    Text("Pair with your Mac in Settings → Pair with your Mac to chat with your Mac's OpenAI models. Unpaired Command chats use local simulated fixtures.")
                }
            }
            if let provider = openAIProvider {
                Section("Host Provider Status") {
                    LabeledContent("Provider", value: provider.displayName)
                    LabeledContent("Auth State", value: provider.authState)
                    LabeledContent("Status", value: provider.status)
                    if provider.lowestModelCapEnabled, let capped = provider.cappedModelId {
                        LabeledContent("Testing Model Cap", value: capped)
                    }
                    if !provider.models.isEmpty {
                        LabeledContent("Available Models", value: "\(provider.models.count)")
                    }
                }
            }
            Section("Use your existing account") {
                Text("Your OpenAI login stays securely in macOS Keychain on your Mac. Your iPhone communicates over an encrypted private Wi-Fi session approved by you.")
                Link("OpenAI guidance on using multiple devices", destination:
                    URL(string: "https://help.openai.com/en/articles/10471989-openai-account-sharing-policy")!)
                    .frame(minHeight: 44)
            }
            Section("Usage") {
                LabeledContent("ChatGPT plan remaining", value: "Unavailable")
                if viewModel.usage != nil {
                    NavigationLink("View abya usage and local limits") {
                        UsageSummaryView(viewModel: viewModel)
                    }
                }
            }
        }
        .navigationTitle("OpenAI account")
    }
}

struct MacReaderView: View {
    @Bindable var viewModel: IOSCompanionViewModel
    @State private var liveConnector = CompanionLiveConnector()
    @State private var receiver = CompanionReceiver()
    @State private var scanning = false
    @State private var failure: String?
    @State private var visible = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        List {
            if viewModel.isConnectedToLiveMac {
                Section("Connected to Mac (Live)") {
                    Label(viewModel.connectedMacName ?? "MacBook", systemImage: "iphone.radiowaves.left.and.right")
                        .foregroundStyle(.green)
                    LabeledContent("Provider Mode", value: viewModel.isLiveProviderActive ? "Live OpenAI" : "Simulated on Mac")
                    LabeledContent("Agents Synced", value: "\(viewModel.agents.count)")
                    LabeledContent("Conversations", value: "\(viewModel.conversations.count)")
                    Button("Open Command") {
                        viewModel.selectedTab = .command
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
                    Button("Disconnect from Mac", role: .destructive) {
                        Task { await viewModel.disconnectLiveMacToSimulation() }
                    }
                    .frame(minHeight: 44)
                }
            } else if liveConnector.connecting {
                Section("Confirm 6-Digit Code on Mac") {
                    if let confirmation = liveConnector.confirmation {
                        Text(confirmation).font(.largeTitle.monospacedDigit().bold())
                            .accessibilityLabel(confirmation.map(String.init).joined(separator: " "))
                    } else {
                        ProgressView()
                    }
                    if let notice = liveConnector.notice { Text(notice) }
                    Button("Cancel", role: .cancel) { liveConnector.cancelPending() }
                }
            } else if let value = receiver.snapshot {
                Section {
                    Label("Read only · " + value.agent, systemImage: "lock.fill")
                    if let date = receiver.receivedAt {
                        LabeledContent("Last received", value: date.formatted(date: .omitted, time: .standard))
                    }
                    Text("Snapshot from your Mac. Refresh on the Mac to see changes. Leaving this screen ends sharing.")
                        .font(.footnote)
                    Button("Disconnect", role: .destructive) { receiver.close() }
                }
                Section("Saved memories · Up to 40") {
                    if value.memories.isEmpty { Text("No shared memories") }
                    ForEach(value.memories) { item in
                        VStack(alignment: .leading) {
                            Text(item.scope.capitalized).font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: item.content)
                        }
                    }
                }
                Section("Recent messages · Up to 100") {
                    if value.messages.isEmpty { Text("No messages") }
                    ForEach(value.messages) { message in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(message.role == "user" ? "You" : value.agent).font(.headline)
                            Text(verbatim: message.content)
                            if message.status != "complete" { Text(message.status).font(.caption) }
                        }
                    }
                }
            } else if receiver.connected {
                Section {
                    if let confirmation = receiver.confirmation {
                        Text(confirmation).font(.largeTitle.monospacedDigit())
                            .accessibilityLabel(confirmation.map(String.init).joined(separator: " "))
                    } else { ProgressView() }
                    if let notice = receiver.notice { Text(notice) }
                    Button("Cancel", role: .cancel) { receiver.close() }
                }
            } else if scanning {
                Section {
                    QRScanner { result in
                        guard scanning, visible, phase == .active else { return }
                        scanning = false
                        guard let result else {
                            failure = "Camera unavailable. Try scanning again."
                            return
                        }
                        if result.hasPrefix("abya-live:") {
                            liveConnector.connect(result)
                        } else {
                            receiver.connect(result)
                        }
                    }
                    .frame(height: 320)
                    Button("Cancel scan") { scanning = false }
                }
            } else {
                Section {
                    Label("Private Wi-Fi Pairing (TLS 1.3)", systemImage: "lock.shield")
                    Text("On your Mac, open abya → Settings → iPhone Companion and click Pair iPhone (Live Chat & OpenAI).")
                    Text("Use the same private Wi-Fi. Scan the QR code on your Mac's screen and compare the 6-digit code before approving on your Mac.")
                    if let notice = failure ?? liveConnector.notice ?? receiver.notice {
                        Text(notice).foregroundStyle(.secondary)
                    }
                    Button {
                        Task {
                            failure = nil
                            guard DataScannerViewController.isSupported,
                                  await AVCaptureDevice.requestAccess(for: .video),
                                  DataScannerViewController.isAvailable else {
                                failure = "Allow camera access in Settings and use an iPhone that supports Live Text."
                                return
                            }
                            if visible { scanning = true }
                        }
                    } label: {
                        Label("Scan Mac code", systemImage: "qrcode.viewfinder")
                            .frame(minHeight: 44)
                    }
                }
            }
        }
        .navigationTitle(viewModel.isConnectedToLiveMac ? (viewModel.connectedMacName ?? "MacBook") : (receiver.snapshot?.title ?? "Pair with Mac"))
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .onAppear { visible = true }
        .onDisappear {
            visible = false
            scanning = false
            liveConnector.cancelPending()
            receiver.close()
        }
        .onChange(of: liveConnector.activeClient != nil) { _, ready in
            guard ready, let client = liveConnector.activeClient else { return }
            let host = liveConnector.connectedHostName ?? "MacBook"
            liveConnector.resetActive()
            Task {
                await viewModel.connectToLiveMac(client: client, hostLabel: host)
            }
        }
        .onChange(of: phase) { _, value in
            if value != .active {
                scanning = false
                liveConnector.cancelPending()
                receiver.close()
            }
        }
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    let result: @MainActor (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(result: result) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .accurate, recognizesMultipleItems: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        guard !scanner.isScanning else { return }
        do { try scanner.startScanning() } catch { Task { @MainActor in result(nil) } }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
        scanner.delegate = nil
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let result: @MainActor (String?) -> Void
        init(result: @escaping @MainActor (String?) -> Void) { self.result = result }
        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let barcode) in items {
                if let value = barcode.payloadStringValue,
                   value.hasPrefix("abya-live:") || value.hasPrefix("abya-read:") {
                    scanner.stopScanning()
                    result(value)
                    break
                }
            }
        }
    }
}
