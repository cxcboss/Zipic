#!/bin/zsh
# Pinned upstream *source* rather than the mac-arm64 prebuilt (requires macOS 15).
# No package manager, script from the archive, or machine-local binary is run.
set -euo pipefail
: "${ZIPIC_WEBP_SOURCE:=}"
dest="$1"
[[ -n "$dest" && -d "$dest" && ! -L "$dest" ]]
cd "$dest"
archive=libwebp-1.6.0.tar.gz
digest=e4ab7009bf0629fd11982d4c2aa83964cf244cffba7347ecd39019a9e38c4564
if [[ -n "$ZIPIC_WEBP_SOURCE" ]]; then
  cp "$ZIPIC_WEBP_SOURCE" "$archive"
else
  curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
    --retry 3 --max-time 120 -o "$archive" \
    "https://storage.googleapis.com/downloads.webmproject.org/releases/webp/$archive"
fi
printf '%s  %s\n' "$digest" "$archive" | shasum -a 256 -c
tar xzf "$archive"
src="$dest/libwebp-1.6.0"
mkdir "$dest/objects"
cd "$dest/objects"
xcrun --sdk macosx clang -arch arm64 -mmacosx-version-min=14.0 -O2 -DNDEBUG \
  -DWEBP_USE_THREAD=1 -I"$src" -c "$src"/src/{enc,dec,dsp,utils}/*.c "$src"/sharpyuv/*.c
xcrun libtool -static -o "$dest/libzipicwebp.a" ./*.o
