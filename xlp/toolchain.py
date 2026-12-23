# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Hybrid compiler-only x86_64 Swift toolchain builder.

Combines:
  1. Open-source Swift 6.4.x universal x86_64 compiler executables + Clang headers/compiler-rt
     + SwiftSyntax host libs (so SDK 27.x .swiftinterface files parse cleanly).
  2. Base Xcode (26.x) Apple-signed x86_64 host tools (ld, metal, tapi, codesign_allocate,
     libclang.dylib, libLTO.dylib, libtapi.dylib, AppIntents*, sourcekitdInProc.framework).
  3. Target Xcode (27.2) compiler-only target runtime/compatibility libraries
     (libswiftCompatibility*.a, libswiftSwiftDirectRuntime.a, libswiftCxx*.a) with NO
     dev-toolchain libswiftCore.dylib so Xcode allows device deployment and App Store archives.
"""

from __future__ import annotations

import os
import re
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path

from .util import (
    NATIVE_DIR,
    XLPError,
    clone_tree,
    ensure_writable,
    lipo_archs,
    read_plist,
    remove_path,
    run_cmd,
    write_plist,
)


# Host executables replaced from open-source Swift 6.4.x (all verified x86_64 + arm64).
SWIFT_OVERLAY_BINS = (
    "clang",
    "clang++",
    "clang-cache",
    "clangd",
    "docc",
    "dsymutil",
    "llvm-cov",
    "llvm-nm",
    "llvm-objdump",
    "llvm-profdata",
    "sourcekit-lsp",
    "swift",
    "swift-api-digester",
    "swift-build",
    "swift-build-tool",
    "swift-cache-tool",
    "swift-demangle",
    "swift-driver",
    "swift-experimental-sdk",
    "swift-format",
    "swift-frontend",
    "swift-help",
    "swift-package",
    "swift-package-collection",
    "swift-package-registry",
    "swift-plugin-server",
    "swift-run",
    "swift-sdk",
    "swift-stdlib-tool",
    "swift-symbolgraph-extract",
    "swift-synthesize-interface",
    "swift-test",
    "swiftc",
)

# Target-side platform runtime directories copied from target Xcode 27.x (arm64/x86_64 target libs,
# compiler-only, no dev-toolchain libswiftCore.dylib).
TARGET_SWIFT_PLATFORM_DIRS = (
    "appletvos",
    "appletvsimulator",
    "iphoneos",
    "iphonesimulator",
    "maccatalyst",
    "macosx",
    "watchos",
    "watchsimulator",
    "xros",
    "xrsimulator",
)


@dataclass(frozen=True)
class HybridToolchainResult:
    output_dir: Path
    identifier: str
    swift_version: str
    bins_overlaid: int
    target_dirs_synced: int


def preserve_base_toolchain(
    *,
    base_toolchain: Path,
    toolchains_dir: Path,
    base_version: str,
) -> tuple[Path, str]:
    """APFS CoW-clone the base Xcode's original toolchain side-by-side as a selectable toolchain."""
    if not base_toolchain.is_dir():
        raise XLPError(f"Base toolchain directory not found: {base_toolchain}")
    safe_ver = re.sub(r"[^A-Za-z0-9._-]", "_", base_version.strip() or "base")
    out_dir = toolchains_dir / f"BaseXcode-{safe_ver}.xctoolchain"
    identifier = f"org.xcodelegacypatcher.base.{safe_ver}"
    alias = f"base-{safe_ver}"

    clone_tree(base_toolchain, out_dir, overwrite=True)
    tc_info = out_dir / "ToolchainInfo.plist"
    if tc_info.exists():
        remove_path(tc_info)
    sig_dir = out_dir / "_CodeSignature"
    if sig_dir.exists():
        remove_path(sig_dir)

    write_plist(
        out_dir / "Info.plist",
        {
            "CFBundleIdentifier": identifier,
            "CompatibilityVersion": 2,
            "DisplayName": f"Base Xcode {base_version} Toolchain",
            "ShortDisplayName": f"Xcode {base_version}",
            "Version": base_version,
            "Aliases": [alias],
        },
    )
    return out_dir, identifier


def extract_swift_pkg(pkg_path: Path, dest_dir: Path) -> Path:
    """Extract an official swift.org macOS .pkg installer into `dest_dir`."""
    if not pkg_path.is_file():
        raise XLPError(f"Swift .pkg not found: {pkg_path}")
    dest_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="xlp_swift_pkg_") as td:
        exp = Path(td) / "expanded"
        run_cmd(["/usr/sbin/pkgutil", "--expand", str(pkg_path), str(exp)])
        payloads = list(exp.glob("*.pkg/Payload"))
        if not payloads:
            raise XLPError(f"No Payload found inside {pkg_path}")
        payload = payloads[0]
        with payload.open("rb") as fh:
            res = subprocess.run(
                ["/usr/bin/cpio", "-idmu"],
                cwd=str(dest_dir),
                stdin=fh,
                capture_output=True,
            )
            if res.returncode != 0:
                raise XLPError(
                    f"Failed to extract {payload}: {res.stderr.decode(errors='ignore')}"
                )
    if not (dest_dir / "usr/bin/swift-frontend").exists():
        raise XLPError(f"Extracted Swift pkg does not look like a toolchain: {dest_dir}")
    return dest_dir


def resolve_swift_source(swift_source: Path, staging_dir: Path) -> Path:
    """Accept either an unpacked .xctoolchain dir or a swift.org .pkg file."""
    if swift_source.is_dir():
        if (swift_source / "usr/bin/swift-frontend").exists():
            return swift_source
        raise XLPError(f"Directory is not a Swift toolchain (missing usr/bin/swift-frontend): {swift_source}")
    if swift_source.is_file() and swift_source.suffix == ".pkg":
        out = staging_dir / swift_source.stem
        if not (out / "usr/bin/swift-frontend").exists():
            extract_swift_pkg(swift_source, out)
        return out
    raise XLPError(f"Unsupported Swift toolchain input (expected .xctoolchain dir or .pkg): {swift_source}")


def install_tool_flag_shim(
    *,
    bin_dir: Path,
    binary_name: str,
    arch: str = "x86_64",
) -> Path:
    """Wrap an upstream compiler binary with xlp_tool_shim to strip Apple-private flags."""
    src = NATIVE_DIR / "xlp_tool_shim.c"
    if not src.exists():
        raise XLPError(f"Missing native source file: {src}")

    target = bin_dir / binary_name
    if not target.exists() or target.is_symlink():
        raise XLPError(f"Expected real binary at {target} to install flag shim")

    real_name = f"{binary_name}.real"
    real_path = bin_dir / real_name
    if real_path.exists() or real_path.is_symlink():
        remove_path(real_path)
    target.rename(real_path)

    run_cmd(
        [
            "/usr/bin/clang",
            "-O2",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-arch",
            arch,
            f'-DXLP_REAL_BIN_NAME="{real_name}"',
            str(src),
            "-o",
            str(target),
        ]
    )
    os.chmod(target, 0o755)
    return target


def overlay_hybrid_toolchain(
    *,
    base_toolchain: Path,
    swift_toolchain: Path,
    target_toolchain: Path,
    output_toolchain: Path,
    host_arch: str = "x86_64",
    standalone_identifier: str | None = None,
    display_name: str | None = None,
) -> HybridToolchainResult:
    """Build a compiler-only hybrid x86_64 toolchain at `output_toolchain`.

    If `output_toolchain` equals `base_toolchain`, it is updated in place (intended for
    an already APFS-cloned Xcode.app's XcodeDefault.xctoolchain). Otherwise `base_toolchain`
    is cloned to `output_toolchain` first.
    """
    swift_frontend = swift_toolchain / "usr/bin/swift-frontend"
    if host_arch not in lipo_archs(swift_frontend):
        raise XLPError(
            f"Swift toolchain {swift_toolchain} lacks required host arch '{host_arch}' "
            f"(found: {lipo_archs(swift_frontend)})"
        )

    if output_toolchain.resolve() != base_toolchain.resolve():
        clone_tree(base_toolchain, output_toolchain, overwrite=True)

    # 1. Overlay universal x86_64 Swift & Clang compiler binaries (following intra-bin symlinks
    #    such as `clang -> clang-21` so versioned backing binaries are always copied too).
    dst_bin = output_toolchain / "usr/bin"
    src_bin = swift_toolchain / "usr/bin"
    copied_bins: set[str] = set()

    def _copy_bin_entry(entry_name: str) -> None:
        if entry_name in copied_bins:
            return
        src_file = src_bin / entry_name
        if not src_file.exists() and not src_file.is_symlink():
            return
        copied_bins.add(entry_name)
        dst_file = dst_bin / entry_name
        if dst_file.exists() or dst_file.is_symlink():
            remove_path(dst_file)
        if src_file.is_symlink():
            link_target = os.readlink(src_file)
            os.symlink(link_target, dst_file)
            # If the symlink targets another entry in usr/bin (e.g. clang -> clang-21), copy it too.
            if "/" not in link_target:
                _copy_bin_entry(link_target)
        else:
            clone_tree(src_file, dst_file, overwrite=True)

    for name in SWIFT_OVERLAY_BINS:
        _copy_bin_entry(name)
    bins_overlaid = len(copied_bins)

    # Ensure standard C/C++ aliases (`cc`, `c++`) point to overlaid clang.
    for alias, target in (("cc", "clang"), ("c++", "clang++")):
        alias_path = dst_bin / alias
        if alias_path.exists() or alias_path.is_symlink():
            remove_path(alias_path)
            os.symlink(target, alias_path)

    # Install lightweight native execv() shims on swift-driver, swift-frontend, and the
    # resolved clang backing binary (e.g. clang-21) so Apple-private flags like
    # -emit-localized-strings and -ivfsstatcache are stripped even when projects set them
    # at the target level.
    shim_targets: list[str] = ["swift-driver", "swift-frontend"]
    clang_link = dst_bin / "clang"
    if clang_link.is_symlink():
        clang_backing = os.readlink(clang_link)
        if "/" not in clang_backing and (dst_bin / clang_backing).is_file():
            shim_targets.append(clang_backing)
    elif clang_link.is_file():
        shim_targets.append("clang")

    for shim_name in shim_targets:
        if (dst_bin / shim_name).is_file() and not (dst_bin / shim_name).is_symlink():
            install_tool_flag_shim(bin_dir=dst_bin, binary_name=shim_name, arch=host_arch)

    # 2. Overlay Swift 6.4.x Clang resource directory (headers + Darwin compiler-rt).
    src_clang_root = swift_toolchain / "usr/lib/clang"
    dst_clang_root = output_toolchain / "usr/lib/clang"
    if src_clang_root.is_dir():
        remove_path(dst_clang_root)
        clone_tree(src_clang_root, dst_clang_root, overwrite=True)
        # Ensure usr/lib/swift/clang symlink resolves cleanly to the installed clang version dir.
        clang_versions = sorted(p.name for p in dst_clang_root.iterdir() if p.is_dir())
        if clang_versions:
            swift_clang_link = output_toolchain / "usr/lib/swift/clang"
            if swift_clang_link.exists() or swift_clang_link.is_symlink():
                remove_path(swift_clang_link)
            os.symlink(f"../clang/{clang_versions[-1]}", swift_clang_link)
            # Also copy Xcode 27.2's target-side Darwin compiler-rt archives/dylibs for
            # watchOS/tvOS/visionOS/iOS if missing from open-source Swift pkg.
            tgt_clang_root = target_toolchain / "usr/lib/clang"
            if tgt_clang_root.is_dir():
                tgt_vers = sorted(p for p in tgt_clang_root.iterdir() if p.is_dir())
                if tgt_vers:
                    tgt_darwin = tgt_vers[-1] / "lib/darwin"
                    dst_darwin = dst_clang_root / clang_versions[-1] / "lib/darwin"
                    if tgt_darwin.is_dir() and dst_darwin.is_dir():
                        for item in tgt_darwin.iterdir():
                            dest_item = dst_darwin / item.name
                            if not dest_item.exists():
                                clone_tree(item, dest_item, overwrite=False)

    # 3. Replace target-side usr/lib/swift/<platform> with Xcode 27.x's compiler-only
    #    target compatibility archives (NO dev-stdlib libswiftCore.dylib!).
    dst_swift_lib = output_toolchain / "usr/lib/swift"
    tgt_swift_lib = target_toolchain / "usr/lib/swift"
    target_dirs_synced = 0
    for plat_dir in TARGET_SWIFT_PLATFORM_DIRS:
        src_p = tgt_swift_lib / plat_dir
        if not src_p.is_dir():
            continue
        dst_p = dst_swift_lib / plat_dir
        if dst_p.exists() or dst_p.is_symlink():
            remove_path(dst_p)
        clone_tree(src_p, dst_p, overwrite=True)
        target_dirs_synced += 1

    # Preserve Swift 6.4.x host-tool support dylibs (libSwiftDriver*, libTSC*,
    # libArgumentParser, libllbuildSwift, etc.) required by swift-driver / swift-package,
    # while keeping dev-toolchain stdlib dylibs (libswift*.dylib) excluded.
    src_mac_swift = swift_toolchain / "usr/lib/swift/macosx"
    dst_mac_swift = dst_swift_lib / "macosx"
    if src_mac_swift.is_dir() and dst_mac_swift.is_dir():
        for dylib in src_mac_swift.glob("*.dylib"):
            if dylib.name.startswith("libswift"):
                continue
            clone_tree(dylib, dst_mac_swift / dylib.name, overwrite=True)

    # Sync non-host support dirs from target toolchain (apinotes, migrator, swiftToCxx, pm).
    for aux in ("apinotes", "migrator", "swiftToCxx", "pm"):
        src_aux = tgt_swift_lib / aux
        if src_aux.is_dir():
            dst_aux = dst_swift_lib / aux
            if dst_aux.exists() or dst_aux.is_symlink():
                remove_path(dst_aux)
            clone_tree(src_aux, dst_aux, overwrite=True)

    # Ensure dev-toolchain shims are NOT present in toolchain if target toolchain omitted them
    # (SDK 27.x provides its own usr/lib/swift/shims).
    if not (tgt_swift_lib / "shims").exists() and (dst_swift_lib / "shims").exists():
        remove_path(dst_swift_lib / "shims")

    # 4. Sync Swift 6.4.x host libs (libSwiftSyntax*, host/compiler/lib_CompilerSwift*,
    #    libSwiftMacros, libObservationMacros, etc.) required by swift-frontend 6.4.x.
    src_host = swift_toolchain / "usr/lib/swift/host"
    dst_host = dst_swift_lib / "host"
    if src_host.is_dir():
        if dst_host.exists():
            remove_path(dst_host)
        clone_tree(src_host, dst_host, overwrite=True)

    # Copy Swift 6.4.2's _InternalSwiftScan & _InternalSwiftStaticMirror headers/modules.
    for scan_dir in ("_InternalSwiftScan", "_InternalSwiftStaticMirror"):
        src_s = swift_toolchain / "usr/lib/swift" / scan_dir
        if src_s.is_dir():
            dst_s = dst_swift_lib / scan_dir
            if dst_s.exists():
                remove_path(dst_s)
            clone_tree(src_s, dst_s, overwrite=True)

    # 5. Configure ToolchainInfo.plist / Info.plist cleanly (compiler-only, NO dev runtime!).
    swift_ver = run_cmd([str(dst_bin / "swiftc"), "--version"]).stdout.strip().splitlines()[0]
    ver_match = re.search(r"version\s+(\d+(?:\.\d+)+)", swift_ver)
    parsed_ver = ver_match.group(1) if ver_match else "6.4.2"
    if standalone_identifier is not None:
        info_plist = output_toolchain / "Info.plist"
        tc_info = output_toolchain / "ToolchainInfo.plist"
        if tc_info.exists():
            remove_path(tc_info)
        plist_data = {
            "CFBundleIdentifier": standalone_identifier,
            "CompatibilityVersion": 2,
            "DisplayName": display_name or f"XcodeLegacyPatcher ({swift_ver})",
            "ShortDisplayName": display_name or f"XcodeLegacy Swift {parsed_ver}",
            "Version": parsed_ver,
            "Aliases": ["xlp-swift"],
            # Deliberately omit SWIFT_DEVELOPMENT_TOOLCHAIN and
            # SWIFT_USE_DEVELOPMENT_TOOLCHAIN_RUNTIME so Xcode allows physical devices
            # and links the ABI-stable SDK stdlib.
        }
        write_plist(info_plist, plist_data)
        identifier = standalone_identifier
    else:
        tc_info = output_toolchain / "ToolchainInfo.plist"
        data = read_plist(tc_info) if tc_info.exists() else {"Identifier": "com.apple.dt.toolchain.XcodeDefault"}
        identifier = str(data.get("Identifier", "com.apple.dt.toolchain.XcodeDefault"))

    # Remove stale _CodeSignature from overlaid toolchain root so macOS doesn't complain
    # about sealed resource mismatch on external toolchains.
    sig_dir = output_toolchain / "_CodeSignature"
    if sig_dir.exists() and standalone_identifier is not None:
        remove_path(sig_dir)

    return HybridToolchainResult(
        output_dir=output_toolchain,
        identifier=identifier,
        swift_version=swift_ver,
        bins_overlaid=bins_overlaid,
        target_dirs_synced=target_dirs_synced,
    )
