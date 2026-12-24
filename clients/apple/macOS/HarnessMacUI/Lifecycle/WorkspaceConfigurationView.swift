import HarnessClient
import HarnessContracts
import SwiftUI

public struct WorkspaceConfigurationView: View {
    @Bindable var coordinator: AppLifecycleCoordinator

    @State private var workspaceId: String = "ws-default"
    @State private var workspaceName: String = "Personal Workspace"
    @State private var workspaceDescription: String = ""
    @State private var createStarterSamples: Bool = false
    @State private var isSaving: Bool = false

    public init(coordinator: AppLifecycleCoordinator) {
        self.coordinator = coordinator
    }

    private var canContinue: Bool {
        !workspaceId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !workspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isSaving
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Local Workspace Configuration")
                        .font(.title.weight(.semibold))
                    Text("Your workspace is local-first and independent of any intelligence provider. Disconnecting or switching providers never deletes agents, conversations, or knowledge.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                if !coordinator.workspaces.isEmpty {
                    GroupBox("Existing Local Workspaces") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(coordinator.workspaces) { ws in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(ws.name) (\(ws.id))")
                                            .font(.subheadline.weight(.medium))
                                        Text("\(ws.agentCount) agent(s) · \(ws.conversationCount) conversation(s) · \(ws.knowledgeCount) knowledge doc(s)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button(workspaceId == ws.id ? "Selected" : "Adopt") {
                                        workspaceId = ws.id
                                        workspaceName = ws.name
                                        workspaceDescription = ws.description
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(workspaceId == ws.id)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Form {
                    TextField("Workspace ID", text: $workspaceId)
                    TextField("Workspace Name", text: $workspaceName)
                    TextField("Description (Optional)", text: $workspaceDescription)
                }
                .formStyle(.grouped)

                if !coordinator.hasExistingWorkspaceData {
                    Toggle(isOn: $createStarterSamples) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Create optional development sample agents")
                                .font(.callout)
                            Text("Adds 3 sample agents and 1 operating principles note locally with zero AI inference. Leave unchecked for an empty workspace.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.checkbox)
                }

                if let notice = coordinator.lastNotice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                HStack(spacing: 12) {
                    Button("Back") {
                        coordinator.goBackToProviderSelection()
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)

                    Spacer()

                    Button(isSaving ? "Saving…" : "Continue") {
                        isSaving = true
                        Task {
                            _ = await coordinator.configureInitialWorkspace(
                                id: workspaceId,
                                name: workspaceName,
                                description: workspaceDescription,
                                createStarterSamples: createStarterSamples
                            )
                            isSaving = false
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canContinue)
                }
            }
            .padding(32)
            .frame(maxWidth: 660, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if let existing = coordinator.workspaces.first(where: { $0.isDefault }) ?? coordinator.workspaces.first {
                workspaceId = existing.id
                workspaceName = existing.name
                workspaceDescription = existing.description
            }
        }
    }
}
