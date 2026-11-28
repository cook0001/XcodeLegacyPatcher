# Architecture

XcodeLegacyPatcher (`xlp`) bridges newer Apple SDKs and Swift compilers onto legacy Macs by isolating host-architecture constraints from target-architecture SDK requirements.

## 1. Non-destructive APFS CoW cloning

`xlp/util.py` uses macOS's `clonefile(2)` syscall (`CLONE_NOFOLLOW | CLONE_NOOWNERCOPY`) to clone the base Xcode bundle in under a second with near-zero extra disk usage for unmodified files, falling back to `/bin/cp -cR` across volumes. `/Applications/Xcode.app` is never mutated.

## 2. Platform SDK transplantation and TBD v4 stripping

`xlp/sdk.py` replaces each platform's `Developer/SDKs` directory with a CoW clone from the target Xcode and applies two compatibility fixes:

- **Unsupported target architectures**: `xlp/tbd.py` strips `arm64e.x1-*` entries from YAML TBD v4 stubs (removing export blocks that become empty) and removes `arm64e.x1` from `SDKSettings.plist` and `SDKSettings.json` so older `x86_64` `ld` and `libtapi` link cleanly.
- **Runtime-gated destination eligibility**: Xcode's `DVTDownloads` gates iOS/tvOS/watchOS/visionOS physical device and Simulator destinations by matching `Platform/Info.plist` `Version`, `Platform/version.plist`, and `SDK/System/Library/CoreServices/SystemVersion.plist` against installed Simulator runtimes. `xlp/sdk.py` preserves those base runtime fields while writing target `DTPlatformVersion`, `DTPlatformBuild`, `DTSDKBuild`, and optional `DTXcode`/`DTXcodeBuild` into `Platform/Info.plist` `AdditionalInfo`.

## 3. Compiler-only hybrid `x86_64` Swift toolchain

`xlp/toolchain.py` overlays an official universal `x86_64` `swift.org` release onto the cloned `XcodeDefault.xctoolchain`:

- Replaces Swift/Clang driver and frontend binaries (following intra-`usr/bin` symlinks such as `clang -> clang-21`) and host support libraries (`libSwiftDriver*`, `libSwiftSyntax*`, Clang headers).
- Preserves base Xcode's Apple-signed `x86_64` tools (`ld`, `tapi`, `codesign_allocate`, `libLTO.dylib`, `AppIntents*`, `sourcekitdInProc.framework`).
- Syncs target-side compiler compatibility archives (`usr/lib/swift/<platform>`) from the target Xcode while omitting dev-toolchain `libswiftCore.dylib` so device deployment and App Store archiving remain enabled.

## 4. Native C shims

- **`native/xlp_tool_shim.c`**: Wraps `swift-driver`, `swift-frontend`, and the backing `clang` binary via `execv()`, preserving `argv[0]` while filtering Apple-private flags (`-ivfsstatcache`, `-emit-localized-strings`, `-emit-localized-strings-path`) rejected by open-source `swift.org` binaries.
- **`native/xlp_plugin_server.c`**: `swift-frontend` launches macro plugin servers inside a macOS Seatbelt sandbox that blocks `fork`/`exec` and non-system runtimes. Linking base Xcode's `libSwiftInProcPluginServer.dylib` directly keeps Apple's `x86_64` macro plugins running in-process under their matching SwiftSyntax ABI while adapting Xcode 26.x -> 27.x SwiftUI expansion drift (`_makeStorage_v0` -> `_makeStorage` and `EntryTypeCheck*` fallbacks).

## 5. Device support and host-gate patching

- `xlp/device.py` extracts architecture-independent ARM64 `CandidateDDIs` from `XcodeSystemResources.pkg` and verifies `x86_64` slices in `MobileDevice.pkg` while refusing to overwrite Intel host `CoreDevice.framework` / `CoreSimulator.framework` with `arm64e`-only builds.
- `xlp/host_gate.py` supports same-architecture Macs running older macOS releases by checking Mach-O `LC_BUILD_VERSION` `minos` and required `/System/Library/PrivateFrameworks` links before lowering `LSMinimumSystemVersion` and optionally quarantining OS-coupled `IDEIntelligence*` plugins.
