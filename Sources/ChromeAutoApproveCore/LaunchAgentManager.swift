import Foundation

public enum LaunchAgentError: LocalizedError {
    case missingAppExecutable(String)
    case launchctlFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingAppExecutable(let path):
            return "未找到应用可执行文件：\(path)。请先运行构建安装脚本。"
        case .launchctlFailed(let msg):
            return "launchctl 执行失败：\(msg)"
        }
    }
}

public struct LaunchAgentManager: Sendable {
    public static let label = "dev.chromeautoapprove.app"
    public let plistURL: URL
    public let appExecutablePath: String

    public init(
        plistURL: URL? = nil,
        appExecutablePath: String? = nil
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.plistURL = plistURL ?? home
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(Self.label).plist")

        if let appExecutablePath {
            self.appExecutablePath = appExecutablePath
        } else {
            let systemAppPath = "/Applications/ChromeAutoApprove.app/Contents/MacOS/ChromeAutoApprove"
            let userAppPath = home
                .appendingPathComponent("Applications/ChromeAutoApprove.app/Contents/MacOS/ChromeAutoApprove")
                .path
            if FileManager.default.isExecutableFile(atPath: systemAppPath) {
                self.appExecutablePath = systemAppPath
            } else if FileManager.default.isExecutableFile(atPath: userAppPath) {
                self.appExecutablePath = userAppPath
            } else {
                self.appExecutablePath = Bundle.main.executablePath ?? systemAppPath
            }
        }
    }

    public func isInstalled() -> Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    public func install() throws {
        guard FileManager.default.isExecutableFile(atPath: appExecutablePath) else {
            throw LaunchAgentError.missingAppExecutable(appExecutablePath)
        }

        let dir = plistURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let logDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/ChromeAutoApprove", isDirectory: true)
        if !FileManager.default.fileExists(atPath: logDir.path) {
            try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        }

        let plistDict: [String: Any] = [
            "Label": Self.label,
            "ProgramArguments": [appExecutablePath],
            "RunAtLoad": true,
            "KeepAlive": [
                "SuccessfulExit": false
            ],
            "ProcessType": "Interactive",
            "StandardOutPath": logDir.appendingPathComponent("stdout.log").path,
            "StandardErrorPath": logDir.appendingPathComponent("stderr.log").path
        ]

        let data = try PropertyListSerialization.data(
            fromPropertyList: plistDict,
            format: .xml,
            options: 0
        )
        try data.write(to: plistURL, options: .atomic)

        // Note: do not force-bootout current GUI session if already running manually,
        // just enable the LaunchAgent plist for login auto-start.
        let uid = getuid()
        _ = runLaunchctl(["enable", "gui/\(uid)/\(Self.label)"])
    }

    public func uninstall() throws {
        let uid = getuid()
        _ = runLaunchctl(["bootout", "gui/\(uid)/\(Self.label)"])
        if FileManager.default.fileExists(atPath: plistURL.path) {
            try FileManager.default.removeItem(at: plistURL)
        }
    }

    @discardableResult
    private func runLaunchctl(_ arguments: [String]) -> (Int32, String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        do {
            try task.run()
            task.waitUntilExit()
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (task.terminationStatus, output.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return (-1, error.localizedDescription)
        }
    }
}
