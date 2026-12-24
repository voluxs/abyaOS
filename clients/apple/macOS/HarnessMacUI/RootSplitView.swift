import HarnessClient
import HarnessContracts
import SwiftUI

public struct RootSplitView: View {
    @Bindable var model: HarnessAppModel
    var coordinator: AppLifecycleCoordinator?
    @State private var isShowingNewAgentSheet = false

    public init(model: HarnessAppModel, coordinator: AppLifecycleCoordinator? = nil) {
        self.model = model
        self.coordinator = coordinator
    }

    public var body: some View {
        NavigationSplitView {
            List(selection: Binding<HarnessSection?>(
                get: { model.selectedSection },
                set: { if let section = $0 { model.selectSection(section) } }
            )) {
                Section("Workspace") {
                    ForEach(HarnessSection.workspaceSections) { section in
                        Label(section.rawValue, systemImage: section.systemImage)
                            .tag(section)
                    }
                }

                Section("Operations") {
                    ForEach(HarnessSection.operationsSections) { section in
                        Label(section.rawValue, systemImage: section.systemImage)
                            .badge(section == .approvals ? model.pendingApprovalCount : 0)
                            .tag(section)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("Harness")
            .navigationSplitViewColumnWidth(min: 185, ideal: 210, max: 260)
        } detail: {
            VStack(spacing: 0) {
                if let banner = model.errorBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(banner)
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Dismiss") {
                            model.dismissErrorBanner()
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.regularMaterial)
                    .accessibilityElement(children: .combine)
                }

                if let status = model.statusMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.secondary)
                        Text(status)
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Dismiss") {
                            model.dismissStatusMessage()
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial)
                    .accessibilityElement(children: .combine)
                }

                if model.providerNeedsReconnection {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("OpenAI provider requires reconnection. Local workspace functionality remains available.")
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Reconnect in Settings") {
                            model.selectSection(.settings)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial)
                } else if coordinator?.state == .localOnlyNoProvider && !model.isLiveOpenAIReady {
                    HStack(spacing: 8) {
                        Image(systemName: "desktopcomputer")
                            .foregroundStyle(.secondary)
                        Text("Local Mode: No live AI provider connected. Connect a provider in Settings for live inference.")
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Connect Provider") {
                            model.selectSection(.settings)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial)
                }

                Group {
                    switch model.selectedSection {
                    case .command:
                        CommandView(model: model)
                    case .studio:
                        StudioGraphView(model: model)
                    case .knowledge:
                        KnowledgeView(model: model)
                    case .tasks:
                        TasksView(model: model)
                    case .approvals:
                        ApprovalsView(model: model)
                    case .usage:
                        UsageView(model: model)
                    case .audit:
                        AuditView(model: model)
                    case .settings:
                        SettingsView(model: model, coordinator: coordinator)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle(model.selectedSection.rawValue)
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            .inspector(isPresented: Binding(
                get: { model.isInspectorPresented },
                set: { model.setInspectorPresented($0) }
            )) {
                AgentInspectorView(model: model)
                    .inspectorColumnWidth(min: 280, ideal: 330, max: 450)
            }
        }
        .toolbar {
            ToolbarItem(placement: .status) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.isEmergencyStopped ? Color.red : (model.isLiveDaemon && model.connectionState == .connected ? (model.providerNeedsReconnection ? Color.orange : Color.green) : Color.orange))
                        .frame(width: 8, height: 8)
                    Text(model.operationalStatusLabel)
                        .font(.callout.weight(.medium))
                    Text("· Idle: \(model.idleInferenceCalls)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: Capsule())
                .accessibilityLabel(model.operationalStatusAccessibilityLabel)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    isShowingNewAgentSheet = true
                } label: {
                    Label("New Agent", systemImage: "plus")
                }

                Button(role: .destructive) {
                    Task {
                        _ = await model.triggerEmergencyStop()
                    }
                } label: {
                    Label("Emergency Stop", systemImage: "stop.circle.fill")
                }
                .help("Cancel active executions and pause active agents")

                Button {
                    Task { await model.loadSnapshot() }
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)

                Button {
                    model.toggleInspector()
                } label: {
                    Label(
                        model.isInspectorPresented ? "Hide Inspector" : "Show Inspector",
                        systemImage: "sidebar.right"
                    )
                }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .help("Toggle Agent Inspector (⌥⌘I)")
            }
        }
        .background {
            Group {
                Button("Command") { model.selectSection(.command) }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Studio") { model.selectSection(.studio) }
                    .keyboardShortcut("2", modifiers: .command)
                Button("Knowledge") { model.selectSection(.knowledge) }
                    .keyboardShortcut("3", modifiers: .command)
                Button("Tasks") { model.selectSection(.tasks) }
                    .keyboardShortcut("4", modifiers: .command)
                Button("Approvals") { model.selectSection(.approvals) }
                    .keyboardShortcut("5", modifiers: .command)
                Button("Usage") { model.selectSection(.usage) }
                    .keyboardShortcut("6", modifiers: .command)
                Button("Audit") { model.selectSection(.audit) }
                    .keyboardShortcut("7", modifiers: .command)
                Button("Settings") { model.selectSection(.settings) }
                    .keyboardShortcut("8", modifiers: .command)
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
        }
        .sheet(isPresented: $isShowingNewAgentSheet) {
            NewAgentSheet(model: model, isPresented: $isShowingNewAgentSheet)
        }
        .onChange(of: model.selectedAgentId) { _, newId in
            guard let newId else { return }
            Task { await model.loadRevisions(for: newId) }
        }
        .task {
            if model.health == nil {
                await model.loadSnapshot()
            }
            model.startEventStreamIfLive()
        }
    }
}

private struct NewAgentSheet: View {
    @Bindable var model: HarnessAppModel
    @Binding var isPresented: Bool

    @State private var agentId: String = ""
    @State private var name: String = ""
    @State private var role: String = ""
    @State private var workspaceId: String = "ws-default"

    private var canCreate: Bool {
        !agentId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Agent (Idle · Zero Inference)")
                .font(.headline)

            Form {
                TextField("Agent ID", text: $agentId)
                TextField("Name", text: $name)
                TextField("Role", text: $role)
                TextField("Workspace ID", text: $workspaceId)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel") {
                    isPresented = false
                }
                .keyboardShortcut(.cancelAction)

                Button("Create") {
                    Task {
                        let ok = await model.createAgent(
                            id: agentId,
                            name: name,
                            role: role,
                            workspaceId: workspaceId
                        )
                        if ok {
                            isPresented = false
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)
            }
        }
        .padding()
        .frame(width: 420)
    }
}
