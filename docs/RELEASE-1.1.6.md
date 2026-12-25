# Dirscope 1.1.6

## Search you can type in

- Click the search field in a folder preview, then type. Finder keeps the keyboard while Quick Look is open, so earlier versions jumped to another file or folder instead of searching.
- No extra permission is needed. Dirscope does not ask for **System & App Protection Override** or Accessibility access.
- The Dirscope app supplies the field you type in. If it is not running, the background helper starts it hidden when you open a preview, so its Dock icon appears while you search but its window does not.
- The search field stays with its preview. It goes away when the preview closes, and it does not show on other desktops or on top of other apps' windows.
- Typing works in Finder's Quick Look panel. Other apps that show Quick Look previews may not offer the typing field.

## Name and Contents

- The search modes are now **Name** and **Contents**. Name filters the list by file name. Contents searches inside file text.
- Contents search skips images, media, archives, and other binary files, and reads UTF-16 text.
- The Contents mode is turned off for archives. It works in folders on disk.
- Kind and tag filters keep a folder only when something inside it matches, so you can still browse to the matches. Folders with no match drop out a moment after you pick the filter.

## List fixes

- Column headings stay fixed above the list. Rows no longer draw over the headings or the toolbar after scrolling.

## Install

1. Download `Dirscope-1.1.6.zip` (or the DMG).
2. Move `Dirscope.app` to `/Applications`.
3. Double-click Dirscope. If macOS says Dirscope was not opened, click **Done**, then **System Settings → Privacy & Security → Open Anyway**. If macOS says the app is **damaged**, that is a broken signature; use a newer release or build from source.
4. Open Dirscope once. This registers the background helper used to open files from archives and to start Dirscope for search.
5. Enable the Quick Look extension in **System Settings → General → Login Items & Extensions → Quick Look**.
6. In Finder, select a folder and press **Space** or **⌘Y**.

This build runs on Apple silicon and Intel Macs with macOS 13 or later.

Updating from an earlier version: quit Dirscope, replace the app in `/Applications`, and open it once. Opening it replaces the background helper left running by the earlier version.

If the first preview after installing or updating shows the stock folder icon, close it and press **Space** again. If it keeps showing: close Quick Look → confirm the Quick Look toggle → `qlmanage -r` → `killall Finder`. Confirm the seal with `codesign --verify --deep --strict /Applications/Dirscope.app`.

## Archive support

- Zip and tar (including `.tar.gz` and `.tar.xz`) use in-process parsing where possible.
- `.7z` and `.rar` use a bundled `7zz` binary when present.
- Opening files from inside archives uses the background helper registered on first launch.
