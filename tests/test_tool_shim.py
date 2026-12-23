# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Unit tests for the native xlp_tool_shim Apple-private flag filter."""

from __future__ import annotations

import os
import platform
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

from xlp.toolchain import install_tool_flag_shim


class TestToolFlagShim(unittest.TestCase):
    def test_strips_apple_private_flags_and_preserves_argv0(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            bin_dir = Path(td)
            # Compiled Mach-O target so execv() preserves argv[0] accurately
            # (kernel rewrites $0 to the script path for #! scripts).
            probe_c = bin_dir / "probe.c"
            probe_c.write_text(
                '#include <stdio.h>\n'
                'int main(int argc, char **argv) {\n'
                '    for (int i = 0; i < argc; i++) printf("%s\\n", argv[i]);\n'
                '    return 0;\n'
                '}\n',
                encoding="utf-8",
            )
            real = bin_dir / "swift-driver"
            subprocess.run(
                ["/usr/bin/clang", "-O2", str(probe_c), "-o", str(real)],
                check=True,
                capture_output=True,
            )
            os.symlink("swift-driver", bin_dir / "swiftc")

            install_tool_flag_shim(bin_dir=bin_dir, binary_name="swift-driver", arch=platform.machine())
            self.assertTrue((bin_dir / "swift-driver.real").exists())
            self.assertTrue((bin_dir / "swift-driver").stat().st_mode & stat.S_IXUSR)

            proc = subprocess.run(
                [
                    str(bin_dir / "swiftc"),
                    "-target",
                    "arm64-apple-ios27.2",
                    "-emit-localized-strings",
                    "-emit-localized-strings-path",
                    "/tmp/loc",
                    "-Xcc",
                    "-ivfsstatcache",
                    "-Xcc",
                    "/tmp/cache.sdkstatcache",
                    "-ivfsstatcache",
                    "/tmp/direct.sdkstatcache",
                    "-O",
                    "App.swift",
                ],
                text=True,
                capture_output=True,
                check=True,
            )
            lines = proc.stdout.splitlines()
            # Invoked via swiftc symlink -> argv[0] preserved as .../swiftc
            self.assertTrue(lines[0].endswith("/swiftc"), f"Expected swiftc argv[0], got {lines[0]}")
            self.assertEqual(
                lines[1:],
                ["-target", "arm64-apple-ios27.2", "-O", "App.swift"],
            )


if __name__ == "__main__":
    unittest.main()
