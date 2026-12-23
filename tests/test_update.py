# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Unit tests for the optional `xlp update` CLI command and verification logic."""

from __future__ import annotations

import hashlib
import io
import json
import subprocess
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

from xlp import cli
from xlp.update import (
    ReleaseInfo,
    UpdateCheckResult,
    detect_install_environment,
    install_update,
    is_newer_version,
    is_trusted_github_url,
    parse_sha256sums,
    select_release,
)
from xlp.util import XLPError


class TestUpdateCLI(unittest.TestCase):
    def test_semver_ordering(self) -> None:
        self.assertTrue(is_newer_version("v0.3.0", "0.2.0"))
        self.assertTrue(is_newer_version("0.2.0", "0.2.0-beta.1"))
        self.assertFalse(is_newer_version("0.2.0-beta.1", "0.2.0"))
        self.assertTrue(is_newer_version("0.2.0-beta.10", "0.2.0-beta.2"))
        self.assertTrue(is_newer_version("0.2.0-rc.1", "0.2.0-beta.10"))
        self.assertFalse(is_newer_version("0.2.0", "0.2.0"))

    def test_trusted_github_url_and_sha256sums(self) -> None:
        self.assertTrue(
            is_trusted_github_url(
                "https://github.com/cook0001/XcodeLegacyPatcher/releases/download/v0.3.0/pkg.whl"
            )
        )
        self.assertTrue(is_trusted_github_url("https://objects.githubusercontent.com/assets/pkg.whl"))
        self.assertFalse(is_trusted_github_url("http://github.com/pkg.whl"))
        self.assertFalse(is_trusted_github_url("https://example.com/pkg.whl"))
        self.assertFalse(is_trusted_github_url("https://fakegithub.com/pkg.whl"))

        parsed = parse_sha256sums(
            "ABCD1234  xcode_legacy_patcher-0.3.0-py3-none-any.whl\n"
            "ef567890 *XcodeLegacyPatcher.dmg\n"
        )
        self.assertEqual(parsed["xcode_legacy_patcher-0.3.0-py3-none-any.whl"], "abcd1234")
        self.assertEqual(parsed["XcodeLegacyPatcher.dmg"], "ef567890")

    def test_select_release_filters_drafts_and_prereleases(self) -> None:
        releases = [
            {"tag_name": "v0.4.0-draft", "draft": True, "prerelease": False, "assets": []},
            {
                "tag_name": "v0.3.0-beta.2",
                "draft": False,
                "prerelease": True,
                "html_url": "https://github.com/cook0001/XcodeLegacyPatcher/releases/tag/v0.3.0-beta.2",
                "assets": [
                    {
                        "name": "xcode_legacy_patcher-0.3.0b2-py3-none-any.whl",
                        "browser_download_url": "https://github.com/cook0001/XcodeLegacyPatcher/releases/download/v0.3.0-beta.2/xcode_legacy_patcher-0.3.0b2-py3-none-any.whl",
                    },
                    {
                        "name": "SHA256SUMS.txt",
                        "browser_download_url": "https://github.com/cook0001/XcodeLegacyPatcher/releases/download/v0.3.0-beta.2/SHA256SUMS.txt",
                    },
                ],
            },
            {
                "tag_name": "v0.2.5",
                "draft": False,
                "prerelease": False,
                "html_url": "https://github.com/cook0001/XcodeLegacyPatcher/releases/tag/v0.2.5",
                "assets": [],
            },
        ]
        stable = select_release(releases, include_prereleases=False)
        self.assertIsNotNone(stable)
        assert stable is not None
        self.assertEqual(stable.version, "0.2.5")

        pre = select_release(releases, include_prereleases=True)
        self.assertIsNotNone(pre)
        assert pre is not None
        self.assertEqual(pre.version, "0.3.0-beta.2")
        self.assertEqual(pre.wheel_name, "xcode_legacy_patcher-0.3.0b2-py3-none-any.whl")

    def test_detect_install_environment(self) -> None:
        mode_bundle, reason_bundle = detect_install_environment(
            Path("/Applications/XcodeLegacyPatcher.app/Contents/Resources/xlp/xlp/update.py")
        )
        self.assertEqual(mode_bundle, "app_bundle")
        self.assertIsNotNone(reason_bundle)

        # Current repo checkout has .git
        mode_repo, reason_repo = detect_install_environment()
        self.assertEqual(mode_repo, "git_checkout")
        self.assertIsNotNone(reason_repo)

    def test_install_update_verifies_sha256_and_refuses_mismatch_or_checkout(self) -> None:
        wheel_bytes = b"fake-wheel-payload"
        good_hash = hashlib.sha256(wheel_bytes).hexdigest()
        release = ReleaseInfo(
            tag_name="v0.3.0",
            version="0.3.0",
            prerelease=False,
            html_url="https://github.com/cook0001/XcodeLegacyPatcher/releases/tag/v0.3.0",
            release_notes="",
            wheel_name="xcode_legacy_patcher-0.3.0-py3-none-any.whl",
            wheel_url="https://github.com/cook0001/XcodeLegacyPatcher/releases/download/v0.3.0/xcode_legacy_patcher-0.3.0-py3-none-any.whl",
            checksum_url="https://github.com/cook0001/XcodeLegacyPatcher/releases/download/v0.3.0/SHA256SUMS.txt",
        )

        blocked_res = UpdateCheckResult(
            current_version="0.2.0",
            latest=release,
            update_available=True,
            include_prereleases=False,
            install_mode="git_checkout",
            install_block_reason="Running from a git checkout.",
        )
        with self.assertRaises(XLPError):
            install_update(blocked_res)

        pip_res = UpdateCheckResult(
            current_version="0.2.0",
            latest=release,
            update_available=True,
            include_prereleases=False,
            install_mode="pip",
            install_block_reason=None,
        )

        def fake_fetch(url: str, **kwargs: object) -> bytes:
            if url.endswith("SHA256SUMS.txt"):
                return f"{good_hash}  xcode_legacy_patcher-0.3.0-py3-none-any.whl\n".encode("utf-8")
            return wheel_bytes

        with mock.patch("xlp.update._fetch_bytes", side_effect=fake_fetch), mock.patch(
            "xlp.update.run_cmd",
            return_value=subprocess.CompletedProcess(["pip"], 0, "", ""),
        ) as mocked_run:
            out = install_update(pip_res)
            self.assertTrue(out["updated"])
            self.assertEqual(out["to_version"], "0.3.0")
            self.assertEqual(out["sha256"], good_hash)
            mocked_run.assert_called_once()
            cmd = mocked_run.call_args[0][0]
            self.assertEqual(cmd[1:5], ["-m", "pip", "install", "--upgrade"])

        def bad_fetch(url: str, **kwargs: object) -> bytes:
            if url.endswith("SHA256SUMS.txt"):
                return f"{'0' * 64}  xcode_legacy_patcher-0.3.0-py3-none-any.whl\n".encode("utf-8")
            return wheel_bytes

        with mock.patch("xlp.update._fetch_bytes", side_effect=bad_fetch), mock.patch(
            "xlp.update.run_cmd"
        ) as mocked_run:
            with self.assertRaises(XLPError):
                install_update(pip_res)
            mocked_run.assert_not_called()

    def test_cli_update_check_json(self) -> None:
        sample = UpdateCheckResult(
            current_version="0.2.0",
            latest=ReleaseInfo(
                tag_name="v0.3.0",
                version="0.3.0",
                prerelease=False,
                html_url="https://github.com/cook0001/XcodeLegacyPatcher/releases/tag/v0.3.0",
                release_notes="Fixes",
                wheel_name="xcode_legacy_patcher-0.3.0-py3-none-any.whl",
                wheel_url="https://github.com/cook0001/XcodeLegacyPatcher/releases/download/v0.3.0/xcode_legacy_patcher-0.3.0-py3-none-any.whl",
                checksum_url="https://github.com/cook0001/XcodeLegacyPatcher/releases/download/v0.3.0/SHA256SUMS.txt",
            ),
            update_available=True,
            include_prereleases=False,
            install_mode="pip",
            install_block_reason=None,
        )
        buf = io.StringIO()
        with mock.patch("xlp.cli.check_for_update", return_value=sample), redirect_stdout(buf):
            rc = cli.main(["update", "--check", "--json"])
        self.assertEqual(rc, 0)
        payload = json.loads(buf.getvalue())
        self.assertTrue(payload["update_available"])
        self.assertEqual(payload["latest"]["version"], "0.3.0")


if __name__ == "__main__":
    unittest.main()
