# Changelog

All notable changes to XcodeLegacyPatcher (`xlp`) are documented in this file.

## [0.1.0] - 2026-11-28

### Added
- `xlp audit`: inspects host hardware/OS/SIP, base and target Xcode bundles (`.app` or `.xip`), Swift toolchains (`.xctoolchain` or `.pkg`), `.tbd` `arm64e.x1` counts, `#externalMacro` diffs, and `/System/Library/PrivateFrameworks` links.
- `xlp patch`: non-destructive APFS `clonefile(2)` copy-on-write Xcode patcher transplanting all 10 platform SDKs, stripping `arm64e.x1` from TBD v4 stubs and `SDKSettings.{plist,json}`, preserving runtime-gated platform eligibility, stamping target `DTPlatform*`/`DTSDKBuild` and optional `DTXcode*` metadata, and overlaying a compiler-only hybrid `x86_64` Swift toolchain.
- `native/xlp_plugin_server.c`: Seatbelt-safe in-process macro plugin server adapter linking base Xcode's `libSwiftInProcPluginServer.dylib` and handling Xcode 26.x -> 27.x SwiftUI macro expansion drift (`_makeStorage_v0` -> `_makeStorage`, `EntryTypeCheck*`).
- `native/xlp_tool_shim.c`: `execv()` flag filter preserving `argv[0]` while stripping Apple-private flags (`-ivfsstatcache`, `-emit-localized-strings`, `-emit-localized-strings-path`).
- `xlp toolchain`: standalone compiler-only `.xctoolchain` builder.
- `xlp device-support`: safe `CandidateDDIs` extractor and `MobileDevice.pkg` architecture verifier that blocks `arm64e`-only `CoreDevice.framework`/`CoreSimulator.framework` overwrites on Intel hosts.
- `xlp host-patch`: same-architecture older-macOS Xcode `LSMinimumSystemVersion` patcher with Mach-O `minos` verification and optional `IDEIntelligence*` plugin quarantine.
- `xlp verify`: live 7-check bundle verifier (including `ios_metal_shader_compile` with `--skip-metal`) and `.xcarchive`/`.app` metadata/signature auditor.
- Unit and integration test suite covering TBD stripping, SDK/platform metadata, native plugin server protocol, flag shim behavior, `.xip` resolution, symlinked launcher execution, and Metal verification.
