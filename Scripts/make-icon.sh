#!/usr/bin/env bash
#
# Generates the app icon.
#
# TestFlight and the App Store reject a build with no icon:
#
#   Validation failed. Missing Info.plist value. A value for the Info.plist
#   key 'CFBundleIconName' is missing in the bundle.
#   Validation failed. Missing required icon file. The bundle does not contain
#   an app icon for iPhone / iPod Touch of exactly '120x120' pixels.
#
# One 1024x1024 image in the asset catalog is enough: Xcode derives every other
# size from it and fills in CFBundleIconName. The source must be opaque RGB
# with no alpha, and full-bleed square -- iOS applies the rounded mask itself.
#
# Original artwork: a downward arrow over a baseline, the ordinary "save to
# device" motif. Replace AppIcon.png with your own 1024x1024 opaque PNG any
# time; nothing here is load-bearing beyond the file's name and size.
#
#   ./Scripts/make-icon.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${ROOT}/YTDLPHub/Assets.xcassets/AppIcon.appiconset/AppIcon.png"

# ImageMagick 7 exposes everything under `magick`; on 6, `identify` is its own
# binary rather than a subcommand.
if command -v magick >/dev/null 2>&1; then
    IM=(magick)
    IDENTIFY=(magick identify)
elif command -v convert >/dev/null 2>&1; then
    IM=(convert)
    IDENTIFY=(identify)
else
    echo "error: ImageMagick is required (brew install imagemagick)." >&2
    exit 1
fi

# Geometry on a 1024 canvas, centred on x=512. The arrowhead overlaps the stem
# by a few pixels so the join is seamless after antialiasing.
"${IM[@]}" -size 1024x1024 "gradient:#242B47-#141728" \
    -fill '#F4F6FB' -stroke none \
    -draw 'roundrectangle 481,220 543,573 31,31' \
    -draw 'polygon 391,563 633,563 512,732' \
    -draw 'roundrectangle 287,794 737,837 21,21' \
    -alpha off -colorspace sRGB \
    "PNG24:${OUT}"

echo "wrote ${OUT}"
"${IDENTIFY[@]}" -format 'verified: %wx%h %[channels] depth %z\n' "${OUT}"
