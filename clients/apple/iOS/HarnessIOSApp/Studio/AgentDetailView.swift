import HarnessContracts
import HarnessIOSCore
import SwiftUI

struct AgentDetailView: View {
    @Bindable var viewModel: IOSCompanionViewModel
    let agentId: String

    @State private var selectedModel: String = ""
    @State private var instructionsDraft: String = ""
    @State private var loadedRevision: UInt64 = 0

    private var agent: AgentSummary? {
        viewModel.agents.first(where: { $0.id == agentId })
    }

    var body: some View {
        Group {
            if let agent {
                Form {
                    Section {
                        Button("New conversation with " + agent.name) {
                            Task { await viewModel.startChat(with: agent.id) }
                        }
                        .frame(minHeight: 44)
                        .disabled(!viewModel.current || agent.availability != .active || viewModel.isEmergencyStopped)
                        LabeledContent("Routing", value: agent.isOrchestrator ? "Administrator" : "Specialist")
                        LabeledContent("Active work", value: String(viewModel.activeExecutionCount(for: agent.id)))
                    }
                    Section("Identity") {
                        LabeledContent("Name", value: agent.name)
                        LabeledContent("Role", value: agent.role)
                        LabeledContent("Workspace", value: agent.workspaceId)
                        LabeledContent("Revision", value: "v\(agent.revision)")
                        LabeledContent("Status", value: agent.availability.rawValue.capitalized)
                    }

                    Section("Personalization") {
                        NavigationLink {
                            AgentMemoryView(viewModel: viewModel, agentID: agent.id)
                        } label: {
                            Label("Memory and preferences", systemImage: "brain")
                        }
                        LabeledContent("Model", value: agent.inferencePolicy.modelId)
                        LabeledContent("Provider", value: agent.inferencePolicy.providerId)
                    }
                    Section("Quick Controls (Zero Inference)") {
                        Button {
                            Task { await viewModel.toggleAgentAvailability(agent) }
                        } label: {
                            Label(
                                agent.availability == .active ? "Pause Agent" : "Activate Agent",
                                systemImage: agent.availability == .active ? "pause.circle" : "play.circle"
                            )
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }

                    Section("Quick Configuration") {
                        Picker("Model Policy", selection: $selectedModel) {
                            ForEach(viewModel.models) { model in
                                Text(model.displayName).tag(model.id)
                            }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Behavioral Instructions")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextEditor(text: $instructionsDraft)
                                .frame(minHeight: 100)
                        }

                        if loadedRevision != agent.revision {
                            Text("Configuration changed. Your draft is preserved.")
                            Button("Discard draft and reload") { syncDraft(from: agent) }
                        }
                        Button("Save Configuration") {
                            Task {
                                await viewModel.updateAgentQuickConfig(
                                    agent: agent,
                                    modelPolicy: selectedModel,
                                    instructions: instructionsDraft
                                )
                            }
                        }
                        .disabled(loadedRevision != agent.revision || !viewModel.current)
                        .frame(maxWidth: .infinity, minHeight: 44)

                        if let status = viewModel.configUpdates[agentId] {
                            Text(status).font(.footnote).foregroundStyle(.green)
                        }
                        if let error = viewModel.configErrors[agentId] {
                            Text(error).font(.footnote).foregroundStyle(.red)
                        }
                    }

                    let outgoing = viewModel.outgoingEdges(for: agent.id)
                    let incoming = viewModel.incomingEdges(for: agent.id)
                    Section("Delegation Relationships") {
                        if outgoing.isEmpty && incoming.isEmpty {
                            Text("No directed delegation edges configured.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(outgoing, id: \.toAgentId) { edge in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Delegates to \(viewModel.agentName(for: edge.toAgentId))")
                                    .font(.subheadline.weight(.medium))
                                Text("Max depth \(edge.maxDepth) · \(edge.requireApproval ? "Approval required" : "Direct") · \(edge.enabled ? "Enabled" : "Disabled")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        ForEach(incoming, id: \.fromAgentId) { edge in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Receives from \(viewModel.agentName(for: edge.fromAgentId))")
                                    .font(.subheadline.weight(.medium))
                                Text("Max depth \(edge.maxDepth) · \(edge.enabled ? "Enabled" : "Disabled")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onAppear {
                    syncDraft(from: agent)
                }
                .onChange(of: agent.revision) { _, _ in
                    if selectedModel == agent.modelPolicy && instructionsDraft == agent.instructions {
                        syncDraft(from: agent)
                    }
                }
            } else {
                ContentUnavailableView("Agent Not Found", systemImage: "person.slash")
            }
        }
        .navigationTitle(agent?.name ?? "Agent")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func syncDraft(from agent: AgentSummary) {
        if loadedRevision != agent.revision {
            selectedModel = agent.modelPolicy
            instructionsDraft = agent.instructions
            loadedRevision = agent.revision
        }
    }
}

private struct AgentMemoryView: View {
    @Bindable var viewModel: IOSCompanionViewModel
    let agentID: String
    @State private var note = ""
    @State private var workspace = false
    @State private var pending: KnowledgeDocument?
    @State private var error: String?

    var body: some View {
        Form {
            if let agent = viewModel.agents.first(where: { $0.id == agentID }) {
                let rows = viewModel.memories.filter { $0.isMemory(for: agent) }
                Section {
                    Label("Simulated session", systemImage: "info.circle")
                    Text("Use example facts only. These notes disappear when the app closes. They are not sent to OpenAI or synced to your Mac.")
                }
                Section("About me") {
                    TextField("e.g. I prefer answers in Portuguese", text: $note, axis: .vertical)
                        .lineLimit(2...6)
                    Picker("Available to", selection: $workspace) {
                        Text(agent.name).tag(false)
                        Text("Workspace · " + agent.workspaceId).tag(true)
                    }
                    if workspace {
                        Text("Agents with memory access in this workspace can use this fact.")
                    }
                    Button("Save memory") {
                        let draft = note
                        let shared = workspace
                        Task {
                            do {
                                try await viewModel.remember(draft, for: agent, workspace: shared)
                                if note == draft { note = "" }
                                error = nil
                            } catch { self.error = "Could not confirm the save. Check the list before retrying." }
                        }
                    }
                    .frame(minHeight: 44)
                    .disabled(!viewModel.current || viewModel.memoryBusy || note.utf8.count > 1024 ||
                              note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if note.utf8.count > 1024 { Text("Shorten this memory to 1,024 bytes or less.") }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                Section("Saved memories") {
                    if rows.isEmpty { Text("No memories saved yet.") }
                    ForEach(rows) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.content)
                            Text(item.scope == .workspace ? "Workspace" : agent.name).font(.footnote)
                                .foregroundStyle(.secondary)
                            Button("Forget", role: .destructive) { pending = item }
                                .buttonStyle(.borderless)
                                .frame(minHeight: 44)
                                .disabled(!viewModel.current || viewModel.memoryBusy)
                        }
                    }
                    Text("Up to four saved memories can be used in a turn. Forgetting a fact does not erase earlier messages.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .confirmationDialog("Forget this memory?", isPresented: Binding(
                    get: { pending != nil }, set: { if !$0 { pending = nil } }
                ), presenting: pending) { item in
                    Button("Forget", role: .destructive) {
                        Task {
                            do { try await viewModel.forget(item, for: agent); self.error = nil }
                            catch { self.error = "Could not confirm removal. Refresh and check again." }
                        }
                    }
                } message: { item in
                    Text(item.scope == .workspace ? "This removes the fact for the whole workspace." : "This removes the fact for this agent.")
                }
            }
        }
        .navigationTitle("Memory")
        .refreshable { await viewModel.refreshAll() }
    }
}
