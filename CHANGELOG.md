# Changelog

All notable changes to XcodeLegacyPatcher (`xlp`) are documented in this file.

## [0.3.4] - 2026-12-22

### Changed

- Fixed Markdown code-fence spacing in `README.md` and removed internal CI signing secret listings.

## [0.3.3] - 2026-12-22

### Changed

- Tightened header comment wording in `native/xlp_tool_shim.c`.

## [0.3.2] - 2026-12-18

### Changed
- Route update metadata checks through `updates.patchcraft.dev` with GitHub Releases API fallback (`xlp/update.py`, `UpdateService.swift`).

## [0.3.1] - 2026-12-13

### Fixed
- Pass `filter='data'` to `tarfile.extractall` when supported during SDK archive extraction (`xlp/sdk.py`).

## [0.3.0] - 2026-12-13

### Added
- **Multi-SDK stacking and incremental `xlp sdk` management (`xlp/sdk.py`, `xlp/patch.py`, `xlp/cli.py`)**:
  - `xlp patch` now keeps base Xcode SDKs alongside target SDKs by default via APFS CoW (`--replace-base-sdks` to opt out), normalizes platforms to versioned real `.sdk` bundles with a single canonical default symlink, lowers `Platform/Info.plist` `MinimumSDKVersion` so every stacked SDK registers cleanly in `xcodebuild -showsdks`, and supports stacking additional sources with repeatable `--extra-sdk` flags.
  - Added `xlp sdk {list, add, remove, set-default}` supporting Xcode `.app`/`.xip` bundles (staged sequentially to bound temporary disk usage), standalone `.sdk` directories, folders of `.sdk` bundles, and `.tar.*`/`.zip` archives with path-traversal and symlink-escape validation.
  - Preserves base runtime `SystemVersion.plist` across all stacked SDKs on runtime-gated platforms via `.xlp-base-system-version.plist`, while keeping dynamic `$(SDK_PRODUCT_BUILD_VERSION)` on `MacOSX` and `DriverKit`.
  - Added `--keep-base-toolchain` to preserve the base Xcode's original `.xctoolchain` side-by-side (`BaseXcode-<ver>.xctoolchain`, selectable via `xcrun --toolchain base-<ver>`).
  - Updated `xlp verify` with repeatable `--expect-sdk` and an automatic `stacked_sdks_registered` check when a manifest records multiple SDKs.
- **Safe bundle version reporting (`patch_xcode_bundle_version`)**:
  - `xlp patch` updates `Contents/Info.plist` and `Contents/version.plist` `CFBundleShortVersionString` to the patched target version (opt-out via `--no-patch-bundle-version`) so Xcode's Welcome window, About Xcode, and `xcodebuild -version` report the patched version, while preserving base `Contents/version.plist` `ProductBuildVersion` so `MetalToolchain` MobileAsset resolution stays intact.
- **Expanded Xcode 15–27 compatibility catalog**:
  - Added live-verified Xcode 15.0–16.4 and Swift 5.9–6.1.3 entries to `compatibility.json` and `docs/compatibility.md`, with `--series 15`/`16` CLI support and `15.x`/`16.x` filters in `CatalogSheet`.
- **macOS GUI multi-SDK setup and SDK Manager (`PatchSetupView`, `SDKManagerSheet`, `HomeView`)**:
  - Added the **Additional SDKs (Multi-SDK Stack)** section and `patchBundleVersion` / `keepBaseToolchain` advanced options to `PatchSetupView`.
  - Added `SDKManagerSheet` (accessible via **SDKs** in `HomeView` and **Manage SDKs** in `PatchResultView`) to inspect, add (via Apple catalog download or local `.xip`/`.app`/`.sdk`/archive), switch default, and remove stacked SDKs on patched bundles.

## [0.2.1] - 2026-12-01

### Added
- **Hardened non-forced macOS app updater (`UpdateService`, `UpdateSheet`, `HomeView`)**:
  - Automatic daily background checks now show a dismissible inline banner on `HomeView` and a footer update indicator without auto-popping a modal sheet.
  - Added an opt-in **Include Pre-Releases** toggle in the app menu and `UpdateSheet`, alongside `Automatically Check for Updates`, `Later`, and `Skip This Version`.
  - Isolated update downloads in `UpdateDownloader` with a **Cancel** control and an active-operation guard blocking install/relaunch while patching, verifying, or installing Metal.
  - Enforced HTTPS GitHub host allowlisting (`github.com`, `githubusercontent.com`, `*.githubusercontent.com`), mandatory `SHA256SUMS.txt` verification, `CFBundleIdentifier` and `LSMinimumSystemVersion` checks, `codesign --verify --deep --strict`, Developer ID Team ID pinning and Gatekeeper (`spctl`) verification when Developer ID signed, App Translocation/read-only volume DMG reveal fallback, and atomic bundle swap with rollback and privilege elevation (`launchctl asuser` relaunch).
- **Explicit `xlp update` CLI command (`xlp/update.py`, `xlp/cli.py`)**:
  - Added `xlp update` (`--check` default, `--install`, `--prerelease`, `--json`) with zero unsolicited network calls on other CLI subcommands.
  - Verifies HTTPS GitHub download hosts and `SHA256SUMS.txt` before `pip install --upgrade --no-deps`, and refuses self-overwrite from `.git` checkouts or app-embedded `xlp` bundles.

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
