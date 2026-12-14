#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
XCODE_BUILD="$(xcodebuild -version | awk '/^Build version / { print $3 }')"
[[ -d "$SDKROOT" && -n "$XCODE_BUILD" ]]
if [[ -n "${ZIPIC_RELEASE_SDK:-}" && "$SDK_VERSION" != "$ZIPIC_RELEASE_SDK" ]]; then
  echo "Expected macOS SDK $ZIPIC_RELEASE_SDK; found $SDK_VERSION." >&2
  exit 1
fi
echo "Xcode build $XCODE_BUILD, macOS SDK $SDK_VERSION"
DIST_DIR="$ROOT_DIR/dist"
VERSION="${ZIPIC_VERSION:-$(tr -d '\r\n' < "$ROOT_DIR/VERSION")}"
if [[ ! "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
  echo "Invalid version: $VERSION" >&2
  exit 1
fi
PRODUCT_NAME="Zipic"
APP_NAME="Zipic"
ICON_NAME="AppIcon"
APP_DIR="$DIST_DIR/$APP_NAME.app"
EXECUTABLE_PATH="$APP_DIR/Contents/MacOS/$PRODUCT_NAME"
FRAMEWORKS_DIR="$APP_DIR/Contents/Frameworks"
RESOURCES_DIR="$APP_DIR/Contents/Resources"
INFO_PLIST="$APP_DIR/Contents/Info.plist"
ZIP_PATH="$DIST_DIR/$APP_NAME-arm64.zip"
SOURCE_ICON_PATH="$ROOT_DIR/Resources/$ICON_NAME.icns"
LOCALIZATION_SOURCE_DIR="$ROOT_DIR/Resources/Localizations"

cd "$ROOT_DIR"

# The checked-in icon is the release input. Regenerate it explicitly when
# the source artwork changes, never as a side effect of verifying a checkout.
test -s "$SOURCE_ICON_PATH"
[[ ! -L "$DIST_DIR" && ! -L "$ROOT_DIR/.build" ]]

# A fresh native SwiftPM build forwards the selected SDK to the Swift driver
# for both compilation and Darwin linking. Never package an executable left
# by a different SDK, backend, or test build.
mkdir -p "$ROOT_DIR/.build"
SCRATCH="$(mktemp -d "$ROOT_DIR/.build/zipic-release.XXXXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
mkdir "$SCRATCH/codec"
zsh "$ROOT_DIR/scripts/build_webp.sh" "$SCRATCH/codec"
codecFlags=(-Xcc -DZIPIC_STATIC_WEBP -Xcc "-I$SCRATCH/codec/libwebp-1.6.0/src"
            -Xlinker "$SCRATCH/codec/libzipicwebp.a")
commonFlags=(--build-system native --scratch-path "$SCRATCH/swift" --sdk "$SDKROOT"
             -c release --arch arm64 "${codecFlags[@]}")
if [[ "${ZIPIC_RUN_TESTS:-0}" == 1 ]]; then
  ZIPIC_REQUIRE_WEBP=1 xcrun --sdk macosx swift test "${commonFlags[@]}" --no-parallel
fi
buildFlags=("${commonFlags[@]}" --product "$PRODUCT_NAME")
xcrun --sdk macosx swift build "${commonFlags[@]}" --product ZipicQuick
xcrun --sdk macosx swift build "${commonFlags[@]}" --product ZipicFinder
xcrun --sdk macosx swift build -v "${buildFlags[@]}" -Xswiftc -Xclang-linker -Xswiftc -v
BUILD_DIR="$(xcrun --sdk macosx swift build "${buildFlags[@]}" --show-bin-path)"
BUILD_DIR="$(cd "$BUILD_DIR" && pwd -P)"
[[ "$BUILD_DIR" == "$SCRATCH/"* && -x "$BUILD_DIR/$PRODUCT_NAME" ]]

# Check the linker output before mutating dist. Do not rewrite the load command.
MACHO_BUILD="$(xcrun vtool -show-build "$BUILD_DIR/$PRODUCT_NAME")"
echo "$MACHO_BUILD"
[[ "$(awk '$1 == "sdk" { print $2 }' <<< "$MACHO_BUILD")" == "$SDK_VERSION" ]]
[[ "$(awk '$1 == "minos" { print $2 }' <<< "$MACHO_BUILD")" == 14.0 ]]

mkdir -p "$DIST_DIR"
rm -rf "$APP_DIR"
rm -f "$ZIP_PATH" "$ZIP_PATH.sha256"
mkdir -p "$APP_DIR/Contents/MacOS" "$RESOURCES_DIR" "$FRAMEWORKS_DIR"

cp "$BUILD_DIR/$PRODUCT_NAME" "$EXECUTABLE_PATH"
cp "$SOURCE_ICON_PATH" "$RESOURCES_DIR/$ICON_NAME.icns"
if [[ -d "$LOCALIZATION_SOURCE_DIR" ]]; then
  cp -R "$LOCALIZATION_SOURCE_DIR"/. "$RESOURCES_DIR/"
fi
for lang in en zh-Hans zh-Hant; do
  cp "$ROOT_DIR/Sources/TuyaCore/Resources/$lang.lproj/Localizable.strings" "$RESOURCES_DIR/$lang.lproj/"
done
chmod +x "$EXECUTABLE_PATH"

cat > "$INFO_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh-Hans</string>
    <key>CFBundleLocalizations</key>
    <array><string>zh-Hans</string><string>zh-Hant</string><string>en</string></array>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleExecutable</key>
    <string>$PRODUCT_NAME</string>
    <key>CFBundleIconFile</key>
    <string>$ICON_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>tech.xinxiao.zipic</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
    <key>DTSDKName</key>
    <string>macosx$SDK_VERSION</string>
    <key>DTXcodeBuild</key>
    <string>$XCODE_BUILD</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.graphics-design</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

install_name_tool -add_rpath "@executable_path/../Frameworks" "$EXECUTABLE_PATH" 2>/dev/null || true

xcrun swift-stdlib-tool \
  --copy \
  --scan-executable "$EXECUTABLE_PATH" \
  --destination "$FRAMEWORKS_DIR" \
  --platform macosx

HELPER="$APP_DIR/Contents/Helpers/ZipicQuick.app"
mkdir -p "$HELPER/Contents/MacOS" "$HELPER/Contents/Resources" "$RESOURCES_DIR/WebP"
cp "$BUILD_DIR/ZipicQuick" "$HELPER/Contents/MacOS/"
cp "$ROOT_DIR/Resources/Quick/Info.plist" "$HELPER/Contents/Info.plist"
for key in CFBundleVersion CFBundleShortVersionString; do
  plutil -insert "$key" -string "$VERSION" "$HELPER/Contents/Info.plist"
done
cp "$SOURCE_ICON_PATH" "$HELPER/Contents/Resources/$ICON_NAME.icns"
for lang in en zh-Hans zh-Hant; do
  mkdir "$HELPER/Contents/Resources/$lang.lproj"
  cp "$RESOURCES_DIR/$lang.lproj/"{Localizable,ServicesMenu}.strings "$HELPER/Contents/Resources/$lang.lproj/"
done
FINDER="$APP_DIR/Contents/PlugIns/ZipicFinder.appex"
mkdir -p "$FINDER/Contents/MacOS" "$FINDER/Contents/Resources"
cp "$BUILD_DIR/ZipicFinder" "$FINDER/Contents/MacOS/"
cp "$ROOT_DIR/Resources/Finder/Info.plist" "$FINDER/Contents/Info.plist"
for key in CFBundleVersion CFBundleShortVersionString; do
  plutil -insert "$key" -string "$VERSION" "$FINDER/Contents/Info.plist"
done
for lang in en zh-Hans zh-Hant; do
  mkdir "$FINDER/Contents/Resources/$lang.lproj"
  cp "$RESOURCES_DIR/$lang.lproj/Localizable.strings" "$FINDER/Contents/Resources/$lang.lproj/"
  cp "$ROOT_DIR/Resources/Finder/$lang.lproj/InfoPlist.strings" "$FINDER/Contents/Resources/$lang.lproj/"
done
cp "$SCRATCH/codec/libwebp-1.6.0/"{COPYING,PATENTS,AUTHORS} "$RESOURCES_DIR/WebP/"
xattr -cr "$APP_DIR"
codesign --force --sign - "$HELPER" >/dev/null
codesign --force --sign - --entitlements "$ROOT_DIR/Resources/Finder/Entitlements.plist" "$FINDER" >/dev/null
codesign --force --sign - "$APP_DIR" >/dev/null

ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"

/usr/bin/plutil -lint "$INFO_PLIST" >/dev/null
codesign --verify --deep --strict "$APP_DIR"
(cd "$DIST_DIR" && shasum -a 256 "$(basename "$ZIP_PATH")" > "$(basename "$ZIP_PATH").sha256")

echo "Version: $VERSION"
echo "App: $APP_DIR"
echo "Zip: $ZIP_PATH"
