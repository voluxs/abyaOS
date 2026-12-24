import HarnessContracts
import HarnessIOSCore
import SwiftUI

struct ConversationDetailView: View {
    @Bindable var viewModel: IOSCompanionViewModel
    let conversationId: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var followLatest = true

    private var messages: [ConversationMessage] {
        (viewModel.activeConversation?.messages ?? []).filter {
            $0.conversationId == conversationId && !($0.status == "streaming" && $0.executionId == viewModel.activeStreamingExecutionId)
        }
    }

    var body: some View {
        Group {
            if viewModel.activeConversation?.conversation.id == conversationId && viewModel.selectedConversationId == conversationId {
                conversation
            } else if let error = viewModel.systemErrorMessage {
                Button(error) { Task { await viewModel.refreshAll() } }
            } else {
                ProgressView("Loading conversation")
            }
        }
        .task(id: conversationId) { await viewModel.selectConversation(conversationId) }
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            if viewModel.submission == .pending { ProgressView("Awaiting confirmation") }
            if !viewModel.current || viewModel.submission == .unknown {
                Button("Refresh host status") { Task { await viewModel.reconnectAndRefresh() } }
                    .frame(minHeight: 44)
            }
            if case .accepted(let id) = viewModel.submission,
               let work = viewModel.executions.first(where: { $0.id == id }), work.status != .running {
                Text("Execution · " + work.status.rawValue).font(.footnote)
            }
            if let error = viewModel.sendErrorMessage {
                failedSendBanner(error)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if messages.isEmpty && viewModel.activeStreamingExecutionId == nil {
                            ContentUnavailableView(
                                "Start the Conversation",
                                systemImage: "text.bubble",
                                description: Text(
                                    viewModel.isLiveProviderActive
                                        ? "Send a prompt below to chat live via your MacBook's OpenAI provider."
                                        : "Send a prompt below to test deterministic simulated streaming."
                                )
                            )
                            .padding(.top, 40)
                        }

                        ForEach(messages) { message in
                            messageBubble(message)
                                .id(message.id)
                        }

                        if viewModel.activeStreamingExecutionId != nil {
                            streamingBubble
                                .id("streaming-active")
                        }
                    }
                    .padding()
                }
                .onScrollPhaseChange { _, phase, context in
                    if phase == .interacting || phase == .idle {
                        let geometry = context.geometry
                        followLatest = geometry.visibleRect.maxY + 48 >= geometry.contentSize.height
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .onChange(of: messages.count) { _, _ in
                    scrollToBottom(proxy: proxy)
                }
                .onChange(of: viewModel.streamingDraftText) { _, _ in
                    scrollToBottom(proxy: proxy)
                }
            }
        }
        .navigationTitle(viewModel.activeConversation?.conversation.title ?? "Conversation")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle("Require Approval (Simulated)", isOn: Binding(
                        get: { viewModel.selectedConversationId == conversationId && viewModel.requireApprovalForNextSend },
                        set: { if viewModel.selectedConversationId == conversationId { viewModel.requireApprovalForNextSend = $0 } }
                    ))
                } label: {
                    Image(systemName: viewModel.requireApprovalForNextSend ? "checkmark.shield.fill" : "shield")
                }
                .accessibilityLabel("Message Options")
            }
        }
        .safeAreaInset(edge: .bottom) {
            composerBar
        }

    }

    private func scrollToBottom(proxy: ScrollViewProxy) {
        guard followLatest else { return }
        let targetId = viewModel.activeStreamingExecutionId != nil ? "streaming-active" : messages.last?.id
        guard let targetId else { return }
        if reduceMotion {
            proxy.scrollTo(targetId, anchor: .bottom)
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(targetId, anchor: .bottom)
            }
        }
    }

    private func messageBubble(_ message: ConversationMessage) -> some View {
        let isUser = message.role == "user"
        return HStack {
            if isUser { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(isUser ? "You" : viewModel.agentName(for: message.agentId))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if !isUser && message.isSimulated {
                        Text("Simulated")
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.secondary.opacity(0.15))
                            .clipShape(Capsule())
                    }
                    if message.status != "complete" {
                        Text(message.status.capitalized)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                Text(message.content.isEmpty ? "…" : message.content)
                    .font(.body)
                    .textSelection(.enabled)
                if !isUser && message.estimatedTokens > 0 {
                    Text("~\(message.estimatedTokens) est. tokens")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(12)
            .background(isUser ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            if !isUser { Spacer(minLength: 40) }
        }
        .accessibilityElement(children: .combine)
    }

    private var streamingBubble: some View {
        let displayedExecution = viewModel.activeStreamingExecutionId
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView()
                    .frame(minHeight: 44)
                Text(viewModel.isLiveProviderActive ? "Streaming live response…" : "Streaming simulated response…")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(role: .destructive) {
                    if let id = displayedExecution { Task { await viewModel.cancelExecution(id: id) } }
                } label: {
                    Label("Stop", systemImage: "stop.circle.fill")
                        .font(.caption.weight(.semibold))
                }
                .accessibilityLabel("Cancel active execution")
            }
            if !viewModel.streamingDraftText.isEmpty {
                Text(viewModel.streamingDraftText)
                    .font(.body)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func failedSendBanner(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(error)
                .font(.footnote)
                .foregroundStyle(.red)
            HStack(spacing: 12) {
                if viewModel.lastFailedPrompt != nil {
                    Button("Retry Manually") {
                        Task { if viewModel.selectedConversationId == conversationId { await viewModel.retryLastFailedPrompt() } }
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
                }
                if !viewModel.isSending {
                    Button("Dismiss") {
                        if viewModel.selectedConversationId == conversationId { viewModel.dismissFailedPrompt() }
                    }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.red.opacity(0.08))
    }

    private var composerBar: some View {
        let displayedExecution = viewModel.activeStreamingExecutionId
        return VStack(spacing: 0) {
            Divider()
            HStack(alignment: .bottom, spacing: 8) {
                TextField(
                    "Message \(viewModel.selectedAgent?.name ?? "abya")…",
                    text: Binding(get: {
                        viewModel.selectedConversationId == conversationId ? viewModel.composerText : ""
                    }, set: { viewModel.setDraft($0, in: conversationId) }),
                    axis: .vertical
                )
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...5)
                .disabled(viewModel.isEmergencyStopped || viewModel.isSending)

                if viewModel.activeStreamingExecutionId != nil {
                    Button(role: .destructive) {
                        if let id = displayedExecution { Task { await viewModel.cancelExecution(id: id) } }
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.title2)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Stop streaming")
                } else {
                    Button {
                        Task { await viewModel.sendMessage(in: conversationId) }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .frame(width: 44, height: 44)
                    }
                    .disabled(
                        viewModel.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || viewModel.isSending || !viewModel.current || viewModel.selectedAgent?.availability != .active
                            || viewModel.isEmergencyStopped
                    )
                    .accessibilityLabel("Send message")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }
}
