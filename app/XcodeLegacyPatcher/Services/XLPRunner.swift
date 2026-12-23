// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import Foundation

final class XLPRunner: @unchecked Sendable {
    static let shared = XLPRunner()

    private let lock = NSLock()
    private var activeProcess: Process?

    func locateEngineRoot() throws -> URL {
        let fm = FileManager.default
        if let resURL = Bundle.main.resourceURL {
            let embedded = resURL.appendingPathComponent("xlp", isDirectory: true)
            if fm.fileExists(atPath: embedded.appendingPathComponent("xlp/cli.py").path) {
                return embedded
            }
        }
        // Development fallback when launched directly from Xcode DerivedData or repo checkout.
        let envRoot = ProcessInfo.processInfo.environment["XLP_ENGINE_ROOT"]
        if let envRoot {
            let url = URL(fileURLWithPath: envRoot, isDirectory: true)
            if fm.fileExists(atPath: url.appendingPathComponent("xlp/cli.py").path) {
                return url
            }
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        if fm.fileExists(atPath: cwd.appendingPathComponent("xlp/cli.py").path) {
            return cwd
        }
        throw XLPGUIError.general(
            title: "Embedded xlp Engine Missing",
            message: "XcodeLegacyPatcher.app is missing its embedded xlp engine resources. Reinstall the app.",
            phase: "preflight",
            detail: "resourceURL=\(Bundle.main.resourceURL?.path ?? "nil")"
        )
    }

    func locatePythonExecutable(baseXcode: URL?) -> URL {
        let fm = FileManager.default
        if let baseXcode {
            let bundled = baseXcode.appendingPathComponent("Contents/Developer/usr/bin/python3")
            if fm.isExecutableFile(atPath: bundled.path) {
                return bundled
            }
        }
        for candidate in [
            "/Applications/Xcode.app/Contents/Developer/usr/bin/python3",
            "/usr/bin/python3",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
        ] {
            if fm.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return URL(fileURLWithPath: "/usr/bin/python3")
    }

    func cancelActiveProcess() {
        lock.lock()
        let proc = activeProcess
        lock.unlock()
        guard let proc, proc.isRunning else { return }
        DiagnosticLogger.shared.log(.warning, category: "runner", "Canceling active subprocess pid=\(proc.processIdentifier)")
        proc.terminate()
    }

    static func parseProgressEvent(from line: String) -> PatchProgressEvent? {
        guard line.first == "{", let data = line.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PatchProgressEvent.self, from: data)
    }

    static func parseVerifyReport(from jsonText: String, xcodePath: URL) throws -> VerifyReport {
        guard let data = jsonText.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let checksDict = obj["checks"] as? [String: Any] else {
            throw XLPGUIError.general(
                title: "Invalid Verification Output",
                message: "xlp verify returned malformed JSON.",
                phase: "verify",
                detail: String(jsonText.prefix(600))
            )
        }
        let allOK = (obj["all_ok"] as? Bool) ?? false
        let orderedKeys = [
            "xcodebuild_showsdks",
            "stacked_sdks_registered",
            "toolchain_versions",
            "ios_swift_macros_compile",
            "ios_arm64_link",
            "ios_simulator_x86_64_link",
            "macos_x86_64_compile_link_run",
            "ios_metal_shader_compile",
        ]
        var items: [VerifyCheckItem] = []
        let remaining = checksDict.keys.filter { !orderedKeys.contains($0) }.sorted()
        for key in orderedKeys + remaining {
            guard let entry = checksDict[key] as? [String: Any] else { continue }
            let ok = (entry["ok"] as? Bool) ?? false
            var summary = ok ? "Passed" : "Failed"
            var hint: String?
            if let detailStr = entry["detail"] as? String {
                summary = detailStr.components(separatedBy: .newlines).first ?? detailStr
            } else if let detailDict = entry["detail"] as? [String: Any] {
                hint = detailDict["hint"] as? String
                if let swift = detailDict["swift"] as? String {
                    summary = swift
                } else if let expectedCount = detailDict["expected_count"] as? Int {
                    let missing = (detailDict["missing"] as? [String]) ?? []
                    summary = missing.isEmpty
                        ? "All \(expectedCount) stacked SDKs registered"
                        : "Missing \(missing.joined(separator: ", "))"
                } else if let bytes = detailDict["metallib_bytes"] as? Int, ok {
                    summary = "Compiled default.metallib (\(bytes) bytes)"
                } else if let stderr = detailDict["stderr"] as? String, !stderr.isEmpty {
                    summary = stderr
                } else if let archs = detailDict["archs"] as? [String], !archs.isEmpty {
                    summary = "Archs: \(archs.joined(separator: ", "))"
                }
            }
            items.append(VerifyCheckItem(id: key, ok: ok, summary: summary, hint: hint))
        }
        return VerifyReport(xcodePath: xcodePath, allOK: allOK, checks: items, rawJSON: jsonText)
    }

    static func parseSDKList(from jsonText: String) throws -> [String: [InstalledSDKEntry]] {
        guard let data = jsonText.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let plats = obj["platforms"] as? [String: Any] else {
            throw XLPGUIError.general(
                title: "Invalid SDK Inventory Output",
                message: "xlp sdk list returned malformed JSON.",
                phase: "sdk_list",
                detail: String(jsonText.prefix(600))
            )
        }
        var out: [String: [InstalledSDKEntry]] = [:]
        for (platName, rawList) in plats {
            guard let items = rawList as? [[String: Any]] else { continue }
            out[platName] = items.map { item in
                InstalledSDKEntry(
                    platformName: platName,
                    name: (item["name"] as? String) ?? "",
                    version: (item["version"] as? String) ?? "",
                    canonicalName: (item["canonical_name"] as? String) ?? "",
                    productBuild: (item["product_build"] as? String) ?? "",
                    isDefault: (item["is_default"] as? Bool) ?? false,
                    source: (item["source"] as? String) ?? ""
                )
            }
        }
        return out
    }

    private final class LockedBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: T

        init(_ value: T) {
            self.storage = value
        }

        var value: T {
            get {
                lock.lock()
                defer { lock.unlock() }
                return storage
            }
            set {
                lock.lock()
                defer { lock.unlock() }
                storage = newValue
            }
        }
    }

    func runPatch(
        baseXcode: URL,
        targetXcode: URL,
        swiftToolchain: URL,
        outputXcode: URL,
        extraSDKSources: [URL] = [],
        keepBaseSDKs: Bool = true,
        keepBaseToolchain: Bool = false,
        patchBundleVersion: Bool = true,
        spoofMetadata: Bool,
        overwrite: Bool,
        onEvent: @escaping @Sendable (PatchProgressEvent) -> Void,
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws {
        var args = [
            "patch",
            "--base-xcode", baseXcode.path,
            "--target-xcode", targetXcode.path,
            "--swift-toolchain", swiftToolchain.path,
            "--output", outputXcode.path,
            "--progress-json",
            "--log-file", DiagnosticLogger.shared.sessionLogURL.path,
        ]
        for extra in extraSDKSources {
            args.append(contentsOf: ["--extra-sdk", extra.path])
        }
        if !keepBaseSDKs { args.append("--replace-base-sdks") }
        if keepBaseToolchain { args.append("--keep-base-toolchain") }
        if !patchBundleVersion { args.append("--no-patch-bundle-version") }
        if spoofMetadata { args.append("--spoof-xcode-metadata") }
        if overwrite { args.append("--force") }

        let lastErrorEvent = LockedBox<PatchProgressEvent?>(nil)
        let result = try await runXLP(
            arguments: args,
            baseXcode: baseXcode,
            onStdoutLine: { line in
                onLogLine(line)
            },
            onStderrLine: { line in
                if let evt = Self.parseProgressEvent(from: line) {
                    if evt.event == "error" {
                        lastErrorEvent.value = evt
                    }
                    onEvent(evt)
                    if let msg = evt.message {
                        onLogLine("[\(evt.phase)] \(msg)")
                    }
                } else {
                    onLogLine(line)
                }
            }
        )

        if result.exitCode != 0 {
            let phase = lastErrorEvent.value?.phase ?? "patch"
            let msg = lastErrorEvent.value?.message ?? "xlp patch exited with status \(result.exitCode)."
            let detail = (result.stderrTail + "\n" + result.stdoutTail).trimmingCharacters(in: .whitespacesAndNewlines)
            throw XLPGUIError.engineFailure(phase: phase, message: msg, detail: detail)
        }
    }

    func runSDKList(xcodePath: URL, baseXcode: URL?) async throws -> [String: [InstalledSDKEntry]] {
        let args = [
            "sdk", "list",
            "--xcode", xcodePath.path,
            "--json",
            "--log-file", DiagnosticLogger.shared.sessionLogURL.path,
        ]
        let result = try await runXLP(arguments: args, baseXcode: baseXcode ?? xcodePath, onStdoutLine: nil, onStderrLine: nil)
        guard result.exitCode == 0 else {
            throw XLPGUIError.engineFailure(
                phase: "sdk_list",
                message: "Could not inspect installed SDKs (exit \(result.exitCode)).",
                detail: result.stderrTail.isEmpty ? result.stdoutTail : result.stderrTail
            )
        }
        return try Self.parseSDKList(from: result.stdoutFull.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func runSDKAdd(
        xcodePath: URL,
        sources: [URL],
        setDefault: Bool,
        overwrite: Bool,
        baseXcode: URL?,
        onEvent: @escaping @Sendable (PatchProgressEvent) -> Void,
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws {
        var args = [
            "sdk", "add",
            "--xcode", xcodePath.path,
            "--progress-json",
            "--log-file", DiagnosticLogger.shared.sessionLogURL.path,
        ]
        for src in sources {
            args.append(contentsOf: ["--source", src.path])
        }
        if setDefault { args.append("--set-default") }
        if overwrite { args.append("--force") }

        let lastErrorEvent = LockedBox<PatchProgressEvent?>(nil)
        let result = try await runXLP(
            arguments: args,
            baseXcode: baseXcode ?? xcodePath,
            onStdoutLine: { onLogLine($0) },
            onStderrLine: { line in
                if let evt = Self.parseProgressEvent(from: line) {
                    if evt.event == "error" { lastErrorEvent.value = evt }
                    onEvent(evt)
                    if let msg = evt.message {
                        onLogLine("[\(evt.phase)] \(msg)")
                    }
                } else {
                    onLogLine(line)
                }
            }
        )
        if result.exitCode != 0 {
            let phase = lastErrorEvent.value?.phase ?? "sdk_add"
            let msg = lastErrorEvent.value?.message ?? "xlp sdk add exited with status \(result.exitCode)."
            let detail = (result.stderrTail + "\n" + result.stdoutTail).trimmingCharacters(in: .whitespacesAndNewlines)
            throw XLPGUIError.engineFailure(phase: phase, message: msg, detail: detail)
        }
    }

    func runSDKRemove(
        xcodePath: URL,
        version: String,
        platforms: [String]? = nil,
        baseXcode: URL?
    ) async throws {
        var args = [
            "sdk", "remove",
            "--xcode", xcodePath.path,
            "--version", version,
            "--log-file", DiagnosticLogger.shared.sessionLogURL.path,
        ]
        if let platforms, !platforms.isEmpty {
            args.append("--platforms")
            args.append(contentsOf: platforms)
        }
        let result = try await runXLP(arguments: args, baseXcode: baseXcode ?? xcodePath, onStdoutLine: nil, onStderrLine: nil)
        if result.exitCode != 0 {
            throw XLPGUIError.engineFailure(
                phase: "sdk_remove",
                message: result.stderrTail.isEmpty ? "Could not remove SDK \(version)." : result.stderrTail,
                detail: result.stderrTail.isEmpty ? result.stdoutTail : result.stderrTail
            )
        }
    }

    func runSDKSetDefault(
        xcodePath: URL,
        version: String,
        platforms: [String]? = nil,
        baseXcode: URL?
    ) async throws {
        var args = [
            "sdk", "set-default",
            "--xcode", xcodePath.path,
            "--version", version,
            "--log-file", DiagnosticLogger.shared.sessionLogURL.path,
        ]
        if let platforms, !platforms.isEmpty {
            args.append("--platforms")
            args.append(contentsOf: platforms)
        }
        let result = try await runXLP(arguments: args, baseXcode: baseXcode ?? xcodePath, onStdoutLine: nil, onStderrLine: nil)
        if result.exitCode != 0 {
            throw XLPGUIError.engineFailure(
                phase: "sdk_set_default",
                message: result.stderrTail.isEmpty ? "Could not set default SDK \(version)." : result.stderrTail,
                detail: result.stderrTail.isEmpty ? result.stdoutTail : result.stderrTail
            )
        }
    }

    func runVerify(
        xcodePath: URL,
        expectedSDK: String?,
        skipMetal: Bool,
        baseXcode: URL?
    ) async throws -> VerifyReport {
        var args = [
            "verify",
            "--xcode", xcodePath.path,
            "--json",
            "--log-file", DiagnosticLogger.shared.sessionLogURL.path,
        ]
        if let expectedSDK, !expectedSDK.isEmpty {
            args.append(contentsOf: ["--expect-sdk", expectedSDK])
        }
        if skipMetal {
            args.append("--skip-metal")
        }

        let result = try await runXLP(arguments: args, baseXcode: baseXcode ?? xcodePath, onStdoutLine: nil, onStderrLine: nil)
        let stdout = result.stdoutFull.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stdout.isEmpty else {
            throw XLPGUIError.engineFailure(
                phase: "verify",
                message: "xlp verify exited with status \(result.exitCode) and produced no output.",
                detail: result.stderrTail
            )
        }
        return try Self.parseVerifyReport(from: stdout, xcodePath: xcodePath)
    }

    func runHostPatch(
        sourceXcode: URL,
        outputXcode: URL,
        minOS: String?,
        disableIntelligencePlugins: Bool,
        force: Bool,
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        var args = [
            "host-patch",
            "--source-xcode", sourceXcode.path,
            "--output", outputXcode.path,
            "--log-file", DiagnosticLogger.shared.sessionLogURL.path,
        ]
        if let minOS, !minOS.isEmpty { args.append(contentsOf: ["--min-os", minOS]) }
        if disableIntelligencePlugins { args.append("--disable-intelligence-plugins") }
        if force { args.append("--force") }

        let result = try await runXLP(arguments: args, baseXcode: nil, onStdoutLine: onLogLine, onStderrLine: onLogLine)
        if result.exitCode != 0 {
            throw XLPGUIError.engineFailure(
                phase: "host_patch",
                message: "Host OS gate patch failed (exit \(result.exitCode)).",
                detail: result.stderrTail.isEmpty ? result.stdoutTail : result.stderrTail
            )
        }
        return result.stdoutFull
    }

    func runDeviceSupportStage(
        targetXcode: URL,
        stageDir: URL,
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let args = [
            "device-support",
            "--target-xcode", targetXcode.path,
            "--stage-dir", stageDir.path,
            "--log-file", DiagnosticLogger.shared.sessionLogURL.path,
        ]
        let result = try await runXLP(arguments: args, baseXcode: nil, onStdoutLine: onLogLine, onStderrLine: onLogLine)
        if result.exitCode != 0 {
            throw XLPGUIError.engineFailure(
                phase: "device_support",
                message: "Device support staging failed (exit \(result.exitCode)).",
                detail: result.stderrTail.isEmpty ? result.stdoutTail : result.stderrTail
            )
        }
        return result.stdoutFull
    }

    func installMetalToolchain(
        developerDir: String,
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws {
        var env = ProcessInfo.processInfo.environment
        if !developerDir.isEmpty {
            env["DEVELOPER_DIR"] = developerDir
        }
        let result = try await runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/xcodebuild"),
            arguments: ["-downloadComponent", "MetalToolchain"],
            environment: env,
            onStdoutLine: onLogLine,
            onStderrLine: onLogLine
        )
        if result.exitCode != 0 {
            throw XLPGUIError.engineFailure(
                phase: "metal_toolchain",
                message: "Failed to download Metal Toolchain (exit \(result.exitCode)).",
                detail: result.stderrTail.isEmpty ? result.stdoutTail : result.stderrTail
            )
        }
    }

    private struct ProcessResult {
        let exitCode: Int32
        let stdoutFull: String
        let stdoutTail: String
        let stderrTail: String
    }

    private func runXLP(
        arguments: [String],
        baseXcode: URL?,
        onStdoutLine: (@Sendable (String) -> Void)?,
        onStderrLine: (@Sendable (String) -> Void)?
    ) async throws -> ProcessResult {
        let engineRoot = try locateEngineRoot()
        let pythonURL = locatePythonExecutable(baseXcode: baseXcode)
        var env = ProcessInfo.processInfo.environment
        env["PYTHONPATH"] = engineRoot.path
        env["PYTHONUNBUFFERED"] = "1"

        DiagnosticLogger.shared.log(.info, category: "runner", "Invoking \(pythonURL.lastPathComponent) -m xlp.cli \(arguments.first ?? "")")
        return try await runProcess(
            executable: pythonURL,
            arguments: ["-m", "xlp.cli"] + arguments,
            environment: env,
            onStdoutLine: onStdoutLine,
            onStderrLine: onStderrLine
        )
    }

    private func runProcess(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        onStdoutLine: (@Sendable (String) -> Void)?,
        onStderrLine: (@Sendable (String) -> Void)?
    ) async throws -> ProcessResult {
        try await withCheckedThrowingContinuation { continuation in
            let proc = Process()
            proc.executableURL = executable
            proc.arguments = arguments
            proc.environment = environment

            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            let bufLock = NSLock()
            var stdoutLines: [String] = []
            var stderrLines: [String] = []
            var outPartial = ""
            var errPartial = ""

            func drain(data: Data, partial: inout String, store: inout [String], callback: (@Sendable (String) -> Void)?) {
                guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
                partial.append(chunk)
                let parts = partial.components(separatedBy: "\n")
                partial = parts.last ?? ""
                for line in parts.dropLast() {
                    let clean = line.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                    store.append(clean)
                    DiagnosticLogger.shared.log(.debug, category: "xlp", clean)
                    callback?(clean)
                }
            }

            outPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else { return }
                bufLock.lock()
                drain(data: data, partial: &outPartial, store: &stdoutLines, callback: onStdoutLine)
                bufLock.unlock()
            }

            errPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else { return }
                bufLock.lock()
                drain(data: data, partial: &errPartial, store: &stderrLines, callback: onStderrLine)
                bufLock.unlock()
            }

            proc.terminationHandler = { terminated in
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil

                let remOut = outPipe.fileHandleForReading.readDataToEndOfFile()
                let remErr = errPipe.fileHandleForReading.readDataToEndOfFile()

                bufLock.lock()
                drain(data: remOut, partial: &outPartial, store: &stdoutLines, callback: onStdoutLine)
                if !outPartial.isEmpty {
                    stdoutLines.append(outPartial)
                    onStdoutLine?(outPartial)
                }
                drain(data: remErr, partial: &errPartial, store: &stderrLines, callback: onStderrLine)
                if !errPartial.isEmpty {
                    stderrLines.append(errPartial)
                    onStderrLine?(errPartial)
                }
                let outFull = stdoutLines.joined(separator: "\n")
                let outTail = stdoutLines.suffix(30).joined(separator: "\n")
                let errTail = stderrLines.suffix(30).joined(separator: "\n")
                bufLock.unlock()

                self.lock.lock()
                if self.activeProcess === terminated {
                    self.activeProcess = nil
                }
                self.lock.unlock()

                if terminated.terminationReason == .uncaughtSignal {
                    continuation.resume(throwing: CancellationError())
                } else {
                    continuation.resume(returning: ProcessResult(
                        exitCode: terminated.terminationStatus,
                        stdoutFull: outFull,
                        stdoutTail: outTail,
                        stderrTail: errTail
                    ))
                }
            }

            do {
                self.lock.lock()
                self.activeProcess = proc
                self.lock.unlock()
                try proc.run()
            } catch {
                self.lock.lock()
                self.activeProcess = nil
                self.lock.unlock()
                continuation.resume(throwing: XLPGUIError.general(
                    title: "Failed to Launch Subprocess",
                    message: error.localizedDescription,
                    phase: "runner",
                    detail: "\(executable.path): \(error)"
                ))
            }
        }
    }
}
