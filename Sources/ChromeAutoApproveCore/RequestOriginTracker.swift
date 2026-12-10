import Darwin
import Foundation

public struct ProcessAncestor: Equatable, Sendable {
    public let pid: pid_t
    public let name: String
    public let commandLine: String

    public init(pid: pid_t, name: String, commandLine: String) {
        self.pid = pid
        self.name = name
        self.commandLine = commandLine
    }
}

public struct DevToolsPeerConnection: Equatable, Hashable, Sendable {
    public let pid: pid_t
    public let localPort: UInt16
    public let chromePort: UInt16
    public let processName: String
    public let commandLine: String
    public let cwd: String?
    public let ancestors: [ProcessAncestor]

    public init(
        pid: pid_t,
        localPort: UInt16,
        chromePort: UInt16,
        processName: String,
        commandLine: String,
        cwd: String? = nil,
        ancestors: [ProcessAncestor] = []
    ) {
        self.pid = pid
        self.localPort = localPort
        self.chromePort = chromePort
        self.processName = processName
        self.commandLine = commandLine
        self.cwd = cwd
        self.ancestors = ancestors
    }

    /// Unique key for a specific TCP connection instance (used to detect newly arrived requests).
    public var connectionKey: String {
        "\(pid):\(localPort)->\(chromePort)"
    }

    public static func == (lhs: DevToolsPeerConnection, rhs: DevToolsPeerConnection) -> Bool {
        lhs.pid == rhs.pid &&
            lhs.localPort == rhs.localPort &&
            lhs.chromePort == rhs.chromePort &&
            lhs.processName == rhs.processName &&
            lhs.commandLine == rhs.commandLine &&
            lhs.cwd == rhs.cwd &&
            lhs.ancestors == rhs.ancestors
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(pid)
        hasher.combine(localPort)
        hasher.combine(chromePort)
    }

    public func matchesKeywords(_ keywords: [String]) -> String? {
        let normalized = keywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !normalized.isEmpty else { return nil }

        let corpus = ([processName, commandLine] + ancestors.flatMap { [$0.name, $0.commandLine] })
            .joined(separator: " ")
            .lowercased()
        return normalized.first(where: { corpus.contains($0) })
    }
}

public struct RequestOriginSummary: Equatable, Sendable {
    public let peers: [DevToolsPeerConnection]
    public let isNewlyDetected: Bool
    public let shortDescription: String
    public let detailedDescription: String

    public init(
        peers: [DevToolsPeerConnection],
        isNewlyDetected: Bool,
        shortDescription: String,
        detailedDescription: String
    ) {
        self.peers = peers
        self.isNewlyDetected = isNewlyDetected
        self.shortDescription = shortDescription
        self.detailedDescription = detailedDescription
    }
}

public enum RequestOriginFormatter {
    private static let noiseProcessNames: Set<String> = [
        "launchd",
        "login",
        "sh",
        "bash",
        "zsh",
        "fish",
        "-sh",
        "-bash",
        "-zsh",
        "-fish",
        "env",
        "npm",
        "npx"
    ]

    public static func cleanDisplayName(name: String, commandLine: String) -> String {
        let trimmedCmd = commandLine.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstToken = trimmedCmd.split(separator: " ").first.map(String.init) ?? ""
        let lowerCmd = trimmedCmd.lowercased()

        // Prefer recognizable tool names from commandLine when process name is generic (e.g. "node", "python3")
        if lowerCmd.contains("chrome-devtools-mcp") {
            return "chrome-devtools-mcp"
        }
        if lowerCmd.contains("playwright") {
            return "playwright"
        }
        if lowerCmd.contains("puppeteer") {
            return "puppeteer"
        }
        if lowerCmd.contains("browser-use") {
            return "browser-use"
        }

        let baseName: String
        if !name.isEmpty {
            baseName = name
        } else if !firstToken.isEmpty {
            baseName = URL(fileURLWithPath: firstToken).lastPathComponent
        } else {
            baseName = "unknown"
        }

        // Normalize macOS .app path names like "/Applications/Ghostty.app/Contents/MacOS/ghostty"
        if firstToken.contains(".app/") {
            let comps = firstToken.split(separator: "/")
            if let appComp = comps.first(where: { $0.hasSuffix(".app") }) {
                return String(appComp.dropLast(4))
            }
        }

        return baseName.hasPrefix("-") ? String(baseName.dropFirst()) : baseName
    }

    public static func isNoiseAncestor(_ ancestor: ProcessAncestor) -> Bool {
        let lowerName = ancestor.name.lowercased()
        if noiseProcessNames.contains(lowerName) {
            return true
        }
        let cmdLower = ancestor.commandLine.lowercased()
        if cmdLower.hasPrefix("/usr/bin/login ") || cmdLower.hasPrefix("npm exec ") {
            return true
        }
        let base = URL(fileURLWithPath: ancestor.commandLine.split(separator: " ").first.map(String.init) ?? "")
            .lastPathComponent
            .lowercased()
        if noiseProcessNames.contains(base) {
            return true
        }
        return false
    }

    public static func formatChain(for peer: DevToolsPeerConnection, maxAncestors: Int = 2) -> String {
        let leafName = cleanDisplayName(name: peer.processName, commandLine: peer.commandLine)

        // Ancestors are ordered closest-parent -> farthest-parent; reverse to top-down order.
        var meaningfulParents: [String] = []
        for anc in peer.ancestors {
            if isNoiseAncestor(anc) { continue }
            let disp = cleanDisplayName(name: anc.name, commandLine: anc.commandLine)
            if disp.lowercased() == leafName.lowercased() { continue }
            if meaningfulParents.last?.lowercased() == disp.lowercased() { continue }
            meaningfulParents.append(disp)
            if meaningfulParents.count >= maxAncestors {
                break
            }
        }

        let parts = meaningfulParents.reversed() + [leafName]
        return parts.joined(separator: " → ")
    }

    public static func folderLabel(for cwd: String?) -> String? {
        guard let cwd, !cwd.isEmpty, cwd != "/" else { return nil }
        let last = URL(fileURLWithPath: cwd).lastPathComponent
        return last.isEmpty ? nil : last
    }

    public static func summarize(
        currentPeers: [DevToolsPeerConnection],
        baselineKeys: Set<String>
    ) -> RequestOriginSummary {
        let newPeers = currentPeers.filter { !baselineKeys.contains($0.connectionKey) }
        let targetPeers = newPeers.isEmpty ? currentPeers : newPeers
        let isNew = !newPeers.isEmpty

        guard let primary = targetPeers.first else {
            return RequestOriginSummary(
                peers: [],
                isNewlyDetected: false,
                shortDescription: "未知本机进程（未捕获到活跃调试连接）",
                detailedDescription: "未知本机进程（未捕获到活跃调试连接）"
            )
        }

        let chain = formatChain(for: primary, maxAncestors: 2)
        let fullChain = formatChain(for: primary, maxAncestors: 4)
        let folder = folderLabel(for: primary.cwd)

        let short: String
        if targetPeers.count == 1 {
            if let folder {
                short = "\(chain)（\(folder)，pid=\(primary.pid)）"
            } else {
                short = "\(chain)（pid=\(primary.pid)）"
            }
        } else {
            let extra = targetPeers.count - 1
            if let folder {
                short = "\(chain)（\(folder)）等 \(targetPeers.count) 个连接（+\(extra)）"
            } else {
                short = "\(chain) 等 \(targetPeers.count) 个连接（+\(extra)）"
            }
        }

        let detailedItems = targetPeers.map { peer -> String in
            let pChain = formatChain(for: peer, maxAncestors: 4)
            let cwdPart = peer.cwd.map { ", cwd=\($0)" } ?? ""
            let tag = isNew ? "" : "复用/活跃:"
            return "\(tag)\(pChain) (pid=\(peer.pid), \(peer.localPort)→\(peer.chromePort)\(cwdPart))"
        }
        let detailed = detailedItems.joined(separator: "; ")

        return RequestOriginSummary(
            peers: targetPeers,
            isNewlyDetected: isNew,
            shortDescription: short,
            detailedDescription: targetPeers.count == 1 && isNew
                ? "\(fullChain) (pid=\(primary.pid), \(primary.localPort)→\(primary.chromePort)\(primary.cwd.map { ", cwd=\($0)" } ?? ""))"
                : detailed
        )
    }
}

public enum RequestOriginTracker {
    private static let devToolsActivePortRelativePaths: [String: String] = [
        "com.google.Chrome": "Library/Application Support/Google/Chrome/DevToolsActivePort",
        "com.google.Chrome.beta": "Library/Application Support/Google/Chrome Beta/DevToolsActivePort",
        "com.google.Chrome.canary": "Library/Application Support/Google/Chrome Canary/DevToolsActivePort",
        "com.google.Chrome.dev": "Library/Application Support/Google/Chrome Dev/DevToolsActivePort",
        "org.chromium.Chromium": "Library/Application Support/Chromium/DevToolsActivePort"
    ]

    /// Finds all local client processes currently connected via loopback TCP to the given browser PID's DevTools port(s).
    public static func connectedPeers(
        forBrowserPID browserPID: pid_t,
        bundleIdentifier: String
    ) -> [DevToolsPeerConnection] {
        let devToolsPorts = resolveDevToolsPorts(browserPID: browserPID, bundleIdentifier: bundleIdentifier)
        guard !devToolsPorts.isEmpty else { return [] }

        // Step 1: Read Chrome's own ESTABLISHED loopback TCP sockets on those DevTools ports
        // so we know the exact ephemeral client ports connected to Chrome.
        let browserSockets = listLoopbackTCPSockets(for: browserPID)
        var connectedClientEndpoints = Set<UInt32>() // (clientLocalPort << 16) | chromePort
        for sock in browserSockets where sock.state == TSI_S_ESTABLISHED && devToolsPorts.contains(sock.localPort) {
            let key = (UInt32(sock.remotePort) << 16) | UInt32(sock.localPort)
            connectedClientEndpoints.insert(key)
        }
        guard !connectedClientEndpoints.isEmpty else { return [] }

        // Step 2: Scan same-user processes for matching client-side ESTABLISHED loopback sockets.
        let currentPID = getpid()
        let allPIDs = ClientProcessGuard.listAllPIDs()
        var peers: [DevToolsPeerConnection] = []
        var seenKeys = Set<String>()

        for pid in allPIDs where pid > 0 && pid != browserPID && pid != currentPID {
            let sockets = listLoopbackTCPSockets(for: pid)
            for sock in sockets where sock.state == TSI_S_ESTABLISHED {
                let key = (UInt32(sock.localPort) << 16) | UInt32(sock.remotePort)
                guard connectedClientEndpoints.contains(key) else { continue }

                let connKey = "\(pid):\(sock.localPort)->\(sock.remotePort)"
                guard !seenKeys.contains(connKey) else { continue }
                seenKeys.insert(connKey)

                let info = bsdInfo(for: pid)
                let name = info?.name ?? ""
                let cmd = ClientProcessGuard.commandLine(for: pid) ?? name
                let cwd = currentWorkingDirectory(for: pid)
                let ancestors = traceAncestors(startingAtPPID: info?.ppid ?? 0, maxDepth: 8)

                peers.append(
                    DevToolsPeerConnection(
                        pid: pid,
                        localPort: sock.localPort,
                        chromePort: sock.remotePort,
                        processName: name,
                        commandLine: cmd,
                        cwd: cwd,
                        ancestors: ancestors
                    )
                )
            }
        }

        // Sort deterministically (newest/highest PID first so freshly launched helpers stand out)
        return peers.sorted { lhs, rhs in
            if lhs.pid != rhs.pid { return lhs.pid > rhs.pid }
            return lhs.localPort > rhs.localPort
        }
    }

    public static func readDevToolsActivePort(bundleIdentifier: String) -> UInt16? {
        guard let relPath = devToolsActivePortRelativePaths[bundleIdentifier] else { return nil }
        let fileURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(relPath)
        guard let content = try? String(contentsOf: fileURL, encoding: .utf8),
              let firstLine = content.split(whereSeparator: \.isNewline).first,
              let port = UInt16(firstLine.trimmingCharacters(in: .whitespacesAndNewlines)),
              port > 0
        else {
            return nil
        }
        return port
    }

    // MARK: - Low-level libproc socket & process inspection

    private struct LoopbackTCPSocket {
        let localPort: UInt16
        let remotePort: UInt16
        let state: Int32
    }

    private struct BSDProcessInfo {
        let ppid: pid_t
        let name: String
    }

    private static func resolveDevToolsPorts(browserPID: pid_t, bundleIdentifier: String) -> Set<UInt16> {
        var ports = Set<UInt16>()
        if let port = readDevToolsActivePort(bundleIdentifier: bundleIdentifier) {
            ports.insert(port)
        }
        // Fallback: if DevToolsActivePort file doesn't exist (e.g. custom --user-data-dir),
        // inspect Chrome's own loopback LISTEN TCP ports.
        if ports.isEmpty {
            let sockets = listLoopbackTCPSockets(for: browserPID)
            for sock in sockets where sock.state == TSI_S_LISTEN && sock.localPort > 0 {
                ports.insert(sock.localPort)
            }
        }
        return ports
    }

    private static func listLoopbackTCPSockets(for pid: pid_t) -> [LoopbackTCPSocket] {
        let bufSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bufSize > 0 else { return [] }

        let fdStride = MemoryLayout<proc_fdinfo>.size
        let capacity = Int(bufSize) / fdStride + 16
        var fdList = Array<proc_fdinfo>(repeating: proc_fdinfo(), count: capacity)
        let actualBytes = fdList.withUnsafeMutableBufferPointer { buf in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buf.baseAddress, Int32(buf.count * fdStride))
        }
        guard actualBytes > 0 else { return [] }

        let fdCount = min(Int(actualBytes) / fdStride, fdList.count)
        var results: [LoopbackTCPSocket] = []

        for i in 0..<fdCount {
            let fdInfo = fdList[i]
            guard fdInfo.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { continue }

            var sockInfo = socket_fdinfo()
            let sockSize = Int32(MemoryLayout<socket_fdinfo>.size)
            let ret = proc_pidfdinfo(pid, fdInfo.proc_fd, PROC_PIDFDSOCKETINFO, &sockInfo, sockSize)
            guard ret == sockSize else { continue }
            guard sockInfo.psi.soi_kind == SOCKINFO_TCP else { continue }

            let tcp = sockInfo.psi.soi_proto.pri_tcp
            let ini = tcp.tcpsi_ini

            let isLoopback: Bool
            if (ini.insi_vflag & UInt8(INI_IPV4)) != 0 {
                let laddr = UInt32(bigEndian: ini.insi_laddr.ina_46.i46a_addr4.s_addr)
                let faddr = UInt32(bigEndian: ini.insi_faddr.ina_46.i46a_addr4.s_addr)
                let localIsLoop = (laddr >> 24) == 127 || laddr == 0
                let remoteIsLoop = (faddr >> 24) == 127 || faddr == 0
                isLoopback = localIsLoop && remoteIsLoop
            } else if (ini.insi_vflag & UInt8(INI_IPV6)) != 0 {
                isLoopback = isIPv6LoopbackOrAny(ini.insi_laddr.ina_6) && isIPv6LoopbackOrAny(ini.insi_faddr.ina_6)
            } else {
                isLoopback = false
            }

            guard isLoopback else { continue }

            let lport = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport))
            let fport = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_fport))
            results.append(LoopbackTCPSocket(localPort: lport, remotePort: fport, state: tcp.tcpsi_state))
        }

        return results
    }

    private static func isIPv6LoopbackOrAny(_ addr: in6_addr) -> Bool {
        var copy = addr
        return withUnsafeBytes(of: &copy) { raw in
            guard raw.count == 16 else { return false }
            let allZeroPrefix = (0..<15).allSatisfy { raw[$0] == 0 }
            if allZeroPrefix && (raw[15] == 0 || raw[15] == 1) {
                return true
            }
            // IPv4-mapped IPv6 ::ffff:127.x.x.x
            let v4MappedPrefix = (0..<10).allSatisfy { raw[$0] == 0 } && raw[10] == 0xff && raw[11] == 0xff
            if v4MappedPrefix && raw[12] == 127 {
                return true
            }
            return false
        }
    }

    private static func bsdInfo(for pid: pid_t) -> BSDProcessInfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard ret == size else { return nil }

        let name: String = withUnsafeBytes(of: info.pbi_name) { raw in
            let ptr = raw.bindMemory(to: CChar.self).baseAddress!
            let s = String(cString: ptr)
            if !s.isEmpty { return s }
            return withUnsafeBytes(of: info.pbi_comm) { commRaw in
                String(cString: commRaw.bindMemory(to: CChar.self).baseAddress!)
            }
        }
        return BSDProcessInfo(ppid: pid_t(info.pbi_ppid), name: name)
    }

    private static func currentWorkingDirectory(for pid: pid_t) -> String? {
        var vnodeInfo = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        let ret = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnodeInfo, size)
        guard ret == size else { return nil }

        let path = withUnsafeBytes(of: vnodeInfo.pvi_cdir.vip_path) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
        return path.isEmpty ? nil : path
    }

    private static func traceAncestors(startingAtPPID startPPID: pid_t, maxDepth: Int) -> [ProcessAncestor] {
        var result: [ProcessAncestor] = []
        var visited = Set<pid_t>()
        var current = startPPID

        for _ in 0..<maxDepth {
            guard current > 1, !visited.contains(current) else { break }
            visited.insert(current)

            guard let info = bsdInfo(for: current) else { break }
            let cmd = ClientProcessGuard.commandLine(for: current) ?? info.name
            result.append(ProcessAncestor(pid: current, name: info.name, commandLine: cmd))
            current = info.ppid
        }
        return result
    }
}
