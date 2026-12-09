import AppKit
import ChromeAutoApproveCore
import Foundation
import UserNotifications

@MainActor
final class ApproveController: NSObject {
    private struct DialogAttemptState {
        let firstSeenAt: Date
        let matchedRule: String
        let buttonLabel: String
        var lastAttemptAt: Date?
        var attempts: Int = 0
        var gaveUp: Bool = false
    }

    let configStore: ConfigStore
    let logger: AuditLogger
    let launchAgent: LaunchAgentManager
    private let scanner = AXScanner()

    private(set) var config: AppConfig
    private(set) var isTrusted: Bool = false
    private(set) var detectedClients: [DetectedClientProcess] = []

    private var activeDialogs: [String: DialogAttemptState] = [:]
    private var scanTimer: Timer?
    private var clientGuardTimer: Timer?
    private var lastGuardSkipLogAt: Date = .distantPast
    private var lastAutoDisableNotified: Date?

    var onStateChanged: (() -> Void)?

    init(
        configStore: ConfigStore = ConfigStore(),
        logger: AuditLogger = AuditLogger(),
        launchAgent: LaunchAgentManager = LaunchAgentManager()
    ) {
        self.configStore = configStore
        self.logger = logger
        self.launchAgent = launchAgent
        self.config = configStore.load()
        super.init()
    }

    func start() {
        isTrusted = AXScanner.isTrusted(prompt: false)
        refreshDetectedClients()

        if !isTrusted {
            logger.log(level: "WARN", "尚未获得 macOS 辅助功能权限，请在系统设置中授权 ChromeAutoApprove。")
        } else {
            logger.log(level: "INFO", "ChromeAutoApprove 已启动（当前状态：\(config.effectivelyEnabled() ? "开启" : "暂停")）。")
        }

        requestNotificationPermissionIfBundled()
        observeWorkspaceEvents()
        restartTimers()
        onStateChanged?()
    }

    func stop() {
        scanTimer?.invalidate()
        scanTimer = nil
        clientGuardTimer?.invalidate()
        clientGuardTimer = nil
    }

    func setEnabled(_ enabled: Bool, durationMinutes: Int? = nil) {
        config.isEnabled = enabled
        if enabled, let minutes = durationMinutes {
            config.autoDisableAt = Date().addingTimeInterval(TimeInterval(minutes * 60))
            logger.log(level: "INFO", "已开启临时自动批准（\(minutes) 分钟）。")
        } else if enabled {
            config.autoDisableAt = nil
            logger.log(level: "INFO", "已开启持续自动批准。")
        } else {
            config.autoDisableAt = nil
            activeDialogs.removeAll()
            logger.log(level: "INFO", "已暂停自动批准。")
        }
        persistConfig()
        restartTimers()
        onStateChanged?()
    }

    func toggleRequireAutomationClient() {
        config.requireAutomationClientRunning.toggle()
        logger.log(
            level: "INFO",
            "仅本机 MCP/自动化客户端运行时放行：\(config.requireAutomationClientRunning ? "已开启" : "已关闭")"
        )
        persistConfig()
        refreshDetectedClients()
        onStateChanged?()
    }

    func toggleNotifyOnApprove() {
        config.notifyOnApprove.toggle()
        persistConfig()
        onStateChanged?()
    }

    func toggleLaunchAgent() {
        do {
            if launchAgent.isInstalled() {
                try launchAgent.uninstall()
                logger.log(level: "INFO", "已关闭开机自启（LaunchAgent 已卸载）。")
            } else {
                try launchAgent.install()
                logger.log(level: "INFO", "已开启开机自启（LaunchAgent 已写入 \(launchAgent.plistURL.path)）。")
            }
        } catch {
            logger.log(level: "ERROR", "切换开机自启失败：\(error.localizedDescription)")
            showAlert(title: "切换开机自启失败", message: error.localizedDescription)
        }
        onStateChanged?()
    }

    func promptAccessibilityPermission() {
        isTrusted = AXScanner.isTrusted(prompt: true)
        if !isTrusted {
            AXScanner.openAccessibilitySettings()
        }
        onStateChanged?()
    }

    func runDiagnosticSnapshot() {
        isTrusted = AXScanner.isTrusted(prompt: false)
        guard isTrusted else {
            showAlert(
                title: "缺少辅助功能权限",
                message: "请先在「系统设置 -> 隐私与安全性 -> 辅助功能」中允许 ChromeAutoApprove。"
            )
            AXScanner.openAccessibilitySettings()
            return
        }

        let summaries = scanner.inspectChromeNativeDialogs(bundleIDs: config.browserBundleIDs)
        logger.log(level: "DIAG", "手动诊断完成：检测到 \(summaries.count) 个 Chrome 原生窗口/弹窗容器。")
        for (idx, item) in summaries.enumerated() {
            let btns = item.buttons.map { "\($0.title.isEmpty ? $0.descriptionText : $0.title)(\($0.enabled ? "on" : "off"))" }
                .joined(separator: ", ")
            let textPreview = item.texts.prefix(3).joined(separator: " | ")
            let matchDesc = item.match.map { "MATCH(\($0.matchedRule) -> \($0.allowButtonLabel))" } ?? "no-match"
            logger.log(
                level: "DIAG",
                "  [\(idx + 1)] pid=\(item.pid) role=\(item.containerRole)/\(item.containerSubrole) title=\"\(item.windowTitle)\" buttons=[\(btns)] match=\(matchDesc) texts=\"\(textPreview)\""
            )
        }
        openLogFile()
    }

    func openLogFile() {
        if !FileManager.default.fileExists(atPath: logger.logURL.path) {
            logger.log(level: "INFO", "初始化日志文件。")
        }
        NSWorkspace.shared.open(logger.logURL)
    }

    func openConfigFile() {
        _ = configStore.load()
        NSWorkspace.shared.open(configStore.configURL)
    }

    // MARK: - Scanning loop

    private func observeWorkspaceEvents() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            Task { @MainActor [weak self] in
                guard let self, let bundleID else { return }
                if self.config.browserBundleIDs.contains(bundleID) {
                    self.performScanTick()
                }
            }
        }
    }

    private func restartTimers() {
        scanTimer?.invalidate()
        clientGuardTimer?.invalidate()

        let interval = max(0.2, Double(config.pollIntervalMs) / 1000.0)
        scanTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.performScanTick()
            }
        }

        clientGuardTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshPeriodicStatus()
            }
        }
    }

    private func refreshPeriodicStatus() {
        let prevTrusted = isTrusted
        isTrusted = AXScanner.isTrusted(prompt: false)
        refreshDetectedClients()

        // Check timed auto-disable expiration
        if config.isEnabled, let deadline = config.autoDisableAt, Date() >= deadline {
            config.isEnabled = false
            config.autoDisableAt = nil
            activeDialogs.removeAll()
            persistConfig()
            if lastAutoDisableNotified != deadline {
                lastAutoDisableNotified = deadline
                logger.log(level: "INFO", "临时开启时间已到，自动批准已自动暂停。")
                sendNotification(title: "ChromeAutoApprove 已自动暂停", body: "临时开启时长已结束。")
            }
            onStateChanged?()
            return
        }

        if prevTrusted != isTrusted {
            logger.log(
                level: "INFO",
                isTrusted ? "已检测到 macOS 辅助功能权限生效。" : "辅助功能权限已撤销。"
            )
            onStateChanged?()
        } else if config.autoDisableAt != nil {
            onStateChanged?()
        }
    }

    private func refreshDetectedClients() {
        detectedClients = ClientProcessGuard.detectRunningClients(keywords: config.allowedClientKeywords)
    }

    private func performScanTick() {
        let now = Date()

        // Check timed expiry immediately
        if config.isEnabled, let deadline = config.autoDisableAt, now >= deadline {
            refreshPeriodicStatus()
            return
        }

        guard config.effectivelyEnabled(now: now) else { return }

        if !isTrusted {
            isTrusted = AXScanner.isTrusted(prompt: false)
            if isTrusted {
                onStateChanged?()
            } else {
                return
            }
        }

        let matchedDialogs = scanner.findMatchingDialogs(bundleIDs: config.browserBundleIDs)
        let currentFingerprints = Set(matchedDialogs.map(\.fingerprint))

        // 1. Detect dialogs that disappeared after we pressed Allow -> confirmed approved!
        var confirmedAny = false
        for (fingerprint, state) in activeDialogs where !currentFingerprints.contains(fingerprint) {
            if state.attempts > 0 {
                logger.log(
                    level: "APPROVED",
                    "已自动批准 Chrome 远程调试弹窗（按钮：\(state.buttonLabel)，规则：\(state.matchedRule)，尝试：\(state.attempts) 次）",
                    countAsApproval: true
                )
                if config.notifyOnApprove {
                    sendNotification(
                        title: "已自动批准 Chrome 远程调试",
                        body: "点击了「\(state.buttonLabel)」（\(state.matchedRule)）"
                    )
                }
                confirmedAny = true
            }
            activeDialogs.removeValue(forKey: fingerprint)
        }
        if confirmedAny {
            onStateChanged?()
        }

        guard !matchedDialogs.isEmpty else { return }

        // 2. Enforce optional local automation client guard
        if config.requireAutomationClientRunning {
            refreshDetectedClients()
            if detectedClients.isEmpty {
                if now.timeIntervalSince(lastGuardSkipLogAt) > 10 {
                    lastGuardSkipLogAt = now
                    logger.log(
                        level: "GUARD",
                        "检测到 Chrome 远程调试弹窗，但未发现本机白名单自动化进程（\(config.allowedClientKeywords.joined(separator: ", "))），已跳过自动批准。"
                    )
                }
                return
            }
        }

        let settleSeconds = Double(config.settleDelayMs) / 1000.0
        let retrySeconds = Double(config.retryIntervalMs) / 1000.0

        for dialog in matchedDialogs {
            var state = activeDialogs[dialog.fingerprint] ?? DialogAttemptState(
                firstSeenAt: now,
                matchedRule: dialog.match.matchedRule,
                buttonLabel: dialog.match.allowButtonLabel
            )

            if state.gaveUp {
                activeDialogs[dialog.fingerprint] = state
                continue
            }

            // Respect Chromium's ~500ms input protection window on newly opened security dialogs.
            if now.timeIntervalSince(state.firstSeenAt) < settleSeconds {
                activeDialogs[dialog.fingerprint] = state
                continue
            }

            if state.attempts >= config.maxRetriesPerDialog {
                state.gaveUp = true
                activeDialogs[dialog.fingerprint] = state
                logger.log(
                    level: "WARN",
                    "连续尝试点击「\(dialog.match.allowButtonLabel)」\(state.attempts) 次后弹窗仍未关闭，已停止重试（请检查 Chrome 弹窗是否需手动处理）。"
                )
                continue
            }

            if let lastAttempt = state.lastAttemptAt, now.timeIntervalSince(lastAttempt) < retrySeconds {
                activeDialogs[dialog.fingerprint] = state
                continue
            }

            let err = scanner.pressButton(dialog.allowButton)
            state.attempts += 1
            state.lastAttemptAt = now
            activeDialogs[dialog.fingerprint] = state

            if err != .success {
                logger.log(
                    level: "WARN",
                    "执行 AXPress 失败（AXError=\(err.rawValue)，第 \(state.attempts) 次，按钮：\(dialog.match.allowButtonLabel)）。"
                )
            } else if state.attempts == 1 {
                let clientInfo = detectedClients.first.map { "\($0.matchedKeyword)(pid=\($0.pid))" } ?? "无进程限制"
                logger.log(
                    level: "INFO",
                    "触发自动批准：pid=\(dialog.pid) 按钮=\(dialog.match.allowButtonLabel) 规则=\(dialog.match.matchedRule) 触发校验=\(clientInfo)"
                )
            }
        }
    }

    // MARK: - Helpers

    private func persistConfig() {
        do {
            try configStore.save(config)
        } catch {
            logger.log(level: "ERROR", "保存配置失败：\(error.localizedDescription)")
        }
    }

    private func requestNotificationPermissionIfBundled() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    private func sendNotification(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    private func showAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "确定")
        alert.runModal()
    }
}

@MainActor
final class MenuBarAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let controller = ApproveController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bundleID = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !others.isEmpty {
                NSApp.terminate(nil)
                return
            }
        }

        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        controller.onStateChanged = { [weak self] in
            self?.updateStatusIcon()
        }
        controller.start()
        updateStatusIcon()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.stop()
    }

    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu(menu)
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let symbolName: String
        let tooltip: String

        if !controller.isTrusted {
            symbolName = "exclamationmark.shield"
            tooltip = "ChromeAutoApprove：需要辅助功能权限"
        } else if controller.config.effectivelyEnabled() {
            symbolName = "checkmark.shield.fill"
            tooltip = "ChromeAutoApprove：自动批准已开启"
        } else {
            symbolName = "shield.slash"
            tooltip = "ChromeAutoApprove：已暂停"
        }

        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip) {
            image.isTemplate = true
            button.image = image
            button.title = ""
        } else {
            button.title = controller.config.effectivelyEnabled() ? "CA✓" : "CA"
        }
        button.toolTip = tooltip
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        // Status header
        let statusText: String
        if !controller.isTrusted {
            statusText = "状态：缺少辅助功能权限"
        } else if controller.config.effectivelyEnabled() {
            if let rem = controller.config.remainingSeconds() {
                let mins = max(1, (rem + 59) / 60)
                statusText = "状态：已开启（剩余约 \(mins) 分钟）"
            } else {
                statusText = "状态：已开启（持续）"
            }
        } else {
            statusText = "状态：已暂停"
        }
        let headerItem = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)

        if !controller.isTrusted {
            let permItem = NSMenuItem(
                title: "⚠️ 立即授权辅助功能权限...",
                action: #selector(handleRequestPermission),
                keyEquivalent: ""
            )
            permItem.target = self
            menu.addItem(permItem)
        }

        menu.addItem(.separator())

        // Main ON/OFF controls
        let isEnabled = controller.config.effectivelyEnabled()
        let toggleItem = NSMenuItem(
            title: isEnabled ? "暂停自动批准" : "开启自动批准（持续）",
            action: #selector(handleToggleMain),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let temp30Item = NSMenuItem(
            title: "临时开启 30 分钟",
            action: #selector(handleEnable30Min),
            keyEquivalent: ""
        )
        temp30Item.target = self
        menu.addItem(temp30Item)

        let temp120Item = NSMenuItem(
            title: "临时开启 2 小时",
            action: #selector(handleEnable120Min),
            keyEquivalent: ""
        )
        temp120Item.target = self
        menu.addItem(temp120Item)

        menu.addItem(.separator())

        // Safety & behavior options
        let clientGuardItem = NSMenuItem(
            title: "仅本机 MCP/自动化运行时放行",
            action: #selector(handleToggleClientGuard),
            keyEquivalent: ""
        )
        clientGuardItem.target = self
        clientGuardItem.state = controller.config.requireAutomationClientRunning ? .on : .off
        menu.addItem(clientGuardItem)

        let clientCount = controller.detectedClients.count
        let clientSummaryTitle: String
        if clientCount > 0 {
            let uniqueNames = Array(Set(controller.detectedClients.map(\.matchedKeyword))).sorted().joined(separator: ", ")
            clientSummaryTitle = "  ↳ 已检测到 \(clientCount) 个进程（\(uniqueNames)）"
        } else {
            clientSummaryTitle = "  ↳ 当前未检测到白名单自动化进程"
        }
        let clientInfoItem = NSMenuItem(title: clientSummaryTitle, action: nil, keyEquivalent: "")
        clientInfoItem.isEnabled = false
        menu.addItem(clientInfoItem)

        let notifyItem = NSMenuItem(
            title: "批准后发送系统通知",
            action: #selector(handleToggleNotify),
            keyEquivalent: ""
        )
        notifyItem.target = self
        notifyItem.state = controller.config.notifyOnApprove ? .on : .off
        menu.addItem(notifyItem)

        let launchAgentItem = NSMenuItem(
            title: "开机自启（LaunchAgent）",
            action: #selector(handleToggleLaunchAgent),
            keyEquivalent: ""
        )
        launchAgentItem.target = self
        launchAgentItem.state = controller.launchAgent.isInstalled() ? .on : .off
        menu.addItem(launchAgentItem)

        menu.addItem(.separator())

        // Audit & recent logs
        let count = controller.logger.todayApprovalCount()
        let recentItem = NSMenuItem(title: "今日已批准：\(count) 次（最近记录）", action: nil, keyEquivalent: "")
        let recentSubmenu = NSMenu()
        let records = controller.logger.recent(limit: 10)
        if records.isEmpty {
            let empty = NSMenuItem(title: "暂无记录", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            recentSubmenu.addItem(empty)
        } else {
            for rec in records {
                let ts = controller.logger.formatTimestamp(rec.timestamp)
                let shortMsg = rec.message.count > 72 ? String(rec.message.prefix(72)) + "…" : rec.message
                let item = NSMenuItem(title: "[\(ts)] [\(rec.level)] \(shortMsg)", action: nil, keyEquivalent: "")
                item.isEnabled = false
                recentSubmenu.addItem(item)
            }
        }
        recentItem.submenu = recentSubmenu
        menu.addItem(recentItem)

        let openLogItem = NSMenuItem(title: "打开日志文件", action: #selector(handleOpenLog), keyEquivalent: "")
        openLogItem.target = self
        menu.addItem(openLogItem)

        let openCfgItem = NSMenuItem(title: "编辑配置文件 (config.json)", action: #selector(handleOpenConfig), keyEquivalent: "")
        openCfgItem.target = self
        menu.addItem(openCfgItem)

        let diagItem = NSMenuItem(title: "诊断当前 Chrome 原生弹窗", action: #selector(handleDiagnostic), keyEquivalent: "")
        diagItem.target = self
        menu.addItem(diagItem)

        if controller.isTrusted {
            let permSettingsItem = NSMenuItem(
                title: "打开辅助功能设置...",
                action: #selector(handleRequestPermission),
                keyEquivalent: ""
            )
            permSettingsItem.target = self
            menu.addItem(permSettingsItem)
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 ChromeAutoApprove", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func handleToggleMain() {
        controller.setEnabled(!controller.config.effectivelyEnabled())
    }

    @objc private func handleEnable30Min() {
        controller.setEnabled(true, durationMinutes: 30)
    }

    @objc private func handleEnable120Min() {
        controller.setEnabled(true, durationMinutes: 120)
    }

    @objc private func handleToggleClientGuard() {
        controller.toggleRequireAutomationClient()
    }

    @objc private func handleToggleNotify() {
        controller.toggleNotifyOnApprove()
    }

    @objc private func handleToggleLaunchAgent() {
        controller.toggleLaunchAgent()
    }

    @objc private func handleRequestPermission() {
        controller.promptAccessibilityPermission()
    }

    @objc private func handleOpenLog() {
        controller.openLogFile()
    }

    @objc private func handleOpenConfig() {
        controller.openConfigFile()
    }

    @objc private func handleDiagnostic() {
        controller.runDiagnosticSnapshot()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}
