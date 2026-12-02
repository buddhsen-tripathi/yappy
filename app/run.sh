#!/usr/bin/env bash
# Build Yappy.app and launch it.
#   app/run.sh                 release build, sign, launch
#   app/run.sh --debug         debug build
#   app/run.sh --no-launch     build the bundle only
#   app/run.sh --package       self-contained build with the model inside, as build/Yappy-<version>.dmg
#   YAPPY_MODEL_PATH=/path     use another CoreML bundle (default: <repo>/exports/yappy-0.1-beta-coreml,
#                              else the earlier exports/tier1_v1-coreml)
#   YAPPY_SIGN_IDENTITY=…      codesign identity (default: first "Apple Development" identity, else ad-hoc)
set -euo pipefail

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(dirname "$APP_DIR")"
CONFIG=release
LAUNCH=1
PACKAGE=0
for arg in "$@"; do
  case "$arg" in
    --debug) CONFIG=debug ;;
    --no-launch) LAUNCH=0 ;;
    --package) PACKAGE=1; LAUNCH=0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

DEFAULT_MODEL="$REPO/exports/yappy-0.1-beta-coreml"
[[ -d "$DEFAULT_MODEL" ]] || DEFAULT_MODEL="$REPO/exports/tier1_v1-coreml"
MODEL="${YAPPY_MODEL_PATH:-$DEFAULT_MODEL}"
if [[ ! -d "$MODEL" ]]; then
  [[ "$PACKAGE" == 1 ]] && { echo "error: no model bundle at $MODEL to package" >&2; exit 1; }
  echo "warning: no model bundle at $MODEL (export it, or set YAPPY_MODEL_PATH)" >&2
fi

echo "› swift build -c $CONFIG"
swift build --package-path "$APP_DIR" -c "$CONFIG" --product Yappy
BIN="$(swift build --package-path "$APP_DIR" -c "$CONFIG" --show-bin-path)/Yappy"

BUNDLE="$APP_DIR/build/Yappy.app"
echo "› assembling $BUNDLE"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp "$BIN" "$BUNDLE/Contents/MacOS/Yappy"
cp "$APP_DIR/Resources/Info.plist" "$BUNDLE/Contents/Info.plist"
if [[ "$PACKAGE" == 1 ]]; then
  # Self-contained: the model ships inside the app, and no path from this Mac leaks into the plist.
  echo "› embedding the model"
  mkdir -p "$BUNDLE/Contents/Resources/Models"
  # Shipped under a name ModelBundle.names knows: the release name unless it is the earlier lab model.
  SHIPPED=yappy-0.1-beta-coreml
  [[ "$(basename "$MODEL")" == tier1_v1-coreml ]] && SHIPPED=tier1_v1-coreml
  ditto "$MODEL" "$BUNDLE/Contents/Resources/Models/$SHIPPED"
else
  plutil -replace YappyModelPath -string "$MODEL" "$BUNDLE/Contents/Info.plist"
fi

echo "› rendering the app icon"
ICONSET="$(mktemp -d)/AppIcon.iconset"
"$BUNDLE/Contents/MacOS/Yappy" --export-iconset "$ICONSET"
iconutil -c icns -o "$BUNDLE/Contents/Resources/AppIcon.icns" "$ICONSET"
rm -rf "$(dirname "$ICONSET")"

# A stable identity keeps Microphone/Accessibility grants across rebuilds; ad-hoc signatures change
# every build, so macOS asks again (remove the stale Yappy entry in System Settings if it misbehaves).
IDENTITY="${YAPPY_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
  | awk '/Apple Development/ { print $2; exit }')}"
if [[ -n "$IDENTITY" ]]; then
  echo "› signing with a development identity"
else
  IDENTITY="-"
  echo "› signing ad-hoc (no Apple Development identity found)"
fi
codesign --force --options runtime --timestamp=none \
  --entitlements "$APP_DIR/Resources/Yappy.entitlements" --sign "$IDENTITY" "$BUNDLE" >/dev/null
codesign --verify --strict "$BUNDLE"

if [[ "$PACKAGE" == 1 ]]; then
  VERSION="$(plutil -extract CFBundleShortVersionString raw "$BUNDLE/Contents/Info.plist")"
  DMG="$APP_DIR/build/Yappy-$VERSION.dmg"
  STAGE="$(mktemp -d)"
  ditto "$BUNDLE" "$STAGE/Yappy.app"
  ln -s /Applications "$STAGE/Applications"
  echo "› creating $DMG"
  rm -f "$DMG"
  hdiutil create -quiet -volname "Yappy" -srcfolder "$STAGE" -format UDZO -fs HFS+ "$DMG"
  rm -rf "$STAGE"
  codesign --force --timestamp=none --sign "$IDENTITY" "$DMG" >/dev/null
  echo "✓ $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' '))"
  exit 0
fi

[[ "$LAUNCH" == 1 ]] || { echo "✓ built $BUNDLE"; exit 0; }
pkill -x Yappy 2>/dev/null && sleep 0.5 || true
open "$BUNDLE"
echo "✓ Yappy is in the menu bar. Hold Left ⌥, speak, let go."
