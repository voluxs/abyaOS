import Foundation
import Testing
import HarnessContracts
import HarnessClient

@Suite("HarnessContracts JSON snake_case parity")
struct HarnessContractsTests {
    @Test("RuntimeHealth encodes and decodes exact snake_case fields")
    func runtimeHealthJSONParity() throws {
        let json = """
        {
          "contract_version": "agents/v1-draft",
          "status": "ok",
          "runtime_version": "0.1.0-mock",
          "is_simulated": true,
          "idle_inference_calls": 0
        }
        """
        let decoded = try JSONDecoder().decode(RuntimeHealth.self, from: Data(json.utf8))
        #expect(decoded.contractVersion == ContractVersion.v1Draft)
        #expect(decoded.status == .ok)
        #expect(decoded.runtimeVersion == "0.1.0-mock")
        #expect(decoded.isSimulated == true)
        #expect(decoded.idleInferenceCalls == 0)

        let encoded = try JSONEncoder().encode(decoded)
        let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        #expect(object?["contract_version"] as? String == "agents/v1-draft")
        #expect(object?["status"] as? String == "ok")
        #expect(object?["runtime_version"] as? String == "0.1.0-mock")
        #expect(object?["is_simulated"] as? Bool == true)
        #expect(object?["idle_inference_calls"] as? UInt64 == 0)
    }

    @Test("AgentSummary encodes and decodes exact snake_case fields")
    func agentSummaryJSONParity() throws {
        let json = """
        {
          "id": "agent-1",
          "name": "Planner",
          "role": "coordinator",
          "workspace_id": "ws-default",
          "availability": "active",
          "revision": 3
        }
        """
        let decoded = try JSONDecoder().decode(AgentSummary.self, from: Data(json.utf8))
        #expect(decoded == AgentSummary(
            id: "agent-1",
            name: "Planner",
            role: "coordinator",
            workspaceId: "ws-default",
            availability: .active,
            revision: 3
        ))

        let encoded = try JSONEncoder().encode(decoded)
        let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        #expect(object?["workspace_id"] as? String == "ws-default")
        #expect(object?["availability"] as? String == "active")
        #expect(object?["revision"] as? UInt64 == 3)
    }

    @Test("ExecutionStatus round-trips all canonical wire values")
    func executionStatusJSONParity() throws {
        let cases: [(ExecutionStatus, String)] = [
            (.queued, "\"queued\""),
            (.running, "\"running\""),
            (.waiting, "\"waiting\""),
            (.completed, "\"completed\""),
            (.failed, "\"failed\""),
            (.cancelled, "\"cancelled\"")
        ]
        for (status, expectedJSON) in cases {
            let encoded = try JSONEncoder().encode(status)
            #expect(String(decoding: encoded, as: UTF8.self) == expectedJSON)
            let decoded = try JSONDecoder().decode(ExecutionStatus.self, from: encoded)
            #expect(decoded == status)
        }
    }

    @Test("GraphEdge encodes and decodes exact snake_case fields")
    func graphEdgeJSONParity() throws {
        let json = """
        {
          "from_agent_id": "agent-a",
          "to_agent_id": "agent-b",
          "allow_delegation": true,
          "max_depth": 2,
          "enabled": true
        }
        """
        let decoded = try JSONDecoder().decode(GraphEdge.self, from: Data(json.utf8))
        #expect(decoded == GraphEdge(
            fromAgentId: "agent-a",
            toAgentId: "agent-b",
            allowDelegation: true,
            maxDepth: 2,
            enabled: true
        ))

        let encoded = try JSONEncoder().encode(decoded)
        let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        #expect(object?["from_agent_id"] as? String == "agent-a")
        #expect(object?["to_agent_id"] as? String == "agent-b")
        #expect(object?["allow_delegation"] as? Bool == true)
        #expect(object?["max_depth"] as? UInt32 == 2)
        #expect(object?["enabled"] as? Bool == true)
    }

    @Test("ErrorEnvelope encodes and decodes exact wire fields")
    func errorEnvelopeJSONParity() throws {
        let json = """
        {
          "code": "revision_conflict",
          "message": "Agent revision mismatch",
          "retryable": true
        }
        """
        let decoded = try JSONDecoder().decode(ErrorEnvelope.self, from: Data(json.utf8))
        #expect(decoded == ErrorEnvelope(
            code: "revision_conflict",
            message: "Agent revision mismatch",
            retryable: true
        ))

        let encoded = try JSONEncoder().encode(decoded)
        let roundTripped = try JSONDecoder().decode(ErrorEnvelope.self, from: encoded)
        #expect(roundTripped == decoded)
    }

    @Test("Legacy 6-field AgentSummary JSON decodes with additive defaults")
    func legacyAgentSummaryDecodesWithDefaults() throws {
        let legacyJSON = """
        {
          "id": "agent-legacy",
          "name": "Legacy",
          "role": "worker",
          "workspace_id": "ws-1",
          "availability": "created",
          "revision": 1
        }
        """
        let decoded = try JSONDecoder().decode(AgentSummary.self, from: Data(legacyJSON.utf8))
        #expect(decoded.instructions == "")
        #expect(decoded.modelPolicy == "mock/economical")
        #expect(decoded.capabilities.isEmpty)
        #expect(decoded.isOrchestrator == false)
    }

    @Test("SLICE-01 contract types round-trip exact snake_case JSON")
    func slice01ContractTypesRoundTrip() throws {
        let doc = KnowledgeDocument(
            id: "know-1",
            title: "Runbook",
            content: "# Runbook",
            scope: .workspace,
            workspaceId: "ws-1",
            agentId: nil,
            sourceAuthority: .owner,
            createdAtMs: 1234
        )
        let docDecoded = try JSONDecoder().decode(KnowledgeDocument.self, from: JSONEncoder().encode(doc))
        #expect(docDecoded == doc)

        let approval = ApprovalRequest(
            id: "appr-1",
            agentId: "agent-1",
            executionId: "exec-1",
            operation: "execution.submit",
            reason: "Owner gate",
            scope: "agent:agent-1",
            status: .pending,
            createdAtMs: 5678
        )
        let approvalDecoded = try JSONDecoder().decode(ApprovalRequest.self, from: JSONEncoder().encode(approval))
        #expect(approvalDecoded == approval)

        let stop = EmergencyStopResult(cancelledExecutions: 2, pausedAgents: 3)
        let stopData = try JSONEncoder().encode(stop)
        let stopObj = try JSONSerialization.jsonObject(with: stopData) as? [String: Any]
        #expect(stopObj?["cancelled_executions"] as? UInt64 == 2)
        #expect(stopObj?["paused_agents"] as? UInt64 == 3)
    }
}

@Suite("MockRuntimeClient behavior and validation")
struct MockRuntimeClientTests {
    @Test("Health snapshot reports simulated mode with zero idle inference calls")
    func healthSnapshotIsSimulated() async throws {
        let client = MockRuntimeClient()
        let health = try await client.health()

        #expect(health.contractVersion == ContractVersion.v1Draft)
        #expect(health.status == .ok)
        #expect(health.isSimulated == true)
        #expect(health.idleInferenceCalls == 0)
    }

    @Test("Create and update agent increments revision with zero idle inference")
    func createAndUpdateAgentIncrementsRevision() async throws {
        let client = MockRuntimeClient()
        let created = try await client.createAgent(
            id: "agent-1",
            name: "Coordinator",
            role: "orchestrator",
            workspaceId: "ws-main"
        )
        #expect(created.revision == 1)
        #expect(created.availability == .created)

        let updated = try await client.updateAgent(
            id: "agent-1",
            expectedRevision: 1,
            name: "Lead Coordinator",
            role: nil,
            availability: .active
        )
        #expect(updated.revision == 2)
        #expect(updated.name == "Lead Coordinator")
        #expect(updated.availability == .active)

        let listed = try await client.listAgents()
        #expect(listed == [updated])

        let health = try await client.health()
        #expect(health.isSimulated == true)
        #expect(health.idleInferenceCalls == 0)
    }

    @Test("Empty or whitespace agent ID is rejected")
    func rejectsEmptyOrWhitespaceAgentId() async {
        let client = MockRuntimeClient()

        await #expect(throws: RuntimeClientError.invalidInput("agent id must not be empty")) {
            _ = try await client.createAgent(
                id: "",
                name: "Planner",
                role: "worker",
                workspaceId: "ws-main"
            )
        }

        await #expect(throws: RuntimeClientError.invalidInput("agent id must not be empty")) {
            _ = try await client.createAgent(
                id: "   \n\t ",
                name: "Planner",
                role: "worker",
                workspaceId: "ws-main"
            )
        }
    }

    @Test("Stale revision update is rejected with revisionConflict")
    func rejectsStaleRevisionUpdate() async throws {
        let client = MockRuntimeClient()
        _ = try await client.createAgent(
            id: "agent-1",
            name: "Coordinator",
            role: "orchestrator",
            workspaceId: "ws-main"
        )
        _ = try await client.updateAgent(
            id: "agent-1",
            expectedRevision: 1,
            name: "Coordinator v2",
            role: nil,
            availability: .active
        )

        await #expect(throws: RuntimeClientError.revisionConflict(expected: 1, actual: 2)) {
            _ = try await client.updateAgent(
                id: "agent-1",
                expectedRevision: 1,
                name: "Stale Write",
                role: nil,
                availability: nil
            )
        }
    }

    @Test("Self-loop and zero-depth graph edges are rejected")
    func rejectsInvalidGraphEdges() async throws {
        let client = MockRuntimeClient()

        let selfLoop = GraphEdge(
            fromAgentId: "agent-1",
            toAgentId: "agent-1",
            allowDelegation: true,
            maxDepth: 2,
            enabled: true
        )
        await #expect(throws: RuntimeClientError.selfLoopNotAllowed) {
            _ = try await client.addGraphEdge(selfLoop)
        }

        let zeroDepth = GraphEdge(
            fromAgentId: "agent-1",
            toAgentId: "agent-2",
            allowDelegation: true,
            maxDepth: 0,
            enabled: true
        )
        await #expect(throws: RuntimeClientError.invalidMaxDepth) {
            _ = try await client.addGraphEdge(zeroDepth)
        }

        let validEdge = GraphEdge(
            fromAgentId: "agent-1",
            toAgentId: "agent-2",
            allowDelegation: true,
            maxDepth: 3,
            enabled: true
        )
        let saved = try await client.addGraphEdge(validEdge)
        #expect(saved == validEdge)
        let edges = try await client.listGraphEdges()
        #expect(edges == [validEdge])
    }

    @Test("SLICE-04 OAuthStartResponse and BackupReport decode cleanly")
    func decodesSlice04Contracts() throws {
        let oauthJSON = """
        {"authorize_url":"https://auth.openai.com/api/accounts/authorize?client_id=dynamic_agent_client","redirect_uri":"http://127.0.0.1:54321/callback","state":"abc","expires_in_secs":180}
        """
        let oauth = try JSONDecoder().decode(OAuthStartResponse.self, from: Data(oauthJSON.utf8))
        #expect(oauth.expiresInSecs == 180)
        #expect(oauth.state == "abc")

        let backupJSON = """
        {"path":"/tmp/runtime-1.sqlite","bytes":4096,"integrity_ok":true,"created_at_ms":12345}
        """
        let backup = try JSONDecoder().decode(BackupReport.self, from: Data(backupJSON.utf8))
        #expect(backup.integrityOK == true)
        #expect(backup.bytes == 4096)

        let legacyProviderJSON = """
        {"id":"openai_siwc","display_name":"OpenAI","is_simulated":false,"enabled":true,"status":"authorized_online","auth_state":"authorized"}
        """
        let legacyProvider = try JSONDecoder().decode(ProviderDescriptor.self, from: Data(legacyProviderJSON.utf8))
        #expect(legacyProvider.lowestModelCapEnabled == false)
        #expect(legacyProvider.cappedModelId == nil)

        let cappedProviderJSON = """
        {"id":"openai_siwc","display_name":"OpenAI","is_simulated":false,"enabled":true,"status":"authorized_online","auth_state":"authorized","lowest_model_cap_enabled":true,"capped_model_id":"gpt-4.1-mini"}
        """
        let cappedProvider = try JSONDecoder().decode(ProviderDescriptor.self, from: Data(cappedProviderJSON.utf8))
        #expect(cappedProvider.lowestModelCapEnabled == true)
        #expect(cappedProvider.cappedModelId == "gpt-4.1-mini")
    }
}

#if os(macOS)
@Suite("Live Rust Daemon <-> Swift HTTPRuntimeClient Integration")
struct LiveDaemonIntegrationTests {
    private func locateRuntimeBinary() -> URL? {
        if let env = ProcessInfo.processInfo.environment["HARNESS_RUNTIME_BIN"],
           FileManager.default.isExecutableFile(atPath: env) {
            return URL(fileURLWithPath: env)
        }
        let ecosystemRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // HarnessClientTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // apple
            .deletingLastPathComponent() // clients
            .deletingLastPathComponent() // source
            .deletingLastPathComponent() // ecosystem root
        let candidates = [
            ecosystemRoot.appendingPathComponent("local/cargo-target/debug/harness-runtime").path,
            ecosystemRoot.appendingPathComponent("local/cargo-target/release/harness-runtime").path
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    @Test("End-to-end live daemon CRUD, layout, delegation, approval, emergency stop, and independent reconnect")
    func liveDaemonEndToEndAndReconnect() async throws {
        guard ProcessInfo.processInfo.environment["HARNESS_LIVE_DAEMON_TESTS"] == "1",
              let bin = locateRuntimeBinary() else {
            return
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("harness-swift-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        setenv("HARNESS_RUNTIME_BIN", bin.path, 1)
        let launcher = LocalDaemonLauncher(stateDirectoryOverride: tempDir)
        let launched = try await launcher.connectOrLaunch()
        let daemon = try #require(launched)
        #expect(daemon.reconnected == false)

        let client = daemon.client
        let health = try await client.health()
        #expect(health.isSimulated == true)
        #expect(health.idleInferenceCalls == 0)

        // 1. Create orchestrator & specialist, update instructions, check revisions
        let orch = try await client.createAgent(
            id: "orch-live",
            name: "Orchestrator",
            role: "coordinator",
            workspaceId: "ws-live"
        )
        let updatedOrch = try await client.updateAgent(
            id: orch.id,
            expectedRevision: orch.revision,
            instructions: "Route tasks safely.",
            modelPolicy: "sim/general-v1",
            capabilities: ["knowledge.read", "delegate.outbound"],
            isOrchestrator: true
        )
        #expect(updatedOrch.revision == 2)
        let revs = try await client.agentRevisions(id: orch.id)
        #expect(revs.count == 2)

        _ = try await client.createAgent(
            id: "spec-live",
            name: "Rust Specialist",
            role: "systems",
            workspaceId: "ws-live"
        )
        _ = try await client.addGraphEdge(GraphEdge(
            fromAgentId: "orch-live",
            toAgentId: "spec-live",
            allowDelegation: true,
            maxDepth: 2,
            enabled: true
        ))

        // 2. Persist graph layout
        try await client.saveGraphLayout(["orch-live": NodePosition(x: 200, y: 150)])
        let loadedLayout = try await client.getGraphLayout()
        #expect(loadedLayout["orch-live"] == NodePosition(x: 200, y: 150))

        // 3. Submit orchestrator execution & wait for completion
        let exec = try await client.submitExecution(
            agentId: "orch-live",
            prompt: "Verify systems architecture",
            routeViaOrchestrator: true,
            requireApproval: false
        )
        #expect(exec.isSimulated == true)
        var execs: [ExecutionRecord] = []
        for _ in 0..<60 {
            execs = try await client.listExecutions()
            if execs.contains(where: { $0.id == exec.id && $0.status == .completed }) {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(execs.contains(where: { $0.id == exec.id && $0.status == .completed }))

        // 4. Independent reconnect via second launcher (RT-01)
        let launcher2 = LocalDaemonLauncher(stateDirectoryOverride: tempDir)
        let reconnected = try #require(try await launcher2.connectOrLaunch())
        #expect(reconnected.reconnected == true)
        #expect(reconnected.port == daemon.port)

        // 5. Emergency stop blocks admission until reset
        let stop = try await reconnected.client.emergencyStop()
        #expect(stop.emergencyStopped == true)
        await #expect(throws: RuntimeClientError.emergencyStopped) {
            _ = try await reconnected.client.submitExecution(agentId: "orch-live", prompt: "blocked")
        }
        try await reconnected.client.resetEmergencyStop()

        // 6. Graceful shutdown
        try await reconnected.client.shutdownDaemon()
    }
}
#endif
