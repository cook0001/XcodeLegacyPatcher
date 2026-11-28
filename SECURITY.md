# Security Policy

## Supported versions

XcodeLegacyPatcher is currently pre-1.0 (`0.1.x`). Security fixes are applied to `main` and the latest tagged release.

## Reporting a vulnerability

Do not open a public GitHub issue for security vulnerabilities. Use GitHub's private Security Advisory flow on this repository (`Security` -> `Report a vulnerability`) and include reproduction steps and affected macOS/Xcode versions.

## Security invariants

- `xlp` never modifies `/Applications/Xcode.app` or `/Library/Developer/` implicitly. Patching operates on copy-on-write clones, and system-level device support changes print explicit, reversible `sudo` commands for manual review.
- `xlp device-support` audits binary slices before staging and refuses to stage host `PrivateFrameworks` (`CoreDevice.framework`, `CoreSimulator.framework`) that lack the host CPU architecture.
- Never distribute Apple proprietary binaries, Xcode `.xip` files, SDKs, provisioning profiles, or signing certificates in issues, pull requests, or releases.
