# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Safe device support (CandidateDDIs + universal MobileDevice.pkg) extraction & staging.

CRITICAL INVARIANT (verified on Xcode 27.2):
  Xcode 27.2's XcodeSystemResources.pkg bundles BOTH:
    - Device-side ARM64 cryptex DDIs (/Library/Developer/CoreDevice/CandidateDDIs/*_DDI.dmg)
    - Host-side /Library/Developer/PrivateFrameworks/{CoreDevice,CoreDeviceUtilities,
      CoreSimulator,ROCKit}.framework which are arm64e-ONLY!

  Installing Xcode 27.2's XcodeSystemResources.pkg directly on an x86_64 Mac will overwrite
  Intel's universal CoreDevice.framework and CoreSimulator.framework and break devicectl
  and Simulator completely. This module extracts ONLY safe components and verifies host
  architectures before any installation.
"""

from __future__ import annotations

import platform
import sys
import tempfile
from contextlib import ExitStack
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .util import XLPError, clone_tree, lipo_archs, read_plist, resolve_xcode_source, run_cmd


@dataclass(frozen=True)
class DeviceSupportPlan:
    ddi_files: list[str]
    ddi_versions: dict[str, dict[str, Any]]
    mobiledevice_pkg_safe_for_host: bool
    mobiledevice_archs: dict[str, list[str]]
    blocked_host_frameworks: dict[str, list[str]]
    staged_dir: Path


def stage_device_support(
    *,
    target_xcode: Path,
    stage_dir: Path,
    host_arch: str | None = None,
) -> DeviceSupportPlan:
    """Safely extract DDIs and audit MobileDevice.pkg from `target_xcode` into `stage_dir`."""
    arch = host_arch or platform.machine()
    with ExitStack() as stack:
        xip_stage = (
            Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="xlp_xip_")))
            if target_xcode.is_file()
            else Path()
        )
        resolved_target = resolve_xcode_source(
            target_xcode,
            xip_stage,
            log=lambda msg: print(f"[xlp] {msg}", file=sys.stderr, flush=True),
        )
        pkgs_dir = resolved_target / "Contents/Resources/Packages"
        xsr_pkg = pkgs_dir / "XcodeSystemResources.pkg"
        md_pkg = pkgs_dir / "MobileDevice.pkg"
        if not xsr_pkg.exists():
            raise XLPError(f"Missing XcodeSystemResources.pkg in {pkgs_dir}")

        stage_dir.mkdir(parents=True, exist_ok=True)
        staged_ddis = stage_dir / "CandidateDDIs"

        ddi_versions: dict[str, dict[str, Any]] = {}
        blocked_frameworks: dict[str, list[str]] = {}
        ddi_files: list[str] = []

        with tempfile.TemporaryDirectory(prefix="xlp_xsr_") as td:
            exp = Path(td) / "xsr"
            run_cmd(["/usr/sbin/pkgutil", "--expand-full", str(xsr_pkg), str(exp)])
            payload = exp / "Payload"

            # 1. Extract device-side CandidateDDIs (ARM64 cryptex images, architecture-independent on host).
            src_ddis = payload / "Library/Developer/CoreDevice/CandidateDDIs"
            if not src_ddis.is_dir():
                raise XLPError(f"No CandidateDDIs found inside {xsr_pkg}")
            clone_tree(src_ddis, staged_ddis, overwrite=True)

            for item in sorted(staged_ddis.rglob("*")):
                if item.is_file():
                    rel = str(item.relative_to(staged_ddis))
                    ddi_files.append(rel)
                    if item.name == "version.plist":
                        data = read_plist(item)
                        plat = str(data.get("Platform", item.parent.name))
                        ddi_versions[plat] = {
                            "ProductBuildVersion": data.get("ProductBuildVersion"),
                            "BuildVersion": data.get("BuildVersion"),
                        }

            # 2. Audit host PrivateFrameworks inside XcodeSystemResources.pkg to report what is blocked.
            src_priv = payload / "Library/Developer/PrivateFrameworks"
            if src_priv.is_dir():
                for fw in sorted(src_priv.glob("*.framework")):
                    bin_path = fw / fw.stem
                    archs = lipo_archs(bin_path)
                    if arch not in archs:
                        blocked_frameworks[fw.name] = archs

        # 3. Audit MobileDevice.pkg host binary architectures.
        md_archs: dict[str, list[str]] = {}
        md_safe = False
        if md_pkg.exists():
            with tempfile.TemporaryDirectory(prefix="xlp_md_") as td:
                exp_md = Path(td) / "md"
                run_cmd(["/usr/sbin/pkgutil", "--expand-full", str(md_pkg), str(exp_md)])
                md_payload = exp_md / "Payload"
                check_bins = (
                    "System/Library/PrivateFrameworks/Mercury.framework/Mercury",
                    "System/Library/PrivateFrameworks/RemotePairing.framework/RemotePairing",
                    "System/Library/PrivateFrameworks/CryptexKitHost.framework/CryptexKitHost",
                    "System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice",
                )
                for rel in check_bins:
                    p = md_payload / rel
                    if p.exists():
                        md_archs[p.name] = lipo_archs(p)
                md_safe = bool(md_archs) and all(arch in a for a in md_archs.values())
                if md_safe:
                    clone_tree(md_pkg, stage_dir / "MobileDevice.pkg", overwrite=True)

    return DeviceSupportPlan(
        ddi_files=ddi_files,
        ddi_versions=ddi_versions,
        mobiledevice_pkg_safe_for_host=md_safe,
        mobiledevice_archs=md_archs,
        blocked_host_frameworks=blocked_frameworks,
        staged_dir=stage_dir,
    )


def format_install_instructions(plan: DeviceSupportPlan) -> str:
    """Generate explicit, reversible sudo commands to install staged DDIs & MobileDevice.pkg."""
    lines = [
        f"Staged safe device support artifacts in: {plan.staged_dir}",
        "",
        "CandidateDDIs extracted (device-side ARM64 cryptex images):",
    ]
    for plat, meta in sorted(plan.ddi_versions.items()):
        lines.append(f"  - {plat}: ProductBuildVersion={meta.get('ProductBuildVersion')} (Build {meta.get('BuildVersion')})")

    if plan.blocked_host_frameworks:
        lines.append("")
        lines.append("SKIPPED incompatible host PrivateFrameworks (arm64e-only; would break Intel CoreDevice/Simulator):")
        for fw, archs in sorted(plan.blocked_host_frameworks.items()):
            lines.append(f"  - {fw}: {', '.join(archs)}")

    lines.append("")
    lines.append("To install DDIs into /Library/Developer/CoreDevice/CandidateDDIs (with backup):")
    lines.append("  sudo cp -a /Library/Developer/CoreDevice/CandidateDDIs /Library/Developer/CoreDevice/CandidateDDIs.xlp-backup")
    lines.append(f"  sudo cp -R \"{plan.staged_dir}/CandidateDDIs/\"* /Library/Developer/CoreDevice/CandidateDDIs/")

    if plan.mobiledevice_pkg_safe_for_host:
        arch_summary = ", ".join(
            f"{k}={'/'.join(v)}" for k, v in plan.mobiledevice_archs.items()
        )
        lines.append("")
        lines.append(
            f"MobileDevice.pkg verified compatible with host architecture ({arch_summary})."
        )
        lines.append("Optional install command:")
        lines.append(f"  sudo /usr/sbin/installer -pkg \"{plan.staged_dir}/MobileDevice.pkg\" -target /")

    return "\n".join(lines)
