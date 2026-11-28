# Troubleshooting

## `cannot execute tool 'metal' due to missing Metal Toolchain`

When you update your base Xcode (for example, from Xcode 26.5 to 26.6), Apple updates the expected Metal Toolchain build version. Projects without `.metal` shaders continue to build, but compiling `.metal` shaders or running `xlp verify` without `--skip-metal` requires the matching Metal Toolchain:

```bash
xcodebuild -downloadComponent MetalToolchain
```

Check installation status with:

```bash
xcodebuild -showComponent metalToolchain
```

## `ld: tapi error: malformed file ... unknown architecture arm64e.x1-ios`

This indicates you are linking against an unpatched target SDK directly instead of the bundle built by `xlp patch`. Verify `DEVELOPER_DIR` or `xcode-select -p` points to your patched `.app`, and run:

```bash
xlp verify --xcode /Applications/Xcode-27.2-Legacy.app --expect-sdk 27.2
```

## `iOS 27.x is not installed` on destinations or Simulators

Xcode checks whether an installed Simulator runtime matches the platform's `Version` and SDK `SystemVersion.plist`. Make sure you have at least one matching base Simulator runtime installed (`xcrun simctl runtime list`) before patching, and re-run `xlp patch --force` if you upgraded your base Xcode.

## Simulator builds on Intel (`x86_64`)

Apple dropped `x86_64` from iOS 27 `.simruntime` disk images, while `iPhoneSimulator27.2.sdk` retains `x86_64` `.tbd` and `.swiftinterface` slices. Keep your target's `IPHONEOS_DEPLOYMENT_TARGET` at or below your installed `x86_64` Simulator runtime (for example, `<= 26.5`) when running in Simulator; iOS 27-only APIs require a physical device.

## `unknown argument: '-emit-localized-strings'` or `'-ivfsstatcache'`

Upstream `swift.org` compilers do not accept these Apple-private flags. `xlp patch` installs `native/xlp_tool_shim.c` over `swift-driver`, `swift-frontend`, and the backing `clang` binary to filter them automatically. If you see this error in a custom standalone toolchain, verify the shim binaries exist next to `<binary>.real` in `XcodeDefault.xctoolchain/usr/bin/`.

## Physical device deployment on Intel Macs

Never install an `arm64`-only Xcode's `XcodeSystemResources.pkg` directly on an Intel Mac — it contains `arm64e`-only `CoreDevice.framework` and `CoreSimulator.framework`. Use `xlp device-support` to inspect and stage only device-side `CandidateDDIs` and architecture-verified `MobileDevice.pkg`.
