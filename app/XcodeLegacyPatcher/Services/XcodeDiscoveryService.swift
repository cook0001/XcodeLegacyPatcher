// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import Foundation

enum XcodeDiscoveryService {
    static func inspectHost() -> HostEnvironment {
        let model = runSimple("/usr/sbin/sysctl", ["-n", "hw.model"]) ?? "Unknown Mac"
        let arch = runSimple("/usr/bin/uname", ["-m"]) ?? "unknown"
        let osVersion = runSimple("/usr/bin/sw_vers", ["-productVersion"]) ?? "unknown"
        let osBuild = runSimple("/usr/bin/sw_vers", ["-buildVersion"]) ?? "unknown"
        let sipRaw = runSimple("/usr/bin/csrutil", ["status"]) ?? "unknown"
        let sipLine = sipRaw.components(separatedBy: .newlines).first ?? sipRaw
        let activeDev = runSimple("/usr/bin/xcode-select", ["-p"]) ?? ""

        let availBytes: Int64 = {
            let url = URL(fileURLWithPath: "/Applications")
            let vals = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
            if let important = vals?.volumeAvailableCapacityForImportantUsage, important > 0 {
                return important
            }
            return Int64(vals?.volumeAvailableCapacity ?? 0)
        }()

        let (metalInstalled, metalBuild) = inspectMetalToolchain(developerDir: activeDev)

        return HostEnvironment(
            model: model,
            architecture: arch,
            osVersion: osVersion,
            osBuild: osBuild,
            sipStatus: sipLine,
            availableDiskBytes: availBytes,
            activeDeveloperDir: activeDev,
            metalToolchainInstalled: metalInstalled,
            metalToolchainBuild: metalBuild
        )
    }

    static func inspectMetalToolchain(developerDir: String) -> (installed: Bool, buildVersion: String?) {
        var env = ProcessInfo.processInfo.environment
        if !developerDir.isEmpty {
            env["DEVELOPER_DIR"] = developerDir
        }
        guard let output = runSimple("/usr/bin/xcodebuild", ["-showComponent", "metalToolchain"], env: env) else {
            return (false, nil)
        }
        var installed = false
        var build: String?
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Status:") {
                installed = trimmed.lowercased().contains("installed") && !trimmed.lowercased().contains("uninstalled")
            } else if trimmed.hasPrefix("Build Version:") {
                build = trimmed.replacingOccurrences(of: "Build Version:", with: "").trimmingCharacters(in: .whitespaces)
            }
        }
        return (installed, build)
    }

    static func discoverInstalledXcodes(activeDeveloperDir: String? = nil) -> [DetectedXcode] {
        let activeDev = activeDeveloperDir ?? (runSimple("/usr/bin/xcode-select", ["-p"]) ?? "")
        let fm = FileManager.default
        var candidateURLs: [URL] = []

        let searchDirs = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ]

        for dir in searchDirs {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                continue
            }
            for item in items where item.pathExtension == "app" {
                candidateURLs.append(item)
            }
        }

        if !activeDev.isEmpty {
            let devURL = URL(fileURLWithPath: activeDev)
            let appURL = devURL.deletingLastPathComponent().deletingLastPathComponent()
            if appURL.pathExtension == "app" && !candidateURLs.contains(where: { $0.standardizedFileURL == appURL.standardizedFileURL }) {
                candidateURLs.append(appURL)
            }
        }

        var discovered: [DetectedXcode] = []
        var seen = Set<String>()
        for url in candidateURLs {
            let canonical = url.resolvingSymlinksInPath().path
            if seen.contains(canonical) { continue }
            if let detected = inspectXcodeBundle(at: url, activeDeveloperDir: activeDev) {
                seen.insert(canonical)
                discovered.append(detected)
            }
        }

        return discovered.sorted { a, b in
            if a.isPatched != b.isPatched { return !a.isPatched }
            if a.isActiveSelect != b.isActiveSelect { return a.isActiveSelect }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    static func inspectXcodeBundle(at appURL: URL, activeDeveloperDir: String) -> DetectedXcode? {
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
              let info = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
              let bundleID = info["CFBundleIdentifier"] as? String,
              bundleID == "com.apple.dt.Xcode" else {
            return nil
        }

        let version = (info["CFBundleShortVersionString"] as? String) ?? "Unknown"
        var build = (info["DTXcodeBuild"] as? String) ?? ""
        let verURL = appURL.appendingPathComponent("Contents/version.plist")
        if let verData = try? Data(contentsOf: verURL),
           let verDict = try? PropertyListSerialization.propertyList(from: verData, format: nil) as? [String: Any],
           let prodBuild = verDict["ProductBuildVersion"] as? String {
            build = prodBuild
        }

        let iosSDKsDir = appURL.appendingPathComponent("Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs", isDirectory: true)
        let iosSDKPlist = iosSDKsDir.appendingPathComponent("iPhoneOS.sdk/SDKSettings.plist")
        var iosSDKVersion: String?
        if let sdkData = try? Data(contentsOf: iosSDKPlist),
           let sdkDict = try? PropertyListSerialization.propertyList(from: sdkData, format: nil) as? [String: Any] {
            iosSDKVersion = sdkDict["Version"] as? String
        }

        var iosSDKVersions: [String] = []
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: iosSDKsDir,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries where entry.pathExtension == "sdk" {
                let vals = try? entry.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                if vals?.isSymbolicLink == true || vals?.isDirectory != true { continue }
                let plistURL = entry.appendingPathComponent("SDKSettings.plist")
                if let data = try? Data(contentsOf: plistURL),
                   let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                   let ver = dict["Version"] as? String,
                   !ver.isEmpty,
                   !iosSDKVersions.contains(ver) {
                    iosSDKVersions.append(ver)
                }
            }
            iosSDKVersions.sort { CatalogService.compareVersions($0, $1) == .orderedAscending }
        }

        let xcodeBin = appURL.appendingPathComponent("Contents/MacOS/Xcode").path
        let archs = (runSimple("/usr/bin/lipo", ["-archs", xcodeBin]) ?? "")
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        let manifestURL = appURL.appendingPathComponent("Contents/xlp-manifest.json")
        var manifest: XLPManifest?
        if let mData = try? Data(contentsOf: manifestURL) {
            manifest = try? JSONDecoder().decode(XLPManifest.self, from: mData)
        }

        let devPath = appURL.appendingPathComponent("Contents/Developer").standardizedFileURL.path
        let isActive = !activeDeveloperDir.isEmpty && URL(fileURLWithPath: activeDeveloperDir).standardizedFileURL.path == devPath

        return DetectedXcode(
            path: appURL,
            name: appURL.deletingPathExtension().lastPathComponent,
            version: version,
            build: build,
            iosSDKVersion: iosSDKVersion,
            iosSDKVersions: iosSDKVersions,
            architectures: archs,
            isActiveSelect: isActive,
            manifest: manifest
        )
    }

    static func runSimple(_ executable: String, _ args: [String], env: [String: String]? = nil) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        if let env { proc.environment = env }
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }
}
