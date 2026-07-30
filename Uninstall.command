#!/bin/bash
set -euo pipefail

LABEL="com.local.codex-usage-bar"
TARGET_DIR="$HOME/Library/Application Support/CodexUsageBar"
PLIST_PATH="$HOME/Library/LaunchAgents/$LABEL.plist"
LAUNCHER_APP="$HOME/Applications/Codex Usage Bar.app"
USER_DOMAIN="gui/$(id -u)"

launchctl bootout "$USER_DOMAIN/$LABEL" >/dev/null 2>&1 || true
rm -f "$PLIST_PATH"

if [ "$TARGET_DIR" = "$HOME/Library/Application Support/CodexUsageBar" ]; then
    rm -rf "$TARGET_DIR"
fi

if [ "$LAUNCHER_APP" = "$HOME/Applications/Codex Usage Bar.app" ]; then
    rm -rf "$LAUNCHER_APP"
fi

echo "Codex Usage Bar, автозапуск и ярлык приложения удалены."
