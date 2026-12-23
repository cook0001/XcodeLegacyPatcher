# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""YAML-safe TBD v4 patcher for stripping unsupported target architectures (e.g. arm64e.x1)."""

from __future__ import annotations

import os
import re
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

from .util import ensure_writable


# Matches flow sequences like: targets: [ arm64e-ios, arm64e.x1-ios ]
# including multi-line wrapped flow lists across indented continuation lines.
_TARGETS_FLOW_RE = re.compile(
    r"(targets:\s*\[)([^\]]*)(\])",
    re.MULTILINE,
)

# Matches an entire YAML document section (e.g., exports/reexports entry) whose
# targets list becomes empty after removing unsupported architectures.
_TARGET_TOKEN_RE = re.compile(r"^arm64e\.x1(?:-[A-Za-z0-9_.]+)?$")


@dataclass(frozen=True)
class TBDStripResult:
    files_scanned: int
    files_patched: int
    entries_removed: int


def strip_unsupported_targets_text(
    content: str,
    *,
    unsupported_prefixes: tuple[str, ...] = ("arm64e.x1",),
) -> tuple[str, int]:
    """Remove unsupported architecture targets from TBD v4 flow lists.

    Preserves surrounding YAML formatting, line wrapping, and all supported
    targets (`arm64`, `arm64e`, `x86_64`, `x86_64h`, etc.). Returns
    `(patched_text, removed_token_count)`.
    """
    if not any(prefix in content for prefix in unsupported_prefixes):
        return content, 0

    removed_total = 0

    def _is_unsupported(token: str) -> bool:
        cleaned = token.strip().strip("'\"")
        for prefix in unsupported_prefixes:
            if cleaned == prefix or cleaned.startswith(prefix + "-"):
                return True
        return False

    def _rewrite_flow(match: re.Match[str]) -> str:
        nonlocal removed_total
        head, body, tail = match.group(1), match.group(2), match.group(3)
        raw_tokens = [tok.strip() for tok in body.split(",") if tok.strip()]
        kept = [tok for tok in raw_tokens if not _is_unsupported(tok)]
        removed = len(raw_tokens) - len(kept)
        if removed == 0:
            return match.group(0)
        removed_total += removed
        if not kept:
            return f"{head} {tail}"
        return f"{head} {', '.join(kept)} {tail}"

    patched = _TARGETS_FLOW_RE.sub(_rewrite_flow, content)
    if removed_total == 0:
        return content, 0

    # If any sub-section inside exports/reexports/undefineds had ONLY arm64e.x1
    # targets, its `targets: [ ]` list would be empty and rejected by libtapi.
    # Drop those empty-target list items cleanly.
    if "targets: [ ]" in patched:
        patched = _drop_empty_target_blocks(patched)

    return patched, removed_total


def _drop_empty_target_blocks(text: str) -> str:
    """Remove YAML sequence items (`- targets: [ ] ...`) whose targets list became empty."""
    lines = text.splitlines(keepends=True)
    out: list[str] = []
    i = 0
    n = len(lines)
    while i < n:
        line = lines[i]
        stripped = line.lstrip(" ")
        if stripped.startswith("- targets:") and "[ ]" in stripped:
            indent = len(line) - len(stripped)
            i += 1
            # Skip indented child properties belonging to this sequence element.
            while i < n:
                nxt = lines[i]
                nxt_stripped = nxt.lstrip(" ")
                if not nxt_stripped.strip():
                    i += 1
                    continue
                nxt_indent = len(nxt) - len(nxt_stripped)
                if nxt_indent > indent or (nxt_indent == indent and not nxt_stripped.startswith("- ") and not nxt_stripped.startswith("---") and not nxt_stripped.startswith("...")):
                    if nxt_indent <= indent and ":" in nxt_stripped:
                        break
                    i += 1
                else:
                    break
            continue
        out.append(line)
        i += 1
    return "".join(out)


def _patch_one_tbd(path: Path, unsupported_prefixes: tuple[str, ...]) -> tuple[bool, int]:
    if path.is_symlink() or not path.is_file():
        return False, 0
    raw = path.read_bytes()
    if not any(p.encode("ascii") in raw for p in unsupported_prefixes):
        return False, 0
    text = raw.decode("utf-8", errors="surrogateescape")
    patched, removed = strip_unsupported_targets_text(
        text, unsupported_prefixes=unsupported_prefixes
    )
    if removed == 0 or patched == text:
        return False, 0
    ensure_writable(path)
    path.write_bytes(patched.encode("utf-8", errors="surrogateescape"))
    return True, removed


def patch_sdk_tbds(
    sdk_root: Path,
    *,
    unsupported_prefixes: tuple[str, ...] = ("arm64e.x1",),
    max_workers: int | None = None,
) -> TBDStripResult:
    """Strip unsupported architecture targets from all .tbd files under `sdk_root`."""
    tbd_paths: list[Path] = []
    for dirpath, _, filenames in os.walk(sdk_root):
        for fname in filenames:
            if fname.endswith(".tbd"):
                p = Path(dirpath) / fname
                if not p.is_symlink():
                    tbd_paths.append(p)

    workers = max_workers or min(16, (os.cpu_count() or 4) * 2)
    files_patched = 0
    entries_removed = 0
    with ThreadPoolExecutor(max_workers=workers) as pool:
        futures = [pool.submit(_patch_one_tbd, p, unsupported_prefixes) for p in tbd_paths]
        for fut in futures:
            did_patch, removed = fut.result()
            if did_patch:
                files_patched += 1
                entries_removed += removed

    return TBDStripResult(
        files_scanned=len(tbd_paths),
        files_patched=files_patched,
        entries_removed=entries_removed,
    )
