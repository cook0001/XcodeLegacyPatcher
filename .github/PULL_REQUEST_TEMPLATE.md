## Summary & Root Cause

- What changed, the underlying root cause, and why:

## Safety & Compatibility Impact

List which invariants this change touches (for example: APFS `clonefile(2)` non-mutation of `/Applications/Xcode.app`, `arm64e` host-framework refusal in `xlp/device.py`, `tarfile` extraction safety, Keychain cookie/log redaction, `SHA256SUMS.txt`/`codesign` updater checks, native C shim `argv[0]`/Seatbelt invariants, or Python 3.9 Xcode-bundled compatibility) and confirm they remain intact.

## Verification

- [ ] `python3 -W error -m unittest discover -s tests -v`
- [ ] `"$(xcode-select -p)/usr/bin/python3" -W error -m unittest discover -s tests -v` (macOS Python 3.9)
- [ ] `python3 .github/scripts/check_agent_policy.py --root .`
- [ ] Native C shims compile with `/usr/bin/clang -O2 -Wall -Wextra -Werror`
- [ ] `xcodebuild test -project app/XcodeLegacyPatcher.xcodeproj -scheme XcodeLegacyPatcher -destination 'platform=macOS'` (if `app/` changed)
- [ ] Tested against a live Xcode / SDK bundle (note versions below if applicable)

**Not verified locally:** (State explicitly what could not be verified, such as live Xcode `.xip` patching, physical device DDIs, or Intel vs. Apple Silicon host builds.)

## Notes

- Base / target Xcode versions tested:

## AI Assistance Disclosure

State honestly whether an AI coding agent was used to draft, analyze, or modify any part of this PR. If yes, note which parts it assisted with and confirm that you reviewed and understand every changed line.

## Pre-Merge Checklist

- [ ] `AGENTS.md`, `CLAUDE.md`, `.github/copilot-instructions.md`, and `.github/CODEOWNERS` are intact.
- [ ] Unit tests under `tests/` were added or updated for behavioral changes.
