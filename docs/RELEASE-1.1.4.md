# Dirscope 1.1.4

## Preview fixes

- **PDF:** pages render in the inspect pane, including a thumbnail strip for multi-page documents.
- **Video:** movies play in the inspect pane with play/pause, a scrubber, volume, and the current time.
- **Office and fonts:** Word, Excel, PowerPoint, and font files show readable content instead of a blank pane or a file icon.
- **Formatted views:** Markdown, HTML, CSV, plists, and similar files render without the blank WebKit surface that Quick Look often failed to composite.
- **Source text:** hex dumps stay on the hex path, and source panes keep their glyphs.

## Install fixes

- **First launch from a GitHub download:** opening Dirscope registers the background helper used to open files from archives. People who install the zip or DMG do not need `install-app.sh` for that step.
- **Universal build:** the app, Quick Look extension, and bundled `7zz` include both Apple silicon and Intel.
- **Release signing:** the packaged extension keeps its App Sandbox entitlement, which Quick Look requires.

## Install

1. Download `Dirscope-1.1.4.zip` (or the DMG).
2. Move `Dirscope.app` to `/Applications`.
3. First open may show an unidentified-developer warning — **Right-click → Open**, or **Privacy & Security → Open Anyway**. If macOS says the app is **damaged**, that is a broken signature; use a newer release or build from source.
4. Open Dirscope once. This registers the background helper used to open files from archives.
5. Enable the Quick Look extension in **System Settings → General → Login Items & Extensions → Quick Look**.
6. In Finder, select a folder and press **Space** or **⌘Y**.

This build runs on Apple silicon and Intel Macs with macOS 13 or later.

If you still see the stock folder icon: close Quick Look → confirm the Quick Look toggle → `qlmanage -r` → `killall Finder`. Confirm the seal with `codesign --verify --deep --strict /Applications/Dirscope.app`.

## Archive support

- Zip and tar (including `.tar.gz` and `.tar.xz`) use in-process parsing where possible.
- `.7z` and `.rar` use a bundled `7zz` binary when present.
- Opening files from inside archives uses the background helper registered on first launch.
