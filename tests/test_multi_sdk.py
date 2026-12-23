# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Tests for multi-SDK stacking, incremental `xlp sdk` CLI, bundle version patching, and archive safety."""

from __future__ import annotations

import io
import json
import os
import plistlib
import subprocess
import tarfile
import tempfile
import unittest
import zipfile
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

from xlp.cli import main as cli_main
from xlp.patch import patch_xcode_bundle_version
from xlp.sdk import (
    add_sdks_to_xcode,
    detect_sdk_platform,
    list_all_installed_sdks,
    remove_sdk_from_xcode,
    set_default_sdk,
    transplant_platform_sdk,
)
from xlp.toolchain import preserve_base_toolchain
from xlp.util import XLPError, read_plist
from xlp.verify import verify_patched_xcode


def _make_fake_xcode(
    app: Path,
    *,
    xcode_ver: str,
    xcode_build: str,
    ios_ver: str,
    ios_build: str,
    mac_ver: str,
    mac_build: str,
    include_xros: bool = False,
) -> Path:
    (app / "Contents/MacOS").mkdir(parents=True, exist_ok=True)
    (app / "Contents/MacOS/Xcode").write_bytes(b"stub")
    with (app / "Contents/Info.plist").open("wb") as fh:
        plistlib.dump(
            {
                "CFBundleIdentifier": "com.apple.dt.Xcode",
                "CFBundleShortVersionString": xcode_ver,
                "CFBundleVersion": "24000",
                "DTXcode": xcode_ver.replace(".", "").ljust(4, "0")[:4],
                "DTXcodeBuild": xcode_build,
            },
            fh,
        )
    with (app / "Contents/version.plist").open("wb") as fh:
        plistlib.dump(
            {
                "CFBundleShortVersionString": xcode_ver,
                "ProductBuildVersion": xcode_build,
            },
            fh,
        )

    plats = [
        ("iPhoneOS.platform", "iPhoneOS", "iphoneos", ios_ver, ios_build),
        ("MacOSX.platform", "MacOSX", "macosx", mac_ver, mac_build),
    ]
    if include_xros:
        plats.append(("XROS.platform", "XROS", "xros", ios_ver, ios_build))

    for pname, prefix, canon_prefix, ver, build in plats:
        plat = app / "Contents/Developer/Platforms" / pname
        sdk = plat / f"Developer/SDKs/{prefix}.sdk"
        (sdk / "System/Library/CoreServices").mkdir(parents=True)
        with (plat / "Info.plist").open("wb") as fh:
            plistlib.dump(
                {
                    "Version": ver,
                    "CFBundleShortVersionString": ver,
                    "CFBundleVersion": ver,
                    "MinimumSDKVersion": ver,
                    "DefaultProperties": {},
                    "OverrideProperties": {},
                    "AdditionalInfo": {
                        "DTPlatformVersion": ver,
                        "DTPlatformBuild": "$(PLATFORM_PRODUCT_BUILD_VERSION)",
                        "DTSDKBuild": "$(SDK_PRODUCT_BUILD_VERSION)",
                        "DTXcode": "$(XCODE_VERSION_ACTUAL)",
                        "DTXcodeBuild": "$(XCODE_PRODUCT_BUILD_VERSION)",
                    },
                },
                fh,
            )
        with (plat / "version.plist").open("wb") as fh:
            plistlib.dump({"ProductBuildVersion": build}, fh)
        with (sdk / "SDKSettings.plist").open("wb") as fh:
            plistlib.dump(
                {
                    "CanonicalName": f"{canon_prefix}{ver}",
                    "Version": ver,
                    "SupportedTargets": {canon_prefix: {"Archs": ["arm64", "arm64e.x1"]}},
                },
                fh,
            )
        with (sdk / "System/Library/CoreServices/SystemVersion.plist").open("wb") as fh:
            plistlib.dump({"ProductVersion": ver, "ProductBuildVersion": build}, fh)
        os.symlink(f"{prefix}.sdk", plat / f"Developer/SDKs/{prefix}{ver}.sdk")

    return app


def _make_standalone_sdk(root: Path, *, name: str, canon_prefix: str, version: str, build: str) -> Path:
    sdk = root / name
    (sdk / "System/Library/CoreServices").mkdir(parents=True)
    with (sdk / "SDKSettings.plist").open("wb") as fh:
        plistlib.dump(
            {
                "CanonicalName": f"{canon_prefix}{version}",
                "Version": version,
                "SupportedTargets": {canon_prefix: {"Archs": ["x86_64", "arm64", "arm64e.x1"]}},
            },
            fh,
        )
    with (sdk / "System/Library/CoreServices/SystemVersion.plist").open("wb") as fh:
        plistlib.dump({"ProductVersion": version, "ProductBuildVersion": build}, fh)
    (sdk / "usr/lib").mkdir(parents=True)
    (sdk / "usr/lib/libSystem.tbd").write_text(
        "--- !tapi-tbd\ntbd-version: 4\ntargets: [ arm64-ios, arm64e.x1-ios ]\n...\n",
        encoding="utf-8",
    )
    return sdk


class TestMultiSDKStacking(unittest.TestCase):
    def test_keep_base_sdks_and_stack_15_to_27_across_platforms(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            base_15 = _make_fake_xcode(
                root / "Xcode15.app",
                xcode_ver="15.4",
                xcode_build="15F31d",
                ios_ver="17.5",
                ios_build="21F77",
                mac_ver="14.5",
                mac_build="23F79",
                include_xros=False,
            )
            extra_16 = _make_fake_xcode(
                root / "Xcode16.app",
                xcode_ver="16.4",
                xcode_build="16F6",
                ios_ver="18.5",
                ios_build="22F76",
                mac_ver="15.5",
                mac_build="24F74",
                include_xros=True,
            )
            extra_26 = _make_fake_xcode(
                root / "Xcode26.app",
                xcode_ver="26.6",
                xcode_build="17F113",
                ios_ver="26.5",
                ios_build="23F73",
                mac_ver="26.5",
                mac_build="25F70",
                include_xros=True,
            )
            target_27 = _make_fake_xcode(
                root / "Xcode27.app",
                xcode_ver="27.2",
                xcode_build="27B52",
                ios_ver="27.2",
                ios_build="24B8118",
                mac_ver="27.2",
                mac_build="26B80",
                include_xros=True,
            )

            # Transplant primary target 27.2 onto base 15.4 keeping base SDKs.
            res_ios = transplant_platform_sdk(
                patched_xcode=base_15,
                target_xcode=target_27,
                platform_name="iPhoneOS.platform",
                spoof_dt_xcode=("2720", "27B52"),
                install_macro_adapter=False,
                keep_base_sdks=True,
            )
            res_mac = transplant_platform_sdk(
                patched_xcode=base_15,
                target_xcode=target_27,
                platform_name="MacOSX.platform",
                spoof_dt_xcode=("2720", "27B52"),
                install_macro_adapter=False,
                keep_base_sdks=True,
            )
            self.assertEqual([s.version for s in res_ios.installed_sdks], ["17.5", "27.2"])
            self.assertEqual(res_ios.minimum_sdk_version, "17.5")
            self.assertEqual([s.version for s in res_mac.installed_sdks], ["14.5", "27.2"])
            self.assertEqual(res_mac.minimum_sdk_version, "14.5")

            # Write manifest so incremental adds keep full metadata.
            (base_15 / "Contents/xlp-manifest.json").write_text(
                json.dumps(
                    {
                        "mode": "sdk-and-toolchain-patch",
                        "base_version": "15.4",
                        "target_version": "27.2",
                        "platforms": [
                            {
                                "name": "iPhoneOS.platform",
                                "sdk_version": "27.2",
                                "product_build": "24B8118",
                                "sdks": [s.to_dict() for s in res_ios.installed_sdks],
                            },
                            {
                                "name": "MacOSX.platform",
                                "sdk_version": "27.2",
                                "product_build": "26B80",
                                "sdks": [s.to_dict() for s in res_mac.installed_sdks],
                            },
                        ],
                    }
                ),
                encoding="utf-8",
            )

            # Incrementally stack Xcode 16.4 and Xcode 26.6 (missing XROS on base 15 is skipped safely).
            op = add_sdks_to_xcode(
                patched_xcode=base_15,
                sources=[extra_16, extra_26],
                set_default=False,
                overwrite=False,
            )
            self.assertEqual(len(op.installed), 4)
            self.assertTrue(any(sk.get("platform") == "XROS.platform" for sk in op.skipped))

            inv = list_all_installed_sdks(base_15)
            self.assertEqual([s.version for s in inv["iPhoneOS.platform"]], ["17.5", "18.5", "26.5", "27.2"])
            self.assertEqual([s.version for s in inv["MacOSX.platform"]], ["14.5", "15.5", "26.5", "27.2"])
            self.assertEqual(
                [s.version for s in inv["iPhoneOS.platform"] if s.is_default],
                ["27.2"],
            )

            # Runtime-gated platform preserves base SystemVersion.plist on ALL stacked SDKs.
            for ver in ("17.5", "18.5", "26.5", "27.2"):
                sv = read_plist(
                    base_15
                    / f"Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS{ver}.sdk/System/Library/CoreServices/SystemVersion.plist"
                )
                self.assertEqual(sv["ProductBuildVersion"], "21F77")

            # Non-runtime-gated MacOSX keeps each SDK's own SystemVersion.plist and dynamic DTSDKBuild.
            mac_pinfo = read_plist(base_15 / "Contents/Developer/Platforms/MacOSX.platform/Info.plist")
            self.assertEqual(mac_pinfo["MinimumSDKVersion"], "14.5")
            self.assertEqual(mac_pinfo["AdditionalInfo"]["DTSDKBuild"], "$(SDK_PRODUCT_BUILD_VERSION)")
            sv_155 = read_plist(
                base_15
                / "Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX15.5.sdk/System/Library/CoreServices/SystemVersion.plist"
            )
            self.assertEqual(sv_155["ProductBuildVersion"], "24F74")

            # Duplicate add without --force must fail; with --force succeeds.
            with self.assertRaises(XLPError):
                add_sdks_to_xcode(patched_xcode=base_15, sources=[extra_16], overwrite=False)
            op_force = add_sdks_to_xcode(patched_xcode=base_15, sources=[extra_16], overwrite=True)
            self.assertTrue(all(i.replaced_existing for i in op_force.installed))

            # Switch default on iPhoneOS to 18.5 without altering MacOSX default (still 27.2).
            updated = set_default_sdk(
                patched_xcode=base_15,
                version="18.5",
                platforms=("iPhoneOS.platform", "MacOSX.platform"),
            )
            self.assertEqual(len(updated), 1)
            self.assertEqual(updated[0].platform_name, "iPhoneOS.platform")
            inv_after = list_all_installed_sdks(base_15)
            self.assertEqual([s.version for s in inv_after["iPhoneOS.platform"] if s.is_default], ["18.5"])
            self.assertEqual([s.version for s in inv_after["MacOSX.platform"] if s.is_default], ["27.2"])

            # Removing active default promotes highest remaining version (27.2) and updates manifest.
            removed = remove_sdk_from_xcode(
                patched_xcode=base_15,
                version="18.5",
                platforms=("iPhoneOS.platform",),
            )
            self.assertEqual(len(removed), 1)
            inv_rm = list_all_installed_sdks(base_15)
            self.assertEqual([s.version for s in inv_rm["iPhoneOS.platform"]], ["17.5", "26.5", "27.2"])
            self.assertEqual([s.version for s in inv_rm["iPhoneOS.platform"] if s.is_default], ["27.2"])

    def test_replace_base_sdks_and_refuse_removing_last_sdk(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            base = _make_fake_xcode(
                root / "Base.app",
                xcode_ver="26.6",
                xcode_build="17F113",
                ios_ver="26.5",
                ios_build="23F73",
                mac_ver="26.5",
                mac_build="25F70",
            )
            target = _make_fake_xcode(
                root / "Target.app",
                xcode_ver="27.2",
                xcode_build="27B52",
                ios_ver="27.2",
                ios_build="24B8118",
                mac_ver="27.2",
                mac_build="26B80",
            )
            res = transplant_platform_sdk(
                patched_xcode=base,
                target_xcode=target,
                platform_name="iPhoneOS.platform",
                install_macro_adapter=False,
                keep_base_sdks=False,
            )
            self.assertEqual([s.version for s in res.installed_sdks], ["27.2"])
            with self.assertRaises(XLPError):
                remove_sdk_from_xcode(
                    patched_xcode=base,
                    version="27.2",
                    platforms=("iPhoneOS.platform",),
                )

    def test_standalone_sdk_and_archive_sources_with_traversal_protection(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            base = _make_fake_xcode(
                root / "Patched.app",
                xcode_ver="26.6",
                xcode_build="17F113",
                ios_ver="26.5",
                ios_build="23F73",
                mac_ver="26.5",
                mac_build="25F70",
            )

            # 1. Standalone .sdk directory (auto-routed to MacOSX.platform)
            mac15 = _make_standalone_sdk(
                root / "standalone",
                name="MacOSX15.5.sdk",
                canon_prefix="macosx",
                version="15.5",
                build="24F74",
            )
            self.assertEqual(detect_sdk_platform(mac15), "MacOSX.platform")

            # 2. .tar.gz containing an iOS 17.5 SDK with an internal relative symlink
            ios17 = _make_standalone_sdk(
                root / "tar_src",
                name="iPhoneOS17.5.sdk",
                canon_prefix="iphoneos",
                version="17.5",
                build="21F77",
            )
            os.symlink("libSystem.tbd", ios17 / "usr/lib/libSystem.B.tbd")
            tar_path = root / "iPhoneOS17.5.sdk.tar.gz"
            with tarfile.open(tar_path, "w:gz") as tf:
                tf.add(ios17, arcname="iPhoneOS17.5.sdk")

            # 3. .zip containing a macOS 14.5 SDK
            mac14 = _make_standalone_sdk(
                root / "zip_src",
                name="MacOSX14.5.sdk",
                canon_prefix="macosx",
                version="14.5",
                build="23F79",
            )
            zip_path = root / "MacOSX14.5.sdk.zip"
            with zipfile.ZipFile(zip_path, "w") as zf:
                for p in mac14.rglob("*"):
                    if p.is_file():
                        zf.write(p, arcname=str(Path("MacOSX14.5.sdk") / p.relative_to(mac14)))

            op = add_sdks_to_xcode(patched_xcode=base, sources=[mac15, tar_path, zip_path])
            self.assertEqual(len(op.installed), 3)
            inv = list_all_installed_sdks(base)
            self.assertEqual([s.version for s in inv["MacOSX.platform"]], ["14.5", "15.5", "26.5"])
            self.assertEqual([s.version for s in inv["iPhoneOS.platform"]], ["17.5", "26.5"])
            # arm64e.x1 should have been stripped from the added TBD too.
            tbd_text = (
                base / "Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS17.5.sdk/usr/lib/libSystem.tbd"
            ).read_text(encoding="utf-8")
            self.assertNotIn("arm64e.x1", tbd_text)

            # 4. Unsafe zip-slip and tar-slip archives must be rejected.
            evil_zip = root / "evil.zip"
            with zipfile.ZipFile(evil_zip, "w") as zf:
                zf.writestr("../escape.txt", "nope")
            with self.assertRaises(XLPError):
                add_sdks_to_xcode(patched_xcode=base, sources=[evil_zip])

            evil_tar = root / "evil.tar.gz"
            with tarfile.open(evil_tar, "w:gz") as tf:
                info = tarfile.TarInfo("MacOSX15.0.sdk/link")
                info.type = tarfile.SYMTYPE
                info.linkname = "/etc/passwd"
                tf.addfile(info)
            with self.assertRaises(XLPError):
                add_sdks_to_xcode(patched_xcode=base, sources=[evil_tar])

    def test_bundle_version_patch_preserves_base_product_build_for_metal(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            app = _make_fake_xcode(
                Path(td) / "Patched.app",
                xcode_ver="26.6",
                xcode_build="17F113",
                ios_ver="26.5",
                ios_build="23F73",
                mac_ver="26.5",
                mac_build="25F70",
            )
            changed = patch_xcode_bundle_version(
                output_xcode=app,
                target_version="27.2",
                spoof_dt_xcode=("2720", "27B52"),
            )
            self.assertTrue(changed)
            info = read_plist(app / "Contents/Info.plist")
            ver = read_plist(app / "Contents/version.plist")
            self.assertEqual(info["CFBundleShortVersionString"], "27.2")
            self.assertEqual(info["DTXcode"], "2720")
            self.assertEqual(info["DTXcodeBuild"], "27B52")
            self.assertEqual(ver["CFBundleShortVersionString"], "27.2")
            # Crucial invariant: base ProductBuildVersion stays intact for MetalToolchain MobileAsset lookup.
            self.assertEqual(ver["ProductBuildVersion"], "17F113")

    def test_preserve_base_toolchain_creates_selectable_bundle(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tc_dir = Path(td) / "Toolchains"
            default_tc = tc_dir / "XcodeDefault.xctoolchain"
            (default_tc / "usr/bin").mkdir(parents=True)
            (default_tc / "_CodeSignature").mkdir(parents=True)
            (default_tc / "usr/bin/swiftc").write_bytes(b"bin")
            with (default_tc / "ToolchainInfo.plist").open("wb") as fh:
                plistlib.dump({"Identifier": "com.apple.dt.toolchain.XcodeDefault"}, fh)

            out_dir, ident = preserve_base_toolchain(
                base_toolchain=default_tc,
                toolchains_dir=tc_dir,
                base_version="26.6",
            )
            self.assertEqual(ident, "org.xcodelegacypatcher.base.26.6")
            self.assertTrue((out_dir / "usr/bin/swiftc").exists())
            self.assertFalse((out_dir / "ToolchainInfo.plist").exists())
            self.assertFalse((out_dir / "_CodeSignature").exists())
            info = read_plist(out_dir / "Info.plist")
            self.assertEqual(info["CFBundleIdentifier"], "org.xcodelegacypatcher.base.26.6")
            self.assertEqual(info["Aliases"], ["base-26.6"])

    def test_cli_sdk_commands_and_verify_stacked_check(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            app = _make_fake_xcode(
                root / "Patched.app",
                xcode_ver="26.6",
                xcode_build="17F113",
                ios_ver="26.5",
                ios_build="23F73",
                mac_ver="26.5",
                mac_build="25F70",
            )
            (app / "Contents/xlp-manifest.json").write_text(
                json.dumps({"mode": "sdk-and-toolchain-patch", "platforms": []}),
                encoding="utf-8",
            )
            extra = _make_standalone_sdk(
                root / "extra",
                name="iPhoneOS18.5.sdk",
                canon_prefix="iphoneos",
                version="18.5",
                build="22F76",
            )

            buf = io.StringIO()
            with redirect_stdout(buf):
                rc = cli_main(["sdk", "add", "--xcode", str(app), "--source", str(extra), "--json"])
            self.assertEqual(rc, 0)
            added = json.loads(buf.getvalue())
            self.assertEqual(len(added["installed"]), 1)

            buf2 = io.StringIO()
            with redirect_stdout(buf2):
                rc = cli_main(["sdk", "list", "--xcode", str(app), "--json"])
            self.assertEqual(rc, 0)
            listed = json.loads(buf2.getvalue())
            self.assertEqual(
                [s["version"] for s in listed["platforms"]["iPhoneOS.platform"]],
                ["18.5", "26.5"],
            )

            # Verify stacked_sdks_registered check runs against manifest multi-SDK list.
            (app / "Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin").mkdir(parents=True)

            def fake_run_cmd(cmd: list[str], **_: object) -> subprocess.CompletedProcess[str]:
                if "-showsdks" in cmd:
                    return subprocess.CompletedProcess(
                        cmd, 0, "iOS 18.5 -sdk iphoneos18.5\niOS 26.5 -sdk iphoneos26.5\nmacOS 26.5 -sdk macosx26.5\n", ""
                    )
                if "-o" in cmd:
                    Path(cmd[cmd.index("-o") + 1]).write_bytes(b"ok")
                return subprocess.CompletedProcess(cmd, 0, "Apple Swift 6.4.2\n", "")

            with mock.patch("xlp.verify.run_cmd", side_effect=fake_run_cmd):
                with mock.patch("xlp.verify.lipo_archs", return_value=["x86_64"]):
                    with mock.patch("xlp.verify.vtool_build_info", return_value=[]):
                        with redirect_stdout(io.StringIO()):
                            res = verify_patched_xcode(
                                app,
                                expected_sdk_prefixes=["18.5", "26.5"],
                                check_metal=False,
                            )
            self.assertTrue(res["all_ok"])
            self.assertIn("stacked_sdks_registered", res["checks"])
            self.assertTrue(res["checks"]["stacked_sdks_registered"]["ok"])


if __name__ == "__main__":
    unittest.main()
