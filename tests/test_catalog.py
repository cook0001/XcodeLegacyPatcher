# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Unit and integrity tests for the Xcode-to-Swift compatibility catalog."""

from __future__ import annotations

import io
import json
import unittest
from contextlib import redirect_stdout
from pathlib import Path

from xlp.catalog import find_toolchain, load_catalog, match_xcode_rule
from xlp.cli import main as cli_main
from xlp.util import REPO_ROOT


class TestCompatibilityCatalog(unittest.TestCase):
    def test_app_and_package_catalogs_are_identical(self) -> None:
        app_cat = REPO_ROOT / "app/XcodeLegacyPatcher/Resources/compatibility.json"
        pkg_cat = REPO_ROOT / "xlp/compatibility.json"
        self.assertTrue(app_cat.is_file())
        self.assertTrue(pkg_cat.is_file())
        self.assertEqual(app_cat.read_text(encoding="utf-8"), pkg_cat.read_text(encoding="utf-8"))

    def test_all_rules_reference_valid_toolchains_and_https_links(self) -> None:
        catalog = load_catalog()
        toolchains = catalog["toolchains"]
        rules = catalog["xcode_rules"]
        self.assertGreaterEqual(len(toolchains), 13)
        self.assertGreaterEqual(len(rules), 14)

        for tc in toolchains:
            self.assertTrue(tc["pkg_url"].startswith("https://download.swift.org/"))
            self.assertTrue(tc["release_url"].startswith("https://github.com/swiftlang/swift/releases/tag/"))
            self.assertIsInstance(tc["size_bytes"], int)
            self.assertGreater(tc["size_bytes"], 1_000_000_000)
            if tc["swift_version"].startswith("6.4."):
                sha = tc["sha256"]
                self.assertIsInstance(sha, str)
                self.assertEqual(len(sha), 64)

        for rule in rules:
            tc = find_toolchain(catalog, rule["recommended_swift"])
            self.assertIsNotNone(tc, f"Missing toolchain for {rule['xcode_prefix']}")
            self.assertTrue(rule["release_notes_url"].startswith("https://developer.apple.com/"))
            self.assertTrue(rule["apple_download_url"].startswith("https://"))
            self.assertIn(rule["status"], ("verified", "prerelease_verified", "mapped"))

    def test_specific_prefix_matching_precedes_shorter_prefixes(self) -> None:
        catalog = load_catalog()
        cases = [
            ("27.3", "6.4.3", True),
            ("27.2", "6.4.2", False),
            ("27.1", "6.4.1", False),
            ("27.0", "6.4.0", False),
            ("27.9", "6.4.3", False),
            ("26.6", "6.3.3", False),
            ("26.5", "6.3.2", False),
            ("26.4.1", "6.3.1", False),
            ("26.4", "6.3", False),
            ("26.3", "6.2.4", False),
            ("26.2", "6.2.3", False),
            ("26.1.1", "6.2.2", False),
            ("26.1", "6.2.1", False),
            ("26.0.1", "6.2", False),
            ("26.0", "6.2", False),
            ("16.4", "6.1.2", False),
            ("16.3", "6.1", False),
            ("16.0", "6.0", False),
            ("16.9", "6.1.2", False),
            ("15.4", "5.10.1", False),
            ("15.2", "5.9.2", False),
            ("15.0.1", "5.9", False),
            ("15.0", "5.9", False),
            ("15.9", "5.10.1", False),
        ]
        for xcode_ver, expected_swift, expected_pre in cases:
            rule = match_xcode_rule(catalog, xcode_ver)
            self.assertIsNotNone(rule, xcode_ver)
            assert rule is not None
            self.assertEqual(rule["recommended_swift"], expected_swift, xcode_ver)
            self.assertEqual(bool(rule["prerelease"]), expected_pre, xcode_ver)

    def test_cli_catalog_json_and_text(self) -> None:
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = cli_main(["catalog", "--xcode", "27.3", "--json"])
        self.assertEqual(rc, 0)
        payload = json.loads(buf.getvalue())
        self.assertEqual(len(payload["entries"]), 1)
        entry = payload["entries"][0]
        self.assertEqual(entry["xcode"]["xcode_prefix"], "27.3")
        self.assertTrue(entry["xcode"]["prerelease"])
        self.assertEqual(entry["toolchain"]["swift_version"], "6.4.3")
        self.assertEqual(len(entry["toolchain"]["sha256"]), 64)

        text_buf = io.StringIO()
        with redirect_stdout(text_buf):
            rc = cli_main(["catalog", "--series", "27"])
        self.assertEqual(rc, 0)
        text = text_buf.getvalue()
        self.assertIn("Xcode 27.3 Beta 2 [Pre-Release]", text)
        self.assertIn("Xcode 27.2", text)
        self.assertIn("https://download.swift.org/", text)

        series15_buf = io.StringIO()
        with redirect_stdout(series15_buf):
            rc = cli_main(["catalog", "--series", "15"])
        self.assertEqual(rc, 0)
        self.assertIn("Xcode 15.4", series15_buf.getvalue())

    def test_docs_compatibility_covers_all_catalog_versions(self) -> None:
        catalog = load_catalog()
        doc_text = (REPO_ROOT / "docs/compatibility.md").read_text(encoding="utf-8")
        for tc in catalog["toolchains"]:
            self.assertIn(tc["pkg_url"], doc_text)
            self.assertIn(tc["release_url"], doc_text)
            if tc["sha256"]:
                self.assertIn(tc["sha256"], doc_text)
        for rule in catalog["xcode_rules"]:
            if rule["xcode_prefix"].endswith("."):
                continue
            self.assertIn(rule["display_name"], doc_text)
            self.assertIn(rule["release_notes_url"], doc_text)
            self.assertIn(rule["apple_download_url"], doc_text)


if __name__ == "__main__":
    unittest.main()
