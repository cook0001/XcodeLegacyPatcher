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
}
