// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import Foundation

enum CatalogService {
    static let xcodeReleasesURL = URL(string: "https://xcodereleases.com/data.json")!
    private static let cacheFileURL = AppConfig.cachesDirectory.appendingPathComponent("xcodereleases.json")
    private static let cacheMaxAge: TimeInterval = 6 * 3600

    static func parseXcodeReleases(from data: Data) throws -> [XcodeRelease] {
        let all = try JSONDecoder().decode([XcodeRelease].self, from: data)
        return all.filter { release in
            guard let url = release.downloadURL else { return false }
            return url.pathExtension.lowercased() == "xip"
        }
    }

    static func fetchXcodeReleases(forceRefresh: Bool = false) async throws -> [XcodeRelease] {
        let fm = FileManager.default
        if !forceRefresh,
           let attrs = try? fm.attributesOfItem(atPath: cacheFileURL.path),
           let modDate = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(modDate) < cacheMaxAge,
           let cached = try? Data(contentsOf: cacheFileURL),
           let parsed = try? parseXcodeReleases(from: cached),
           !parsed.isEmpty {
            DiagnosticLogger.shared.log(.info, category: "catalog", "Loaded \(parsed.count) Xcode releases from cache")
            return parsed
        }

        do {
            var request = URLRequest(url: xcodeReleasesURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("XcodeLegacyPatcher/\(AppConfig.appVersion)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw XLPGUIError.general(
                    title: "Failed to Fetch Xcode Catalog",
                    message: "xcodereleases.com returned HTTP \(http.statusCode).",
                    phase: "catalog",
                    detail: "url=\(xcodeReleasesURL.absoluteString) status=\(http.statusCode)",
                    recovery: .retry
                )
            }
            let parsed = try parseXcodeReleases(from: data)
            try? fm.createDirectory(at: AppConfig.cachesDirectory, withIntermediateDirectories: true)
            try? data.write(to: cacheFileURL, options: .atomic)
            DiagnosticLogger.shared.log(.info, category: "catalog", "Fetched \(parsed.count) Xcode releases from xcodereleases.com")
            return parsed
        } catch {
            if let cached = try? Data(contentsOf: cacheFileURL),
               let parsed = try? parseXcodeReleases(from: cached),
               !parsed.isEmpty {
                DiagnosticLogger.shared.log(.warning, category: "catalog", "Network fetch failed (\(error.localizedDescription)); falling back to cached catalog")
                return parsed
            }
            if let guiErr = error as? XLPGUIError { throw guiErr }
            throw XLPGUIError.general(
                title: "Unable to Load Xcode Catalog",
                message: "Could not reach xcodereleases.com and no cached catalog is available. You can still patch using a local .xip or .app file.",
                phase: "catalog",
                detail: error.localizedDescription,
                recovery: .retry
            )
        }
    }

    static func loadCompatibilityCatalog(allowRemoteRefresh: Bool = true) async -> CompatibilityCatalog {
        let bundled = loadBundledCompatibility()
        guard allowRemoteRefresh, let remoteURL = AppConfig.remoteCompatibilityURL else {
            return bundled
        }

        do {
            var request = URLRequest(url: remoteURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue("XcodeLegacyPatcher/\(AppConfig.appVersion)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                let remote = try JSONDecoder().decode(CompatibilityCatalog.self, from: data)
                if !remote.toolchains.isEmpty {
                    DiagnosticLogger.shared.log(.info, category: "catalog", "Refreshed compatibility.json from GitHub (\(remote.toolchains.count) toolchains)")
                    return remote
                }
            }
        } catch {
            DiagnosticLogger.shared.log(.debug, category: "catalog", "Remote compatibility refresh skipped: \(error.localizedDescription)")
        }
        return bundled
    }

    static func loadBundledCompatibility() -> CompatibilityCatalog {
        if let url = Bundle.main.url(forResource: "compatibility", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(CompatibilityCatalog.self, from: data) {
            return decoded
        }
        return CompatibilityCatalog(
            schemaVersion: 1,
            references: [
                "xcodereleases": "https://xcodereleases.com",
                "apple_downloads": "https://developer.apple.com/download/all/",
                "swift_install_macos": "https://www.swift.org/install/macos/",
            ],
            toolchains: [
                SwiftToolchainSpec(
                    swiftVersion: "6.4.2",
                    displayName: "Swift 6.4.2 Release (Universal)",
                    pkgURL: URL(string: "https://download.swift.org/swift-6.4.2-release/xcode/swift-6.4.2-RELEASE/swift-6.4.2-RELEASE-osx.pkg")!,
                    releaseURL: URL(string: "https://github.com/swiftlang/swift/releases/tag/swift-6.4.2-RELEASE"),
                    releaseDate: "2026-10-29",
                    pairedXcode: "Xcode 27.2",
                    sha256: "0a7d8489900d21dbf5f0187cb570e646a4c0226d0ddef2cbde8c7f54dfe79736",
                    sizeBytes: 1_591_283_484
                )
            ],
            xcodeRules: [
                XcodeCompatibilityRule(
                    xcodePrefix: "27.",
                    displayName: "Xcode 27.x (Fallback)",
                    latestBuild: nil,
                    iosSDK: "27.x",
                    xcodeSwift: "6.4.x",
                    recommendedSwift: "6.4.2",
                    recommendedBaseXcode: "26.6",
                    architectures: ["arm64"],
                    prerelease: false,
                    status: "mapped",
                    releaseNotesURL: URL(string: "https://developer.apple.com/documentation/xcode-release-notes"),
                    appleDownloadURL: URL(string: "https://developer.apple.com/download/all/"),
                    notes: nil
                )
            ]
        )
    }

    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = parseVersion(lhs)
        let b = parseVersion(rhs)
        let maxCount = max(a.core.count, b.core.count)
        for idx in 0..<maxCount {
            let av = idx < a.core.count ? a.core[idx] : 0
            let bv = idx < b.core.count ? b.core[idx] : 0
            if av < bv { return .orderedAscending }
            if av > bv { return .orderedDescending }
        }
        switch (a.prerelease, b.prerelease) {
        case (nil, nil):
            return .orderedSame
        case (nil, .some):
            return .orderedDescending
        case (.some, nil):
            return .orderedAscending
        case (.some(let ap), .some(let bp)):
            return comparePrereleaseIdentifiers(ap, bp)
        }
    }

    static func versionTuple(_ version: String) -> [Int] {
        parseVersion(version).core
    }

    private static func parseVersion(_ raw: String) -> (core: [Int], prerelease: [String]?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutBuild = trimmed.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
        let parts = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreStr = String(parts[0])
        let core = coreStr
            .split(separator: ".")
            .compactMap { part -> Int? in
                let digits = part.prefix { $0.isNumber }
                return digits.isEmpty ? nil : Int(digits)
            }
        let prerelease: [String]? = parts.count > 1 && !parts[1].isEmpty
            ? String(parts[1]).split(separator: ".").map(String.init)
            : nil
        return (core, prerelease)
    }

    private static func comparePrereleaseIdentifiers(_ lhs: [String], _ rhs: [String]) -> ComparisonResult {
        let count = min(lhs.count, rhs.count)
        for idx in 0..<count {
            let a = lhs[idx]
            let b = rhs[idx]
            if a == b { continue }
            let aNum = Int(a)
            let bNum = Int(b)
            switch (aNum, bNum) {
            case let (an?, bn?):
                return an < bn ? .orderedAscending : .orderedDescending
            case (_?, nil):
                return .orderedAscending
            case (nil, _?):
                return .orderedDescending
            case (nil, nil):
                return a < b ? .orderedAscending : .orderedDescending
            }
        }
        if lhs.count < rhs.count { return .orderedAscending }
        if lhs.count > rhs.count { return .orderedDescending }
        return .orderedSame
    }
}
