#!/usr/bin/env bash
set -euo pipefail

LABEL="com.tasktimer.app"
PLIST_PATH="${HOME}/Library/LaunchAgents/${LABEL}.plist"
APP_PATH="${TASK_TIMER_APP_PATH:-/Applications/TaskTimer.app}"
ACTION="${1:-status}"
UID_NUM="$(id -u)"

case "${ACTION}" in
  enable)
    if [[ ! -d "${APP_PATH}" ]]; then
      echo "Error: ${APP_PATH} not found. Build and copy TaskTimer.app first." >&2
      exit 1
    fi
    mkdir -p "${HOME}/Library/LaunchAgents"
    cat > "${PLIST_PATH}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/open</string>
        <string>-g</string>
        <string>-a</string>
        <string>${APP_PATH}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
</dict>
</plist>
EOF
    launchctl bootout "gui/${UID_NUM}" "${PLIST_PATH}" 2>/dev/null || true
    launchctl bootstrap "gui/${UID_NUM}" "${PLIST_PATH}"
    echo "Enabled login autostart (${PLIST_PATH})"
    ;;

  disable)
    launchctl bootout "gui/${UID_NUM}" "${PLIST_PATH}" 2>/dev/null || true
    rm -f "${PLIST_PATH}"
    echo "Disabled login autostart"
    ;;

  status)
    if [[ -f "${PLIST_PATH}" ]]; then
      echo "Autostart plist: installed (${PLIST_PATH})"
    else
      echo "Autostart plist: not installed"
    fi
    if launchctl print "gui/${UID_NUM}/${LABEL}" >/dev/null 2>&1; then
      echo "LaunchAgent state: loaded"
    else
      echo "LaunchAgent state: not loaded"
    fi
    ;;

  *)
    echo "Usage: $0 <enable|disable|status>" >&2
    exit 1
    ;;
esac
