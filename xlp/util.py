# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Shared filesystem, plist, Mach-O, and subprocess utilities."""

from __future__ import annotations

import ctypes
import os
import plistlib
import shutil
import stat
import subprocess
import sys
from collections.abc import Callable
from pathlib import Path
from typing import Any


REPO_ROOT = Path(__file__).resolve().parent.parent
NATIVE_DIR = REPO_ROOT / "native"

_CLONE_NOFOLLOW = 0x0001
_CLONE_NOOWNERCOPY = 0x0002
_LIBC = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
_LIBC.clonefile.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint32]
_LIBC.clonefile.restype = ctypes.c_int


class XLPError(RuntimeError):
    """Actionable failure during inspection or patching."""


def run_cmd(
    cmd: list[str],
    *,
    cwd: Path | None = None,
    env: dict[str, str] | None = None,
    check: bool = True,
) -> subprocess.CompletedProcess[str]:
    proc = subprocess.run(
        cmd,
        cwd=str(cwd) if cwd else None,
        env=env,
        text=True,
        capture_output=True,
    )
    if check and proc.returncode != 0:
        detail = (proc.stderr or proc.stdout).strip()
        raise XLPError(f"Command failed ({proc.returncode}): {' '.join(cmd)}\n{detail}")
    return proc


def read_plist(path: Path) -> dict[str, Any]:
    with path.open("rb") as fh:
        data = plistlib.load(fh)
    if not isinstance(data, dict):
        raise XLPError(f"Expected dictionary plist at {path}")
    return data


def write_plist(path: Path, data: dict[str, Any], *, fmt: plistlib.PlistFormat | None = None) -> None:
    ensure_writable(path)
    if fmt is None:
        fmt = detect_plist_format(path)
    tmp = path.with_suffix(path.suffix + ".xlp.tmp")
    with tmp.open("wb") as fh:
        plistlib.dump(data, fh, fmt=fmt, sort_keys=True)
    os.replace(tmp, path)


def detect_plist_format(path: Path) -> plistlib.PlistFormat:
    if path.exists():
        with path.open("rb") as fh:
            magic = fh.read(8)
        if magic.startswith(b"bplist00"):
            return plistlib.FMT_BINARY
    return plistlib.FMT_XML


def ensure_writable(path: Path) -> None:
    if path.exists() and not path.is_symlink():
        mode = path.stat().st_mode
        if not (mode & stat.S_IWUSR):
            os.chmod(path, mode | stat.S_IWUSR)


def make_tree_writable(root: Path) -> None:
    if not root.exists():
        return
    for dirpath, dirnames, filenames in os.walk(root):
        dp = Path(dirpath)
        ensure_writable(dp)
        for name in filenames:
            ensure_writable(dp / name)


def clone_tree(src: Path, dst: Path, *, overwrite: bool = False) -> None:
    """Copy a file or directory tree using APFS kernel clonefile(2) when supported."""
    if not src.exists() and not src.is_symlink():
        raise XLPError(f"Source path does not exist: {src}")
    if dst.exists() or dst.is_symlink():
        if not overwrite:
            raise XLPError(f"Destination already exists (pass --force to replace): {dst}")
        remove_path(dst)
    dst.parent.mkdir(parents=True, exist_ok=True)
    # Single-syscall APFS CoW directory/file clone (preserves symlinks, assigns current user ownership).
    rc = _LIBC.clonefile(
        os.fsencode(src),
        os.fsencode(dst),
        _CLONE_NOFOLLOW | _CLONE_NOOWNERCOPY,
    )
    if rc == 0:
        return
    # Fallback for cross-volume copies (EXDEV) or non-APFS filesystems (ENOTSUP).
    proc = subprocess.run(["/bin/cp", "-cR", str(src), str(dst)], text=True, capture_output=True)
    if proc.returncode != 0:
        run_cmd(["/bin/cp", "-R", str(src), str(dst)])


def remove_path(path: Path) -> None:
    if path.is_symlink() or path.is_file():
        ensure_writable(path)
        path.unlink()
    elif path.is_dir():
        def _on_error(func: Any, p: str, _exc: Any) -> None:
            target = Path(p)
            ensure_writable(target.parent)
            ensure_writable(target)
            func(p)

        if sys.version_info >= (3, 12):
            shutil.rmtree(path, onexc=_on_error)
        else:
            shutil.rmtree(path, onerror=_on_error)


def lipo_archs(path: Path) -> list[str]:
    if not path.exists() or path.is_dir():
        return []
    proc = subprocess.run(["/usr/bin/lipo", "-archs", str(path)], text=True, capture_output=True)
    if proc.returncode != 0:
        return []
    return proc.stdout.strip().split()


def vtool_build_info(path: Path) -> list[dict[str, str]]:
    if not path.exists() or path.is_dir():
        return []
    proc = subprocess.run(["/usr/bin/vtool", "-show-build", str(path)], text=True, capture_output=True)
    if proc.returncode != 0:
        return []
    entries: list[dict[str, str]] = []
    cur: dict[str, str] = {}
    for line in proc.stdout.splitlines():
        stripped = line.strip()
        if stripped.startswith("Load command"):
            if cur:
                entries.append(cur)
                cur = {}
        elif stripped.startswith("platform "):
            cur["platform"] = stripped.split(None, 1)[1].strip()
        elif stripped.startswith("minos "):
            cur["minos"] = stripped.split(None, 1)[1].strip()
        elif stripped.startswith("sdk "):
            cur["sdk"] = stripped.split(None, 1)[1].strip()
        elif stripped.startswith("tool "):
            cur["tool"] = stripped.split(None, 1)[1].strip()
        elif stripped.startswith("version ") and "tool" in cur:
            cur["tool_version"] = stripped.split(None, 1)[1].strip()
    if cur:
        entries.append(cur)
    return entries


def otool_linked_dylibs(path: Path) -> list[tuple[str, bool]]:
    """Return list of (install_name, is_weak) for a Mach-O binary."""
    proc = subprocess.run(["/usr/bin/otool", "-l", str(path)], text=True, capture_output=True)
    if proc.returncode != 0:
        return []
    results: list[tuple[str, bool]] = []
    current_cmd: str | None = None
    for line in proc.stdout.splitlines():
        s = line.strip()
        if s.startswith("cmd "):
            current_cmd = s.split(None, 1)[1].strip()
        elif s.startswith("name ") and current_cmd in (
            "LC_LOAD_DYLIB",
            "LC_LOAD_WEAK_DYLIB",
            "LC_REEXPORT_DYLIB",
            "LC_LAZY_LOAD_DYLIB",
        ):
            name = s[len("name ") :].split(" (offset", 1)[0].strip()
            results.append((name, current_cmd == "LC_LOAD_WEAK_DYLIB"))
    return results


def parse_version_tuple(version: str) -> tuple[int, ...]:
    parts: list[int] = []
    for token in version.strip().split("."):
        num = ""
        for ch in token:
            if ch.isdigit():
                num += ch
            else:
                break
        if num:
            parts.append(int(num))
    return tuple(parts) or (0,)


def _find_xcode_app(directory: Path) -> Path | None:
    if not directory.is_dir():
        return None
    for candidate in sorted(directory.glob("*.app")):
        if candidate.is_dir() and (candidate / "Contents/Info.plist").exists():
            return candidate
    return None


def resolve_xcode_source(
    source: Path,
    staging_dir: Path,
    *,
    log: Callable[[str], None] | None = None,
) -> Path:
    """Accept either an extracted Xcode .app bundle or a .xip archive.

    For .xip inputs, expands into `staging_dir / source.stem` via `/usr/bin/xip --expand`
    (reusing an already-extracted .app bundle if present) and returns the .app path.
    """
    if source.is_dir():
        if (source / "Contents/Info.plist").exists():
            return source
        raise XLPError(f"Directory is not a valid Xcode bundle (missing Contents/Info.plist): {source}")

    if source.is_file() and source.suffix.lower() == ".xip":
        extract_dir = staging_dir / source.stem
        existing = _find_xcode_app(extract_dir)
        if existing is not None:
            return existing
        extract_dir.mkdir(parents=True, exist_ok=True)
        if log is not None:
            log(f"Expanding {source.name} into {extract_dir}...")
        run_cmd(["/usr/bin/xip", "--expand", str(source.resolve())], cwd=extract_dir)
        extracted = _find_xcode_app(extract_dir)
        if extracted is None:
            raise XLPError(f"No valid Xcode .app bundle found after expanding {source}")
        return extracted

    raise XLPError(f"Unsupported Xcode input (expected .app bundle or .xip archive): {source}")
