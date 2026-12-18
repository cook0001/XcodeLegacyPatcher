# XcodeLegacyPatcher (`xlp`)

Tools for running newer Apple SDKs, toolchains, and device support on legacy Macs without mutating `/Applications/Xcode.app`.

## What it does

1. **Newer SDKs on Intel Macs (`xlp patch`)**:
   - Clones an installed Intel-capable Xcode (e.g. Xcode 26.5 or 26.6) using APFS kernel `clonefile(2)` copy-on-write, leaving `/Applications/Xcode.app` untouched.
   - Accepts either an extracted `Xcode.app` or a raw `.xip` archive for `--target-xcode`, and either an unpacked `.xctoolchain` or a `swift.org` `.pkg` installer for `--swift-toolchain`.
   - Transplants SDKs and platform metadata from an `arm64`-only Xcode (e.g. Xcode 27.2) across all matching platforms (`iPhoneOS`, `iPhoneSimulator`, `MacOSX`, `WatchOS`, `AppleTVOS`, `XROS`, `DriverKit`, and simulators), keeping base Xcode SDKs alongside target SDKs by default (`--replace-base-sdks` to opt out) and supporting multi-SDK stacking via `--extra-sdk` (additional Xcode `.app`/`.xip` bundles, standalone `.sdk` directories, or `.tar.*`/`.zip` archives) plus incremental management with `xlp sdk {list,add,remove,set-default}`.
   - Updates `Contents/Info.plist` and `Contents/version.plist` `CFBundleShortVersionString` so `xcodebuild -version` and Xcode report the patched target version while preserving the base `ProductBuildVersion` in `Contents/version.plist` so `MetalToolchain` MobileAsset resolution stays intact (`--no-patch-bundle-version` to opt out).
   - Optionally preserves the base Xcode's original Swift toolchain side-by-side (`--keep-base-toolchain`, selectable via `xcrun --toolchain base-<ver>`).
   - Strips unsupported `arm64e.x1-*` targets from TBD v4 stubs and `SDKSettings.{plist,json}` so Xcode 26.x's `x86_64` `ld` and `libtapi` link cleanly.
   - Overlays a compiler-only hybrid `x86_64` Swift toolchain combining an official `swift.org` universal `x86_64` Swift 6.4.x release with Xcode 26.x's Apple `x86_64` host tools and Xcode 27.x's target compatibility archives, omitting dev-toolchain `libswiftCore.dylib` so device deployment and archiving work.
   - Wraps `swift-driver`, `swift-frontend`, and the backing `clang` binary with an `execv()` shim (`native/xlp_tool_shim.c`) that strips Apple-private flags (`-emit-localized-strings`, `-emit-localized-strings-path`, `-ivfsstatcache`) while preserving `argv[0]`, so unmodified projects with target-level `SWIFT_EMIT_LOC_STRINGS = YES` build without CLI overrides.
   - Compiles and installs `xlp_plugin_server` (`native/xlp_plugin_server.c`), a Seatbelt-safe in-process C adapter linking Xcode 26.x's `libSwiftInProcPluginServer.dylib`, so Apple's `x86_64` macro plugins (`SwiftUIMacros`, `SwiftDataMacros`, `ObservationMacros`, `FoundationMacros`, `PreviewsMacros`, `AppIntentsMacros`) work against SDK 27.x, including adapting `@State` (`_makeStorage_v0` -> `_makeStorage`) and SDK 27.x `EntryTypeCheck*` helper macros.
   - Preserves host-runtime-matching `SystemVersion.plist` / `Platform.Version` on runtime-gated platforms so Xcode IDE and `xcodebuild` keep physical devices and host Simulators eligible, disables `SDK_STAT_CACHE_ENABLE` and `SWIFT_EMIT_LOC_STRINGS` in platform defaults, and stamps `DTSDKBuild`, `DTPlatformBuild`, `DTPlatformVersion`, and optional `DTXcode`/`DTXcodeBuild` (`--spoof-xcode-metadata`) into platform `Info.plist` `AdditionalInfo` without altering `Xcode.app/Contents/Info.plist` or stripping Apple private entitlements.

2. **Standalone hybrid `.xctoolchain` (`xlp toolchain`)**:
   - Builds an installable compiler-only `.xctoolchain` for `~/Library/Developer/Toolchains/`.

3. **Physical device support (`xlp device-support`)**:
   - Extracts device-side ARM64 `CandidateDDIs/*_DDI.dmg` and `version.plist` from `XcodeSystemResources.pkg` and verifies `x86_64` slices in `MobileDevice.pkg`.
   - Refuses to install `arm64e`-only `CoreDevice.framework` / `CoreSimulator.framework` onto an `x86_64` host.

4. **Same-architecture older-macOS Xcode patching (`xlp host-patch`)**:
   - Clones a newer Xcode matching the host CPU architecture, audits Mach-O `minos` and required `/System/Library/PrivateFrameworks` links, lowers `LSMinimumSystemVersion`, and optionally quarantines OS-coupled `IDEIntelligence*` plugins.

5. **Auditing and verification (`xlp audit`, `xlp verify`)**:
   - `xlp audit` inspects host OS, base/target Xcode bundles (or `.xip`), Swift toolchains (or `.pkg`), macro diffs, `.tbd` `arm64e.x1` counts, and private framework links.
   - `xlp verify` runs live checks against a patched Xcode bundle (`xcodebuild -showsdks`, Swift/Clang versions, SwiftUI/SwiftData/Observation/`@State`/`@Entry`/`#Predicate`/`#Preview` compile, `arm64` iOS link, `x86_64` Simulator link, `x86_64` macOS compile/link/run, and iOS Metal shader compile/link via `metal` + `metallib`, skippable with `--skip-metal`) and audits built `.xcarchive`/`.app` bundles (`vtool`, `plutil`, `codesign`).

## Prerequisites

- Base Intel-capable Xcode (tested with Xcode 26.5 and 26.6).
- Matching Metal Toolchain installed for your base Xcode if you build projects with `.metal` shaders (or run `xlp verify` without `--skip-metal`):
  ```bash
  xcodebuild -downloadComponent MetalToolchain
  ```
- Python 3.9+ (standard library only; no third-party Python dependencies).

## Documentation

- [Compatibility Catalog (Xcode 15–27 -> Swift 5.9–6.4.x)](docs/compatibility.md)
- [Architecture](docs/architecture.md)
- [Troubleshooting](docs/troubleshooting.md)
- [Changelog](CHANGELOG.md)
- [Contributing](CONTRIBUTING.md)
- [Security Policy](SECURITY.md)
- [License (BSD 3-Clause)](LICENSE)

## Usage

```bash
# 0. Inspect the full Xcode 26/27 -> Swift 6.x catalog and reference links
xlp catalog
xlp catalog --xcode 27.3

# 1. Audit local Xcode 26.x, target Xcode (.app or .xip), and Swift 6.4.x (.xctoolchain or .pkg)
xlp audit \
  --base-xcode /Applications/Xcode.app \
  --target-xcode /path/to/Xcode_27.2.xip \
  --swift-toolchain /path/to/swift-6.4.2-RELEASE-osx.pkg

# 2. Build a CoW-cloned patched Xcode (keeps base SDKs by default; stack extra SDKs with --extra-sdk)
xlp patch \
  --base-xcode /Applications/Xcode.app \
  --target-xcode /path/to/Xcode_27.2.xip \
  --extra-sdk /path/to/Xcode_16.4.xip \
  --extra-sdk /path/to/MacOSX15.5.sdk.tar.xz \
  --swift-toolchain /path/to/swift-6.4.2-RELEASE-osx.pkg \
  --output /Applications/Xcode-27.2-Legacy.app \
  --spoof-xcode-metadata

# 2b. Manage stacked SDKs incrementally on an existing patched Xcode
xlp sdk list --xcode /Applications/Xcode-27.2-Legacy.app
xlp sdk add --xcode /Applications/Xcode-27.2-Legacy.app --source /path/to/Xcode_15.4.xip
xlp sdk set-default --xcode /Applications/Xcode-27.2-Legacy.app --version 26.5 --platforms MacOSX.platform
xlp sdk remove --xcode /Applications/Xcode-27.2-Legacy.app --version 17.5 --platforms iPhoneOS.platform

# 3. Verify the patched Xcode bundle (pass --skip-metal if MetalToolchain is not installed)
xlp verify --xcode /Applications/Xcode-27.2-Legacy.app --expect-sdk 27.2

# 4. Stage safe physical-device DDIs and check MobileDevice.pkg compatibility
xlp device-support \
  --target-xcode /path/to/Xcode_27.2.app \
  --stage-dir ./staged-device-support

# 5. Inspect a built archive or app bundle for App Store Connect metadata
xlp verify --archive /path/to/MyApp.xcarchive

# 6. Same-architecture older-macOS host gate patching (e.g., Apple Silicon on older macOS)
xlp host-patch \
  --source-xcode /path/to/Xcode_27.2.app \
  --output /Applications/Xcode-27-Patched.app \
  --disable-intelligence-plugins
```

## macOS GUI (`XcodeLegacyPatcher.app`)

`app/XcodeLegacyPatcher.xcodeproj` provides a universal (`x86_64` + `arm64`, macOS 14.0+) SwiftUI desktop app that embeds the `xlp` engine and runs it with your base Xcode's bundled `python3`:

- Detects your Mac hardware, macOS version, Metal Toolchain status, and installed/patched Xcode bundles.
- Primary **XcodeLegacyPatch** flow: sign in with Apple Developer (`WKWebView` with Passkeys/2FA; session cookie stored in macOS Keychain) to download target Xcode versions directly from the `xcodereleases.com` catalog or pick a local `.xip`/`.app`, auto-downloads and SHA-256 verifies the matching `swift.org` toolchain, patches side-by-side in `/Applications`, and runs the 7-check live verifier.
- **Tools** sheet for same-architecture Host OS Gate Patching and safe Device Support DDI staging.
- **Error logging & diagnostics**: rolling session logs in `~/Library/Logs/XcodeLegacyPatcher/` with secret/username redaction, actionable error recovery actions, and one-click `.zip`/Markdown diagnostic report export.
- **Optional updater**: checks GitHub Releases (`cook0001/XcodeLegacyPatcher`) without forcing updates (`Later` / `Skip This Version`), verifying `SHA256SUMS.txt` and `codesign --verify --deep --strict` before replacing and relaunching.

Build, sign, notarize, and staple a universal Release `.dmg` (and `dist/SHA256SUMS.txt`):

```bash
# Uses Developer ID Application from Keychain and the `AppSign` notarytool profile by default
./scripts/build_dmg.sh

# Local unsigned/ad-hoc or skip notarization:
XLP_SKIP_NOTARIZE=1 ./scripts/build_dmg.sh
XLP_SIGN_IDENTITY="-" ./scripts/build_dmg.sh
```

`.github/workflows/release.yml` runs on manual `workflow_dispatch` only (no automatic builds on tag push); tags containing a pre-release suffix (such as `v0.2.1-beta.1` for Xcode beta support) are published as GitHub Pre-releases. Configure `DEVELOPER_ID_CERT_P12_BASE64`, `DEVELOPER_ID_CERT_PASSWORD`, and either `APPLE_NOTARY_KEY_BASE64`/`APPLE_NOTARY_KEY_ID`/`APPLE_NOTARY_ISSUER_ID` or `APPLE_ID`/`APPLE_TEAM_ID`/`APPLE_APP_PASSWORD` repository secrets to enable Developer ID signing and notarization in CI releases.

## Development

Run the Python test suite (with warnings as errors) and macOS XCTests:

```bash
python3 -W error -m unittest discover -s tests -v
xcodebuild test -project app/XcodeLegacyPatcher.xcodeproj -scheme XcodeLegacyPatcher -destination 'platform=macOS'
```

## Known architectural limits

- **iOS 27 Simulator runtime on Intel**: Apple dropped `x86_64` slices from the iOS 27 `.simruntime` disk images, and CoreSimulator runs simulator processes directly on the host Darwin kernel. `iPhoneSimulator27.2.sdk` still includes `x86_64` stubs and interfaces, so projects build, run, and test against an installed `x86_64` iOS 26.5 Simulator runtime with deployment target `<= 26.5`, while iOS 27-only APIs require a physical device.
- **Closed-source Xcode 27 tools**: `actool`, `ibtool`, and `metal` remain from base Xcode 26.x (`x86_64`). New Apple-proprietary Swift macro plugins introduced in Xcode 27 (`libBaseBoardMacros.dylib`, `libStateReportingMacros.dylib`) are `arm64`-only and not bridged.
- **App Store Connect enforcement**: Server-side upload rules can inspect tool stamps inside `.car`/`.nib` assets or reject older `actool`/`ibtool` versions even when `Info.plist` and `LC_BUILD_VERSION` report SDK 27.2. Verify live with `xcrun altool --validate-app` or TestFlight before release.

## Support

Optional support is welcome via [GitHub Sponsors](https://github.com/sponsors/cook0001) or [Ko-fi](https://ko-fi.com/patchcraft).
