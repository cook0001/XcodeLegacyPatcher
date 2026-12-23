// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import AppKit
import Foundation

enum UpdateInstallOutcome: Sendable, Equatable {
    case relaunching
    case openedDMGInFinder(URL, reason: String)
}

struct CodeSignIdentity: Equatable, Sendable {
    let teamIdentifier: String?
    let isDeveloperID: Bool
    let isAdHoc: Bool
    let identifier: String?
}

final class UpdateService: @unchecked Sendable {
    static let shared = UpdateService()

    private let skippedVersionKey = "xlp.updater.skippedVersion"
    private let autoCheckKey = "xlp.updater.autoCheckEnabled"
    private let includePrereleasesKey = "xlp.updater.includePrereleases"
    private let lastCheckDateKey = "xlp.updater.lastCheckDate"

    private let stateLock = NSLock()
    private let downloader = UpdateDownloader()
    private var installCancelled = false

    var autoCheckEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: autoCheckKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: autoCheckKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: autoCheckKey)
        }
    }

    var includePrereleases: Bool {
        get {
            UserDefaults.standard.bool(forKey: includePrereleasesKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: includePrereleasesKey)
        }
    }

    var skippedVersion: String? {
        get { UserDefaults.standard.string(forKey: skippedVersionKey) }
        set { UserDefaults.standard.set(newValue, forKey: skippedVersionKey) }
    }

    func skip(version: String) {
        skippedVersion = version
        DiagnosticLogger.shared.log(.info, category: "updater", "User skipped update version \(version)")
    }

    func shouldRunAutomaticCheck() -> Bool {
        guard autoCheckEnabled, AppConfig.latestReleaseAPIURL != nil else { return false }
        if let last = UserDefaults.standard.object(forKey: lastCheckDateKey) as? Date,
           Date().timeIntervalSince(last) < 24 * 3600 {
            return false
        }
        return true
    }

    func cancelActiveInstall() {
        stateLock.lock()
        installCancelled = true
        stateLock.unlock()
        downloader.cancelActiveDownload()
        DiagnosticLogger.shared.log(.info, category: "updater", "User canceled active update installation")
    }

    private func resetCancellation() {
        stateLock.lock()
        installCancelled = false
        stateLock.unlock()
    }

    private func checkCancelled() throws {
        try Task.checkCancellation()
        stateLock.lock()
        let cancelled = installCancelled
        stateLock.unlock()
        if cancelled {
            throw CancellationError()
        }
    }

    func checkForUpdates(manual: Bool, includePrereleases: Bool? = nil) async throws -> UpdateRelease? {
        let allowPrereleases = includePrereleases ?? self.includePrereleases
        let targetURL = allowPrereleases ? AppConfig.releasesAPIURL : AppConfig.latestReleaseAPIURL
        guard let apiURL = targetURL else {
            if manual {
                throw XLPGUIError.general(
                    title: "Updater Not Configured",
                    message: "No GitHub repository is configured for update checks in Info.plist.",
                    phase: "updater",
                    recovery: .none
                )
            }
            return nil
        }

        var endpoints: [URL] = []
        if !allowPrereleases, AppConfig.githubRepository.lowercased() == "cook0001/xcodelegacypatcher",
           let proxyURL = URL(string: "https://updates.patchcraft.dev/xlp/releases/latest") {
            endpoints.append(proxyURL)
        }
        endpoints.append(apiURL)

        var fetchedData: Data?
        var fetchedResponse: URLResponse?
        var lastError: Error?
        var usedURL = apiURL

        for candidate in endpoints {
            usedURL = candidate
            var request = URLRequest(url: candidate, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("XcodeLegacyPatcher/\(AppConfig.appVersion)", forHTTPHeaderField: "User-Agent")
            do {
                let (d, r) = try await URLSession.shared.data(for: request)
                if let http = r as? HTTPURLResponse, !(200...299).contains(http.statusCode), candidate != endpoints.last {
                    continue
                }
                fetchedData = d
                fetchedResponse = r
                break
            } catch {
                lastError = error
                if candidate == endpoints.last {
                    throw error
                }
            }
        }
        guard let data = fetchedData, let response = fetchedResponse else {
            throw lastError ?? URLError(.cannotLoadFromNetwork)
        }
        UserDefaults.standard.set(Date(), forKey: lastCheckDateKey)

        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 {
                DiagnosticLogger.shared.log(.info, category: "updater", "No GitHub Releases published yet for \(AppConfig.githubRepository)")
                return nil
            }
            if !(200...299).contains(http.statusCode) {
                throw XLPGUIError.general(
                    title: "Update Check Failed",
                    message: "GitHub returned HTTP \(http.statusCode) while checking for updates.",
                    phase: "updater",
                    detail: "url=\(usedURL.absoluteString) status=\(http.statusCode)",
                    recovery: .retry
                )
            }
        }

        let parsedRelease: UpdateRelease?
        if allowPrereleases {
            parsedRelease = try Self.parseGitHubReleases(data: data, includePrereleases: true)
        } else {
            parsedRelease = try Self.parseGitHubRelease(data: data)
        }

        guard let release = parsedRelease else {
            DiagnosticLogger.shared.log(.info, category: "updater", "No matching GitHub Releases available")
            return nil
        }

        guard Self.isNewer(candidate: release.version, current: AppConfig.appVersion) else {
            DiagnosticLogger.shared.log(.info, category: "updater", "App is up to date (\(AppConfig.appVersion) >= \(release.version))")
            return nil
        }
        if !manual && skippedVersion == release.version {
            DiagnosticLogger.shared.log(.info, category: "updater", "Ignoring skipped release \(release.version)")
            return nil
        }
        DiagnosticLogger.shared.log(.info, category: "updater", "Update available: \(release.version) (current \(AppConfig.appVersion), prerelease=\(release.isPrerelease))")
        return release
    }

    func downloadAndInstall(
        release: UpdateRelease,
        onStatus: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> UpdateInstallOutcome {
        resetCancellation()

        guard let dmgURL = release.dmgAssetURL, let dmgName = release.dmgAssetName else {
            throw XLPGUIError.general(
                title: "No macOS App Installer in Release",
                message: "Release \(release.tagName) does not attach a .dmg installer. Open the release page in your browser instead.",
                phase: "updater",
                recovery: .none
            )
        }

        guard Self.isTrustedGitHubDownloadURL(dmgURL) else {
            throw XLPGUIError.general(
                title: "Untrusted Update Download URL",
                message: "Refusing to download update from untrusted host: \(dmgURL.host ?? dmgURL.absoluteString).",
                phase: "updater",
                recovery: .none
            )
        }

        guard let sumsURL = release.checksumAssetURL else {
            throw XLPGUIError.general(
                title: "Missing Release Checksum",
                message: "Release \(release.tagName) is missing SHA256SUMS.txt; refusing unverified self-update.",
                phase: "updater",
                recovery: .none
            )
        }

        guard Self.isTrustedGitHubDownloadURL(sumsURL) else {
            throw XLPGUIError.general(
                title: "Untrusted Checksum URL",
                message: "Refusing to fetch release checksums from untrusted host: \(sumsURL.host ?? sumsURL.absoluteString).",
                phase: "updater",
                recovery: .none
            )
        }

        onStatus("Fetching release checksums...")
        var sumsRequest = URLRequest(url: sumsURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        sumsRequest.setValue("XcodeLegacyPatcher/\(AppConfig.appVersion)", forHTTPHeaderField: "User-Agent")
        let (sumsData, sumsResp) = try await URLSession.shared.data(for: sumsRequest)
        if let finalURL = sumsResp.url, !Self.isTrustedGitHubDownloadURL(finalURL) {
            throw XLPGUIError.general(
                title: "Untrusted Checksum Redirect",
                message: "Checksum download redirected to an untrusted host: \(finalURL.host ?? finalURL.absoluteString).",
                phase: "updater",
                recovery: .none
            )
        }

        var expectedSHA256: String?
        if let http = sumsResp as? HTTPURLResponse, (200...299).contains(http.statusCode),
           let text = String(data: sumsData, encoding: .utf8) {
            expectedSHA256 = Self.parseSHA256Sums(text)[dmgName]
        }
        guard let expectedSHA256 else {
            throw XLPGUIError.general(
                title: "Missing Release Checksum",
                message: "Release \(release.tagName) is missing a SHA-256 entry for \(dmgName) in SHA256SUMS.txt; refusing unverified self-update.",
                phase: "updater",
                recovery: .none
            )
        }

        try checkCancelled()

        let fm = FileManager.default
        try fm.createDirectory(at: AppConfig.downloadsDirectory, withIntermediateDirectories: true)
        let localDMG = AppConfig.downloadsDirectory.appendingPathComponent("update-\(release.version)-\(dmgName)")

        if fm.fileExists(atPath: localDMG.path) {
            let cachedHash = (try? DownloadManager.sha256Hex(of: localDMG))?.lowercased()
            if cachedHash == expectedSHA256.lowercased() {
                onStatus("Using verified cached \(dmgName)...")
                onProgress(1.0)
            } else {
                try? fm.removeItem(at: localDMG)
                onStatus("Downloading \(dmgName)...")
                _ = try await downloader.downloadFile(from: dmgURL, to: localDMG, onProgress: onProgress)
            }
        } else {
            onStatus("Downloading \(dmgName)...")
            _ = try await downloader.downloadFile(from: dmgURL, to: localDMG, onProgress: onProgress)
        }

        try checkCancelled()

        onStatus("Verifying DMG SHA-256 checksum...")
        let actualSHA256 = try DownloadManager.sha256Hex(of: localDMG)
        if actualSHA256.lowercased() != expectedSHA256.lowercased() {
            try? fm.removeItem(at: localDMG)
            throw XLPGUIError.checksumMismatch(file: dmgName, expected: expectedSHA256, actual: actualSHA256)
        }

        try checkCancelled()

        onStatus("Verifying update bundle signature...")
        let workDir = fm.temporaryDirectory.appendingPathComponent("xlp-update-\(UUID().uuidString)", isDirectory: true)
        let mountPoint = workDir.appendingPathComponent("mount", isDirectory: true)
        let stagedApp = workDir.appendingPathComponent("XcodeLegacyPatcher.app", isDirectory: true)
        try fm.createDirectory(at: mountPoint, withIntermediateDirectories: true)

        var keepWorkDirForRelaunch = false
        defer {
            _ = XcodeDiscoveryService.runSimple("/usr/bin/hdiutil", ["detach", "-quiet", mountPoint.path])
            if !keepWorkDirForRelaunch {
                try? fm.removeItem(at: workDir)
            }
        }

        try runVerified("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-mountpoint", mountPoint.path, localDMG.path])

        let mountedApp = mountPoint.appendingPathComponent("XcodeLegacyPatcher.app")
        guard fm.fileExists(atPath: mountedApp.path) else {
            throw XLPGUIError.general(
                title: "Invalid Update Image",
                message: "Downloaded disk image does not contain XcodeLegacyPatcher.app.",
                phase: "updater"
            )
        }

        try checkCancelled()

        try runVerified("/usr/bin/ditto", [mountedApp.path, stagedApp.path])

        let stagedPlistURL = stagedApp.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: stagedPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else {
            throw XLPGUIError.general(
                title: "Invalid Update Bundle",
                message: "Staged XcodeLegacyPatcher.app is missing a readable Info.plist.",
                phase: "updater"
            )
        }

        if let expectedBundleID = Bundle.main.bundleIdentifier {
            let candidateBundleID = plist["CFBundleIdentifier"] as? String
            guard candidateBundleID == expectedBundleID else {
                throw XLPGUIError.general(
                    title: "Update Bundle Identifier Mismatch",
                    message: "Update bundle identifier (\(candidateBundleID ?? "none")) does not match \(expectedBundleID).",
                    phase: "updater",
                    recovery: .none
                )
            }
        }

        let osVer = ProcessInfo.processInfo.operatingSystemVersion
        let hostOSString = "\(osVer.majorVersion).\(osVer.minorVersion).\(osVer.patchVersion)"
        let requiredMinOS = plist["LSMinimumSystemVersion"] as? String
        guard Self.isMinimumOSCompatible(requiredMinOS: requiredMinOS, hostOS: hostOSString) else {
            throw XLPGUIError.general(
                title: "Update Requires Newer macOS",
                message: "XcodeLegacyPatcher \(release.version) requires macOS \(requiredMinOS ?? "newer"), but this Mac is running macOS \(hostOSString).",
                phase: "updater",
                recovery: .none
            )
        }

        try runVerified("/usr/bin/codesign", ["--verify", "--deep", "--strict", stagedApp.path])

        let currentApp = Bundle.main.bundleURL
        let currentCodeSignOutput = captureCombinedOutput("/usr/bin/codesign", ["-dv", "--verbose=4", currentApp.path])
        let stagedCodeSignOutput = captureCombinedOutput("/usr/bin/codesign", ["-dv", "--verbose=4", stagedApp.path])
        let currentIdentity = Self.parseCodeSignInfo(currentCodeSignOutput)
        let stagedIdentity = Self.parseCodeSignInfo(stagedCodeSignOutput)
        try Self.validateSigningCompatibility(current: currentIdentity, candidate: stagedIdentity)

        if currentIdentity.isDeveloperID {
            try runVerified("/usr/sbin/spctl", ["--assess", "--type", "exec", stagedApp.path])
        }

        try checkCancelled()

        if currentApp.pathExtension != "app" || Self.isTranslocatedOrReadOnly(bundleURL: currentApp) {
            let reason = currentApp.pathExtension != "app"
                ? "Running outside an .app bundle; install the verified update from the opened disk image."
                : "App is running from a read-only or App Translocated volume and cannot replace itself in place. The verified DMG has been revealed in Finder."
            DiagnosticLogger.shared.log(.info, category: "updater", "Falling back to Finder reveal for \(localDMG.lastPathComponent): \(reason)")
            await MainActor.run {
                NSWorkspace.shared.activateFileViewerSelecting([localDMG])
            }
            return .openedDMGInFinder(localDMG, reason: reason)
        }

        onStatus("Installing update and relaunching...")
        let pid = ProcessInfo.processInfo.processIdentifier
        let needsElevation = Self.needsPrivilegeElevation(for: currentApp)
        let relaunchUID: uid_t? = needsElevation ? getuid() : nil
        let scriptURL = workDir.appendingPathComponent("apply_update.sh")
        let script = Self.buildAtomicInstallScript(
            pid: pid,
            currentApp: currentApp,
            stagedApp: stagedApp,
            workDir: workDir,
            relaunchUID: relaunchUID
        )
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        keepWorkDirForRelaunch = true
        if needsElevation {
            _ = try PrivilegeHelper.runWithAdministratorPrivileges(
                shellCommand: "/bin/sh \(PrivilegeHelper.shellQuote(scriptURL.path)) >/dev/null 2>&1 &"
            )
        } else {
            let launcher = Process()
            launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
            launcher.arguments = [scriptURL.path]
            try launcher.run()
        }

        DiagnosticLogger.shared.log(.info, category: "updater", "Launched verified updater for \(release.version) (elevated=\(needsElevation)); terminating for relaunch")
        await MainActor.run {
            NSApp.terminate(nil)
        }
        return .relaunching
    }

    // MARK: - Pure Parsing & Verification Helpers

    private struct GHAsset: Decodable {
        let name: String
        let browserDownloadURL: String
        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }

    private struct GHRelease: Decodable {
        let tagName: String
        let body: String?
        let htmlURL: String
        let prerelease: Bool?
        let draft: Bool?
        let assets: [GHAsset]
        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case body
            case htmlURL = "html_url"
            case prerelease
            case draft
            case assets
        }

        func toUpdateRelease() -> UpdateRelease {
            let version = tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName
            let dmgAsset = assets.first { $0.name.lowercased().hasSuffix(".dmg") }
            let sumsAsset = assets.first { $0.name.uppercased() == "SHA256SUMS.TXT" }

            return UpdateRelease(
                tagName: tagName,
                version: version,
                isPrerelease: prerelease ?? false,
                releaseNotes: body ?? "",
                htmlURL: URL(string: htmlURL) ?? URL(string: "https://github.com/\(AppConfig.githubRepository)/releases")!,
                dmgAssetURL: dmgAsset.flatMap { URL(string: $0.browserDownloadURL) },
                dmgAssetName: dmgAsset?.name,
                checksumAssetURL: sumsAsset.flatMap { URL(string: $0.browserDownloadURL) }
            )
        }
    }

    static func parseGitHubRelease(data: Data) throws -> UpdateRelease {
        let decoded = try JSONDecoder().decode(GHRelease.self, from: data)
        return decoded.toUpdateRelease()
    }

    static func parseGitHubReleases(data: Data, includePrereleases: Bool) throws -> UpdateRelease? {
        let decoded = try JSONDecoder().decode([GHRelease].self, from: data)
        let eligible = decoded.filter { rel in
            if rel.draft == true { return false }
            if !includePrereleases && rel.prerelease == true { return false }
            return true
        }.map { $0.toUpdateRelease() }

        return eligible.max { lhs, rhs in
            CatalogService.compareVersions(lhs.version, rhs.version) == .orderedAscending
        }
    }

    static func parseSHA256Sums(_ text: String) -> [String: String] {
        var map: [String: String] = [:]
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
            guard parts.count == 2 else { continue }
            let hash = String(parts[0]).lowercased()
            let name = String(parts[1]).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "*", with: "")
            map[name] = hash
        }
        return map
    }

    static func isNewer(candidate: String, current: String) -> Bool {
        CatalogService.compareVersions(candidate, current) == .orderedDescending
    }

    static func isTrustedGitHubDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        return host == "github.com"
            || host == "githubusercontent.com"
            || host.hasSuffix(".githubusercontent.com")
    }

    static func parseCodeSignInfo(_ output: String) -> CodeSignIdentity {
        var teamID: String?
        var isDeveloperID = false
        var isAdHoc = false
        var identifier: String?

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("TeamIdentifier=") {
                let value = String(line.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty && value.lowercased() != "not set" {
                    teamID = value
                }
            } else if line.hasPrefix("Authority=") {
                let value = String(line.dropFirst("Authority=".count))
                if value.hasPrefix("Developer ID Application:") {
                    isDeveloperID = true
                }
            } else if line.hasPrefix("Signature=") {
                let value = String(line.dropFirst("Signature=".count)).trimmingCharacters(in: .whitespaces).lowercased()
                if value == "adhoc" {
                    isAdHoc = true
                }
            } else if line.hasPrefix("Identifier=") {
                let value = String(line.dropFirst("Identifier=".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty {
                    identifier = value
                }
            }
        }

        return CodeSignIdentity(
            teamIdentifier: teamID,
            isDeveloperID: isDeveloperID,
            isAdHoc: isAdHoc,
            identifier: identifier
        )
    }

    static func validateSigningCompatibility(current: CodeSignIdentity, candidate: CodeSignIdentity) throws {
        let currentPinned = current.isDeveloperID || !(current.teamIdentifier ?? "").isEmpty
        if currentPinned {
            guard candidate.isDeveloperID, candidate.teamIdentifier == current.teamIdentifier else {
                throw XLPGUIError.general(
                    title: "Update Signature Mismatch",
                    message: "The downloaded update is not signed with the same Developer ID Team (\(current.teamIdentifier ?? "unknown")) as the installed app.",
                    phase: "updater",
                    recovery: .none
                )
            }
        } else {
            guard candidate.isAdHoc || candidate.isDeveloperID else {
                throw XLPGUIError.general(
                    title: "Update Signature Invalid",
                    message: "The downloaded update does not have a valid ad-hoc or Developer ID signature.",
                    phase: "updater",
                    recovery: .none
                )
            }
        }
    }

    static func isMinimumOSCompatible(requiredMinOS: String?, hostOS: String) -> Bool {
        guard let requiredMinOS = requiredMinOS?.trimmingCharacters(in: .whitespacesAndNewlines),
              !requiredMinOS.isEmpty else {
            return true
        }
        return CatalogService.compareVersions(hostOS, requiredMinOS) != .orderedAscending
    }

    static func isTranslocatedOrReadOnly(bundleURL: URL) -> Bool {
        if bundleURL.path.contains("/AppTranslocation/") {
            return true
        }
        if let values = try? bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
           values.volumeIsReadOnly == true {
            return true
        }
        return false
    }

    static func needsPrivilegeElevation(for bundleURL: URL) -> Bool {
        let fm = FileManager.default
        let parent = bundleURL.deletingLastPathComponent()
        return !(fm.isWritableFile(atPath: bundleURL.path) && fm.isWritableFile(atPath: parent.path))
    }

    static func buildAtomicInstallScript(
        pid: Int32,
        currentApp: URL,
        stagedApp: URL,
        workDir: URL,
        relaunchUID: uid_t?
    ) -> String {
        let parent = currentApp.deletingLastPathComponent()
        let backupApp = parent.appendingPathComponent(".\(currentApp.lastPathComponent).xlp-backup-\(pid)")
        let qCurrent = PrivilegeHelper.shellQuote(currentApp.path)
        let qStaged = PrivilegeHelper.shellQuote(stagedApp.path)
        let qBackup = PrivilegeHelper.shellQuote(backupApp.path)
        let qWorkDir = PrivilegeHelper.shellQuote(workDir.path)

        let relaunchCmd: String
        if let uid = relaunchUID {
            relaunchCmd = "/bin/launchctl asuser \(uid) /usr/bin/open -n \"$CURRENT\""
        } else {
            relaunchCmd = "/usr/bin/open -n \"$CURRENT\""
        }

        return """
        #!/bin/sh
        set -eu
        CURRENT=\(qCurrent)
        STAGED=\(qStaged)
        BACKUP=\(qBackup)
        WORKDIR=\(qWorkDir)

        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done

        rm -rf "$BACKUP"
        mv "$CURRENT" "$BACKUP"
        if ! /usr/bin/ditto "$STAGED" "$CURRENT"; then
            rm -rf "$CURRENT"
            mv "$BACKUP" "$CURRENT" || true
            exit 1
        fi
        rm -rf "$BACKUP" "$WORKDIR"
        \(relaunchCmd)
        """
    }

    // MARK: - Subprocess Helpers

    private func runVerified(_ executable: String, _ args: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        let errPipe = Pipe()
        proc.standardOutput = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw XLPGUIError.general(
                title: "Update Verification Failed",
                message: "\(URL(fileURLWithPath: executable).lastPathComponent) exited with status \(proc.terminationStatus).",
                phase: "updater",
                detail: errText
            )
        }
    }

    private func captureCombinedOutput(_ executable: String, _ args: [String]) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return out + "\n" + err
        } catch {
            return ""
        }
    }
}

private final class UpdateDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var activeTask: URLSessionDownloadTask?
    private var activeContinuation: CheckedContinuation<URL, Error>?
    private var activeDestination: URL?
    private var activeProgressHandler: (@Sendable (Double) -> Void)?
    private var lastReportDate = Date.distantPast

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 1800
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func downloadFile(
        from url: URL,
        to destination: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("XcodeLegacyPatcher/\(AppConfig.appVersion)", forHTTPHeaderField: "User-Agent")

        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            activeContinuation = continuation
            activeDestination = destination
            activeProgressHandler = onProgress
            lastReportDate = Date.distantPast
            let task = session.downloadTask(with: request)
            activeTask = task
            lock.unlock()
            task.resume()
        }
    }

    func cancelActiveDownload() {
        lock.lock()
        let task = activeTask
        lock.unlock()
        task?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date()
        lock.lock()
        let handler = activeProgressHandler
        let shouldReport = now.timeIntervalSince(lastReportDate) >= 0.1 || totalBytesWritten == totalBytesExpectedToWrite
        if shouldReport {
            lastReportDate = now
        }
        lock.unlock()

        if shouldReport, let handler, totalBytesExpectedToWrite > 0 {
            let frac = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            handler(frac)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        lock.lock()
        let destination = activeDestination
        let continuation = activeContinuation
        activeContinuation = nil
        activeTask = nil
        activeDestination = nil
        activeProgressHandler = nil
        lock.unlock()

        guard let destination, let continuation else { return }

        if let http = downloadTask.response as? HTTPURLResponse {
            if let finalURL = http.url, !UpdateService.isTrustedGitHubDownloadURL(finalURL) {
                continuation.resume(throwing: XLPGUIError.general(
                    title: "Untrusted Update Redirect",
                    message: "Update download redirected to an untrusted host: \(finalURL.host ?? finalURL.absoluteString).",
                    phase: "updater",
                    recovery: .none
                ))
                return
            }
            if !(200...299).contains(http.statusCode) {
                continuation.resume(throwing: XLPGUIError.general(
                    title: "Update Download Failed",
                    message: "Server returned HTTP \(http.statusCode) while downloading \(destination.lastPathComponent).",
                    phase: "updater",
                    detail: "status=\(http.statusCode) url=\(http.url?.absoluteString ?? "")",
                    recovery: .retry
                ))
                return
            }
        }

        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
            continuation.resume(returning: destination)
        } catch {
            continuation.resume(throwing: XLPGUIError.general(
                title: "Could Not Save Update",
                message: error.localizedDescription,
                phase: "updater",
                detail: String(describing: error),
                recovery: .retry
            ))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        lock.lock()
        let continuation = activeContinuation
        activeContinuation = nil
        activeTask = nil
        activeDestination = nil
        activeProgressHandler = nil
        lock.unlock()

        guard let continuation else { return }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            continuation.resume(throwing: CancellationError())
            return
        }
        continuation.resume(throwing: XLPGUIError.general(
            title: "Update Download Interrupted",
            message: error.localizedDescription,
            phase: "updater",
            detail: String(describing: error),
            recovery: .retry
        ))
    }
}
