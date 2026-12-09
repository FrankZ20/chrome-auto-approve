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
