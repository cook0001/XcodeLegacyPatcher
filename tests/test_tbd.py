# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Unit tests for TBD v4 target stripping."""

from __future__ import annotations

import os
import stat
import tempfile
import unittest
from pathlib import Path

from xlp.tbd import patch_sdk_tbds, strip_unsupported_targets_text


class TestTBDStripping(unittest.TestCase):
    def test_single_line_ios_targets(self) -> None:
        src = (
            "--- !tapi-tbd\n"
            "tbd-version:     4\n"
            "targets:         [ arm64e-ios, arm64e.x1-ios ]\n"
            "install-name:    '/System/Library/Frameworks/Foundation.framework/Foundation'\n"
            "...\n"
        )
        out, removed = strip_unsupported_targets_text(src)
        self.assertEqual(removed, 1)
        self.assertIn("targets:         [ arm64e-ios ]", out)
        self.assertNotIn("arm64e.x1", out)

    def test_multiline_macos_targets(self) -> None:
        src = (
            "--- !tapi-tbd\n"
            "tbd-version:     4\n"
            "targets:         [ x86_64-macos, x86_64-maccatalyst, arm64e-macos, arm64e-maccatalyst,\n"
            "                   arm64e.x1-macos, arm64e.x1-maccatalyst ]\n"
            "...\n"
        )
        out, removed = strip_unsupported_targets_text(src)
        self.assertEqual(removed, 2)
        self.assertNotIn("arm64e.x1", out)
        self.assertIn("x86_64-macos, x86_64-maccatalyst, arm64e-macos, arm64e-maccatalyst", out)

    def test_drops_x1_only_export_block(self) -> None:
        src = (
            "--- !tapi-tbd\n"
            "tbd-version: 4\n"
            "targets: [ arm64e-ios, arm64e.x1-ios ]\n"
            "exports:\n"
            "  - targets: [ arm64e.x1-ios ]\n"
            "    symbols: [ _x1_only_symbol ]\n"
            "  - targets: [ arm64e-ios, arm64e.x1-ios ]\n"
            "    symbols: [ _shared_symbol ]\n"
            "...\n"
        )
        out, removed = strip_unsupported_targets_text(src)
        self.assertEqual(removed, 3)
        self.assertNotIn("_x1_only_symbol", out)
        self.assertIn("_shared_symbol", out)
        self.assertNotIn("targets: [ ]", out)

    def test_patch_sdk_tbds_handles_readonly_and_symlinks(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            real_tbd = root / "libSystem.B.tbd"
            real_tbd.write_text(
                "--- !tapi-tbd\ntargets: [ arm64e-ios, arm64e.x1-ios ]\n...\n",
                encoding="utf-8",
            )
            os.chmod(real_tbd, 0o444)
            link_tbd = root / "libSystem.tbd"
            os.symlink("libSystem.B.tbd", link_tbd)

            res = patch_sdk_tbds(root)
            self.assertEqual(res.files_scanned, 1)
            self.assertEqual(res.files_patched, 1)
            self.assertEqual(res.entries_removed, 1)
            self.assertTrue(link_tbd.is_symlink())
            self.assertNotIn("arm64e.x1", real_tbd.read_text(encoding="utf-8"))
            self.assertTrue(real_tbd.stat().st_mode & stat.S_IWUSR)


if __name__ == "__main__":
    unittest.main()
