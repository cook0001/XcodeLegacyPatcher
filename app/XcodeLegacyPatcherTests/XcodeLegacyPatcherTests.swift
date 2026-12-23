// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import XCTest
@testable import XcodeLegacyPatcher

final class XcodeLegacyPatcherTests: XCTestCase {
    func testCatalogParsingAndSwiftMatching() throws {
        let sample = """
        [
          {
            "name": "Xcode",
            "version": { "number": "27.2", "build": "27B52", "release": { "release": true } },
            "requires": "26.6",
            "sdks": { "iOS": [{ "number": "27.2", "build": "24B118" }] },
            "compilers": { "swift": [{ "number": "6.4.2", "build": "6.4.2.1.9" }] },
            "links": {
              "download": {
                "architectures": ["arm64"],
                "url": "https://download.developer.apple.com/Developer_Tools/Xcode_27.2/Xcode_27.2.xip"
              }
            }
          },
          {
            "name": "Xcode",
            "version": { "number": "27.3", "build": "27C5035i", "release": { "beta": 2 } },
            "sdks": { "iOS": [{ "number": "27.3", "build": "24C5049b" }] },
            "compilers": { "swift": [{ "number": "6.4.4", "build": "6.4.4.3.6" }] },
            "links": {
              "download": {
                "architectures": ["arm64"],
                "url": "https://download.developer.apple.com/Developer_Tools/Xcode_27.3_beta_2/Xcode_27.3_beta_2.xip"
              }
            }
          }
        ]
        """.data(using: .utf8)!

        let releases = try CatalogService.parseXcodeReleases(from: sample)
        XCTAssertEqual(releases.count, 2)
        XCTAssertEqual(releases[0].versionNumber, "27.2")
        XCTAssertFalse(releases[0].isPrerelease)
        XCTAssertTrue(releases[1].isPrerelease)
        XCTAssertEqual(releases[1].displayTitle, "Xcode 27.3 Beta 2")

        let compat = CatalogService.loadBundledCompatibility()
        let match272 = compat.matchToolchain(forXcodeVersion: "27.2", swiftCompilerHint: "6.4.2")
        XCTAssertEqual(match272?.swiftVersion, "6.4.2")
        XCTAssertNotNil(match272?.sha256)

        let match273 = compat.matchToolchain(forXcodeVersion: "27.3", swiftCompilerHint: "6.4.4")
        XCTAssertEqual(match273?.swiftVersion, "6.4.3")
        XCTAssertNotNil(match273?.sha256)
        XCTAssertNotNil(match273?.releaseURL)
        XCTAssertTrue(compat.rule(forXcodeVersion: "27.3")?.isPrerelease ?? false)
        XCTAssertFalse(compat.rule(forXcodeVersion: "27.2")?.isPrerelease ?? true)
        XCTAssertEqual(compat.matchToolchain(forXcodeVersion: "27.1", swiftCompilerHint: "6.4")?.swiftVersion, "6.4.1")
        XCTAssertEqual(compat.matchToolchain(forXcodeVersion: "27.0", swiftCompilerHint: "6.4")?.swiftVersion, "6.4.0")
        XCTAssertEqual(compat.matchToolchain(forXcodeVersion: "26.6", swiftCompilerHint: nil)?.swiftVersion, "6.3.3")
        XCTAssertEqual(compat.matchToolchain(forXcodeVersion: "26.4.1", swiftCompilerHint: nil)?.swiftVersion, "6.3.1")
        XCTAssertEqual(compat.matchToolchain(forXcodeVersion: "26.4", swiftCompilerHint: nil)?.swiftVersion, "6.3")
        XCTAssertEqual(compat.matchToolchain(forXcodeVersion: "26.1.1", swiftCompilerHint: nil)?.swiftVersion, "6.2.2")
        XCTAssertEqual(compat.matchToolchain(forXcodeVersion: "26.0", swiftCompilerHint: nil)?.swiftVersion, "6.2")
        XCTAssertEqual(compat.matchToolchain(forXcodeVersion: "16.4", swiftCompilerHint: nil)?.swiftVersion, "6.1.2")
        XCTAssertEqual(compat.matchToolchain(forXcodeVersion: "15.4", swiftCompilerHint: nil)?.swiftVersion, "5.10.1")
        XCTAssertEqual(compat.matchToolchain(forXcodeVersion: "15.0.1", swiftCompilerHint: nil)?.swiftVersion, "5.9")
        XCTAssertGreaterThanOrEqual(compat.toolchains.count, 23)
        XCTAssertGreaterThanOrEqual(compat.explicitRules.count, 25)
        for rule in compat.explicitRules {
            XCTAssertNotNil(rule.releaseNotesURL)
            XCTAssertNotNil(rule.appleDownloadURL)
        }
    }

    func testSwiftPkgSignatureValidation() {
        let validOutput = """
        Package "swift-6.4.3-RELEASE-osx.pkg":
           Status: signed by a developer certificate issued by Apple for distribution
           Notarization: trusted by the Apple notary service
           Certificate Chain:
            1. Developer ID Installer: Swift Open Source (V9AUD2URP3)
        """
        XCTAssertTrue(DownloadManager.validateSwiftPkgSignatureOutput(validOutput))

        let unsignedOutput = """
        Package "fake.pkg":
           Status: package is invalid (checksum did not verify)
        """
        XCTAssertFalse(DownloadManager.validateSwiftPkgSignatureOutput(unsignedOutput))

        let wrongAuthorityOutput = """
        Package "other.pkg":
           Status: signed by a developer certificate issued by Apple for distribution
           Certificate Chain:
            1. Developer ID Installer: Some Random Vendor (ABC1234567)
        """
        XCTAssertFalse(DownloadManager.validateSwiftPkgSignatureOutput(wrongAuthorityOutput))
    }

    func testSemVerPrereleaseComparison() {
        XCTAssertTrue(UpdateService.isNewer(candidate: "0.2.0", current: "0.2.0-beta.1"))
        XCTAssertFalse(UpdateService.isNewer(candidate: "0.2.0-beta.1", current: "0.2.0"))
        XCTAssertTrue(UpdateService.isNewer(candidate: "0.2.0-beta.2", current: "0.2.0-beta.1"))
        XCTAssertTrue(UpdateService.isNewer(candidate: "0.2.0-beta.10", current: "0.2.0-beta.2"))
        XCTAssertTrue(UpdateService.isNewer(candidate: "0.2.0-rc.1", current: "0.2.0-beta.10"))
        XCTAssertTrue(UpdateService.isNewer(candidate: "0.2.0-beta.1", current: "0.1.0"))
        XCTAssertFalse(UpdateService.isNewer(candidate: "0.2.0-beta.1", current: "0.2.0-beta.1"))
    }

    func testDiagnosticRedactorStripsSecretsAndPaths() {
        let raw = """
        Cookie: ADCDownloadAuth=superSecretCookieValue123; myacinfo=abc987
        Authorization: Bearer gho_abc123XYZ999
        user@example.com opened /Users/testuser/Downloads/Xcode.xip
        """
        let redacted = DiagnosticRedactor.redactForExport(raw, homeDirectory: "/Users/testuser")
        XCTAssertFalse(redacted.contains("superSecretCookieValue123"))
        XCTAssertFalse(redacted.contains("abc987"))
        XCTAssertFalse(redacted.contains("gho_abc123XYZ999"))
        XCTAssertFalse(redacted.contains("user@example.com"))
        XCTAssertFalse(redacted.contains("/Users/testuser"))
        XCTAssertTrue(redacted.contains("/Users/<redacted>/Downloads/Xcode.xip"))
    }

    func testDiagnosticReportZipExport() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xlp-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let zipURL = tmp.appendingPathComponent("report.zip")
        let ctx = DiagnosticReportContext(
            host: HostEnvironment(
                model: "MacPro6,1",
                architecture: "x86_64",
                osVersion: "26.7.3",
                osBuild: "25G342",
                sipStatus: "Custom",
                availableDiskBytes: 500_000_000_000,
                activeDeveloperDir: "/Applications/Xcode.app/Contents/Developer",
                metalToolchainInstalled: true,
                metalToolchainBuild: "17F109"
            ),
            installedXcodes: [],
            lastError: .appleSessionExpired(detail: "Cookie: ADCDownloadAuth=secret"),
            verifyReport: nil,
            targetBundleURL: nil
        )

        let md = DiagnosticReportService.generateMarkdownSummary(context: ctx)
        XCTAssertTrue(md.contains("MacPro6,1"))
        XCTAssertFalse(md.contains("secret"))

        let exported = try DiagnosticReportService.exportZipReport(context: ctx, destinationURL: zipURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: exported.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: exported.path)
        XCTAssertGreaterThan((attrs[.size] as? Int64) ?? 0, 100)
    }

    func testXLPRunnerParsesProgressAndVerifyReports() throws {
        let line = #"{"event":"progress","phase":"transplant_sdk","step":4,"total":14,"message":"Transplanting iPhoneOS.platform...","platform":"iPhoneOS.platform"}"#
        let evt = XLPRunner.parseProgressEvent(from: line)
        XCTAssertEqual(evt?.phase, "transplant_sdk")
        XCTAssertEqual(evt?.step, 4)
        XCTAssertEqual(evt?.total, 14)

        let verifyJSON = """
        {
          "xcode": "/Applications/Xcode-27.2-Legacy.app",
          "all_ok": false,
          "checks": {
            "xcodebuild_showsdks": { "ok": true, "detail": "iOS 27.2" },
            "ios_metal_shader_compile": {
              "ok": false,
              "detail": {
                "metallib_bytes": 0,
                "stderr": "error: missing Metal Toolchain",
                "hint": "Run: xcodebuild -downloadComponent MetalToolchain"
              }
            }
          }
        }
        """
        let report = try XLPRunner.parseVerifyReport(
            from: verifyJSON,
            xcodePath: URL(fileURLWithPath: "/Applications/Xcode-27.2-Legacy.app")
        )
        XCTAssertFalse(report.allOK)
        XCTAssertTrue(report.missingMetalToolchain)
        XCTAssertEqual(report.checks.count, 2)
    }

    func testUpdateServiceSemverAndChecksums() throws {
        XCTAssertTrue(UpdateService.isNewer(candidate: "0.2.0", current: "0.1.0"))
        XCTAssertTrue(UpdateService.isNewer(candidate: "1.0.0", current: "0.9.9"))
        XCTAssertFalse(UpdateService.isNewer(candidate: "0.1.0", current: "0.1.0"))
        XCTAssertFalse(UpdateService.isNewer(candidate: "0.0.9", current: "0.1.0"))

        let sums = """
        0123456789abcdef  XcodeLegacyPatcher.dmg
        fedcba9876543210 *xcode_legacy_patcher-0.2.0.tar.gz
        """
        let parsed = UpdateService.parseSHA256Sums(sums)
        XCTAssertEqual(parsed["XcodeLegacyPatcher.dmg"], "0123456789abcdef")
        XCTAssertEqual(parsed["xcode_legacy_patcher-0.2.0.tar.gz"], "fedcba9876543210")

        let releaseJSON = """
        {
          "tag_name": "v0.2.0",
          "body": "Bug fixes",
          "html_url": "https://github.com/cook0001/XcodeLegacyPatcher/releases/tag/v0.2.0",
          "assets": [
            { "name": "XcodeLegacyPatcher.dmg", "browser_download_url": "https://example.com/XcodeLegacyPatcher.dmg" },
            { "name": "SHA256SUMS.txt", "browser_download_url": "https://example.com/SHA256SUMS.txt" }
          ]
        }
        """.data(using: .utf8)!
        let rel = try UpdateService.parseGitHubRelease(data: releaseJSON)
        XCTAssertEqual(rel.version, "0.2.0")
        XCTAssertEqual(rel.dmgAssetName, "XcodeLegacyPatcher.dmg")
        XCTAssertNotNil(rel.checksumAssetURL)
    }

    func testPrivilegeHelperShellQuoting() {
        XCTAssertEqual(PrivilegeHelper.shellQuote("/Applications/Xcode 27.app"), "'/Applications/Xcode 27.app'")
        XCTAssertEqual(PrivilegeHelper.shellQuote("a'b"), "'a'\\''b'")
    }

    @MainActor
    func testLocalXcodeBetaAppVersionInference() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xlp-beta-test-\(UUID().uuidString)")
        let betaApp = tmp.appendingPathComponent("Xcode-beta.app")
        try FileManager.default.createDirectory(at: betaApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>27.3</string></dict></plist>
        """
        try plist.write(to: betaApp.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)

        XCTAssertEqual(AppState.inferVersion(fromLocalTarget: betaApp), "27.3")
        XCTAssertEqual(
            AppState.inferVersion(fromLocalTarget: URL(fileURLWithPath: "/tmp/Xcode_27.3_beta_2.xip")),
            "27.3_beta_2"
        )
    }

    func testUpdateChannelSelectionAndDraftFiltering() throws {
        let releasesJSON = """
        [
          {
            "tag_name": "v0.4.0-draft",
            "body": "Draft",
            "html_url": "https://github.com/cook0001/XcodeLegacyPatcher/releases/tag/v0.4.0-draft",
            "prerelease": false,
            "draft": true,
            "assets": []
          },
          {
            "tag_name": "v0.3.0-beta.2",
            "body": "Beta 2",
            "html_url": "https://github.com/cook0001/XcodeLegacyPatcher/releases/tag/v0.3.0-beta.2",
            "prerelease": true,
            "draft": false,
            "assets": [
              { "name": "XcodeLegacyPatcher.dmg", "browser_download_url": "https://github.com/cook0001/XcodeLegacyPatcher/releases/download/v0.3.0-beta.2/XcodeLegacyPatcher.dmg" },
              { "name": "SHA256SUMS.txt", "browser_download_url": "https://github.com/cook0001/XcodeLegacyPatcher/releases/download/v0.3.0-beta.2/SHA256SUMS.txt" }
            ]
          },
          {
            "tag_name": "v0.2.5",
            "body": "Stable",
            "html_url": "https://github.com/cook0001/XcodeLegacyPatcher/releases/tag/v0.2.5",
            "prerelease": false,
            "draft": false,
            "assets": [
              { "name": "XcodeLegacyPatcher.dmg", "browser_download_url": "https://github.com/cook0001/XcodeLegacyPatcher/releases/download/v0.2.5/XcodeLegacyPatcher.dmg" },
              { "name": "SHA256SUMS.txt", "browser_download_url": "https://github.com/cook0001/XcodeLegacyPatcher/releases/download/v0.2.5/SHA256SUMS.txt" }
            ]
          },
          {
            "tag_name": "v0.3.0-beta.1",
            "body": "Beta 1",
            "html_url": "https://github.com/cook0001/XcodeLegacyPatcher/releases/tag/v0.3.0-beta.1",
            "prerelease": true,
            "draft": false,
            "assets": []
          }
        ]
        """.data(using: .utf8)!

        let stable = try UpdateService.parseGitHubReleases(data: releasesJSON, includePrereleases: false)
        XCTAssertEqual(stable?.version, "0.2.5")
        XCTAssertEqual(stable?.isPrerelease, false)

        let withPre = try UpdateService.parseGitHubReleases(data: releasesJSON, includePrereleases: true)
        XCTAssertEqual(withPre?.version, "0.3.0-beta.2")
        XCTAssertEqual(withPre?.isPrerelease, true)
    }

    func testUpdateTrustAndCompatibilityChecks() throws {
        XCTAssertTrue(UpdateService.isTrustedGitHubDownloadURL(URL(string: "https://github.com/cook0001/XcodeLegacyPatcher/releases/download/v0.2.0/XcodeLegacyPatcher.dmg")!))
        XCTAssertTrue(UpdateService.isTrustedGitHubDownloadURL(URL(string: "https://objects.githubusercontent.com/github-production-release-asset/123")!))
        XCTAssertFalse(UpdateService.isTrustedGitHubDownloadURL(URL(string: "http://github.com/file.dmg")!))
        XCTAssertFalse(UpdateService.isTrustedGitHubDownloadURL(URL(string: "https://evil-github.com/file.dmg")!))

        let devID = UpdateService.parseCodeSignInfo("""
        Identifier=org.xcodelegacypatcher.app
        Authority=Developer ID Application: Example Dev (TEAM123456)
        TeamIdentifier=TEAM123456
        """)
        XCTAssertTrue(devID.isDeveloperID)
        XCTAssertFalse(devID.isAdHoc)
        XCTAssertEqual(devID.teamIdentifier, "TEAM123456")

        let sameTeam = CodeSignIdentity(teamIdentifier: "TEAM123456", isDeveloperID: true, isAdHoc: false, identifier: "org.xcodelegacypatcher.app")
        let otherTeam = CodeSignIdentity(teamIdentifier: "OTHER99999", isDeveloperID: true, isAdHoc: false, identifier: "org.xcodelegacypatcher.app")
        let adhoc = UpdateService.parseCodeSignInfo("""
        Identifier=org.xcodelegacypatcher.app
        Signature=adhoc
        TeamIdentifier=not set
        """)
        XCTAssertTrue(adhoc.isAdHoc)
        XCTAssertNil(adhoc.teamIdentifier)

        XCTAssertNoThrow(try UpdateService.validateSigningCompatibility(current: devID, candidate: sameTeam))
        XCTAssertThrowsError(try UpdateService.validateSigningCompatibility(current: devID, candidate: otherTeam))
        XCTAssertThrowsError(try UpdateService.validateSigningCompatibility(current: devID, candidate: adhoc))
        XCTAssertNoThrow(try UpdateService.validateSigningCompatibility(current: adhoc, candidate: adhoc))
        XCTAssertNoThrow(try UpdateService.validateSigningCompatibility(current: adhoc, candidate: devID))

        XCTAssertTrue(UpdateService.isMinimumOSCompatible(requiredMinOS: "14.0", hostOS: "15.2.0"))
        XCTAssertTrue(UpdateService.isMinimumOSCompatible(requiredMinOS: "14.0", hostOS: "14.0.0"))
        XCTAssertFalse(UpdateService.isMinimumOSCompatible(requiredMinOS: "15.0", hostOS: "14.7.1"))
        XCTAssertTrue(UpdateService.isMinimumOSCompatible(requiredMinOS: nil, hostOS: "14.0"))

        XCTAssertTrue(UpdateService.isTranslocatedOrReadOnly(
            bundleURL: URL(fileURLWithPath: "/private/var/folders/xx/AppTranslocation/ABCD/d/XcodeLegacyPatcher.app")
        ))

        let script = UpdateService.buildAtomicInstallScript(
            pid: 4242,
            currentApp: URL(fileURLWithPath: "/Applications/XcodeLegacyPatcher.app"),
            stagedApp: URL(fileURLWithPath: "/tmp/work/XcodeLegacyPatcher.app"),
            workDir: URL(fileURLWithPath: "/tmp/work"),
            relaunchUID: 501
        )
        XCTAssertTrue(script.contains(".XcodeLegacyPatcher.app.xlp-backup-4242"))
        XCTAssertTrue(script.contains("/bin/launchctl asuser 501 /usr/bin/open -n"))
        XCTAssertTrue(script.contains("mv \"$BACKUP\" \"$CURRENT\""))
    }

    @MainActor
    func testMultiSDKParsingManifestAndStateDeduplication() throws {
        let sdkListJSON = """
        {
          "xcode": "/Applications/Xcode-27.2-Legacy.app",
          "platforms": {
            "iPhoneOS.platform": [
              {
                "name": "iPhoneOS17.5.sdk",
                "version": "17.5",
                "canonical_name": "iphoneos17.5",
                "product_build": "21F77",
                "is_default": false,
                "source": "base"
              },
              {
                "name": "iPhoneOS27.2.sdk",
                "version": "27.2",
                "canonical_name": "iphoneos27.2",
                "product_build": "24B8118",
                "is_default": true,
                "source": "target"
              }
            ]
          }
        }
        """
        let inventory = try XLPRunner.parseSDKList(from: sdkListJSON)
        XCTAssertEqual(inventory["iPhoneOS.platform"]?.count, 2)
        XCTAssertEqual(inventory["iPhoneOS.platform"]?.first?.version, "17.5")
        XCTAssertEqual(inventory["iPhoneOS.platform"]?.last?.isDefault, true)

        let manifestJSON = """
        {
          "mode": "sdk-and-toolchain-patch",
          "base_version": "15.4",
          "base_build": "15F31d",
          "target_version": "27.2",
          "bundle_version_patched": true,
          "keep_base_sdks": true,
          "base_toolchain_identifier": "org.xcodelegacypatcher.base.15.4",
          "extra_sources": ["Xcode 16.4 (Xcode_16.4.xip)"],
          "platforms": [
            {
              "name": "iPhoneOS.platform",
              "sdk_version": "27.2",
              "product_build": "24B8118",
              "minimum_sdk_version": "17.5",
              "tbd_scanned": 100,
              "tbd_patched": 10,
              "tbd_entries_removed": 20,
              "macro_adapter_installed": true,
              "sdks": [
                { "name": "iPhoneOS17.5.sdk", "version": "17.5", "canonical_name": "iphoneos17.5", "is_default": false, "source": "base" },
                { "name": "iPhoneOS27.2.sdk", "version": "27.2", "canonical_name": "iphoneos27.2", "is_default": true, "source": "target" }
              ]
            }
          ]
        }
        """.data(using: .utf8)!
        let manifest = try JSONDecoder().decode(XLPManifest.self, from: manifestJSON)
        XCTAssertEqual(manifest.baseVersion, "15.4")
        XCTAssertEqual(manifest.bundleVersionPatched, true)
        XCTAssertEqual(manifest.platforms?.first?.sdks?.count, 2)
        XCTAssertEqual(manifest.platforms?.first?.minimumSdkVersion, "17.5")

        let verifyStackedJSON = """
        {
          "xcode": "/Applications/Xcode-27.2-Legacy.app",
          "all_ok": true,
          "checks": {
            "xcodebuild_showsdks": { "ok": true, "detail": "iOS 17.5\\niOS 27.2" },
            "stacked_sdks_registered": { "ok": true, "detail": { "expected_count": 2, "missing": [] } }
          }
        }
        """
        let verifyReport = try XLPRunner.parseVerifyReport(
            from: verifyStackedJSON,
            xcodePath: URL(fileURLWithPath: "/Applications/Xcode-27.2-Legacy.app")
        )
        XCTAssertTrue(verifyReport.allOK)
        XCTAssertEqual(verifyReport.checks.first(where: { $0.id == "stacked_sdks_registered" })?.summary, "All 2 stacked SDKs registered")

        let state = AppState()
        let urlA = URL(fileURLWithPath: "/tmp/MacOSX15.5.sdk")
        state.addExtraSDKSource(.localPath(urlA))
        state.addExtraSDKSource(.localPath(urlA))
        XCTAssertEqual(state.extraSDKSources.count, 1)
        state.removeExtraSDKSource(.localPath(urlA))
        XCTAssertTrue(state.extraSDKSources.isEmpty)
    }
}
