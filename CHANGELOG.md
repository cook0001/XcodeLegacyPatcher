# Changelog

All notable changes to XcodeLegacyPatcher (`xlp`) are documented in this file.

## [0.2.0] - 2026-11-29

### Added
- **Developer ID signing and Apple notarization**:
  - Updated `scripts/build_dmg.sh` to sign `XcodeLegacyPatcher.app` (Hardened Runtime + timestamp, no deprecated `--deep`), notarize and staple both `.app` and `.dmg` via `xcrun notarytool` (`AppSign` profile by default, plus CI API-key/Apple-ID env support), verify Gatekeeper (`spctl`), and generate `SHA256SUMS.txt` after stapling.
  - Enabled Hardened Runtime on Release builds in `XcodeLegacyPatcher.xcodeproj` and wired optional CI Developer ID signing/notarization plus automatic GitHub Pre-release tagging (`v*-*`) in `.github/workflows/release.yml`.
- **Full Xcode 26/27 -> Swift 6.x Compatibility Catalog with reference links**:
  - Expanded `compatibility.json` (shared between the macOS app and Python package) to cover Xcode `27.0`–`27.3 Beta 2` (Swift `6.4.0`–`6.4.3`, all SHA-256 pinned) and Xcode `26.0`–`26.6` (Swift `6.2`–`6.3.3`, exact live `.pkg` sizes) with official Apple Release Notes, Apple Developer `.xip`, `download.swift.org` `.pkg`, and `github.com/swiftlang/swift` release tag links.
  - Verified **Xcode 27.3 Beta 2 (`27C5035i`)** live on Intel (`Xcode 26.6` host base) with **Swift 6.4.3** across all 7 `xlp verify` checks, full SwiftUI/SwiftData `xcodebuild` iOS Release build, and `xlp device-support` DDI staging.
  - Added `xlp catalog` CLI subcommand (`--xcode`, `--series`, `--prerelease`, `--json`), in-app **Compatibility Catalog** sheet (`CatalogSheet.swift`) with clickable links in `PatchSetupView`, and [docs/compatibility.md](docs/compatibility.md).
  - Enforced Apple Developer ID signature verification (`pkgutil --check-signature` for `Swift Open Source`) on all downloaded Swift `.pkg` installers in `DownloadManager`.
  - Recorded `target_prerelease` in `Contents/xlp-manifest.json` and added `[Pre-Release]` badges/notes for beta Xcode releases and local `Xcode-beta.app` version inference.

### Fixed
- Fixed SemVer pre-release version comparison in `CatalogService.compareVersions` so pre-release builds (e.g. `0.2.0-beta.1`) order before their corresponding final release (`0.2.0`).
- Synced `PatchSetupView` selection cleanly when toggling `Show pre-release betas and RCs`.

## [0.1.0] - 2026-11-28

### Added
- **CLI & core engine (`xlp`)**:
  - `xlp audit`: inspects host hardware/OS/SIP, base and target Xcode bundles (`.app` or `.xip`), Swift toolchains (`.xctoolchain` or `.pkg`), `.tbd` `arm64e.x1` counts, `#externalMacro` diffs, and `/System/Library/PrivateFrameworks` links.
  - `xlp patch`: non-destructive APFS `clonefile(2)` copy-on-write Xcode patcher transplanting all 10 platform SDKs, stripping `arm64e.x1` from TBD v4 stubs and `SDKSettings.{plist,json}`, preserving runtime-gated platform eligibility, stamping target `DTPlatform*`/`DTSDKBuild` and optional `DTXcode*` metadata, overlaying a compiler-only hybrid `x86_64` Swift toolchain, and supporting `--progress-json` and `--log-file`.
  - `native/xlp_plugin_server.c`: Seatbelt-safe in-process macro plugin server adapter linking base Xcode's `libSwiftInProcPluginServer.dylib` and handling Xcode 26.x -> 27.x SwiftUI macro expansion drift (`_makeStorage_v0` -> `_makeStorage`, `EntryTypeCheck*`).
  - `native/xlp_tool_shim.c`: `execv()` flag filter preserving `argv[0]` while stripping Apple-private flags (`-ivfsstatcache`, `-emit-localized-strings`, `-emit-localized-strings-path`).
  - `xlp toolchain`: standalone compiler-only `.xctoolchain` builder.
  - `xlp device-support`: safe `CandidateDDIs` extractor and `MobileDevice.pkg` architecture verifier that blocks `arm64e`-only `CoreDevice.framework`/`CoreSimulator.framework` overwrites on Intel hosts.
  - `xlp host-patch`: same-architecture older-macOS Xcode `LSMinimumSystemVersion` patcher with Mach-O `minos` verification and optional `IDEIntelligence*` plugin quarantine.
  - `xlp verify`: live 7-check bundle verifier (including `ios_metal_shader_compile` with `--skip-metal`) and `.xcarchive`/`.app` metadata/signature auditor.
- **macOS GUI app (`XcodeLegacyPatcher.app`, macOS 14.0+, universal `x86_64` + `arm64`)**:
  - Single-window SwiftUI utility embedding the `xlp` engine and running via base Xcode's bundled Python 3.9.
  - Main `XcodeLegacyPatch` workflow with `WKWebView` Apple Developer sign-in (Keychain session cookie storage), `xcodereleases.com` catalog, automatic SHA-256-verified `download.swift.org` Swift toolchain downloads, local `.xip`/`.app` fallback, live progress bars across all operations, and 7-check verification.
  - Secondary Tools sheet for Host OS Gate Patching and safe Device Support DDI staging.
  - Rolling session file logging (`~/Library/Logs/XcodeLegacyPatcher/`), unified `os.Logger`, strict secret/username redaction, typed recovery prompts, and redacted `.zip` / Markdown diagnostic report export.
  - Non-forced GitHub Releases updater with `Later` / `Skip This Version`, `SHA256SUMS.txt` + `codesign` verification, and remote `compatibility.json` refresh.
- **Packaging & CI**:
  - `scripts/build_dmg.sh` to build, sign, and verify `dist/XcodeLegacyPatcher.dmg` and `dist/SHA256SUMS.txt`.
  - Python (`3.9` and `3.12+`) and macOS XCTest suites running on `macos-15` and `macos-15-intel` in GitHub Actions.
