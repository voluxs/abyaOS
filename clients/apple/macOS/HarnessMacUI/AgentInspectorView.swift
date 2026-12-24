import HarnessContracts
import SwiftUI

public struct AgentInspectorView: View {
    @Bindable var model: HarnessAppModel

    @State private var nameDraft: String = ""
    @State private var roleDraft: String = ""
    @State private var descriptionDraft: String = ""
    @State private var availabilityDraft: AgentAvailability = .active
    @State private var instructionsDraft: String = ""
    @State private var providerIdDraft: String = "simulated"
    @State private var modelPolicyDraft: String = "sim/economical-v1"
    @State private var reasoningEffortDraft: String = "low"
    @State private var latencyMsDraft: Int = 25
    @State private var isOrchestratorDraft: Bool = false
    @State private var capabilitiesDraft: Set<String> = []
    @State private var isShowingDeleteConfirm = false
    @State private var loadedAgentId: String?
    @State private var loadedRevision: UInt64 = 0
    @State private var hasRemoteUpdateNotice: Bool = false

    private var hasUnsavedChanges: Bool {
        guard let agent = model.selectedAgent, loadedAgentId == agent.id else { return false }
        return nameDraft != agent.name
            || roleDraft != agent.role
            || descriptionDraft != agent.description
            || availabilityDraft != agent.availability
            || instructionsDraft != agent.instructions
            || providerIdDraft != agent.inferencePolicy.providerId
            || modelPolicyDraft != agent.modelPolicy
            || reasoningEffortDraft != (agent.inferencePolicy.reasoningEffort ?? "low")
            || latencyMsDraft != Int(agent.inferencePolicy.latencyMs)
            || isOrchestratorDraft != agent.isOrchestrator
            || capabilitiesDraft != Set(agent.capabilities)
    }

    private let knownCapabilities = ["knowledge.read", "knowledge.write", "delegate.outbound"]

    private var availableModelIds: [String] {
        let ids = model.availableModels.map(\.id)
        return ids.isEmpty ? ["sim/economical-v1", "sim/general-v1", "sim/advanced-v1"] : ids
    }

    public init(model: HarnessAppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(model.selectedAgent?.name ?? "Agent Inspector")
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Button {
                    model.setInspectorPresented(false)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Close Inspector")
                .help("Close Agent Inspector")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)

            Divider()

            if let agent = model.selectedAgent {
                if hasRemoteUpdateNotice {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .foregroundStyle(.orange)
                        Text("Updated remotely (rev \(agent.revision)). Unsaved edits preserved.")
                            .font(.caption)
                        Spacer()
                        Button("Reload") {
                            syncDrafts(from: agent)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial)
                    Divider()
                }
                Form {
                    Section("Identity") {
                        LabeledContent("ID", value: agent.id)
                        LabeledContent("Workspace", value: agent.workspaceId)
                        LabeledContent("Revision") {
                            Text("rev \(agent.revision)")
                                .font(.caption.monospacedDigit())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                        }
                    }

                    Section("Configuration") {
                        TextField("Name", text: $nameDraft)
                        TextField("Role", text: $roleDraft)
                        TextField("Description", text: $descriptionDraft)
                        Picker("Availability", selection: $availabilityDraft) {
                            ForEach([
                                AgentAvailability.created,
                                .active,
                                .paused,
                                .archived
                            ], id: \.self) { availability in
                                Text(availability.rawValue).tag(availability)
                            }
                        }
                        Picker("Provider", selection: $providerIdDraft) {
                            Text("Simulated Local").tag("simulated")
                            Text("OpenAI — Sign in with ChatGPT").tag("openai_siwc")
                        }
                        .onChange(of: providerIdDraft) { _, newProvider in
                            let ids = modelsForProvider(newProvider)
                            if !ids.contains(modelPolicyDraft), let first = ids.first {
                                modelPolicyDraft = first
                            }
                        }
                        Picker(providerIdDraft == "openai_siwc" ? "OpenAI Model" : "Simulated Model", selection: $modelPolicyDraft) {
                            ForEach(modelsForProvider(providerIdDraft), id: \.self) { policy in
                                Text(policy).tag(policy)
                            }
                        }
                        if let provider = model.providers.first(where: { $0.id == providerIdDraft }),
                           provider.lowestModelCapEnabled,
                           let capped = provider.cappedModelId {
                            Text("Provider testing cap active: runs will use \(capped) until turned off in Settings.")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                        Picker("Reasoning Effort", selection: $reasoningEffortDraft) {
                            Text("low").tag("low")
                            Text("medium").tag("medium")
                            Text("high").tag("high")
                        }
                        if providerIdDraft != "openai_siwc" {
                            Stepper("Sim Latency: \(latencyMsDraft) ms", value: $latencyMsDraft, in: 0...500, step: 10)
                        }
                        Toggle("Orchestrator", isOn: $isOrchestratorDraft)
                    }

                    Section("SOUL Instructions") {
                        TextEditor(text: $instructionsDraft)
                            .font(.body)
                            .frame(minHeight: 84)
                    }

                    Section("Least-Privilege Capabilities") {
                        ForEach(knownCapabilities, id: \.self) { cap in
                            Toggle(cap, isOn: Binding(
                                get: { capabilitiesDraft.contains(cap) },
                                set: { enabled in
                                    if enabled {
                                        capabilitiesDraft.insert(cap)
                                    } else {
                                        capabilitiesDraft.remove(cap)
                                    }
                                }
                            ))
                        }
                    }

                    Section("Lifecycle & Persistence") {
                        Button("Save Changes") {
                            let policy = AgentInferencePolicy(
                                providerId: providerIdDraft,
                                modelId: modelPolicyDraft,
                                reasoningEffort: reasoningEffortDraft,
                                maxOutputTokens: agent.inferencePolicy.maxOutputTokens,
                                timeoutMs: agent.inferencePolicy.timeoutMs,
                                latencyMs: UInt64(max(0, latencyMsDraft)),
                                maxCallsPerRoot: agent.inferencePolicy.maxCallsPerRoot,
                                maxDelegationDepth: agent.inferencePolicy.maxDelegationDepth,
                                quotaTokens: agent.inferencePolicy.quotaTokens,
                                simulatedMode: agent.inferencePolicy.simulatedMode
                            )
                            Task {
                                _ = await model.updateAgent(
                                    id: agent.id,
                                    expectedRevision: agent.revision,
                                    name: nameDraft,
                                    role: roleDraft,
                                    description: descriptionDraft,
                                    availability: availabilityDraft,
                                    instructions: instructionsDraft,
                                    modelPolicy: modelPolicyDraft,
                                    inferencePolicy: policy,
                                    capabilities: Array(capabilitiesDraft).sorted(),
                                    isOrchestrator: isOrchestratorDraft
                                )
                            }
                        }
                        .disabled(nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        HStack {
                            if agent.availability == .archived {
                                Button("Restore Agent") {
                                    Task {
                                        _ = await model.restoreAgent(id: agent.id, expectedRevision: agent.revision)
                                    }
                                }
                            } else {
                                Button("Archive Agent") {
                                    Task {
                                        _ = await model.archiveAgent(id: agent.id, expectedRevision: agent.revision)
                                    }
                                }
                            }
                            Spacer()
                            Button("Delete Agent", role: .destructive) {
                                isShowingDeleteConfirm = true
                            }
                        }
                    }

                    if !model.selectedAgentRevisions.isEmpty {
                        Section("Configuration Revisions (\(model.selectedAgentRevisions.count))") {
                            ForEach(model.selectedAgentRevisions.reversed().prefix(6)) { rev in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("rev \(rev.revision) · \(rev.availability)")
                                        .font(.caption.weight(.medium))
                                    Text(rev.summary)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .formStyle(.grouped)
                .confirmationDialog(
                    "Delete \(agent.name)?",
                    isPresented: $isShowingDeleteConfirm,
                    titleVisibility: .visible
                ) {
                    Button("Delete (Preserve Audit & Shared Knowledge)", role: .destructive) {
                        Task { _ = await model.deleteAgent(id: agent.id) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This tombstones the agent, removes its graph edges, and preserves shared workspace knowledge and audit/execution history.")
                }
                .onAppear {
                    syncDrafts(from: agent)
                }
                .onChange(of: agent) { _, newValue in
                    if loadedAgentId != newValue.id || !hasUnsavedChanges {
                        syncDrafts(from: newValue)
                    } else if newValue.revision != loadedRevision {
                        hasRemoteUpdateNotice = true
                    }
                }
            } else {
                ContentUnavailableView(
                    "No Agent Selected",
                    systemImage: "person.crop.circle.badge.questionmark",
                    description: Text("Select an agent in Studio or Command to inspect and edit its configuration.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func syncDrafts(from agent: AgentSummary) {
        loadedAgentId = agent.id
        loadedRevision = agent.revision
        hasRemoteUpdateNotice = false
        nameDraft = agent.name
        roleDraft = agent.role
        descriptionDraft = agent.description
        availabilityDraft = agent.availability
        instructionsDraft = agent.instructions
        providerIdDraft = agent.inferencePolicy.providerId.isEmpty ? "simulated" : agent.inferencePolicy.providerId
        let providerModels = modelsForProvider(providerIdDraft)
        modelPolicyDraft = providerModels.contains(agent.modelPolicy) ? agent.modelPolicy : (providerModels.first ?? agent.modelPolicy)
        reasoningEffortDraft = agent.inferencePolicy.reasoningEffort ?? "low"
        latencyMsDraft = Int(agent.inferencePolicy.latencyMs)
        isOrchestratorDraft = agent.isOrchestrator
        capabilitiesDraft = Set(agent.capabilities)
    }

    private func modelsForProvider(_ providerId: String) -> [String] {
        if let desc = model.providers.first(where: { $0.id == providerId }), !desc.models.isEmpty {
            return desc.models.map(\.id)
        }
        if providerId == "openai_siwc" {
            return ["gpt-4.1-mini", "gpt-4.1"]
        }
        return availableModelIds
    }
}
