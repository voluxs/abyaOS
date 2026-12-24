import HarnessContracts
import HarnessIOSCore
import SwiftUI

struct CommandTabView: View {
    @Bindable var viewModel: IOSCompanionViewModel
    @State private var query = ""

    private var results: [ConversationRecord] {
        viewModel.filteredConversations.filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
                || $0.lastMessagePreview.localizedCaseInsensitiveContains(query)
        }
    }

    private var currentMode: IOSRuntimeMode? {
        if case .ready(let mode) = viewModel.lifecycle.state { return mode }
        return nil
    }

    var body: some View {
        NavigationStack(path: $viewModel.commandPath) {
            VStack(spacing: 0) {
                SimulationModeBanner(mode: currentMode, isEmergencyStopped: viewModel.isEmergencyStopped)

                if let notice = viewModel.interruptionNotice {
                    HStack(spacing: 8) {
                        Image(systemName: "wifi.exclamationmark")
                            .foregroundStyle(.orange)
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.orange.opacity(0.12))
                }

                if let error = viewModel.systemErrorMessage {
                    Button(error) { Task { await viewModel.refreshAll() } }
                }
                if viewModel.selectedAgent == nil { Text("Choose an agent to start") }
                agentSelectorBar

                Divider()

                if viewModel.filteredConversations.isEmpty {
                    ContentUnavailableView {
                        Label("No Conversations", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        if let agent = viewModel.selectedAgent {
                            Text("Start a simulated conversation with \(agent.name).")
                        } else {
                            Text("Select an agent to begin.")
                        }
                    } actions: {
                        Button {
                            Task {
                                await viewModel.startChat()
                            }
                        } label: {
                            Label("New Conversation", systemImage: "square.and.pencil")
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(viewModel.selectedAgent?.availability != .active || !viewModel.current || viewModel.isEmergencyStopped)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(results) { conversation in
                            NavigationLink(value: conversation.id) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(conversation.title)
                                            .font(.headline)
                                            .lineLimit(1)
                                        Spacer()
                                        Text("\(conversation.messageCount)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    if !conversation.lastMessagePreview.isEmpty {
                                        Text(conversation.lastMessagePreview)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    Task { await viewModel.archiveConversation(conversation.id) }
                                } label: {
                                    Label("Archive", systemImage: "archivebox")
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .refreshable {
                        await viewModel.refreshAll()
                    }
                }
            }
            .navigationTitle("Command")
            .searchable(text: $query, prompt: "Titles and latest previews")
            .task(id: viewModel.current) { await viewModel.openCommand() }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task {
                            await viewModel.startChat()
                        }
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("New Conversation")
                    .disabled(viewModel.selectedAgent?.availability != .active || !viewModel.current || viewModel.isEmergencyStopped)
                }
            }
            .navigationDestination(for: String.self) { conversationId in
                ConversationDetailView(viewModel: viewModel, conversationId: conversationId)
            }
        }
    }

    private var agentSelectorBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(viewModel.agents, id: \.id) { agent in
                    let isSelected = viewModel.selectedAgent?.id == agent.id
                    Button {
                        Task { await viewModel.selectAgent(agent.id) }
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(agent.availability == .active ? Color.green : Color.secondary)
                                .frame(width: 8, height: 8)
                            Text(agent.isOrchestrator ? agent.name + " · Administrator" : agent.name)
                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            if agent.isOrchestrator {
                                Image(systemName: "arrow.triangle.branch")
                                    .font(.caption2)
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(isSelected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(agent.name), \(agent.availability.rawValue)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }
}
