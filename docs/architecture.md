# Architecture

XcodeLegacyPatcher (`xlp`) bridges newer Apple SDKs and Swift compilers onto legacy Macs by isolating host-architecture constraints from target-architecture SDK requirements.

## 1. Non-destructive APFS CoW cloning

`xlp/util.py` uses macOS's `clonefile(2)` syscall (`CLONE_NOFOLLOW | CLONE_NOOWNERCOPY`) to clone the base Xcode bundle in under a second with near-zero extra disk usage for unmodified files, falling back to `/bin/cp -cR` across volumes. `/Applications/Xcode.app` is never mutated.

## 2. Platform SDK transplantation, multi-SDK stacking, and TBD v4 stripping

`xlp/sdk.py` normalizes each platform's `Developer/SDKs` directory to versioned real `.sdk` directories (for example `iPhoneOS17.5.sdk`, `iPhoneOS18.5.sdk`, `iPhoneOS26.5.sdk`, `iPhoneOS27.2.sdk`) with a single canonical unversioned symlink (`iPhoneOS.sdk -> iPhoneOS27.2.sdk`) pointing to the active default SDK. By default, base Xcode SDKs are preserved alongside target SDKs via APFS CoW, and additional Xcode bundles (`.app`/`.xip`) or standalone `.sdk` bundles and `.tar.*`/`.zip` archives can be stacked during `xlp patch` (`--extra-sdk`) or incrementally via `xlp sdk {list,add,remove,set-default}`:

- **Multi-SDK exposure**: `Platform/Info.plist` `MinimumSDKVersion` is lowered to the minimum installed SDK version so `xcodebuild -showsdks` and Xcode's Base SDK picker expose every stacked SDK without duplicate entries. Unversioned `-sdk <family>` queries in `xcrun` always resolve to the highest installed SDK version, while `<Prefix>.sdk` symlinks follow `xlp sdk set-default` and versioned `-sdk <canonical>` selectors (such as `-sdk iphoneos18.5` or `-sdk macosx15.5`) target each stacked SDK directly.
- **Unsupported target architectures**: `xlp/tbd.py` strips `arm64e.x1-*` entries from YAML TBD v4 stubs (removing export blocks that become empty) and removes `arm64e.x1` from `SDKSettings.plist` and `SDKSettings.json` so older `x86_64` `ld` and `libtapi` link cleanly.
- **Runtime-gated destination eligibility**: Xcode's `DVTDownloads` gates iOS/tvOS/watchOS/visionOS physical device and Simulator destinations by matching `Platform/Info.plist` `Version`, `Platform/version.plist`, and `SDK/System/Library/CoreServices/SystemVersion.plist` against installed Simulator runtimes. `xlp/sdk.py` saves the base `SystemVersion.plist` backup and applies it across all stacked runtime-gated SDKs while stamping the active default SDK's real `DTPlatformVersion`, `DTPlatformBuild`, `DTSDKBuild`, and optional `DTXcode`/`DTXcodeBuild` into `Platform/Info.plist` `AdditionalInfo`. Non-runtime-gated platforms (`MacOSX`, `DriverKit`) keep each stacked SDK's real `SystemVersion.plist` and `$(SDK_PRODUCT_BUILD_VERSION)`.
- **Bundle version reporting**: `xlp/patch.py` updates `Contents/Info.plist` and `Contents/version.plist` `CFBundleShortVersionString` to the patched target version (opt-out via `--no-patch-bundle-version`) while preserving `Contents/version.plist` `ProductBuildVersion` from the base Xcode so `DVTDownloads` continues resolving the base Xcode's installed `MetalToolchain` MobileAsset.

## 3. Compiler-only hybrid `x86_64` Swift toolchain

`xlp/toolchain.py` overlays an official universal `x86_64` `swift.org` release onto the cloned `XcodeDefault.xctoolchain`:

- Replaces Swift/Clang driver and frontend binaries (following intra-`usr/bin` symlinks such as `clang -> clang-21`) and host support libraries (`libSwiftDriver*`, `libSwiftSyntax*`, Clang headers).
- Preserves base Xcode's Apple-signed `x86_64` tools (`ld`, `tapi`, `codesign_allocate`, `libLTO.dylib`, `AppIntents*`, `sourcekitdInProc.framework`).
- Syncs target-side compiler compatibility archives (`usr/lib/swift/<platform>`) from the target Xcode while omitting dev-toolchain `libswiftCore.dylib` so device deployment and App Store archiving remain enabled.
- Optionally clones the base Xcode's original `XcodeDefault.xctoolchain` side-by-side (`--keep-base-toolchain`, `Contents/Developer/Toolchains/BaseXcode-<ver>.xctoolchain`) via APFS CoW so older SDK builds can still select the original base compiler with `xcodebuild -toolchain` or `xcrun --toolchain base-<ver>`.

## 4. Native C shims

- **`native/xlp_tool_shim.c`**: Wraps `swift-driver`, `swift-frontend`, and the backing `clang` binary via `execv()`, preserving `argv[0]` while filtering Apple-private flags (`-ivfsstatcache`, `-emit-localized-strings`, `-emit-localized-strings-path`) rejected by open-source `swift.org` binaries.
- **`native/xlp_plugin_server.c`**: `swift-frontend` launches macro plugin servers inside a macOS Seatbelt sandbox that blocks `fork`/`exec` and non-system runtimes. Linking base Xcode's `libSwiftInProcPluginServer.dylib` directly keeps Apple's `x86_64` macro plugins running in-process under their matching SwiftSyntax ABI while adapting Xcode 26.x -> 27.x SwiftUI expansion drift (`_makeStorage_v0` -> `_makeStorage` and `EntryTypeCheck*` fallbacks).

## 5. Device support and host-gate patching

- `xlp/device.py` extracts architecture-independent ARM64 `CandidateDDIs` from `XcodeSystemResources.pkg` and verifies `x86_64` slices in `MobileDevice.pkg` while refusing to overwrite Intel host `CoreDevice.framework` / `CoreSimulator.framework` with `arm64e`-only builds.
- `xlp/host_gate.py` supports same-architecture Macs running older macOS releases by checking Mach-O `LC_BUILD_VERSION` `minos` and required `/System/Library/PrivateFrameworks` links before lowering `LSMinimumSystemVersion` and optionally quarantining OS-coupled `IDEIntelligence*` plugins.
