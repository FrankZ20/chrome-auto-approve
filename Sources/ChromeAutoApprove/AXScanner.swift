import AppKit
import ApplicationServices
import ChromeAutoApproveCore
import Foundation

struct MatchedAXDialog {
    let fingerprint: String
    let pid: pid_t
    let bundleIdentifier: String
    let snapshot: DialogSnapshot
    let match: DialogMatchResult
    let allowButton: AXUIElement
}

struct InspectableWindowSummary {
    let pid: pid_t
    let bundleIdentifier: String
    let containerRole: String
    let containerSubrole: String
    let windowTitle: String
    let texts: [String]
    let buttons: [DialogButtonSnapshot]
    let match: DialogMatchResult?
}

final class AXScanner {
    private static let ignoredTraversalRoles: Set<String> = [
        "AXWebArea",
        "AXMenuBar",
        "AXMenu",
        "AXTabGroup",
        "AXToolbar"
    ]

    private static let nestedDialogRoles: Set<String> = [
        "AXSheet",
        "AXDialog",
        "AXPopover",
        "AXWindow"
    ]

    static func isTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let key = "AXTrustedCheckOptionPrompt" as CFString
            let options = [key: true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func runningBrowsers(bundleIDs: [String]) -> [NSRunningApplication] {
        let allowed = Set(bundleIDs)
        return NSWorkspace.shared.runningApplications.filter { app in
            guard let bid = app.bundleIdentifier else { return false }
            return allowed.contains(bid) && !app.isTerminated
        }
    }

    func findMatchingDialogs(bundleIDs: [String]) -> [MatchedAXDialog] {
        guard AXScanner.isTrusted(prompt: false) else { return [] }

        var results: [MatchedAXDialog] = []
        var seenFingerprints = Set<String>()

        for app in AXScanner.runningBrowsers(bundleIDs: bundleIDs) {
            let pid = app.processIdentifier
            let bid = app.bundleIdentifier ?? "unknown"
            let axApp = AXUIElementCreateApplication(pid)

            let containers = candidateContainers(for: axApp)
            for container in containers {
                let (snapshot, buttonElements) = extractSnapshot(from: container)
                guard let match = DialogMatcher.match(snapshot),
                      match.allowButtonIndex < buttonElements.count
                else {
                    continue
                }

                let frameDesc = frameSignature(of: container)
                let fingerprint = "\(pid)|\(snapshot.containerRole)|\(snapshot.containerSubrole)|\(snapshot.windowTitle)|\(frameDesc)|\(match.allowButtonLabel)"
                guard !seenFingerprints.contains(fingerprint) else { continue }
                seenFingerprints.insert(fingerprint)

                results.append(
                    MatchedAXDialog(
                        fingerprint: fingerprint,
                        pid: pid,
                        bundleIdentifier: bid,
                        snapshot: snapshot,
                        match: match,
                        allowButton: buttonElements[match.allowButtonIndex]
                    )
                )
            }
        }
        return results
    }

    func inspectChromeNativeDialogs(bundleIDs: [String]) -> [InspectableWindowSummary] {
        guard AXScanner.isTrusted(prompt: false) else { return [] }

        var summaries: [InspectableWindowSummary] = []
        for app in AXScanner.runningBrowsers(bundleIDs: bundleIDs) {
            let pid = app.processIdentifier
            let bid = app.bundleIdentifier ?? "unknown"
            let axApp = AXUIElementCreateApplication(pid)

            let containers = candidateContainers(for: axApp)
            for container in containers {
                let (snapshot, _) = extractSnapshot(from: container)
                if snapshot.texts.isEmpty && snapshot.buttons.isEmpty && snapshot.windowTitle.isEmpty {
                    continue
                }
                let match = DialogMatcher.match(snapshot)
                summaries.append(
                    InspectableWindowSummary(
                        pid: pid,
                        bundleIdentifier: bid,
                        containerRole: snapshot.containerRole,
                        containerSubrole: snapshot.containerSubrole,
                        windowTitle: snapshot.windowTitle,
                        texts: snapshot.texts,
                        buttons: snapshot.buttons,
                        match: match
                    )
                )
            }
        }
        return summaries
    }

    func pressButton(_ button: AXUIElement) -> AXError {
        AXUIElementPerformAction(button, kAXPressAction as CFString)
    }

    // MARK: - Container discovery

    private func candidateContainers(for axApp: AXUIElement) -> [AXUIElement] {
        var containers: [AXUIElement] = []

        if let focusedWindow = copyElementAttribute(axApp, kAXFocusedWindowAttribute as CFString) {
            appendWindowAndNestedDialogs(focusedWindow, into: &containers)
        }

        if let windows = copyElementArrayAttribute(axApp, kAXWindowsAttribute as CFString) {
            for window in windows {
                appendWindowAndNestedDialogs(window, into: &containers)
            }
        }

        // Deduplicate AXUIElement references via CFEqual (focusedWindow is also present in AXWindows)
        var unique: [AXUIElement] = []
        for candidate in containers {
            if !unique.contains(where: { CFEqual($0, candidate) }) {
                unique.append(candidate)
            }
        }
        return unique
    }

    private func appendWindowAndNestedDialogs(_ window: AXUIElement, into containers: inout [AXUIElement]) {
        // 1. Explicit sheets attached to the window
        if let sheets = copyElementArrayAttribute(window, "AXSheets" as CFString) {
            containers.append(contentsOf: sheets)
        }

        // 2. Shallow search for nested sheet/dialog/popover/child-window nodes
        collectNestedDialogs(from: window, depth: 0, maxDepth: 4, into: &containers)

        // 3. Evaluate the window itself (extractSnapshot still skips AXWebArea/AXToolbar/AXTabGroup)
        containers.append(window)
    }

    private func collectNestedDialogs(
        from element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        into containers: inout [AXUIElement]
    ) {
        guard depth < maxDepth else { return }
        guard let children = copyElementArrayAttribute(element, kAXChildrenAttribute as CFString) else {
            return
        }

        for child in children {
            let role = copyStringAttribute(child, kAXRoleAttribute as CFString) ?? ""
            if Self.ignoredTraversalRoles.contains(role) {
                continue
            }
            if Self.nestedDialogRoles.contains(role) {
                containers.append(child)
            }
            collectNestedDialogs(from: child, depth: depth + 1, maxDepth: maxDepth, into: &containers)
        }
    }

    // MARK: - Snapshot extraction (strictly excluding AXWebArea)

    private func extractSnapshot(from container: AXUIElement) -> (DialogSnapshot, [AXUIElement]) {
        let role = copyStringAttribute(container, kAXRoleAttribute as CFString) ?? ""
        let subrole = copyStringAttribute(container, kAXSubroleAttribute as CFString) ?? ""
        let windowTitle = copyStringAttribute(container, kAXTitleAttribute as CFString) ?? ""

        if Self.ignoredTraversalRoles.contains(role) {
            return (
                DialogSnapshot(
                    containerRole: role,
                    containerSubrole: subrole,
                    windowTitle: windowTitle,
                    texts: [],
                    buttons: [],
                    containsWebArea: role == "AXWebArea"
                ),
                []
            )
        }

        var texts: [String] = []
        var seenTexts = Set<String>()
        var buttons: [DialogButtonSnapshot] = []
        var buttonElements: [AXUIElement] = []
        var visitedCount = 0
        let maxNodes = 320
        let maxDepth = 14

        func recordText(_ raw: String?) {
            guard let raw else { return }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seenTexts.contains(trimmed) else { return }
            seenTexts.insert(trimmed)
            texts.append(trimmed)
        }

        func walk(_ element: AXUIElement, depth: Int) {
            guard depth <= maxDepth, visitedCount < maxNodes else { return }
            visitedCount += 1

            let nodeRole = copyStringAttribute(element, kAXRoleAttribute as CFString) ?? ""
            if Self.ignoredTraversalRoles.contains(nodeRole) {
                return
            }

            let title = copyStringAttribute(element, kAXTitleAttribute as CFString)
            let desc = copyStringAttribute(element, kAXDescriptionAttribute as CFString)
            let value = copyStringAttribute(element, kAXValueAttribute as CFString)

            if nodeRole == (kAXButtonRole as String) {
                let enabled = copyBoolAttribute(element, kAXEnabledAttribute as CFString) ?? true
                let snapshot = DialogButtonSnapshot(
                    index: buttons.count,
                    title: title ?? "",
                    descriptionText: desc ?? "",
                    enabled: enabled
                )
                buttons.append(snapshot)
                buttonElements.append(element)
            } else {
                recordText(title)
                recordText(value)
                recordText(desc)
            }

            if let children = copyElementArrayAttribute(element, kAXChildrenAttribute as CFString) {
                for child in children {
                    if visitedCount >= maxNodes { break }
                    walk(child, depth: depth + 1)
                }
            }
        }

        walk(container, depth: 0)

        let snapshot = DialogSnapshot(
            containerRole: role,
            containerSubrole: subrole,
            windowTitle: windowTitle,
            texts: texts,
            buttons: buttons,
            containsWebArea: false
        )
        return (snapshot, buttonElements)
    }

    // MARK: - AX attribute helpers

    private func copyStringAttribute(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let value else { return nil }
        if let str = value as? String {
            return str
        }
        return nil
    }

    private func copyBoolAttribute(_ element: AXUIElement, _ attribute: CFString) -> Bool? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let value else { return nil }
        if let num = value as? NSNumber {
            return num.boolValue
        }
        return nil
    }

    private func copyElementAttribute(_ element: AXUIElement, _ attribute: CFString) -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let value else { return nil }
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func copyElementArrayAttribute(_ element: AXUIElement, _ attribute: CFString) -> [AXUIElement]? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let array = value as? [AnyObject] else { return nil }
        var elements: [AXUIElement] = []
        elements.reserveCapacity(array.count)
        for item in array {
            if CFGetTypeID(item) == AXUIElementGetTypeID() {
                elements.append(unsafeDowncast(item, to: AXUIElement.self))
            }
        }
        return elements
    }

    private func frameSignature(of element: AXUIElement) -> String {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        var point = CGPoint.zero
        var size = CGSize.zero

        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
           let posVal = posRef, CFGetTypeID(posVal) == AXValueGetTypeID() {
            AXValueGetValue(unsafeDowncast(posVal, to: AXValue.self), .cgPoint, &point)
        }
        if AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
           let sizeVal = sizeRef, CFGetTypeID(sizeVal) == AXValueGetTypeID() {
            AXValueGetValue(unsafeDowncast(sizeVal, to: AXValue.self), .cgSize, &size)
        }
        return "\(Int(point.x.rounded()))x\(Int(point.y.rounded())):\(Int(size.width.rounded()))x\(Int(size.height.rounded()))"
    }
}
