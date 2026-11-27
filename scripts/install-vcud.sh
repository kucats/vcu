#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$HOME/opt/vcu"
UID_NOW="$(id -u)"
LABEL="com.kucats.vcud"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
mkdir -p "$DEST" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
cp "$ROOT/.build/release/vcud" "$DEST/vcud"
cp "$ROOT/.build/release/vcu-mcp" "$DEST/vcu-mcp"
codesign -f -s 'vcu Local Signing' -i com.kucats.vcud "$DEST/vcud"
sed "s|__VCU_HOME__|$HOME|g" "$ROOT/packaging/com.kucats.vcud.plist" > "$PLIST"
chmod 600 "$PLIST"
launchctl bootout "gui/$UID_NOW/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NOW" "$PLIST"
launchctl enable "gui/$UID_NOW/$LABEL"
echo "Installed vcud. Socket: $HOME/Library/Application Support/vcu/vcu.sock"
