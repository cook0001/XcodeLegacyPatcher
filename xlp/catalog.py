# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Xcode-to-Swift compatibility catalog loader and `xlp catalog` CLI formatter."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

from .util import REPO_ROOT, XLPError


def catalog_path() -> Path:
    packaged = Path(__file__).resolve().parent / "compatibility.json"
    if packaged.is_file():
        return packaged
    fallback = REPO_ROOT / "app/XcodeLegacyPatcher/Resources/compatibility.json"
    if fallback.is_file():
        return fallback
    raise XLPError("Compatibility catalog (compatibility.json) not found.")


def load_catalog() -> dict[str, Any]:
    path = catalog_path()
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise XLPError(f"Failed to load compatibility catalog at {path}: {exc}") from exc
    if not isinstance(data, dict) or "toolchains" not in data or "xcode_rules" not in data:
        raise XLPError(f"Invalid compatibility catalog schema at {path}")
    return data


def match_xcode_rule(catalog: dict[str, Any], xcode_version: str) -> dict[str, Any] | None:
    cleaned = xcode_version.strip()
    for rule in catalog.get("xcode_rules", []):
        prefix = str(rule.get("xcode_prefix", ""))
        if prefix and cleaned.startswith(prefix):
            return rule
    return None


def find_toolchain(catalog: dict[str, Any], swift_version: str) -> dict[str, Any] | None:
    for tc in catalog.get("toolchains", []):
        if str(tc.get("swift_version")) == swift_version:
            return tc
    return None


def _format_size(size_bytes: int | None) -> str:
    if not size_bytes:
        return "unknown"
    return f"{size_bytes / 1_073_741_824.0:.2f} GiB"


def run_catalog(
    *,
    xcode_version: str | None = None,
    series: str | None = None,
    prerelease_only: bool = False,
    as_json: bool = False,
) -> dict[str, Any]:
    catalog = load_catalog()
    toolchains_by_ver = {
        str(tc["swift_version"]): tc for tc in catalog.get("toolchains", [])
    }

    if xcode_version:
        rule = match_xcode_rule(catalog, xcode_version)
        if rule is None:
            raise XLPError(f"No compatibility rule matched Xcode version '{xcode_version}'.")
        rules = [rule]
    else:
        rules = [
            r
            for r in catalog.get("xcode_rules", [])
            if not str(r.get("xcode_prefix", "")).endswith(".")
        ]
        if series:
            rules = [r for r in rules if str(r.get("xcode_prefix", "")).startswith(f"{series}.")]
        if prerelease_only:
            rules = [r for r in rules if bool(r.get("prerelease", False))]

    entries: list[dict[str, Any]] = []
    for rule in rules:
        tc = toolchains_by_ver.get(str(rule.get("recommended_swift", "")))
        entries.append({"xcode": rule, "toolchain": tc})

    payload = {
        "schema_version": catalog.get("schema_version", 1),
        "references": catalog.get("references", {}),
        "entries": entries,
    }

    if as_json:
        print(json.dumps(payload, indent=2))
        return payload

    if not entries:
        print("No matching catalog entries.")
        return payload

    for item in entries:
        rule = item["xcode"]
        tc = item["toolchain"] or {}
        name = rule.get("display_name") or f"Xcode {rule.get('xcode_prefix')}"
        build = rule.get("latest_build") or "-"
        status = rule.get("status", "mapped")
        pre = " [Pre-Release]" if rule.get("prerelease") else ""
        archs = "/".join(rule.get("architectures") or [])
        print(f"{name}{pre} (build {build}, iOS {rule.get('ios_sdk', '-')}, archs={archs}) — status: {status}")
        print(
            f"  Swift required:  {rule.get('recommended_swift')} "
            f"(Xcode ships {rule.get('xcode_swift', '-')}; base Xcode: {rule.get('recommended_base_xcode', '-')})"
        )
        if tc.get("pkg_url"):
            print(f"  Swift .pkg:      {tc['pkg_url']} ({_format_size(tc.get('size_bytes'))})")
        if tc.get("sha256"):
            print(f"  Swift SHA-256:   {tc['sha256']}")
        if tc.get("release_url"):
            print(f"  Swift release:   {tc['release_url']}")
        if rule.get("release_notes_url"):
            print(f"  Xcode notes:     {rule['release_notes_url']}")
        if rule.get("apple_download_url"):
            print(f"  Xcode .xip:      {rule['apple_download_url']}")
        if rule.get("notes"):
            print(f"  Notes:           {rule['notes']}")
        print()

    refs = catalog.get("references", {})
    if refs:
        print("Reference Portals:")
        for key, url in refs.items():
            print(f"  {key}: {url}")

    return payload
