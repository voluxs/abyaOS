import Foundation

/// Non-sensitive application metadata surfaced in Settings, Diagnostics, and dogfooding reports.
public struct IOSAppInfo: Sendable, Equatable {
    public let displayName: String
    public let bundleIdentifier: String
    public let marketingVersion: String
    public let buildNumber: String
    public let buildConfiguration: String

    public init(
        displayName: String = "abya",
        bundleIdentifier: String = "local.abya.abyaAgent.ios",
        marketingVersion: String = "0.1.0",
        buildNumber: String = "1",
        buildConfiguration: String = IOSAppInfo.defaultBuildConfiguration
    ) {
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.marketingVersion = marketingVersion
        self.buildNumber = buildNumber
        self.buildConfiguration = buildConfiguration
    }

    public static var defaultBuildConfiguration: String {
        #if DEBUG
        return "Development"
        #else
        return "Distribution"
        #endif
    }

    public static func fromBundle(_ bundle: Bundle = .main) -> IOSAppInfo {
        let info = bundle.infoDictionary ?? [:]
        let displayName = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? "abya"
        let bundleId = bundle.bundleIdentifier ?? "local.abya.abyaAgent.ios"
        let version = (info["CFBundleShortVersionString"] as? String) ?? "0.1.0"
        let build = (info["CFBundleVersion"] as? String) ?? "1"
        return IOSAppInfo(
            displayName: displayName,
            bundleIdentifier: bundleId,
            marketingVersion: version,
            buildNumber: build,
            buildConfiguration: defaultBuildConfiguration
        )
    }

    public var versionSummary: String {
        "\(displayName) \(marketingVersion) (\(buildNumber)) · \(buildConfiguration)"
    }
}
