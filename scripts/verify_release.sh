#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ZIP_PATH="${1:-$ROOT_DIR/dist/Zipic-arm64.zip}"
ZIP_PATH="$(cd "$(dirname "$ZIP_PATH")" && pwd)/$(basename "$ZIP_PATH")"
VERSION="${ZIPIC_VERSION:-$(tr -d '\r\n' < "$ROOT_DIR/VERSION")}"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/zipic-verify.XXXXXX")"
trap 'rm -rf "$TEMP_DIR"' EXIT

# Validate the exact archive that will be published, not only the build tree.
(cd "$(dirname "$ZIP_PATH")" && shasum -a 256 -c "$(basename "$ZIP_PATH").sha256")
ditto -x -k "$ZIP_PATH" "$TEMP_DIR"
APP="$TEMP_DIR/Zipic.app"
INFO="$APP/Contents/Info.plist"
EXECUTABLE="$APP/Contents/MacOS/Zipic"

test -x "$EXECUTABLE"
test -s "$APP/Contents/Resources/AppIcon.icns"
test -s "$APP/Contents/Resources/en.lproj/InfoPlist.strings"
for lang in en zh-Hans zh-Hant; do
  test -s "$APP/Contents/Resources/$lang.lproj/InfoPlist.strings"
  test -s "$APP/Contents/Resources/$lang.lproj/Localizable.strings"
done
python3 "$ROOT_DIR/scripts/check_localizations.py" "$APP/Contents/Resources"
plutil -lint "$INFO" >/dev/null
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO")" == 'tech.xinxiao.zipic' ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO")" == "$VERSION" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO")" == "$VERSION" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$INFO")" == '14.0' ]]
[[ "$(lipo -archs "$EXECUTABLE")" == 'arm64' ]]
SDK_VERSION="${ZIPIC_RELEASE_SDK:-$(xcrun --sdk macosx --show-sdk-version)}"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :DTSDKName' "$INFO")" == "macosx$SDK_VERSION" ]]
BUILD="$(xcrun vtool -show-build "$EXECUTABLE")"
echo "$BUILD"
[[ "$(awk '$1 == "sdk" { print $2 }' <<< "$BUILD")" == "$SDK_VERSION" ]]
[[ "$(awk '$1 == "minos" { print $2 }' <<< "$BUILD")" == "14.0" ]]
QUICK="$APP/Contents/Helpers/ZipicQuick.app"
QINFO="$QUICK/Contents/Info.plist"
QBIN="$QUICK/Contents/MacOS/ZipicQuick"
test -x "$QBIN"
[[ "$(plutil -extract CFBundleIdentifier raw "$QINFO")" == 'tech.xinxiao.zipic.quick' ]]
[[ "$(plutil -extract CFBundleShortVersionString raw "$QINFO")" == "$VERSION" ]]
[[ "$(plutil -extract NSServices.0.NSMessage raw "$QINFO")" == zipicQuick ]]
[[ "$(plutil -extract NSServices.0.NSPortName raw "$QINFO")" == ZipicQuick ]]
[[ "$(plutil -extract LSUIElement raw "$QINFO")" == true ]]
[[ "$(lipo -archs "$QBIN")" == arm64 ]]
[[ "$(xcrun vtool -show-build "$QBIN" | awk '$1 == "minos" { print $2 }')" == 14.0 ]]
[[ "$(xcrun vtool -show-build "$QBIN" | awk '$1 == "sdk" { print $2 }')" == "$SDK_VERSION" ]]
FINDER="$APP/Contents/PlugIns/ZipicFinder.appex"
FINFO="$FINDER/Contents/Info.plist"
FBIN="$FINDER/Contents/MacOS/ZipicFinder"
echo "Inspecting native Finder plug-in bundle"
test -x "$FBIN"
[[ "$(plutil -extract CFBundleIdentifier raw "$FINFO")" == 'tech.xinxiao.zipic.finder' ]]
[[ "$(plutil -extract CFBundleShortVersionString raw "$FINFO")" == "$VERSION" ]]
[[ "$(plutil -extract NSExtension.NSExtensionPointIdentifier raw "$FINFO")" == com.apple.FinderSync ]]
[[ "$(plutil -extract NSExtension.NSExtensionPrincipalClass raw "$FINFO")" == ZipicFinderExtension ]]
[[ "$(lipo -archs "$FBIN")" == arm64 ]]
[[ "$(xcrun vtool -show-build "$FBIN" | awk '$1 == "minos" { print $2 }')" == 14.0 ]]
[[ "$(xcrun vtool -show-build "$FBIN" | awk '$1 == "sdk" { print $2 }')" == "$SDK_VERSION" ]]
echo "Checking native Finder plug-in signature and its exact sandbox permissions"
codesign --verify --strict "$FINDER"
codesign -d --entitlements - --xml "$FINDER" | plutil -convert xml1 -o "$TEMP_DIR/finder-entitlements.plist" -
python3 - "$TEMP_DIR/finder-entitlements.plist" "$ROOT_DIR/Resources/Finder/Entitlements.plist" <<'PYENT'
import plistlib, sys
with open(sys.argv[1], "rb") as actual, open(sys.argv[2], "rb") as expected:
    assert plistlib.load(actual) == plistlib.load(expected), "Unexpected Finder Extension entitlements"
PYENT
python3 "$ROOT_DIR/scripts/check_localizations.py" "$FINDER/Contents/Resources"
for lang in en zh-Hans zh-Hant; do
  plutil -lint "$FINDER/Contents/Resources/$lang.lproj/InfoPlist.strings"
done
for binary in "$QBIN" "$EXECUTABLE" "$FBIN"; do
  if otool -L "$binary" | tail -n +2 | grep -E '/opt/homebrew|/usr/local|/Users/'; then exit 1; fi
done
for lang in en zh-Hans zh-Hant; do
  plutil -lint "$QUICK/Contents/Resources/$lang.lproj/ServicesMenu.strings"
done
python3 "$ROOT_DIR/scripts/check_localizations.py" "$QUICK/Contents/Resources"
test -s "$APP/Contents/Resources/WebP/COPYING"
test -s "$APP/Contents/Resources/WebP/PATENTS"
codesign --verify --strict "$QUICK"
codesign --verify --deep --strict "$APP"
echo "Verified Zipic $VERSION (arm64), archive checksum, resources and ad-hoc signature."
