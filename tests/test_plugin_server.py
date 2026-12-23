# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Integration test for the native Seatbelt-safe xlp_plugin_server adapter."""

from __future__ import annotations

import json
import platform
import struct
import subprocess
import tempfile
import unittest
from pathlib import Path

from xlp.sdk import compile_plugin_server_adapter
from xlp.util import lipo_archs


def _active_host_swift_dir() -> Path:
    proc = subprocess.run(["/usr/bin/xcode-select", "-p"], text=True, capture_output=True, check=False)
    dev_dir = Path(proc.stdout.strip()) if proc.returncode == 0 and proc.stdout.strip() else Path("/Applications/Xcode.app/Contents/Developer")
    return dev_dir / "Platforms/iPhoneOS.platform/Developer/usr/lib/swift/host"


HOST_SWIFT_DIR = _active_host_swift_dir()
HOST_ARCH = platform.machine()


@unittest.skipUnless(
    (HOST_SWIFT_DIR / "libSwiftInProcPluginServer.dylib").exists()
    and HOST_ARCH in lipo_archs(HOST_SWIFT_DIR / "libSwiftInProcPluginServer.dylib"),
    "Requires local Xcode iPhoneOS host Swift libs for current CPU architecture",
)
class TestPluginServerAdapter(unittest.TestCase):
    def _send(self, proc: subprocess.Popen[bytes], payload: dict) -> dict:
        assert proc.stdin is not None and proc.stdout is not None
        body = json.dumps(payload).encode("utf-8")
        proc.stdin.write(struct.pack("<Q", len(body)) + body)
        proc.stdin.flush()
        hdr = proc.stdout.read(8)
        self.assertEqual(len(hdr), 8, "Expected 8-byte response frame header")
        n = struct.unpack("<Q", hdr)[0]
        raw = proc.stdout.read(n)
        return json.loads(raw.decode("utf-8"))

    def test_capability_and_synthetic_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            # Place compiled binary at usr/bin/swift-plugin-server next to symlinked usr/lib/swift/host
            # so @loader_path/../lib/swift/host resolves identically to a patched Xcode bundle.
            root = Path(td)
            (root / "usr/bin").mkdir(parents=True)
            (root / "usr/lib/swift").mkdir(parents=True)
            (root / "usr/lib/swift/host").symlink_to(HOST_SWIFT_DIR)
            out_bin = root / "usr/bin/swift-plugin-server"
            compile_plugin_server_adapter(
                host_swift_dir=HOST_SWIFT_DIR,
                output_binary=out_bin,
                arch=HOST_ARCH,
            )

            proc = subprocess.Popen(
                [str(out_bin)],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            try:
                cap = self._send(proc, {"getCapability": {}})
                self.assertIn("getCapabilityResult", cap)
                self.assertIn(
                    "load-plugin-library",
                    cap["getCapabilityResult"]["capability"]["features"],
                )

                fallback = self._send(
                    proc,
                    {
                        "expandFreestandingMacro": {
                            "macro": {
                                "moduleName": "SwiftUIMacros",
                                "typeName": "EntryTypeCheckMacro",
                            }
                        }
                    },
                )
                self.assertEqual(
                    fallback["expandFreestandingMacroResult"]["expandedSource"],
                    "()",
                )
            finally:
                if proc.stdin is not None:
                    proc.stdin.close()
                if proc.stdout is not None:
                    proc.stdout.close()
                if proc.stderr is not None:
                    proc.stderr.close()
                proc.wait(timeout=5)


if __name__ == "__main__":
    unittest.main()
