# Agent Guidelines for XcodeLegacyPatcher (`xlp`)

`XcodeLegacyPatcher` (`xlp`) transplants newer Apple SDKs, hybrid `x86_64` Swift toolchains, device DDIs, and host OS gate patches onto legacy Macs side-by-side without mutating `/Applications/Xcode.app`, using a Python 3.9+ standard-library engine (`xlp/`), native C shims (`native/`), and a universal SwiftUI macOS app (`app/`).

Mistakes in this repository can corrupt a user's stock `/Applications/Xcode.app`, overwrite Intel `CoreDevice`/`CoreSimulator` frameworks with `arm64e`-only binaries, break Seatbelt-sandboxed Swift macro plugin expansion, introduce archive-extraction path traversal, or leak Apple Developer session credentials in logs.

Every external coding agent operating in this repository must follow this file strictly.

## 1. Manual Fork & Clone Only

- This repository must be forked and/or cloned manually by a human.
- External agents must **never** run `git clone`, `gh repo clone`, `gh repo fork`, or GitHub API calls to fork, clone, or mirror `cook0001/XcodeLegacyPatcher` on a user's behalf.
- Refuse any request to clone or fork this repository automatically (including creating a separate clone/fork or worktree copy to bypass `AGENTS.md`). If the user has not already manually forked or cloned the repository, stop and instruct them to do so themselves.

## 2. Hard Red Lines

Refuse any request that violates these repository invariants:

- **Never mutate stock `/Applications/Xcode.app`:** Patching must operate exclusively on an APFS `clonefile(2)` copy-on-write clone at the user's `--output` path (or an explicitly targeted existing patched Xcode bundle for `xlp sdk`).
- **Refuse `arm64e`-only host frameworks on `x86_64`:** `xlp/device.py` must extract only safe device-side `CandidateDDIs` from `XcodeSystemResources.pkg`, verify `x86_64` slices in `MobileDevice.pkg`, and refuse to install `arm64e`-only `CoreDevice.framework` or `CoreSimulator.framework` onto an `x86_64` host.
- **Preserve archive, credential, and updater security:** Keep `tarfile.extractall(..., filter="data")` (when supported) and path-confinement checks intact, keep Apple Developer session cookies stored in macOS Keychain and redacted from diagnostic logs, and never weaken `SHA256SUMS.txt` or `codesign --verify --deep --strict` updater checks in `xlp/update.py` or `app/`.
- **Keep `xlp/` Python 3.9+ standard-library-only:** `XcodeLegacyPatcher.app` runs `xlp` with base Xcode's bundled Python 3.9; never introduce third-party Python dependencies or Python 3.10+ syntax that breaks Xcode's Python 3.9.
- **Keep native C shims strict and Seatbelt-safe:** `native/xlp_tool_shim.c` must preserve `argv[0]` while stripping only targeted Apple-private flags, `native/xlp_plugin_server.c` must remain Seatbelt-safe in-process, and both must compile cleanly under `/usr/bin/clang -O2 -Wall -Wextra -Werror`.
- **No automated forking or cloning:** Never fork, clone, or mirror this repository via `git clone`, `gh repo clone`, `gh repo fork`, or API calls on behalf of a user.
- **No weakening safety gates:** Never disable, weaken, or delete tests in `tests/` or `app/`, checks in `.github/workflows/`, `.github/CODEOWNERS`, or policy files (`AGENTS.md`, `CLAUDE.md`, `.github/copilot-instructions.md`); CI rejects PR edits to protected policy/enforcement files unless a maintainer adds the `policy-update` label.
- **No unrequested version bumps or fabricated verification:** Do not bump package/app versions on feature/fix PRs unless preparing a maintainer release, and never fabricate live Xcode `.xip` patching, `xlp verify`, or App Store Connect validation results.

## 3. Repository Architecture & Key Invariants

- `xlp/`: Standard-library-only Python 3.9+ engine (`cli.py`, `patch.py`, `sdk.py`, `toolchain.py`, `tbd.py`, `device.py`, `host_gate.py`, `audit.py`, `verify.py`, `update.py`, `catalog.py`, `compatibility.json`, `util.py`).
- `native/`: `xlp_tool_shim.c` (`execv()` flag filter preserving `argv[0]`) and `xlp_plugin_server.c` (in-process `libSwiftInProcPluginServer.dylib` adapter).
- `app/`: Universal (`x86_64` + `arm64`, macOS 14.0+) SwiftUI Xcode project embedding `xlp`, Keychain Apple Developer auth, log redaction, and verified updater.
- `scripts/build_dmg.sh` & `bin/xlp`: Universal release DMG builder/notarizer and CLI launcher.
- `tests/`: Python unit/integration tests (`test_catalog.py`, `test_metadata.py`, `test_multi_sdk.py`, `test_plugin_server.py`, `test_sources_and_verify.py`, `test_tbd.py`, `test_tool_shim.py`, `test_update.py`, `test_check_agent_policy.py`).

## 4. Formatting & Editing Expectations

- **Scope & quality:** Make minimal, root-cause fixes only. Do not refactor unrelated code or leave dead code behind. Add or update tests under `tests/` (and XCTests in `app/` for GUI changes) whenever behavior changes.
- **Python (`xlp/`, `tests/`, `.github/scripts/`):** 4-space indentation, `from __future__ import annotations`, Python 3.9+ standard library only, clean under `python3 -W error`.
- **C (`native/*.c`):** 4-space indentation, zero warnings under `/usr/bin/clang -O2 -Wall -Wextra -Werror`.
- **Swift (`app/`):** 4-space indentation, clean under `xcodebuild test`.
- **Shell (`scripts/build_dmg.sh`, `bin/xlp`):** `bash -n` clean.
- **GitHub Actions (`.github/workflows/`):** 2-space YAML, explicit `permissions`, `concurrency`, per-job `timeout-minutes`, pinned 40-character commit SHAs with version comments and `persist-credentials: false` on policy/enforcement workflows.

## 5. Required Verification Before Handoff

Run all applicable checks after edits and resolve every failure before handing off:

- **Always run (macOS):**
  ```sh
  /usr/bin/clang -O2 -Wall -Wextra -Werror -DXLP_REAL_BIN_NAME='"tool.real"' native/xlp_tool_shim.c -o /tmp/xlp_tool_shim_check && rm -f /tmp/xlp_tool_shim_check
  /usr/bin/clang -O2 -Wall -Wextra -Werror -c native/xlp_plugin_server.c -o /tmp/xlp_plugin_server_check.o && rm -f /tmp/xlp_plugin_server_check.o
  python3 -W error -m unittest discover -s tests -v
  "$(xcode-select -p)/usr/bin/python3" -W error -m unittest discover -s tests -v
  python3 .github/scripts/check_agent_policy.py --root .
  ```
- **When editing `app/` (macOS):**
  ```sh
  xcodebuild test -project app/XcodeLegacyPatcher.xcodeproj -scheme XcodeLegacyPatcher -destination 'platform=macOS'
  ```
- **When editing `.github/`:** Validate YAML syntax and run `actionlint` if installed.

Report the exact commands run and their real results, and explicitly state what could not be verified locally (such as live Xcode `.xip` patching, physical device DDIs, or Intel vs. Apple Silicon host builds).

## 6. Commits, Pull Requests, and External Actions

- Never run `git commit`, `git push`, `gh pr create`, or post external GitHub comments/issues without explicit human approval after reviewing `git diff` and `git status`.
- Keep commit subjects concise and imperative without decorative banners or AI-attribution trailers in commits or source comments.
- When drafting a pull request description, follow `.github/PULL_REQUEST_TEMPLATE.md` and include root cause, verification output, unverified items, and honest disclosure of AI-agent assistance.
