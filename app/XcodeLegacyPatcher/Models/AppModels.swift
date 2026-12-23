// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import Foundation

enum AppConfig {
    static let bundleIdentifier = Bundle.main.bundleIdentifier ?? "org.xcodelegacypatcher.app"
    static let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.3.0"
    static let buildNumber = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "4"
    static let githubRepository = (Bundle.main.object(forInfoDictionaryKey: "XLPGitHubRepository") as? String) ?? ""

    static var issuesURL: URL? {
        guard !githubRepository.isEmpty else { return nil }
        return URL(string: "https://github.com/\(githubRepository)/issues/new?template=bug_report.yml")
    }

    static var latestReleaseAPIURL: URL? {
        guard !githubRepository.isEmpty else { return nil }
        return URL(string: "https://api.github.com/repos/\(githubRepository)/releases/latest")
    }

    static var releasesAPIURL: URL? {
        guard !githubRepository.isEmpty else { return nil }
        return URL(string: "https://api.github.com/repos/\(githubRepository)/releases?per_page=20")
    }

    static var remoteCompatibilityURL: URL? {
        guard !githubRepository.isEmpty else { return nil }
        return URL(string: "https://raw.githubusercontent.com/\(githubRepository)/main/app/XcodeLegacyPatcher/Resources/compatibility.json")
    }

    static var cachesDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("XcodeLegacyPatcher", isDirectory: true)
    }

    static var downloadsDirectory: URL {
        cachesDirectory.appendingPathComponent("downloads", isDirectory: true)
    }

    static var logsDirectory: URL {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library")
        return base.appendingPathComponent("Logs/XcodeLegacyPatcher", isDirectory: true)
    }
}

struct HostEnvironment: Codable, Sendable, Equatable {
    let model: String
    let architecture: String
    let osVersion: String
    let osBuild: String
    let sipStatus: String
    let availableDiskBytes: Int64
    let activeDeveloperDir: String
    let metalToolchainInstalled: Bool
    let metalToolchainBuild: String?

    var availableDiskGB: Double {
        Double(availableDiskBytes) / 1_073_741_824.0
    }
}

struct XLPManifest: Codable, Sendable, Equatable {
    struct SDKRecord: Codable, Sendable, Equatable, Hashable {
        let name: String
        let version: String
        let canonicalName: String?
        let productBuild: String?
        let isDefault: Bool?
        let source: String?

        enum CodingKeys: String, CodingKey {
            case name
            case version
            case canonicalName = "canonical_name"
            case productBuild = "product_build"
            case isDefault = "is_default"
            case source
        }
    }

    struct PlatformRecord: Codable, Sendable, Equatable {
        let name: String
        let sdkVersion: String
        let productBuild: String
        let minimumSdkVersion: String?
        let tbdScanned: Int
        let tbdPatched: Int
        let tbdEntriesRemoved: Int
        let macroAdapterInstalled: Bool
        let sdks: [SDKRecord]?

        enum CodingKeys: String, CodingKey {
            case name
            case sdkVersion = "sdk_version"
            case productBuild = "product_build"
            case minimumSdkVersion = "minimum_sdk_version"
            case tbdScanned = "tbd_scanned"
            case tbdPatched = "tbd_patched"
            case tbdEntriesRemoved = "tbd_entries_removed"
            case macroAdapterInstalled = "macro_adapter_installed"
            case sdks
        }
    }

    let mode: String
    let hostArch: String?
    let baseXcode: String?
    let baseVersion: String?
    let baseBuild: String?
    let targetXcode: String?
    let targetVersion: String?
    let targetBuild: String?
    let targetPrerelease: Bool?
    let swiftVersion: String?
    let spoofDtXcode: [String]?
    let bundleVersionPatched: Bool?
    let keepBaseSdks: Bool?
    let baseToolchainIdentifier: String?
    let extraSources: [String]?
    let platforms: [PlatformRecord]?

    enum CodingKeys: String, CodingKey {
        case mode
        case hostArch = "host_arch"
        case baseXcode = "base_xcode"
        case baseVersion = "base_version"
        case baseBuild = "base_build"
        case targetXcode = "target_xcode"
        case targetVersion = "target_version"
        case targetBuild = "target_build"
        case targetPrerelease = "target_prerelease"
        case swiftVersion = "swift_version"
        case spoofDtXcode = "spoof_dt_xcode"
        case bundleVersionPatched = "bundle_version_patched"
        case keepBaseSdks = "keep_base_sdks"
        case baseToolchainIdentifier = "base_toolchain_identifier"
        case extraSources = "extra_sources"
        case platforms
    }
}

struct InstalledSDKEntry: Identifiable, Codable, Sendable, Equatable, Hashable {
    var id: String { "\(platformName)-\(name)-\(version)" }
    let platformName: String
    let name: String
    let version: String
    let canonicalName: String
    let productBuild: String
    let isDefault: Bool
    let source: String
}

enum ExtraSDKSource: Identifiable, Sendable, Equatable, Hashable {
    case catalogRelease(XcodeRelease)
    case localPath(URL)

    var id: String {
        switch self {
        case .catalogRelease(let rel):
            return "catalog:\(rel.id)"
        case .localPath(let url):
            return "local:\(url.path)"
        }
    }

    var displayTitle: String {
        switch self {
        case .catalogRelease(let rel):
            return rel.displayTitle
        case .localPath(let url):
            return url.lastPathComponent
        }
    }

    var subtitle: String {
        switch self {
        case .catalogRelease(let rel):
            var parts: [String] = []
            if let ios = rel.iosSDKNumber { parts.append("iOS \(ios)") }
            if let mac = rel.sdks?.macOS?.first?.number { parts.append("macOS \(mac)") }
            if !rel.buildNumber.isEmpty { parts.append(rel.buildNumber) }
            return parts.isEmpty ? "Apple Developer download" : parts.joined(separator: " · ")
        case .localPath(let url):
            return url.path
        }
    }

    var requiresAppleAuth: Bool {
        if case .catalogRelease = self { return true }
        return false
    }
}

struct DetectedXcode: Identifiable, Codable, Sendable, Equatable, Hashable {
    var id: String { path.path }
    let path: URL
    let name: String
    let version: String
    let build: String
    let iosSDKVersion: String?
    let iosSDKVersions: [String]
    let architectures: [String]
    let isActiveSelect: Bool
    let manifest: XLPManifest?

    init(
        path: URL,
        name: String,
        version: String,
        build: String,
        iosSDKVersion: String?,
        iosSDKVersions: [String] = [],
        architectures: [String],
        isActiveSelect: Bool,
        manifest: XLPManifest?
    ) {
        self.path = path
        self.name = name
        self.version = version
        self.build = build
        self.iosSDKVersion = iosSDKVersion
        self.iosSDKVersions = iosSDKVersions
        self.architectures = architectures
        self.isActiveSelect = isActiveSelect
        self.manifest = manifest
    }

    var isPatched: Bool { manifest != nil }

    func supports(architecture: String) -> Bool {
        architectures.contains(architecture)
    }

    var displaySummary: String {
        if let manifest, let targetVersion = manifest.targetVersion {
            let base = manifest.baseVersion ?? version
            return "\(name) — Base \(base) + SDK \(targetVersion)"
        }
        return "\(name) — Xcode \(version) (\(build))"
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(path.path)
    }
}

struct XcodeRelease: Identifiable, Codable, Sendable, Equatable, Hashable {
    struct VersionInfo: Codable, Sendable, Equatable, Hashable {
        struct ReleaseKind: Codable, Sendable, Equatable, Hashable {
            let release: Bool?
            let beta: Int?
            let rc: Int?
            let gm: Bool?
            let gmSeed: Int?

            var isPrerelease: Bool {
                if release == true || gm == true { return false }
                return beta != nil || rc != nil || gmSeed != nil
            }

            var label: String {
                if let beta { return "Beta \(beta)" }
                if let rc { return "RC \(rc)" }
                if let gmSeed { return "GM Seed \(gmSeed)" }
                if gm == true { return "GM" }
                return "Release"
            }
        }

        let number: String?
        let build: String?
        let release: ReleaseKind?
    }

    struct DateInfo: Codable, Sendable, Equatable, Hashable {
        let year: Int?
        let month: Int?
        let day: Int?
    }

    struct SDKEntry: Codable, Sendable, Equatable, Hashable {
        let number: String?
        let build: String?
    }

    struct SDKs: Codable, Sendable, Equatable, Hashable {
        let iOS: [SDKEntry]?
        let macOS: [SDKEntry]?
        let tvOS: [SDKEntry]?
        let watchOS: [SDKEntry]?
        let visionOS: [SDKEntry]?
    }

    struct Compilers: Codable, Sendable, Equatable, Hashable {
        let swift: [SDKEntry]?
        let clang: [SDKEntry]?
    }

    struct Links: Codable, Sendable, Equatable, Hashable {
        struct DownloadLink: Codable, Sendable, Equatable, Hashable {
            let url: String?
            let architectures: [String]?
        }

        struct NotesLink: Codable, Sendable, Equatable, Hashable {
            let url: String?
        }

        let download: DownloadLink?
        let notes: NotesLink?
    }

    let name: String
    let version: VersionInfo
    let date: DateInfo?
    let requires: String?
    let sdks: SDKs?
    let compilers: Compilers?
    let links: Links?

    var id: String {
        "\(versionNumber)-\(buildNumber)-\(version.release?.label ?? "rel")"
    }

    var versionNumber: String { version.number ?? "Unknown" }
    var buildNumber: String { version.build ?? "" }
    var isPrerelease: Bool { version.release?.isPrerelease ?? false }
    var iosSDKNumber: String? { sdks?.iOS?.first?.number }
    var swiftCompilerNumber: String? { compilers?.swift?.first?.number }
    var downloadURL: URL? { links?.download?.url.flatMap(URL.init(string:)) }
    var notesURL: URL? { links?.notes?.url.flatMap(URL.init(string:)) }
    var downloadArchitectures: [String] { links?.download?.architectures ?? [] }

    var displayTitle: String {
        let suffix = isPrerelease ? " \(version.release?.label ?? "")" : ""
        return "Xcode \(versionNumber)\(suffix)"
    }
}

struct SwiftToolchainSpec: Identifiable, Codable, Sendable, Equatable, Hashable {
    var id: String { swiftVersion }
    let swiftVersion: String
    let displayName: String
    let pkgURL: URL
    let releaseURL: URL?
    let releaseDate: String?
    let pairedXcode: String?
    let sha256: String?
    let sizeBytes: Int64?

    enum CodingKeys: String, CodingKey {
        case swiftVersion = "swift_version"
        case displayName = "display_name"
        case pkgURL = "pkg_url"
        case releaseURL = "release_url"
        case releaseDate = "release_date"
        case pairedXcode = "paired_xcode"
        case sha256
        case sizeBytes = "size_bytes"
    }
}

struct XcodeCompatibilityRule: Identifiable, Codable, Sendable, Equatable {
    var id: String { xcodePrefix }
    let xcodePrefix: String
    let displayName: String?
    let latestBuild: String?
    let iosSDK: String?
    let xcodeSwift: String?
    let recommendedSwift: String
    let recommendedBaseXcode: String?
    let architectures: [String]?
    let prerelease: Bool?
    let status: String?
    let releaseNotesURL: URL?
    let appleDownloadURL: URL?
    let notes: String?

    var isPrerelease: Bool { prerelease ?? false }
    var isFallbackRule: Bool { xcodePrefix.hasSuffix(".") }
    var title: String { displayName ?? "Xcode \(xcodePrefix)" }

    var statusLabel: String {
        switch status {
        case "verified": return "Verified"
        case "prerelease_verified": return "Pre-Release Verified"
        default: return isPrerelease ? "Pre-Release" : "Mapped"
        }
    }

    enum CodingKeys: String, CodingKey {
        case xcodePrefix = "xcode_prefix"
        case displayName = "display_name"
        case latestBuild = "latest_build"
        case iosSDK = "ios_sdk"
        case xcodeSwift = "xcode_swift"
        case recommendedSwift = "recommended_swift"
        case recommendedBaseXcode = "recommended_base_xcode"
        case architectures
        case prerelease
        case status
        case releaseNotesURL = "release_notes_url"
        case appleDownloadURL = "apple_download_url"
        case notes
    }
}

struct CompatibilityCatalog: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let references: [String: String]?
    let toolchains: [SwiftToolchainSpec]
    let xcodeRules: [XcodeCompatibilityRule]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case references
        case toolchains
        case xcodeRules = "xcode_rules"
    }

    var explicitRules: [XcodeCompatibilityRule] {
        xcodeRules.filter { !$0.isFallbackRule }
    }

    func toolchain(version: String) -> SwiftToolchainSpec? {
        toolchains.first(where: { $0.swiftVersion == version })
    }

    func rule(forXcodeVersion version: String) -> XcodeCompatibilityRule? {
        xcodeRules.first(where: { version.hasPrefix($0.xcodePrefix) })
    }

    func matchToolchain(forXcodeVersion version: String, swiftCompilerHint: String?) -> SwiftToolchainSpec? {
        if let hint = swiftCompilerHint, let exact = toolchains.first(where: { $0.swiftVersion == hint }) {
            return exact
        }
        if let matchedRule = rule(forXcodeVersion: version),
           let matched = toolchains.first(where: { $0.swiftVersion == matchedRule.recommendedSwift }) {
            return matched
        }
        return toolchains.first
    }
}

enum TargetSourceMode: String, CaseIterable, Identifiable, Sendable {
    case catalog = "Download from Apple"
    case localFile = "Local .xip or .app"

    var id: String { rawValue }
}

struct PatchConfiguration: Sendable {
    var baseXcode: DetectedXcode
    var sourceMode: TargetSourceMode
    var selectedRelease: XcodeRelease?
    var localTargetPath: URL?
    var extraSDKSources: [ExtraSDKSource] = []
    var keepBaseSDKs: Bool = true
    var keepBaseToolchain: Bool = false
    var patchBundleVersion: Bool = true
    var selectedSwiftToolchain: SwiftToolchainSpec?
    var localSwiftPath: URL?
    var outputPath: URL
    var spoofXcodeMetadata: Bool = true
    var setAsDefaultXcodeSelect: Bool = false
    var skipMetalVerify: Bool = false
    var overwriteExisting: Bool = true
}

struct PatchProgressEvent: Codable, Sendable, Equatable {
    let event: String
    let phase: String
    let step: Int?
    let total: Int?
    let message: String?
    let platform: String?
    let outputXcode: String?
    let manifestPath: String?
    let baseVersion: String?
    let targetVersion: String?
    let swiftVersion: String?

    enum CodingKeys: String, CodingKey {
        case event, phase, step, total, message, platform
        case outputXcode = "output_xcode"
        case manifestPath = "manifest_path"
        case baseVersion = "base_version"
        case targetVersion = "target_version"
        case swiftVersion = "swift_version"
    }
}

struct VerifyCheckItem: Identifiable, Sendable, Equatable {
    let id: String
    let ok: Bool
    let summary: String
    let hint: String?

    var displayName: String {
        switch id {
        case "xcodebuild_showsdks": return "SDK Registration (xcodebuild -showsdks)"
        case "stacked_sdks_registered": return "Stacked Multi-SDK Registration"
        case "toolchain_versions": return "Hybrid Swift & Clang Toolchain"
        case "ios_swift_macros_compile": return "iOS SwiftUI / SwiftData / Macro Compile"
        case "ios_arm64_link": return "iOS arm64 Linker & Patched TBDs"
        case "ios_simulator_x86_64_link": return "iOS Simulator x86_64 Link"
        case "macos_x86_64_compile_link_run": return "macOS x86_64 Compile, Link & Run"
        case "ios_metal_shader_compile": return "iOS Metal Shader Compile & metallib"
        default: return id
        }
    }
}

struct VerifyReport: Sendable, Equatable {
    let xcodePath: URL
    let allOK: Bool
    let checks: [VerifyCheckItem]
    let rawJSON: String

    var missingMetalToolchain: Bool {
        checks.contains { $0.id == "ios_metal_shader_compile" && !$0.ok && ($0.hint?.contains("MetalToolchain") == true) }
    }
}

struct UpdateRelease: Identifiable, Sendable, Equatable {
    var id: String { tagName }
    let tagName: String
    let version: String
    let isPrerelease: Bool
    let releaseNotes: String
    let htmlURL: URL
    let dmgAssetURL: URL?
    let dmgAssetName: String?
    let checksumAssetURL: URL?

    init(
        tagName: String,
        version: String,
        isPrerelease: Bool = false,
        releaseNotes: String,
        htmlURL: URL,
        dmgAssetURL: URL?,
        dmgAssetName: String?,
        checksumAssetURL: URL?
    ) {
        self.tagName = tagName
        self.version = version
        self.isPrerelease = isPrerelease
        self.releaseNotes = releaseNotes
        self.htmlURL = htmlURL
        self.dmgAssetURL = dmgAssetURL
        self.dmgAssetName = dmgAssetName
        self.checksumAssetURL = checksumAssetURL
    }
}

enum ErrorRecoveryAction: Sendable, Equatable {
    case signInAgain
    case retry
    case installMetalToolchain
    case openLogs
    case none
}

struct XLPGUIError: LocalizedError, Identifiable, Sendable, Equatable {
    let id = UUID()
    let title: String
    let message: String
    let phase: String
    let technicalDetail: String
    let recoveryAction: ErrorRecoveryAction

    var errorDescription: String? { "\(title): \(message)" }

    static func appleSessionExpired(detail: String = "") -> XLPGUIError {
        XLPGUIError(
            title: "Apple Developer Sign-In Required",
            message: "Your Apple Developer download session is missing or expired. Sign in again to download this Xcode release directly from Apple.",
            phase: "download_xcode",
            technicalDetail: detail,
            recoveryAction: .signInAgain
        )
    }

    static func insufficientDiskSpace(requiredGB: Double, availableGB: Double) -> XLPGUIError {
        XLPGUIError(
            title: "Not Enough Free Disk Space",
            message: String(format: "At least %.1f GB of free space is recommended, but only %.1f GB is available.", requiredGB, availableGB),
            phase: "preflight",
            technicalDetail: String(format: "required_gb=%.2f available_gb=%.2f", requiredGB, availableGB),
            recoveryAction: .none
        )
    }

    static func checksumMismatch(file: String, expected: String, actual: String) -> XLPGUIError {
        XLPGUIError(
            title: "Download Integrity Check Failed",
            message: "\(file) did not match its expected SHA-256 checksum and was discarded. Retry the download.",
            phase: "verify_download",
            technicalDetail: "expected=\(expected)\nactual=\(actual)",
            recoveryAction: .retry
        )
    }

    static func engineFailure(phase: String, message: String, detail: String) -> XLPGUIError {
        let action: ErrorRecoveryAction = detail.contains("missing Metal Toolchain") ? .installMetalToolchain : .openLogs
        return XLPGUIError(
            title: "Patch Operation Failed",
            message: message,
            phase: phase,
            technicalDetail: detail,
            recoveryAction: action
        )
    }

    static func general(title: String, message: String, phase: String = "app", detail: String = "", recovery: ErrorRecoveryAction = .openLogs) -> XLPGUIError {
        XLPGUIError(
            title: title,
            message: message,
            phase: phase,
            technicalDetail: detail,
            recoveryAction: recovery
        )
    }
}
