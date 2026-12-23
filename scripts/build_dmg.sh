#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="$REPO_ROOT/app/XcodeLegacyPatcher.xcodeproj"
SCHEME="XcodeLegacyPatcher"
BUILD_ROOT="$REPO_ROOT/build/dmg_stage"
DIST_DIR="$REPO_ROOT/dist"
APP_NAME="XcodeLegacyPatcher.app"
DMG_NAME="XcodeLegacyPatcher.dmg"

rm -rf "$BUILD_ROOT"
mkdir -p "$BUILD_ROOT" "$DIST_DIR"

echo "[build_dmg] Building universal (arm64 + x86_64) Release $APP_NAME..."
xcodebuild build \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -derivedDataPath "$BUILD_ROOT/DerivedData" \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO

APP_PATH="$BUILD_ROOT/DerivedData/Build/Products/Release/$APP_NAME"
if [ ! -d "$APP_PATH" ]; then
  echo "error: built app not found at $APP_PATH" >&2
  exit 1
fi

echo "[build_dmg] Verifying universal binary slices and embedded xlp engine..."
ARCHS="$(lipo -archs "$APP_PATH/Contents/MacOS/XcodeLegacyPatcher")"
echo "  Binary archs: $ARCHS"
for req in x86_64 arm64; do
  if [[ " $ARCHS " != *" $req "* ]]; then
    echo "error: missing required architecture $req in $APP_NAME" >&2
    exit 1
  fi
done

for required_res in \
  "$APP_PATH/Contents/Resources/xlp/xlp/cli.py" \
  "$APP_PATH/Contents/Resources/xlp/native/xlp_plugin_server.c" \
  "$APP_PATH/Contents/Resources/xlp/native/xlp_tool_shim.c" \
  "$APP_PATH/Contents/Resources/compatibility.json"
do
  if [ ! -f "$required_res" ]; then
    echo "error: missing embedded resource: $required_res" >&2
    exit 1
  fi
done

SIGN_ID="${XLP_SIGN_IDENTITY:-}"
SIGN_ARGS=(--force)
IS_DEV_ID=0
if [ -z "$SIGN_ID" ]; then
  DEV_ID="$( (security find-identity -v -p codesigning 2>/dev/null || true) | awk -F'"' '/Developer ID Application:/ {print $2; exit}' )"
  APPLE_DEV="$( (security find-identity -v -p codesigning 2>/dev/null || true) | awk -F'"' '/Apple Development:/ {print $2; exit}' )"
  if [ -n "$DEV_ID" ]; then
    SIGN_ID="$DEV_ID"
    IS_DEV_ID=1
    SIGN_ARGS+=(--options runtime --timestamp)
  elif [ -n "$APPLE_DEV" ]; then
    SIGN_ID="$APPLE_DEV"
  else
    SIGN_ID="-"
  fi
elif [[ "$SIGN_ID" == "Developer ID Application:"* ]]; then
  IS_DEV_ID=1
  SIGN_ARGS+=(--options runtime --timestamp)
fi

notary_args=()
SHOULD_NOTARIZE=0
if [ "$IS_DEV_ID" -eq 1 ] && [ "${XLP_SKIP_NOTARIZE:-0}" != "1" ]; then
  if [ -n "${XLP_NOTARY_PROFILE:-}" ]; then
    notary_args=(--keychain-profile "$XLP_NOTARY_PROFILE")
    if [ -n "${XLP_NOTARY_KEYCHAIN:-}" ]; then
      notary_args+=(--keychain "$XLP_NOTARY_KEYCHAIN")
    fi
    SHOULD_NOTARIZE=1
  elif [ -n "${XLP_NOTARY_KEY_PATH:-}" ] && [ -n "${XLP_NOTARY_KEY_ID:-}" ] && [ -n "${XLP_NOTARY_ISSUER:-}" ]; then
    notary_args=(--key "$XLP_NOTARY_KEY_PATH" --key-id "$XLP_NOTARY_KEY_ID" --issuer "$XLP_NOTARY_ISSUER")
    SHOULD_NOTARIZE=1
  elif [ -n "${XLP_APPLE_ID:-}" ] && [ -n "${XLP_APPLE_TEAM_ID:-}" ] && [ -n "${XLP_APPLE_APP_PASSWORD:-}" ]; then
    notary_args=(--apple-id "$XLP_APPLE_ID" --team-id "$XLP_APPLE_TEAM_ID" --password "$XLP_APPLE_APP_PASSWORD")
    SHOULD_NOTARIZE=1
  else
    notary_args=(--keychain-profile "AppSign")
    if [ -n "${XLP_NOTARY_KEYCHAIN:-}" ]; then
      notary_args+=(--keychain "$XLP_NOTARY_KEYCHAIN")
    fi
    SHOULD_NOTARIZE=1
  fi
elif [ "${XLP_REQUIRE_NOTARIZE:-0}" = "1" ]; then
  echo "error: XLP_REQUIRE_NOTARIZE=1 requires a Developer ID Application signing identity and notarization credentials" >&2
  exit 1
fi

notarize_and_verify() {
  local artifact_path="$1"
  local label="$2"
  local submit_json="$BUILD_ROOT/notary_${label}.json"

  echo "[build_dmg] Submitting $label for Apple notarization..."
  if ! /usr/bin/xcrun notarytool submit "$artifact_path" "${notary_args[@]}" --wait --output-format json > "$submit_json"; then
    cat "$submit_json" >&2 || true
    echo "error: notarytool submit failed for $label" >&2
    exit 1
  fi

  local parsed
  parsed="$(/usr/bin/python3 -c '
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
print(data.get("status", ""), data.get("id", ""))
' "$submit_json")"
  local status submission_id
  read -r status submission_id <<< "$parsed"
  echo "  Notarization ($label): status=$status id=$submission_id"

  if [ "$status" != "Accepted" ]; then
    echo "error: notarization did not succeed for $label (status=$status)" >&2
    if [ -n "$submission_id" ]; then
      /usr/bin/xcrun notarytool log "$submission_id" "${notary_args[@]}" >&2 || true
    fi
    exit 1
  fi
}

echo "[build_dmg] Signing $APP_NAME with identity: $SIGN_ID"
while IFS= read -r -d '' nested_file; do
  if [ "$nested_file" = "$APP_PATH/Contents/MacOS/XcodeLegacyPatcher" ]; then
    continue
  fi
  if /usr/bin/file -b "$nested_file" | grep -q "Mach-O"; then
    echo "  Signing nested binary: $nested_file"
    /usr/bin/codesign "${SIGN_ARGS[@]}" --sign "$SIGN_ID" "$nested_file"
  fi
done < <(find "$APP_PATH/Contents" -type f -print0)

/usr/bin/codesign "${SIGN_ARGS[@]}" --sign "$SIGN_ID" "$APP_PATH"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$APP_PATH"

if [ "$SHOULD_NOTARIZE" -eq 1 ]; then
  APP_ZIP="$BUILD_ROOT/XcodeLegacyPatcher.zip"
  rm -f "$APP_ZIP"
  /usr/bin/ditto -c -k --keepParent "$APP_PATH" "$APP_ZIP"
  notarize_and_verify "$APP_ZIP" "app"
  echo "[build_dmg] Stapling notarization ticket to $APP_NAME..."
  /usr/bin/xcrun stapler staple "$APP_PATH"
  /usr/bin/xcrun stapler validate "$APP_PATH"
  /usr/sbin/spctl -a -vv -t exec "$APP_PATH"
fi

STAGE_DMG_DIR="$BUILD_ROOT/dmg_root"
mkdir -p "$STAGE_DMG_DIR"
/usr/bin/ditto "$APP_PATH" "$STAGE_DMG_DIR/$APP_NAME"
ln -s /Applications "$STAGE_DMG_DIR/Applications"

DMG_OUT="$DIST_DIR/$DMG_NAME"
rm -f "$DMG_OUT"
echo "[build_dmg] Creating $DMG_OUT..."
/usr/bin/hdiutil create \
  -volname "XcodeLegacyPatcher" \
  -srcfolder "$STAGE_DMG_DIR" \
  -ov \
  -format UDZO \
  "$DMG_OUT"

if [ "$IS_DEV_ID" -eq 1 ]; then
  echo "[build_dmg] Signing $DMG_NAME with identity: $SIGN_ID"
  /usr/bin/codesign --force --sign "$SIGN_ID" --timestamp "$DMG_OUT"
  /usr/bin/codesign --verify --verbose=2 "$DMG_OUT"
fi

if [ "$SHOULD_NOTARIZE" -eq 1 ]; then
  notarize_and_verify "$DMG_OUT" "dmg"
  echo "[build_dmg] Stapling notarization ticket to $DMG_NAME..."
  /usr/bin/xcrun stapler staple "$DMG_OUT"
  /usr/bin/xcrun stapler validate "$DMG_OUT"
  /usr/sbin/spctl -a -vv -t open --context context:primary-signature "$DMG_OUT"
fi

(cd "$DIST_DIR" && shasum -a 256 "$DMG_NAME" > SHA256SUMS.txt)
echo "[build_dmg] Done:"
ls -lh "$DMG_OUT"
cat "$DIST_DIR/SHA256SUMS.txt"
