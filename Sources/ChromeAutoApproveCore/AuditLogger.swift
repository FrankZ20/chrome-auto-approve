import Foundation

public struct AuditRecord: Equatable, Sendable {
    public let timestamp: Date
    public let level: String
    public let message: String

    public init(timestamp: Date = Date(), level: String, message: String) {
        self.timestamp = timestamp
        self.level = level
        self.message = message
    }
}

public final class AuditLogger: @unchecked Sendable {
    public let logURL: URL
    private let queue = DispatchQueue(label: "dev.chromeautoapprove.app.logger")
    private let fileManager: FileManager
    private let formatter: DateFormatter
    private var recentRecords: [AuditRecord] = []
    private var approvedTodayCount: Int = 0
    private var approvedDayKey: String = ""
    private let dayFormatter: DateFormatter

    public init(logURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let logURL {
            self.logURL = logURL
        } else {
            let home = fileManager.homeDirectoryForCurrentUser
            self.logURL = home
                .appendingPathComponent("Library/Logs/ChromeAutoApprove", isDirectory: true)
                .appendingPathComponent("approve.log")
        }

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        self.formatter = df

        let dayDf = DateFormatter()
        dayDf.locale = Locale(identifier: "en_US_POSIX")
        dayDf.dateFormat = "yyyy-MM-dd"
        self.dayFormatter = dayDf
        self.approvedDayKey = dayDf.string(from: Date())
    }

    public func log(level: String = "INFO", _ message: String, countAsApproval: Bool = false) {
        let now = Date()
        queue.sync {
            let currentDay = dayFormatter.string(from: now)
            if currentDay != approvedDayKey {
                approvedDayKey = currentDay
                approvedTodayCount = 0
            }
            if countAsApproval {
                approvedTodayCount += 1
            }

            let record = AuditRecord(timestamp: now, level: level, message: message)
            recentRecords.insert(record, at: 0)
            if recentRecords.count > 50 {
                recentRecords.removeLast(recentRecords.count - 50)
            }

            let line = "[\(formatter.string(from: now))] [\(level)] \(message)\n"
            appendLine(line)
        }
    }

    public func recent(limit: Int = 10) -> [AuditRecord] {
        queue.sync {
            Array(recentRecords.prefix(limit))
        }
    }

    public func todayApprovalCount() -> Int {
        queue.sync {
            let currentDay = dayFormatter.string(from: Date())
            if currentDay != approvedDayKey {
                approvedDayKey = currentDay
                approvedTodayCount = 0
            }
            return approvedTodayCount
        }
    }

    public func formatTimestamp(_ date: Date) -> String {
        queue.sync {
            formatter.string(from: date)
        }
    }

    private func appendLine(_ line: String) {
        let dir = logURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        guard let data = line.data(using: .utf8) else { return }
        if fileManager.fileExists(atPath: logURL.path) {
            if let handle = try? FileHandle(forWritingTo: logURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        } else {
            try? data.write(to: logURL, options: .atomic)
        }
    }
}
