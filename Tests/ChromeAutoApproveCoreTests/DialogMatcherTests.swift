import ChromeAutoApproveCore
import Foundation

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func expect(_ condition: Bool, _ message: String, file: String = #fileID, line: Int = #line) throws {
    if !condition {
        throw TestFailure(description: "\(file):\(line) - \(message)")
    }
}

func runCase(_ name: String, _ body: () throws -> Void) -> Bool {
    do {
        try body()
        print("  [PASS] \(name)")
        return true
    } catch {
        print("  [FAIL] \(name): \(error)")
        return false
    }
}

@main
struct ChromeAutoApproveCoreTestRunner {
    static func main() {
        print("Running ChromeAutoApproveCore unit tests...")
        var passed = 0
        var failed = 0

        let cases: [(String, () throws -> Void)] = [
            ("Matches Simplified Chinese remote debugging dialog", {
                let snapshot = DialogSnapshot(
                    containerRole: "AXSheet",
                    containerSubrole: "AXDialog",
                    windowTitle: "要允许远程调试吗？",
                    texts: [
                        "要允许远程调试吗？",
                        "为进行调试，一款外部应用请求完全控制此 Chrome 会话，包括访问您保存的数据、Cookie 和网站数据，以及前往任意网址。",
                        "此功能只应由 Web 开发者开启，且只能与受信任的应用搭配使用。"
                    ],
                    buttons: [
                        DialogButtonSnapshot(index: 0, title: "取消"),
                        DialogButtonSnapshot(index: 1, title: "允许")
                    ]
                )
                let result = DialogMatcher.match(snapshot)
                try expect(result != nil, "Expected match")
                try expect(result?.allowButtonIndex == 1, "Expected Allow button at index 1")
                try expect(result?.allowButtonLabel == "允许", "Expected label '允许'")
            }),
            ("Matches English remote debugging dialog", {
                let snapshot = DialogSnapshot(
                    containerRole: "AXWindow",
                    containerSubrole: "AXDialog",
                    windowTitle: "Allow remote debugging?",
                    texts: [
                        "An external app wants full control over this Chrome session to debug it. This includes access to your saved data, cookies and site data, and the ability to navigate to any URL."
                    ],
                    buttons: [
                        DialogButtonSnapshot(index: 0, title: "Deny"),
                        DialogButtonSnapshot(index: 1, title: "Allow")
                    ]
                )
                let result = DialogMatcher.match(snapshot)
                try expect(result != nil, "Expected match")
                try expect(result?.allowButtonIndex == 1, "Expected Allow button at index 1")
                try expect(result?.allowButtonLabel == "Allow", "Expected label 'Allow'")
            }),
            ("Matches Traditional Chinese remote debugging dialog", {
                let snapshot = DialogSnapshot(
                    containerRole: "AXSheet",
                    windowTitle: "允許遠端偵錯嗎？",
                    texts: [
                        "為進行偵錯，外部應用程式要求取得這個 Chrome 工作階段的完整權限，包括存取你儲存的資料、Cookie 和網站資料，以及前往任何網址。"
                    ],
                    buttons: [
                        DialogButtonSnapshot(index: 0, title: "允許"),
                        DialogButtonSnapshot(index: 1, title: "拒絕")
                    ]
                )
                let result = DialogMatcher.match(snapshot)
                try expect(result != nil, "Expected match")
                try expect(result?.allowButtonIndex == 0, "Expected Allow button at index 0")
                try expect(result?.allowButtonLabel == "允許", "Expected label '允許'")
            }),
            ("Rejects unrelated DevTools file-edit dialog", {
                let snapshot = DialogSnapshot(
                    containerRole: "AXSheet",
                    windowTitle: "要允许开发者工具修改文件吗？",
                    texts: [
                        "DevTools 请求获得对 /Users/example/project 的完整访问权限。请确保您不会泄露任何敏感信息。"
                    ],
                    buttons: [
                        DialogButtonSnapshot(index: 0, title: "不允许"),
                        DialogButtonSnapshot(index: 1, title: "允许")
                    ]
                )
                try expect(DialogMatcher.match(snapshot) == nil, "Must not match file-edit dialog")
            }),
            ("Rejects spoofed dialog from AXWebArea", {
                let snapshot = DialogSnapshot(
                    containerRole: "AXWebArea",
                    windowTitle: "Allow remote debugging?",
                    texts: ["An external app wants full control over this Chrome session to debug it."],
                    buttons: [
                        DialogButtonSnapshot(index: 0, title: "Cancel"),
                        DialogButtonSnapshot(index: 1, title: "Allow")
                    ],
                    containsWebArea: true
                )
                try expect(DialogMatcher.match(snapshot) == nil, "Must never match AXWebArea")
            }),
            ("Rejects single-button dialog missing cancel/deny", {
                let snapshot = DialogSnapshot(
                    containerRole: "AXDialog",
                    windowTitle: "要允许远程调试吗？",
                    texts: ["为进行调试，一款外部应用请求完全控制此 Chrome 会话"],
                    buttons: [
                        DialogButtonSnapshot(index: 0, title: "允许")
                    ]
                )
                try expect(DialogMatcher.match(snapshot) == nil, "Must require cancel/deny sibling button")
            }),
            ("Rejects disabled Allow button", {
                let snapshot = DialogSnapshot(
                    containerRole: "AXDialog",
                    windowTitle: "要允许远程调试吗？",
                    texts: ["为进行调试，一款外部应用请求完全控制此 Chrome 会话"],
                    buttons: [
                        DialogButtonSnapshot(index: 0, title: "取消", enabled: true),
                        DialogButtonSnapshot(index: 1, title: "允许", enabled: false)
                    ]
                )
                try expect(DialogMatcher.match(snapshot) == nil, "Must not match disabled button")
            }),
            ("Timed auto-disable expires accurately", {
                let now = Date(timeIntervalSince1970: 1_700_000_000)
                var cfg = AppConfig(isEnabled: true, autoDisableAt: now.addingTimeInterval(300))
                try expect(cfg.effectivelyEnabled(now: now), "Should be enabled before expiry")
                try expect(cfg.remainingSeconds(now: now) == 300, "Expected 300s remaining")
                try expect(!cfg.effectivelyEnabled(now: now.addingTimeInterval(301)), "Should be disabled after expiry")
                cfg.isEnabled = false
                try expect(!cfg.effectivelyEnabled(now: now), "Should be disabled when flag false")
            }),
            ("ConfigStore round-trips JSON cleanly", {
                let tmpDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("chrome-auto-approve-tests-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: tmpDir) }

                let store = ConfigStore(configURL: tmpDir.appendingPathComponent("config.json"))
                var cfg = AppConfig()
                cfg.isEnabled = false
                cfg.requireAutomationClientRunning = false
                cfg.pollIntervalMs = 250
                try store.save(cfg)

                let loaded = store.load()
                try expect(loaded == cfg, "Loaded config must match saved config")
            }),
            ("AuditLogger counts approvals and writes log file", {
                let tmpDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("chrome-auto-approve-logs-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: tmpDir) }

                let logURL = tmpDir.appendingPathComponent("approve.log")
                let logger = AuditLogger(logURL: logURL)
                logger.log(level: "INFO", "boot")
                logger.log(level: "APPROVED", "approved dialog", countAsApproval: true)

                try expect(logger.todayApprovalCount() == 1, "Expected 1 approval today")
                try expect(logger.recent(limit: 5).count == 2, "Expected 2 recent records")
                let content = try String(contentsOf: logURL, encoding: .utf8)
                try expect(content.contains("[APPROVED] approved dialog"), "Log file should contain approval line")
            }),
            ("Formats readable ancestor chain and skips shell/npm noise", {
                let peer = DevToolsPeerConnection(
                    pid: 80415,
                    localPort: 62161,
                    chromePort: 9222,
                    processName: "node",
                    commandLine: "chrome-devtools-mcp",
                    cwd: "/Users/example/workspace/demo-app",
                    ancestors: [
                        ProcessAncestor(pid: 80266, name: "npm", commandLine: "npm exec chrome-devtools-mcp@latest --autoConnect"),
                        ProcessAncestor(pid: 80262, name: "agy", commandLine: "agy --project demo-app"),
                        ProcessAncestor(pid: 80216, name: "-fish", commandLine: "-/opt/homebrew/bin/fish"),
                        ProcessAncestor(pid: 80215, name: "login", commandLine: "/usr/bin/login -flp example"),
                        ProcessAncestor(pid: 1965, name: "ghostty", commandLine: "/Applications/Ghostty.app/Contents/MacOS/ghostty")
                    ]
                )
                let chain = RequestOriginFormatter.formatChain(for: peer, maxAncestors: 2)
                try expect(chain == "Ghostty → agy → chrome-devtools-mcp", "Unexpected chain: \(chain)")

                let summary = RequestOriginFormatter.summarize(currentPeers: [peer], baselineKeys: [])
                try expect(summary.isNewlyDetected, "Expected newly detected peer")
                try expect(summary.shortDescription == "Ghostty → agy → chrome-devtools-mcp（demo-app，pid=80415）", "Unexpected short: \(summary.shortDescription)")
                try expect(summary.detailedDescription.contains("62161→9222"), "Expected port pair in detail")
                try expect(summary.detailedDescription.contains("cwd=/Users/example/workspace/demo-app"), "Expected cwd in detail")
            }),
            ("Diffs newly connected peer against existing baseline connections", {
                let oldPeer = DevToolsPeerConnection(
                    pid: 1001,
                    localPort: 50001,
                    chromePort: 9222,
                    processName: "chrome-devtools-mcp",
                    commandLine: "chrome-devtools-mcp",
                    cwd: "/Users/example/old-repo",
                    ancestors: [ProcessAncestor(pid: 1000, name: "claude", commandLine: "claude")]
                )
                let newPeer = DevToolsPeerConnection(
                    pid: 2002,
                    localPort: 50002,
                    chromePort: 9222,
                    processName: "node",
                    commandLine: "node /tmp/playwright-core/cliDaemon.js",
                    cwd: "/Users/example/new-repo",
                    ancestors: [ProcessAncestor(pid: 2000, name: "codex", commandLine: "codex")]
                )

                let summary = RequestOriginFormatter.summarize(
                    currentPeers: [oldPeer, newPeer],
                    baselineKeys: [oldPeer.connectionKey]
                )
                try expect(summary.isNewlyDetected, "Expected only newPeer as newly detected")
                try expect(summary.peers == [newPeer], "Expected only newPeer in summary.peers")
                try expect(summary.shortDescription.contains("codex → playwright"), "Expected newPeer chain in short description")
                try expect(summary.shortDescription.contains("new-repo"), "Expected newPeer folder in short description")
            }),
            ("Matches whitelist keywords on peer command line or ancestors", {
                let unknownPeer = DevToolsPeerConnection(
                    pid: 3003,
                    localPort: 51111,
                    chromePort: 9222,
                    processName: "curl",
                    commandLine: "curl http://127.0.0.1:9222/json",
                    ancestors: [ProcessAncestor(pid: 3000, name: "zsh", commandLine: "zsh")]
                )
                try expect(unknownPeer.matchesKeywords(AppConfig.defaultClientKeywords) == nil, "curl must not match default whitelist")

                let mcpPeer = DevToolsPeerConnection(
                    pid: 3004,
                    localPort: 51112,
                    chromePort: 9222,
                    processName: "node",
                    commandLine: "node index.js",
                    ancestors: [ProcessAncestor(pid: 3001, name: "npm", commandLine: "npm exec chrome-devtools-mcp@latest")]
                )
                try expect(mcpPeer.matchesKeywords(AppConfig.defaultClientKeywords) == "chrome-devtools-mcp", "Expected ancestor match")
            })
        ]

        for (name, body) in cases {
            if runCase(name, body) {
                passed += 1
            } else {
                failed += 1
            }
        }

        print("Results: \(passed) passed, \(failed) failed")
        if failed > 0 {
            exit(1)
        }
    }
}
