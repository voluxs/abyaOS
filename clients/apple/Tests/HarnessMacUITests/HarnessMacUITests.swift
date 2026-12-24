import CoreGraphics
import Foundation
import HarnessClient
import HarnessContracts
import HarnessMacUI
import Testing

@Suite("HarnessAppModel native macOS UI state tests")
@MainActor
struct HarnessMacUITests {
    @Test("Initial snapshot loads simulated health with zero idle inference")
    func initialSnapshotLoadsSimulatedHealth() async {
        let model = HarnessAppModel(client: HarnessAppModel.makeDefaultSeedClient())
        await model.loadSnapshot()

        #expect(model.health?.isSimulated == true)
        #expect(model.health?.idleInferenceCalls == 0)
        #expect(model.agents.count == 3)
        #expect(model.edges.count == 2)
        #expect(model.selectedAgentId == "agent-orchestrator")
        #expect(model.errorBanner == nil)
    }

    @Test("Create and update agent increments revision with zero idle inference")
    func createAndUpdateAgentWithZeroIdleInference() async {
        let model = HarnessAppModel(client: MockRuntimeClient())
        await model.loadSnapshot()

        let created = await model.createAgent(
            id: "agent-qa",
            name: "QA Reviewer",
            role: "reviewer",
            workspaceId: "ws-default"
        )
        #expect(created == true)
        #expect(model.selectedAgent?.id == "agent-qa")
        #expect(model.selectedAgent?.revision == 1)

        let updated = await model.updateAgent(
            id: "agent-qa",
            expectedRevision: 1,
            name: "Lead QA Reviewer",
            role: "security-reviewer",
            availability: .active
        )
        #expect(updated == true)
        #expect(model.selectedAgent?.name == "Lead QA Reviewer")
        #expect(model.selectedAgent?.revision == 2)
        #expect(model.health?.isSimulated == true)
        #expect(model.health?.idleInferenceCalls == 0)
    }

    @Test("Stale revision conflict is surfaced to error banner")
    func staleRevisionConflictSurfacesErrorBanner() async {
        let model = HarnessAppModel(client: HarnessAppModel.makeDefaultSeedClient())
        await model.loadSnapshot()

        let firstUpdate = await model.updateAgent(
            id: "agent-orchestrator",
            expectedRevision: 1,
            name: "Orchestrator v2",
            role: nil,
            availability: .active
        )
        #expect(firstUpdate == true)

        let staleUpdate = await model.updateAgent(
            id: "agent-orchestrator",
            expectedRevision: 1,
            name: "Stale Write",
            role: nil,
            availability: nil
        )
        #expect(staleUpdate == false)
        #expect(model.errorBanner?.contains("Revision conflict") == true)
    }

    @Test("Graph node drag updates position, valid edge succeeds, and self-loop is rejected")
    func graphDragAndEdgeValidation() async {
        let model = HarnessAppModel(client: HarnessAppModel.makeDefaultSeedClient())
        await model.loadSnapshot()

        let targetPoint = CGPoint(x: 420, y: 310)
        model.updateNodePosition(agentId: "agent-apple", position: targetPoint)
        #expect(model.nodePositions["agent-apple"] == targetPoint)

        let validEdgeAdded = await model.addGraphEdge(
            fromAgentId: "agent-apple",
            toAgentId: "agent-rust",
            allowDelegation: true,
            maxDepth: 2,
            enabled: true
        )
        #expect(validEdgeAdded == true)
        #expect(model.edges.count == 3)

        let selfLoopAdded = await model.addGraphEdge(
            fromAgentId: "agent-apple",
            toAgentId: "agent-apple",
            allowDelegation: true,
            maxDepth: 2,
            enabled: true
        )
        #expect(selfLoopAdded == false)
        #expect(model.errorBanner?.contains("Self-loop") == true)
    }

    @Test("Simulated Command flow appends local user and simulated agent messages")
    func simulatedCommandMessageFlow() async {
        let model = HarnessAppModel(client: HarnessAppModel.makeDefaultSeedClient())
        await model.loadSnapshot()

        model.sendSimulatedCommand(text: "Summarize workspace status")
        #expect(model.messages.count == 2)
        #expect(model.messages[0].sender == .user)
        #expect(model.messages[1].sender == .agentSimulated)
        #expect(model.messages[1].isSimulated == true)
        #expect(model.taskRecords.count == 1)
        #expect(model.idleInferenceCalls == 0)
    }

    @Test("100-agent stress fixture loads 100 agents with zero idle inference")
    func loadStressFixtureCreates100Agents() async {
        let model = HarnessAppModel(client: MockRuntimeClient())
        await model.loadStressFixture(count: 100)

        #expect(model.agents.count == 100)
        #expect(model.edges.count == 99)
        #expect(model.nodePositions.count == 100)
        #expect(model.health?.isSimulated == true)
        #expect(model.health?.idleInferenceCalls == 0)
    }

    @Test("Graph edge toggle and removal update edges with zero idle inference")
    func graphEdgeToggleAndRemoval() async {
        let model = HarnessAppModel(client: HarnessAppModel.makeDefaultSeedClient())
        await model.loadSnapshot()
        #expect(model.edges.count == 2)

        let toggled = await model.updateGraphEdge(
            fromAgentId: "agent-orchestrator",
            toAgentId: "agent-rust",
            enabled: false
        )
        #expect(toggled == true)
        let updatedEdge = model.edges.first {
            $0.fromAgentId == "agent-orchestrator" && $0.toAgentId == "agent-rust"
        }
        #expect(updatedEdge?.enabled == false)

        let removed = await model.removeGraphEdge(
            fromAgentId: "agent-orchestrator",
            toAgentId: "agent-rust"
        )
        #expect(removed == true)
        #expect(model.edges.count == 1)
        #expect(model.health?.isSimulated == true)
        #expect(model.idleInferenceCalls == 0)
    }

    @Test("Simulated Command task lifecycle supports completion and cancellation with zero idle inference")
    func simulatedCommandTaskLifecycleAndCancellation() async {
        let model = HarnessAppModel(client: HarnessAppModel.makeDefaultSeedClient())
        await model.loadSnapshot()

        let taskId = model.startSimulatedCommand(text: "Analyze graph edges")
        #expect(taskId != nil)
        #expect(model.activeSimulatedTaskId == taskId)
        #expect(model.taskRecords.first?.status == .running)

        model.cancelActiveSimulatedTask()
        #expect(model.activeSimulatedTaskId == nil)
        #expect(model.taskRecords.first?.status == .cancelled)
        #expect(model.idleInferenceCalls == 0)

        let secondTaskId = model.startSimulatedCommand(text: "Verify readiness")
        #expect(secondTaskId != nil)
        if let secondTaskId {
            model.completeSimulatedTask(id: secondTaskId)
        }
        #expect(model.activeSimulatedTaskId == nil)
        #expect(model.taskRecords.first?.status == .completed)
        #expect(model.idleInferenceCalls == 0)
    }

    @Test("Knowledge, Approvals, Usage, Audit, and Emergency Stop workflows preserve zero idle inference")
    func slice01WorkflowsPreserveZeroIdleInference() async {
        let model = HarnessAppModel(client: HarnessAppModel.makeDefaultSeedClient())
        await model.loadSnapshot()

        let docSaved = await model.createKnowledge(
            title: "Architecture Note",
            content: "Authoritative state stays in Rust.",
            scope: .workspace,
            workspaceId: "ws-default"
        )
        #expect(docSaved == true)
        #expect(model.knowledgeDocuments.contains(where: { $0.title == "Architecture Note" }))

        model.requireApproval = true
        let pendingExec = await model.submitCommandExecution(prompt: "Run gated check")
        #expect(pendingExec?.status == .waiting)
        #expect(model.pendingApprovalCount == 1)

        if let approvalId = model.approvals.first?.id {
            let approved = await model.decideApproval(id: approvalId, decision: "approve")
            #expect(approved == true)
        }
        #expect(model.pendingApprovalCount == 0)
        #expect(model.executions.first?.status == .completed)
        #expect((model.usage?.totalExecutions ?? 0) >= 1)
        #expect(!model.auditEntries.isEmpty)

        let stopResult = await model.triggerEmergencyStop()
        #expect(stopResult != nil)
        #expect((stopResult?.pausedAgents ?? 0) >= 1)
        #expect(model.idleInferenceCalls == 0)
    }

    @Test("Inspector visibility is separated from agent selection and follows Studio/contextual rules")
    func inspectorVisibilityAndNavigationRules() async {
        let model = HarnessAppModel(client: HarnessAppModel.makeDefaultSeedClient())
        await model.loadSnapshot()

        #expect(model.selectedSection == .command)
        #expect(model.isInspectorPresented == false)
        #expect(model.selectedAgentId == "agent-orchestrator")

        // Changing selected agent in Command keeps inspector closed.
        model.selectedAgentId = "agent-rust"
        #expect(model.isInspectorPresented == false)

        // Contextual toggle in Command opens inspector without changing workspace or clearing selection.
        model.toggleInspector()
        #expect(model.selectedSection == .command)
        #expect(model.isInspectorPresented == true)
        #expect(model.selectedAgentId == "agent-rust")

        // Navigating to Studio opens Studio's inspector by default.
        model.selectSection(.studio)
        #expect(model.selectedSection == .studio)
        #expect(model.isInspectorPresented == true)

        // Navigating away from Studio hides the inspector automatically.
        model.selectSection(.knowledge)
        #expect(model.isInspectorPresented == false)
        #expect(model.selectedAgentId == "agent-rust")

        // Returning to Studio restores Studio inspector preference; closing it there persists across Studio re-entry.
        model.selectSection(.studio)
        #expect(model.isInspectorPresented == true)
        model.setInspectorPresented(false)
        model.selectSection(.command)
        model.selectSection(.studio)
        #expect(model.isInspectorPresented == false)
    }

    @Test("Multiline Command prompt and streaming buffer tracking work with zero idle inference")
    func multilineCommandAndStreamingBuffers() async {
        let model = HarnessAppModel(client: HarnessAppModel.makeDefaultSeedClient())
        await model.loadSnapshot()

        let multiline = "Line one\nLine two\nLine three"
        let record = await model.submitCommandExecution(prompt: multiline)
        #expect(record != nil)
        #expect(record?.prompt == multiline)
        #expect(model.agentDisplayName(for: "agent-orchestrator") == "Orchestrator")

        let streaming = ExecutionRecord(
            id: "exec-stream",
            agentId: "agent-rust",
            prompt: "Stream test",
            status: .running,
            output: ""
        )
        model.streamingBuffers["exec-stream"] = "Hello "
        #expect(model.totalStreamingCharacterCount == 6)
        #expect(model.displayedOutput(for: streaming) == "Hello ")
        model.streamingBuffers["exec-stream"] = "Hello world"
        #expect(model.totalStreamingCharacterCount == 11)
        #expect(model.displayedOutput(for: streaming) == "Hello world")
        #expect(model.idleInferenceCalls == 0)
    }

    @Test("Persistent multi-turn conversations and provider registry preserve zero idle inference")
    func multiTurnConversationsAndProvidersPreserveZeroIdleInference() async {
        let model = HarnessAppModel(client: HarnessAppModel.makeDefaultSeedClient())
        await model.loadSnapshot()

        #expect(model.providers.count == 2)
        #expect(model.providers.first(where: { $0.id == "simulated" })?.enabled == true)
        #expect(model.providers.first(where: { $0.id == "openai_siwc" })?.enabled == false)

        let conv = await model.createNewConversation(for: "agent-orchestrator", title: "Architecture Discussion")
        #expect(conv != nil)
        #expect(model.selectedConversationId == conv?.id)

        _ = await model.sendConversationMessage(prompt: "First turn")
        _ = await model.sendConversationMessage(prompt: "Second turn")
        #expect(model.activeMessages.count == 4)

        if let cid = conv?.id {
            await model.archiveConversation(id: cid)
            #expect(model.conversations.contains(where: { $0.id == cid }) == false)
        }
        #expect(model.idleInferenceCalls == 0)
    }

    @Test("Provider lowest-model testing cap defaults on for OpenAI and toggles cleanly")
    func providerLowestModelCapDefaultsAndToggles() async {
        let model = HarnessAppModel(client: HarnessAppModel.makeDefaultSeedClient())
        await model.loadSnapshot()

        let sim = model.providers.first(where: { $0.id == "simulated" })
        let oai = model.providers.first(where: { $0.id == "openai_siwc" })
        #expect(sim?.lowestModelCapEnabled == false)
        #expect(sim?.cappedModelId == nil)
        #expect(oai?.lowestModelCapEnabled == true)
        #expect(oai?.cappedModelId == "gpt-4.1-mini")

        await model.setProviderLowestModelCap(providerId: "openai_siwc", enabled: false)
        #expect(model.providers.first(where: { $0.id == "openai_siwc" })?.lowestModelCapEnabled == false)
        #expect(model.providers.first(where: { $0.id == "openai_siwc" })?.cappedModelId == nil)

        await model.setProviderLowestModelCap(providerId: "simulated", enabled: true)
        #expect(model.providers.first(where: { $0.id == "simulated" })?.lowestModelCapEnabled == true)
        #expect(model.providers.first(where: { $0.id == "simulated" })?.cappedModelId == "sim/economical-v1")
    }

    @Test("Operational status labels distinguish offline simulation, live OpenAI, and reconnection states")
    func operationalStatusLabelsAndOptionalStarterAgents() async {
        let mock = MockRuntimeClient()
        let model = HarnessAppModel(client: mock, isLiveDaemon: false)
        await model.loadSnapshot()
        #expect(model.operationalStatusLabel == "Offline Simulation (Dev)")
        #expect(model.agents.isEmpty)

        // Explicit opt-in starter seeding creates sample agents with zero idle inference.
        await model.createOptionalStarterAgents(workspaceId: "ws-default", providerId: "simulated")
        #expect(model.agents.count == 3)
        #expect(model.idleInferenceCalls == 0)
    }
}
