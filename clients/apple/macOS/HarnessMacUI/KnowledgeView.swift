import HarnessContracts
import SwiftUI

public struct KnowledgeView: View {
    @Bindable var model: HarnessAppModel
    @State private var searchText: String = ""
    @State private var isShowingAddSheet = false

    public init(model: HarnessAppModel) {
        self.model = model
    }

    private var filteredDocuments: [KnowledgeDocument] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return model.knowledgeDocuments }
        return model.knowledgeDocuments.filter {
            $0.title.lowercased().contains(q) || $0.content.lowercased().contains(q)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Search knowledge...", text: $searchText)
                    .textFieldStyle(.roundedBorder)

                Button {
                    isShowingAddSheet = true
                } label: {
                    Label("Add Document", systemImage: "plus")
                }
            }
            .padding(10)
            .background(.bar)

            Divider()

            if filteredDocuments.isEmpty {
                ContentUnavailableView(
                    "No Knowledge Documents",
                    systemImage: "books.vertical",
                    description: Text("Ingest scoped Markdown documents for global, workspace, or agent context.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredDocuments) { doc in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(doc.title)
                                .font(.headline)
                            Spacer()
                            Text(doc.scope.rawValue)
                                .font(.caption)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                            Text("rev \(doc.revision) · \(doc.sourceAuthority.rawValue)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Button("Delete", role: .destructive) {
                                Task { _ = await model.deleteKnowledge(id: doc.id) }
                            }
                            .buttonStyle(.borderless)
                            .font(.caption2)
                        }
                        Text(doc.content)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .sheet(isPresented: $isShowingAddSheet) {
            AddKnowledgeSheet(model: model, isPresented: $isShowingAddSheet)
        }
    }
}

private struct AddKnowledgeSheet: View {
    @Bindable var model: HarnessAppModel
    @Binding var isPresented: Bool
    @State private var useAsMemory = false

    @State private var title: String = ""
    @State private var content: String = ""
    @State private var scope: KnowledgeScope = .workspace
    @State private var workspaceId: String = "ws-default"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Scoped Knowledge Document")
                .font(.headline)

            Form {
                TextField("Title", text: $title)
                Picker("Scope", selection: $scope) {
                    ForEach(KnowledgeScope.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                if scope == .workspace {
                    TextField("Workspace ID", text: $workspaceId)
                }
                if scope == .agent { Text("Agent: " + (model.selectedAgentId ?? "Choose in Studio")) }
                if scope != .global {
                    Toggle("Remember for future replies", isOn: $useAsMemory)
                    if useAsMemory {
                        Text("This fact can be sent to the agent’s provider and shown during approved iPhone sharing. Limit 1,024 bytes.")
                            .font(.caption)
                    }
                }
                TextEditor(text: $content)
                    .frame(minHeight: 120)
            }
            .formStyle(.grouped)
            .onChange(of: scope) { _, _ in useAsMemory = false }

            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task {
                        let ok = await model.createKnowledge(
                            title: title,
                            content: content,
                            scope: scope,
                            workspaceId: scope == .workspace ? workspaceId : nil,
                            agentId: scope == .agent ? model.selectedAgentId : nil,
                            sourceAuthority: .owner,
                            useAsMemory: useAsMemory && scope != .global
                        )
                        if ok { isPresented = false }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          (useAsMemory && (title.utf8.count > 128 || content.utf8.count > 1024 ||
                           content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                           (scope == .agent && model.selectedAgentId == nil))))
            }
        }
        .padding()
        .frame(width: 460)
    }
}
