#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/TaskTimer.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"

echo "Building release binaries..."
swift build --package-path "${ROOT_DIR}" -c release

BIN_DIR="$(swift build --package-path "${ROOT_DIR}" -c release --show-bin-path)"

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}"

cp "${BIN_DIR}/TaskTimerApp" "${MACOS_DIR}/TaskTimerApp"
cp "${BIN_DIR}/task-timer" "${DIST_DIR}/task-timer"
chmod +x "${MACOS_DIR}/TaskTimerApp" "${DIST_DIR}/task-timer"

cat > "${CONTENTS_DIR}/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ja</string>
    <key>CFBundleExecutable</key>
    <string>TaskTimerApp</string>
    <key>CFBundleIdentifier</key>
    <string>com.tasktimer.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>TaskTimer</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo "Built:"
echo "  App: ${APP_BUNDLE}"
echo "  CLI: ${DIST_DIR}/task-timer"
codesign --force --deep --sign - "${APP_BUNDLE}" >/dev/null 2>&1 || true
codesign --force --sign - "${DIST_DIR}/task-timer" >/dev/null 2>&1 || true
