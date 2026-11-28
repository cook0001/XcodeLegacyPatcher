import AppKit
import Foundation

final class UpdateService: @unchecked Sendable {
    static let shared = UpdateService()

    private let skippedVersionKey = "xlp.updater.skippedVersion"
    private let autoCheckKey = "xlp.updater.autoCheckEnabled"
    private let lastCheckDateKey = "xlp.updater.lastCheckDate"

    var autoCheckEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: autoCheckKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: autoCheckKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: autoCheckKey)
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

    func checkForUpdates(manual: Bool) async throws -> UpdateRelease? {
        guard let apiURL = AppConfig.latestReleaseAPIURL else {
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

        var request = URLRequest(url: apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("XcodeLegacyPatcher/\(AppConfig.appVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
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
                    detail: "url=\(apiURL.absoluteString) status=\(http.statusCode)",
                    recovery: .retry
                )
            }
        }

        let release = try Self.parseGitHubRelease(data: data)
        guard Self.isNewer(candidate: release.version, current: AppConfig.appVersion) else {
            DiagnosticLogger.shared.log(.info, category: "updater", "App is up to date (\(AppConfig.appVersion) >= \(release.version))")
            return nil
        }
        if !manual && skippedVersion == release.version {
            DiagnosticLogger.shared.log(.info, category: "updater", "Ignoring skipped release \(release.version)")
            return nil
        }
        DiagnosticLogger.shared.log(.info, category: "updater", "Update available: \(release.version) (current \(AppConfig.appVersion))")
        return release
    }

    func downloadAndInstall(
        release: UpdateRelease,
        onStatus: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard let dmgURL = release.dmgAssetURL, let dmgName = release.dmgAssetName else {
            throw XLPGUIError.general(
                title: "No macOS App Installer in Release",
                message: "Release \(release.tagName) does not attach a .dmg installer. Open the release page in your browser instead.",
                phase: "updater",
                recovery: .none
            )
        }

        var expectedSHA256: String?
        if let sumsURL = release.checksumAssetURL {
            onStatus("Fetching release checksums...")
            let (sumsData, sumsResp) = try await URLSession.shared.data(from: sumsURL)
            if let http = sumsResp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let text = String(data: sumsData, encoding: .utf8) {
                expectedSHA256 = Self.parseSHA256Sums(text)[dmgName]
            }
        }
        guard let expectedSHA256 else {
            throw XLPGUIError.general(
                title: "Missing Release Checksum",
                message: "Release \(release.tagName) is missing a SHA-256 entry for \(dmgName) in SHA256SUMS.txt; refusing unverified self-update.",
                phase: "updater",
                recovery: .none
            )
        }

        onStatus("Downloading \(dmgName)...")
        let localDMG = try await DownloadManager.shared.downloadFile(
            from: dmgURL,
            filename: "update-\(release.version)-\(dmgName)",
            expectedSHA256: expectedSHA256,
            requiresAppleAuth: false,
            onProgress: { prog in onProgress(prog.fractionCompleted) }
        )

        onStatus("Verifying update bundle signature...")
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("xlp-update-\(UUID().uuidString)", isDirectory: true)
        let mountPoint = workDir.appendingPathComponent("mount", isDirectory: true)
        let stagedApp = workDir.appendingPathComponent("XcodeLegacyPatcher.app", isDirectory: true)
        try fm.createDirectory(at: mountPoint, withIntermediateDirectories: true)

        try runVerified("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-mountpoint", mountPoint.path, localDMG.path])
        defer {
            _ = XcodeDiscoveryService.runSimple("/usr/bin/hdiutil", ["detach", "-quiet", mountPoint.path])
        }

        let mountedApp = mountPoint.appendingPathComponent("XcodeLegacyPatcher.app")
        guard fm.fileExists(atPath: mountedApp.path) else {
            throw XLPGUIError.general(
                title: "Invalid Update Image",
                message: "Downloaded disk image does not contain XcodeLegacyPatcher.app.",
                phase: "updater"
            )
        }

        try runVerified("/usr/bin/ditto", [mountedApp.path, stagedApp.path])
        try runVerified("/usr/bin/codesign", ["--verify", "--deep", "--strict", stagedApp.path])

        let currentApp = Bundle.main.bundleURL
        guard currentApp.pathExtension == "app" else {
            throw XLPGUIError.general(
                title: "Cannot Self-Replace Non-Bundle Binary",
                message: "Install the verified update manually from \(stagedApp.path).",
                phase: "updater"
            )
        }

        onStatus("Installing update and relaunching...")
        let pid = ProcessInfo.processInfo.processIdentifier
        let scriptURL = workDir.appendingPathComponent("apply_update.sh")
        let script = """
        #!/bin/sh
        set -e
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        rm -rf \(PrivilegeHelper.shellQuote(currentApp.path))
        /usr/bin/ditto \(PrivilegeHelper.shellQuote(stagedApp.path)) \(PrivilegeHelper.shellQuote(currentApp.path))
        /usr/bin/open -n \(PrivilegeHelper.shellQuote(currentApp.path))
        rm -rf \(PrivilegeHelper.shellQuote(workDir.path))
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = [scriptURL.path]
        try launcher.run()

        DiagnosticLogger.shared.log(.info, category: "updater", "Launched verified updater for \(release.version); terminating for relaunch")
        await MainActor.run {
            NSApp.terminate(nil)
        }
    }

    static func parseGitHubRelease(data: Data) throws -> UpdateRelease {
        struct GHAsset: Decodable {
            let name: String
            let browserDownloadURL: String
            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }
        struct GHRelease: Decodable {
            let tagName: String
            let body: String?
            let htmlURL: String
            let assets: [GHAsset]
            enum CodingKeys: String, CodingKey {
                case tagName = "tag_name"
                case body
                case htmlURL = "html_url"
                case assets
            }
        }

        let decoded = try JSONDecoder().decode(GHRelease.self, from: data)
        let version = decoded.tagName.hasPrefix("v") ? String(decoded.tagName.dropFirst()) : decoded.tagName
        let dmgAsset = decoded.assets.first { $0.name.lowercased().hasSuffix(".dmg") }
        let sumsAsset = decoded.assets.first { $0.name.uppercased() == "SHA256SUMS.TXT" }

        return UpdateRelease(
            tagName: decoded.tagName,
            version: version,
            releaseNotes: decoded.body ?? "",
            htmlURL: URL(string: decoded.htmlURL) ?? URL(string: "https://github.com/\(AppConfig.githubRepository)/releases")!,
            dmgAssetURL: dmgAsset.flatMap { URL(string: $0.browserDownloadURL) },
            dmgAssetName: dmgAsset?.name,
            checksumAssetURL: sumsAsset.flatMap { URL(string: $0.browserDownloadURL) }
        )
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
}
