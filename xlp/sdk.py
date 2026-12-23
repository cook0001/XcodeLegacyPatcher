# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""SDK transplantation, multi-SDK stacking, platform metadata updates, and macro adapter installation."""

from __future__ import annotations

import json
import os
import re
import tarfile
import tempfile
import zipfile
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from .tbd import TBDStripResult, patch_sdk_tbds
from .util import (
    NATIVE_DIR,
    XLPError,
    clone_tree,
    ensure_writable,
    lipo_archs,
    parse_version_tuple,
    read_plist,
    remove_path,
    resolve_xcode_source,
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

PLATFORM_SDK_PREFIX: dict[str, str] = {
    "iPhoneOS.platform": "iPhoneOS",
    "iPhoneSimulator.platform": "iPhoneSimulator",
    "MacOSX.platform": "MacOSX",
    "AppleTVOS.platform": "AppleTVOS",
    "AppleTVSimulator.platform": "AppleTVSimulator",
    "WatchOS.platform": "WatchOS",
    "WatchSimulator.platform": "WatchSimulator",
    "XROS.platform": "XROS",
    "XRSimulator.platform": "XRSimulator",
    "DriverKit.platform": "DriverKit",
}

CANONICAL_PREFIX_TO_PLATFORM: dict[str, str] = {
    prefix.lower(): plat for plat, prefix in PLATFORM_SDK_PREFIX.items()
}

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

_BASE_SYSVER_BACKUP_NAME = ".xlp-base-system-version.plist"
_ARCHIVE_SUFFIXES = (".zip", ".tar", ".tar.gz", ".tgz", ".tar.xz", ".txz", ".tar.bz2", ".tbz2")
_SDK_VERSION_RE = re.compile(r"(\d+(?:\.\d+)*)$")


@dataclass(frozen=True)
class InstalledSDKInfo:
    platform_name: str
    directory_name: str
    version: str
    canonical_name: str
    product_build: str
    is_default: bool
    source: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "name": self.directory_name,
            "version": self.version,
            "canonical_name": self.canonical_name,
            "product_build": self.product_build,
            "is_default": self.is_default,
            "source": self.source,
        }


@dataclass(frozen=True)
class PlatformTransplantResult:
    platform_name: str
    sdk_version: str
    product_build: str
    tbd_result: TBDStripResult
    plugin_server_installed: bool
    installed_sdks: list[InstalledSDKInfo] = field(default_factory=list)
    minimum_sdk_version: str = ""


@dataclass(frozen=True)
class SDKInstallItem:
    platform_name: str
    directory_name: str
    version: str
    canonical_name: str
    product_build: str
    source: str
    replaced_existing: bool
    is_default: bool
    tbd_result: TBDStripResult


@dataclass(frozen=True)
class SDKOperationSummary:
    xcode_path: Path
    installed: list[SDKInstallItem] = field(default_factory=list)
    skipped: list[dict[str, str]] = field(default_factory=list)
    manifest_path: Path | None = None


def _sdk_prefix(platform_name: str) -> str:
    if platform_name in PLATFORM_SDK_PREFIX:
        return PLATFORM_SDK_PREFIX[platform_name]
    return platform_name.removesuffix(".platform")


def _read_sdk_settings(sdk_root: Path) -> dict[str, Any]:
    plist_path = sdk_root / "SDKSettings.plist"
    if plist_path.exists():
        return read_plist(plist_path)
    json_path = sdk_root / "SDKSettings.json"
    if json_path.exists():
        data = json.loads(json_path.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            return data
    return {}


def _detect_sdk_version(sdk_root: Path, settings: dict[str, Any] | None = None) -> str:
    data = settings if settings is not None else _read_sdk_settings(sdk_root)
    ver = str(data.get("Version", "")).strip()
    if ver:
        return ver
    canonical = str(data.get("CanonicalName", "")).strip()
    m = _SDK_VERSION_RE.search(canonical)
    if m:
        return m.group(1)
    m = _SDK_VERSION_RE.search(sdk_root.stem)
    if m:
        return m.group(1)
    return ""


def detect_sdk_platform(sdk_root: Path) -> str | None:
    """Infer the target `*.platform` directory name for a standalone `.sdk` bundle."""
    settings = _read_sdk_settings(sdk_root)
    canonical = str(settings.get("CanonicalName", "")).strip().lower()
    if canonical:
        # Strip trailing version digits (e.g. "iphoneos27.2" -> "iphoneos").
        base = re.sub(r"\d+(?:\.\d+)*$", "", canonical)
        if base in CANONICAL_PREFIX_TO_PLATFORM:
            return CANONICAL_PREFIX_TO_PLATFORM[base]

    supported = settings.get("SupportedTargets")
    if isinstance(supported, dict):
        for key in supported:
            key_l = str(key).lower()
            if key_l in CANONICAL_PREFIX_TO_PLATFORM:
                return CANONICAL_PREFIX_TO_PLATFORM[key_l]

    stem = re.sub(r"\d+(?:\.\d+)*$", "", sdk_root.stem).lower()
    if stem in CANONICAL_PREFIX_TO_PLATFORM:
        return CANONICAL_PREFIX_TO_PLATFORM[stem]
    return None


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


def _capture_base_sysver_bytes(dst_sdks_dir: Path) -> bytes | None:
    backup = dst_sdks_dir / _BASE_SYSVER_BACKUP_NAME
    if backup.is_file():
        return backup.read_bytes()
    if not dst_sdks_dir.is_dir():
        return None
    for base_sdk in sorted(dst_sdks_dir.glob("*.sdk")):
        if base_sdk.is_symlink():
            continue
        sv = base_sdk / "System/Library/CoreServices/SystemVersion.plist"
        if sv.exists():
            return sv.read_bytes()
    return None


def _persist_base_sysver_bytes(dst_sdks_dir: Path, data: bytes | None) -> None:
    if data is None:
        return
    dst_sdks_dir.mkdir(parents=True, exist_ok=True)
    backup = dst_sdks_dir / _BASE_SYSVER_BACKUP_NAME
    if not backup.exists():
        ensure_writable(dst_sdks_dir)
        backup.write_bytes(data)


def _normalize_platform_sdk_dirs(dst_sdks_dir: Path, platform_name: str) -> str | None:
    """Rename unversioned real `.sdk` dirs to `<Prefix><Version>.sdk` and drop stale symlinks.

    Returns the previous default SDK version if identifiable before symlinks were cleared.
    """
    if not dst_sdks_dir.is_dir():
        return None

    prefix = _sdk_prefix(platform_name)
    unversioned = dst_sdks_dir / f"{prefix}.sdk"
    prev_default_ver: str | None = None
    if unversioned.exists() or unversioned.is_symlink():
        resolved = unversioned.resolve() if unversioned.is_symlink() else unversioned
        if resolved.is_dir():
            prev_default_ver = _detect_sdk_version(resolved) or None

    # Clear all symlinks first so renames cannot collide with versioned symlinks.
    for entry in list(dst_sdks_dir.iterdir()):
        if entry.is_symlink():
            entry.unlink()

    # Rename any unversioned real SDK dir (e.g. `iPhoneOS.sdk`) to `<Prefix><Version>.sdk`.
    for entry in sorted(dst_sdks_dir.glob("*.sdk")):
        if entry.is_symlink() or not entry.is_dir():
            continue
        ver = _detect_sdk_version(entry)
        if not ver:
            continue
        desired_name = f"{prefix}{ver}.sdk"
        if entry.name != desired_name:
            target = dst_sdks_dir / desired_name
            if target.exists():
                remove_path(target)
            entry.rename(target)

    return prev_default_ver


def _set_canonical_sdk_symlink(dst_sdks_dir: Path, platform_name: str, default_dir_name: str) -> None:
    """Point `<Prefix>.sdk` at the active default versioned `.sdk` directory without duplicate symlinks."""
    prefix = _sdk_prefix(platform_name)
    # Remove any symlinks in Developer/SDKs to prevent duplicate entries in `xcodebuild -showsdks`.
    for entry in list(dst_sdks_dir.iterdir()):
        if entry.is_symlink():
            entry.unlink()
    link_path = dst_sdks_dir / f"{prefix}.sdk"
    if not (dst_sdks_dir / default_dir_name).is_dir():
        raise XLPError(f"Default SDK directory does not exist: {dst_sdks_dir / default_dir_name}")
    if link_path.name != default_dir_name:
        os.symlink(default_dir_name, link_path)


def _compute_minimum_sdk_version(dst_sdks_dir: Path) -> str:
    versions: list[str] = []
    for entry in sorted(dst_sdks_dir.glob("*.sdk")):
        if entry.is_symlink() or not entry.is_dir():
            continue
        ver = _detect_sdk_version(entry)
        if ver:
            versions.append(ver)
    if not versions:
        return ""
    return min(versions, key=parse_version_tuple)


def _update_platform_minimum_sdk(dst_plat: Path) -> str:
    """Lower/sync Platform/Info.plist MinimumSDKVersion so Xcode exposes all installed SDKs."""
    dst_sdks_dir = dst_plat / "Developer/SDKs"
    min_ver = _compute_minimum_sdk_version(dst_sdks_dir)
    pinfo_path = dst_plat / "Info.plist"
    if min_ver and pinfo_path.exists():
        pinfo = read_plist(pinfo_path)
        pinfo["MinimumSDKVersion"] = min_ver
        write_plist(pinfo_path, pinfo)
    return min_ver


def _load_manifest_sdk_index(xcode_app: Path) -> dict[tuple[str, str], dict[str, Any]]:
    """Return `(platform_name, version) -> record` from `Contents/xlp-manifest.json` if present."""
    manifest_path = xcode_app / "Contents/xlp-manifest.json"
    if not manifest_path.is_file():
        return {}
    try:
        data = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return {}
    index: dict[tuple[str, str], dict[str, Any]] = {}
    for plat in data.get("platforms", []):
        pname = str(plat.get("name", ""))
        if not pname:
            continue
        for rec in plat.get("sdks", []):
            ver = str(rec.get("version", ""))
            if ver:
                index[(pname, ver)] = rec
        # Back-compat for v0.1/v0.2 manifests that only had top-level sdk_version/product_build.
        top_ver = str(plat.get("sdk_version", ""))
        if top_ver and (pname, top_ver) not in index:
            index[(pname, top_ver)] = {
                "version": top_ver,
                "product_build": str(plat.get("product_build", "")),
                "source": "target",
            }
    return index


def list_platform_sdks(
    xcode_app: Path,
    platform_name: str,
    *,
    manifest_index: dict[tuple[str, str], dict[str, Any]] | None = None,
) -> list[InstalledSDKInfo]:
    """Enumerate all real `.sdk` bundles installed under `platform_name`, sorted by version."""
    dst_plat = xcode_app / "Contents/Developer/Platforms" / platform_name
    dst_sdks_dir = dst_plat / "Developer/SDKs"
    if not dst_sdks_dir.is_dir():
        return []

    prefix = _sdk_prefix(platform_name)
    default_link = dst_sdks_dir / f"{prefix}.sdk"
    default_resolved: Path | None = None
    if default_link.exists() or default_link.is_symlink():
        default_resolved = default_link.resolve()

    idx = manifest_index if manifest_index is not None else _load_manifest_sdk_index(xcode_app)
    items: list[InstalledSDKInfo] = []
    for sdk_dir in sorted(dst_sdks_dir.glob("*.sdk")):
        if sdk_dir.is_symlink() or not sdk_dir.is_dir():
            continue
        settings = _read_sdk_settings(sdk_dir)
        ver = _detect_sdk_version(sdk_dir, settings)
        canonical = str(settings.get("CanonicalName") or f"{prefix.lower()}{ver}")
        meta = idx.get((platform_name, ver), {})
        prod_build = str(meta.get("product_build") or "")
        if not prod_build:
            sv_path = sdk_dir / "System/Library/CoreServices/SystemVersion.plist"
            if sv_path.exists():
                prod_build = str(read_plist(sv_path).get("ProductBuildVersion", ""))
        source = str(meta.get("source") or "")
        is_default = default_resolved is not None and sdk_dir.resolve() == default_resolved
        items.append(
            InstalledSDKInfo(
                platform_name=platform_name,
                directory_name=sdk_dir.name,
                version=ver,
                canonical_name=canonical,
                product_build=prod_build,
                is_default=is_default,
                source=source,
            )
        )

    items.sort(key=lambda r: parse_version_tuple(r.version))
    return items


def list_all_installed_sdks(
    xcode_app: Path,
    *,
    platforms: tuple[str, ...] = ALL_PLATFORMS,
) -> dict[str, list[InstalledSDKInfo]]:
    """Return `platform_name -> sorted list of InstalledSDKInfo` for an Xcode bundle."""
    if not (xcode_app / "Contents/Developer/Platforms").is_dir():
        raise XLPError(f"Not a valid Xcode bundle: {xcode_app}")
    idx = _load_manifest_sdk_index(xcode_app)
    out: dict[str, list[InstalledSDKInfo]] = {}
    for pname in platforms:
        if (xcode_app / "Contents/Developer/Platforms" / pname).is_dir():
            sdks = list_platform_sdks(xcode_app, pname, manifest_index=idx)
            if sdks:
                out[pname] = sdks
    return out


def _apply_platform_metadata(
    *,
    dst_plat: Path,
    platform_name: str,
    default_sdk_version: str,
    default_product_build: str,
    src_pinfo: dict[str, Any] | None = None,
    src_pver: dict[str, Any] | None = None,
    spoof_dt_xcode: tuple[str, str] | None = None,
    multi_sdk: bool = False,
) -> str:
    """Update Platform/Info.plist (and version.plist on non-runtime-gated platforms)."""
    runtime_gated = platform_name in RUNTIME_GATED_PLATFORMS
    dst_pinfo = read_plist(dst_plat / "Info.plist")

    if not runtime_gated:
        if src_pinfo:
            for key in ("CFBundleShortVersionString", "CFBundleVersion", "Version"):
                if key in src_pinfo:
                    dst_pinfo[key] = src_pinfo[key]
        elif default_sdk_version:
            dst_pinfo["Version"] = default_sdk_version
            dst_pinfo["CFBundleShortVersionString"] = default_sdk_version
            dst_pinfo["CFBundleVersion"] = default_sdk_version

        if src_pver:
            write_plist(dst_plat / "version.plist", src_pver)
        elif default_product_build and (dst_plat / "version.plist").exists():
            pver = read_plist(dst_plat / "version.plist")
            pver["ProductBuildVersion"] = default_product_build
            if default_sdk_version:
                pver["CFBundleShortVersionString"] = default_sdk_version
            write_plist(dst_plat / "version.plist", pver)

    # Disable Apple-private compiler flags (-ivfsstatcache, -emit-localized-strings)
    # unsupported by upstream swift.org toolchains.
    for props_key in ("DefaultProperties", "OverrideProperties"):
        props = dst_pinfo.setdefault(props_key, {})
        props["SDK_STAT_CACHE_ENABLE"] = "NO"
        props["SWIFT_EMIT_LOC_STRINGS"] = "NO"

    dst_add = dst_pinfo.get("AdditionalInfo")
    src_add = src_pinfo.get("AdditionalInfo") if isinstance(src_pinfo, dict) else None
    if isinstance(dst_add, dict):
        if isinstance(src_add, dict) and "DTPlatformVersion" in src_add:
            dst_add["DTPlatformVersion"] = src_add["DTPlatformVersion"]
        elif default_sdk_version:
            dst_add["DTPlatformVersion"] = default_sdk_version

        if default_product_build:
            dst_add["DTPlatformBuild"] = default_product_build

        if runtime_gated:
            # Runtime-gated SDKs preserve base SystemVersion.plist for DVTDownloads eligibility,
            # so stamp the real active SDK ProductBuildVersion explicitly in AdditionalInfo.
            if default_product_build:
                dst_add["DTSDKBuild"] = default_product_build
        else:
            # Non-runtime-gated platforms (MacOSX, DriverKit) keep each SDK's real SystemVersion.plist,
            # so $(SDK_PRODUCT_BUILD_VERSION) dynamically resolves the exact build for whichever stacked SDK is selected.
            if multi_sdk:
                dst_add["DTSDKBuild"] = "$(SDK_PRODUCT_BUILD_VERSION)"
            elif default_product_build:
                dst_add["DTSDKBuild"] = default_product_build

        if spoof_dt_xcode is not None:
            dt_xcode, dt_xcode_build = spoof_dt_xcode
            dst_add["DTXcode"] = dt_xcode
            dst_add["DTXcodeBuild"] = dt_xcode_build

    min_ver = _compute_minimum_sdk_version(dst_plat / "Developer/SDKs")
    if min_ver:
        dst_pinfo["MinimumSDKVersion"] = min_ver

    write_plist(dst_plat / "Info.plist", dst_pinfo)
    return min_ver


def install_sdk_into_platform(
    *,
    patched_xcode: Path,
    src_sdk_dir: Path,
    platform_name: str,
    source_label: str,
    set_as_default: bool = False,
    overwrite: bool = False,
    src_pinfo: dict[str, Any] | None = None,
    src_pver: dict[str, Any] | None = None,
    spoof_dt_xcode: tuple[str, str] | None = None,
) -> SDKInstallItem:
    """Install a single `.sdk` bundle into `patched_xcode`'s platform alongside existing SDKs."""
    dst_plat = patched_xcode / "Contents/Developer/Platforms" / platform_name
    if not dst_plat.is_dir():
        raise XLPError(f"Patched Xcode missing platform: {dst_plat}")

    dst_sdks_dir = dst_plat / "Developer/SDKs"
    dst_sdks_dir.mkdir(parents=True, exist_ok=True)
    runtime_gated = platform_name in RUNTIME_GATED_PLATFORMS

    base_sysver_bytes = _capture_base_sysver_bytes(dst_sdks_dir) if runtime_gated else None
    _persist_base_sysver_bytes(dst_sdks_dir, base_sysver_bytes)

    prev_default_ver = _normalize_platform_sdk_dirs(dst_sdks_dir, platform_name)

    src_settings = _read_sdk_settings(src_sdk_dir)
    sdk_ver = _detect_sdk_version(src_sdk_dir, src_settings)
    if not sdk_ver:
        raise XLPError(f"Could not determine SDK Version from {src_sdk_dir}")

    prefix = _sdk_prefix(platform_name)
    target_dir_name = f"{prefix}{sdk_ver}.sdk"
    dst_sdk_path = dst_sdks_dir / target_dir_name
    replaced_existing = dst_sdk_path.exists()
    if replaced_existing and not overwrite:
        # Restore previous canonical symlink before raising so the bundle stays valid.
        if prev_default_ver and (dst_sdks_dir / f"{prefix}{prev_default_ver}.sdk").is_dir():
            _set_canonical_sdk_symlink(dst_sdks_dir, platform_name, f"{prefix}{prev_default_ver}.sdk")
        raise XLPError(
            f"SDK {target_dir_name} already exists in {platform_name} (pass --force to overwrite)"
        )

    clone_tree(src_sdk_dir, dst_sdk_path, overwrite=True)

    # Patch TBDs + strip unsupported archs (e.g. arm64e.x1).
    tbd_res = patch_sdk_tbds(dst_sdk_path)
    strip_unsupported_sdk_archs(dst_sdk_path)

    # Read real SDK ProductBuildVersion BEFORE restoring base runtime SystemVersion.plist.
    real_sdk_build = ""
    sv_path = dst_sdk_path / "System/Library/CoreServices/SystemVersion.plist"
    if sv_path.exists():
        real_sdk_build = str(read_plist(sv_path).get("ProductBuildVersion", ""))
        if runtime_gated and base_sysver_bytes is not None:
            ensure_writable(sv_path)
            sv_path.write_bytes(base_sysver_bytes)
    if not real_sdk_build and isinstance(src_pver, dict):
        real_sdk_build = str(src_pver.get("ProductBuildVersion", ""))

    # Determine which SDK should be the canonical unversioned default.
    if set_as_default or not prev_default_ver or not (dst_sdks_dir / f"{prefix}{prev_default_ver}.sdk").is_dir():
        active_default_dir = target_dir_name
        is_default = True
    else:
        active_default_dir = f"{prefix}{prev_default_ver}.sdk"
        is_default = active_default_dir == target_dir_name

    _set_canonical_sdk_symlink(dst_sdks_dir, platform_name, active_default_dir)

    real_sdks = [p for p in dst_sdks_dir.glob("*.sdk") if not p.is_symlink() and p.is_dir()]
    if is_default:
        _apply_platform_metadata(
            dst_plat=dst_plat,
            platform_name=platform_name,
            default_sdk_version=sdk_ver,
            default_product_build=real_sdk_build,
            src_pinfo=src_pinfo,
            src_pver=src_pver,
            spoof_dt_xcode=spoof_dt_xcode,
            multi_sdk=len(real_sdks) > 1,
        )
    else:
        _update_platform_minimum_sdk(dst_plat)
        if not runtime_gated and len(real_sdks) > 1:
            pinfo = read_plist(dst_plat / "Info.plist")
            add = pinfo.get("AdditionalInfo")
            if isinstance(add, dict):
                add["DTSDKBuild"] = "$(SDK_PRODUCT_BUILD_VERSION)"
                write_plist(dst_plat / "Info.plist", pinfo)

    canonical = str(src_settings.get("CanonicalName") or f"{prefix.lower()}{sdk_ver}")
    return SDKInstallItem(
        platform_name=platform_name,
        directory_name=target_dir_name,
        version=sdk_ver,
        canonical_name=canonical,
        product_build=real_sdk_build,
        source=source_label,
        replaced_existing=replaced_existing,
        is_default=is_default,
        tbd_result=tbd_res,
    )


def transplant_platform_sdk(
    *,
    patched_xcode: Path,
    target_xcode: Path,
    platform_name: str,
    spoof_dt_xcode: tuple[str, str] | None = None,
    install_macro_adapter: bool = True,
    host_arch: str = "x86_64",
    keep_base_sdks: bool = True,
) -> PlatformTransplantResult:
    """Transplant a newer platform's SDK & metadata into a cloned base Xcode.

    When `keep_base_sdks=True` (default), existing base SDKs are preserved under versioned
    directory names alongside the target SDK while the canonical unversioned symlink points
    at the target SDK and `MinimumSDKVersion` is lowered so Xcode exposes all versions.
    """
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
    base_sysver_bytes = _capture_base_sysver_bytes(dst_sdks_dir) if runtime_gated else None

    # Record base SDK info before modifying Developer/SDKs.
    base_sdk_meta: dict[str, tuple[str, str]] = {}
    if keep_base_sdks and dst_sdks_dir.is_dir():
        for bsdk in sorted(dst_sdks_dir.glob("*.sdk")):
            if bsdk.is_symlink() or not bsdk.is_dir():
                continue
            bver = _detect_sdk_version(bsdk)
            bbuild = ""
            bsv = bsdk / "System/Library/CoreServices/SystemVersion.plist"
            if bsv.exists():
                bbuild = str(read_plist(bsv).get("ProductBuildVersion", ""))
            if bver:
                base_sdk_meta[bver] = (bbuild, "base")
        _persist_base_sysver_bytes(dst_sdks_dir, base_sysver_bytes)
        _normalize_platform_sdk_dirs(dst_sdks_dir, platform_name)
    else:
        remove_path(dst_sdks_dir)
        dst_sdks_dir.mkdir(parents=True, exist_ok=True)
        _persist_base_sysver_bytes(dst_sdks_dir, base_sysver_bytes)

    src_real_sdks = [p for p in sorted(src_sdks_dir.glob("*.sdk")) if not p.is_symlink() and p.is_dir()]
    if not src_real_sdks:
        raise XLPError(f"No .sdk directory found under {src_sdks_dir}")

    src_pinfo = read_plist(src_plat / "Info.plist")
    src_pver_path = src_plat / "version.plist"
    src_pver = read_plist(src_pver_path) if src_pver_path.exists() else {}
    product_build = str(src_pver.get("ProductBuildVersion", ""))

    total_scanned = 0
    total_patched = 0
    total_removed = 0
    primary_sdk_version = ""
    primary_sdk_build = ""
    target_sdk_meta: dict[str, tuple[str, str]] = {}

    for idx, src_sdk in enumerate(src_real_sdks):
        item = install_sdk_into_platform(
            patched_xcode=patched_xcode,
            src_sdk_dir=src_sdk,
            platform_name=platform_name,
            source_label="target",
            set_as_default=(idx == len(src_real_sdks) - 1),
            overwrite=True,
            src_pinfo=src_pinfo,
            src_pver=src_pver,
            spoof_dt_xcode=spoof_dt_xcode,
        )
        total_scanned += item.tbd_result.files_scanned
        total_patched += item.tbd_result.files_patched
        total_removed += item.tbd_result.entries_removed
        primary_sdk_version = item.version
        if item.product_build:
            primary_sdk_build = item.product_build
        target_sdk_meta[item.version] = (item.product_build or product_build, "target")

    # Install Seatbelt-safe in-process macro plugin adapter if this platform has host swift plugins.
    plugin_server_installed = False
    host_swift_dir = dst_plat / "Developer/usr/lib/swift/host"
    plugin_server_bin = dst_plat / "Developer/usr/bin/swift-plugin-server"
    inproc_dylib = host_swift_dir / "libSwiftInProcPluginServer.dylib"
    if (
        install_macro_adapter
        and inproc_dylib.exists()
        and plugin_server_bin.exists()
        and host_arch in lipo_archs(inproc_dylib)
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

    # Build combined metadata index for all installed SDKs on this platform.
    combined_idx: dict[tuple[str, str], dict[str, Any]] = {}
    for ver, (bld, src_lbl) in base_sdk_meta.items():
        combined_idx[(platform_name, ver)] = {"version": ver, "product_build": bld, "source": src_lbl}
    for ver, (bld, src_lbl) in target_sdk_meta.items():
        combined_idx[(platform_name, ver)] = {"version": ver, "product_build": bld, "source": src_lbl}

    installed = list_platform_sdks(patched_xcode, platform_name, manifest_index=combined_idx)
    min_ver = _compute_minimum_sdk_version(dst_sdks_dir)

    return PlatformTransplantResult(
        platform_name=platform_name,
        sdk_version=primary_sdk_version or str(src_pinfo.get("Version", "")),
        product_build=product_build or primary_sdk_build,
        tbd_result=TBDStripResult(total_scanned, total_patched, total_removed),
        plugin_server_installed=plugin_server_installed,
        installed_sdks=installed,
        minimum_sdk_version=min_ver,
    )


def _is_archive_file(path: Path) -> bool:
    lower = path.name.lower()
    return path.is_file() and any(lower.endswith(suf) for suf in _ARCHIVE_SUFFIXES)


def _safe_extract_zip(archive: Path, dest: Path) -> None:
    dest_resolved = dest.resolve()
    with zipfile.ZipFile(archive, "r") as zf:
        for info in zf.infolist():
            member = Path(info.filename)
            if member.is_absolute() or ".." in member.parts:
                raise XLPError(f"Unsafe path in zip archive {archive.name}: {info.filename}")
            target = (dest / member).resolve()
            if target != dest_resolved and dest_resolved not in target.parents:
                raise XLPError(f"Zip entry escapes destination directory: {info.filename}")
            # Preserve symlinks safely (Unix mode 0o120000 in external_attr).
            is_symlink = ((info.external_attr >> 16) & 0o170000) == 0o120000
            if is_symlink:
                link_target = zf.read(info).decode("utf-8", errors="surrogateescape")
                if os.path.isabs(link_target):
                    raise XLPError(f"Unsafe absolute symlink in {archive.name}: {info.filename} -> {link_target}")
                resolved_link = (target.parent / link_target).resolve()
                if resolved_link != dest_resolved and dest_resolved not in resolved_link.parents:
                    raise XLPError(f"Symlink escapes destination in {archive.name}: {info.filename} -> {link_target}")
                target.parent.mkdir(parents=True, exist_ok=True)
                if target.exists() or target.is_symlink():
                    remove_path(target)
                os.symlink(link_target, target)
            elif info.is_dir():
                target.mkdir(parents=True, exist_ok=True)
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                with zf.open(info, "r") as src_f, target.open("wb") as dst_f:
                    while True:
                        chunk = src_f.read(1024 * 1024)
                        if not chunk:
                            break
                        dst_f.write(chunk)
                mode = (info.external_attr >> 16) & 0o777
                if mode:
                    os.chmod(target, mode)


def _safe_extract_tar(archive: Path, dest: Path) -> None:
    dest_resolved = dest.resolve()
    with tarfile.open(archive, "r:*") as tf:
        members = tf.getmembers()
        for m in members:
            mpath = Path(m.name)
            if mpath.is_absolute() or ".." in mpath.parts:
                raise XLPError(f"Unsafe path in tar archive {archive.name}: {m.name}")
            target = (dest / mpath).resolve()
            if target != dest_resolved and dest_resolved not in target.parents:
                raise XLPError(f"Tar entry escapes destination directory: {m.name}")
            if m.issym():
                if os.path.isabs(m.linkname):
                    raise XLPError(f"Unsafe absolute symlink in {archive.name}: {m.name} -> {m.linkname}")
                resolved_link = (target.parent / m.linkname).resolve()
                if resolved_link != dest_resolved and dest_resolved not in resolved_link.parents:
                    raise XLPError(f"Symlink escapes destination in {archive.name}: {m.name} -> {m.linkname}")
            elif m.islnk():
                link_path = Path(m.linkname)
                if link_path.is_absolute() or ".." in link_path.parts:
                    raise XLPError(f"Unsafe hardlink in {archive.name}: {m.name} -> {m.linkname}")
                resolved_link = (dest / link_path).resolve()
                if resolved_link != dest_resolved and dest_resolved not in resolved_link.parents:
                    raise XLPError(f"Hardlink escapes destination in {archive.name}: {m.name} -> {m.linkname}")
            elif not (m.isdir() or m.isreg()):
                raise XLPError(f"Unsupported special file in tar archive {archive.name}: {m.name}")
        try:
            if hasattr(tarfile, "data_filter"):
                tf.extractall(dest, members=members, filter="data")
            else:
                tf.extractall(dest, members=members)
        except tarfile.TarError as exc:
            raise XLPError(f"Failed to safely extract tar archive {archive.name}: {exc}") from exc


def _discover_sdk_dirs_in_tree(root: Path, max_depth: int = 3) -> list[Path]:
    """Find non-symlink `.sdk` bundle directories inside `root` without descending into `.sdk` dirs."""
    found: list[Path] = []
    if root.name.endswith(".sdk") and not root.is_symlink() and (
        (root / "SDKSettings.plist").exists() or (root / "SDKSettings.json").exists()
    ):
        return [root]

    def _walk(cur: Path, depth: int) -> None:
        if depth > max_depth:
            return
        try:
            entries = sorted(cur.iterdir())
        except OSError:
            return
        for entry in entries:
            if entry.is_symlink() or not entry.is_dir():
                continue
            if entry.name.startswith(".") or entry.name == "__MACOSX":
                continue
            if entry.name.endswith(".sdk") and (
                (entry / "SDKSettings.plist").exists() or (entry / "SDKSettings.json").exists()
            ):
                found.append(entry)
                continue
            _walk(entry, depth + 1)

    _walk(root, 0)
    return found


def _collect_sdk_candidates_from_source(
    source: Path,
    staging_dir: Path,
    *,
    platforms: tuple[str, ...],
    log: Callable[[str], None] | None = None,
) -> tuple[str, list[tuple[str, Path, dict[str, Any] | None, dict[str, Any] | None]]]:
    """Resolve an Xcode `.app`/`.xip`, standalone `.sdk`, folder, or `.tar.*`/`.zip` into SDK tuples.

    Returns `(source_label, [(platform_name, sdk_dir, src_pinfo, src_pver), ...])`.
    """
    if not source.exists():
        raise XLPError(f"SDK source does not exist: {source}")

    # 1. Xcode .app or .xip
    if (source.is_dir() and (source / "Contents/Info.plist").exists()) or (
        source.is_file() and source.suffix.lower() == ".xip"
    ):
        resolved_app = (
            resolve_xcode_source(source, staging_dir, log=log)
            if source.is_file()
            else resolve_xcode_source(source, Path(), log=log)
        )
        info = read_plist(resolved_app / "Contents/Info.plist")
        ver = str(info.get("CFBundleShortVersionString") or source.stem)
        label = f"Xcode {ver}"
        items: list[tuple[str, Path, dict[str, Any] | None, dict[str, Any] | None]] = []
        for pname in platforms:
            src_plat = resolved_app / "Contents/Developer/Platforms" / pname
            sdks_dir = src_plat / "Developer/SDKs"
            if not sdks_dir.is_dir():
                continue
            pinfo = read_plist(src_plat / "Info.plist") if (src_plat / "Info.plist").exists() else None
            pver = read_plist(src_plat / "version.plist") if (src_plat / "version.plist").exists() else None
            for sdk_dir in sorted(sdks_dir.glob("*.sdk")):
                if sdk_dir.is_symlink() or not sdk_dir.is_dir():
                    continue
                items.append((pname, sdk_dir, pinfo, pver))
        return label, items

    # 2. Standalone .sdk directory or directory containing .sdk bundles
    if source.is_dir():
        sdk_dirs = _discover_sdk_dirs_in_tree(source)
        if not sdk_dirs:
            raise XLPError(f"No valid .sdk bundle found inside directory: {source}")
        items = []
        for sdk_dir in sdk_dirs:
            pname = detect_sdk_platform(sdk_dir)
            if pname is None:
                raise XLPError(f"Could not determine target Apple platform for SDK: {sdk_dir}")
            if pname in platforms:
                items.append((pname, sdk_dir, None, None))
        return source.name, items

    # 3. .zip / .tar.* archive containing .sdk bundles
    if _is_archive_file(source):
        extract_dir = staging_dir / f"archive_{source.stem}"
        extract_dir.mkdir(parents=True, exist_ok=True)
        if log is not None:
            log(f"Extracting {source.name}...")
        if source.name.lower().endswith(".zip"):
            _safe_extract_zip(source, extract_dir)
        else:
            _safe_extract_tar(source, extract_dir)
        sdk_dirs = _discover_sdk_dirs_in_tree(extract_dir)
        if not sdk_dirs:
            raise XLPError(f"No valid .sdk bundle found inside archive: {source}")
        items = []
        for sdk_dir in sdk_dirs:
            pname = detect_sdk_platform(sdk_dir)
            if pname is None:
                raise XLPError(f"Could not determine target Apple platform for SDK: {sdk_dir.name}")
            if pname in platforms:
                items.append((pname, sdk_dir, None, None))
        return source.name, items

    raise XLPError(
        f"Unsupported SDK source (expected Xcode .app/.xip, .sdk directory, or .tar.*/.zip archive): {source}"
    )


def _sync_manifest_sdks(
    xcode_app: Path,
    *,
    extra_records: dict[tuple[str, str], dict[str, Any]] | None = None,
    removed_keys: set[tuple[str, str]] | None = None,
    extra_sources_added: list[str] | None = None,
) -> Path | None:
    """Refresh `Contents/xlp-manifest.json` platform SDK arrays after add/remove/set-default."""
    manifest_path = xcode_app / "Contents/xlp-manifest.json"
    if not manifest_path.is_file():
        return None
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None

    idx = _load_manifest_sdk_index(xcode_app)
    if removed_keys:
        for k in removed_keys:
            idx.pop(k, None)
    if extra_records:
        idx.update(extra_records)

    existing_plats: dict[str, dict[str, Any]] = {
        str(p.get("name", "")): dict(p) for p in manifest.get("platforms", []) if p.get("name")
    }
    updated_plats: list[dict[str, Any]] = []

    for pname in ALL_PLATFORMS:
        plat_dir = xcode_app / "Contents/Developer/Platforms" / pname
        if not plat_dir.is_dir():
            continue
        sdks = list_platform_sdks(xcode_app, pname, manifest_index=idx)
        if not sdks:
            continue
        default_sdk = next((s for s in sdks if s.is_default), sdks[-1])
        min_ver = _compute_minimum_sdk_version(plat_dir / "Developer/SDKs")
        prev = existing_plats.get(pname, {})
        entry: dict[str, Any] = {
            "name": pname,
            "sdk_version": default_sdk.version,
            "product_build": default_sdk.product_build or str(prev.get("product_build", "")),
            "minimum_sdk_version": min_ver,
            "tbd_scanned": int(prev.get("tbd_scanned", 0)),
            "tbd_patched": int(prev.get("tbd_patched", 0)),
            "tbd_entries_removed": int(prev.get("tbd_entries_removed", 0)),
            "macro_adapter_installed": bool(prev.get("macro_adapter_installed", False)),
            "sdks": [s.to_dict() for s in sdks],
        }
        updated_plats.append(entry)

    manifest["platforms"] = updated_plats
    if extra_sources_added:
        cur_extras = list(manifest.get("extra_sources") or [])
        for src in extra_sources_added:
            if src not in cur_extras:
                cur_extras.append(src)
        manifest["extra_sources"] = cur_extras

    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    return manifest_path


def add_sdks_to_xcode(
    *,
    patched_xcode: Path,
    sources: list[Path],
    platforms: tuple[str, ...] = ALL_PLATFORMS,
    set_default: bool = False,
    overwrite: bool = False,
    skip_existing: bool = False,
    progress_callback: Callable[[dict[str, Any]], None] | None = None,
) -> SDKOperationSummary:
    """Stack additional SDKs from one or more Xcode/SDK sources onto an existing patched Xcode.

    Each source is staged in its own temporary directory and cleaned up immediately after
    copying its SDKs so expanding multiple `.xip` archives keeps peak disk usage bounded.
    """
    if not (patched_xcode / "Contents/Developer/Platforms").is_dir():
        raise XLPError(f"Invalid Xcode bundle: {patched_xcode}")
    if not sources:
        raise XLPError("No SDK sources were provided.")

    installed_items: list[SDKInstallItem] = []
    skipped_items: list[dict[str, str]] = []
    manifest_records: dict[tuple[str, str], dict[str, Any]] = {}
    extra_sources_labels: list[str] = []

    total_sources = len(sources)
    for src_idx, source in enumerate(sources, start=1):
        if progress_callback is not None:
            progress_callback(
                {
                    "event": "progress",
                    "phase": "resolve_extra_sdk",
                    "step": src_idx,
                    "total": total_sources,
                    "message": f"Preparing SDK source {source.name} ({src_idx}/{total_sources})...",
                }
            )
        # Reclaim extracted .xip / archive staging directory immediately after each source!
        with tempfile.TemporaryDirectory(prefix="xlp_extra_sdk_") as td:
            label, candidates = _collect_sdk_candidates_from_source(
                source,
                Path(td),
                platforms=platforms,
                log=(
                    (lambda m, i=src_idx: progress_callback(
                        {
                            "event": "progress",
                            "phase": "resolve_extra_sdk",
                            "step": i,
                            "total": total_sources,
                            "message": m,
                        }
                    ))
                    if progress_callback is not None
                    else None
                ),
            )
            extra_sources_labels.append(f"{label} ({source.name})")

            if not candidates:
                skipped_items.append({"source": str(source), "reason": "No matching platforms selected"})
                continue

            for pname, sdk_dir, src_pinfo, src_pver in candidates:
                dst_plat = patched_xcode / "Contents/Developer/Platforms" / pname
                if not dst_plat.is_dir():
                    skipped_items.append(
                        {"platform": pname, "source": str(source), "reason": f"Base Xcode lacks {pname}"}
                    )
                    continue

                ver = _detect_sdk_version(sdk_dir)
                prefix = _sdk_prefix(pname)
                existing_path = dst_plat / "Developer/SDKs" / f"{prefix}{ver}.sdk"
                existing_unversioned = dst_plat / "Developer/SDKs" / f"{prefix}.sdk"
                unversioned_same = (
                    existing_unversioned.is_dir()
                    and not existing_unversioned.is_symlink()
                    and _detect_sdk_version(existing_unversioned) == ver
                )
                if (existing_path.exists() or unversioned_same) and not overwrite:
                    if skip_existing:
                        skipped_items.append(
                            {
                                "platform": pname,
                                "version": ver,
                                "source": label,
                                "reason": f"{prefix}{ver}.sdk already installed",
                            }
                        )
                        continue
                    raise XLPError(
                        f"SDK {prefix}{ver}.sdk already exists in {pname} (pass --force to overwrite)"
                    )

                if progress_callback is not None:
                    progress_callback(
                        {
                            "event": "progress",
                            "phase": "add_sdk",
                            "step": src_idx,
                            "total": total_sources,
                            "platform": pname,
                            "message": f"Installing {prefix}{ver}.sdk from {label}...",
                        }
                    )

                item = install_sdk_into_platform(
                    patched_xcode=patched_xcode,
                    src_sdk_dir=sdk_dir,
                    platform_name=pname,
                    source_label=label,
                    set_as_default=set_default,
                    overwrite=overwrite,
                    src_pinfo=src_pinfo,
                    src_pver=src_pver,
                )
                installed_items.append(item)
                manifest_records[(pname, item.version)] = {
                    "version": item.version,
                    "product_build": item.product_build,
                    "source": label,
                }

    manifest_path = _sync_manifest_sdks(
        patched_xcode,
        extra_records=manifest_records,
        extra_sources_added=extra_sources_labels,
    )

    if progress_callback is not None:
        progress_callback(
            {
                "event": "complete",
                "phase": "complete",
                "step": total_sources,
                "total": total_sources,
                "message": f"Added {len(installed_items)} SDK(s) ({len(skipped_items)} skipped).",
            }
        )

    return SDKOperationSummary(
        xcode_path=patched_xcode,
        installed=installed_items,
        skipped=skipped_items,
        manifest_path=manifest_path,
    )


def _match_installed_sdk(sdks: list[InstalledSDKInfo], selector: str) -> InstalledSDKInfo | None:
    cleaned = selector.strip().lower()
    for s in sdks:
        if (
            s.version.lower() == cleaned
            or s.canonical_name.lower() == cleaned
            or s.directory_name.lower() == cleaned
            or s.directory_name.lower().removesuffix(".sdk") == cleaned
        ):
            return s
    return None


def set_default_sdk(
    *,
    patched_xcode: Path,
    version: str,
    platforms: tuple[str, ...] = ALL_PLATFORMS,
) -> list[InstalledSDKInfo]:
    """Switch the canonical unversioned `<Platform>.sdk` symlink to another installed SDK version."""
    if not (patched_xcode / "Contents/Developer/Platforms").is_dir():
        raise XLPError(f"Invalid Xcode bundle: {patched_xcode}")

    idx = _load_manifest_sdk_index(patched_xcode)
    updated: list[InstalledSDKInfo] = []

    for pname in platforms:
        dst_plat = patched_xcode / "Contents/Developer/Platforms" / pname
        dst_sdks_dir = dst_plat / "Developer/SDKs"
        if not dst_sdks_dir.is_dir():
            continue
        sdks = list_platform_sdks(patched_xcode, pname, manifest_index=idx)
        match = _match_installed_sdk(sdks, version)
        if match is None:
            continue

        _normalize_platform_sdk_dirs(dst_sdks_dir, pname)
        prefix = _sdk_prefix(pname)
        target_dir_name = f"{prefix}{match.version}.sdk" if match.version else match.directory_name
        _set_canonical_sdk_symlink(dst_sdks_dir, pname, target_dir_name)
        _apply_platform_metadata(
            dst_plat=dst_plat,
            platform_name=pname,
            default_sdk_version=match.version,
            default_product_build=match.product_build,
            multi_sdk=len(sdks) > 1,
        )
        updated.append(
            InstalledSDKInfo(
                platform_name=pname,
                directory_name=target_dir_name,
                version=match.version,
                canonical_name=match.canonical_name,
                product_build=match.product_build,
                is_default=True,
                source=match.source,
            )
        )

    if not updated:
        raise XLPError(f"No installed SDK matching '{version}' found in {patched_xcode}")

    _sync_manifest_sdks(patched_xcode)
    return updated


def remove_sdk_from_xcode(
    *,
    patched_xcode: Path,
    version: str,
    platforms: tuple[str, ...] = ALL_PLATFORMS,
) -> list[InstalledSDKInfo]:
    """Remove an installed SDK version from one or more platforms while keeping at least one SDK."""
    if not (patched_xcode / "Contents/Developer/Platforms").is_dir():
        raise XLPError(f"Invalid Xcode bundle: {patched_xcode}")

    idx = _load_manifest_sdk_index(patched_xcode)
    removed: list[InstalledSDKInfo] = []
    removed_keys: set[tuple[str, str]] = set()

    for pname in platforms:
        dst_plat = patched_xcode / "Contents/Developer/Platforms" / pname
        dst_sdks_dir = dst_plat / "Developer/SDKs"
        if not dst_sdks_dir.is_dir():
            continue
        sdks = list_platform_sdks(patched_xcode, pname, manifest_index=idx)
        match = _match_installed_sdk(sdks, version)
        if match is None:
            continue
        if len(sdks) <= 1:
            raise XLPError(
                f"Cannot remove {match.directory_name} from {pname}: it is the only installed SDK."
            )

        _normalize_platform_sdk_dirs(dst_sdks_dir, pname)
        prefix = _sdk_prefix(pname)
        match_dir_name = f"{prefix}{match.version}.sdk" if match.version else match.directory_name
        remove_path(dst_sdks_dir / match_dir_name)
        removed.append(match)
        removed_keys.add((pname, match.version))

        remaining = [s for s in sdks if s.version != match.version]
        new_default = next((s for s in remaining if s.is_default), remaining[-1])
        new_default_dir = f"{prefix}{new_default.version}.sdk" if new_default.version else new_default.directory_name
        _set_canonical_sdk_symlink(dst_sdks_dir, pname, new_default_dir)
        _apply_platform_metadata(
            dst_plat=dst_plat,
            platform_name=pname,
            default_sdk_version=new_default.version,
            default_product_build=new_default.product_build,
            multi_sdk=len(remaining) > 1,
        )

    if not removed:
        raise XLPError(f"No installed SDK matching '{version}' found in {patched_xcode}")

    _sync_manifest_sdks(patched_xcode, removed_keys=removed_keys)
    return removed
