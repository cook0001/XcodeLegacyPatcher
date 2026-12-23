# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Tests for Xcode .app/.xip source resolution, symlinked CLI launcher, and verify Metal checks."""

from __future__ import annotations

import io
import subprocess
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

from xlp import __version__
from xlp.cli import main as cli_main
from xlp.patch import is_prerelease_xcode
from xlp.util import REPO_ROOT, XLPError, resolve_xcode_source
from xlp.verify import verify_patched_xcode


class TestXcodeSourceResolution(unittest.TestCase):
    def test_accepts_valid_extracted_app(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            app = root / "Xcode.app"
            (app / "Contents").mkdir(parents=True)
            (app / "Contents/Info.plist").write_text("<plist/>", encoding="utf-8")

            resolved = resolve_xcode_source(app, root / "stage")
            self.assertEqual(resolved, app)

    def test_rejects_invalid_directory_and_file(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            empty_dir = root / "NotXcode.app"
            empty_dir.mkdir()
            with self.assertRaises(XLPError):
                resolve_xcode_source(empty_dir, root / "stage")

            bogus = root / "archive.tar"
            bogus.write_text("data", encoding="utf-8")
            with self.assertRaises(XLPError):
                resolve_xcode_source(bogus, root / "stage")

    def test_xip_reuses_cached_extraction_without_running_xip(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            xip = root / "Xcode_27.2.xip"
            xip.write_bytes(b"fake-xip")
            stage = root / "stage"
            cached_app = stage / "Xcode_27.2" / "Xcode.app"
            (cached_app / "Contents").mkdir(parents=True)
            (cached_app / "Contents/Info.plist").write_text("<plist/>", encoding="utf-8")

            with mock.patch("xlp.util.run_cmd") as mock_run:
                resolved = resolve_xcode_source(xip, stage)
            self.assertEqual(resolved, cached_app)
            mock_run.assert_not_called()

    def test_xip_invokes_expand_with_resolved_path_and_cwd(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            xip = root / "Xcode_27.2.xip"
            xip.write_bytes(b"fake-xip")
            stage = root / "stage"
            logs: list[str] = []

            def fake_run_cmd(cmd: list[str], *, cwd: Path | None = None, **_: object) -> subprocess.CompletedProcess[str]:
                self.assertEqual(cmd, ["/usr/bin/xip", "--expand", str(xip.resolve())])
                assert cwd is not None
                app = cwd / "Xcode-beta.app"
                (app / "Contents").mkdir(parents=True)
                (app / "Contents/Info.plist").write_text("<plist/>", encoding="utf-8")
                return subprocess.CompletedProcess(cmd, 0, "", "")

            with mock.patch("xlp.util.run_cmd", side_effect=fake_run_cmd):
                resolved = resolve_xcode_source(xip, stage, log=logs.append)

            self.assertEqual(resolved, stage / "Xcode_27.2" / "Xcode-beta.app")
            self.assertEqual(len(logs), 1)
            self.assertIn("Xcode_27.2.xip", logs[0])

    def test_xip_without_app_after_expand_raises(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            xip = root / "Broken.xip"
            xip.write_bytes(b"fake-xip")

            with mock.patch(
                "xlp.util.run_cmd",
                return_value=subprocess.CompletedProcess([], 0, "", ""),
            ):
                with self.assertRaises(XLPError):
                    resolve_xcode_source(xip, root / "stage")


class TestVerifyMetalAndLauncher(unittest.TestCase):
    def test_missing_metal_toolchain_emits_actionable_hint(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            xcode = Path(td) / "FakeXcode.app"
            dev = xcode / "Contents/Developer"
            ios_sdk = dev / "Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk"
            ios_sdk.mkdir(parents=True)
            (dev / "Toolchains/XcodeDefault.xctoolchain/usr/bin").mkdir(parents=True)
            (ios_sdk / "SDKSettings.plist").write_text(
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
                '<plist version="1.0"><dict><key>Version</key><string>27.2</string></dict></plist>\n',
                encoding="utf-8",
            )

            def fake_run_cmd(cmd: list[str], **_: object) -> subprocess.CompletedProcess[str]:
                if cmd[0] == "/usr/bin/xcrun" and "metal" in cmd:
                    return subprocess.CompletedProcess(
                        cmd,
                        1,
                        "",
                        "error: cannot execute tool 'metal' due to missing Metal Toolchain",
                    )
                if "-o" in cmd:
                    out = Path(cmd[cmd.index("-o") + 1])
                    out.write_bytes(b"stub")
                return subprocess.CompletedProcess(cmd, 0, "iOS 27.2\n", "")

            with mock.patch("xlp.verify.run_cmd", side_effect=fake_run_cmd):
                with mock.patch("xlp.verify.lipo_archs", return_value=["x86_64"]):
                    with mock.patch("xlp.verify.vtool_build_info", return_value=[]):
                        with redirect_stdout(io.StringIO()):
                            res = verify_patched_xcode(xcode, check_metal=True, as_json=False)
                            skipped = verify_patched_xcode(xcode, check_metal=False, as_json=False)

            metal_check = res["checks"]["ios_metal_shader_compile"]
            self.assertFalse(metal_check["ok"])
            self.assertEqual(
                metal_check["detail"]["hint"],
                "Run: xcodebuild -downloadComponent MetalToolchain",
            )
            self.assertFalse(res["all_ok"])
            self.assertNotIn("ios_metal_shader_compile", skipped["checks"])
            self.assertTrue(skipped["all_ok"])

    def test_symlinked_bin_launcher_runs_from_other_directory(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            link = Path(td) / "xlp"
            link.symlink_to(REPO_ROOT / "bin/xlp")
            proc = subprocess.run(
                [str(link), "--version"],
                cwd=td,
                text=True,
                capture_output=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertIn(f"xlp {__version__}", proc.stdout)

    def test_patch_progress_json_emits_structured_error_and_writes_log_file(self) -> None:
        import json
        from contextlib import redirect_stderr

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            log_path = root / "logs/session.log"
            err_buf = io.StringIO()
            with redirect_stderr(err_buf):
                rc = cli_main(
                    [
                        "patch",
                        "--base-xcode",
                        str(root / "MissingBase.app"),
                        "--target-xcode",
                        str(root / "MissingTarget.app"),
                        "--swift-toolchain",
                        str(root / "MissingSwift"),
                        "--output",
                        str(root / "Out.app"),
                        "--progress-json",
                        "--log-file",
                        str(log_path),
                    ]
                )
            self.assertEqual(rc, 2)
            lines = [ln for ln in err_buf.getvalue().splitlines() if ln.strip()]
            self.assertEqual(len(lines), 1)
            event = json.loads(lines[0])
            self.assertEqual(event["event"], "error")
            self.assertEqual(event["phase"], "validate")
            self.assertIn("Invalid base Xcode bundle", event["message"])
            self.assertTrue(log_path.exists())
            log_text = log_path.read_text(encoding="utf-8")
            self.assertIn("[ERROR]", log_text)
            self.assertIn("Invalid base Xcode bundle", log_text)

    def test_is_prerelease_xcode_detection(self) -> None:
        self.assertTrue(
            is_prerelease_xcode(
                Path("/tmp/Xcode_27.3_beta_2.xip"),
                Path("/tmp/Xcode-beta.app"),
                {"CFBundleName": "Xcode"},
                {"ProductBuildVersion": "27C5035i"},
            )
        )
        self.assertTrue(
            is_prerelease_xcode(
                Path("/tmp/Xcode.app"),
                Path("/tmp/Xcode.app"),
                {"CFBundleName": "Xcode"},
                {"ProductBuildVersion": "27C5035i"},
            )
        )
        self.assertTrue(
            is_prerelease_xcode(
                Path("/tmp/Xcode_27.2_Release_Candidate.xip"),
                Path("/tmp/Xcode.app"),
                {"CFBundleName": "Xcode"},
                {"ProductBuildVersion": "27B48"},
            )
        )
        self.assertFalse(
            is_prerelease_xcode(
                Path("/tmp/Xcode_27.2.xip"),
                Path("/tmp/Xcode.app"),
                {"CFBundleName": "Xcode"},
                {"ProductBuildVersion": "27B52"},
            )
        )
        self.assertFalse(
            is_prerelease_xcode(
                Path("/tmp/Xcode_27.xip"),
                Path("/tmp/Xcode.app"),
                {"CFBundleName": "Xcode"},
                {"ProductBuildVersion": "27A266a"},
            )
        )


if __name__ == "__main__":
    unittest.main()
