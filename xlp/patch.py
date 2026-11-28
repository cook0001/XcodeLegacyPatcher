"""End-to-end APFS CoW Xcode patcher orchestrator (`xlp patch`)."""

from __future__ import annotations

import json
import platform
import sys
import tempfile
from contextlib import ExitStack
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .sdk import ALL_PLATFORMS, PlatformTransplantResult, transplant_platform_sdk
from .toolchain import HybridToolchainResult, overlay_hybrid_toolchain, resolve_swift_source
from .util import XLPError, clone_tree, lipo_archs, read_plist, resolve_xcode_source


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
) -> PatchSummary:
    """Create a non-destructive APFS CoW-cloned Xcode with newer SDKs & hybrid x86_64 toolchain."""
    arch = host_arch or platform.machine()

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

        resolved_target = (
            resolve_xcode_source(target_xcode, _stage(), log=_log)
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

        # 1. APFS CoW clone of base Xcode (never mutates /Applications/Xcode.app!).
        _log(f"Cloning {base_xcode} -> {output_xcode}...")
        clone_tree(base_xcode, output_xcode, overwrite=force)

        # 2. Transplant requested platform SDKs, patch TBDs/SDKSettings, install native macro adapter.
        plat_results: list[PlatformTransplantResult] = []
        for pname in platforms:
            if not (resolved_target / "Contents/Developer/Platforms" / pname).is_dir():
                continue
            if not (output_xcode / "Contents/Developer/Platforms" / pname).is_dir():
                continue
            _log(f"Transplanting {pname}...")
            res = transplant_platform_sdk(
                patched_xcode=output_xcode,
                target_xcode=resolved_target,
                platform_name=pname,
                spoof_dt_xcode=spoof_pair,
                install_macro_adapter=install_macro_adapter,
                host_arch=arch,
            )
            plat_results.append(res)

        if not plat_results:
            raise XLPError("No matching platforms were transplanted.")

        # 3. Overlay hybrid compiler-only Swift 6.4.x toolchain onto cloned XcodeDefault.xctoolchain.
        _log(f"Overlaying hybrid {arch} Swift toolchain from {swift_source}...")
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
    manifest: dict[str, Any] = {
        "mode": "sdk-and-toolchain-patch",
        "host_arch": arch,
        "base_xcode": str(base_xcode),
        "base_version": base_info.get("CFBundleShortVersionString"),
        "target_xcode": str(target_xcode),
        "target_version": target_info.get("CFBundleShortVersionString"),
        "target_build": target_ver.get("ProductBuildVersion"),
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

    return PatchSummary(
        output_xcode=output_xcode,
        base_version=str(base_info.get("CFBundleShortVersionString", "")),
        target_version=str(target_info.get("CFBundleShortVersionString", "")),
        platforms=plat_results,
        toolchain=tc_res,
        spoof_dt_xcode=spoof_pair,
        manifest_path=manifest_path,
    )
