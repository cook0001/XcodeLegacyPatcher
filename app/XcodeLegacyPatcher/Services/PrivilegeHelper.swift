// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import Foundation

enum PrivilegeHelper {
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func runWithAdministratorPrivileges(shellCommand: String) throws -> String {
        let escapedForAppleScript = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escapedForAppleScript)\" with administrator privileges"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        try proc.run()
        proc.waitUntilExit()

        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

        if proc.terminationStatus != 0 {
            if err.contains("User canceled") || err.contains("-128") {
                throw CancellationError()
            }
            throw XLPGUIError.general(
                title: "Administrator Action Failed",
                message: "The elevated command could not be completed.",
                phase: "privilege",
                detail: err.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func setDefaultXcodeSelect(to xcodeApp: URL) throws {
        let devDir = xcodeApp.appendingPathComponent("Contents/Developer").path
        let cmd = "/usr/bin/xcode-select -s \(shellQuote(devDir))"
        DiagnosticLogger.shared.log(.info, category: "privilege", "Setting default xcode-select to \(xcodeApp.lastPathComponent)")
        _ = try runWithAdministratorPrivileges(shellCommand: cmd)
    }
}
