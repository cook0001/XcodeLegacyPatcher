# Changelog

All notable changes to XcodeLegacyPatcher (`xlp`) are documented in this file.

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
