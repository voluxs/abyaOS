import Foundation
import HarnessClient
import HarnessContracts
import Testing

@Suite("SSEFrameParser streaming and UTF-8 parity")
struct SSEFrameParserTests {
    @Test("Parses standard SSE event with id, event, data, and retry")
    func parsesStandardSSEEvent() throws {
        var parser = SSEFrameParser()
        let payload = "id: 42\nevent: task_update\nretry: 1500\ndata: {\"status\":\"running\"}\n\n"
        let events = try parser.feed(Data(payload.utf8))
        #expect(events == [
            SSEEvent(
                id: "42",
                event: "task_update",
                data: "{\"status\":\"running\"}",
                retry: 1500
            )
        ])
    }

    @Test("Handles CRLF line endings including split CRLF across chunks")
    func handlesSplitCRLF() throws {
        var parser = SSEFrameParser()
        let first = try parser.feed(Data("event: ping\r".utf8))
        #expect(first.isEmpty)
        let second = try parser.feed(Data("\ndata: hello\r\n\r".utf8))
        #expect(second == [
            SSEEvent(id: nil, event: "ping", data: "hello", retry: nil)
        ])
        let third = try parser.feed(Data("\n".utf8))
        #expect(third.isEmpty)
    }

    @Test("Concatenates multi-line data fields with newline")
    func concatenatesMultilineData() throws {
        var parser = SSEFrameParser()
        let payload = "data: line one\ndata: line two\ndata: line three\n\n"
        let events = try parser.feed(Data(payload.utf8))
        #expect(events == [
            SSEEvent(id: nil, event: nil, data: "line one\nline two\nline three", retry: nil)
        ])
    }

    @Test("Preserves fragmented multi-byte UTF-8 across 1-byte chunks")
    func preservesFragmentedMultibyteUTF8AcrossOneByteChunks() throws {
        var parser = SSEFrameParser()
        let message = "Olá, ação, coração 🚀🧪"
        let frame = "event: delta\ndata: \(message)\n\n"
        let bytes = Array(frame.utf8)

        var emitted: [SSEEvent] = []
        for byte in bytes {
            let chunkEvents = try parser.feed([byte])
            emitted.append(contentsOf: chunkEvents)
        }

        #expect(emitted == [
            SSEEvent(id: nil, event: "delta", data: message, retry: nil)
        ])
    }

    @Test("Ignores SSE comment and keepalive lines")
    func ignoresCommentAndKeepaliveLines() throws {
        var parser = SSEFrameParser()
        let payload = ": keepalive\n: another comment\ndata: actual\n\n"
        let events = try parser.feed(Data(payload.utf8))
        #expect(events == [
            SSEEvent(id: nil, event: nil, data: "actual", retry: nil)
        ])
    }

    @Test("Rejects oversized SSE frame with frameTooLarge error")
    func rejectsOversizedFrame() {
        var parser = SSEFrameParser(maxFrameBytes: 32)
        let oversized = Data(("data: " + String(repeating: "x", count: 64) + "\n\n").utf8)

        #expect(throws: SSEParserError.frameTooLarge(limit: 32)) {
            _ = try parser.feed(oversized)
        }
    }

    @Test("Decodes harness-runtime stdout RuntimeHealth fixture verbatim")
    func decodesHarnessRuntimeStdoutFixture() throws {
        let verbatimJSON = #"{"contract_version":"agents/v1-draft","status":"ok","runtime_version":"0.1.0","is_simulated":true,"idle_inference_calls":0}"#
        let health = try JSONDecoder().decode(RuntimeHealth.self, from: Data(verbatimJSON.utf8))
        #expect(health == RuntimeHealth(
            contractVersion: ContractVersion.v1Draft,
            status: .ok,
            runtimeVersion: "0.1.0",
            isSimulated: true,
            idleInferenceCalls: 0
        ))
    }
}
