# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

"""Command-line interface for XcodeLegacyPatcher (`xlp`)."""

from __future__ import annotations

import argparse
import datetime
import json
import sys
import traceback
from pathlib import Path
from typing import Any

from . import __version__
from .audit import run_audit
from .catalog import run_catalog
from .device import format_install_instructions, stage_device_support
from .host_gate import patch_xcode_host_gate
from .patch import build_patched_xcode
from .sdk import (
    ALL_PLATFORMS,
    add_sdks_to_xcode,
    list_all_installed_sdks,
    remove_sdk_from_xcode,
    set_default_sdk,
)
from .toolchain import overlay_hybrid_toolchain, resolve_swift_source
from .update import check_for_update, install_update
from .util import XLPError, resolve_xcode_source
from .verify import audit_archive, verify_patched_xcode


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="xlp",
        description="XcodeLegacyPatcher: newer Xcode SDKs, hybrid x86_64 toolchains, device DDIs, and older-macOS host patching.",
    )
    parser.add_argument("--version", action="version", version=f"xlp {__version__}")
    sub = parser.add_subparsers(dest="command", required=True)

    common = argparse.ArgumentParser(add_help=False)
    common.add_argument(
        "--log-file",
        type=Path,
        default=None,
        help="Append timestamped execution and error logs to this file",
    )

    # audit
    p_audit = sub.add_parser("audit", parents=[common], help="Audit host OS, base Xcode, target Xcode, and Swift toolchain")
    p_audit.add_argument("--base-xcode", type=Path, default=Path("/Applications/Xcode.app"))
    p_audit.add_argument("--target-xcode", type=Path, default=None, help="Path to target Xcode .app bundle or .xip archive")
    p_audit.add_argument("--swift-toolchain", type=Path, default=None, help="Path to swift.org .xctoolchain dir or .pkg installer")
    p_audit.add_argument("--json", action="store_true", dest="as_json")

    # catalog
    p_cat = sub.add_parser(
        "catalog",
        parents=[common],
        help="Show the Xcode-to-Swift compatibility catalog with official reference and download links",
    )
    p_cat.add_argument("--xcode", default=None, help="Look up a specific Xcode version (e.g. 27.3, 27.2, 26.6, 16.4, 15.4)")
    p_cat.add_argument("--series", choices=["27", "26", "16", "15"], default=None, help="Filter to Xcode 27.x, 26.x, 16.x, or 15.x entries")
    p_cat.add_argument("--prerelease", action="store_true", help="Show only pre-release Xcode beta entries")
    p_cat.add_argument("--json", action="store_true", dest="as_json")

    # patch
    p_patch = sub.add_parser(
        "patch",
        parents=[common],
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
        "--extra-sdk",
        action="append",
        type=Path,
        default=[],
        help="Additional SDK source to stack (.app, .xip, standalone .sdk dir, or .tar.*/.zip archive); repeatable",
    )
    p_patch.add_argument(
        "--replace-base-sdks",
        action="store_true",
        help="Replace base Xcode SDKs instead of keeping them alongside target SDKs",
    )
    p_patch.add_argument(
        "--default-sdk-version",
        default=None,
        help="Override which installed SDK version becomes the default unversioned <Platform>.sdk symlink",
    )
    p_patch.add_argument(
        "--keep-base-toolchain",
        action="store_true",
        help="Preserve base Xcode's original toolchain side-by-side as a selectable .xctoolchain",
    )
    p_patch.add_argument(
        "--spoof-xcode-metadata",
        action="store_true",
        help="Set target DTXcode/DTXcodeBuild in platform AdditionalInfo and bundle metadata",
    )
    p_patch.add_argument(
        "--no-patch-bundle-version",
        action="store_true",
        help="Keep Xcode.app Contents/Info.plist and Contents/version.plist untouched (leaves xcodebuild -version at base version)",
    )
    p_patch.add_argument(
        "--no-macro-adapter",
        action="store_true",
        help="Skip installing the Seatbelt-safe in-process Swift macro plugin adapter",
    )
    p_patch.add_argument("--force", action="store_true", help="Overwrite existing output bundle")
    p_patch.add_argument(
        "--progress-json",
        action="store_true",
        help="Emit newline-delimited JSON progress and error events on stderr",
    )

    # sdk (incremental multi-SDK management)
    p_sdk = sub.add_parser(
        "sdk",
        parents=[common],
        help="List, add, remove, or switch default stacked SDKs inside a patched Xcode bundle",
    )
    sdk_sub = p_sdk.add_subparsers(dest="sdk_command", required=True)

    p_sdk_list = sdk_sub.add_parser("list", parents=[common], help="List installed SDKs per platform")
    p_sdk_list.add_argument("--xcode", type=Path, required=True, help="Path to Xcode .app bundle")
    p_sdk_list.add_argument("--platforms", nargs="+", default=list(ALL_PLATFORMS))
    p_sdk_list.add_argument("--json", action="store_true", dest="as_json")

    p_sdk_add = sdk_sub.add_parser("add", parents=[common], help="Add SDKs from Xcode .app/.xip or standalone .sdk/archive")
    p_sdk_add.add_argument("--xcode", type=Path, required=True, help="Patched Xcode .app bundle to update")
    p_sdk_add.add_argument(
        "--source",
        action="append",
        type=Path,
        required=True,
        help="SDK source (.app, .xip, standalone .sdk dir, folder of .sdk dirs, or .tar.*/.zip archive); repeatable",
    )
    p_sdk_add.add_argument("--platforms", nargs="+", default=list(ALL_PLATFORMS))
    p_sdk_add.add_argument("--set-default", action="store_true", help="Make added SDK(s) the active default symlink")
    p_sdk_add.add_argument("--force", action="store_true", help="Overwrite an existing SDK version if already installed")
    p_sdk_add.add_argument("--progress-json", action="store_true", help="Emit newline-delimited JSON progress on stderr")
    p_sdk_add.add_argument("--json", action="store_true", dest="as_json")

    p_sdk_rm = sdk_sub.add_parser("remove", parents=[common], help="Remove a stacked SDK version from a patched Xcode")
    p_sdk_rm.add_argument("--xcode", type=Path, required=True, help="Patched Xcode .app bundle to update")
    p_sdk_rm.add_argument("--version", required=True, help="SDK version or canonical name (e.g. 26.5, iphoneos18.5)")
    p_sdk_rm.add_argument("--platforms", nargs="+", default=list(ALL_PLATFORMS))
    p_sdk_rm.add_argument("--json", action="store_true", dest="as_json")

    p_sdk_def = sdk_sub.add_parser("set-default", parents=[common], help="Switch the default <Platform>.sdk symlink")
    p_sdk_def.add_argument("--xcode", type=Path, required=True, help="Patched Xcode .app bundle to update")
    p_sdk_def.add_argument("--version", required=True, help="Installed SDK version or canonical name")
    p_sdk_def.add_argument("--platforms", nargs="+", default=list(ALL_PLATFORMS))
    p_sdk_def.add_argument("--json", action="store_true", dest="as_json")

    # toolchain
    p_tc = sub.add_parser(
        "toolchain",
        parents=[common],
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
        parents=[common],
        help="Safely stage CandidateDDIs and audit universal MobileDevice.pkg without overwriting x86_64 CoreDevice.framework",
    )
    p_dev.add_argument("--target-xcode", type=Path, required=True, help="Path to target Xcode .app bundle or .xip archive")
    p_dev.add_argument("--stage-dir", type=Path, required=True)

    # host-patch
    p_host = sub.add_parser(
        "host-patch",
        parents=[common],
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
    p_ver = sub.add_parser("verify", parents=[common], help="Verify a patched Xcode bundle or audit a built .xcarchive/.app")
    group = p_ver.add_mutually_exclusive_group(required=True)
    group.add_argument("--xcode", type=Path, help="Patched Xcode.app bundle to test")
    group.add_argument("--archive", type=Path, help="Built .xcarchive or .app bundle to inspect")
    p_ver.add_argument(
        "--expect-sdk",
        action="append",
        default=[],
        help="Expected SDK version/name string in xcodebuild -showsdks (repeatable)",
    )
    p_ver.add_argument("--skip-metal", action="store_true", help="Skip iOS Metal shader compilation check")
    p_ver.add_argument("--json", action="store_true", dest="as_json")

    # update
    p_upd = sub.add_parser(
        "update",
        parents=[common],
        help="Check for or install a verified xlp CLI update from GitHub Releases",
    )
    p_upd.add_argument("--check", action="store_true", help="Check for available updates without installing (default)")
    p_upd.add_argument("--install", action="store_true", help="Download, SHA-256 verify, and install the latest wheel via pip")
    p_upd.add_argument("--prerelease", action="store_true", help="Include GitHub pre-releases when checking")
    p_upd.add_argument("--json", action="store_true", dest="as_json")

    return parser


def _append_log(log_file: Path | None, level: str, message: str) -> None:
    if log_file is None:
        return
    log_file.parent.mkdir(parents=True, exist_ok=True)
    ts = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    with log_file.open("a", encoding="utf-8") as fh:
        fh.write(f"[{ts}] [{level}] {message}\n")


def main(argv: list[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)
    log_file: Path | None = getattr(args, "log_file", None)
    _append_log(log_file, "INFO", f"Starting xlp {__version__} command={args.command}")

    try:
        if args.command == "audit":
            run_audit(
                base_xcode=args.base_xcode,
                target_xcode=args.target_xcode,
                swift_toolchain=args.swift_toolchain,
                as_json=args.as_json,
            )
            _append_log(log_file, "INFO", "audit completed")
            return 0

        if args.command == "catalog":
            run_catalog(
                xcode_version=args.xcode,
                series=args.series,
                prerelease_only=args.prerelease,
                as_json=args.as_json,
            )
            _append_log(log_file, "INFO", "catalog completed")
            return 0

        if args.command == "patch":
            def _on_progress(event: dict[str, Any]) -> None:
                _append_log(log_file, "INFO", json.dumps(event))
                if args.progress_json:
                    print(json.dumps(event), file=sys.stderr, flush=True)
                elif event.get("event") == "progress" and "message" in event:
                    print(f"[xlp] {event['message']}", file=sys.stderr, flush=True)

            summary = build_patched_xcode(
                base_xcode=args.base_xcode,
                target_xcode=args.target_xcode,
                swift_source=args.swift_toolchain,
                output_xcode=args.output,
                platforms=tuple(args.platforms),
                extra_sdk_sources=tuple(args.extra_sdk),
                keep_base_sdks=not args.replace_base_sdks,
                default_sdk_version=args.default_sdk_version,
                keep_base_toolchain=args.keep_base_toolchain,
                spoof_xcode_metadata=args.spoof_xcode_metadata,
                patch_bundle_version=not args.no_patch_bundle_version,
                install_macro_adapter=not args.no_macro_adapter,
                force=args.force,
                progress_callback=_on_progress if (args.progress_json or log_file is not None) else None,
            )
            print(
                f"Built patched Xcode at {summary.output_xcode}\n"
                f"  Base:      Xcode {summary.base_version}\n"
                f"  SDKs from: Xcode {summary.target_version}"
                f"{f' (+{summary.extra_sdks_installed} extra)' if summary.extra_sdks_installed else ''}\n"
                f"  Toolchain: {summary.toolchain.swift_version} "
                f"({summary.toolchain.bins_overlaid} bins overlaid, "
                f"{summary.toolchain.target_dirs_synced} target runtime dirs synced)"
            )
            if summary.base_toolchain_identifier:
                print(f"  Base TC:   {summary.base_toolchain_identifier} (preserved side-by-side)")
            if summary.bundle_version_patched:
                print(f"  BundleVer: updated CFBundleShortVersionString -> {summary.target_version} (preserved base ProductBuildVersion for Metal)")
            for p in summary.platforms:
                sdks_list = summary.installed_sdks_by_platform.get(p.platform_name) or p.installed_sdks
                sdk_versions = ", ".join(
                    f"{s.version}{'*' if s.is_default else ''}" for s in sdks_list
                ) if sdks_list else p.sdk_version
                print(
                    f"  Platform {p.platform_name:<26} SDKs [{sdk_versions}] build={p.product_build:<8} "
                    f"tbds={p.tbd_result.files_patched}/{p.tbd_result.files_scanned} "
                    f"macro_adapter={'yes' if p.plugin_server_installed else 'no'}"
                )
            if summary.spoof_dt_xcode:
                print(f"  Platform AdditionalInfo DTXcode={summary.spoof_dt_xcode[0]} DTXcodeBuild={summary.spoof_dt_xcode[1]}")
            print(f"  Manifest:  {summary.manifest_path}")
            _append_log(log_file, "INFO", f"patch completed: {summary.output_xcode}")
            return 0

        if args.command == "sdk":
            if args.sdk_command == "list":
                by_plat = list_all_installed_sdks(args.xcode, platforms=tuple(args.platforms))
                payload = {
                    "xcode": str(args.xcode),
                    "platforms": {
                        pname: [s.to_dict() for s in sdks] for pname, sdks in by_plat.items()
                    },
                }
                if args.as_json:
                    print(json.dumps(payload, indent=2))
                else:
                    print(f"Installed SDKs in {args.xcode}:")
                    for pname, sdks in by_plat.items():
                        desc = ", ".join(
                            f"{s.directory_name}{'*' if s.is_default else ''} ({s.version}"
                            f"{f', {s.source}' if s.source else ''})"
                            for s in sdks
                        )
                        print(f"  {pname:<26} {desc}")
                _append_log(log_file, "INFO", f"sdk list completed: {args.xcode}")
                return 0

            if args.sdk_command == "add":
                def _on_sdk_progress(event: dict[str, Any]) -> None:
                    _append_log(log_file, "INFO", json.dumps(event))
                    if args.progress_json:
                        print(json.dumps(event), file=sys.stderr, flush=True)
                    elif event.get("event") == "progress" and "message" in event:
                        print(f"[xlp] {event['message']}", file=sys.stderr, flush=True)

                op = add_sdks_to_xcode(
                    patched_xcode=args.xcode,
                    sources=list(args.source),
                    platforms=tuple(args.platforms),
                    set_default=args.set_default,
                    overwrite=args.force,
                    skip_existing=False,
                    progress_callback=_on_sdk_progress if (args.progress_json or log_file is not None) else None,
                )
                result_payload = {
                    "xcode": str(op.xcode_path),
                    "installed": [
                        {
                            "platform": i.platform_name,
                            "name": i.directory_name,
                            "version": i.version,
                            "canonical_name": i.canonical_name,
                            "product_build": i.product_build,
                            "source": i.source,
                            "is_default": i.is_default,
                            "replaced_existing": i.replaced_existing,
                        }
                        for i in op.installed
                    ],
                    "skipped": op.skipped,
                    "manifest_path": str(op.manifest_path) if op.manifest_path else None,
                }
                if args.as_json:
                    print(json.dumps(result_payload, indent=2))
                else:
                    print(f"Added {len(op.installed)} SDK(s) to {op.xcode_path}:")
                    for i in op.installed:
                        tag = " (default)" if i.is_default else ""
                        print(f"  + {i.platform_name:<26} {i.directory_name}{tag} from {i.source}")
                    for sk in op.skipped:
                        print(f"  - skipped {sk.get('platform', sk.get('source', ''))}: {sk.get('reason', '')}")
                _append_log(log_file, "INFO", f"sdk add completed: {len(op.installed)} installed")
                return 0

            if args.sdk_command == "remove":
                removed = remove_sdk_from_xcode(
                    patched_xcode=args.xcode,
                    version=args.version,
                    platforms=tuple(args.platforms),
                )
                if args.as_json:
                    print(json.dumps({"xcode": str(args.xcode), "removed": [r.to_dict() for r in removed]}, indent=2))
                else:
                    print(f"Removed {len(removed)} SDK(s) from {args.xcode}:")
                    for r in removed:
                        print(f"  - {r.platform_name:<26} {r.directory_name} ({r.version})")
                _append_log(log_file, "INFO", f"sdk remove completed: {len(removed)} removed")
                return 0

            if args.sdk_command == "set-default":
                updated = set_default_sdk(
                    patched_xcode=args.xcode,
                    version=args.version,
                    platforms=tuple(args.platforms),
                )
                if args.as_json:
                    print(json.dumps({"xcode": str(args.xcode), "updated": [u.to_dict() for u in updated]}, indent=2))
                else:
                    print(f"Updated default SDK in {args.xcode}:")
                    for u in updated:
                        print(f"  * {u.platform_name:<26} -> {u.directory_name} ({u.version})")
                _append_log(log_file, "INFO", f"sdk set-default completed: {len(updated)} platforms")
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
            _append_log(log_file, "INFO", f"toolchain completed: {res.output_dir}")
            return 0

        if args.command == "device-support":
            plan = stage_device_support(
                target_xcode=args.target_xcode,
                stage_dir=args.stage_dir,
            )
            print(format_install_instructions(plan))
            _append_log(log_file, "INFO", f"device-support completed: {plan.staged_dir}")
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
            _append_log(log_file, "INFO", f"host-patch completed: {res.output_xcode}")
            return 0

        if args.command == "verify":
            if args.xcode:
                res = verify_patched_xcode(
                    args.xcode,
                    expected_sdk_prefixes=args.expect_sdk or None,
                    check_metal=not args.skip_metal,
                    as_json=args.as_json,
                )
                _append_log(log_file, "INFO", f"verify xcode all_ok={res['all_ok']}")
                return 0 if res["all_ok"] else 1
            audit_archive(args.archive, as_json=args.as_json)
            _append_log(log_file, "INFO", f"verify archive completed: {args.archive}")
            return 0

        if args.command == "update":
            res = check_for_update(include_prereleases=args.prerelease)
            if args.install and not args.check:
                if res.update_available:
                    install_res = install_update(res)
                    if args.as_json:
                        print(json.dumps(install_res, indent=2))
                    else:
                        print(
                            f"Updated xlp from {install_res['from_version']} to {install_res['to_version']} "
                            f"({install_res['wheel']}, sha256={install_res['sha256']})."
                        )
                    _append_log(log_file, "INFO", f"update installed: {install_res.get('to_version')}")
                    return 0
                if args.as_json:
                    print(json.dumps({"updated": False, "current_version": res.current_version}, indent=2))
                else:
                    print(f"xlp {res.current_version} is already up to date.")
                _append_log(log_file, "INFO", "update check: already up to date")
                return 0

            if args.as_json:
                print(json.dumps(res.to_dict(), indent=2))
            elif res.update_available and res.latest is not None:
                channel = " (pre-release)" if res.latest.prerelease else ""
                print(
                    f"Update available: xlp {res.latest.version}{channel} "
                    f"(current: {res.current_version})\n"
                    f"  Release: {res.latest.html_url}"
                )
                if res.install_mode == "pip":
                    flag = " --prerelease" if args.prerelease else ""
                    print(f"  Install: xlp update --install{flag}")
                elif res.install_block_reason:
                    print(f"  Note:    {res.install_block_reason}")
            else:
                print(f"xlp {res.current_version} is up to date.")
            _append_log(log_file, "INFO", f"update check completed available={res.update_available}")
            return 0

    except XLPError as exc:
        _append_log(log_file, "ERROR", str(exc))
        if getattr(args, "progress_json", False):
            # build_patched_xcode emits its own error event; cover CLI errors outside patch too.
            if args.command != "patch":
                print(json.dumps({"event": "error", "phase": args.command, "message": str(exc)}), file=sys.stderr, flush=True)
        else:
            print(f"error: {exc}", file=sys.stderr)
        return 2
    except Exception as exc:
        tb = traceback.format_exc()
        _append_log(log_file, "CRITICAL", f"{exc}\n{tb}")
        if getattr(args, "progress_json", False):
            print(
                json.dumps({"event": "error", "phase": args.command, "message": f"Unexpected error: {exc}"}),
                file=sys.stderr,
                flush=True,
            )
        else:
            print(f"error: unexpected failure: {exc}", file=sys.stderr)
        return 3

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
