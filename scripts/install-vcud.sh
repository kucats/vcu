#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$HOME/opt/vcu"
UID_NOW="$(id -u)"
# The launchd label doubles as the code-signing identifier, which macOS privacy (TCC) grants bind to.
# Keep the same VCU_LABEL across reinstalls so the Accessibility / Screen Recording grants survive.
LABEL="${VCU_LABEL:-com.kucats.vcud}"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
mkdir -p "$DEST" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
cp "$ROOT/.build/release/vcud" "$DEST/vcud"
cp "$ROOT/.build/release/vcu-mcp" "$DEST/vcu-mcp"
codesign -f -s 'vcu Local Signing' -i "$LABEL" "$DEST/vcud"
sed -e "s|__VCU_HOME__|$HOME|g" -e "s|__VCU_LABEL__|$LABEL|g" "$ROOT/packaging/vcud.plist.in" > "$PLIST"
chmod 600 "$PLIST"
TARGET="gui/$UID_NOW/$LABEL"
launchctl bootout "$TARGET" 2>/dev/null || true
# bootout may return while the previous job still owns the label.
# Poll that exact service, then bootstrap once so other errors stay visible.
attempts=0
while launchctl print "$TARGET" >/dev/null 2>&1; do
    if (( attempts >= 50 )); then
        echo "Timed out waiting for $TARGET to unload. Check launchctl print $TARGET." >&2
        exit 1
    fi
    sleep 0.1
    attempts=$((attempts + 1))
done
launchctl bootstrap "gui/$UID_NOW" "$PLIST"
launchctl enable "gui/$UID_NOW/$LABEL"
echo "Installed vcud. Socket: $HOME/Library/Application Support/vcu/vcu.sock"
