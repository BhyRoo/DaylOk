#!/usr/bin/env bash
# Regenerates Resources/DaylOk.icns from Resources/icon.svg.
#
# No Xcode is available on this machine, so there is no Asset Catalog / Icon
# Composer pipeline. `sips` rasterizes the SVG at each required pixel size
# (it renders gradients and SVG filters like feDropShadow correctly) and
# `iconutil` packs the results into a standard .icns.
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="Resources/icon.svg"
ICONSET="build/DaylOk.iconset"
OUT="Resources/DaylOk.icns"

rm -rf "${ICONSET}"
mkdir -p "${ICONSET}"

declare -a SIZES=(
  "16:icon_16x16"
  "32:icon_16x16@2x"
  "32:icon_32x32"
  "64:icon_32x32@2x"
  "128:icon_128x128"
  "256:icon_128x128@2x"
  "256:icon_256x256"
  "512:icon_256x256@2x"
  "512:icon_512x512"
  "1024:icon_512x512@2x"
)

for entry in "${SIZES[@]}"; do
  size="${entry%%:*}"
  name="${entry#*:}"
  sips -s format png -z "${size}" "${size}" "${SRC}" --out "${ICONSET}/${name}.png" >/dev/null
done

iconutil -c icns "${ICONSET}" -o "${OUT}"
echo "▸ Wrote ${OUT}"
