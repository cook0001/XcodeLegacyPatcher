#!/usr/bin/env bash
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
SIGN_ARGS=(--force --deep)
if [ -z "$SIGN_ID" ]; then
  DEV_ID="$( (security find-identity -v -p codesigning 2>/dev/null || true) | awk -F'"' '/Developer ID Application:/ {print $2; exit}' )"
  APPLE_DEV="$( (security find-identity -v -p codesigning 2>/dev/null || true) | awk -F'"' '/Apple Development:/ {print $2; exit}' )"
  if [ -n "$DEV_ID" ]; then
    SIGN_ID="$DEV_ID"
    SIGN_ARGS+=(--options runtime --timestamp)
  elif [ -n "$APPLE_DEV" ]; then
    SIGN_ID="$APPLE_DEV"
  else
    SIGN_ID="-"
  fi
elif [[ "$SIGN_ID" == "Developer ID Application:"* ]]; then
  SIGN_ARGS+=(--options runtime --timestamp)
fi

echo "[build_dmg] Signing $APP_NAME with identity: $SIGN_ID"
/usr/bin/codesign "${SIGN_ARGS[@]}" --sign "$SIGN_ID" "$APP_PATH"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$APP_PATH"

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

if [[ "$SIGN_ID" == "Developer ID Application:"* ]]; then
  /usr/bin/codesign --force --sign "$SIGN_ID" --timestamp "$DMG_OUT"
fi

(cd "$DIST_DIR" && shasum -a 256 "$DMG_NAME" > SHA256SUMS.txt)
echo "[build_dmg] Done:"
ls -lh "$DMG_OUT"
cat "$DIST_DIR/SHA256SUMS.txt"
