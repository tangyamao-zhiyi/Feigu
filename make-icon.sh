#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
src=Resources/FlyingMascot.png
icons=.build/AppIcon.iconset
mkdir -p "$icons"
for size in 16 32 128 256 512; do
    name="$icons/icon_${size}x${size}"
    sips -z "$size" "$size" "$src" --out "$name.png" >/dev/null
    sips -z "$((2*size))" "$((2*size))" "$src" --out "$name@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o Resources/AppIcon.icns
