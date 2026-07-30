#!/bin/bash
set -euo pipefail

LABEL="com.local.codex-usage-bar"
SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
TARGET_DIR="$HOME/Library/Application Support/CodexUsageBar"
PLIST_PATH="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG_DIR="$TARGET_DIR/logs"
LAUNCHER_APP="$HOME/Applications/Codex Usage Bar.app"

find_python() {
    local candidate
    for candidate in \
        "$(command -v python3 2>/dev/null || true)" \
        "/opt/homebrew/bin/python3" \
        "/usr/local/bin/python3" \
        "/usr/bin/python3"
    do
        if [ -n "$candidate" ] && [ -x "$candidate" ] && "$candidate" -c "import json, urllib.request" >/dev/null 2>&1; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

find_codex() {
    local candidate found
    candidate="$(command -v codex 2>/dev/null || true)"
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
        printf '%s\n' "$candidate"
        return 0
    fi
    for candidate in \
        "$HOME/.codex/bin/codex" \
        "/Applications/Codex.app/Contents/MacOS/codex" \
        "/Applications/Codex.app/Contents/Resources/codex" \
        "$HOME/Applications/Codex.app/Contents/MacOS/codex" \
        "$HOME/Applications/Codex.app/Contents/Resources/codex"
    do
        if [ -x "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    for candidate in \
        "/Applications/Codex.app/Contents" \
        "$HOME/Applications/Codex.app/Contents" \
        "/Applications/ChatGPT.app/Contents"
    do
        if [ -d "$candidate" ]; then
            found="$(find "$candidate" -type f -name codex -perm -111 -print -quit 2>/dev/null || true)"
            if [ -n "$found" ]; then
                printf '%s\n' "$found"
                return 0
            fi
        fi
    done
    return 1
}

PYTHON_BIN="$(find_python || true)"
if [ -z "$PYTHON_BIN" ]; then
    echo
    echo "Не найден Python 3."
    echo "Установите Python 3, затем снова запустите:"
    echo "  bash \"$0\""
    exit 1
fi

CODEX_BIN="$(find_codex || true)"
if [ -z "$CODEX_BIN" ]; then
    echo
    echo "Не найден локальный исполняемый файл Codex."
    echo "Установите/запустите Codex или добавьте Codex CLI в PATH, затем повторите установку."
    exit 1
fi

SWIFTC_BIN="$(xcrun --find swiftc 2>/dev/null || true)"
if [ -z "$SWIFTC_BIN" ] || [ ! -x "$SWIFTC_BIN" ]; then
    echo
    echo "Не найден Swift compiler из Xcode Command Line Tools."
    echo "Установите Xcode Command Line Tools и повторите установку."
    exit 1
fi

mkdir -p "$TARGET_DIR" "$LOG_DIR" "$HOME/Library/LaunchAgents"
install -m 0644 "$SCRIPT_DIR/agent_limits.py" "$TARGET_DIR/agent_limits.py"
install -m 0644 "$SCRIPT_DIR/usage_data.py" "$TARGET_DIR/usage_data.py"
install -m 0644 "$SCRIPT_DIR/active_codex_context_mac.js" "$TARGET_DIR/active_codex_context_mac.js"
install -m 0644 "$SCRIPT_DIR/usage_menu_bar.swift" "$TARGET_DIR/usage_menu_bar.swift"
rm -f "$TARGET_DIR/claude_usage_cache.json"

mkdir -p "$TARGET_DIR/module-cache/clang" "$TARGET_DIR/module-cache/swift"
CLANG_MODULE_CACHE_PATH="$TARGET_DIR/module-cache/clang" \
SWIFT_MODULECACHE_PATH="$TARGET_DIR/module-cache/swift" \
/usr/bin/xcrun swiftc \
    -parse-as-library \
    -swift-version 5 \
    -framework AppKit \
    -framework Foundation \
    "$SCRIPT_DIR/usage_menu_bar.swift" \
    -o "$TARGET_DIR/agent_usage_menu_bar"

ICON_BUILD_DIR="$(mktemp -d /private/tmp/codex-usage-icon.XXXXXX)"
ICONSET_DIR="$ICON_BUILD_DIR/CodexUsageBar.iconset"
mkdir -p "$ICONSET_DIR"
CLANG_MODULE_CACHE_PATH="$TARGET_DIR/module-cache/clang" \
SWIFT_MODULECACHE_PATH="$TARGET_DIR/module-cache/swift" \
/usr/bin/xcrun swiftc \
    -swift-version 5 \
    -framework AppKit \
    -framework Foundation \
    "$SCRIPT_DIR/launcher_app/generate_icon.swift" \
    -o "$ICON_BUILD_DIR/generate_icon"
"$ICON_BUILD_DIR/generate_icon" "$ICON_BUILD_DIR/icon_1024.png"
for spec in \
    "16 icon_16x16.png" \
    "32 icon_16x16@2x.png" \
    "32 icon_32x32.png" \
    "64 icon_32x32@2x.png" \
    "128 icon_128x128.png" \
    "256 icon_128x128@2x.png" \
    "256 icon_256x256.png" \
    "512 icon_256x256@2x.png" \
    "512 icon_512x512.png" \
    "1024 icon_512x512@2x.png"
do
    size="${spec%% *}"
    name="${spec#* }"
    /usr/bin/sips -z "$size" "$size" "$ICON_BUILD_DIR/icon_1024.png" \
        --out "$ICONSET_DIR/$name" >/dev/null
done
/usr/bin/iconutil -c icns "$ICONSET_DIR" -o "$ICON_BUILD_DIR/CodexUsageBar.icns"

mkdir -p "$LAUNCHER_APP/Contents/MacOS" "$LAUNCHER_APP/Contents/Resources"
install -m 0644 "$SCRIPT_DIR/launcher_app/Info.plist" "$LAUNCHER_APP/Contents/Info.plist"
install -m 0755 \
    "$SCRIPT_DIR/launcher_app/CodexUsageBarLauncher" \
    "$LAUNCHER_APP/Contents/MacOS/CodexUsageBarLauncher"
install -m 0644 \
    "$ICON_BUILD_DIR/CodexUsageBar.icns" \
    "$LAUNCHER_APP/Contents/Resources/CodexUsageBar.icns"
touch "$LAUNCHER_APP"
/bin/rm -rf -- "$ICON_BUILD_DIR"

cat >"$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$TARGET_DIR/agent_usage_menu_bar</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>CODEX_EXE</key>
        <string>$CODEX_BIN</string>
        <key>CODEX_HOME</key>
        <string>$HOME/.codex</string>
        <key>PYTHON_EXE</key>
        <string>$PYTHON_BIN</string>
        <key>PATH</key>
        <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>StandardOutPath</key>
    <string>$LOG_DIR/stdout.log</string>
    <key>StandardErrorPath</key>
    <string>$LOG_DIR/stderr.log</string>
</dict>
</plist>
PLIST

plutil -lint "$PLIST_PATH" >/dev/null
USER_DOMAIN="gui/$(id -u)"
launchctl bootout "$USER_DOMAIN/$LABEL" >/dev/null 2>&1 || true
if ! launchctl bootstrap "$USER_DOMAIN" "$PLIST_PATH" >/dev/null 2>&1; then
    sleep 1
    launchctl bootstrap "$USER_DOMAIN" "$PLIST_PATH"
fi
launchctl kickstart -k "$USER_DOMAIN/$LABEL"

echo
echo "Codex Usage Bar установлен в menu bar и добавлен в автозапуск."
echo "Ярлык приложения: $LAUNCHER_APP"
echo "Источник всех лимитов: локальный Codex app-server — $CODEX_BIN"
echo
echo "Для определения модели Codex разрешите Accessibility для osascript/Python,"
echo "если macOS покажет запрос: System Settings → Privacy & Security → Accessibility."
echo
echo "Проверка данных:"
echo "  CODEX_EXE=\"$CODEX_BIN\" \"$PYTHON_BIN\" \"$TARGET_DIR/agent_limits.py\""
echo
echo "Логи:"
echo "  $LOG_DIR/stderr.log"
