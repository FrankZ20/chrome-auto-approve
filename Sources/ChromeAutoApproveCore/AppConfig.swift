import Foundation

public struct AppConfig: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var autoDisableAt: Date?
    public var requireAutomationClientRunning: Bool
    public var notifyOnApprove: Bool
    public var browserBundleIDs: [String]
    public var allowedClientKeywords: [String]
    public var pollIntervalMs: Int
    public var settleDelayMs: Int
    public var retryIntervalMs: Int
    public var maxRetriesPerDialog: Int

    public static let defaultBrowserBundleIDs = [
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.google.Chrome.canary",
        "com.google.Chrome.dev",
        "org.chromium.Chromium"
    ]

    public static let defaultClientKeywords = [
        "chrome-devtools-mcp",
        "playwright",
        "puppeteer",
        "mcp-server-chrome",
        "browser-use"
    ]

    public init(
        isEnabled: Bool = true,
        autoDisableAt: Date? = nil,
        requireAutomationClientRunning: Bool = true,
        notifyOnApprove: Bool = true,
        browserBundleIDs: [String] = AppConfig.defaultBrowserBundleIDs,
        allowedClientKeywords: [String] = AppConfig.defaultClientKeywords,
        pollIntervalMs: Int = 400,
        settleDelayMs: Int = 550,
        retryIntervalMs: Int = 400,
        maxRetriesPerDialog: Int = 6
    ) {
        self.isEnabled = isEnabled
        self.autoDisableAt = autoDisableAt
        self.requireAutomationClientRunning = requireAutomationClientRunning
        self.notifyOnApprove = notifyOnApprove
        self.browserBundleIDs = browserBundleIDs
        self.allowedClientKeywords = allowedClientKeywords
        self.pollIntervalMs = pollIntervalMs
        self.settleDelayMs = settleDelayMs
        self.retryIntervalMs = retryIntervalMs
        self.maxRetriesPerDialog = maxRetriesPerDialog
    }

    public func effectivelyEnabled(now: Date = Date()) -> Bool {
        guard isEnabled else { return false }
        if let autoDisableAt, now >= autoDisableAt {
            return false
        }
        return true
    }

    public func remainingSeconds(now: Date = Date()) -> Int? {
        guard isEnabled, let autoDisableAt else { return nil }
        let remaining = Int(autoDisableAt.timeIntervalSince(now).rounded(.up))
        return max(0, remaining)
    }
}

public final class ConfigStore: @unchecked Sendable {
    public let configURL: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(configURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let configURL {
            self.configURL = configURL
        } else {
            let home = fileManager.homeDirectoryForCurrentUser
            self.configURL = home
                .appendingPathComponent(".config", isDirectory: true)
                .appendingPathComponent("chrome-auto-approve", isDirectory: true)
                .appendingPathComponent("config.json")
        }

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    public func load() -> AppConfig {
        guard fileManager.fileExists(atPath: configURL.path),
              let data = try? Data(contentsOf: configURL),
              let decoded = try? decoder.decode(AppConfig.self, from: data)
        else {
            let defaults = AppConfig()
            try? save(defaults)
            return defaults
        }
        return decoded
    }

    public func save(_ config: AppConfig) throws {
        let dir = configURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: dir.path) {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let data = try encoder.encode(config)
        try data.write(to: configURL, options: .atomic)
    }
}
