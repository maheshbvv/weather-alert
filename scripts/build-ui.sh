#!/usr/bin/env bash
# Build the Climate Alert locations window app.
# Usage: ./scripts/build-ui.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP="$PROJECT_DIR/dist/ClimateAlert.app"
BIN="$APP/Contents/MacOS/ClimateAlert"
SOURCE="$PROJECT_DIR/ui/ClimateAlertApp.swift"

SWIFTC="/usr/bin/swiftc"
if [[ ! -x "$SWIFTC" ]]; then
  echo "swiftc not found. Install the Xcode Command Line Tools first." >&2
  exit 1
fi

ICON="$PROJECT_DIR/assets/AppIcon.icns"
if [[ ! -f "$ICON" ]]; then
  echo "Missing $ICON. Run ./scripts/make-icon.sh first." >&2
  exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

"$SWIFTC" -O -swift-version 5 -parse-as-library -o "$BIN" "$SOURCE"
cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>local.climate-alert.ui</string>
    <key>CFBundleExecutable</key>
    <string>ClimateAlert</string>
    <key>CFBundleName</key>
    <string>Climate Alert</string>
    <key>CFBundleDisplayName</key>
    <string>Climate Alert</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

/usr/bin/codesign --force --sign - --identifier local.climate-alert.ui "$APP" >/dev/null
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" >/dev/null 2>&1 || true

echo "Built $APP"
echo "Open it with: open \"$APP\""
