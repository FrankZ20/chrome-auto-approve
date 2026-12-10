import AppKit
import ChromeAutoApproveCore
import Foundation

func printUsage() {
    print(
        """
        ChromeAutoApprove - macOS Chrome 远程调试弹窗自动批准工具

        用法:
          ChromeAutoApprove                  启动菜单栏常驻应用（默认）
          ChromeAutoApprove --status         查看辅助功能权限、Chrome 进程、MCP 进程与开机自启状态
          ChromeAutoApprove --inspect        检查当前 Chrome 原生窗口/弹窗 AX 结构（跳过网页内容）
          ChromeAutoApprove --once           执行一次检测并在匹配时点击「允许」
          ChromeAutoApprove --help           显示本帮助
        """
    )
}

func runStatus() {
    let store = ConfigStore()
    let config = store.load()
    let launchAgent = LaunchAgentManager()
    let trusted = AXScanner.isTrusted(prompt: false)
    let browsers = AXScanner.runningBrowsers(bundleIDs: config.browserBundleIDs)
    let clients = ClientProcessGuard.detectRunningClients(keywords: config.allowedClientKeywords)

    print("Accessibility Trusted : \(trusted ? "YES" : "NO")")
    print("Config Path           : \(store.configURL.path)")
    print("Auto Approve Enabled  : \(config.effectivelyEnabled() ? "YES" : "NO")")
    print("Require Client Guard  : \(config.requireAutomationClientRunning ? "YES" : "NO")")
    print("LaunchAgent Installed : \(launchAgent.isInstalled() ? "YES (\(launchAgent.plistURL.path))" : "NO")")
    print("Running Browsers (\(browsers.count))  : \(browsers.map { "\($0.bundleIdentifier ?? "?")(pid=\($0.processIdentifier))" }.joined(separator: ", "))")
    var allPeers: [DevToolsPeerConnection] = []
    for app in browsers {
        guard let bid = app.bundleIdentifier else { continue }
        let peers = RequestOriginTracker.connectedPeers(forBrowserPID: app.processIdentifier, bundleIdentifier: bid)
        allPeers.append(contentsOf: peers)
    }
    print("Active DevTools Peers (\(allPeers.count)):")
    for peer in allPeers {
        let chain = RequestOriginFormatter.formatChain(for: peer, maxAncestors: 4)
        let cwdDesc = peer.cwd ?? "-"
        print("  - \(chain) (pid=\(peer.pid), \(peer.localPort)->\(peer.chromePort), cwd=\(cwdDesc))")
    }
    print("Detected Clients (\(clients.count))  :")
    for c in clients {
        print("  - pid=\(c.pid) [\(c.matchedKeyword)] \(c.commandSummary)")
    }
}

func runInspect() {
    let config = ConfigStore().load()
    guard AXScanner.isTrusted(prompt: false) else {
        fputs("ERROR: 当前进程未获得 macOS 辅助功能权限。请先在「系统设置 -> 隐私与安全性 -> 辅助功能」中授权。\n", stderr)
        exit(2)
    }
    let scanner = AXScanner()
    let summaries = scanner.inspectChromeNativeDialogs(bundleIDs: config.browserBundleIDs)
    print("Detected native Chrome containers: \(summaries.count)")
    for (idx, item) in summaries.enumerated() {
        print("\n[\(idx + 1)] \(item.bundleIdentifier) (pid=\(item.pid))")
        print("  role    : \(item.containerRole) / \(item.containerSubrole)")
        print("  title   : \(item.windowTitle)")
        print("  buttons : \(item.buttons.map { "[\($0.index)] \($0.title.isEmpty ? $0.descriptionText : $0.title) (enabled=\($0.enabled))" }.joined(separator: ", "))")
        print("  texts   :")
        for t in item.texts.prefix(12) {
            print("    - \(t)")
        }
        if let m = item.match {
            print("  MATCH   : rule=\(m.matchedRule), allowButton=[\(m.allowButtonIndex)] \(m.allowButtonLabel)")
        } else {
            print("  MATCH   : none")
        }
    }
}

func runOnce() {
    let config = ConfigStore().load()
    let logger = AuditLogger()
    guard AXScanner.isTrusted(prompt: false) else {
        fputs("ERROR: 未获得 macOS 辅助功能权限。\n", stderr)
        exit(2)
    }
    if config.requireAutomationClientRunning {
        let clients = ClientProcessGuard.detectRunningClients(keywords: config.allowedClientKeywords)
        if clients.isEmpty {
            print("SKIPPED: 未检测到本机白名单自动化进程（\(config.allowedClientKeywords.joined(separator: ", "))）。")
            exit(0)
        }
    }
    let scanner = AXScanner()
    let matches = scanner.findMatchingDialogs(bundleIDs: config.browserBundleIDs)
    if matches.isEmpty {
        print("NO_MATCH: 当前未检测到 Chrome 远程调试确认弹窗。")
        exit(0)
    }
    for dialog in matches {
        let peers = RequestOriginTracker.connectedPeers(forBrowserPID: dialog.pid, bundleIdentifier: dialog.bundleIdentifier)
        let origin = RequestOriginFormatter.summarize(currentPeers: peers, baselineKeys: [])
        let err = scanner.pressButton(dialog.allowButton)
        if err == .success {
            logger.log(
                level: "APPROVED",
                "CLI --once 已点击「\(dialog.match.allowButtonLabel)」| 来源：\(origin.detailedDescription) | 规则：\(dialog.match.matchedRule) | pid=\(dialog.pid)",
                countAsApproval: true
            )
            print("PRESSED: pid=\(dialog.pid) button=\(dialog.match.allowButtonLabel) rule=\(dialog.match.matchedRule) origin=\(origin.detailedDescription)")
        } else {
            fputs("FAILED: AXPress returned \(err.rawValue)\n", stderr)
            exit(1)
        }
    }
}

let args = Array(CommandLine.arguments.dropFirst())
if args.contains("--help") || args.contains("-h") {
    printUsage()
    exit(0)
} else if args.contains("--status") {
    runStatus()
    exit(0)
} else if args.contains("--inspect") {
    runInspect()
    exit(0)
} else if args.contains("--once") {
    runOnce()
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = MenuBarAppDelegate()
    app.delegate = delegate
    app.run()
}
