import Foundation

public struct SSEEvent: Sendable, Equatable {
    public let id: String?
    public let event: String?
    public let data: String
    public let retry: Int?

    public init(
        id: String? = nil,
        event: String? = nil,
        data: String,
        retry: Int? = nil
    ) {
        self.id = id
        self.event = event
        self.data = data
        self.retry = retry
    }
}

public enum SSEParserError: Error, Sendable, Equatable {
    case frameTooLarge(limit: Int)
}

/// Streaming byte-buffer Server-Sent Events (SSE) parser.
/// Preserves multi-byte UTF-8 sequences split across arbitrary chunk boundaries
/// and enforces a bounded maximum frame buffer size.
public struct SSEFrameParser: Sendable {
    public let maxFrameBytes: Int

    private var rawBuffer: [UInt8] = []
    private var pendingCR: Bool = false
    private var currentFrameBytes: Int = 0

    private var currentId: String?
    private var currentEvent: String?
    private var dataLines: [String] = []
    private var currentRetry: Int?

    public init(maxFrameBytes: Int = 64 * 1024) {
        self.maxFrameBytes = max(1, maxFrameBytes)
    }

    public mutating func feed(_ chunk: Data) throws -> [SSEEvent] {
        try feed(Array(chunk))
    }

    public mutating func feed(_ bytes: [UInt8]) throws -> [SSEEvent] {
        guard !bytes.isEmpty else { return [] }

        var events: [SSEEvent] = []
        var index = 0

        if pendingCR {
            pendingCR = false
            if bytes[0] == 0x0A {
                index = 1
            }
        }

        while index < bytes.count {
            let byte = bytes[index]
            index += 1

            if byte == 0x0A {
                if let event = processCurrentLine() {
                    events.append(event)
                }
            } else if byte == 0x0D {
                if index < bytes.count {
                    if bytes[index] == 0x0A {
                        index += 1
                    }
                } else {
                    pendingCR = true
                }
                if let event = processCurrentLine() {
                    events.append(event)
                }
            } else {
                rawBuffer.append(byte)
                if currentFrameBytes + rawBuffer.count > maxFrameBytes {
                    resetAll()
                    throw SSEParserError.frameTooLarge(limit: maxFrameBytes)
                }
            }
        }

        return events
    }

    public mutating func finish() -> [SSEEvent] {
        var events: [SSEEvent] = []
        if !rawBuffer.isEmpty {
            if let event = processCurrentLine() {
                events.append(event)
            }
        }
        if let event = dispatchCurrentEvent() {
            events.append(event)
        }
        pendingCR = false
        return events
    }

    private mutating func processCurrentLine() -> SSEEvent? {
        let lineBytes = rawBuffer
        rawBuffer.removeAll(keepingCapacity: true)

        if lineBytes.isEmpty {
            return dispatchCurrentEvent()
        }

        currentFrameBytes += lineBytes.count + 1
        let line = String(decoding: lineBytes, as: UTF8.self)

        // Comment / keepalive line.
        if line.hasPrefix(":") {
            return nil
        }

        let field: String
        let value: String
        if let colonIndex = line.firstIndex(of: ":") {
            field = String(line[..<colonIndex])
            let afterColon = line.index(after: colonIndex)
            if afterColon < line.endIndex, line[afterColon] == " " {
                value = String(line[line.index(after: afterColon)...])
            } else {
                value = String(line[afterColon...])
            }
        } else {
            field = line
            value = ""
        }

        switch field {
        case "data":
            dataLines.append(value)
        case "event":
            currentEvent = value
        case "id":
            if !value.contains("\0") {
                currentId = value
            }
        case "retry":
            if let parsed = Int(value), parsed >= 0 {
                currentRetry = parsed
            }
        default:
            break
        }

        return nil
    }

    private mutating func dispatchCurrentEvent() -> SSEEvent? {
        defer {
            currentId = nil
            currentEvent = nil
            dataLines.removeAll(keepingCapacity: true)
            currentRetry = nil
            currentFrameBytes = 0
        }

        guard !dataLines.isEmpty || currentEvent != nil || currentId != nil || currentRetry != nil else {
            return nil
        }

        return SSEEvent(
            id: currentId,
            event: currentEvent,
            data: dataLines.joined(separator: "\n"),
            retry: currentRetry
        )
    }

    private mutating func resetAll() {
        rawBuffer.removeAll(keepingCapacity: false)
        pendingCR = false
        currentFrameBytes = 0
        currentId = nil
        currentEvent = nil
        dataLines.removeAll(keepingCapacity: false)
        currentRetry = nil
    }
}
