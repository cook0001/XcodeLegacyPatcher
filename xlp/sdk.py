"""SDK transplantation, platform metadata updates, and native macro plugin server installation."""

from __future__ import annotations

import json
import os
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .tbd import TBDStripResult, patch_sdk_tbds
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


ALL_PLATFORMS = (
    "iPhoneOS.platform",
    "iPhoneSimulator.platform",
    "MacOSX.platform",
    "AppleTVOS.platform",
    "AppleTVSimulator.platform",
    "WatchOS.platform",
    "WatchSimulator.platform",
    "XROS.platform",
    "XRSimulator.platform",
    "DriverKit.platform",
)

# Platforms whose destination eligibility in Xcode / DVTDownloads is gated on an
# installed Simulator runtime matching Platform Version + SDK SystemVersion.plist.
RUNTIME_GATED_PLATFORMS = frozenset(
    {
        "iPhoneOS.platform",
        "iPhoneSimulator.platform",
        "AppleTVOS.platform",
        "AppleTVSimulator.platform",
        "WatchOS.platform",
        "WatchSimulator.platform",
        "XROS.platform",
        "XRSimulator.platform",
    }
)


@dataclass(frozen=True)
class PlatformTransplantResult:
    platform_name: str
    sdk_version: str
    product_build: str
    tbd_result: TBDStripResult
    plugin_server_installed: bool


def strip_unsupported_sdk_archs(
    sdk_root: Path,
    *,
    unsupported_archs: tuple[str, ...] = ("arm64e.x1",),
) -> list[str]:
    """Remove unsupported architecture tokens from SDKSettings.plist and SDKSettings.json."""
    removed: list[str] = []

    def _clean_dict(obj: dict[str, Any]) -> bool:
        changed = False
        supported = obj.get("SupportedTargets")
        if isinstance(supported, dict):
            for tgt in supported.values():
                if isinstance(tgt, dict) and isinstance(tgt.get("Archs"), list):
                    orig = tgt["Archs"]
                    kept = [a for a in orig if a not in unsupported_archs]
                    if len(kept) != len(orig):
                        for a in orig:
                            if a not in kept and a not in removed:
                                removed.append(a)
                        tgt["Archs"] = kept
                        changed = True
        return changed

    plist_path = sdk_root / "SDKSettings.plist"
    if plist_path.exists():
        data = read_plist(plist_path)
        if _clean_dict(data):
            write_plist(plist_path, data)

    json_path = sdk_root / "SDKSettings.json"
    if json_path.exists():
        data = json.loads(json_path.read_text(encoding="utf-8"))
        if _clean_dict(data):
            ensure_writable(json_path)
            json_path.write_text(json.dumps(data, separators=(",", ":")), encoding="utf-8")

    return removed


def compile_plugin_server_adapter(
    *,
    host_swift_dir: Path,
    output_binary: Path,
    arch: str = "x86_64",
) -> Path:
    """Compile the Seatbelt-safe in-process macro plugin server adapter for a platform."""
    src = NATIVE_DIR / "xlp_plugin_server.c"
    if not src.exists():
        raise XLPError(f"Missing native source file: {src}")

    inproc_dylib = host_swift_dir / "libSwiftInProcPluginServer.dylib"
    if not inproc_dylib.exists():
        raise XLPError(f"Missing libSwiftInProcPluginServer.dylib in {host_swift_dir}")
    if arch not in lipo_archs(inproc_dylib):
        raise XLPError(f"{inproc_dylib} does not contain {arch} slice")

    output_binary.parent.mkdir(parents=True, exist_ok=True)
    ensure_writable(output_binary)
    run_cmd(
        [
            "/usr/bin/clang",
            "-O2",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-arch",
            arch,
            f"-L{host_swift_dir}",
            "-lSwiftInProcPluginServer",
            "-Wl,-rpath,@loader_path/../lib/swift/host",
            str(src),
            "-o",
            str(output_binary),
        ]
    )
    os.chmod(output_binary, 0o755)
    return output_binary


def transplant_platform_sdk(
    *,
    patched_xcode: Path,
    target_xcode: Path,
    platform_name: str,
    spoof_dt_xcode: tuple[str, str] | None = None,
    install_macro_adapter: bool = True,
    host_arch: str = "x86_64",
) -> PlatformTransplantResult:
    """Transplant a newer platform's SDK & metadata into a cloned base Xcode."""
    dst_plat = patched_xcode / "Contents/Developer/Platforms" / platform_name
    src_plat = target_xcode / "Contents/Developer/Platforms" / platform_name
    if not dst_plat.is_dir():
        raise XLPError(f"Base Xcode missing platform: {dst_plat}")
    if not src_plat.is_dir():
        raise XLPError(f"Target Xcode missing platform: {src_plat}")

    src_sdks_dir = src_plat / "Developer/SDKs"
    dst_sdks_dir = dst_plat / "Developer/SDKs"
    if not src_sdks_dir.is_dir():
        raise XLPError(f"Target platform missing Developer/SDKs: {src_sdks_dir}")

    runtime_gated = platform_name in RUNTIME_GATED_PLATFORMS

    # Capture base SDK SystemVersion.plist before replacing SDKs on runtime-gated platforms.
    # Xcode's DVTDownloads compares SDK SystemVersion.plist against installed Simulator
    # runtimes; preserving the base SystemVersion.plist keeps physical devices and host
    # Simulators eligible while AdditionalInfo stamps the real target DTSDKBuild.
    base_sysver_bytes: bytes | None = None
    if runtime_gated and dst_sdks_dir.is_dir():
        for base_sdk in sorted(dst_sdks_dir.glob("*.sdk")):
            if base_sdk.is_symlink():
                continue
            sv = base_sdk / "System/Library/CoreServices/SystemVersion.plist"
            if sv.exists():
                base_sysver_bytes = sv.read_bytes()
                break

    # Replace SDK directory with CoW clone from target Xcode.
    remove_path(dst_sdks_dir)
    clone_tree(src_sdks_dir, dst_sdks_dir, overwrite=True)

    # Locate canonical non-symlink .sdk bundle and patch TBDs + SDKSettings.
    real_sdks = [p for p in sorted(dst_sdks_dir.glob("*.sdk")) if not p.is_symlink()]
    if not real_sdks:
        raise XLPError(f"No .sdk directory found under {dst_sdks_dir}")

    total_scanned = 0
    total_patched = 0
    total_removed = 0
    sdk_version = ""
    target_sdk_build = ""
    for sdk_dir in real_sdks:
        res = patch_sdk_tbds(sdk_dir)
        total_scanned += res.files_scanned
        total_patched += res.files_patched
        total_removed += res.entries_removed
        strip_unsupported_sdk_archs(sdk_dir)
        s_plist = sdk_dir / "SDKSettings.plist"
        if s_plist.exists() and not sdk_version:
            sdk_version = str(read_plist(s_plist).get("Version", ""))
        sv_path = sdk_dir / "System/Library/CoreServices/SystemVersion.plist"
        if sv_path.exists():
            if not target_sdk_build:
                target_sdk_build = str(read_plist(sv_path).get("ProductBuildVersion", ""))
            if runtime_gated and base_sysver_bytes is not None:
                ensure_writable(sv_path)
                sv_path.write_bytes(base_sysver_bytes)

    # Sync Platform Info.plist metadata while preserving base Xcode's host-compatible
    # DefaultProperties, plugin references, and runtime-eligibility version fields.
    src_pinfo = read_plist(src_plat / "Info.plist")
    dst_pinfo = read_plist(dst_plat / "Info.plist")

    src_pver_path = src_plat / "version.plist"
    src_pver = read_plist(src_pver_path) if src_pver_path.exists() else {}
    product_build = str(src_pver.get("ProductBuildVersion", ""))

    if not runtime_gated:
        for key in ("CFBundleShortVersionString", "CFBundleVersion", "Version", "MinimumSDKVersion"):
            if key in src_pinfo:
                dst_pinfo[key] = src_pinfo[key]
        if src_pver:
            write_plist(dst_plat / "version.plist", src_pver)

    # Disable Apple-private compiler flags (-ivfsstatcache, -emit-localized-strings)
    # unsupported by upstream swift.org toolchains.
    for props_key in ("DefaultProperties", "OverrideProperties"):
        props = dst_pinfo.setdefault(props_key, {})
        props["SDK_STAT_CACHE_ENABLE"] = "NO"
        props["SWIFT_EMIT_LOC_STRINGS"] = "NO"

    src_add = src_pinfo.get("AdditionalInfo")
    dst_add = dst_pinfo.get("AdditionalInfo")
    if isinstance(src_add, dict) and isinstance(dst_add, dict):
        if "DTPlatformVersion" in src_add:
            dst_add["DTPlatformVersion"] = src_add["DTPlatformVersion"]
        if product_build:
            dst_add["DTPlatformBuild"] = product_build
        if target_sdk_build:
            dst_add["DTSDKBuild"] = target_sdk_build
        if spoof_dt_xcode is not None:
            dt_xcode, dt_xcode_build = spoof_dt_xcode
            dst_add["DTXcode"] = dt_xcode
            dst_add["DTXcodeBuild"] = dt_xcode_build

    write_plist(dst_plat / "Info.plist", dst_pinfo)

    # Install Seatbelt-safe in-process macro plugin adapter if this platform has host swift plugins.
    plugin_server_installed = False
    host_swift_dir = dst_plat / "Developer/usr/lib/swift/host"
    plugin_server_bin = dst_plat / "Developer/usr/bin/swift-plugin-server"
    if (
        install_macro_adapter
        and (host_swift_dir / "libSwiftInProcPluginServer.dylib").exists()
        and plugin_server_bin.exists()
    ):
        orig_backup = dst_plat / "Developer/usr/bin/swift-plugin-server.orig"
        if not orig_backup.exists():
            clone_tree(plugin_server_bin, orig_backup, overwrite=False)
        compile_plugin_server_adapter(
            host_swift_dir=host_swift_dir,
            output_binary=plugin_server_bin,
            arch=host_arch,
        )
        plugin_server_installed = True

    return PlatformTransplantResult(
        platform_name=platform_name,
        sdk_version=sdk_version or str(src_pinfo.get("Version", "")),
        product_build=product_build,
        tbd_result=TBDStripResult(total_scanned, total_patched, total_removed),
        plugin_server_installed=plugin_server_installed,
    )
