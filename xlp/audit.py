# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Forensic auditing of base/target Xcode bundles, Swift toolchains, and host OS."""

from __future__ import annotations

import json
import os
import platform
import re
import sys
import tempfile
from contextlib import ExitStack
from pathlib import Path
from typing import Any

from .toolchain import resolve_swift_source
from .util import (
    XLPError,
    lipo_archs,
    otool_linked_dylibs,
    read_plist,
    resolve_xcode_source,
    run_cmd,
    vtool_build_info,
)

_MACRO_RE = re.compile(
    r'#externalMacro\(\s*module:\s*"([^"]+)",\s*type:\s*"([^"]+)"\s*\)'
)

KEY_XCODE_BINARIES = (
    "Contents/MacOS/Xcode",
    "Contents/Developer/usr/bin/xcodebuild",
    "Contents/Developer/usr/bin/actool",
    "Contents/Developer/usr/bin/ibtool",
    "Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-frontend",
    "Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang",
    "Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/ld",
    "Contents/Developer/Platforms/iPhoneOS.platform/Developer/usr/bin/swift-plugin-server",
)


def inspect_host() -> dict[str, Any]:
    sw_vers = run_cmd(["/usr/bin/sw_vers"]).stdout.splitlines()
    os_info: dict[str, str] = {}
    for line in sw_vers:
        if ":" in line:
            k, v = line.split(":", 1)
            os_info[k.strip()] = v.strip()

    model = run_cmd(["/usr/sbin/sysctl", "-n", "hw.model"], check=False).stdout.strip()
    cpu = run_cmd(["/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string"], check=False).stdout.strip()
    csr = run_cmd(["/usr/bin/csrutil", "status"], check=False).stdout.strip().splitlines()

    return {
        "arch": platform.machine(),
        "model": model,
        "cpu": cpu,
        "os_version": os_info.get("ProductVersion", "unknown"),
        "os_build": os_info.get("BuildVersion", "unknown"),
        "sip_summary": csr[0] if csr else "unknown",
    }


def inspect_xcode_bundle(xcode_app: Path) -> dict[str, Any]:
    if not xcode_app.is_dir() or not (xcode_app / "Contents/Info.plist").exists():
        raise XLPError(f"Not a valid Xcode.app bundle: {xcode_app}")

    info = read_plist(xcode_app / "Contents/Info.plist")
    ver_path = xcode_app / "Contents/version.plist"
    ver = read_plist(ver_path) if ver_path.exists() else {}

    binaries: dict[str, list[str]] = {}
    for rel in KEY_XCODE_BINARIES:
        p = xcode_app / rel
        if p.exists():
            binaries[rel] = lipo_archs(p)

    platforms_info: dict[str, Any] = {}
    platforms_dir = xcode_app / "Contents/Developer/Platforms"
    if platforms_dir.is_dir():
        for plat in sorted(platforms_dir.glob("*.platform")):
            pinfo_path = plat / "Info.plist"
            pver_path = plat / "version.plist"
            pinfo = read_plist(pinfo_path) if pinfo_path.exists() else {}
            pver = read_plist(pver_path) if pver_path.exists() else {}
            sdks: list[dict[str, Any]] = []
            sdks_dir = plat / "Developer/SDKs"
            if sdks_dir.is_dir():
                prefix = plat.name.removesuffix(".platform")
                default_link = sdks_dir / f"{prefix}.sdk"
                default_resolved = (
                    default_link.resolve()
                    if (default_link.exists() or default_link.is_symlink())
                    else None
                )
                for sdk in sorted(sdks_dir.glob("*.sdk")):
                    if sdk.is_symlink():
                        continue
                    s_plist = sdk / "SDKSettings.plist"
                    settings = read_plist(s_plist) if s_plist.exists() else {}
                    tbd_total, tbd_x1 = count_tbd_arm64e_x1(sdk)
                    archs: list[str] = []
                    for tgt in settings.get("SupportedTargets", {}).values():
                        if isinstance(tgt, dict):
                            for a in tgt.get("Archs", []):
                                if a not in archs:
                                    archs.append(a)
                    sdks.append(
                        {
                            "name": sdk.name,
                            "canonical": settings.get("CanonicalName"),
                            "version": settings.get("Version"),
                            "is_default": default_resolved is not None and sdk.resolve() == default_resolved,
                            "archs": archs,
                            "tbd_total": tbd_total,
                            "tbd_arm64e_x1": tbd_x1,
                        }
                    )
            plugins_dir = plat / "Developer/usr/lib/swift/host/plugins"
            macro_plugins = (
                sorted(p.name for p in plugins_dir.glob("*.dylib"))
                if plugins_dir.is_dir()
                else []
            )
            platforms_info[plat.name] = {
                "version": pinfo.get("Version"),
                "product_build": pver.get("ProductBuildVersion"),
                "minimum_sdk": pinfo.get("MinimumSDKVersion"),
                "sdks": sdks,
                "macro_plugins": macro_plugins,
            }

    xcode_bin = xcode_app / "Contents/MacOS/Xcode"
    build_info = vtool_build_info(xcode_bin)
    minos = build_info[0].get("minos") if build_info else None

    return {
        "path": str(xcode_app),
        "version": info.get("CFBundleShortVersionString"),
        "bundle_version": info.get("CFBundleVersion"),
        "dt_xcode": info.get("DTXcode"),
        "dt_xcode_build": info.get("DTXcodeBuild"),
        "product_build": ver.get("ProductBuildVersion"),
        "ls_minimum_system_version": info.get("LSMinimumSystemVersion"),
        "macho_minos": minos,
        "binaries": binaries,
        "platforms": platforms_info,
    }


def count_tbd_arm64e_x1(sdk_root: Path) -> tuple[int, int]:
    total = 0
    with_x1 = 0
    for dirpath, _, filenames in os.walk(sdk_root):
        for name in filenames:
            if not name.endswith(".tbd"):
                continue
            p = Path(dirpath) / name
            if p.is_symlink():
                continue
            total += 1
            try:
                if b"arm64e.x1" in p.read_bytes():
                    with_x1 += 1
            except OSError:
                pass
    return total, with_x1


def scan_sdk_macros(sdk_root: Path) -> set[tuple[str, str]]:
    found: set[tuple[str, str]] = set()
    for dirpath, _, filenames in os.walk(sdk_root):
        for name in filenames:
            if not name.endswith(".swiftinterface") or "arm64e.x1" in name:
                continue
            p = Path(dirpath) / name
            try:
                text = p.read_text(encoding="utf-8", errors="ignore")
            except OSError:
                continue
            for m in _MACRO_RE.finditer(text):
                found.add((m.group(1), m.group(2)))
    return found


def inspect_swift_toolchain(toolchain_root: Path) -> dict[str, Any]:
    if not toolchain_root.is_dir():
        raise XLPError(f"Toolchain directory does not exist: {toolchain_root}")
    info_path = toolchain_root / "Info.plist"
    if not info_path.exists():
        info_path = toolchain_root / "ToolchainInfo.plist"
    info = read_plist(info_path) if info_path.exists() else {}
    swiftc = toolchain_root / "usr/bin/swiftc"
    clang = toolchain_root / "usr/bin/clang"
    swift_ver = ""
    if swiftc.exists() and platform.machine() in lipo_archs(swiftc):
        swift_ver = run_cmd([str(swiftc), "--version"], check=False).stdout.strip().splitlines()[0]
    has_dev_stdlib = (toolchain_root / "usr/lib/swift/iphoneos/libswiftCore.dylib").exists()
    return {
        "path": str(toolchain_root),
        "identifier": info.get("CFBundleIdentifier") or info.get("Identifier"),
        "version": info.get("Version"),
        "swiftc_archs": lipo_archs(swiftc),
        "clang_archs": lipo_archs(clang),
        "swift_version": swift_ver,
        "has_dev_stdlib": has_dev_stdlib,
        "override_build_settings": info.get("OverrideBuildSettings", {}),
    }


def audit_private_framework_links(xcode_app: Path) -> dict[str, Any]:
    """Check non-weak /System/Library/PrivateFrameworks links against the current OS."""
    targets = [
        xcode_app / "Contents/MacOS/Xcode",
        xcode_app / "Contents/Frameworks/IDEKit.framework/IDEKit",
        xcode_app / "Contents/Frameworks/IDEFoundation.framework/IDEFoundation",
        xcode_app / "Contents/SharedFrameworks/DVTFoundation.framework/DVTFoundation",
    ]
    missing_required: list[dict[str, str]] = []
    missing_weak: list[dict[str, str]] = []
    checked = 0
    for binary in targets:
        if not binary.exists():
            continue
        checked += 1
        for install_name, is_weak in otool_linked_dylibs(binary):
            if not install_name.startswith("/System/Library/PrivateFrameworks/"):
                continue
            # Frameworks live in dyld shared cache on modern macOS, so check bundle dir existence.
            fw_dir = Path(install_name.split(".framework/", 1)[0] + ".framework")
            if not fw_dir.exists():
                entry = {"binary": binary.name, "framework": install_name}
                if is_weak:
                    missing_weak.append(entry)
                else:
                    missing_required.append(entry)
    return {
        "binaries_checked": checked,
        "missing_required_private_frameworks": missing_required,
        "missing_weak_private_frameworks": missing_weak,
    }


def run_audit(
    *,
    base_xcode: Path | None,
    target_xcode: Path | None,
    swift_toolchain: Path | None,
    as_json: bool = False,
) -> dict[str, Any]:
    report: dict[str, Any] = {"host": inspect_host()}
    with ExitStack() as stack:
        stage_dir: Path | None = None

        def _stage() -> Path:
            nonlocal stage_dir
            if stage_dir is None:
                stage_dir = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="xlp_audit_")))
            return stage_dir

        def _log(msg: str) -> None:
            print(f"[xlp] {msg}", file=sys.stderr, flush=True)

        resolved_base = (
            resolve_xcode_source(base_xcode, _stage() if base_xcode.is_file() else Path(), log=_log)
            if base_xcode
            else None
        )
        resolved_target = (
            resolve_xcode_source(target_xcode, _stage() if target_xcode.is_file() else Path(), log=_log)
            if target_xcode
            else None
        )
        resolved_swift = (
            resolve_swift_source(swift_toolchain, _stage() if swift_toolchain.is_file() else Path())
            if swift_toolchain
            else None
        )

        if resolved_base:
            report["base_xcode"] = inspect_xcode_bundle(resolved_base)
        if resolved_target:
            report["target_xcode"] = inspect_xcode_bundle(resolved_target)
            report["target_private_links"] = audit_private_framework_links(resolved_target)
        if resolved_swift:
            report["swift_toolchain"] = inspect_swift_toolchain(resolved_swift)

        if resolved_base and resolved_target:
            base_ios = resolved_base / "Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk"
            tgt_ios = resolved_target / "Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk"
            if base_ios.is_dir() and tgt_ios.is_dir():
                m_base = scan_sdk_macros(base_ios)
                m_tgt = scan_sdk_macros(tgt_ios)
                report["ios_macro_diff"] = {
                    "base_count": len(m_base),
                    "target_count": len(m_tgt),
                    "added_in_target": [f"{m}.{t}" for m, t in sorted(m_tgt - m_base)],
                    "removed_in_target": [f"{m}.{t}" for m, t in sorted(m_base - m_tgt)],
                }

    if as_json:
        print(json.dumps(report, indent=2))
    else:
        _print_human_report(report)
    return report


def _print_human_report(report: dict[str, Any]) -> None:
    host = report["host"]
    print(f"Host: {host['model']} ({host['arch']}) | macOS {host['os_version']} ({host['os_build']})")
    print(f"SIP:  {host['sip_summary']}")

    for key, label in (("base_xcode", "Base Xcode"), ("target_xcode", "Target Xcode")):
        if key not in report:
            continue
        x = report[key]
        xcode_archs = ",".join(x["binaries"].get("Contents/MacOS/Xcode", []))
        print(
            f"\n{label}: {x['version']} (build {x['product_build']}, "
            f"DTXcode={x['dt_xcode']}, LSMinOS={x['ls_minimum_system_version']}, "
            f"minos={x['macho_minos']}, archs={xcode_archs})"
        )
        for pname, pdata in x["platforms"].items():
            sdk_desc = ", ".join(
                f"{s['name']}{'*' if s.get('is_default') else ''}({s['version']}, archs={','.join(s['archs'])}, "
                f"tbd={s['tbd_total']}/{s['tbd_arm64e_x1']} x1)"
                for s in pdata["sdks"]
            )
            print(
                f"  {pname:<26} ver={pdata['version']} min_sdk={pdata.get('minimum_sdk')} "
                f"build={pdata['product_build']} | {sdk_desc}"
            )

    if "swift_toolchain" in report:
        st = report["swift_toolchain"]
        print(
            f"\nSwift Toolchain: {st['identifier']} ({st['version']})\n"
            f"  swiftc archs: {','.join(st['swiftc_archs'])} | clang archs: {','.join(st['clang_archs'])}\n"
            f"  dev stdlib present: {st['has_dev_stdlib']} | {st['swift_version']}"
        )

    if "ios_macro_diff" in report:
        md = report["ios_macro_diff"]
        print(
            f"\niOS SDK Macros: base={md['base_count']} target={md['target_count']} "
            f"(+{len(md['added_in_target'])} new in target)"
        )
        for item in md["added_in_target"]:
            print(f"  + {item}")

    if "target_private_links" in report:
        pl = report["target_private_links"]
        req = pl["missing_required_private_frameworks"]
        weak = pl["missing_weak_private_frameworks"]
        print(
            f"\nTarget Host OS Link Check ({pl['binaries_checked']} binaries): "
            f"{len(req)} missing required, {len(weak)} missing weak PrivateFrameworks"
        )
        for entry in req:
            print(f"  MISSING REQUIRED: {entry['binary']} -> {entry['framework']}")
