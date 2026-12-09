import Darwin
import Foundation

public struct DetectedClientProcess: Equatable, Sendable {
    public let pid: pid_t
    public let matchedKeyword: String
    public let commandSummary: String

    public init(pid: pid_t, matchedKeyword: String, commandSummary: String) {
        self.pid = pid
        self.matchedKeyword = matchedKeyword
        self.commandSummary = commandSummary
    }
}

public enum ClientProcessGuard {
    /// Inspects local running user processes via Darwin sysctl without spawning external subprocesses.
    public static func detectRunningClients(keywords: [String]) -> [DetectedClientProcess] {
        let normalizedKeywords = keywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !normalizedKeywords.isEmpty else { return [] }

        let currentPID = getpid()
        let pids = listAllPIDs()
        var matches: [DetectedClientProcess] = []

        for pid in pids where pid > 0 && pid != currentPID {
            guard let commandLine = commandLine(for: pid) else { continue }
            let lower = commandLine.lowercased()
            // Never match Chrome itself or this helper app.
            if lower.contains("chromeautoapprove") || lower.contains("google chrome.app") {
                continue
            }
            if let hit = normalizedKeywords.first(where: { lower.contains($0) }) {
                let summary = String(commandLine.prefix(160))
                matches.append(
                    DetectedClientProcess(
                        pid: pid,
                        matchedKeyword: hit,
                        commandSummary: summary
                    )
                )
            }
        }
        return matches
    }

    private static func listAllPIDs() -> [pid_t] {
        // proc_listallpids returns the NUMBER of PIDs (not bytes),
        // while its buffersize parameter is in bytes.
        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else { return [] }
        let capacity = Int(estimatedCount) + 128
        var pids = Array<pid_t>(repeating: 0, count: capacity)
        let actualCount = pids.withUnsafeMutableBufferPointer { buf in
            proc_listallpids(buf.baseAddress, Int32(buf.count * MemoryLayout<pid_t>.size))
        }
        guard actualCount > 0 else { return [] }
        return Array(pids.prefix(min(Int(actualCount), pids.count)))
    }

    private static func commandLine(for pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: Int = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return nil
        }

        let argc = buffer.withUnsafeBytes { raw -> Int32 in
            raw.load(as: Int32.self)
        }
        guard argc > 0, argc < 512 else { return nil }

        var offset = MemoryLayout<Int32>.size
        // Skip exec_path C-string
        while offset < size && buffer[offset] != 0 {
            offset += 1
        }
        // Skip trailing NUL padding after exec_path
        while offset < size && buffer[offset] == 0 {
            offset += 1
        }

        var args: [String] = []
        args.reserveCapacity(Int(argc))
        var parsedArgs: Int32 = 0
        while offset < size && parsedArgs < argc {
            let start = offset
            while offset < size && buffer[offset] != 0 {
                offset += 1
            }
            if offset > start {
                let slice = buffer[start..<offset]
                if let arg = String(bytes: slice, encoding: .utf8) {
                    args.append(arg)
                }
            }
            parsedArgs += 1
            offset += 1
        }
        guard !args.isEmpty else { return nil }
        return args.joined(separator: " ")
    }
}
