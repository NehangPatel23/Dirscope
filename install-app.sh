#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Dirscope.app"
BUILD_DIR="$ROOT/DerivedData/Build/Products/Release"
SOURCE_APP="$BUILD_DIR/Dirscope.app"
DEST_APP="/Applications/${APP_NAME}"
OPEN_APP=true
SKIP_ICONS=false

while [[ $# -gt 0 ]]; do
  case $1 in
    --no-open)
      OPEN_APP=false
      shift
      ;;
    --skip-icons)
      SKIP_ICONS=true
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2
      echo "Usage: $0 [--no-open] [--skip-icons]" >&2
      exit 1
      ;;
  esac
done

clear_codesign_xattrs() {
  xattr -cr "$ROOT/DerivedData" 2>/dev/null || true
  for path in FolderPreviewApp FolderPreviewExtension Shared FolderPreviewApp.xcodeproj Vendor; do
    xattr -cr "$ROOT/$path" 2>/dev/null || true
  done
}

bundle_7zz_into_app() {
  local app_path="$1"
  local resources="${app_path}/Contents/Resources"
  local vendor_7zz="${ROOT}/Vendor/7zz/7zz"
  mkdir -p "${resources}"

  if [[ ! -x "${vendor_7zz}" ]]; then
    "$ROOT/scripts/fetch-7zz.sh" >/dev/null 2>&1 || true
  fi

  if [[ -x "${vendor_7zz}" ]]; then
    cp "${vendor_7zz}" "${resources}/7zz"
    chmod +x "${resources}/7zz"
    echo "Bundled 7zz into app Resources."
  else
    echo "No 7zz bundled; run ./scripts/fetch-7zz.sh for sandboxed 7z/rar support." >&2
  fi
}

# Bundling 7zz or clearing xattrs after copy can invalidate the seal — always re-sign.
# Re-signing without --entitlements strips the Quick Look sandbox, and PlugInKit
# then drops the extension so Finder falls back to the stock folder preview.
resign_app_bundle() {
  local app_path="$1"
  local seven_zip="${app_path}/Contents/Resources/7zz"
  local appex="${app_path}/Contents/PlugIns/FolderPreviewExtension.appex"
  local appex_entitlements="$ROOT/FolderPreviewExtension/FolderPreviewExtension.entitlements"
  local dylib

  if [[ -f "${seven_zip}" ]]; then
    codesign --force --options runtime --sign - "${seven_zip}"
  fi
  # Debug builds load *.debug.dylib. Those nested libraries must use the same
  # runtime flag as the host/appex, or dyld refuses to launch the extension.
  while IFS= read -r dylib; do
    codesign --force --options runtime --sign - "${dylib}"
  done < <(find "${app_path}" -type f -name '*.dylib')
  if [[ -d "${appex}" ]]; then
    codesign --force --options runtime --entitlements "${appex_entitlements}" --sign - "${appex}"
  fi
  local helper="${app_path}/Contents/Helpers/Dirscope Helper.app"
  if [[ -d "${helper}" ]]; then
    codesign --force --options runtime --sign - "${helper}"
  fi
  codesign --force --options runtime --sign - "${app_path}"
}

require_appex_sandbox() {
  local appex="$1"
  if ! codesign -d --entitlements - "${appex}" 2>/dev/null | grep -q 'com.apple.security.app-sandbox'; then
    echo "Install failed: ${appex} is missing the App Sandbox entitlement." >&2
    exit 1
  fi
}

echo "Building Dirscope..."
clear_codesign_xattrs
if ! $SKIP_ICONS; then
  if python3 -c "import PIL" 2>/dev/null; then
    "$ROOT/scripts/generate-icons.sh"
  else
    echo "Skipping icon regeneration (Pillow not installed; using bundled icons)." >&2
    echo "  To regenerate icons: pip install Pillow, then re-run without --skip-icons." >&2
  fi
fi
clear_codesign_xattrs
xcodebuild \
  -project "$ROOT/FolderPreviewApp.xcodeproj" \
  -scheme FolderPreviewApp \
  -configuration Release \
  -derivedDataPath "$ROOT/DerivedData" \
  build

if [[ ! -d "$SOURCE_APP" ]]; then
  echo "Build failed: $SOURCE_APP not found" >&2
  exit 1
fi

bundle_7zz_into_app "${SOURCE_APP}"
"$ROOT/scripts/embed-open-helper.sh" "${SOURCE_APP}"
xattr -cr "${SOURCE_APP}" 2>/dev/null || true
echo "Re-signing build products after bundling nested tools..."
resign_app_bundle "${SOURCE_APP}"
codesign --verify --deep --strict "${SOURCE_APP}"
require_appex_sandbox "${SOURCE_APP}/Contents/PlugIns/FolderPreviewExtension.appex"

echo "Installing to ${DEST_APP}..."
rm -rf "$DEST_APP"
ditto "$SOURCE_APP" "$DEST_APP"
# Desktop/iCloud copies can attach FinderInfo xattrs that invalidate the seal.
xattr -cr "$DEST_APP" 2>/dev/null || true
echo "Re-signing installed app..."
resign_app_bundle "${DEST_APP}"
if ! codesign --verify --deep --strict "${DEST_APP}"; then
  echo "Install failed: ${DEST_APP} has an invalid code signature." >&2
  exit 1
fi
require_appex_sandbox "${DEST_APP}/Contents/PlugIns/FolderPreviewExtension.appex"

CONTAINER_PREFS="${HOME}/Library/Containers/com.folderpreview.app.preview/Data/Library/Application Support/Dirscope/Preferences.plist"
LEGACY_PREFS="${HOME}/Library/Application Support/Dirscope/Preferences.plist"
if [[ -f "${LEGACY_PREFS}" ]]; then
  mkdir -p "$(dirname "${CONTAINER_PREFS}")"
  cp "${LEGACY_PREFS}" "${CONTAINER_PREFS}"
  echo "Synced preferences to Quick Look extension container."
fi

APPEX_DEST="${DEST_APP}/Contents/PlugIns/FolderPreviewExtension.appex"
APPEX_BUILD="${SOURCE_APP}/Contents/PlugIns/FolderPreviewExtension.appex"
if [[ -d "${APPEX_BUILD}" ]]; then
  /usr/bin/pluginkit -r "${APPEX_BUILD}" >/dev/null 2>&1 || true
fi
if [[ -d "${APPEX_DEST}" ]]; then
  # Prefer the /Applications copy over leftover DerivedData or /tmp builds.
  /usr/bin/pluginkit -a "${APPEX_DEST}"
  /usr/bin/pluginkit -e use -i com.folderpreview.app.preview
  if ! /usr/bin/pluginkit -m -A -D -i com.folderpreview.app.preview | grep -q 'com.folderpreview.app.preview'; then
    echo "Install failed: Quick Look did not register com.folderpreview.app.preview." >&2
    echo "Enable Dirscope under System Settings → General → Login Items & Extensions → Quick Look." >&2
    exit 1
  fi
fi
/usr/bin/qlmanage -r >/dev/null 2>&1 || true

HELPER_BIN="${DEST_APP}/Contents/MacOS/Dirscope"
LAUNCH_AGENT="${HOME}/Library/LaunchAgents/com.folderpreview.app.openhelper.plist"
if [[ -x "${HELPER_BIN}" ]]; then
  echo "Installing background archive-open helper..."
  mkdir -p "${HOME}/Library/LaunchAgents"
  # Launch the background-only helper bundle so the helper never appears in the Dock.
  HELPER_APP="${DEST_APP}/Contents/Helpers/Dirscope Helper.app"
  cat > "${LAUNCH_AGENT}" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.folderpreview.app.openhelper</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/open</string>
    <string>-na</string>
    <string>${HELPER_APP}</string>
    <string>--args</string>
    <string>-backgroundOpenHelper</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>ProcessType</key>
  <string>Background</string>
</dict>
</plist>
PLIST
  launchctl bootout "gui/$(id -u)/com.folderpreview.app.openhelper" >/dev/null 2>&1 || true
  launchctl bootstrap "gui/$(id -u)" "${LAUNCH_AGENT}" >/dev/null 2>&1 || true
  "${HELPER_BIN}" -registerLoginItem >/dev/null 2>&1 || true
fi

# Keep a single on-disk Dirscope. The Release build is only a staging copy;
# Finder and Spotlight otherwise list both it and /Applications/Dirscope.app.
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -d "${SOURCE_APP}" ]]; then
  "${LSREGISTER}" -u "${SOURCE_APP}" >/dev/null 2>&1 || true
  rm -rf "${SOURCE_APP}"
fi

if $OPEN_APP; then
  echo "Done. Opening Dirscope..."
  open "$DEST_APP"
else
  echo "Done. Installed to ${DEST_APP} (Quick Look extension reloaded)."
fi
