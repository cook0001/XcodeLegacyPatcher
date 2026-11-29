# Xcode & Swift Compatibility Catalog

This reference is generated from the same catalog used by `XcodeLegacyPatcher.app` and `xlp catalog` ([compatibility.json](../app/XcodeLegacyPatcher/Resources/compatibility.json)).

Every Swift `.pkg` downloaded by `XcodeLegacyPatcher.app` from `download.swift.org` is verified against Apple's `pkgutil --check-signature` (`Developer ID Installer: Swift Open Source`), and all Swift 6.4.x toolchains are additionally pinned by SHA-256 checksum.

Reference portals:
- [Apple Developer Downloads](https://developer.apple.com/download/all/) (requires Apple Developer sign-in for `.xip` links)
- [Xcode Releases Index](https://xcodereleases.com)
- [Swift.org macOS Package Installers](https://www.swift.org/install/macos/)

## Xcode 27.x (`arm64`-only) -> Swift 6.4.x

Xcode 27.x removed Intel (`x86_64`) host slices. Patch these releases onto an installed **Xcode 26.6** (or 26.5) Universal base on Intel Macs with the corresponding universal Swift 6.4.x toolchain.

| Xcode Version | Build | iOS SDK | Xcode Swift | Recommended `swift.org` | Status | Reference Links |
| --- | --- | --- | --- | --- | --- | --- |
| **Xcode 27.3 Beta 2** *(Pre-Release)* | `27C5035i` | `27.3` | `6.4.4` | **Swift 6.4.3** | Pre-Release Verified | [Xcode Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-27_3-release-notes) · [Xcode .xip](https://download.developer.apple.com/Developer_Tools/Xcode_27.3_beta_2/Xcode_27.3_beta_2.xip) · [Swift .pkg](https://download.swift.org/swift-6.4.3-release/xcode/swift-6.4.3-RELEASE/swift-6.4.3-RELEASE-osx.pkg) · [Swift Release](https://github.com/swiftlang/swift/releases/tag/swift-6.4.3-RELEASE) |
| **Xcode 27.2** | `27B52` | `27.2` | `6.4.2` | **Swift 6.4.2** | Verified | [Xcode Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-27_2-release-notes) · [Xcode .xip](https://download.developer.apple.com/Developer_Tools/Xcode_27.2/Xcode_27.2.xip) · [Swift .pkg](https://download.swift.org/swift-6.4.2-release/xcode/swift-6.4.2-RELEASE/swift-6.4.2-RELEASE-osx.pkg) · [Swift Release](https://github.com/swiftlang/swift/releases/tag/swift-6.4.2-RELEASE) |
| **Xcode 27.1** | `27A9275` | `27.1` | `6.4` | **Swift 6.4.1** | Mapped | [Xcode Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-27_1-release-notes) · [Xcode .xip](https://download.developer.apple.com/Developer_Tools/Xcode_27.1/Xcode_27.1.xip) · [Swift .pkg](https://download.swift.org/swift-6.4.1-release/xcode/swift-6.4.1-RELEASE/swift-6.4.1-RELEASE-osx.pkg) · [Swift Release](https://github.com/swiftlang/swift/releases/tag/swift-6.4.1-RELEASE) |
| **Xcode 27.0** | `27A266a` | `27.0` | `6.4` | **Swift 6.4.0** | Mapped | [Xcode Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-27-release-notes) · [Xcode .xip](https://download.developer.apple.com/Developer_Tools/Xcode_27/Xcode_27.xip) · [Swift .pkg](https://download.swift.org/swift-6.4.0-release/xcode/swift-6.4.0-RELEASE/swift-6.4.0-RELEASE-osx.pkg) · [Swift Release](https://github.com/swiftlang/swift/releases/tag/swift-6.4.0-RELEASE) |

## Xcode 26.0–26.6 (Universal `x86_64` + `arm64`) -> Swift 6.2–6.3.3

Xcode 26.x releases still ship native Universal (`x86_64` + `arm64`) `.xip` bundles. **Xcode 26.6** is the recommended Intel host base for Xcode 27.x patching. Use the Swift toolchains below when transplanting Xcode 26.x SDKs onto an older base Xcode (such as Xcode 16.4 or an earlier 26.x release).

| Xcode Version | Build | iOS SDK | Xcode Swift | Recommended `swift.org` | Status | Reference Links |
| --- | --- | --- | --- | --- | --- | --- |
| **Xcode 26.6** | `17F113` | `26.5` | `6.3.3` | **Swift 6.3.3** | Mapped (Recommended Intel Base) | [Xcode Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-26_6-release-notes) · [Xcode .xip](https://download.developer.apple.com/Developer_Tools/Xcode_26.6/Xcode_26.6_Universal.xip) · [Swift .pkg](https://download.swift.org/swift-6.3.3-release/xcode/swift-6.3.3-RELEASE/swift-6.3.3-RELEASE-osx.pkg) · [Swift Release](https://github.com/swiftlang/swift/releases/tag/swift-6.3.3-RELEASE) |
| **Xcode 26.5** | `17F42` | `26.5` | `6.3.2` | **Swift 6.3.2** | Mapped (Supported Intel Base) | [Xcode Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-26_5-release-notes) · [Xcode .xip](https://download.developer.apple.com/Developer_Tools/Xcode_26.5/Xcode_26.5_Universal.xip) · [Swift .pkg](https://download.swift.org/swift-6.3.2-release/xcode/swift-6.3.2-RELEASE/swift-6.3.2-RELEASE-osx.pkg) · [Swift Release](https://github.com/swiftlang/swift/releases/tag/swift-6.3.2-RELEASE) |
| **Xcode 26.4.1** | `17E202` | `26.4.1` | `6.3.1` | **Swift 6.3.1** | Mapped | [Xcode Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-26_4_1-release-notes) · [Xcode .xip](https://download.developer.apple.com/Developer_Tools/Xcode_26.4.1/Xcode_26.4.1_Universal.xip) · [Swift .pkg](https://download.swift.org/swift-6.3.1-release/xcode/swift-6.3.1-RELEASE/swift-6.3.1-RELEASE-osx.pkg) · [Swift Release](https://github.com/swiftlang/swift/releases/tag/swift-6.3.1-RELEASE) |
| **Xcode 26.4** | `17E192` | `26.4` | `6.3` | **Swift 6.3** | Mapped | [Xcode Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-26_4-release-notes) · [Xcode .xip](https://download.developer.apple.com/Developer_Tools/Xcode_26.4/Xcode_26.4_Universal.xip) · [Swift .pkg](https://download.swift.org/swift-6.3-release/xcode/swift-6.3-RELEASE/swift-6.3-RELEASE-osx.pkg) · [Swift Release](https://github.com/swiftlang/swift/releases/tag/swift-6.3-RELEASE) |
| **Xcode 26.3** | `17C529` | `26.2` | `6.2.4` | **Swift 6.2.4** | Mapped | [Xcode Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-26_3-release-notes) · [Xcode .xip](https://download.developer.apple.com/Developer_Tools/Xcode_26.3/Xcode_26.3_Universal.xip) · [Swift .pkg](https://download.swift.org/swift-6.2.4-release/xcode/swift-6.2.4-RELEASE/swift-6.2.4-RELEASE-osx.pkg) · [Swift Release](https://github.com/swiftlang/swift/releases/tag/swift-6.2.4-RELEASE) |
| **Xcode 26.2** | `17C52` | `26.2` | `6.2.3` | **Swift 6.2.3** | Mapped | [Xcode Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-26_2-release-notes) · [Xcode .xip](https://download.developer.apple.com/Developer_Tools/Xcode_26.2/Xcode_26.2_Universal.xip) · [Swift .pkg](https://download.swift.org/swift-6.2.3-release/xcode/swift-6.2.3-RELEASE/swift-6.2.3-RELEASE-osx.pkg) · [Swift Release](https://github.com/swiftlang/swift/releases/tag/swift-6.2.3-RELEASE) |
| **Xcode 26.1.1** | `17B100` | `26.1` | `6.2.1` | **Swift 6.2.2** | Mapped | [Xcode Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-26_1-release-notes) · [Xcode .xip](https://download.developer.apple.com/Developer_Tools/Xcode_26.1.1/Xcode_26.1.1_Universal.xip) · [Swift .pkg](https://download.swift.org/swift-6.2.2-release/xcode/swift-6.2.2-RELEASE/swift-6.2.2-RELEASE-osx.pkg) · [Swift Release](https://github.com/swiftlang/swift/releases/tag/swift-6.2.2-RELEASE) |
| **Xcode 26.1** | `17B55` | `26.1` | `6.2.1` | **Swift 6.2.1** | Mapped | [Xcode Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-26_1-release-notes) · [Xcode .xip](https://download.developer.apple.com/Developer_Tools/Xcode_26.1/Xcode_26.1_Universal.xip) · [Swift .pkg](https://download.swift.org/swift-6.2.1-release/xcode/swift-6.2.1-RELEASE/swift-6.2.1-RELEASE-osx.pkg) · [Swift Release](https://github.com/swiftlang/swift/releases/tag/swift-6.2.1-RELEASE) |
| **Xcode 26.0.1** | `17A400` | `26.0` | `6.2` | **Swift 6.2** | Mapped | [Xcode Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-26_0_1-release-notes) · [Xcode .xip](https://download.developer.apple.com/Developer_Tools/Xcode_26.0.1/Xcode_26.0.1_Universal.xip) · [Swift .pkg](https://download.swift.org/swift-6.2-release/xcode/swift-6.2-RELEASE/swift-6.2-RELEASE-osx.pkg) · [Swift Release](https://github.com/swiftlang/swift/releases/tag/swift-6.2-RELEASE) |
| **Xcode 26.0** | `17A324` | `26.0` | `6.2` | **Swift 6.2** | Mapped | [Xcode Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-26-release-notes) · [Xcode .xip](https://download.developer.apple.com/Developer_Tools/Xcode_26/Xcode_26_Universal.xip) · [Swift .pkg](https://download.swift.org/swift-6.2-release/xcode/swift-6.2-RELEASE/swift-6.2-RELEASE-osx.pkg) · [Swift Release](https://github.com/swiftlang/swift/releases/tag/swift-6.2-RELEASE) |

## Swift.org Universal `.pkg` Integrity Reference

| Swift Version | Release Date | Size (Bytes) | Verification | Direct `.pkg` / Release |
| --- | --- | --- | --- | --- |
| **6.4.3** | `2026-11-19` | `1593462546` | SHA-256: `ccbfc46b166625613286abfa63b6e974b5b6a7c2205e5bc9e52d09f6e051e859` + Apple signature | [pkg](https://download.swift.org/swift-6.4.3-release/xcode/swift-6.4.3-RELEASE/swift-6.4.3-RELEASE-osx.pkg) · [tag](https://github.com/swiftlang/swift/releases/tag/swift-6.4.3-RELEASE) |
| **6.4.2** | `2026-10-29` | `1591283484` | SHA-256: `0a7d8489900d21dbf5f0187cb570e646a4c0226d0ddef2cbde8c7f54dfe79736` + Apple signature | [pkg](https://download.swift.org/swift-6.4.2-release/xcode/swift-6.4.2-RELEASE/swift-6.4.2-RELEASE-osx.pkg) · [tag](https://github.com/swiftlang/swift/releases/tag/swift-6.4.2-RELEASE) |
| **6.4.1** | `2026-10-12` | `1590804750` | SHA-256: `c34e7e5fb0be4bcd61decfd40db1766434d8952d68e37aed90bcff4e8547951c` + Apple signature | [pkg](https://download.swift.org/swift-6.4.1-release/xcode/swift-6.4.1-RELEASE/swift-6.4.1-RELEASE-osx.pkg) · [tag](https://github.com/swiftlang/swift/releases/tag/swift-6.4.1-RELEASE) |
| **6.4.0** | `2026-09-14` | `1590830585` | SHA-256: `8fd03185b98fe27f54a54631c2449decf75d5b466ce8e34abbd414141063c6aa` + Apple signature | [pkg](https://download.swift.org/swift-6.4.0-release/xcode/swift-6.4.0-RELEASE/swift-6.4.0-RELEASE-osx.pkg) · [tag](https://github.com/swiftlang/swift/releases/tag/swift-6.4.0-RELEASE) |
| **6.3.3** | `2026-06-29` | `1503529808` | Apple Developer ID signature (`pkgutil --check-signature`) | [pkg](https://download.swift.org/swift-6.3.3-release/xcode/swift-6.3.3-RELEASE/swift-6.3.3-RELEASE-osx.pkg) · [tag](https://github.com/swiftlang/swift/releases/tag/swift-6.3.3-RELEASE) |
| **6.3.2** | `2026-05-11` | `1503447422` | Apple Developer ID signature (`pkgutil --check-signature`) | [pkg](https://download.swift.org/swift-6.3.2-release/xcode/swift-6.3.2-RELEASE/swift-6.3.2-RELEASE-osx.pkg) · [tag](https://github.com/swiftlang/swift/releases/tag/swift-6.3.2-RELEASE) |
| **6.3.1** | `2026-04-16` | `1503381430` | Apple Developer ID signature (`pkgutil --check-signature`) | [pkg](https://download.swift.org/swift-6.3.1-release/xcode/swift-6.3.1-RELEASE/swift-6.3.1-RELEASE-osx.pkg) · [tag](https://github.com/swiftlang/swift/releases/tag/swift-6.3.1-RELEASE) |
| **6.3** | `2026-03-24` | `1502951368` | Apple Developer ID signature (`pkgutil --check-signature`) | [pkg](https://download.swift.org/swift-6.3-release/xcode/swift-6.3-RELEASE/swift-6.3-RELEASE-osx.pkg) · [tag](https://github.com/swiftlang/swift/releases/tag/swift-6.3-RELEASE) |
| **6.2.4** | `2026-02-26` | `1727023063` | Apple Developer ID signature (`pkgutil --check-signature`) | [pkg](https://download.swift.org/swift-6.2.4-release/xcode/swift-6.2.4-RELEASE/swift-6.2.4-RELEASE-osx.pkg) · [tag](https://github.com/swiftlang/swift/releases/tag/swift-6.2.4-RELEASE) |
| **6.2.3** | `2025-12-12` | `1726770352` | Apple Developer ID signature (`pkgutil --check-signature`) | [pkg](https://download.swift.org/swift-6.2.3-release/xcode/swift-6.2.3-RELEASE/swift-6.2.3-RELEASE-osx.pkg) · [tag](https://github.com/swiftlang/swift/releases/tag/swift-6.2.3-RELEASE) |
| **6.2.2** | `2025-12-08` | `1726473915` | Apple Developer ID signature (`pkgutil --check-signature`) | [pkg](https://download.swift.org/swift-6.2.2-release/xcode/swift-6.2.2-RELEASE/swift-6.2.2-RELEASE-osx.pkg) · [tag](https://github.com/swiftlang/swift/releases/tag/swift-6.2.2-RELEASE) |
| **6.2.1** | `2025-11-03` | `1726510576` | Apple Developer ID signature (`pkgutil --check-signature`) | [pkg](https://download.swift.org/swift-6.2.1-release/xcode/swift-6.2.1-RELEASE/swift-6.2.1-RELEASE-osx.pkg) · [tag](https://github.com/swiftlang/swift/releases/tag/swift-6.2.1-RELEASE) |
| **6.2** | `2025-09-15` | `1726141935` | Apple Developer ID signature (`pkgutil --check-signature`) | [pkg](https://download.swift.org/swift-6.2-release/xcode/swift-6.2-RELEASE/swift-6.2-RELEASE-osx.pkg) · [tag](https://github.com/swiftlang/swift/releases/tag/swift-6.2-RELEASE) |

## CLI Lookup

Query the catalog directly from the command line:

```bash
# List all Xcode 27.x and 26.x pairings with reference links
xlp catalog

# Look up the recommended Swift toolchain and URLs for a specific Xcode version
xlp catalog --xcode 27.3
xlp catalog --xcode 27.2
xlp catalog --series 27
xlp catalog --json
```
