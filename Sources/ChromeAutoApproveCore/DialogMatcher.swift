import Foundation

public struct DialogButtonSnapshot: Equatable, Sendable {
    public let index: Int
    public let title: String
    public let descriptionText: String
    public let enabled: Bool

    public init(index: Int, title: String, descriptionText: String = "", enabled: Bool = true) {
        self.index = index
        self.title = title
        self.descriptionText = descriptionText
        self.enabled = enabled
    }

    public var normalizedLabels: [String] {
        [title, descriptionText]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

public struct DialogSnapshot: Equatable, Sendable {
    public let containerRole: String
    public let containerSubrole: String
    public let windowTitle: String
    public let texts: [String]
    public let buttons: [DialogButtonSnapshot]
    public let containsWebArea: Bool

    public init(
        containerRole: String,
        containerSubrole: String = "",
        windowTitle: String = "",
        texts: [String],
        buttons: [DialogButtonSnapshot],
        containsWebArea: Bool = false
    ) {
        self.containerRole = containerRole
        self.containerSubrole = containerSubrole
        self.windowTitle = windowTitle
        self.texts = texts
        self.buttons = buttons
        self.containsWebArea = containsWebArea
    }

    public var combinedText: String {
        ([windowTitle] + texts)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

public struct DialogMatchResult: Equatable, Sendable {
    public let allowButtonIndex: Int
    public let allowButtonLabel: String
    public let matchedRule: String

    public init(allowButtonIndex: Int, allowButtonLabel: String, matchedRule: String) {
        self.allowButtonIndex = allowButtonIndex
        self.allowButtonLabel = allowButtonLabel
        self.matchedRule = matchedRule
    }
}

public enum DialogMatcher {
    /// Roles that must NEVER be traversed when searching for Chrome's native remote debugging prompt.
    /// Skipping AXWebArea guarantees a malicious web page cannot spoof this dialog in DOM.
    public static let forbiddenRoles: Set<String> = [
        "AXWebArea",
        "AXMenuBar",
        "AXMenu",
        "AXTabGroup"
    ]

    /// Exact title / body signatures extracted from Chrome's locale.pak (en, zh-CN, zh-TW).
    private static let strongSignatures: [(name: String, substrings: [String])] = [
        ("zh-CN title", ["要允许远程调试吗"]),
        ("zh-CN body", ["一款外部应用请求完全控制此 Chrome 会话", "请求完全控制此 Chrome 会话"]),
        ("en title", ["allow remote debugging?"]),
        ("en body", ["an external app wants full control over this chrome session"]),
        ("zh-TW title", ["允許遠端偵錯嗎"]),
        ("zh-TW body", ["外部應用程式要求取得這個 chrome 工作階段的完整權限"])
    ]

    /// Exact confirm button labels (case-insensitive after trimming).
    private static let allowButtonLabels: Set<String> = [
        "allow",
        "允许",
        "允許"
    ]

    /// Sibling negative button labels required alongside Allow so we never click single-button notices.
    private static let rejectButtonLabels: Set<String> = [
        "cancel",
        "deny",
        "don't allow",
        "don’t allow",
        "block",
        "取消",
        "拒绝",
        "不允许",
        "拒絕",
        "不允許"
    ]

    public static func match(_ snapshot: DialogSnapshot) -> DialogMatchResult? {
        // Hard safety guard: never match a container that represents or came from web content.
        if snapshot.containsWebArea || forbiddenRoles.contains(snapshot.containerRole) {
            return nil
        }

        let normalizedText = snapshot.combinedText.lowercased()
        guard !normalizedText.isEmpty else {
            return nil
        }

        // Verify dialog text matches Chrome's remote debugging consent prompt.
        var matchedRuleName: String?
        for sig in strongSignatures {
            if sig.substrings.contains(where: { normalizedText.contains($0.lowercased()) }) {
                matchedRuleName = sig.name
                break
            }
        }
        guard let matchedRule = matchedRuleName else {
            return nil
        }

        // Verify a sibling cancel/deny button exists in the same dialog.
        let hasRejectButton = snapshot.buttons.contains { btn in
            btn.normalizedLabels.contains { rejectButtonLabels.contains($0.lowercased()) }
        }
        guard hasRejectButton else {
            return nil
        }

        // Locate an enabled Allow button with an exact label match.
        guard let allowBtn = snapshot.buttons.first(where: { btn in
            btn.enabled && btn.normalizedLabels.contains { allowButtonLabels.contains($0.lowercased()) }
        }) else {
            return nil
        }

        let label = allowBtn.normalizedLabels.first ?? allowBtn.title
        return DialogMatchResult(
            allowButtonIndex: allowBtn.index,
            allowButtonLabel: label,
            matchedRule: matchedRule
        )
    }
}
