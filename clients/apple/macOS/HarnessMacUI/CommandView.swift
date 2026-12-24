import HarnessContracts
import SwiftUI

public struct CommandView: View {
    @Bindable var model: HarnessAppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var draftMessage: String = ""
    @State private var isShowingOptions: Bool = false
    @State private var isPinnedToBottom: Bool = true

    public init(model: HarnessAppModel) {
        self.model = model
    }

    private var agentConversations: [ConversationRecord] {
        guard let selectedId = model.selectedAgentId else { return model.conversations }
        return model.conversations.filter { $0.agentId == selectedId }
    }

    private var activeConversation: ConversationRecord? {
        guard let cid = model.selectedConversationId else { return nil }
        return model.conversations.first { $0.id == cid }
    }

    private var chronologicalExecutions: [ExecutionRecord] {
        if let cid = model.selectedConversationId {
            let linked = model.executions.filter { $0.conversationId == cid }
            return Array(linked.reversed())
        }
        guard let selectedId = model.selectedAgentId else {
            return Array(model.executions.reversed())
        }
        let ownRootIds = Set(
            model.executions
                .filter { $0.agentId == selectedId && $0.parentExecutionId == nil }
                .map(\.rootExecutionId)
        )
        let filtered = model.executions.filter {
            $0.agentId == selectedId
                || $0.delegatedTo == selectedId
                || ownRootIds.contains($0.rootExecutionId)
        }
        return Array(filtered.reversed())
    }

    private var canSend: Bool {
        !draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && model.selectedAgent != nil
            && !model.isEmergencyStopped
    }

    private var hasNonDefaultSimulationOptions: Bool {
        model.routeViaOrchestrator || model.requireApproval || model.simulateBehavior != "normal"
    }

    public var body: some View {
        VStack(spacing: 0) {
            if model.isEmergencyStopped {
                emergencyStopBanner
                Divider()
            }

            conversationHeader
            Divider()
            conversationBody
            Divider()
            bottomComposer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emergencyStopBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.fill")
                .foregroundStyle(.red)
            Text("Emergency Stop Active — new task admission is blocked.")
                .font(.callout.weight(.medium))
            Spacer()
            Button("Resume Runtime") {
                Task { await model.clearEmergencyStop() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial)
    }

    private var conversationHeader: some View {
        HStack(spacing: 10) {
            Menu {
                if model.agents.isEmpty {
                    Text("No agents available")
                } else {
                    ForEach(model.agents, id: \.id) { agent in
                        Button {
                            model.selectedAgentId = agent.id
                            let matching = model.conversations.first(where: { $0.agentId == agent.id })?.id
                            Task { await model.selectConversation(matching) }
                        } label: {
                            HStack {
                                Text("\(agent.name) (\(agent.role.isEmpty ? "agent" : agent.role))")
                                if agent.id == model.selectedAgentId {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            } label: {
                if let agent = model.selectedAgent {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(statusColor(for: agent.availability))
                            .frame(width: 8, height: 8)
                        Image(systemName: agent.isOrchestrator ? "crown.fill" : "cpu")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(agent.name)
                                    .font(.headline)
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text("\(agent.role.isEmpty ? "Agent" : agent.role) · \(agent.modelPolicy)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "person.crop.circle.badge.questionmark")
                            .foregroundStyle(.secondary)
                        Text("No Agent Selected")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(model.agents.isEmpty)
            .accessibilityLabel(selectedAgentAccessibilityLabel)

            if let agent = model.selectedAgent {
                Menu {
                    Button {
                        Task { _ = await model.createNewConversation(for: agent.id) }
                    } label: {
                        Label("New Conversation", systemImage: "square.and.pencil")
                    }
                    if !agentConversations.isEmpty {
                        Divider()
                        ForEach(agentConversations) { conv in
                            Button {
                                Task { await model.selectConversation(conv.id) }
                            } label: {
                                HStack {
                                    Text(conv.title)
                                    if conv.id == model.selectedConversationId {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                    if let current = activeConversation {
                        Divider()
                        Button("Archive Current") {
                            Task { await model.archiveConversation(id: current.id) }
                        }
                        Button("Delete Current", role: .destructive) {
                            Task { await model.deleteConversation(id: current.id) }
                        }
                    }
                } label: {
                    Label(
                        activeConversation?.title ?? "New Thread",
                        systemImage: "text.bubble"
                    )
                    .lineLimit(1)
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
                .frame(maxWidth: 200)
                .help("Switch, create, archive, or delete persistent conversations")

                Button {
                    model.toggleInspector()
                } label: {
                    Label("Inspect", systemImage: "info.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Inspect \(agent.name) configuration")
            }

            Spacer(minLength: 8)

            if model.routeViaOrchestrator {
                headerChip("Orchestrator")
            }
            if model.requireApproval {
                headerChip("Approval")
            }
            if model.simulateBehavior != "normal" {
                headerChip("Sim: \(model.simulateBehavior)")
            }

            if model.isLiveDaemon, let agent = model.selectedAgent {
                let isLiveOpenAI = agent.inferencePolicy.providerId == "openai_siwc"
                let liveReady = model.isLiveOpenAIReady
                if liveReady && !isLiveOpenAI && !model.openAIModels.isEmpty {
                    Button("Switch to OpenAI") {
                        Task {
                            await model.refreshOpenAIModels()
                            if let targetModel = model.openAIModels.first?.id {
                                _ = await model.setAgentProviderAndModel(
                                    agentId: agent.id,
                                    providerId: "openai_siwc",
                                    modelId: targetModel
                                )
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .help("Switch \(agent.name) from Simulated Local to verified OpenAI — Sign in with ChatGPT")
                }

                Menu {
                    if liveReady {
                        Section("OpenAI — Sign in with ChatGPT (Verified)") {
                            if model.openAIModels.isEmpty {
                                Text("No verified models loaded yet")
                            } else {
                                ForEach(model.openAIModels) { desc in
                                    Button {
                                        Task {
                                            _ = await model.setAgentProviderAndModel(
                                                agentId: agent.id,
                                                providerId: "openai_siwc",
                                                modelId: desc.id
                                            )
                                        }
                                    } label: {
                                        HStack {
                                            Text(desc.displayName.isEmpty ? desc.id : desc.displayName)
                                            if isLiveOpenAI && agent.modelPolicy == desc.id {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            }
                            Button("Refresh OpenAI Models") {
                                Task { await model.refreshOpenAIModels() }
                            }
                        }
                    } else {
                        Text("OpenAI not verified — connect in Settings")
                    }

                    Divider()

                    Section("Simulated Local (Dev Fixture)") {
                        ForEach(["sim/economical-v1", "sim/general-v1", "sim/advanced-v1"], id: \.self) { simId in
                            Button {
                                Task {
                                    _ = await model.setAgentProviderAndModel(
                                        agentId: agent.id,
                                        providerId: "simulated",
                                        modelId: simId
                                    )
                                }
                            } label: {
                                HStack {
                                    Text(simId)
                                    if !isLiveOpenAI && agent.modelPolicy == simId {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    let nextLabel = isLiveOpenAI
                        ? (liveReady ? "Next: OpenAI Live · \(agent.modelPolicy)" : "Next: OpenAI Disconnected · \(agent.modelPolicy)")
                        : "Next: Simulated · \(agent.modelPolicy)"
                    Text(nextLabel)
                        .font(.caption)
                        .foregroundStyle(isLiveOpenAI && liveReady ? Color.green : Color.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.quaternary.opacity(0.6), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Selected provider for next request to \(agent.name). Changing this does not relabel past turns.")
            } else {
                Text("Offline Simulation")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary.opacity(0.6), in: Capsule())
                    .help("Offline Development Simulation (Not Live AI)")
            }

            Button {
                isShowingOptions.toggle()
            } label: {
                Label("Options", systemImage: "slider.horizontal.3")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(hasNonDefaultSimulationOptions ? .accentColor : nil)
            .help("Simulation & execution options")
            .accessibilityLabel("Simulation & execution options")
            .popover(isPresented: $isShowingOptions, arrowEdge: .bottom) {
                simulationOptionsPopover
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var simulationOptionsPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Execution & Simulation Options")
                .font(.headline)

            Toggle("Route via Orchestrator", isOn: $model.routeViaOrchestrator)
                .toggleStyle(.checkbox)

            Toggle("Require Owner Approval", isOn: $model.requireApproval)
                .toggleStyle(.checkbox)

            Picker("Simulated Behavior", selection: $model.simulateBehavior) {
                Text("Normal").tag("normal")
                Text("Fail").tag("fail")
                Text("Rate Limit").tag("rate_limit")
                Text("Malformed Stream").tag("malformed_stream")
            }

            Text("Deterministic simulated fixtures for testing. No live AI provider is called.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 280)
    }

    @ViewBuilder
    private var conversationBody: some View {
        if chronologicalExecutions.isEmpty {
            ContentUnavailableView(
                model.selectedAgent.map { "Conversation with \($0.name)" } ?? "Command Conversation",
                systemImage: "bubble.left.and.bubble.right",
                description: Text(
                    model.selectedAgent?.inferencePolicy.providerId == "openai_siwc"
                        ? "Send a message below to stream a live OpenAI response via Sign in with ChatGPT (Responses API)."
                        : "Send a message below to stream a deterministic simulated response from the Rust runtime. No live AI provider is called."
                )
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            ForEach(chronologicalExecutions) { record in
                                conversationTurn(for: record)
                                    .id(record.id)
                            }

                            Color.clear
                                .frame(height: 1)
                                .id("conversation-bottom")
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onScrollGeometryChange(for: Bool.self) { geo in
                        let maxY = max(0, geo.contentSize.height - geo.containerSize.height)
                        return maxY <= 24 || geo.contentOffset.y >= maxY - 40
                    } action: { _, nearBottom in
                        isPinnedToBottom = nearBottom
                    }
                    .onAppear {
                        isPinnedToBottom = true
                        scrollToBottom(proxy: proxy, animated: false)
                    }
                    .task(id: chronologicalExecutions.count) {
                        await Task.yield()
                        if isPinnedToBottom {
                            scrollToBottom(proxy: proxy, animated: false)
                        }
                    }
                    .onChange(of: chronologicalExecutions.count) { _, _ in
                        if isPinnedToBottom {
                            scrollToBottom(proxy: proxy, animated: !reduceMotion)
                        }
                    }
                    .onChange(of: model.totalStreamingCharacterCount) { _, _ in
                        if isPinnedToBottom {
                            scrollToBottom(proxy: proxy, animated: false)
                        }
                    }
                    .onChange(of: model.selectedAgentId) { _, _ in
                        isPinnedToBottom = true
                        scrollToBottom(proxy: proxy, animated: false)
                    }
                    .onChange(of: model.selectedConversationId) { _, _ in
                        isPinnedToBottom = true
                        scrollToBottom(proxy: proxy, animated: false)
                    }

                    if !isPinnedToBottom {
                        Button {
                            isPinnedToBottom = true
                            scrollToBottom(proxy: proxy, animated: !reduceMotion)
                        } label: {
                            Label("Jump to Latest", systemImage: "arrow.down")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .padding(14)
                    }
                }
            }
        }
    }

    private func conversationTurn(for record: ExecutionRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if record.parentExecutionId == nil {
                HStack {
                    Spacer(minLength: 48)
                    Text(record.prompt)
                        .font(.body)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            Color.accentColor.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: record.parentExecutionId != nil ? "arrow.turn.down.right" : "cpu")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text(model.agentDisplayName(for: record.agentId))
                        .font(.subheadline.weight(.semibold))

                    Text(record.modelId)
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Text(record.isSimulated ? "Simulated" : "Live OpenAI")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(record.isSimulated ? Color.secondary : Color.green)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .help(
                            record.isSimulated
                                ? "Recorded provider for this turn: Simulated local fixture (\(record.providerId))"
                                : "Recorded provider for this turn: Live provider (\(record.providerId))"
                        )

                    if let to = record.delegatedTo {
                        Label("Delegated → \(model.agentDisplayName(for: to))", systemImage: "arrow.triangle.branch")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    } else if record.parentExecutionId != nil {
                        Text("Sub-task · depth \(record.depth)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }

                    Spacer()

                    statusBadge(for: record)

                    if record.status == .queued || record.status == .running || record.status == .waiting {
                        Button("Cancel", role: .destructive) {
                            Task { _ = await model.cancelExecution(id: record.id) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                let rendered = model.displayedOutput(for: record)
                if !rendered.isEmpty {
                    Text(rendered)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if record.status == .running || record.status == .queued {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        let isLiveOpenAI = !record.isSimulated
                        Text(
                            record.status == .queued
                                ? "Queued in Rust runtime…"
                                : (isLiveOpenAI ? "Streaming live OpenAI response…" : "Streaming simulated response…")
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                }

                if record.status == .waiting {
                    if let rStatus = record.routingStatus,
                       rStatus == "ambiguous_no_match" || rStatus == "ambiguous_multiple" {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.triangle.branch")
                                    .foregroundStyle(.orange)
                                Text(
                                    rStatus == "ambiguous_multiple"
                                        ? "Multiple specialists match — no child dispatched. Select a specialist:"
                                        : "No unique specialist matched — no child dispatched. Select a specialist:"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            if !record.delegationCandidates.isEmpty {
                                HStack(spacing: 6) {
                                    ForEach(record.delegationCandidates, id: \.self) { candidateId in
                                        Button(model.agentDisplayName(for: candidateId)) {
                                            model.selectedAgentId = candidateId
                                            model.routeViaOrchestrator = false
                                            Task { _ = await model.sendConversationMessage(prompt: record.prompt) }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                        .padding(8)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        HStack(spacing: 8) {
                            Image(systemName: "hand.raised.fill")
                                .foregroundStyle(.orange)
                            Text("Waiting for owner approval before continuing.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Open Approvals") {
                                model.selectSection(.approvals)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(8)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }

                if record.uncertainExternalEffect {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("External side-effect state uncertain after cancellation or restart.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                if let errMsg = record.errorMessage {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.octagon.fill")
                            .foregroundStyle(.red)
                        Text("Error (\(record.errorCode ?? "error")): \(errMsg)")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                        Spacer()
                        Button("Retry") {
                            isPinnedToBottom = true
                            Task { _ = await model.sendConversationMessage(prompt: record.prompt) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                HStack(spacing: 8) {
                    if !record.retrievedKnowledgeIds.isEmpty {
                        Text("Context: \(record.retrievedKnowledgeIds.joined(separator: ", "))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if record.inputTokens != nil || record.outputTokens != nil {
                        let inStr = record.inputTokens.map(String.init) ?? "?"
                        let outStr = record.outputTokens.map(String.init) ?? "?"
                        Text("\(record.id) · \(inStr) in / \(outStr) out tok (\(record.usageQuality.rawValue))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    } else if record.usageQuality.rawValue == "unknown" {
                        Text("\(record.id) · usage unknown")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    } else {
                        Text("\(record.id) · \(record.estimatedTokens) est. tok (\(record.usageQuality.rawValue))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder
    private func statusBadge(for record: ExecutionRecord) -> some View {
        switch record.status {
        case .running:
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
                Text("Streaming")
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
        case .waiting:
            let isClarification = record.routingStatus == "ambiguous_no_match"
                || record.routingStatus == "ambiguous_multiple"
            Text(isClarification ? "Select Specialist" : "Waiting Approval")
                .font(.caption.weight(.medium))
                .foregroundStyle(.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.14), in: Capsule())
        case .failed:
            Text("Failed")
                .font(.caption.weight(.medium))
                .foregroundStyle(.red)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.red.opacity(0.14), in: Capsule())
        case .cancelled:
            Text("Cancelled")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
        case .queued:
            Text("Queued")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
        case .completed:
            Text("Completed")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
        }
    }

    private var bottomComposer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(
                model.selectedAgent.map { "Message \($0.name)..." } ?? "Select an agent to message...",
                text: $draftMessage,
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .lineLimit(1...6)
            .disabled(model.selectedAgent == nil || model.isEmergencyStopped)
            .onKeyPress(keys: [.return], phases: .down) { press in
                if press.modifiers.contains(.shift) {
                    draftMessage.append("\n")
                    return .handled
                }
                return .ignored
            }
            .onSubmit {
                submitDraftIfReady()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
            )
            .help("Return to send · Shift+Return or Option+Return for a new line")

            Button {
                submitDraftIfReady()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canSend)
            .accessibilityLabel("Send Message")
            .help("Send message (Return or ⌘Return)")
            .padding(.bottom, 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func headerChip(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.14), in: Capsule())
    }

    private var selectedAgentAccessibilityLabel: String {
        guard let agent = model.selectedAgent else { return "No Agent Selected" }
        return "Selected agent \(agent.name), role \(agent.role), model \(agent.modelPolicy), status \(agent.availability.rawValue)"
    }

    private func statusColor(for availability: AgentAvailability) -> Color {
        switch availability {
        case .active: .green
        case .created: .blue
        case .paused: .orange
        case .archived, .deleted: .secondary
        }
    }

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo("conversation-bottom", anchor: .bottom)
            }
        } else {
            proxy.scrollTo("conversation-bottom", anchor: .bottom)
        }
    }

    private func submitDraftIfReady() {
        let trimmed = draftMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, model.selectedAgent != nil, !model.isEmergencyStopped else { return }
        draftMessage = ""
        isPinnedToBottom = true
        Task {
            _ = await model.sendConversationMessage(prompt: trimmed)
        }
    }
}
