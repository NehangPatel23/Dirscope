# Dirscope 1.1.5

## Dock and menu bar

- Opening Dirscope no longer starts a second copy of the main app for archive opens.
- The archive helper is `Dirscope Helper`, a background-only app inside `Dirscope.app`. It does not add a second Dock icon or menu bar icon.
- First launch from a GitHub download still registers that helper. People who install the zip or DMG do not need `install-app.sh` for that step.

## Install

1. Download `Dirscope-1.1.5.zip` (or the DMG).
2. Move `Dirscope.app` to `/Applications`.
3. Double-click Dirscope. If macOS says Dirscope was not opened, click **Done**, then **System Settings → Privacy & Security → Open Anyway**. If macOS says the app is **damaged**, that is a broken signature; use a newer release or build from source.
4. Open Dirscope once. This registers the background helper used to open files from archives.
5. Enable the Quick Look extension in **System Settings → General → Login Items & Extensions → Quick Look**.
6. In Finder, select a folder and press **Space** or **⌘Y**.

This build runs on Apple silicon and Intel Macs with macOS 13 or later.

If you still see the stock folder icon: close Quick Look → confirm the Quick Look toggle → `qlmanage -r` → `killall Finder`. Confirm the seal with `codesign --verify --deep --strict /Applications/Dirscope.app`.

## Archive support

- Zip and tar (including `.tar.gz` and `.tar.xz`) use in-process parsing where possible.
- `.7z` and `.rar` use a bundled `7zz` binary when present.
- Opening files from inside archives uses the background helper registered on first launch.
