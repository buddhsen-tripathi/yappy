#!/usr/bin/env bash
# Build Yappy.app and launch it.
#   app/run.sh                 release build, sign, launch
#   app/run.sh --debug         debug build
#   app/run.sh --no-launch     build the bundle only
#   app/run.sh --package       the release, as build/Yappy-<version>.dmg: the app downloads its model on first run
#   app/run.sh --package --with-model   an offline .dmg with the model inside the app
#   YAPPY_MODEL_PATH=/path     use another CoreML bundle (default: <repo>/exports/yappy-0.1-beta-coreml)
#   YAPPY_GEMMA_PATH=/path     use another Gemma file for Yappy Dive (default: <repo>/data/models/gemma-4-e2b.gguf)
#   YAPPY_SIGN_IDENTITY=…      codesign identity (default: --package prefers "Developer ID Application",
#                              otherwise the first "Apple Development" identity, else ad-hoc)
#   YAPPY_NOTARY_PROFILE=…     with --package and a Developer ID identity: notarize and staple the app and
#                              the .dmg (a keychain profile made once with `xcrun notarytool store-credentials`)
#   YAPPY_TOOLS=1              include the commands in DeveloperTools.swift (testing only; refused with --package)
set -euo pipefail

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(dirname "$APP_DIR")"
CONFIG=release
LAUNCH=1
PACKAGE=0
WITH_MODEL=0
for arg in "$@"; do
  case "$arg" in
    --debug) CONFIG=debug ;;
    --no-launch) LAUNCH=0 ;;
    --package) PACKAGE=1; LAUNCH=0 ;;
    --with-model) WITH_MODEL=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

if [[ "$PACKAGE" == 1 && -n "${YAPPY_TOOLS:-}" ]]; then
  echo "error: YAPPY_TOOLS is for testing: other programs could use it to control apps through Yappy" >&2; exit 2
fi

DEFAULT_MODEL="$REPO/exports/yappy-0.1-beta-coreml"
MODEL="${YAPPY_MODEL_PATH:-$DEFAULT_MODEL}"
if [[ ! -d "$MODEL" ]]; then
  [[ "$WITH_MODEL" == 1 ]] && { echo "error: no model bundle at $MODEL to package" >&2; exit 1; }
  echo "warning: no model bundle at $MODEL (export it, or set YAPPY_MODEL_PATH)" >&2
fi

echo "› swift build -c $CONFIG"
swift build --disable-keychain --package-path "$APP_DIR" -c "$CONFIG" --product Yappy
BIN="$(swift build --disable-keychain --package-path "$APP_DIR" -c "$CONFIG" --show-bin-path)/Yappy"

BUNDLE="$APP_DIR/build/Yappy.app"
echo "› assembling $BUNDLE"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp "$BIN" "$BUNDLE/Contents/MacOS/Yappy"
cp "$APP_DIR/Resources/Info.plist" "$BUNDLE/Contents/Info.plist"
cp "$REPO/LICENSE" "$REPO/NOTICE" "$BUNDLE/Contents/Resources/"
# llama.cpp, for Yappy Dive: only the part this Mac's kind of chip runs.
mkdir -p "$BUNDLE/Contents/Frameworks"
FRAMEWORK="$BUNDLE/Contents/Frameworks/llama.framework"
ditto "$(dirname "$BIN")/llama.framework" "$FRAMEWORK"
lipo "$FRAMEWORK/Versions/A/llama" -thin "$(uname -m)" -output "$FRAMEWORK/Versions/A/llama"
rm -rf "$FRAMEWORK/Headers" "$FRAMEWORK/Modules" "$FRAMEWORK/Versions/A/Headers" "$FRAMEWORK/Versions/A/Modules"
GEMMA="${YAPPY_GEMMA_PATH:-$REPO/data/models/gemma-4-e2b.gguf}"
[[ "$PACKAGE" == 0 && -f "$GEMMA" ]] && plutil -replace YappyGemmaPath -string "$GEMMA" "$BUNDLE/Contents/Info.plist"
if [[ "$PACKAGE" == 1 && "$WITH_MODEL" == 0 ]]; then
  echo "› no model inside: the app downloads it from models.heyyappy.com on first run"
elif [[ "$PACKAGE" == 1 ]]; then
  # Self-contained: the model ships inside the app, and no path from this Mac leaks into the plist.
  echo "› embedding the model"
  mkdir -p "$BUNDLE/Contents/Resources/Models"
  # Shipped under the name ModelBundle.names looks for, whatever the source folder is called.
  ditto "$MODEL" "$BUNDLE/Contents/Resources/Models/yappy-0.1-beta-coreml"
else
  plutil -replace YappyModelPath -string "$MODEL" "$BUNDLE/Contents/Info.plist"
fi

# The small model that understands "Yappy, …" (train/export_decide.py), when it has been exported.
DECIDE="$REPO/exports/decide"
if [[ -d "$DECIDE/Decide.mlmodelc" ]]; then
  mkdir -p "$BUNDLE/Contents/Resources/Models/decide"
  ditto "$DECIDE/Decide.mlmodelc" "$BUNDLE/Contents/Resources/Models/decide/Decide.mlmodelc"
  cp "$DECIDE/decide.json" "$DECIDE/vocab.txt" "$BUNDLE/Contents/Resources/Models/decide/"
fi

echo "› rendering the app icon"
ICONSET="$(mktemp -d)/AppIcon.iconset"
"$BUNDLE/Contents/MacOS/Yappy" --export-iconset "$ICONSET"
iconutil -c icns -o "$BUNDLE/Contents/Resources/AppIcon.icns" "$ICONSET"
rm -rf "$(dirname "$ICONSET")"

# A stable identity keeps Microphone/Accessibility grants across rebuilds; ad-hoc signatures change
# every build, so macOS asks again (remove the stale Yappy entry in System Settings if it misbehaves).
# A package for other Macs needs a Developer ID identity, a secure timestamp and notarization; a
# development identity only runs where that certificate is trusted.
identity() { security find-identity -v -p codesigning 2>/dev/null | awk -v k="$1" 'index($0, k) { print $2; exit }'; }
IDENTITY="${YAPPY_SIGN_IDENTITY:-}"
[[ -z "$IDENTITY" && "$PACKAGE" == 1 ]] && IDENTITY="$(identity "Developer ID Application")"
[[ -z "$IDENTITY" ]] && IDENTITY="$(identity "Apple Development")"
DISTRIBUTION=0
security find-identity -v -p codesigning 2>/dev/null | grep "$IDENTITY" | grep -q "Developer ID Application" \
  && [[ -n "$IDENTITY" ]] && DISTRIBUTION=1
TIMESTAMP=--timestamp=none; [[ "$DISTRIBUTION" == 1 ]] && TIMESTAMP=--timestamp
if [[ "$DISTRIBUTION" == 1 ]]; then
  echo "› signing for distribution (Developer ID)"
elif [[ -n "$IDENTITY" ]]; then
  echo "› signing with a development identity"
else
  IDENTITY="-"
  echo "› signing ad-hoc (no signing identity found)"
fi
codesign --force --options runtime $TIMESTAMP --sign "$IDENTITY" "$FRAMEWORK" >/dev/null
codesign --force --options runtime $TIMESTAMP \
  --entitlements "$APP_DIR/Resources/Yappy.entitlements" --sign "$IDENTITY" "$BUNDLE" >/dev/null
codesign --verify --strict "$BUNDLE"

notarize() {  # <file>: submit, wait, staple
  local zip="$1"
  if [[ -d "$1" ]]; then zip="$(mktemp -d)/$(basename "$1").zip"; ditto -c -k --keepParent "$1" "$zip"; fi
  xcrun notarytool submit "$zip" --keychain-profile "$YAPPY_NOTARY_PROFILE" --wait
  xcrun stapler staple "$1"
}

if [[ "$PACKAGE" == 1 ]]; then
  VERSION="$(plutil -extract CFBundleShortVersionString raw "$BUNDLE/Contents/Info.plist")"
  DMG="$APP_DIR/build/Yappy-$VERSION.dmg"
  NOTARIZE=0; [[ "$DISTRIBUTION" == 1 && -n "${YAPPY_NOTARY_PROFILE:-}" ]] && NOTARIZE=1
  if [[ "$NOTARIZE" == 1 ]]; then echo "› notarizing the app"; notarize "$BUNDLE"; fi
  STAGE="$(mktemp -d)"
  ditto "$BUNDLE" "$STAGE/Yappy.app"
  ln -s /Applications "$STAGE/Applications"
  echo "› creating $DMG"
  rm -f "$DMG"
  hdiutil create -quiet -volname "Yappy" -srcfolder "$STAGE" -format UDZO -fs HFS+ "$DMG"
  rm -rf "$STAGE"
  codesign --force $TIMESTAMP --sign "$IDENTITY" "$DMG" >/dev/null
  if [[ "$NOTARIZE" == 1 ]]; then echo "› notarizing the disk image"; notarize "$DMG"; fi
  echo "✓ $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' '))"
  if [[ "$NOTARIZE" == 1 ]]; then
    spctl --assess --type open --context context:primary-signature -v "$DMG"
  else
    echo "  not notarized: other Macs will refuse to open it until it is (needs a Developer ID"
    echo "  identity and YAPPY_NOTARY_PROFILE); on this Mac it runs as is."
  fi
  exit 0
fi

[[ "$LAUNCH" == 1 ]] || { echo "✓ built $BUNDLE"; exit 0; }
pkill -x Yappy 2>/dev/null && sleep 0.5 || true
open "$BUNDLE"
echo "✓ Yappy is in the menu bar. Hold Left ⌥, speak, let go."
