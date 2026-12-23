# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Unit tests for SDKSettings and platform metadata patching."""

from __future__ import annotations

import json
import plistlib
import tempfile
import unittest
from pathlib import Path

from xlp.sdk import strip_unsupported_sdk_archs, transplant_platform_sdk


class TestSDKMetadata(unittest.TestCase):
    def test_strip_unsupported_sdk_archs_updates_plist_and_json(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            sdk = Path(td) / "iPhoneOS.sdk"
            sdk.mkdir()
            payload = {
                "CanonicalName": "iphoneos27.2",
                "Version": "27.2",
                "SupportedTargets": {
                    "iphoneos": {
                        "Archs": ["arm64e", "arm64", "arm64e.x1"],
                    }
                },
            }
            with (sdk / "SDKSettings.plist").open("wb") as fh:
                plistlib.dump(payload, fh)
            (sdk / "SDKSettings.json").write_text(json.dumps(payload), encoding="utf-8")

            removed = strip_unsupported_sdk_archs(sdk)
            self.assertEqual(removed, ["arm64e.x1"])

            with (sdk / "SDKSettings.plist").open("rb") as fh:
                plist_after = plistlib.load(fh)
            json_after = json.loads((sdk / "SDKSettings.json").read_text(encoding="utf-8"))

            self.assertEqual(plist_after["SupportedTargets"]["iphoneos"]["Archs"], ["arm64e", "arm64"])
            self.assertEqual(json_after["SupportedTargets"]["iphoneos"]["Archs"], ["arm64e", "arm64"])

    def test_runtime_gated_transplant_preserves_runtime_version_and_stamps_target_metadata(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            base_xcode = root / "Base.app"
            tgt_xcode = root / "Target.app"

            for app, ver, build in ((base_xcode, "26.5", "23F73"), (tgt_xcode, "27.2", "24B8118")):
                plat = app / "Contents/Developer/Platforms/iPhoneOS.platform"
                sdk = plat / "Developer/SDKs/iPhoneOS.sdk"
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
                            "CanonicalName": f"iphoneos{ver}",
                            "Version": ver,
                            "SupportedTargets": {"iphoneos": {"Archs": ["arm64", "arm64e.x1"]}},
                        },
                        fh,
                    )
                with (sdk / "System/Library/CoreServices/SystemVersion.plist").open("wb") as fh:
                    plistlib.dump({"ProductVersion": ver, "ProductBuildVersion": build}, fh)

            res = transplant_platform_sdk(
                patched_xcode=base_xcode,
                target_xcode=tgt_xcode,
                platform_name="iPhoneOS.platform",
                spoof_dt_xcode=("2720", "27B52"),
                install_macro_adapter=False,
            )
            self.assertEqual(res.sdk_version, "27.2")
            self.assertEqual(res.product_build, "24B8118")

            plat = base_xcode / "Contents/Developer/Platforms/iPhoneOS.platform"
            with (plat / "Info.plist").open("rb") as fh:
                pinfo = plistlib.load(fh)
            with (plat / "version.plist").open("rb") as fh:
                pver = plistlib.load(fh)
            with (plat / "Developer/SDKs/iPhoneOS.sdk/System/Library/CoreServices/SystemVersion.plist").open("rb") as fh:
                sv = plistlib.load(fh)

            # Host runtime-matching fields preserved for DVTDownloads destination eligibility:
            self.assertEqual(pinfo["Version"], "26.5")
            self.assertEqual(pver["ProductBuildVersion"], "23F73")
            self.assertEqual(sv["ProductBuildVersion"], "23F73")
            # Apple-private flags disabled for upstream swift.org compiler compatibility:
            self.assertEqual(pinfo["OverrideProperties"]["SDK_STAT_CACHE_ENABLE"], "NO")
            self.assertEqual(pinfo["OverrideProperties"]["SWIFT_EMIT_LOC_STRINGS"], "NO")
            # Target SDK/platform/Xcode metadata stamped for archives:
            self.assertEqual(pinfo["AdditionalInfo"]["DTPlatformVersion"], "27.2")
            self.assertEqual(pinfo["AdditionalInfo"]["DTPlatformBuild"], "24B8118")
            self.assertEqual(pinfo["AdditionalInfo"]["DTSDKBuild"], "24B8118")
            self.assertEqual(pinfo["AdditionalInfo"]["DTXcode"], "2720")
            self.assertEqual(pinfo["AdditionalInfo"]["DTXcodeBuild"], "27B52")


if __name__ == "__main__":
    unittest.main()
