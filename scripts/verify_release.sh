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
codesign --verify --deep --strict "$APP"
echo "Verified Zipic $VERSION (arm64), archive checksum, resources and ad-hoc signature."
