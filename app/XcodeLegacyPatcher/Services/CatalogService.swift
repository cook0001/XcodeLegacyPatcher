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
            toolchains: [
                SwiftToolchainSpec(
                    swiftVersion: "6.4.2",
                    displayName: "Swift 6.4.2 Release (Universal)",
                    pkgURL: URL(string: "https://download.swift.org/swift-6.4.2-release/xcode/swift-6.4.2-RELEASE/swift-6.4.2-RELEASE-osx.pkg")!,
                    sha256: "0a7d8489900d21dbf5f0187cb570e646a4c0226d0ddef2cbde8c7f54dfe79736",
                    sizeBytes: 1_591_283_484
                )
            ],
            xcodeRules: [
                XcodeCompatibilityRule(xcodePrefix: "27.", recommendedSwift: "6.4.2", notes: nil)
            ]
        )
    }

    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = versionTuple(lhs)
        let b = versionTuple(rhs)
        let maxCount = max(a.count, b.count)
        for idx in 0..<maxCount {
            let av = idx < a.count ? a[idx] : 0
            let bv = idx < b.count ? b[idx] : 0
            if av < bv { return .orderedAscending }
            if av > bv { return .orderedDescending }
        }
        return .orderedSame
    }

    static func versionTuple(_ version: String) -> [Int] {
        version
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".")
            .compactMap { part -> Int? in
                let digits = part.prefix { $0.isNumber }
                return digits.isEmpty ? nil : Int(digits)
            }
    }
}
