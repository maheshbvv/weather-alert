#!/usr/bin/env bash
# Draw the app icon and build assets/AppIcon.icns.
# Usage: ./scripts/make-icon.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ASSETS="$PROJECT_DIR/assets"
MASTER="$ASSETS/AppIcon-1024.png"
ICONSET="$ASSETS/AppIcon.iconset"
OUTPUT="$ASSETS/AppIcon.icns"

mkdir -p "$ASSETS"
/usr/bin/swift "$SCRIPT_DIR/make-icon.swift" "$MASTER" >/dev/null

rm -rf "$ICONSET"
mkdir -p "$ICONSET"

sizes=(16 32 128 256 512)
for size in "${sizes[@]}"; do
  sips -z "$size" "$size" "$MASTER" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" "$MASTER" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done

/usr/bin/iconutil -c icns "$ICONSET" -o "$OUTPUT"
rm -rf "$ICONSET"
echo "Built $OUTPUT"
