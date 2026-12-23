// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import AppKit
import Foundation
import Observation

enum AppRoute: Equatable {
    case home
    case patchSetup
    case patchProgress
    case patchResult
}

@Observable
@MainActor
final class AppState {
    var route: AppRoute = .home

    var host: HostEnvironment?
    var installedXcodes: [DetectedXcode] = []
    var xcodeReleases: [XcodeRelease] = []
    var compatibility: CompatibilityCatalog = CatalogService.loadBundledCompatibility()
    var isLoadingEnvironment = false
    var isLoadingCatalog = false
    var isSignedInToApple = AppleAuthService.shared.isSignedIn
    var cacheSizeBytes: Int64 = 0

    // Setup form state
    var selectedBaseXcode: DetectedXcode?
    var sourceMode: TargetSourceMode = .catalog
    var showBetaReleases = false
    var selectedRelease: XcodeRelease?
    var localTargetURL: URL?
    var extraSDKSources: [ExtraSDKSource] = []
    var keepBaseSDKs = true
    var keepBaseToolchain = false
    var patchBundleVersion = true
    var selectedSwiftToolchain: SwiftToolchainSpec?
    var localSwiftURL: URL?
    var outputName = "Xcode-27.2-Legacy.app"
    var spoofXcodeMetadata = true
    var setAsDefaultXcodeSelect = false
    var skipMetalVerify = false

    // Active run progress state
    var currentStageIndex = 0
    var totalStages = 5
    var currentPhaseLabel = ""
    var currentStepDetail = ""
    var progressFraction: Double = 0
    var progressIndeterminate = false
    var completedPhases: [String] = []
    var liveLogLines: [String] = []
    var isRunningOperation = false
    var activeTask: Task<Void, Never>?

    // Results & verification
    var lastPatchedXcodeURL: URL?
    var lastVerifyReport: VerifyReport?
    var isVerifying = false
    var isInstallingMetal = false
    var inlineTaskLabel: String?

    // Sheets & alerts
    var showAppleSignInSheet = false
    var showCatalogSheet = false
    var showToolsSheet = false
    var sdkManagerTargetXcode: DetectedXcode?
    var activeError: XLPGUIError?
    var showErrorReportSheet = false
    var availableUpdate: UpdateRelease?
    var showUpdateSheet = false
    var updateStatusBanner: String?
    var includePrereleaseUpdates: Bool = UpdateService.shared.includePrereleases
    var updateBannerDismissedForSession = false
    var isCheckingForUpdates = false

    var hasActiveWork: Bool {
        isRunningOperation || isVerifying || isInstallingMetal
    }

    var showUpdateBanner: Bool {
        availableUpdate != nil && !updateBannerDismissedForSession
    }

    var stockXcodes: [DetectedXcode] {
        installedXcodes.filter { !$0.isPatched }
    }

    var patchedXcodes: [DetectedXcode] {
        installedXcodes.filter { $0.isPatched }
    }

    var filteredReleases: [XcodeRelease] {
        xcodeReleases.filter { release in
            if !showBetaReleases && release.isPrerelease { return false }
            return true
        }
    }

    var selectedCompatibilityRule: XcodeCompatibilityRule? {
        if sourceMode == .catalog, let rel = selectedRelease {
            return compatibility.rule(forXcodeVersion: rel.versionNumber)
        }
        if let local = localTargetURL {
            return compatibility.rule(forXcodeVersion: Self.inferVersion(fromLocalTarget: local))
        }
        return nil
    }

    func ensureValidSelectedRelease() {
        let visible = filteredReleases
        if let current = selectedRelease, visible.contains(current) {
            syncMatchedToolchainAndOutputName()
            return
        }
        selectedRelease = visible.first(where: { $0.versionNumber.hasPrefix("27.") }) ?? visible.first
        syncMatchedToolchainAndOutputName()
    }

    var outputDirectoryURL: URL {
        URL(fileURLWithPath: "/Applications", isDirectory: true)
    }

    var resolvedOutputURL: URL {
        let name = outputName.hasSuffix(".app") ? outputName : "\(outputName).app"
        return outputDirectoryURL.appendingPathComponent(name)
    }

    func bootstrap() async {
        await refreshEnvironment()
        await refreshCatalog(force: false)
        if UpdateService.shared.shouldRunAutomaticCheck() {
            await checkForUpdates(manual: false)
        }
    }

    func refreshEnvironment() async {
        isLoadingEnvironment = true
        defer { isLoadingEnvironment = false }

        let (env, xcodes, cacheBytes) = await Task.detached(priority: .userInitiated) {
            let env = XcodeDiscoveryService.inspectHost()
            let xcodes = XcodeDiscoveryService.discoverInstalledXcodes(activeDeveloperDir: env.activeDeveloperDir)
            let bytes = DownloadManager.shared.cacheSizeBytes()
            return (env, xcodes, bytes)
        }.value

        host = env
        installedXcodes = xcodes
        cacheSizeBytes = cacheBytes
        isSignedInToApple = AppleAuthService.shared.isSignedIn

        if selectedBaseXcode == nil || !xcodes.contains(where: { $0.path == selectedBaseXcode?.path }) {
            selectedBaseXcode = xcodes.first(where: { !$0.isPatched && $0.supports(architecture: env.architecture) })
                ?? xcodes.first(where: { $0.supports(architecture: env.architecture) })
                ?? xcodes.first
        }

        DiagnosticLogger.shared.log(
            .info,
            category: "discovery",
            "Host \(env.model) (\(env.architecture)) macOS \(env.osVersion) | found \(xcodes.count) Xcode(s)"
        )
    }

    func refreshCatalog(force: Bool) async {
        isLoadingCatalog = true
        defer { isLoadingCatalog = false }

        compatibility = await CatalogService.loadCompatibilityCatalog(allowRemoteRefresh: true)
        do {
            let releases = try await CatalogService.fetchXcodeReleases(forceRefresh: force)
            xcodeReleases = releases
            if selectedRelease == nil {
                selectedRelease = filteredReleases.first(where: { $0.versionNumber.hasPrefix("27.") }) ?? filteredReleases.first
            }
            syncMatchedToolchainAndOutputName()
        } catch let err as XLPGUIError {
            DiagnosticLogger.shared.log(.warning, category: "catalog", err.message)
            if force {
                presentError(err)
            }
        } catch {
            DiagnosticLogger.shared.log(.warning, category: "catalog", error.localizedDescription)
        }
    }

    func syncMatchedToolchainAndOutputName() {
        let targetVer: String
        let swiftHint: String?
        if sourceMode == .catalog, let rel = selectedRelease {
            targetVer = rel.versionNumber
            swiftHint = rel.swiftCompilerNumber
            let suffix = rel.isPrerelease ? "-\(rel.version.release?.label.replacingOccurrences(of: " ", with: "") ?? "Beta")" : ""
            outputName = "Xcode-\(rel.versionNumber)\(suffix)-Legacy.app"
        } else if let local = localTargetURL {
            targetVer = Self.inferVersion(fromLocalTarget: local)
            swiftHint = nil
            let stem = local.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "Xcode_", with: "")
            let label: String
            if local.pathExtension.lowercased() == "app" && !stem.hasPrefix(targetVer) {
                let suffix = stem == "Xcode" ? "" : stem.replacingOccurrences(of: "Xcode-", with: "")
                label = suffix.isEmpty ? targetVer : "\(targetVer)-\(suffix)"
            } else {
                label = stem
            }
            outputName = "Xcode-\(label)-Legacy.app"
        } else {
            return
        }

        if localSwiftURL == nil {
            selectedSwiftToolchain = compatibility.matchToolchain(forXcodeVersion: targetVer, swiftCompilerHint: swiftHint)
        }
    }

    func addExtraSDKSource(_ source: ExtraSDKSource) {
        guard !extraSDKSources.contains(where: { $0.id == source.id }) else { return }
        extraSDKSources.append(source)
    }

    func removeExtraSDKSource(_ source: ExtraSDKSource) {
        extraSDKSources.removeAll(where: { $0.id == source.id })
    }

    func openPatchFlow() {
        syncMatchedToolchainAndOutputName()
        route = .patchSetup
    }

    func startPatchFlow() {
        guard let base = selectedBaseXcode else {
            presentError(.general(
                title: "No Base Xcode Installed",
                message: "Install an Intel-capable Xcode (such as Xcode 26.6) in /Applications before patching.",
                phase: "preflight",
                recovery: .none
            ))
            return
        }

        if let host, !base.supports(architecture: host.architecture) {
            presentError(.general(
                title: "Incompatible Base Xcode Architecture",
                message: "\(base.name) only contains \(base.architectures.joined(separator: ", ")) and cannot run natively on this \(host.architecture) Mac.",
                phase: "preflight",
                recovery: .none
            ))
            return
        }

        let extraNeedsAppleAuth = extraSDKSources.contains(where: \.requiresAppleAuth)
        if sourceMode == .catalog {
            guard selectedRelease?.downloadURL != nil else {
                presentError(.general(
                    title: "Select a Target Xcode Version",
                    message: "Choose a target Xcode release from the catalog or switch to Local .xip or .app.",
                    phase: "preflight",
                    recovery: .none
                ))
                return
            }
            if !AppleAuthService.shared.isSignedIn {
                showAppleSignInSheet = true
                return
            }
        } else {
            if localTargetURL == nil {
                presentError(.general(
                    title: "Select a Local Xcode File",
                    message: "Choose a local Xcode .xip archive or extracted .app bundle.",
                    phase: "preflight",
                    recovery: .none
                ))
                return
            }
            if extraNeedsAppleAuth && !AppleAuthService.shared.isSignedIn {
                showAppleSignInSheet = true
                return
            }
        }

        if localSwiftURL == nil && selectedSwiftToolchain == nil {
            presentError(.general(
                title: "Select a Swift Toolchain",
                message: "No matching swift.org toolchain was selected. Choose one or pick a local Swift .pkg/.xctoolchain.",
                phase: "preflight",
                recovery: .none
            ))
            return
        }

        if let host, host.availableDiskGB < 18.0 {
            presentError(.insufficientDiskSpace(requiredGB: 18.0, availableGB: host.availableDiskGB))
            return
        }

        let config = PatchConfiguration(
            baseXcode: base,
            sourceMode: sourceMode,
            selectedRelease: selectedRelease,
            localTargetPath: localTargetURL,
            extraSDKSources: extraSDKSources,
            keepBaseSDKs: keepBaseSDKs,
            keepBaseToolchain: keepBaseToolchain,
            patchBundleVersion: patchBundleVersion,
            selectedSwiftToolchain: selectedSwiftToolchain,
            localSwiftPath: localSwiftURL,
            outputPath: resolvedOutputURL,
            spoofXcodeMetadata: spoofXcodeMetadata,
            setAsDefaultXcodeSelect: setAsDefaultXcodeSelect,
            skipMetalVerify: skipMetalVerify,
            overwriteExisting: true
        )

        route = .patchProgress
        currentStageIndex = 1
        let hasExtraDownloads = config.extraSDKSources.contains(where: \.requiresAppleAuth)
        totalStages = 4 + (hasExtraDownloads ? 1 : 0) + (config.setAsDefaultXcodeSelect ? 1 : 0)
        completedPhases = []
        liveLogLines = []
        progressFraction = 0
        progressIndeterminate = false
        isRunningOperation = true
        lastVerifyReport = nil

        activeTask = Task {
            await executePatchPipeline(config: config)
        }
    }

    func cancelActiveOperation() {
        DownloadManager.shared.cancelActiveDownload()
        XLPRunner.shared.cancelActiveProcess()
        activeTask?.cancel()
        appendLog("Operation canceled by user.")
        isRunningOperation = false
        route = .patchSetup
    }

    private func executePatchPipeline(config: PatchConfiguration) async {
        defer {
            isRunningOperation = false
            activeTask = nil
        }

        do {
            // Phase 1: Acquire target Xcode (.xip or local)
            currentStageIndex = 1
            let resolvedTargetPath: URL
            if config.sourceMode == .catalog, let release = config.selectedRelease, let dlURL = release.downloadURL {
                currentPhaseLabel = "Downloading \(release.displayTitle)"
                currentStepDetail = dlURL.lastPathComponent
                progressIndeterminate = false
                progressFraction = 0
                resolvedTargetPath = try await DownloadManager.shared.downloadFile(
                    from: dlURL,
                    filename: dlURL.lastPathComponent,
                    expectedSHA256: nil,
                    requiresAppleAuth: true,
                    onProgress: { [weak self] prog in
                        Task { @MainActor in
                            self?.progressFraction = prog.fractionCompleted * 0.35
                            self?.currentStepDetail = Self.formatDownloadProgress(prog)
                        }
                    }
                )
                completedPhases.append("Downloaded \(release.displayTitle)")
            } else if let local = config.localTargetPath {
                resolvedTargetPath = local
                progressFraction = 0.15
                completedPhases.append("Selected \(local.lastPathComponent)")
            } else {
                throw XLPGUIError.general(title: "Missing Target Xcode", message: "No target Xcode specified.", phase: "preflight")
            }

            try Task.checkCancellation()

            // Optional stage: Acquire any additional SDK sources (Apple downloads or local files)
            var resolvedExtraPaths: [URL] = []
            let catalogExtras = config.extraSDKSources.filter(\.requiresAppleAuth)
            if !config.extraSDKSources.isEmpty {
                if !catalogExtras.isEmpty {
                    currentStageIndex += 1
                }
                var dlIndex = 0
                for extra in config.extraSDKSources {
                    try Task.checkCancellation()
                    switch extra {
                    case .localPath(let url):
                        resolvedExtraPaths.append(url)
                    case .catalogRelease(let rel):
                        guard let dlURL = rel.downloadURL else { continue }
                        dlIndex += 1
                        let baseFrac = 0.25 + (Double(dlIndex - 1) / Double(max(1, catalogExtras.count))) * 0.15
                        let spanFrac = 0.15 / Double(max(1, catalogExtras.count))
                        currentPhaseLabel = "Downloading Extra SDKs (\(rel.displayTitle))"
                        currentStepDetail = dlURL.lastPathComponent
                        progressIndeterminate = false
                        let path = try await DownloadManager.shared.downloadFile(
                            from: dlURL,
                            filename: dlURL.lastPathComponent,
                            expectedSHA256: nil,
                            requiresAppleAuth: true,
                            onProgress: { [weak self] prog in
                                Task { @MainActor in
                                    self?.progressFraction = baseFrac + prog.fractionCompleted * spanFrac
                                    self?.currentStepDetail = Self.formatDownloadProgress(prog)
                                }
                            }
                        )
                        resolvedExtraPaths.append(path)
                        completedPhases.append("Downloaded \(rel.displayTitle) (extra SDK)")
                    }
                }
            }

            try Task.checkCancellation()

            // Phase 2: Acquire Swift toolchain (.pkg from swift.org or local)
            currentStageIndex += 1
            let resolvedSwiftPath: URL
            if let localSwift = config.localSwiftPath {
                resolvedSwiftPath = localSwift
                progressFraction = 0.55
                completedPhases.append("Selected \(localSwift.lastPathComponent)")
            } else if let spec = config.selectedSwiftToolchain {
                currentPhaseLabel = "Downloading \(spec.displayName)"
                currentStepDetail = spec.pkgURL.lastPathComponent
                progressIndeterminate = false
                resolvedSwiftPath = try await DownloadManager.shared.downloadFile(
                    from: spec.pkgURL,
                    filename: spec.pkgURL.lastPathComponent,
                    expectedSHA256: spec.sha256,
                    requiresAppleAuth: false,
                    verifySwiftPkgSignature: true,
                    onProgress: { [weak self] prog in
                        Task { @MainActor in
                            self?.progressFraction = 0.40 + prog.fractionCompleted * 0.20
                            self?.currentStepDetail = Self.formatDownloadProgress(prog)
                        }
                    }
                )
                completedPhases.append("Verified \(spec.displayName)")
            } else {
                throw XLPGUIError.general(title: "Missing Swift Toolchain", message: "No Swift toolchain selected.", phase: "preflight")
            }

            try Task.checkCancellation()

            // Phase 3: Run xlp patch with live JSON progress
            currentStageIndex += 1
            currentPhaseLabel = "Patching Xcode"
            currentStepDetail = "Starting xlp engine..."
            progressFraction = 0.60

            try await XLPRunner.shared.runPatch(
                baseXcode: config.baseXcode.path,
                targetXcode: resolvedTargetPath,
                swiftToolchain: resolvedSwiftPath,
                outputXcode: config.outputPath,
                extraSDKSources: resolvedExtraPaths,
                keepBaseSDKs: config.keepBaseSDKs,
                keepBaseToolchain: config.keepBaseToolchain,
                patchBundleVersion: config.patchBundleVersion,
                spoofMetadata: config.spoofXcodeMetadata,
                overwrite: config.overwriteExisting,
                onEvent: { [weak self] evt in
                    Task { @MainActor in
                        guard let self else { return }
                        if let step = evt.step, let total = evt.total, total > 0 {
                            self.progressIndeterminate = false
                            self.progressFraction = 0.60 + (Double(step) / Double(total)) * 0.30
                        }
                        if let msg = evt.message {
                            self.currentStepDetail = msg
                        }
                        if evt.phase == "resolve_target" {
                            self.currentPhaseLabel = "Preparing Target SDKs"
                        } else if evt.phase == "clone_base" {
                            self.currentPhaseLabel = "Cloning Base Xcode (APFS CoW)"
                        } else if evt.phase == "transplant_sdk" {
                            self.currentPhaseLabel = "Transplanting Platform SDKs"
                        } else if evt.phase == "overlay_toolchain" {
                            self.currentPhaseLabel = "Overlaying Hybrid Swift Toolchain"
                        } else if evt.phase == "add_extra_sdk" {
                            self.currentPhaseLabel = "Stacking Additional SDKs"
                        } else if evt.phase == "write_manifest" {
                            self.currentPhaseLabel = "Finalizing Patched Bundle"
                        }
                    }
                },
                onLogLine: { [weak self] line in
                    Task { @MainActor in
                        self?.appendLog(line)
                    }
                }
            )
            completedPhases.append("Built \(config.outputPath.lastPathComponent)")

            try Task.checkCancellation()

            // Phase 4: Optional xcode-select switch
            if config.setAsDefaultXcodeSelect {
                currentStageIndex += 1
                currentPhaseLabel = "Updating Default CLI Xcode"
                currentStepDetail = "Authorizing xcode-select -s..."
                progressFraction = 0.91
                try PrivilegeHelper.setDefaultXcodeSelect(to: config.outputPath)
                completedPhases.append("Set default xcode-select")
            }

            // Phase 5: Live xlp verify
            currentStageIndex = totalStages
            currentPhaseLabel = "Running Live Verification"
            currentStepDetail = "Compiling SwiftUI macros, arm64, Simulator, macOS, and Metal checks..."
            progressFraction = 0.94
            progressIndeterminate = false

            let expectedSDK = config.selectedRelease?.iosSDKNumber ?? config.selectedRelease?.versionNumber
            let report = try await XLPRunner.shared.runVerify(
                xcodePath: config.outputPath,
                expectedSDK: expectedSDK,
                skipMetal: config.skipMetalVerify,
                baseXcode: config.baseXcode.path
            )
            progressIndeterminate = false
            progressFraction = 1.0
            completedPhases.append("Verification complete (\(report.checks.filter(\.ok).count)/\(report.checks.count) passed)")

            lastPatchedXcodeURL = config.outputPath
            lastVerifyReport = report
            await refreshEnvironment()
            route = .patchResult
        } catch is CancellationError {
            DiagnosticLogger.shared.log(.info, category: "patch", "Patch workflow canceled")
            route = .patchSetup
        } catch let err as XLPGUIError {
            DiagnosticLogger.shared.log(.error, category: "patch", "\(err.title): \(err.message)")
            presentError(err)
            route = .patchSetup
        } catch {
            let wrapped = XLPGUIError.general(
                title: "Unexpected Patch Error",
                message: error.localizedDescription,
                phase: "patch",
                detail: String(describing: error)
            )
            DiagnosticLogger.shared.log(.error, category: "patch", error.localizedDescription)
            presentError(wrapped)
            route = .patchSetup
        }
    }

    func verifyExistingBundle(_ xcode: DetectedXcode) async {
        isVerifying = true
        inlineTaskLabel = "Verifying \(xcode.name) (SDKs, SwiftUI macros, arm64, Simulator, macOS, Metal)..."
        defer {
            isVerifying = false
            inlineTaskLabel = nil
        }
        do {
            let expected = xcode.manifest?.targetVersion
            let report = try await XLPRunner.shared.runVerify(
                xcodePath: xcode.path,
                expectedSDK: expected,
                skipMetal: false,
                baseXcode: selectedBaseXcode?.path
            )
            lastPatchedXcodeURL = xcode.path
            lastVerifyReport = report
            route = .patchResult
        } catch let err as XLPGUIError {
            presentError(err)
        } catch {
            presentError(.general(title: "Verification Failed", message: error.localizedDescription, phase: "verify"))
        }
    }

    func installMetalToolchainAndReverify() async {
        guard !isInstallingMetal else { return }
        isInstallingMetal = true
        inlineTaskLabel = "Downloading and installing Metal Toolchain..."
        defer {
            isInstallingMetal = false
            inlineTaskLabel = nil
        }
        let devDir = (lastPatchedXcodeURL ?? selectedBaseXcode?.path)?.appendingPathComponent("Contents/Developer").path ?? ""
        do {
            try await XLPRunner.shared.installMetalToolchain(developerDir: devDir) { [weak self] line in
                Task { @MainActor in self?.appendLog(line) }
            }
            await refreshEnvironment()
            if let patched = lastPatchedXcodeURL {
                let report = try await XLPRunner.shared.runVerify(
                    xcodePath: patched,
                    expectedSDK: nil,
                    skipMetal: false,
                    baseXcode: selectedBaseXcode?.path
                )
                lastVerifyReport = report
            }
        } catch let err as XLPGUIError {
            presentError(err)
        } catch {
            presentError(.general(title: "Metal Toolchain Install Failed", message: error.localizedDescription, phase: "metal_toolchain"))
        }
    }

    func switchDefaultXcodeSelect(to url: URL) async {
        do {
            try PrivilegeHelper.setDefaultXcodeSelect(to: url)
            await refreshEnvironment()
        } catch is CancellationError {
            return
        } catch let err as XLPGUIError {
            presentError(err)
        } catch {
            presentError(.general(title: "Could Not Update xcode-select", message: error.localizedDescription, phase: "privilege"))
        }
    }

    func clearDownloadCache() {
        do {
            try DownloadManager.shared.clearCache()
            cacheSizeBytes = DownloadManager.shared.cacheSizeBytes()
        } catch {
            presentError(.general(title: "Failed to Clear Cache", message: error.localizedDescription, phase: "cache"))
        }
    }

    func checkForUpdates(manual: Bool) async {
        guard !isCheckingForUpdates else { return }
        isCheckingForUpdates = true
        defer { isCheckingForUpdates = false }

        do {
            if let release = try await UpdateService.shared.checkForUpdates(
                manual: manual,
                includePrereleases: includePrereleaseUpdates
            ) {
                if availableUpdate?.tagName != release.tagName {
                    updateBannerDismissedForSession = false
                }
                availableUpdate = release
                updateStatusBanner = nil
                if manual {
                    showUpdateSheet = true
                }
            } else {
                availableUpdate = nil
                if manual {
                    updateStatusBanner = "XcodeLegacyPatcher \(AppConfig.appVersion) is up to date."
                }
            }
        } catch let err as XLPGUIError {
            if manual { presentError(err) }
        } catch {
            if manual {
                presentError(.general(title: "Update Check Failed", message: error.localizedDescription, phase: "updater"))
            }
        }
    }

    func dismissUpdateBannerForSession() {
        updateBannerDismissedForSession = true
    }

    func skipAvailableUpdate() {
        if let version = availableUpdate?.version {
            UpdateService.shared.skip(version: version)
        }
        availableUpdate = nil
        showUpdateSheet = false
        updateBannerDismissedForSession = false
    }

    func openUpdatesFromFooter() async {
        if availableUpdate != nil {
            showUpdateSheet = true
        } else {
            await checkForUpdates(manual: true)
        }
    }

    func setIncludePrereleaseUpdates(_ enabled: Bool) async {
        includePrereleaseUpdates = enabled
        UpdateService.shared.includePrereleases = enabled
        if showUpdateSheet {
            await checkForUpdates(manual: true)
        }
    }

    func presentError(_ error: XLPGUIError) {
        activeError = error
        showErrorReportSheet = true
    }

    func makeDiagnosticContext() -> DiagnosticReportContext {
        DiagnosticReportContext(
            host: host,
            installedXcodes: installedXcodes,
            lastError: activeError,
            verifyReport: lastVerifyReport,
            targetBundleURL: lastPatchedXcodeURL
        )
    }

    func openLogsFolder() {
        try? FileManager.default.createDirectory(at: AppConfig.logsDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(AppConfig.logsDirectory)
    }

    func appendLog(_ line: String) {
        liveLogLines.append(DiagnosticRedactor.redactSecrets(line))
        if liveLogLines.count > 400 {
            liveLogLines.removeFirst(liveLogLines.count - 400)
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func inferVersion(fromLocalTarget url: URL) -> String {
        if url.pathExtension.lowercased() == "app" {
            let infoURL = url.appendingPathComponent("Contents/Info.plist")
            if let data = try? Data(contentsOf: infoURL),
               let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let version = dict["CFBundleShortVersionString"] as? String,
               !version.isEmpty {
                return version
            }
        }
        return url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "Xcode_", with: "")
    }

    private static func formatDownloadProgress(_ prog: DownloadProgress) -> String {
        let written = formatBytes(prog.bytesWritten)
        let total = prog.totalBytes > 0 ? formatBytes(prog.totalBytes) : "Unknown size"
        if prog.bytesPerSecond > 0 {
            let speed = ByteCountFormatter.string(fromByteCount: Int64(prog.bytesPerSecond), countStyle: .file)
            return "\(written) / \(total) (\(speed)/s)"
        }
        return "\(written) / \(total)"
    }
}
