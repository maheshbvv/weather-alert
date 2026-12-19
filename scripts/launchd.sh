#!/usr/bin/env bash
# Install or remove Climate Alert as a macOS login item.
# Usage: ./scripts/launchd.sh install | uninstall
set -euo pipefail

LABEL="com.local.climate-alert"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$UID"
ACTION="${1:-install}"

case "$ACTION" in
  install)
    if [[ ! -f "$PROJECT_DIR/.env" ]]; then
      echo "Missing $PROJECT_DIR/.env. Copy .env.example to .env and fill it in first." >&2
      exit 1
    fi

    cd "$PROJECT_DIR"
    cargo build --release

    BIN="$PROJECT_DIR/target/release/climate-alert"
    LOG_FILE="$HOME/Library/Logs/climate-alert.log"
    ERR_FILE="$HOME/Library/Logs/climate-alert.err.log"

    mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"

    cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$BIN</string>
    </array>
    <key>WorkingDirectory</key>
    <string>$PROJECT_DIR</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>30</integer>
    <key>StandardOutPath</key>
    <string>$LOG_FILE</string>
    <key>StandardErrorPath</key>
    <string>$ERR_FILE</string>
</dict>
</plist>
EOF

    plutil -lint "$PLIST" >/dev/null
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    launchctl bootstrap "$DOMAIN" "$PLIST"
    echo "Installed $LABEL. It will start at login and restart if it stops."
    echo "Logs: $LOG_FILE and $ERR_FILE"
    ;;
  uninstall)
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    rm -f "$PLIST"
    echo "Removed $LABEL. It will not start at login anymore."
    ;;
  *)
    echo "Usage: $0 install | uninstall" >&2
    exit 2
    ;;
esac
