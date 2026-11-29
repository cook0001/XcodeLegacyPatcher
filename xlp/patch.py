"""End-to-end APFS CoW Xcode patcher orchestrator (`xlp patch`)."""

from __future__ import annotations

import json
import platform
import re
import sys
import tempfile
from collections.abc import Callable
from contextlib import ExitStack
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .sdk import ALL_PLATFORMS, PlatformTransplantResult, transplant_platform_sdk
from .toolchain import HybridToolchainResult, overlay_hybrid_toolchain, resolve_swift_source
from .util import XLPError, clone_tree, lipo_archs, read_plist, resolve_xcode_source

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


@dataclass(frozen=True)
class PatchSummary:
    output_xcode: Path
    base_version: str
    target_version: str
    platforms: list[PlatformTransplantResult]
    toolchain: HybridToolchainResult
    spoof_dt_xcode: tuple[str, str] | None
    manifest_path: Path


def build_patched_xcode(
    *,
    base_xcode: Path,
    target_xcode: Path,
    swift_source: Path,
    output_xcode: Path,
    platforms: tuple[str, ...] = ALL_PLATFORMS,
    spoof_xcode_metadata: bool = False,
    install_macro_adapter: bool = True,
    force: bool = False,
    host_arch: str | None = None,
    progress_callback: Callable[[dict[str, Any]], None] | None = None,
) -> PatchSummary:
    """Create a non-destructive APFS CoW-cloned Xcode with newer SDKs & hybrid x86_64 toolchain."""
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

        with ExitStack() as stack:
            stage_dir: Path | None = None

            def _stage() -> Path:
                nonlocal stage_dir
                if stage_dir is None:
                    stage_dir = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="xlp_stage_")))
                return stage_dir

            # Steps: resolve(1) + clone(1) + N matching platforms + toolchain(1) + manifest(1).
            # Recomputed precisely once target platforms are known.
            estimated_total = len(platforms) + 4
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

            target_info_path = resolved_target / "Contents/Info.plist"
            base_info = read_plist(base_xcode / "Contents/Info.plist")
            target_info = read_plist(target_info_path)
            target_ver_path = resolved_target / "Contents/version.plist"
            target_ver = read_plist(target_ver_path) if target_ver_path.exists() else {}

            spoof_pair: tuple[str, str] | None = None
            if spoof_xcode_metadata:
                dt_xcode = str(target_info.get("DTXcode", ""))
                dt_build = str(target_ver.get("ProductBuildVersion") or target_info.get("DTXcodeBuild", ""))
                if not dt_xcode or not dt_build:
                    raise XLPError("Could not read DTXcode / ProductBuildVersion from target Xcode")
                spoof_pair = (dt_xcode, dt_build)

            matching_platforms = [
                pname
                for pname in platforms
                if (resolved_target / "Contents/Developer/Platforms" / pname).is_dir()
                and (base_xcode / "Contents/Developer/Platforms" / pname).is_dir()
            ]
            if not matching_platforms:
                raise XLPError("No matching platforms were found between base and target Xcode.")

            total_steps = len(matching_platforms) + 4

            # 1. APFS CoW clone of base Xcode (never mutates /Applications/Xcode.app!).
            _emit("clone_base", 2, total_steps, f"Cloning {base_xcode} -> {output_xcode}...")
            clone_tree(base_xcode, output_xcode, overwrite=force)

            # 2. Transplant requested platform SDKs, patch TBDs/SDKSettings, install native macro adapter.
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
                )
                plat_results.append(res)

            # 3. Overlay hybrid compiler-only Swift 6.4.x toolchain onto cloned XcodeDefault.xctoolchain.
            _emit(
                "overlay_toolchain",
                total_steps - 1,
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

        # 4. Write reproducible manifest inside cloned bundle (Contents/MacOS/Xcode untouched!).
        _emit("write_manifest", total_steps, total_steps, f"Writing manifest to {output_xcode.name}...")
        target_prerelease = is_prerelease_xcode(target_xcode, resolved_target, target_info, target_ver)
        manifest: dict[str, Any] = {
            "mode": "sdk-and-toolchain-patch",
            "host_arch": arch,
            "base_xcode": str(base_xcode),
            "base_version": base_info.get("CFBundleShortVersionString"),
            "target_xcode": str(target_xcode),
            "target_version": target_info.get("CFBundleShortVersionString"),
            "target_build": target_ver.get("ProductBuildVersion"),
            "target_prerelease": target_prerelease,
            "swift_version": tc_res.swift_version,
            "spoof_dt_xcode": list(spoof_pair) if spoof_pair else None,
            "platforms": [
                {
                    "name": r.platform_name,
                    "sdk_version": r.sdk_version,
                    "product_build": r.product_build,
                    "tbd_scanned": r.tbd_result.files_scanned,
                    "tbd_patched": r.tbd_result.files_patched,
                    "tbd_entries_removed": r.tbd_result.entries_removed,
                    "macro_adapter_installed": r.plugin_server_installed,
                }
                for r in plat_results
            ],
        }
        manifest_path = output_xcode / "Contents/xlp-manifest.json"
        manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

        if progress_callback is not None:
            progress_callback(
                {
                    "event": "complete",
                    "phase": "complete",
                    "step": total_steps,
                    "total": total_steps,
                    "output_xcode": str(output_xcode),
                    "manifest_path": str(manifest_path),
                    "base_version": str(base_info.get("CFBundleShortVersionString", "")),
                    "target_version": str(target_info.get("CFBundleShortVersionString", "")),
                    "swift_version": tc_res.swift_version,
                }
            )

        return PatchSummary(
            output_xcode=output_xcode,
            base_version=str(base_info.get("CFBundleShortVersionString", "")),
            target_version=str(target_info.get("CFBundleShortVersionString", "")),
            platforms=plat_results,
            toolchain=tc_res,
            spoof_dt_xcode=spoof_pair,
            manifest_path=manifest_path,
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
