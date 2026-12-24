import AppKit
import CoreImage
import HarnessClient
import HarnessContracts
import SwiftUI

public struct TasksView: View {
    @Bindable var model: HarnessAppModel

    public init(model: HarnessAppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.isLiveDaemon ? "Authoritative Rust Runtime Executions · \(model.isLiveOpenAIReady ? "OpenAI Live + Local" : "Local / Simulated")" : "Offline Development Simulation")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)

            Divider()

            if model.executions.isEmpty && model.taskRecords.isEmpty {
                ContentUnavailableView(
                    "No Tasks Recorded",
                    systemImage: "checklist",
                    description: Text("Command executions will appear here with observed status, parent/root lineage, and usage quality.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.executions) { record in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(record.prompt)
                                    .font(.headline)
                                let usageLabel = record.usageQuality.rawValue == "unknown"
                                    ? "usage unknown"
                                    : "\(record.estimatedTokens) tok (\(record.usageQuality.rawValue))"
                                Text("ID: \(record.id) · Agent: \(record.agentId) (rev \(record.agentRevision)) · \(usageLabel)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let parent = record.parentExecutionId {
                                    Text("Lineage: root \(record.rootExecutionId) ← parent \(parent) (depth \(record.depth))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if record.reconciledAfterRestart {
                                    Text("Reconciled after restart (not auto-replayed)")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                                if let err = record.errorMessage {
                                    Text(err)
                                        .font(.caption2)
                                        .foregroundStyle(.red)
                                }
                            }
                            Spacer()
                            Text(record.status.rawValue)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if record.status == .running || record.status == .queued || record.status == .waiting {
                                Button("Cancel", role: .destructive) {
                                    Task { _ = await model.cancelExecution(id: record.id) }
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
        }
    }
}

public struct UsageView: View {
    @Bindable var model: HarnessAppModel

    public init(model: HarnessAppModel) {
        self.model = model
    }

    public var body: some View {
        let summary = model.usage
        let used = Double(summary?.totalEstimatedTokens ?? 0)
        let limit = Double(max(1, summary?.quotaLimitTokens ?? 100_000))

        Form {
            Section("Inference Usage & Local Quotas (IF-03 / IF-04)") {
                LabeledContent("Mode", value: model.isLiveDaemon ? (model.isLiveOpenAIReady ? "Local Rust Daemon (OpenAI Live)" : "Local Rust Daemon (Local / Simulated)") : "Offline Development Simulation")
                LabeledContent("Idle inference calls", value: "\(summary?.idleInferenceCalls ?? model.idleInferenceCalls)")
                LabeledContent("Total executions", value: "\(summary?.totalExecutions ?? 0)")
                LabeledContent("Active reserved tokens", value: "\(summary?.reservedTokens ?? 0)")
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: min(1.0, used / limit))
                    Text("Total tokens: \(summary?.totalEstimatedTokens ?? 0) / \(summary?.quotaLimitTokens ?? 100_000)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Usage Quality Breakdown") {
                LabeledContent("Simulated tokens", value: "\(summary?.simulatedTokens ?? 0)")
                LabeledContent("Estimated tokens", value: "\(summary?.estimatedTokens ?? 0)")
                LabeledContent("Reported provider tokens", value: "\(summary?.reportedTokens ?? 0)")
                LabeledContent("Unavailable usage records", value: "\(summary?.unavailableCount ?? 0)")
            }

            Section("By Agent") {
                if let rows = summary?.byAgent, !rows.isEmpty {
                    ForEach(rows) { row in
                        LabeledContent(row.agentId, value: "\(row.executions) execs · \(row.estimatedTokens) est. tok")
                    }
                } else {
                    Text("No executions recorded yet.")
                        .foregroundStyle(.secondary)
                }
            }

            if let wsRows = summary?.byWorkspace, !wsRows.isEmpty {
                Section("By Workspace") {
                    ForEach(wsRows) { row in
                        LabeledContent(row.workspaceId, value: "\(row.executions) execs · \(row.estimatedTokens) tok")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

public struct AuditView: View {
    @Bindable var model: HarnessAppModel

    public init(model: HarnessAppModel) {
        self.model = model
    }

    public var body: some View {
        Group {
            if model.auditEntries.isEmpty {
                ContentUnavailableView(
                    "No Audit Events",
                    systemImage: "list.bullet.rectangle",
                    description: Text("Redacted runtime audit events will appear here.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.auditEntries) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("\(entry.category).\(entry.action)")
                                .font(.headline)
                            Spacer()
                            Text(entry.outcome)
                                .font(.caption)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                        }
                        Text("Actor: \(entry.actor) · Target: \(entry.target) · \(entry.detail)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }
}

public struct SettingsView: View {
    @Bindable var model: HarnessAppModel
    var coordinator: AppLifecycleCoordinator?
    @State private var isShowingAuthSheet = false

    public init(model: HarnessAppModel, coordinator: AppLifecycleCoordinator? = nil) {
        self.model = model
        self.coordinator = coordinator
    }

    public var body: some View {
        Form {
            MacSharingSection(model: model)
            Section("Independent Rust Runtime (RT-01)") {
                LabeledContent("Connection", value: model.connectionState.rawValue)
                LabeledContent("Transport", value: model.isLiveDaemon ? "Local Rust Daemon (127.0.0.1:\(model.daemonPort ?? 0))" : "Offline Mock")
                LabeledContent("SSE Stream", value: model.sseConnected ? "Connected (cursor \(model.lastEventCursor))" : "Disconnected")
                if let pid = model.health?.pid {
                    LabeledContent("Daemon PID", value: "\(pid)")
                }
                LabeledContent("contract_version", value: model.health?.contractVersion ?? ContractVersion.v1Draft)
                LabeledContent("runtime_version", value: model.health?.runtimeVersion ?? "unknown")
                LabeledContent("Persistence", value: model.health?.persistenceStatus ?? "unknown")
                LabeledContent("is_simulated", value: model.isSimulatedRuntime ? "true" : "false")
                LabeledContent("idle_inference_calls", value: "\(model.idleInferenceCalls)")

                Text("Closing this window leaves the Rust daemon running in the background. Reopening the app reconnects automatically.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Button("Reconnect") {
                        Task { await model.reconnectDaemon() }
                    }
                    Button("Restart Daemon") {
                        Task { await model.restartDaemon() }
                    }
                    Button("Stop Daemon", role: .destructive) {
                        Task { await model.stopBackgroundDaemon() }
                    }
                }
            }

            Section("Inference Providers & Account Management") {
                if model.providers.isEmpty {
                    LabeledContent("Simulated Provider", value: model.providerStatus)
                } else {
                    ForEach(model.providers) { provider in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(provider.displayName)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(provider.enabled ? provider.status : "Disabled (Gated)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(provider.inferenceEligible ? .green : .orange)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(.quaternary, in: Capsule())
                            }
                            Text("Category: \(provider.availabilityCategory) · Auth: \(provider.authState) · Verification: \(provider.verificationState) · Vault: \(provider.vaultBackend)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if let account = provider.accountLabel, !account.isEmpty {
                                Text("Verified account: \(account)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let reason = provider.disabledReason {
                                Text(reason)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            // TEMPORARY TESTING CAP: provider-level lowest-model cap toggle
                            Toggle(
                                "Cap to lowest available model (temporary testing)",
                                isOn: Binding(
                                    get: { provider.lowestModelCapEnabled },
                                    set: { enabled in
                                        Task {
                                            await model.setProviderLowestModelCap(
                                                providerId: provider.id,
                                                enabled: enabled
                                            )
                                        }
                                    }
                                )
                            )
                            .font(.caption)
                            if provider.lowestModelCapEnabled {
                                Text("Temporary cap active: executions are clamped to \(provider.cappedModelId ?? "lowest available model") to minimize token spend.")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            } else if !provider.isSimulated {
                                Text("Uncapped: agents use their configured model.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if let authErr = provider.lastAuthError, !authErr.isEmpty {
                                Text(authErr)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                            if !provider.models.isEmpty {
                                Text("Available models (\(provider.models.count)): \(provider.models.prefix(5).map(\.id).joined(separator: ", "))\(provider.models.count > 5 ? "…" : "")")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if !provider.limitations.isEmpty {
                                ForEach(provider.limitations, id: \.self) { note in
                                    Text("• \(note)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if provider.id == "simulated" {
                                HStack {
                                    Button("Online") {
                                        Task { await model.setSimulatedProviderState("online") }
                                    }
                                    Button("Simulate Disconnect") {
                                        Task { await model.setSimulatedProviderState("disconnected") }
                                    }
                                    Button("Simulate Rate Limit") {
                                        Task { await model.setSimulatedProviderState("rate_limited") }
                                    }
                                }
                            } else {
                                HStack {
                                    Button(provider.authState == "authorized" ? "Reconnect with ChatGPT…" : "Continue with ChatGPT…") {
                                        if let coordinator {
                                            isShowingAuthSheet = true
                                            Task {
                                                await coordinator.startProviderSignIn(providerId: provider.id, inOnboarding: false)
                                                await model.loadSnapshot()
                                            }
                                        } else {
                                            Task { await model.startOpenAISignIn() }
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(model.isSigningInOpenAI || !model.isLiveDaemon)

                                    Button("Verify / Refresh Models") {
                                        if let coordinator {
                                            Task {
                                                await coordinator.verifyProviderEligibility(providerId: provider.id, inOnboarding: false)
                                                await model.loadSnapshot()
                                            }
                                        } else {
                                            Task { await model.refreshOpenAIModels() }
                                        }
                                    }
                                    .controlSize(.small)
                                    .disabled(provider.authState != "authorized" || !model.isLiveDaemon)

                                    Button("Use OpenAI for Agents") {
                                        Task { _ = await model.switchSimulatedAgentsToOpenAI() }
                                    }
                                    .controlSize(.small)
                                    .disabled(!provider.inferenceEligible)

                                    Button("Refresh Status") {
                                        Task {
                                            await coordinator?.refreshProviderStatus()
                                            await model.loadSnapshot()
                                        }
                                    }
                                    .controlSize(.small)

                                    Button("Revoke", role: .destructive) {
                                        Task { await model.revokeProviderCredentials(providerId: provider.id) }
                                    }
                                    .controlSize(.small)

                                    Button("Disconnect", role: .destructive) {
                                        Task {
                                            if let coordinator {
                                                await coordinator.disconnectProvider(providerId: provider.id)
                                                await model.loadSnapshot()
                                            } else {
                                                await model.revokeProviderCredentials(providerId: provider.id)
                                            }
                                        }
                                    }
                                    .controlSize(.small)
                                    .disabled(!model.isLiveDaemon || (provider.authState != "authorized" && provider.authState != "expired"))
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                if model.isEmergencyStopped {
                    Button("Clear Emergency Stop") {
                        Task { await model.clearEmergencyStop() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            MacLiveCompanionSection(model: model)

            if let coordinator {
                Section("Application Lifecycle & Workspace Setup") {
                    LabeledContent("Workspace", value: coordinator.defaultWorkspaceId)
                    LabeledContent("Mode", value: model.operationalStatusLabel)
                    Button("Open Provider & Workspace Setup…") {
                        coordinator.reopenOnboardingNonDestructively()
                    }
                    .controlSize(.small)
                    Text("Re-opening setup never deletes or resets existing agents, conversations, or knowledge.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if let diag = model.diagnostics {
                Section("Runtime Diagnostics") {
                    LabeledContent("Concurrency", value: "\(diag.activeExecutions) active / \(diag.maxConcurrentJobs) max")
                    LabeledContent("Queue", value: "\(diag.queuedExecutions) queued / \(diag.queueCapacity) capacity")
                    LabeledContent("Active Quota Reservations", value: "\(diag.activeReservedTokens) tokens (\(diag.activeReservations))")
                    LabeledContent("Persistence Mode", value: diag.persistenceMode)
                    HStack {
                        Button("Create Verified SQLite Backup") {
                            Task { await model.createVerifiedBackup() }
                        }
                        .controlSize(.small)
                        .disabled(!model.isLiveDaemon)
                    }
                    if let backup = model.lastBackupReport {
                        Text("Last backup: \(backup.path) (\(backup.bytes) bytes, integrity: \(backup.integrityOK ? "OK" : "FAILED"))")
                            .font(.caption2)
                            .foregroundStyle(backup.integrityOK ? Color.secondary : Color.red)
                            .textSelection(.enabled)
                    }
                }
            }

            Section("Architecture & Security Status") {
                Text("Persistence: SQLite WAL + FTS5 (TDR-AGENTS-003). Credentials: macOS Keychain vault (TDR-AGENTS-005). Live Inference: Official Sign in with ChatGPT OAuth 2.0 + PKCE Direct Responses API with zero automatic paid API-key fallback (TDR-AGENTS-001).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Scalability Prototype (RES-06 / EXP-006)") {
                Text("Load a deterministic 100-agent fixture into the offline mock client with zero live inference.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button("Load 100-Agent Fixture") {
                    Task {
                        await model.loadStressFixture(count: 100)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $isShowingAuthSheet) {
            if let coordinator {
                ProviderAuthProgressView(
                    coordinator: coordinator,
                    providerId: "openai_siwc",
                    inOnboarding: false,
                    onDismissSheet: { isShowingAuthSheet = false }
                )
                .frame(minWidth: 520, minHeight: 340)
            }
        }
    }
}

private struct MacLiveCompanionSection: View {
    @Bindable var model: HarnessAppModel
    @State private var failure: String?

    private var host: CompanionLiveHost { model.liveCompanionHost }

    var body: some View {
        Section("iPhone Companion · Private Wi-Fi (Live Chat & OpenAI)") {
            LabeledContent("Mac Runtime Mode", value: model.operationalStatusLabel)

            if let invitation = host.invitation, let image = makeQR(invitation) {
                Text("Scan this code in abya on your iPhone (Settings → Pair with your Mac) within 2 minutes.")
                    .font(.caption)
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 220, height: 220)
                    .padding(10)
                    .background(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Live iPhone companion pairing QR code")
                Button("Cancel Pairing", role: .destructive) {
                    host.stop("Pairing cancelled.")
                }
            } else if let code = host.confirmation, let id = host.approvalID {
                Text(code)
                    .font(.largeTitle.monospacedDigit().bold())
                Text("Approve only if this exact 6-digit code appears on your iPhone. Approved turns execute through this Mac's runtime and configured OpenAI account; no credentials leave your Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button("Approve this iPhone") {
                        host.approve(id)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Reject", role: .destructive) {
                        host.stop("Pairing rejected.")
                    }
                }
            } else if host.connected {
                Label("iPhone Connected (Live Encrypted Session · 30 min)", systemImage: "iphone.radiowaves.left.and.right")
                    .foregroundStyle(.green)
                LabeledContent("Requests Handled", value: "\(host.handledRequests)")
                Text("You can switch back to Command or Studio on this Mac; the iPhone session stays active until disconnected, Mac sleep, or Emergency Stop.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Disconnect iPhone", role: .destructive) {
                    host.stop("Disconnected by Mac.")
                }
            } else {
                Text("Pair your iPhone over private Wi-Fi (TLS 1.3 + fingerprint pinning) to chat with your Mac's agents and OpenAI models. Zero OpenAI credentials leave your Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let notice = failure ?? host.notice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Pair iPhone (Live Chat & OpenAI)") {
                    failure = nil
                    do {
                        try model.startLiveCompanionPairing()
                    } catch {
                        failure = "Could not start private Wi-Fi pairing. Ensure Wi-Fi is connected and the Mac runtime is running."
                    }
                }
                .disabled(model.sharingClient() == nil)
            }
        }
        .onChange(of: model.isEmergencyStopped) { _, stopped in
            if stopped { host.stop("Emergency stop activated.") }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in
            host.stop("Mac went to sleep.")
        }
    }

    private func makeQR(_ string: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let image = filter.outputImage?.transformed(by: .init(scaleX: 6, y: 6)),
              let cg = CIContext().createCGImage(image, from: image.extent)
        else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

private struct MacSharingSection: View {
    @Bindable var model: HarnessAppModel
    @State private var host = CompanionHost()
    @State private var selectedID = ""
    @State private var checking = false
    @State private var request = UUID()
    @State private var failure: String?
    @State private var binding: String?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Section("Share with iPhone · Read only") {
            if let binding {
                Text(binding).font(.headline)
                if let invitation = host.invitation, let image = qr(invitation) {
                    Text("Scan this screen in abya on your iPhone within two minutes. Keep this code private.")
                    Image(nsImage: image).interpolation(.none).resizable()
                        .frame(width: 290, height: 290).padding(14).background(.white)
                        .accessibilityLabel("Private pairing QR code")
                } else if let code = host.confirmation, let id = host.approvalID {
                    Text(code).font(.largeTitle.monospacedDigit())
                    Text("Only approve if this exact code is visible on your iPhone. Sharing includes the last 100 messages and up to 40 authorized agent and workspace memories, including facts unrelated to this conversation.")
                    Button("Approve this iPhone") { host.approve(id) }
                } else if host.sharing {
                    Text("Connected for up to 10 minutes. Leave this view open.")
                    Button("Send updated snapshot") { host.refresh() }
                } else if let notice = host.notice {
                    Text(notice)
                } else {
                    ProgressView()
                }
                Button("Stop sharing", role: .destructive) { stop() }
            } else {
                Picker("Conversation", selection: $selectedID) {
                    Text("Choose a conversation").tag("")
                    ForEach(model.conversations.filter { $0.status == .active }) { row in
                        Text(row.title + " · " + row.agentId + " · " + row.workspaceId).tag(row.id)
                    }
                }
                Text("Private Wi-Fi only. If macOS asks for local network permission, allow it and create a new code. Your Mac controls each refresh. No device writes or OpenAI calls.")
                    .font(.caption)
                if let failure { Text(failure).foregroundStyle(.red) }
                Button(checking ? "Checking runtime…" : "Create pairing code") { begin() }
                    .disabled(selectedID.isEmpty || checking || model.sharingClient() == nil)
            }
        }
        .onDisappear { stop() }
        .onChange(of: phase) { _, value in if value != .active { stop() } }
        .onChange(of: model.daemonPort) { _, _ in stop() }
        .onChange(of: model.isEmergencyStopped) { _, stopped in if stopped { stop() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in stop() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in stop() }
    }

    private func stop() {
        request = UUID()
        checking = false
        host.stop()
        binding = nil
    }

    private func begin() {
        guard let row = model.conversations.first(where: { $0.id == selectedID }),
              let agent = model.agents.first(where: { $0.id == row.agentId }),
              let client = model.sharingClient() else { return }
        checking = true
        failure = nil
        let ticket = UUID()
        request = ticket
        Task {
            do {
                _ = try await client.companionSnapshot(conversation: row, agent: agent)
                guard request == ticket, selectedID == row.id, phase == .active else {
                    if request == ticket { checking = false }
                    return
                }
                try host.startPrivateShare {
                    try await client.companionSnapshot(conversation: row, agent: agent)
                }
                binding = row.title + " · " + agent.name + " · " + row.workspaceId
            } catch {
                guard request == ticket else { return }
                failure = "Cannot share. Check private Wi-Fi, the active agent and the IOS-01C runtime version."
            }
            if request == ticket { checking = false }
        }
    }

    private func qr(_ string: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let image = filter.outputImage?.transformed(by: .init(scaleX: 6, y: 6)),
              let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

#if ABYA_PAIRING_PREVIEW
public struct PairingPreviewView: View {
    @Bindable private var model: HarnessAppModel
    public init(model: HarnessAppModel) { self.model = model }

    public var body: some View {
        Form {
            Section("Isolated Wi-Fi preview") {
                Text("Sample park walk · Two messages and one walking preference. OpenAI is disabled. Keep this window active while pairing.")
            }
            MacSharingSection(model: model)
        }
        .formStyle(.grouped)
    }
}
#endif
