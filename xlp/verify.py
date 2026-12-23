# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""End-to-end verification of a patched Xcode bundle or built app/archive."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path
from typing import Any

from .util import XLPError, lipo_archs, read_plist, run_cmd, vtool_build_info


_SMOKE_IOS_SWIFT = """\
import Foundation
import Observation
import SwiftData
import SwiftUI

@Observable
final class CounterModel {
    var count: Int = 0
}

@Model
final class Item {
    var title: String
    var timestamp: Date
    init(title: String, timestamp: Date) {
        self.title = title
        self.timestamp = timestamp
    }
}

extension EnvironmentValues {
    @Entry var customAccent: String = "blue"
}

struct ContentView: View {
    @State private var model = CounterModel()
    @Environment(\\.customAccent) private var accent

    var body: some View {
        let _ = #Predicate<Item> { $0.title == "test" }
        Text("Count: \\(model.count) \\(accent)")
    }
}

#Preview {
    ContentView()
}
"""

_SMOKE_OBJC_MAIN = """\
#import <Foundation/Foundation.h>
int main(void) {
    @autoreleasepool {
        NSLog(@"xlp verify ok");
    }
    return 0;
}
"""

_SMOKE_METAL_SHADER = """\
#include <metal_stdlib>
using namespace metal;
kernel void xlp_smoke_add(device float *buf [[buffer(0)]], uint id [[thread_position_in_grid]]) {
    buf[id] += 1.0f;
}
"""


def verify_patched_xcode(
    patched_xcode: Path,
    *,
    expected_sdk_prefix: str | None = None,
    expected_sdk_prefixes: list[str] | tuple[str, ...] | None = None,
    check_metal: bool = True,
    as_json: bool = False,
) -> dict[str, Any]:
    """Run live checks against a patched Xcode bundle using DEVELOPER_DIR isolation."""
    patched_xcode = patched_xcode.resolve()
    dev_dir = patched_xcode / "Contents/Developer"
    if not dev_dir.is_dir():
        raise XLPError(f"Not a valid Xcode bundle: {patched_xcode}")

    env = os.environ.copy()
    env["DEVELOPER_DIR"] = str(dev_dir)

    results: dict[str, Any] = {"xcode": str(patched_xcode), "checks": {}}
    all_ok = True

    def _record(name: str, ok: bool, detail: Any) -> None:
        nonlocal all_ok
        results["checks"][name] = {"ok": ok, "detail": detail}
        if not ok:
            all_ok = False

    # 1. xcodebuild -showsdks
    expected_list: list[str] = []
    if expected_sdk_prefix:
        expected_list.append(expected_sdk_prefix)
    if expected_sdk_prefixes:
        for item in expected_sdk_prefixes:
            if item and item not in expected_list:
                expected_list.append(item)

    sdks_proc = run_cmd([str(dev_dir / "usr/bin/xcodebuild"), "-showsdks"], env=env, check=False)
    sdks_ok = sdks_proc.returncode == 0
    if sdks_ok and expected_list:
        sdks_ok = all(exp in sdks_proc.stdout for exp in expected_list)
    _record(
        "xcodebuild_showsdks",
        sdks_ok,
        sdks_proc.stdout.strip() if sdks_proc.returncode == 0 else sdks_proc.stderr.strip(),
    )

    # 1b. If manifest records multiple stacked SDKs, verify every stacked SDK is registered in -showsdks.
    manifest_path = patched_xcode / "Contents/xlp-manifest.json"
    if manifest_path.is_file() and sdks_proc.returncode == 0:
        try:
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            manifest = {}
        stacked_canonicals: list[str] = []
        has_multi = False
        for plat in manifest.get("platforms", []):
            sdks_meta = plat.get("sdks") or []
            if len(sdks_meta) > 1:
                has_multi = True
            for rec in sdks_meta:
                canon = str(rec.get("canonical_name") or "").strip()
                if canon:
                    stacked_canonicals.append(canon)
        if has_multi and stacked_canonicals:
            missing = [c for c in stacked_canonicals if c not in sdks_proc.stdout]
            _record(
                "stacked_sdks_registered",
                len(missing) == 0,
                {
                    "expected_count": len(stacked_canonicals),
                    "missing": missing,
                },
            )

    # 2. Check Swift & Clang versions
    tc_bin = dev_dir / "Toolchains/XcodeDefault.xctoolchain/usr/bin"
    sw_proc = run_cmd([str(tc_bin / "swiftc"), "--version"], env=env, check=False)
    cl_proc = run_cmd([str(tc_bin / "clang"), "--version"], env=env, check=False)
    _record(
        "toolchain_versions",
        sw_proc.returncode == 0 and cl_proc.returncode == 0,
        {
            "swift": sw_proc.stdout.splitlines()[0] if sw_proc.stdout else sw_proc.stderr.strip(),
            "clang": cl_proc.stdout.splitlines()[0] if cl_proc.stdout else cl_proc.stderr.strip(),
            "swift_archs": lipo_archs(tc_bin / "swift-frontend"),
            "ld_archs": lipo_archs(tc_bin / "ld"),
        },
    )

    # 3. Compile SwiftUI + SwiftData + Observation + @State + @Entry + #Predicate + #Preview
    #    against iPhoneOS SDK (arm64) AND link Objective-C/Foundation binary with patched TBDs!
    ios_sdk = dev_dir / "Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk"
    sim_sdk = dev_dir / "Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk"
    mac_sdk = dev_dir / "Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"

    with tempfile.TemporaryDirectory(prefix="xlp_verify_") as td:
        tdir = Path(td)
        modcache = tdir / "modcache"
        modcache.mkdir()

        if ios_sdk.is_dir():
            ios_ver = str(read_plist(ios_sdk / "SDKSettings.plist").get("Version", "27.0"))
            swift_src = tdir / "SmokeMacros.swift"
            swift_src.write_text(_SMOKE_IOS_SWIFT, encoding="utf-8")
            swift_obj = tdir / "SmokeMacros.o"
            p = run_cmd(
                [
                    str(tc_bin / "swiftc"),
                    "-c",
                    "-target",
                    f"arm64-apple-ios{ios_ver}",
                    "-sdk",
                    str(ios_sdk),
                    "-module-cache-path",
                    str(modcache),
                    "-o",
                    str(swift_obj),
                    str(swift_src),
                ],
                env=env,
                check=False,
            )
            binfo = vtool_build_info(swift_obj) if swift_obj.exists() else []
            _record(
                "ios_swift_macros_compile",
                p.returncode == 0 and swift_obj.exists(),
                {"build_version": binfo, "stderr": p.stderr.strip()[:600]},
            )

            objc_src = tdir / "main.m"
            objc_src.write_text(_SMOKE_OBJC_MAIN, encoding="utf-8")
            ios_bin = tdir / "smoke_ios_arm64"
            p_link = run_cmd(
                [
                    str(tc_bin / "clang"),
                    "-target",
                    f"arm64-apple-ios{ios_ver}",
                    "-isysroot",
                    str(ios_sdk),
                    f"-fuse-ld={tc_bin / 'ld'}",
                    "-framework",
                    "Foundation",
                    str(objc_src),
                    "-o",
                    str(ios_bin),
                ],
                env=env,
                check=False,
            )
            _record(
                "ios_arm64_link",
                p_link.returncode == 0 and ios_bin.exists(),
                {
                    "archs": lipo_archs(ios_bin) if ios_bin.exists() else [],
                    "build_version": vtool_build_info(ios_bin) if ios_bin.exists() else [],
                    "stderr": p_link.stderr.strip()[:600],
                },
            )

        if sim_sdk.is_dir():
            sim_ver = str(read_plist(sim_sdk / "SDKSettings.plist").get("Version", "26.5"))
            objc_src = tdir / "main.m"
            if not objc_src.exists():
                objc_src.write_text(_SMOKE_OBJC_MAIN, encoding="utf-8")
            sim_bin = tdir / "smoke_sim_x86_64"
            p_sim = run_cmd(
                [
                    str(tc_bin / "clang"),
                    "-target",
                    f"x86_64-apple-ios{sim_ver}-simulator",
                    "-isysroot",
                    str(sim_sdk),
                    f"-fuse-ld={tc_bin / 'ld'}",
                    "-framework",
                    "Foundation",
                    str(objc_src),
                    "-o",
                    str(sim_bin),
                ],
                env=env,
                check=False,
            )
            _record(
                "ios_simulator_x86_64_link",
                p_sim.returncode == 0 and sim_bin.exists(),
                {
                    "archs": lipo_archs(sim_bin) if sim_bin.exists() else [],
                    "build_version": vtool_build_info(sim_bin) if sim_bin.exists() else [],
                    "stderr": p_sim.stderr.strip()[:600],
                },
            )

        if mac_sdk.is_dir():
            objc_src = tdir / "main.m"
            if not objc_src.exists():
                objc_src.write_text(_SMOKE_OBJC_MAIN, encoding="utf-8")
            mac_bin = tdir / "smoke_macos_x86_64"
            p_mac = run_cmd(
                [
                    str(tc_bin / "clang"),
                    "-target",
                    "x86_64-apple-macos26.0",
                    "-isysroot",
                    str(mac_sdk),
                    f"-fuse-ld={tc_bin / 'ld'}",
                    "-framework",
                    "Foundation",
                    str(objc_src),
                    "-o",
                    str(mac_bin),
                ],
                env=env,
                check=False,
            )
            run_ok = False
            run_out = ""
            if p_mac.returncode == 0 and mac_bin.exists():
                exec_p = run_cmd([str(mac_bin)], check=False)
                run_ok = exec_p.returncode == 0
                run_out = (exec_p.stdout + exec_p.stderr).strip()
            _record(
                "macos_x86_64_compile_link_run",
                p_mac.returncode == 0 and run_ok,
                {
                    "archs": lipo_archs(mac_bin) if mac_bin.exists() else [],
                    "build_version": vtool_build_info(mac_bin) if mac_bin.exists() else [],
                    "run_output": run_out,
                    "stderr": p_mac.stderr.strip()[:600],
                },
            )

        if check_metal and ios_sdk.is_dir():
            metal_src = tdir / "smoke.metal"
            metal_air = tdir / "smoke.air"
            metal_lib = tdir / "default.metallib"
            metal_src.write_text(_SMOKE_METAL_SHADER, encoding="utf-8")
            p_metal = run_cmd(
                [
                    "/usr/bin/xcrun",
                    "-sdk",
                    "iphoneos",
                    "metal",
                    "-c",
                    str(metal_src),
                    "-o",
                    str(metal_air),
                ],
                env=env,
                check=False,
            )
            p_lib = None
            if p_metal.returncode == 0 and metal_air.exists():
                p_lib = run_cmd(
                    [
                        "/usr/bin/xcrun",
                        "-sdk",
                        "iphoneos",
                        "metallib",
                        str(metal_air),
                        "-o",
                        str(metal_lib),
                    ],
                    env=env,
                    check=False,
                )
            metal_ok = (
                p_metal.returncode == 0
                and p_lib is not None
                and p_lib.returncode == 0
                and metal_lib.exists()
            )
            err_text = (p_metal.stderr if p_metal.returncode != 0 else (p_lib.stderr if p_lib else "")).strip()
            detail: dict[str, Any] = {
                "metallib_bytes": metal_lib.stat().st_size if metal_lib.exists() else 0,
                "stderr": err_text[:600],
            }
            if not metal_ok and "missing Metal Toolchain" in err_text:
                detail["hint"] = "Run: xcodebuild -downloadComponent MetalToolchain"
            _record("ios_metal_shader_compile", metal_ok, detail)

    results["all_ok"] = all_ok
    if as_json:
        print(json.dumps(results, indent=2))
    else:
        for name, entry in results["checks"].items():
            status = "PASS" if entry["ok"] else "FAIL"
            print(f"[{status}] {name}")
            if not entry["ok"]:
                print(f"       {entry['detail']}")
        print(f"\nOverall: {'PASS' if all_ok else 'FAIL'}")
    return results


def audit_archive(path: Path, *, as_json: bool = False) -> dict[str, Any]:
    """Audit an .xcarchive or .app bundle for App Store Connect SDK/build metadata."""
    app_bundle: Path | None = None
    if path.suffix == ".xcarchive":
        apps = list((path / "Products/Applications").glob("*.app"))
        if not apps:
            raise XLPError(f"No .app found inside {path}/Products/Applications")
        app_bundle = apps[0]
    elif path.suffix == ".app":
        app_bundle = path
    else:
        raise XLPError(f"Expected .xcarchive or .app bundle: {path}")

    info_path = app_bundle / "Info.plist"
    if not info_path.exists():
        info_path = app_bundle / "Contents/Info.plist"
    info = read_plist(info_path)

    exec_name = info.get("CFBundleExecutable", "")
    exec_path = app_bundle / exec_name
    if not exec_path.exists():
        exec_path = app_bundle / "Contents/MacOS" / exec_name

    keys = (
        "CFBundleIdentifier",
        "CFBundleShortVersionString",
        "CFBundleVersion",
        "DTXcode",
        "DTXcodeBuild",
        "DTSDKName",
        "DTSDKBuild",
        "DTPlatformName",
        "DTPlatformVersion",
        "DTPlatformBuild",
        "DTCompiler",
        "BuildMachineOSBuild",
        "MinimumOSVersion",
        "LSMinimumSystemVersion",
    )
    plist_meta = {k: info.get(k) for k in keys if k in info}
    cs_proc = run_cmd(["/usr/bin/codesign", "-dvv", str(app_bundle)], check=False)

    report = {
        "bundle": str(app_bundle),
        "info_plist": plist_meta,
        "executable": str(exec_path),
        "archs": lipo_archs(exec_path),
        "build_version": vtool_build_info(exec_path),
        "codesign_status": cs_proc.returncode == 0,
    }
    if as_json:
        print(json.dumps(report, indent=2))
    else:
        print(f"Bundle: {app_bundle}")
        print(f"Archs:  {', '.join(report['archs'])}")
        for k, v in plist_meta.items():
            print(f"  {k}: {v}")
        for bv in report["build_version"]:
            print(f"  LC_BUILD_VERSION: {bv}")
        print(f"Code signature present: {report['codesign_status']}")
    return report
