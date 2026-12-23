# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""End-to-end APFS CoW Xcode patcher orchestrator (`xlp patch`)."""

from __future__ import annotations

import json
import platform
import re
import sys
import tempfile
from collections.abc import Callable
from contextlib import ExitStack
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from .sdk import (
    ALL_PLATFORMS,
    InstalledSDKInfo,
    PlatformTransplantResult,
    add_sdks_to_xcode,
    list_all_installed_sdks,
    set_default_sdk,
    transplant_platform_sdk,
)
from .toolchain import (
    HybridToolchainResult,
    overlay_hybrid_toolchain,
    preserve_base_toolchain,
    resolve_swift_source,
)
from .util import XLPError, clone_tree, lipo_archs, read_plist, resolve_xcode_source, write_plist

_BETA_BUILD_RE = re.compile(r"^\d+[A-Z]5\d{3}[a-z]?$")
_PRERELEASE_NAME_RE = re.compile(r"(?:^|[-_\s])(beta|rc|seed|release[-_\s]?candidate)(?:$|[-_\s.\d])", re.IGNORECASE)


def is_prerelease_xcode(
    source_path: Path,
    resolved_app: Path,
    target_info: dict[str, Any],
    target_ver: dict[str, Any],
) -> bool:
    """Detect whether a target Xcode bundle or archive is a beta/RC pre-release."""
    for name in (
        source_path.stem,
        resolved_app.stem,
        str(target_info.get("CFBundleName", "")),
        str(target_info.get("CFBundleDisplayName", "")),
    ):
        if name and _PRERELEASE_NAME_RE.search(name):
            return True
    build = str(target_ver.get("ProductBuildVersion") or target_info.get("DTXcodeBuild") or "")
    return bool(_BETA_BUILD_RE.match(build))


def _log(msg: str) -> None:
    print(f"[xlp] {msg}", file=sys.stderr, flush=True)


def patch_xcode_bundle_version(
    *,
    output_xcode: Path,
    target_version: str,
    spoof_dt_xcode: tuple[str, str] | None = None,
) -> bool:
    """Update reported Xcode version while preserving base ProductBuildVersion for MetalToolchain.

    Live verification on macOS shows `xcodebuild -version` reads `CFBundleShortVersionString`
    from `Contents/Info.plist` and `ProductBuildVersion` from `Contents/version.plist`, while
    `DVTDownloads` uses `Contents/version.plist` `ProductBuildVersion` to look up the installed
    base MetalToolchain MobileAsset. Keeping `ProductBuildVersion` at the base build keeps
    Metal shader compilation working while updating Xcode's displayed version.
    """
    if not target_version:
        return False

    info_path = output_xcode / "Contents/Info.plist"
    if info_path.exists():
        info = read_plist(info_path)
        info["CFBundleShortVersionString"] = target_version
        if spoof_dt_xcode is not None:
            info["DTXcode"] = spoof_dt_xcode[0]
            info["DTXcodeBuild"] = spoof_dt_xcode[1]
        write_plist(info_path, info)

    ver_path = output_xcode / "Contents/version.plist"
    if ver_path.exists():
        ver = read_plist(ver_path)
        ver["CFBundleShortVersionString"] = target_version
        # Preserve `ProductBuildVersion` so MetalToolchain MobileAsset matching stays intact.
        write_plist(ver_path, ver)

    return True


@dataclass(frozen=True)
class PatchSummary:
    output_xcode: Path
    base_version: str
    target_version: str
    platforms: list[PlatformTransplantResult]
    toolchain: HybridToolchainResult
    spoof_dt_xcode: tuple[str, str] | None
    manifest_path: Path
    bundle_version_patched: bool = False
    base_toolchain_identifier: str | None = None
    extra_sdks_installed: int = 0
    installed_sdks_by_platform: dict[str, list[InstalledSDKInfo]] = field(default_factory=dict)


def build_patched_xcode(
    *,
    base_xcode: Path,
    target_xcode: Path,
    swift_source: Path,
    output_xcode: Path,
    platforms: tuple[str, ...] = ALL_PLATFORMS,
    extra_sdk_sources: tuple[Path, ...] = (),
    keep_base_sdks: bool = True,
    default_sdk_version: str | None = None,
    keep_base_toolchain: bool = False,
    spoof_xcode_metadata: bool = False,
    patch_bundle_version: bool = True,
    install_macro_adapter: bool = True,
    force: bool = False,
    host_arch: str | None = None,
    progress_callback: Callable[[dict[str, Any]], None] | None = None,
) -> PatchSummary:
    """Create a non-destructive APFS CoW-cloned Xcode with newer/stacked SDKs & hybrid toolchain."""
    arch = host_arch or platform.machine()
    current_phase = "validate"

    def _emit(phase: str, step: int, total: int, message: str, **extra: Any) -> None:
        nonlocal current_phase
        current_phase = phase
        if progress_callback is not None:
            payload: dict[str, Any] = {
                "event": "progress",
                "phase": phase,
                "step": step,
                "total": total,
                "message": message,
            }
            payload.update(extra)
            progress_callback(payload)
        else:
            _log(message)

    try:
        base_bin = base_xcode / "Contents/MacOS/Xcode"
        if not base_bin.exists():
            raise XLPError(f"Invalid base Xcode bundle: {base_xcode}")
        if arch not in lipo_archs(base_bin):
            raise XLPError(f"Base Xcode {base_xcode} does not support host arch {arch}")

        base_info = read_plist(base_xcode / "Contents/Info.plist")
        base_ver_path = base_xcode / "Contents/version.plist"
        base_ver_plist = read_plist(base_ver_path) if base_ver_path.exists() else {}
        base_version_str = str(base_info.get("CFBundleShortVersionString", ""))
        base_build_str = str(base_ver_plist.get("ProductBuildVersion") or base_info.get("DTXcodeBuild", ""))

        extra_count = len(extra_sdk_sources)
        base_toolchain_id: str | None = None
        skipped_platforms: list[str] = []

        # Primary target staging lives in its own ExitStack so any expanded .xip is
        # reclaimed before extra SDK .xip sources are extracted.
        with ExitStack() as stack:
            stage_dir: Path | None = None

            def _stage() -> Path:
                nonlocal stage_dir
                if stage_dir is None:
                    stage_dir = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="xlp_stage_")))
                return stage_dir

            estimated_total = len(platforms) + extra_count + 4
            _emit("resolve_target", 1, estimated_total, f"Preparing target Xcode {target_xcode.name}...")
            resolved_target = (
                resolve_xcode_source(
                    target_xcode,
                    _stage(),
                    log=lambda m: _emit("resolve_target", 1, estimated_total, m),
                )
                if target_xcode.is_file()
                else resolve_xcode_source(target_xcode, Path(), log=_log)
            )

            target_info = read_plist(resolved_target / "Contents/Info.plist")
            target_ver_path = resolved_target / "Contents/version.plist"
            target_ver = read_plist(target_ver_path) if target_ver_path.exists() else {}
            target_version_str = str(target_info.get("CFBundleShortVersionString", ""))
            target_build_str = str(target_ver.get("ProductBuildVersion") or target_info.get("DTXcodeBuild", ""))
            target_prerelease = is_prerelease_xcode(target_xcode, resolved_target, target_info, target_ver)

            spoof_pair: tuple[str, str] | None = None
            if spoof_xcode_metadata:
                dt_xcode = str(target_info.get("DTXcode", ""))
                dt_build = target_build_str
                if not dt_xcode or not dt_build:
                    raise XLPError("Could not read DTXcode / ProductBuildVersion from target Xcode")
                spoof_pair = (dt_xcode, dt_build)

            matching_platforms: list[str] = []
            for pname in platforms:
                has_target = (resolved_target / "Contents/Developer/Platforms" / pname).is_dir()
                has_base = (base_xcode / "Contents/Developer/Platforms" / pname).is_dir()
                if has_target and has_base:
                    matching_platforms.append(pname)
                elif has_target and not has_base:
                    skipped_platforms.append(pname)

            if not matching_platforms:
                raise XLPError("No matching platforms were found between base and target Xcode.")

            total_steps = len(matching_platforms) + extra_count + 4

            # 1. APFS CoW clone of base Xcode (never mutates /Applications/Xcode.app!).
            _emit("clone_base", 2, total_steps, f"Cloning {base_xcode} -> {output_xcode}...")
            clone_tree(base_xcode, output_xcode, overwrite=force)

            # Optional: preserve base Xcode's original toolchain side-by-side before overlaying.
            if keep_base_toolchain:
                toolchains_dir = output_xcode / "Contents/Developer/Toolchains"
                _, base_toolchain_id = preserve_base_toolchain(
                    base_toolchain=toolchains_dir / "XcodeDefault.xctoolchain",
                    toolchains_dir=toolchains_dir,
                    base_version=base_version_str or "base",
                )

            # 2. Transplant primary target SDKs (preserving base SDKs by default), patch TBDs, install macro adapter.
            plat_results: list[PlatformTransplantResult] = []
            for idx, pname in enumerate(matching_platforms, start=1):
                _emit(
                    "transplant_sdk",
                    2 + idx,
                    total_steps,
                    f"Transplanting {pname}...",
                    platform=pname,
                )
                res = transplant_platform_sdk(
                    patched_xcode=output_xcode,
                    target_xcode=resolved_target,
                    platform_name=pname,
                    spoof_dt_xcode=spoof_pair,
                    install_macro_adapter=install_macro_adapter,
                    host_arch=arch,
                    keep_base_sdks=keep_base_sdks,
                )
                plat_results.append(res)

            # 3. Overlay hybrid compiler-only Swift toolchain onto cloned XcodeDefault.xctoolchain.
            tc_step = 2 + len(matching_platforms) + 1
            _emit(
                "overlay_toolchain",
                tc_step,
                total_steps,
                f"Overlaying hybrid {arch} Swift toolchain from {swift_source.name}...",
            )
            swift_root = (
                resolve_swift_source(swift_source, _stage())
                if swift_source.is_file()
                else resolve_swift_source(swift_source, Path())
            )
            tc_res = overlay_hybrid_toolchain(
                base_toolchain=output_xcode / "Contents/Developer/Toolchains/XcodeDefault.xctoolchain",
                swift_toolchain=swift_root,
                target_toolchain=resolved_target / "Contents/Developer/Toolchains/XcodeDefault.xctoolchain",
                output_toolchain=output_xcode / "Contents/Developer/Toolchains/XcodeDefault.xctoolchain",
                host_arch=arch,
                standalone_identifier=None,
            )

        # Write initial manifest before extra SDK stacking so base/target source tags are preserved.
        manifest_path = output_xcode / "Contents/xlp-manifest.json"
        initial_manifest: dict[str, Any] = {
            "mode": "sdk-and-toolchain-patch",
            "host_arch": arch,
            "base_xcode": str(base_xcode),
            "base_version": base_version_str,
            "base_build": base_build_str,
            "target_xcode": str(target_xcode),
            "target_version": target_version_str,
            "target_build": target_ver.get("ProductBuildVersion"),
            "target_prerelease": target_prerelease,
            "swift_version": tc_res.swift_version,
            "spoof_dt_xcode": list(spoof_pair) if spoof_pair else None,
            "bundle_version_patched": False,
            "keep_base_sdks": keep_base_sdks,
            "base_toolchain_identifier": base_toolchain_id,
            "extra_sources": [],
            "skipped_platforms": skipped_platforms,
            "platforms": [
                {
                    "name": r.platform_name,
                    "sdk_version": r.sdk_version,
                    "product_build": r.product_build,
                    "minimum_sdk_version": r.minimum_sdk_version,
                    "tbd_scanned": r.tbd_result.files_scanned,
                    "tbd_patched": r.tbd_result.files_patched,
                    "tbd_entries_removed": r.tbd_result.entries_removed,
                    "macro_adapter_installed": r.plugin_server_installed,
                    "sdks": [s.to_dict() for s in r.installed_sdks],
                }
                for r in plat_results
            ],
        }
        manifest_path.write_text(json.dumps(initial_manifest, indent=2) + "\n", encoding="utf-8")

        # 4. Stack any extra SDK sources sequentially (primary target wins on exact version collisions).
        extra_installed_count = 0
        if extra_sdk_sources:
            base_extra_step = 2 + len(matching_platforms) + 1
            for extra_idx, extra_src in enumerate(extra_sdk_sources, start=1):
                step_num = base_extra_step + extra_idx
                _emit(
                    "add_extra_sdk",
                    step_num,
                    total_steps,
                    f"Stacking extra SDKs from {extra_src.name} ({extra_idx}/{extra_count})...",
                )
                add_summary = add_sdks_to_xcode(
                    patched_xcode=output_xcode,
                    sources=[extra_src],
                    platforms=tuple(matching_platforms),
                    set_default=False,
                    overwrite=False,
                    skip_existing=True,
                    progress_callback=(
                        (
                            lambda ev, s=step_num: (
                                _emit(
                                    "add_extra_sdk",
                                    s,
                                    total_steps,
                                    str(ev.get("message", "")),
                                    **({"platform": ev["platform"]} if ev.get("platform") else {}),
                                )
                                if ev.get("event") == "progress"
                                else None
                            )
                        )
                        if progress_callback is not None
                        else None
                    ),
                )
                extra_installed_count += len(add_summary.installed)

        # 5. Optional explicit default SDK override across matching platforms.
        if default_sdk_version:
            set_default_sdk(
                patched_xcode=output_xcode,
                version=default_sdk_version,
                platforms=tuple(matching_platforms),
            )

        # 6. Safely update reported Xcode version (preserving base ProductBuildVersion for MetalToolchain).
        bundle_ver_patched = False
        if patch_bundle_version and target_version_str:
            bundle_ver_patched = patch_xcode_bundle_version(
                output_xcode=output_xcode,
                target_version=target_version_str,
                spoof_dt_xcode=spoof_pair,
            )

        # 7. Finalize manifest with bundle_version_patched and up-to-date SDK inventory.
        _emit("write_manifest", total_steps, total_steps, f"Writing manifest to {output_xcode.name}...")
        final_manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        final_manifest["bundle_version_patched"] = bundle_ver_patched
        manifest_path.write_text(json.dumps(final_manifest, indent=2) + "\n", encoding="utf-8")

        all_sdks = list_all_installed_sdks(output_xcode, platforms=tuple(matching_platforms))
        total_installed_sdks = sum(len(v) for v in all_sdks.values())

        if progress_callback is not None:
            progress_callback(
                {
                    "event": "complete",
                    "phase": "complete",
                    "step": total_steps,
                    "total": total_steps,
                    "output_xcode": str(output_xcode),
                    "manifest_path": str(manifest_path),
                    "base_version": base_version_str,
                    "target_version": target_version_str,
                    "swift_version": tc_res.swift_version,
                    "bundle_version_patched": bundle_ver_patched,
                    "installed_sdk_count": total_installed_sdks,
                }
            )

        return PatchSummary(
            output_xcode=output_xcode,
            base_version=base_version_str,
            target_version=target_version_str,
            platforms=plat_results,
            toolchain=tc_res,
            spoof_dt_xcode=spoof_pair,
            manifest_path=manifest_path,
            bundle_version_patched=bundle_ver_patched,
            base_toolchain_identifier=base_toolchain_id,
            extra_sdks_installed=extra_installed_count,
            installed_sdks_by_platform=all_sdks,
        )
    except XLPError as exc:
        if progress_callback is not None:
            progress_callback(
                {
                    "event": "error",
                    "phase": current_phase,
                    "message": str(exc),
                }
            )
        raise
