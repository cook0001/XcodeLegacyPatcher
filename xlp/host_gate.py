# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Same-architecture older-macOS Xcode host-gate patcher (e.g., Apple Silicon on macOS 15/26 or Intel on macOS 14/15)."""

from __future__ import annotations

import json
import sys
import tempfile
from contextlib import ExitStack
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .audit import audit_private_framework_links, inspect_host
from .util import (
    XLPError,
    clone_tree,
    lipo_archs,
    parse_version_tuple,
    read_plist,
    resolve_xcode_source,
    run_cmd,
    vtool_build_info,
    write_plist,
)


# Optional Xcode plugins tightly coupled to newer host OS Apple Intelligence / model APIs
# that frequently crash on older macOS hosts when present.
OPTIONAL_OS_COUPLED_PLUGINS = (
    "IDEIntelligenceAgents.framework",
    "IDEIntelligenceChat.framework",
    "IDEIntelligenceFoundation.framework",
    "IDEIntelligenceMessaging.framework",
    "IDEIntelligenceModelService.framework",
    "IDEIntelligenceProtocol.framework",
    "IDEIntelligenceSemanticSearch.framework",
)


@dataclass(frozen=True)
class HostPatchResult:
    output_xcode: Path
    original_min_os: str
    patched_min_os: str
    macho_minos: str
    missing_required_private_frameworks: list[dict[str, str]]
    quarantined_plugins: list[str]
    resigned: bool


def patch_xcode_host_gate(
    *,
    source_xcode: Path,
    output_xcode: Path,
    target_min_os: str | None = None,
    disable_intelligence_plugins: bool = False,
    resign_adhoc: bool = False,
    force: bool = False,
) -> HostPatchResult:
    """Clone a newer Xcode and lower its host macOS version gate for same-architecture hardware."""
    with ExitStack() as stack:
        xip_stage = (
            Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="xlp_xip_")))
            if source_xcode.is_file()
            else Path()
        )
        resolved_source = resolve_xcode_source(
            source_xcode,
            xip_stage,
            log=lambda msg: print(f"[xlp] {msg}", file=sys.stderr, flush=True),
        )
        xcode_bin = resolved_source / "Contents/MacOS/Xcode"
        if not xcode_bin.exists():
            raise XLPError(f"Not a valid Xcode.app bundle: {resolved_source}")

        host = inspect_host()
        host_arch = host["arch"]
        bin_archs = lipo_archs(xcode_bin)
        if host_arch not in bin_archs:
            raise XLPError(
                f"Architecture mismatch: {resolved_source.name} only contains {bin_archs}, "
                f"which cannot execute natively on this {host_arch} host. "
                f"Use `xlp patch` to transplant its SDKs and pair a hybrid {host_arch} Swift toolchain instead."
            )

        build_info = vtool_build_info(xcode_bin)
        macho_minos = build_info[0].get("minos", "unknown") if build_info else "unknown"
        desired_min_os = target_min_os or host["os_version"]

        if macho_minos != "unknown" and parse_version_tuple(desired_min_os) < parse_version_tuple(macho_minos):
            raise XLPError(
                f"Requested target macOS {desired_min_os} is older than Xcode's compiled Mach-O "
                f"LC_BUILD_VERSION minos ({macho_minos}); dyld will refuse to load this binary."
            )

        link_audit = audit_private_framework_links(resolved_source)

        clone_tree(resolved_source, output_xcode, overwrite=force)

    info_path = output_xcode / "Contents/Info.plist"
    info = read_plist(info_path)
    original_min_os = str(info.get("LSMinimumSystemVersion", ""))
    info["LSMinimumSystemVersion"] = desired_min_os
    if "MinimumSystemVersion" in info:
        info["MinimumSystemVersion"] = desired_min_os
    write_plist(info_path, info)

    # Also lower LSMinimumSystemVersion on bundled helper apps (e.g. Simulator.app, Instruments.app)
    # when their own minos permits it.
    apps_dir = output_xcode / "Contents/Applications"
    if apps_dir.is_dir():
        for app in apps_dir.glob("*.app"):
            app_info_path = app / "Contents/Info.plist"
            if not app_info_path.exists():
                continue
            app_info = read_plist(app_info_path)
            app_min = str(app_info.get("LSMinimumSystemVersion", ""))
            if app_min and parse_version_tuple(app_min) > parse_version_tuple(desired_min_os):
                app_info["LSMinimumSystemVersion"] = desired_min_os
                write_plist(app_info_path, app_info)

    quarantined: list[str] = []
    if disable_intelligence_plugins:
        plugins_dir = output_xcode / "Contents/PlugIns"
        disabled_dir = output_xcode / "Contents/PlugIns.xlp-disabled"
        if plugins_dir.is_dir():
            for p in sorted(plugins_dir.iterdir()):
                if "Intelligence" in p.name:
                    disabled_dir.mkdir(exist_ok=True)
                    p.rename(disabled_dir / p.name)
                    quarantined.append(p.name)

    if resign_adhoc:
        run_cmd(["/usr/bin/codesign", "--force", "--sign", "-", str(output_xcode)])

    manifest: dict[str, Any] = {
        "mode": "host-patch",
        "source_xcode": str(source_xcode),
        "host_arch": host_arch,
        "original_LSMinimumSystemVersion": original_min_os,
        "patched_LSMinimumSystemVersion": desired_min_os,
        "macho_minos": macho_minos,
        "quarantined_plugins": quarantined,
        "resigned_adhoc": resign_adhoc,
        "missing_required_private_frameworks": link_audit["missing_required_private_frameworks"],
    }
    (output_xcode / "Contents/xlp-manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )

    return HostPatchResult(
        output_xcode=output_xcode,
        original_min_os=original_min_os,
        patched_min_os=desired_min_os,
        macho_minos=macho_minos,
        missing_required_private_frameworks=link_audit["missing_required_private_frameworks"],
        quarantined_plugins=quarantined,
        resigned=resign_adhoc,
    )
