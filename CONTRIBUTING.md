# Contributing to XcodeLegacyPatcher

## Requirements

- macOS with Xcode Command Line Tools (`clang`, `lipo`, `vtool`, `otool`, `xip`, `pkgutil`)
- Python 3.9 or newer (standard library only; no third-party Python dependencies)

## Local setup

Clone the repository and run the launcher directly:

```bash
./bin/xlp --version
./bin/xlp --help
```

## Running tests

Run the full unit and integration suite with warnings treated as errors:

```bash
python3 -W error -m unittest discover -s tests -v
```

Tests that require a local Xcode installation (`test_plugin_server.py`) automatically skip when the host Xcode lacks `libSwiftInProcPluginServer.dylib` for the current CPU architecture.

## Native C shims

C sources in `native/` must compile cleanly with zero warnings under:

```bash
/usr/bin/clang -O2 -Wall -Wextra -Werror
```

## Submitting changes

- Keep changes focused and add or update unit tests for any behavioral change.
- Never commit Apple binaries, `.xip` archives, `.pkg` installers, extracted SDK files, signing identities, or local user paths.
- Verify real CLI flags, plist keys, and tool behavior against live Xcode/SDK files before opening a pull request.
