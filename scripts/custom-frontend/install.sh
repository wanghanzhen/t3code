#!/bin/bash
# 安装（或刷新）LaunchAgent：监听已安装 T3 Code App 的版本变化，变化时运行 sync.sh。
# 请在 custom-frontend 分支的 clone 目录中执行。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="${T3_CUSTOM_FRONTEND_APP:-/Applications/T3 Code (Nightly).app}"
LABEL="${T3_CUSTOM_FRONTEND_LAUNCHD_LABEL:-com.t3-custom-frontend.sync}"
STATE_DIR="${T3_CUSTOM_FRONTEND_STATE_DIR:-$HOME/.t3-custom-frontend}"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

if [ ! -f "$APP/Contents/Info.plist" ]; then
  echo "warning: $APP not found; the agent will wait until it is installed" >&2
fi

mkdir -p "$HOME/Library/LaunchAgents" "$STATE_DIR"
cat >"$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$SCRIPT_DIR/sync.sh</string>
  </array>
  <key>WatchPaths</key>
  <array>
    <string>$APP/Contents/Info.plist</string>
    <string>$APP</string>
  </array>
  <key>StartInterval</key>
  <integer>300</integer>
  <key>RunAtLoad</key>
  <true/>
  <key>StandardOutPath</key>
  <string>$STATE_DIR/launchd.out.log</string>
  <key>StandardErrorPath</key>
  <string>$STATE_DIR/launchd.err.log</string>
</dict>
</plist>
EOF

UID_NUM=$(id -u)
launchctl bootout "gui/$UID_NUM/$LABEL" >/dev/null 2>&1 || true
launchctl bootstrap "gui/$UID_NUM" "$PLIST"
echo "Installed $PLIST"

/bin/bash "$SCRIPT_DIR/sync.sh"
