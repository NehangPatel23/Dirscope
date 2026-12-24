#!/bin/bash
set -euo pipefail

# Embed a background-only helper app. Launching a second copy of Dirscope.app
# makes Launch Services add another Dock icon before the process can hide itself.
APP_PATH="${1:-}"
if [[ -z "${APP_PATH}" || ! -d "${APP_PATH}" ]]; then
  echo "Usage: $0 /path/to/Dirscope.app" >&2
  exit 1
fi

HELPER_APP="${APP_PATH}/Contents/Helpers/Dirscope Helper.app"
HOST_BIN="${APP_PATH}/Contents/MacOS/Dirscope"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_PATH}/Contents/Info.plist" 2>/dev/null || echo "1.0")"

if [[ ! -x "${HOST_BIN}" ]]; then
  echo "Cannot embed helper: ${HOST_BIN} is missing." >&2
  exit 1
fi

rm -rf "${HELPER_APP}"
mkdir -p "${HELPER_APP}/Contents/MacOS"
cp "${HOST_BIN}" "${HELPER_APP}/Contents/MacOS/Dirscope"
chmod +x "${HELPER_APP}/Contents/MacOS/Dirscope"

cat > "${HELPER_APP}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>Dirscope</string>
  <key>CFBundleIdentifier</key>
  <string>com.folderpreview.app.openhelper</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Dirscope Helper</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${VERSION}</string>
  <key>LSBackgroundOnly</key>
  <true/>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
EOF

echo "Embedded background-only open helper."
