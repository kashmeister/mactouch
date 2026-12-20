#!/bin/bash
# Regenerate MacTouch's icons and logos from the SVGs in this folder (maintainers only; build.sh uses
# the files this writes, so building needs neither tool). Needs rsvg-convert (brew install librsvg).
set -euo pipefail
cd "$(dirname "$0")"
OUT=..
MEDIA=../../docs/media
SET=$(mktemp -d)/AppIcon.iconset
mkdir -p "$SET"
for s in 16 32 128 256 512; do
    rsvg-convert -w $s -h $s icon.svg -o "$SET/icon_${s}x${s}.png"
    rsvg-convert -w $((s * 2)) -h $((s * 2)) icon.svg -o "$SET/icon_${s}x${s}@2x.png"
done
iconutil -c icns "$SET" -o "$OUT/AppIcon.icns"
rm -rf "$(dirname "$SET")"
# The menu bar icon: black and transparent, which macOS colours as a template image.
rsvg-convert -w 18 -h 18 menubar.svg -o "$OUT/MenuBarIcon.png"
rsvg-convert -w 36 -h 36 menubar.svg -o "$OUT/MenuBarIcon@2x.png"
# The README header (light and dark page) and GitHub's social preview, uploaded by hand.
cp logo-light.svg logo-dark.svg "$MEDIA/"
rsvg-convert -w 1280 -h 640 social-preview.svg -o "$MEDIA/social-preview.png"
# The app icon as a PNG, for catalogs that list MacTouch.
rsvg-convert -w 512 -h 512 icon.svg -o "$MEDIA/icon.png"
echo "icons and logos written"
