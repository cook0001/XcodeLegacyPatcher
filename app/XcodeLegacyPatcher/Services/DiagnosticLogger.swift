// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import Foundation
import OSLog

enum LogLevel: String, Sendable {
    case debug = "DEBUG"
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"
}

enum DiagnosticRedactor {
    private static let secretPatterns: [(NSRegularExpression, String)] = {
        let defs: [(String, String)] = [
            (#"(?i)(ADCDownloadAuth|myacinfo|DSESSIONID)=[^;\s"']+"#, "$1=<redacted>"),
            (#"(?i)(Cookie|Set-Cookie|Authorization)\s*:\s*[^\r\n]+"#, "$1: <redacted>"),
            (#"\b(gho|ghp|ghs|ghu)_[A-Za-z0-9_]+\b"#, "<redacted-token>"),
            (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "<redacted-email>"),
        ]
        return defs.compactMap { pattern, replacement in
            guard let rx = try? NSRegularExpression(pattern: pattern) else { return nil }
            return (rx, replacement)
        }
    }()

    static func redactSecrets(_ input: String) -> String {
        var result = input
        for (rx, replacement) in secretPatterns {
            let range = NSRange(result.startIndex..., in: result)
            result = rx.stringByReplacingMatches(in: result, range: range, withTemplate: replacement)
        }
        return result
    }

    static func redactForExport(_ input: String, homeDirectory: String = NSHomeDirectory()) -> String {
        var result = redactSecrets(input)
        if !homeDirectory.isEmpty {
            result = result.replacingOccurrences(of: homeDirectory, with: "/Users/<redacted>")
        }
        let user = NSUserName()
        if !user.isEmpty && user != "root" {
            result = result.replacingOccurrences(of: "/Users/\(user)", with: "/Users/<redacted>")
        }
        return result
    }
}

final class DiagnosticLogger: @unchecked Sendable {
    static let shared = DiagnosticLogger()

    let sessionLogURL: URL
    private let osLog = Logger(subsystem: AppConfig.bundleIdentifier, category: "xlp")
    private let lock = NSLock()
    private var recentEntries: [String] = []
    private let maxRecentEntries = 1000
    private let maxRetainedLogFiles = 20
    private let isoFormatter: ISO8601DateFormatter

    init(logsDirectory: URL = AppConfig.logsDirectory) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.isoFormatter = formatter

        try? FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)

        let stampFormatter = DateFormatter()
        stampFormatter.locale = Locale(identifier: "en_US_POSIX")
        stampFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        stampFormatter.dateFormat = "yyyyMMdd-HHmmss"
        let filename = "xlp-\(stampFormatter.string(from: Date())).log"
        self.sessionLogURL = logsDirectory.appendingPathComponent(filename)

        pruneOldLogs(in: logsDirectory)
        log(.info, category: "app", "Session started: XcodeLegacyPatcher \(AppConfig.appVersion) (\(AppConfig.buildNumber))")
    }

    func log(_ level: LogLevel, category: String, _ message: String) {
        let sanitized = DiagnosticRedactor.redactSecrets(message)
        let timestamp = isoFormatter.string(from: Date())
        let line = "[\(timestamp)] [\(level.rawValue)] [\(category)] \(sanitized)"

        switch level {
        case .debug:
            osLog.debug("[\(category, privacy: .public)] \(sanitized, privacy: .public)")
        case .info:
            osLog.info("[\(category, privacy: .public)] \(sanitized, privacy: .public)")
        case .warning:
            osLog.warning("[\(category, privacy: .public)] \(sanitized, privacy: .public)")
        case .error:
            osLog.error("[\(category, privacy: .public)] \(sanitized, privacy: .public)")
        }

        lock.lock()
        recentEntries.append(line)
        if recentEntries.count > maxRecentEntries {
            recentEntries.removeFirst(recentEntries.count - maxRecentEntries)
        }
        appendToFileLocked(line + "\n")
        lock.unlock()
    }

    func recentLines(limit: Int = 200) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(recentEntries.suffix(limit))
    }

    func readSessionLog() -> String {
        lock.lock()
        let url = sessionLogURL
        let fallback = recentEntries.joined(separator: "\n")
        lock.unlock()
        return (try? String(contentsOf: url, encoding: .utf8)) ?? fallback
    }

    private func appendToFileLocked(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: sessionLogURL.path) {
            if let handle = try? FileHandle(forWritingTo: sessionLogURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        } else {
            try? data.write(to: sessionLogURL, options: .atomic)
        }
    }

    private func pruneOldLogs(in directory: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let logs = files
            .filter { $0.pathExtension == "log" && $0.lastPathComponent.hasPrefix("xlp-") }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }

        if logs.count > maxRetainedLogFiles {
            for old in logs.dropFirst(maxRetainedLogFiles) {
                try? FileManager.default.removeItem(at: old)
            }
        }
    }
}
