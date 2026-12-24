import Foundation

public enum IOSAppTab: String, Codable, CaseIterable, Sendable, Identifiable {
    case command
    case activity
    case studio
    case system

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .command: return "Command"
        case .activity: return "Activity"
        case .studio: return "Agents"
        case .system: return "Settings"
        }
    }
}

public enum IOSConnectionMode: String, Codable, Equatable, Sendable {
    /// Deterministic local fixtures — clearly labeled, zero live provider calls.
    case simulatedDevelopment
    /// Remote Mac runtime mode selected, awaiting approved pairing protocol & credentials.
    case remoteUnconfigured
}

/// Non-sensitive iOS companion preferences persisted across ordinary in-place app updates.
/// Invariant: NEVER stores provider API keys, OAuth tokens, bearer tokens, or private keys.
public struct IOSPreferences: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var hasCompletedSetup: Bool
    public var selectedTab: IOSAppTab
    public var selectedAgentId: String?
    public var selectedConversationId: String?
    public var connectionMode: IOSConnectionMode
    public var configuredHostLabel: String
    public var includeArchivedConversations: Bool

    public init(
        schemaVersion: Int = 1,
        hasCompletedSetup: Bool = false,
        selectedTab: IOSAppTab = .command,
        selectedAgentId: String? = nil,
        selectedConversationId: String? = nil,
        connectionMode: IOSConnectionMode = .simulatedDevelopment,
        configuredHostLabel: String = "",
        includeArchivedConversations: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.hasCompletedSetup = hasCompletedSetup
        self.selectedTab = selectedTab
        self.selectedAgentId = selectedAgentId
        self.selectedConversationId = selectedConversationId
        self.connectionMode = connectionMode
        self.configuredHostLabel = configuredHostLabel
        self.includeArchivedConversations = includeArchivedConversations
    }
}

/// Deterministic redactor for diagnostics, logs, and preference validation.
public enum IOSRedactor {
    private static let patterns: [String] = [
        #"sk-[A-Za-z0-9_-]{12,}"#,
        #"ghp_[A-Za-z0-9]{12,}"#,
        #"Bearer\s+[A-Za-z0-9._-]{12,}"#,
        #"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"#,
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"#,
        #"/Users/[A-Za-z0-9._-]+/"#
    ]

    public static func containsSensitiveMaterial(_ text: String) -> Bool {
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: []),
               regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text)) != nil {
                return true
            }
        }
        return false
    }

    public static func redact(_ text: String) -> String {
        var result = text
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(
                    in: result,
                    options: [],
                    range: range,
                    withTemplate: "[REDACTED]"
                )
            }
        }
        return result
    }

    public static func sanitizedPreferences(_ preferences: IOSPreferences) -> IOSPreferences {
        var clean = preferences
        if containsSensitiveMaterial(clean.configuredHostLabel) {
            clean.configuredHostLabel = ""
        }
        return clean
    }
}

public protocol IOSPreferencesStoring: Sendable {
    func load() -> IOSPreferences
    func save(_ preferences: IOSPreferences)
    func reset()
}

public final class UserDefaultsIOSPreferencesStore: IOSPreferencesStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(
        suiteName: String? = nil,
        key: String = "local.abya.abyaAgent.ios.preferences.v1"
    ) {
        self.defaults = suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        self.key = key
    }

    public func load() -> IOSPreferences {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(IOSPreferences.self, from: data)
        else {
            return IOSPreferences()
        }
        return IOSRedactor.sanitizedPreferences(decoded)
    }

    public func save(_ preferences: IOSPreferences) {
        lock.lock()
        defer { lock.unlock() }
        let clean = IOSRedactor.sanitizedPreferences(preferences)
        if let data = try? JSONEncoder().encode(clean) {
            defaults.set(data, forKey: key)
        }
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: key)
    }
}

public final class InMemoryIOSPreferencesStore: IOSPreferencesStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: IOSPreferences

    public init(initial: IOSPreferences = IOSPreferences()) {
        self.stored = IOSRedactor.sanitizedPreferences(initial)
    }

    public func load() -> IOSPreferences {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    public func save(_ preferences: IOSPreferences) {
        lock.lock()
        defer { lock.unlock() }
        stored = IOSRedactor.sanitizedPreferences(preferences)
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        stored = IOSPreferences()
    }
}
