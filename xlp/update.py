# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Optional, user-initiated GitHub Releases update checker and installer for `xlp`."""

from __future__ import annotations

import dataclasses
import hashlib
import json
import re
import ssl
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Optional

from . import __version__
from .util import XLPError, run_cmd

GITHUB_REPOSITORY = "cook0001/XcodeLegacyPatcher"
TRUSTED_DOWNLOAD_HOSTS = ("github.com", "githubusercontent.com")

_CORE_NUM_RE = re.compile(r"^(\d+)")


@dataclasses.dataclass(frozen=True)
class ReleaseInfo:
    tag_name: str
    version: str
    prerelease: bool
    html_url: str
    release_notes: str
    wheel_name: Optional[str]
    wheel_url: Optional[str]
    checksum_url: Optional[str]


@dataclasses.dataclass(frozen=True)
class UpdateCheckResult:
    current_version: str
    latest: Optional[ReleaseInfo]
    update_available: bool
    include_prereleases: bool
    install_mode: str
    install_block_reason: Optional[str]

    def to_dict(self) -> dict[str, Any]:
        return {
            "current_version": self.current_version,
            "update_available": self.update_available,
            "include_prereleases": self.include_prereleases,
            "install_mode": self.install_mode,
            "install_block_reason": self.install_block_reason,
            "latest": dataclasses.asdict(self.latest) if self.latest else None,
        }


def parse_semver(raw: str) -> tuple[tuple[int, ...], Optional[tuple[str, ...]]]:
    """Parse a SemVer string (stripping optional leading `v` and build metadata)."""
    trimmed = raw.strip()
    if trimmed.startswith("v") or trimmed.startswith("V"):
        trimmed = trimmed[1:]
    without_build = trimmed.split("+", 1)[0]
    if "-" in without_build:
        core_str, pre_str = without_build.split("-", 1)
    else:
        core_str, pre_str = without_build, ""

    core_parts: list[int] = []
    for part in core_str.split("."):
        m = _CORE_NUM_RE.match(part)
        if m:
            core_parts.append(int(m.group(1)))

    prerelease = tuple(p for p in pre_str.split(".") if p) if pre_str else None
    return tuple(core_parts), prerelease


def _compare_prerelease(lhs: tuple[str, ...], rhs: tuple[str, ...]) -> int:
    for a, b in zip(lhs, rhs):
        if a == b:
            continue
        a_is_num = a.isdigit()
        b_is_num = b.isdigit()
        if a_is_num and b_is_num:
            ai, bi = int(a), int(b)
            return -1 if ai < bi else 1
        if a_is_num and not b_is_num:
            return -1
        if not a_is_num and b_is_num:
            return 1
        return -1 if a < b else 1
    if len(lhs) < len(rhs):
        return -1
    if len(lhs) > len(rhs):
        return 1
    return 0


def compare_versions(lhs: str, rhs: str) -> int:
    """Compare two SemVer versions; returns -1, 0, or 1."""
    a_core, a_pre = parse_semver(lhs)
    b_core, b_pre = parse_semver(rhs)
    max_len = max(len(a_core), len(b_core))
    for i in range(max_len):
        av = a_core[i] if i < len(a_core) else 0
        bv = b_core[i] if i < len(b_core) else 0
        if av < bv:
            return -1
        if av > bv:
            return 1

    if a_pre is None and b_pre is None:
        return 0
    if a_pre is None and b_pre is not None:
        return 1
    if a_pre is not None and b_pre is None:
        return -1
    assert a_pre is not None and b_pre is not None
    return _compare_prerelease(a_pre, b_pre)


def is_newer_version(candidate: str, current: str) -> bool:
    return compare_versions(candidate, current) > 0


def is_trusted_github_url(url: str) -> bool:
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme.lower() != "https" or not parsed.hostname:
        return False
    host = parsed.hostname.lower()
    return host == "github.com" or host == "githubusercontent.com" or host.endswith(".githubusercontent.com")


def parse_sha256sums(text: str) -> dict[str, str]:
    mapping: dict[str, str] = {}
    for line in text.splitlines():
        trimmed = line.strip()
        if not trimmed:
            continue
        parts = trimmed.split(None, 1)
        if len(parts) != 2:
            continue
        digest = parts[0].lower()
        filename = parts[1].strip().lstrip("*")
        mapping[filename] = digest
    return mapping


def _release_from_payload(payload: dict[str, Any]) -> ReleaseInfo:
    tag_name = str(payload.get("tag_name") or "")
    version = tag_name[1:] if tag_name.startswith("v") else tag_name
    assets = payload.get("assets") or []
    wheel_name: Optional[str] = None
    wheel_url: Optional[str] = None
    checksum_url: Optional[str] = None

    for asset in assets:
        if not isinstance(asset, dict):
            continue
        name = str(asset.get("name") or "")
        dl_url = asset.get("browser_download_url")
        if not isinstance(dl_url, str) or not dl_url:
            continue
        if name.lower().endswith(".whl") and wheel_url is None:
            wheel_name = name
            wheel_url = dl_url
        elif name.upper() == "SHA256SUMS.TXT":
            checksum_url = dl_url

    html_url = str(payload.get("html_url") or f"https://github.com/{GITHUB_REPOSITORY}/releases")
    body = str(payload.get("body") or "")
    return ReleaseInfo(
        tag_name=tag_name,
        version=version,
        prerelease=bool(payload.get("prerelease", False)),
        html_url=html_url,
        release_notes=body,
        wheel_name=wheel_name,
        wheel_url=wheel_url,
        checksum_url=checksum_url,
    )


def select_release(releases: list[dict[str, Any]], *, include_prereleases: bool) -> Optional[ReleaseInfo]:
    eligible: list[ReleaseInfo] = []
    for item in releases:
        if not isinstance(item, dict):
            continue
        if item.get("draft"):
            continue
        if not include_prereleases and item.get("prerelease"):
            continue
        rel = _release_from_payload(item)
        if rel.tag_name:
            eligible.append(rel)

    if not eligible:
        return None

    best = eligible[0]
    for candidate in eligible[1:]:
        if compare_versions(candidate.version, best.version) > 0:
            best = candidate
    return best


def detect_install_environment(package_file: Optional[Path] = None) -> tuple[str, Optional[str]]:
    resolved = (package_file or Path(__file__)).resolve()
    path_str = resolved.as_posix()
    if ".app/Contents/Resources/xlp" in path_str:
        return (
            "app_bundle",
            "This xlp engine is bundled inside XcodeLegacyPatcher.app. Update using the macOS app updater instead.",
        )
    repo_root = resolved.parent.parent
    if (repo_root / ".git").exists():
        return (
            "git_checkout",
            "Running from a git checkout. Update with `git pull` instead of `xlp update --install`.",
        )
    return ("pip", None)


def _fetch_bytes(url: str, *, accept: Optional[str] = None, timeout: float = 20.0, require_trusted_github: bool = False) -> bytes:
    if require_trusted_github and not is_trusted_github_url(url):
        raise XLPError(f"Refusing untrusted download URL: {url}")

    headers = {"User-Agent": f"xlp/{__version__}"}
    if accept:
        headers["Accept"] = accept
    req = urllib.request.Request(url, headers=headers)
    ctx = ssl.create_default_context()
    with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
        final_url = resp.geturl()
        if require_trusted_github and final_url and not is_trusted_github_url(final_url):
            raise XLPError(f"Download redirected to untrusted host: {final_url}")
        return resp.read()


def check_for_update(
    *,
    include_prereleases: bool = False,
    current_version: str = __version__,
    repo: str = GITHUB_REPOSITORY,
    timeout: float = 20.0,
) -> UpdateCheckResult:
    install_mode, block_reason = detect_install_environment()
    if include_prereleases:
        api_urls = [f"https://api.github.com/repos/{repo}/releases?per_page=20"]
    else:
        api_urls = []
        if repo.lower() == GITHUB_REPOSITORY.lower():
            api_urls.append("https://updates.patchcraft.dev/xlp/releases/latest")
        api_urls.append(f"https://api.github.com/repos/{repo}/releases/latest")

    raw: bytes | None = None
    last_http_err: urllib.error.HTTPError | None = None
    last_url_err: urllib.error.URLError | None = None
    used_url = api_urls[-1]
    for api_url in api_urls:
        used_url = api_url
        try:
            raw = _fetch_bytes(api_url, accept="application/vnd.github+json", timeout=timeout)
            break
        except urllib.error.HTTPError as exc:
            last_http_err = exc
            if api_url != api_urls[-1]:
                continue
            if exc.code == 404:
                return UpdateCheckResult(
                    current_version=current_version,
                    latest=None,
                    update_available=False,
                    include_prereleases=include_prereleases,
                    install_mode=install_mode,
                    install_block_reason=block_reason,
                )
            raise XLPError(f"GitHub returned HTTP {exc.code} while checking for updates ({used_url}).") from exc
        except urllib.error.URLError as exc:
            last_url_err = exc
            if api_url != api_urls[-1]:
                continue
            raise XLPError(f"Failed to check GitHub Releases for updates: {exc.reason}") from exc
    if raw is None:
        if last_http_err is not None:
            raise XLPError(f"GitHub returned HTTP {last_http_err.code} while checking for updates ({used_url}).") from last_http_err
        raise XLPError(f"Failed to check GitHub Releases for updates: {last_url_err}")

    try:
        decoded = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise XLPError(f"Invalid JSON from GitHub Releases API: {exc}") from exc

    if include_prereleases:
        if not isinstance(decoded, list):
            raise XLPError("Unexpected GitHub Releases response format (expected list).")
        latest = select_release(decoded, include_prereleases=True)
    else:
        if not isinstance(decoded, dict):
            raise XLPError("Unexpected GitHub Release response format (expected object).")
        latest = None if decoded.get("draft") else _release_from_payload(decoded)

    update_available = bool(latest and is_newer_version(latest.version, current_version))
    return UpdateCheckResult(
        current_version=current_version,
        latest=latest,
        update_available=update_available,
        include_prereleases=include_prereleases,
        install_mode=install_mode,
        install_block_reason=block_reason,
    )


def sha256_file(path: Path) -> str:
    hasher = hashlib.sha256()
    with path.open("rb") as fh:
        while True:
            chunk = fh.read(1024 * 1024)
            if not chunk:
                break
            hasher.update(chunk)
    return hasher.hexdigest().lower()


def install_update(result: UpdateCheckResult, *, timeout: float = 60.0) -> dict[str, Any]:
    if result.install_mode != "pip":
        raise XLPError(result.install_block_reason or f"Cannot self-update in install mode '{result.install_mode}'.")

    latest = result.latest
    if latest is None or not result.update_available:
        return {"updated": False, "version": result.current_version}

    if not latest.wheel_url or not latest.wheel_name:
        raise XLPError(
            f"Release {latest.tag_name} does not attach a Python wheel (.whl). "
            f"Install manually from {latest.html_url}"
        )
    if not latest.checksum_url:
        raise XLPError(
            f"Release {latest.tag_name} is missing SHA256SUMS.txt; refusing unverified CLI self-update."
        )

    if not is_trusted_github_url(latest.wheel_url):
        raise XLPError(f"Refusing untrusted wheel URL: {latest.wheel_url}")
    if not is_trusted_github_url(latest.checksum_url):
        raise XLPError(f"Refusing untrusted checksum URL: {latest.checksum_url}")

    try:
        sums_bytes = _fetch_bytes(latest.checksum_url, timeout=timeout, require_trusted_github=True)
    except urllib.error.URLError as exc:
        raise XLPError(f"Failed to download SHA256SUMS.txt: {exc}") from exc

    sums = parse_sha256sums(sums_bytes.decode("utf-8", errors="replace"))
    expected_sha256 = sums.get(latest.wheel_name)
    if not expected_sha256:
        raise XLPError(
            f"SHA256SUMS.txt for {latest.tag_name} does not contain an entry for {latest.wheel_name}; "
            "refusing unverified CLI self-update."
        )

    with tempfile.TemporaryDirectory(prefix="xlp_update_") as td:
        wheel_path = Path(td) / latest.wheel_name
        try:
            wheel_bytes = _fetch_bytes(latest.wheel_url, timeout=timeout, require_trusted_github=True)
        except urllib.error.URLError as exc:
            raise XLPError(f"Failed to download {latest.wheel_name}: {exc}") from exc

        wheel_path.write_bytes(wheel_bytes)
        actual_sha256 = sha256_file(wheel_path)
        if actual_sha256 != expected_sha256.lower():
            raise XLPError(
                f"SHA-256 mismatch for {latest.wheel_name}: expected {expected_sha256}, got {actual_sha256}."
            )

        run_cmd([sys.executable, "-m", "pip", "install", "--upgrade", "--no-deps", str(wheel_path)])

    return {
        "updated": True,
        "from_version": result.current_version,
        "to_version": latest.version,
        "wheel": latest.wheel_name,
        "sha256": actual_sha256,
    }
