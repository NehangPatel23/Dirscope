# Dirscope 1.1.3

## Fixes

- **Quick Look / stock folder preview:** `install-app.sh` now re-signs after installing to `/Applications` and **fails** if `codesign --verify --deep --strict` fails. An invalid seal (for example after bundling `7zz`) caused Finder to fall back to the generic folder Quick Look.
- **Duplicate Login Items:** the archive-open LaunchAgent now runs `/usr/bin/open -na /Applications/Dirscope.app --args -backgroundOpenHelper` instead of the raw `Contents/MacOS/Dirscope` binary, so Login Items show the app icon. Turn off any leftover **exec** entry from older installs.
- **Extension enable UX:** settings and README clarify that Dirscope must be enabled under **Quick Look**, not only Login Items.
- **Sandbox:** removed a developer-only `.cursor/` temporary-exception path from the Quick Look extension entitlements.
- **Repo hygiene:** ignore iCloud conflict copies (`* 2.*`).

## Install

1. Download `Dirscope-1.1.3.zip` (or the DMG).
2. Move `Dirscope.app` to `/Applications`.
3. First open may show an unidentified-developer warning — **Right-click → Open**, or **Privacy & Security → Open Anyway**.
4. Open Dirscope once, then enable the Quick Look extension in **System Settings → General → Login Items & Extensions → Quick Look**.
5. In Finder, select a folder and press **Space** or **⌘Y**.

If you still see the stock folder icon: close Quick Look → confirm the Quick Look toggle → `qlmanage -r` → `killall Finder`. Confirm the seal with `codesign --verify --deep --strict /Applications/Dirscope.app`.

## Archive support

- Zip and tar (including `.tar.gz` and `.tar.xz`) use in-process parsing where possible.
- `.7z` and `.rar` use a bundled `7zz` binary when present.
