// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import Foundation

struct DiagnosticReportContext: Sendable {
    let host: HostEnvironment?
    let installedXcodes: [DetectedXcode]
    let lastError: XLPGUIError?
    let verifyReport: VerifyReport?
    let targetBundleURL: URL?
}

enum DiagnosticReportService {
    static func generateMarkdownSummary(context: DiagnosticReportContext, logTailLines: Int = 40) -> String {
        var lines: [String] = []
        lines.append("## XcodeLegacyPatcher Diagnostic Summary")
        lines.append("")
        lines.append("- **App Version**: \(AppConfig.appVersion) (\(AppConfig.buildNumber))")

        if let host = context.host {
            lines.append("- **Host**: \(host.model) (`\(host.architecture)`)")
            lines.append("- **macOS**: \(host.osVersion) (`\(host.osBuild)`)")
            lines.append("- **SIP**: \(host.sipStatus)")
            lines.append(String(format: "- **Free Disk**: %.1f GB", host.availableDiskGB))
            lines.append("- **Metal Toolchain**: \(host.metalToolchainInstalled ? "installed" : "uninstalled")\(host.metalToolchainBuild.map { " (\($0))" } ?? "")")
        }

        if !context.installedXcodes.isEmpty {
            lines.append("")
            lines.append("### Detected Xcodes")
            for x in context.installedXcodes {
                let redactedPath = DiagnosticRedactor.redactForExport(x.path.path)
                let archs = x.architectures.joined(separator: ",")
                let tag = x.isPatched ? " [patched]" : ""
                lines.append("- `\(redactedPath)`: Xcode \(x.version) (`\(x.build)`), archs=`\(archs)`\(tag)")
            }
        }

        if let err = context.lastError {
            lines.append("")
            lines.append("### Failure")
            lines.append("- **Phase**: `\(err.phase)`")
            lines.append("- **Title**: \(err.title)")
            lines.append("- **Message**: \(DiagnosticRedactor.redactForExport(err.message))")
            if !err.technicalDetail.isEmpty {
                lines.append("")
                lines.append("```text")
                lines.append(DiagnosticRedactor.redactForExport(err.technicalDetail))
                lines.append("```")
            }
        }

        if let report = context.verifyReport {
            lines.append("")
            lines.append("### Verification (`all_ok=\(report.allOK)`)")
            for check in report.checks {
                lines.append("- [\(check.ok ? "PASS" : "FAIL")] `\(check.id)`: \(DiagnosticRedactor.redactForExport(check.summary))")
            }
        }

        let tail = DiagnosticLogger.shared.recentLines(limit: logTailLines)
        if !tail.isEmpty {
            lines.append("")
            lines.append("### Recent Session Log")
            lines.append("```text")
            lines.append(DiagnosticRedactor.redactForExport(tail.joined(separator: "\n")))
            lines.append("```")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    static func exportZipReport(context: DiagnosticReportContext, destinationURL: URL) throws -> URL {
        let fm = FileManager.default
        let stagingRoot = fm.temporaryDirectory.appendingPathComponent("xlp-report-\(UUID().uuidString)", isDirectory: true)
        let bundleFolder = stagingRoot.appendingPathComponent("XcodeLegacyPatcher-Diagnostics", isDirectory: true)
        try fm.createDirectory(at: bundleFolder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingRoot) }

        // 1. Redacted summary markdown
        let summary = generateMarkdownSummary(context: context, logTailLines: 120)
        try summary.write(to: bundleFolder.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)

        // 2. Redacted environment JSON
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        struct EnvSnapshot: Encodable {
            let appVersion: String
            let buildNumber: String
            let host: HostEnvironment?
            let xcodes: [String]
        }
        let snapshot = EnvSnapshot(
            appVersion: AppConfig.appVersion,
            buildNumber: AppConfig.buildNumber,
            host: context.host,
            xcodes: context.installedXcodes.map { DiagnosticRedactor.redactForExport("\($0.path.path) | Xcode \($0.version) (\($0.build))") }
        )
        let envData = try encoder.encode(snapshot)
        let envStr = DiagnosticRedactor.redactForExport(String(data: envData, encoding: .utf8) ?? "{}")
        try envStr.write(to: bundleFolder.appendingPathComponent("environment.json"), atomically: true, encoding: .utf8)

        // 3. Full redacted session log
        let fullLog = DiagnosticRedactor.redactForExport(DiagnosticLogger.shared.readSessionLog())
        try fullLog.write(to: bundleFolder.appendingPathComponent("session.log"), atomically: true, encoding: .utf8)

        // 4. Optional verify report & manifest
        if let verify = context.verifyReport {
            let redactedJSON = DiagnosticRedactor.redactForExport(verify.rawJSON)
            try redactedJSON.write(to: bundleFolder.appendingPathComponent("verify-report.json"), atomically: true, encoding: .utf8)
        }
        if let bundle = context.targetBundleURL {
            let manifestURL = bundle.appendingPathComponent("Contents/xlp-manifest.json")
            if let manifestText = try? String(contentsOf: manifestURL, encoding: .utf8) {
                let redacted = DiagnosticRedactor.redactForExport(manifestText)
                try redacted.write(to: bundleFolder.appendingPathComponent("xlp-manifest.json"), atomically: true, encoding: .utf8)
            }
        }

        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", bundleFolder.path, destinationURL.path]
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw XLPGUIError.general(
                title: "Failed to Export Report",
                message: "Could not compress diagnostic report archive.",
                phase: "export_report",
                detail: errText
            )
        }

        DiagnosticLogger.shared.log(.info, category: "diagnostics", "Exported diagnostic report to \(destinationURL.lastPathComponent)")
        return destinationURL
    }
}
