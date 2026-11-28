"""Command-line interface for XcodeLegacyPatcher (`xlp`)."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from . import __version__
from .audit import run_audit
from .device import format_install_instructions, stage_device_support
from .host_gate import patch_xcode_host_gate
from .patch import build_patched_xcode
from .sdk import ALL_PLATFORMS
from .toolchain import overlay_hybrid_toolchain, resolve_swift_source
from .util import XLPError, resolve_xcode_source
from .verify import audit_archive, verify_patched_xcode


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="xlp",
        description="XcodeLegacyPatcher: newer Xcode SDKs, hybrid x86_64 toolchains, device DDIs, and older-macOS host patching.",
    )
    parser.add_argument("--version", action="version", version=f"xlp {__version__}")
    sub = parser.add_subparsers(dest="command", required=True)

    # audit
    p_audit = sub.add_parser("audit", help="Audit host OS, base Xcode, target Xcode, and Swift toolchain")
    p_audit.add_argument("--base-xcode", type=Path, default=Path("/Applications/Xcode.app"))
    p_audit.add_argument("--target-xcode", type=Path, default=None, help="Path to target Xcode .app bundle or .xip archive")
    p_audit.add_argument("--swift-toolchain", type=Path, default=None, help="Path to swift.org .xctoolchain dir or .pkg installer")
    p_audit.add_argument("--json", action="store_true", dest="as_json")

    # patch
    p_patch = sub.add_parser(
        "patch",
        help="Build an APFS CoW-cloned Xcode combining base host binaries + target SDKs + hybrid Swift toolchain",
    )
    p_patch.add_argument("--base-xcode", type=Path, default=Path("/Applications/Xcode.app"))
    p_patch.add_argument("--target-xcode", type=Path, required=True, help="Path to target Xcode .app bundle or .xip archive")
    p_patch.add_argument(
        "--swift-toolchain",
        type=Path,
        required=True,
        help="Path to unpacked swift.org .xctoolchain directory or .pkg installer",
    )
    p_patch.add_argument("--output", type=Path, required=True, help="Output path for cloned Xcode .app")
    p_patch.add_argument(
        "--platforms",
        nargs="+",
        default=list(ALL_PLATFORMS),
        help="Subset of .platform names to transplant (defaults to all 10 platforms)",
    )
    p_patch.add_argument(
        "--spoof-xcode-metadata",
        action="store_true",
        help="Set target DTXcode/DTXcodeBuild in platform AdditionalInfo (keeps Xcode.app Info.plist untouched)",
    )
    p_patch.add_argument(
        "--no-macro-adapter",
        action="store_true",
        help="Skip installing the Seatbelt-safe in-process Swift macro plugin adapter",
    )
    p_patch.add_argument("--force", action="store_true", help="Overwrite existing output bundle")

    # toolchain
    p_tc = sub.add_parser(
        "toolchain",
        help="Build a standalone compiler-only hybrid .xctoolchain (for ~/Library/Developer/Toolchains)",
    )
    p_tc.add_argument("--base-xcode", type=Path, default=Path("/Applications/Xcode.app"))
    p_tc.add_argument("--target-xcode", type=Path, required=True, help="Path to target Xcode .app bundle or .xip archive")
    p_tc.add_argument("--swift-toolchain", type=Path, required=True, help="Path to swift.org .xctoolchain dir or .pkg installer")
    p_tc.add_argument("--output", type=Path, required=True, help="Output .xctoolchain path")
    p_tc.add_argument("--identifier", default="org.xcodelegacypatcher.swift.6.4.2")
    p_tc.add_argument("--display-name", default="XcodeLegacy Swift 6.4.2 (Compiler-Only)")

    # device-support
    p_dev = sub.add_parser(
        "device-support",
        help="Safely stage CandidateDDIs and audit universal MobileDevice.pkg without overwriting x86_64 CoreDevice.framework",
    )
    p_dev.add_argument("--target-xcode", type=Path, required=True, help="Path to target Xcode .app bundle or .xip archive")
    p_dev.add_argument("--stage-dir", type=Path, required=True)

    # host-patch
    p_host = sub.add_parser(
        "host-patch",
        help="Patch a newer Xcode to launch on an older macOS version (same CPU architecture)",
    )
    p_host.add_argument("--source-xcode", type=Path, required=True, help="Path to source Xcode .app bundle or .xip archive")
    p_host.add_argument("--output", type=Path, required=True)
    p_host.add_argument("--min-os", default=None, help="Target LSMinimumSystemVersion (defaults to current host OS)")
    p_host.add_argument(
        "--disable-intelligence-plugins",
        action="store_true",
        help="Quarantine IDEIntelligence* plugins into Contents/PlugIns.xlp-disabled",
    )
    p_host.add_argument(
        "--resign-adhoc",
        action="store_true",
        help="Re-sign patched Xcode ad-hoc (warning: strips Apple private entitlements)",
    )
    p_host.add_argument("--force", action="store_true")

    # verify
    p_ver = sub.add_parser("verify", help="Verify a patched Xcode bundle or audit a built .xcarchive/.app")
    group = p_ver.add_mutually_exclusive_group(required=True)
    group.add_argument("--xcode", type=Path, help="Patched Xcode.app bundle to test")
    group.add_argument("--archive", type=Path, help="Built .xcarchive or .app bundle to inspect")
    p_ver.add_argument("--expect-sdk", default=None, help="Expected SDK version string in xcodebuild -showsdks")
    p_ver.add_argument("--skip-metal", action="store_true", help="Skip iOS Metal shader compilation check")
    p_ver.add_argument("--json", action="store_true", dest="as_json")

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)

    try:
        if args.command == "audit":
            run_audit(
                base_xcode=args.base_xcode,
                target_xcode=args.target_xcode,
                swift_toolchain=args.swift_toolchain,
                as_json=args.as_json,
            )
            return 0

        if args.command == "patch":
            summary = build_patched_xcode(
                base_xcode=args.base_xcode,
                target_xcode=args.target_xcode,
                swift_source=args.swift_toolchain,
                output_xcode=args.output,
                platforms=tuple(args.platforms),
                spoof_xcode_metadata=args.spoof_xcode_metadata,
                install_macro_adapter=not args.no_macro_adapter,
                force=args.force,
            )
            print(
                f"Built patched Xcode at {summary.output_xcode}\n"
                f"  Base:      Xcode {summary.base_version}\n"
                f"  SDKs from: Xcode {summary.target_version}\n"
                f"  Toolchain: {summary.toolchain.swift_version} "
                f"({summary.toolchain.bins_overlaid} bins overlaid, "
                f"{summary.toolchain.target_dirs_synced} target runtime dirs synced)"
            )
            for p in summary.platforms:
                print(
                    f"  Platform {p.platform_name:<26} SDK {p.sdk_version:<5} build={p.product_build:<8} "
                    f"tbds={p.tbd_result.files_patched}/{p.tbd_result.files_scanned} "
                    f"macro_adapter={'yes' if p.plugin_server_installed else 'no'}"
                )
            if summary.spoof_dt_xcode:
                print(f"  Platform AdditionalInfo DTXcode={summary.spoof_dt_xcode[0]} DTXcodeBuild={summary.spoof_dt_xcode[1]}")
            print(f"  Manifest:  {summary.manifest_path}")
            return 0

        if args.command == "toolchain":
            import tempfile

            with tempfile.TemporaryDirectory(prefix="xlp_tc_") as td:
                td_path = Path(td)
                target_root = resolve_xcode_source(
                    args.target_xcode,
                    td_path,
                    log=lambda msg: print(f"[xlp] {msg}", file=sys.stderr, flush=True),
                )
                swift_root = resolve_swift_source(args.swift_toolchain, td_path)
                res = overlay_hybrid_toolchain(
                    base_toolchain=args.base_xcode / "Contents/Developer/Toolchains/XcodeDefault.xctoolchain",
                    swift_toolchain=swift_root,
                    target_toolchain=target_root / "Contents/Developer/Toolchains/XcodeDefault.xctoolchain",
                    output_toolchain=args.output,
                    standalone_identifier=args.identifier,
                    display_name=args.display_name,
                )
            print(
                f"Built standalone hybrid toolchain at {res.output_dir}\n"
                f"  Identifier: {res.identifier}\n"
                f"  Swift:      {res.swift_version}\n"
                f"  Bins:       {res.bins_overlaid} overlaid, {res.target_dirs_synced} target lib dirs synced"
            )
            return 0

        if args.command == "device-support":
            plan = stage_device_support(
                target_xcode=args.target_xcode,
                stage_dir=args.stage_dir,
            )
            print(format_install_instructions(plan))
            return 0

        if args.command == "host-patch":
            res = patch_xcode_host_gate(
                source_xcode=args.source_xcode,
                output_xcode=args.output,
                target_min_os=args.min_os,
                disable_intelligence_plugins=args.disable_intelligence_plugins,
                resign_adhoc=args.resign_adhoc,
                force=args.force,
            )
            print(
                f"Patched host OS gate at {res.output_xcode}\n"
                f"  LSMinimumSystemVersion: {res.original_min_os} -> {res.patched_min_os} (Mach-O minos {res.macho_minos})\n"
                f"  Quarantined plugins:    {len(res.quarantined_plugins)}\n"
                f"  Re-signed ad-hoc:       {res.resigned}"
            )
            if res.missing_required_private_frameworks:
                print("  WARNING: missing required PrivateFrameworks on this host:")
                for item in res.missing_required_private_frameworks:
                    print(f"    - {item['binary']} -> {item['framework']}")
            return 0

        if args.command == "verify":
            if args.xcode:
                res = verify_patched_xcode(
                    args.xcode,
                    expected_sdk_prefix=args.expect_sdk,
                    check_metal=not args.skip_metal,
                    as_json=args.as_json,
                )
                return 0 if res["all_ok"] else 1
            audit_archive(args.archive, as_json=args.as_json)
            return 0

    except XLPError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
