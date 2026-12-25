<div align="center">

<img src="docs/dirscope-logo.png" alt="Dirscope logo" width="128" />

<br>

# Dirscope

### Folder previews, built for Finder.

Browse folders and archives inside **Quick Look** — no extra window, no full extraction.

Press **Space** or **⌘Y** on any folder or archive in Finder.

<br>

[![Dirscope demo — press Space to preview folders in Finder Quick Look](docs/dirscope-brag.gif)](docs/dirscope-brag.mp4)

**[▶ Full video with sound (MP4)](docs/dirscope-brag.mp4)** · Music: [Sascha Ende / ende.app](https://ende.app/en) (CC BY 4.0)

<br>

[![macOS 13+](https://img.shields.io/badge/macOS-13.0+-0A84FF?style=for-the-badge&logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Swift 5](https://img.shields.io/badge/Swift-5-FA7343?style=for-the-badge&logo=swift&logoColor=white)](https://swift.org/)
[![License MIT](https://img.shields.io/badge/License-MIT-34C759?style=for-the-badge)](LICENSE)
[![Release](https://img.shields.io/github/v/release/NehangPatel23/dirscope?style=for-the-badge&label=Release)](https://github.com/NehangPatel23/dirscope/releases)

<br>

[Download latest release](https://github.com/NehangPatel23/dirscope/releases) · [Build from source](#build-from-source) · [Developer guide](docs/DEVELOPMENT.md) · [Fine print](#fine-print)

</div>

---

## At a glance

| | |
|---|---|
| **What it is** | A native macOS host app + **Quick Look extension** that replaces Finder’s plain folder icon with a full file browser |
| **What you get** | Sortable lists, icon grids, expandable trees, archive browsing, and a side-panel inspector (syntax-colored source, Office text, images, media) |
| **What you don’t need** | Dirscope’s window open while previewing — Quick Look runs in the extension |
| **Open source** | MIT license · built from scratch in Swift, SwiftUI, AppKit, and Quick Look |

```mermaid
flowchart LR
  subgraph Finder
    Folder["📁 My Project"]
  end

  Folder -->|Space| Panel

  subgraph Panel["Quick Look panel"]
    direction TB
    subgraph Browser
      direction LR
      Tree["▾ src<br/>&nbsp;&nbsp;▾ components<br/>&nbsp;&nbsp;&nbsp;&nbsp;Button.swift"]
      Preview["preview pane<br/><i>source · Office · image · media · QL</i>"]
    end
    Footer["path › … › src&nbsp;&nbsp;▲ ▼&nbsp;&nbsp;[ List │ Icons ]"]
  end

  style Folder fill:#e8f0fe,stroke:#0A84FF,color:#1d1d1f
  style Tree fill:#f5f5f7,stroke:#d2d2d7,color:#1d1d1f
  style Preview fill:#f5f5f7,stroke:#d2d2d7,color:#1d1d1f
  style Footer fill:#ffffff,stroke:#d2d2d7,color:#6e6e73
```

---

## Features

### Quick Look — folders

| Feature | Details |
|---------|---------|
| **List & icon views** | Switch with the footer control; default is configurable |
| **Sortable columns** | Click headers to sort; optional columns via right-click |
| **Expandable tree** | Disclosure chevrons on folders; optional auto-expand with depth limit (1–7) |
| **Hidden files** | Optional dotfile display (`.gitignore`, `.env`, …) |
| **Folder-first sort** | Optional grouping of directories above files |
| **Path breadcrumb** | Footer bar showing current location (toggle in settings) |
| **Zoom** | Footer slider scales row height and icon grid size |
| **File type icons** | Every name row shows the correct Finder-style icon |
| **Light / dark mode** | List, inspect panel, and footer follow system appearance live |

**Available columns** (right-click any header to toggle):

| Column | Shows |
|--------|--------|
| Name | File or folder name + icon (always visible) |
| Modified | Content modification date |
| Created | Creation date |
| Last Opened | Content access date |
| Added | Date added to parent folder |
| Size | File size (human-readable) |
| Type | Uniform Type localized description |
| Resolution | Image pixel dimensions (from listing metadata) |
| Tags | Finder tag names |
| Owner | POSIX owner |
| Permissions | `rwx` triplet |
| Symlink | Symbolic link target |

Default visible columns: **Name**, **Modified**, **Size**, **Type**. Column presets (**Default**, **Photos**, **Code**, **All**) are in **Appearance** settings.

**Filtering** — footer-adjacent toolbar in Quick Look: search field (**Name** or **Contents**), **kind** popup (All / Images / Code / Documents / Media / Large), and expandable folder tree. Click the search field, then type. Finder keeps the keyboard while Quick Look is open, so the Dirscope app supplies the field you type in; it starts in the background when you open a preview and needs no extra permission. Breadcrumb segments in the footer are **clickable** for navigation (list tree or icon drill-down).

**iCloud** — placeholders in lists; the inspect pane coordinates download before image, media, or text preview when files are still dataless.

---

### Quick Look — archives

Open archives in Quick Look like folders — browse without extracting the whole file.

| Format | Listing | Metadata (size / date) | Side-panel preview | Open in default app |
|--------|---------|------------------------|--------------------|---------------------|
| **`.zip`** | In-process | Per entry + folder aggregates | Yes | Yes (background helper) |
| **`.tar`** | In-process | Per entry + folder aggregates | Yes | Yes |
| **`.tar.gz` / `.tgz`** | In-process (gzip + tar) | Yes | Yes | Yes |
| **`.tar.bz2`** | In-process (bzip2 + tar) | Yes | Yes | Yes |
| **`.tar.xz`** | In-process (xz + tar) | Yes | Yes | Yes |
| **`.tar.zst`** | In-process (zstd + tar) | Yes | Yes | Yes |
| **`.gz`** (single file) | Single implicit entry | — | Yes | Yes |
| **`.7z`** | Via bundled `7zz` | Limited | Yes | Yes |
| **`.rar`** | Via bundled `7zz` | Limited | Yes | Yes |
| **`.iso`** | Via bundled `7zz` (`7zz l`) | Limited | Yes | Yes |
| **`.dmg`** | `7zz l` when bundled; else **mount helper** lists mounted volume | Limited | Yes | Yes |

**Archive behaviors**

- **Nested folders** — expand with chevrons inside the archive list
- **Nested archives** — `.zip` inside `.zip` browsable as containers
- **Single-root strip** — if every entry lives under one top folder, that wrapper is skipped
- **Sandbox-safe I/O** — coordinated reads + cached bytes in the extension container
- **Zip cache** — archive data and parsed listings cached by path, size, and modification time
- **Background extract** — only the selected entry is extracted for preview or open (never the full archive)

**Opening a file inside an archive**

1. Extension extracts **one** entry to a staging folder  
2. A pending-open plist is written  
3. A headless **background helper** (LaunchAgent) opens the file via Launch Services  

Double-click, **Return**, or the footer **Open with Dirscope…** button all use this path. Reinstall with `./install-app.sh` if opens stop working. Status is shown under **Behaviors → Archive file opens**.

---

### Side-panel file preview

Click any file in the list to inspect it on the right.

| Content type | Behavior |
|--------------|----------|
| **Plain text & code** | Syntax-colored monospaced source (Swift, JS/TS, Python, Go, Rust, C-family, HTML, JSON, YAML, shell, …); **2 MB** cap with truncation notice |
| **Dotfiles & config** | `.gitignore`, `.dockerignore`, `.env*`, `.prettierrc`, `Dockerfile`, `Makefile`, … |
| **Markdown** | Source / Formatted toggle when a formatted preview is feasible |
| **CSV** | Source / Table toggle (first rows/cols as HTML table) |
| **Jupyter (`.ipynb`)** | JSON notebook source with syntax coloring |
| **Parquet** | Source metadata (footer hints + codecs) / Table sample when PLAIN uncompressed columns allow |
| **Email (`.eml` / `.mbox` / `.msg`)** | MIME/mailbox/Outlook-string harvest; Source / Formatted |
| **Chat exports** | WhatsApp text / Slack JSON sample → Source / Formatted transcript |
| **SQLite (`.db` / `.sqlite`)** | Schema Source / Table sample (`SELECT * LIMIT 100`, read-only) |
| **Plist** | XML or binary → pretty Source / nested Formatted tree |
| **`.env*`** | Values redacted by default; **Reveal secrets** toggle in the preview chrome |
| **HTML / SVG** | Source / Formatted when markup can be shown; SVG rendered as an image when possible |
| **Fonts** | Specimen preview of the family name and sample glyphs |
| **3D** | Source text when the model is readable as text; otherwise a placeholder |
| **Office documents** | Extracted text preview for `.docx`, `.xlsx`, `.pptx`, related OOXML/ODF, and RTF (not a full layout of slides or charts) |
| **Images** | Inspector with dimensions, color profile, camera/EXIF/GPS when present; iCloud placeholders download when the network allows |
| **Video & audio** | In-process player with play, scrubber, volume, and playback controls |
| **PDF** | Page preview with a thumbnail strip for multi-page documents |
| **Other system types** | System Quick Look surface when a real preview is available |
| **Folders / archives** | Placeholder — use list chevrons to navigate |

Source text is drawn as a bitmap so glyphs composite correctly inside Quick Look’s remote preview. Archive entries reuse extracted bytes for preview and HTML base URLs (no double extraction).

---

### Host app (Dirscope)

The menu-bar app is for **onboarding, settings, and extension setup** — not required during normal Quick Look use.

| Section | Purpose |
|---------|---------|
| **Dashboard** | Quick-start overview and System Settings shortcut |
| **Library** | Favorites, recents, Trash, path clipboard, archive bookmarks, folder compare |
| **Introduction** | How Dirscope fits into Finder |
| **Quick Look** | What you can do once the preview is open |
| **Extension** | Turn Dirscope on in System Settings |
| **Appearance** | Default view, text size, syntax theme, column presets, saved smart views, path breadcrumb |
| **Behaviors** | Hidden files, folder-first sort, auto-expand, nesting depth, helper status, Terminal/Editor apps, diagnostics export |
| **About** | Product summary, capabilities, diagnostics export |
| **⌘, Settings** | Same Appearance & Behaviors panes |
| **Menu bar extra** | Recents, path clipboard, helper status, Open Dirscope, Quit (hidden in background helper mode) |

The host UI uses a System Settings–style sidebar and card layout (brand mark, App / Guide sections, accent selection). **Settings sync** — preferences live in the extension container plist; changes apply live in Quick Look via Darwin notifications (no relaunch).

**Quick Look actions** — context menus include **Open in Terminal** (disk folders) and **Open in Editor** (files; archive entries are staged first). Defaults: Terminal.app and VS Code when installed, otherwise TextEdit. Configure under **Behaviors → External applications**.

---

## Install

### Option A — GitHub release (pre-built)

1. Download **`Dirscope-x.y.z.zip`** from [Releases](https://github.com/NehangPatel23/dirscope/releases)
2. Move **`Dirscope.app`** to **`/Applications`**
3. Double-click **Dirscope**. If macOS blocks it, follow [Open Dirscope the first time](#open-dirscope-the-first-time)
4. Open Dirscope once (registers the background helper used to open files from archives)
5. **System Settings → General → Login Items & Extensions → Quick Look** → enable **Dirscope** (the **Quick Look** section — Login Items “Running in background” alone does not load folder previews)
6. In Finder: select a folder → **Space** or **⌘Y**

### Open Dirscope the first time

GitHub builds are signed for distribution without Apple notarization, so the first launch is blocked. This is expected. The app is not damaged.

1. Double-click **Dirscope** in **Applications**.
2. When this dialog appears, click **Done**. Leave **Move to Trash** alone.

<p align="center">
  <img src="docs/install/gatekeeper-not-opened.png" alt="macOS dialog saying Dirscope was not opened because Apple could not verify it is free of malware" width="320" />
</p>

3. Open **System Settings → Privacy & Security**. You may need to scroll down.
4. In **Security**, find the message that Dirscope was blocked, then click **Open Anyway**.
5. Click **Open Anyway** again if macOS asks you to confirm, then enter your Mac login password.
6. Open Dirscope again. After this approval, a normal double-click works.

**Open Anyway** is available for about an hour after the blocked launch. If the button is missing, double-click Dirscope again, click **Done**, and return to **Privacy & Security**.

If you already clicked **Move to Trash**, download the zip again and start from step 1.

### Option B — Build from source (recommended for developers)

```bash
git clone https://github.com/NehangPatel23/dirscope.git
cd dirscope
./install-app.sh
```

`install-app.sh` builds, installs to `/Applications`, **re-signs and verifies** the app seal after bundling `7zz` and the background helper, registers the Quick Look appex, reloads Quick Look, and installs the LaunchAgent for `Dirscope Helper.app` (so the helper stays out of the Dock).

```bash
./install-app.sh --no-open --skip-icons   # rebuild without opening app or regenerating icons
```

Optional: `./scripts/fetch-7zz.sh` before install for sandboxed **7z/rar** support (copied into app Resources).

### Option C — Xcode

1. Open `FolderPreviewApp.xcodeproj`
2. Scheme: **FolderPreviewApp** → **⌘R**
3. Enable the extension in System Settings (as above)

---

## Fine print

> Read this section if you download binaries, care about legal clarity, or wonder why macOS warns about the app.

### Gatekeeper (ad-hoc builds)

By default, GitHub release zips are **ad-hoc signed** when no **Developer ID Application** identity is available. `scripts/release-build.sh` auto-detects Developer ID and notarizes when both that identity and `NOTARY_PROFILE` are present. After bundling the optional `7zz` helper, the release script **re-signs** the app (including ad-hoc) so the code signature stays valid.

**You may see:** *“Dirscope Not Opened. Apple could not verify Dirscope is free of malware…”*

Follow [Open Dirscope the first time](#open-dirscope-the-first-time): click **Done**, then use **System Settings → Privacy & Security → Open Anyway**.

**“Dirscope is damaged and can’t be opened”** is different — that means Gatekeeper rejected an **invalid** signature. **Open Anyway** will not repair a broken signature. Use a release built with the fixed `release-build.sh` (1.1.2+), or build from source with `./install-app.sh`.

An **Apple Development** certificate (free/local) can sign Debug builds but **cannot** produce Gatekeeper-clean notarized releases. For local Xcode runs you can set `DEVELOPMENT_TEAM` to your team ID (for example `724GWF58D7`); distribution still needs Developer ID + notary credentials.

### No Apple Developer account

| Available without $99/year | Requires paid Apple Developer Program |
|----------------------------|----------------------------------------|
| Build and run on your Mac | Mac App Store distribution |
| Ad-hoc GitHub release zip/dmg | Notarization & “identified developer” |
| Quick Look extension (local) | App Group entitlements (optional prefs sync) |
| Open-source distribution | Smooth install for strangers with zero warnings |

**Recommended path without a developer account:** build from source with `./install-app.sh`, or download the release and follow [Open Dirscope the first time](#open-dirscope-the-first-time).

### Independence & inspiration

Dirscope is an **independent, open-source project**. It is **not affiliated with, endorsed by, or derived from** any commercial product.

The **idea** of previewing folder contents from Finder Quick Look was inspired by the general concept popularized by third-party macOS utilities, including [Folder Preview on the Mac App Store](https://apps.apple.com/us/app/folder-preview/id6698876601?mt=12). Dirscope was **built from scratch** in Swift using Apple’s Quick Look APIs. It does not include, copy, or reverse-engineer code, assets, or UI from that app or any other commercial product.

### Third-party components

| Component | Use | License |
|-----------|-----|---------|
| **7-Zip (`7zz`)** | Optional bundled binary for `.7z` / `.rar` | [GNU LGPL](https://www.7-zip.org/license.txt) — see [`Vendor/README.md`](Vendor/README.md) |
| **Apple frameworks** | Quick Look, AppKit, SwiftUI | Apple SDK terms |

### Privacy

Dirscope runs locally. It does not upload folder contents or analytics to any server. Preferences and staged archive files stay on your Mac (extension container and temp directories).

### Limitations

- Complex HTML in archives may need a browser for scripts/CSS; network loads are blocked in the formatted WebKit pane
- Office layout preview uses system Quick Look when available; extracted text remains the fallback; legacy `.doc` / `.xls` / `.ppt` depend on system QL
- Finder can still intercept some keys; Dirscope also supports **j/k**, expand/collapse, and footer nav chevrons
- Typing in the search field works in Finder's Quick Look panel and needs the Dirscope app running. The background helper starts it when a preview opens, so its Dock icon appears while you search. Other apps that show Quick Look previews may not offer the typing field
- Source text prefers a live text view with Copy; a canvas fallback is used if Quick Look fails to composite glyphs
- `.dmg` listing depends on bundled `7zz`; otherwise open/mount in Finder
- App Group entitlements are not used; prefs sync via explicit container path
- Quick Look extension is sandboxed; archive opens depend on the background helper
- Files still in iCloud (dataless) need a network download before image/media preview can show pixels
- Notarized releases require a **Developer ID Application** identity and `NOTARY_PROFILE`; Apple Development alone is not enough
- **Open in Terminal** applies to on-disk folders only (not paths inside an archive listing)
- **In-app auto-update (Sparkle)** is not included; use GitHub releases or build from source
- **Batch rename**, **localization**, **Tree-sitter**, and custom Office layout engines remain out of scope
- Folder **duplicate find**, **SHA-256 copy**, **compress to zip**, **folder size rollup**, **print/PDF listing**, and **Always Open With** (Dirscope-local per extension) are available from selection actions
- On-disk folders **auto-refresh** via filesystem watch while the Quick Look session is open; use footer **Cancel** to stop search/duplicate/rollup work

---

## Usage cheat sheet

| Action | How |
|--------|-----|
| Open preview | Select folder or archive in Finder → **Space** or **⌘Y** |
| List / Icons | Footer segmented control |
| Expand folder | Click chevron in Name column |
| Move selection | Footer **up / down** chevrons |
| Preview file | Single-click in list |
| Open file | Double-click (or **Return** for archive entries) |
| Open in Terminal | Right-click a folder → **Open in Terminal** |
| Open in Editor | Right-click a file → **Open in Editor** |
| Open from archive | Double-click, **Return**, or footer **Open with Dirscope…** |
| Export diagnostics | **About** or **Behaviors → Support → Export Diagnostics…** |
| Toggle columns | Right-click column header |
| Search by name | Click the search field above the list, then type |
| Filter / smart kind | Search field + kind popup above the list |
| Saved smart views | Appearance → Views, or Views popup in Quick Look |
| Find duplicates | Selection actions → **Find Duplicates** (disk folders) |
| Copy SHA-256 | Selection actions / context menu |
| Compress to Zip… | Selection actions → save panel (host helper builds zip) |
| Contents search | Filter mode **Contents** (disk folders only) |
| Breadcrumb navigate | Click a footer path segment |
| Change settings | Dirscope app sidebar or **⌘,** |

---

## Build from source

```bash
xattr -cr .                    # if codesign complains about "resource fork"
./install-app.sh
```

Manual build:

```bash
xcodebuild -project FolderPreviewApp.xcodeproj \
  -scheme FolderPreviewApp \
  -derivedDataPath ./DerivedData \
  build
```

### Release artifacts (optional)

```bash
./scripts/fetch-7zz.sh                    # optional 7z/rar support
./scripts/release-build.sh --skip-notarize  # writes dist/Dirscope-VERSION.zip
```

Outputs: `dist/Dirscope-VERSION.zip`, `.dmg`, and `RELEASE-VERSION.md`.

Notarization is **optional**. The release script looks for a **Developer ID Application** identity and notarizes when `NOTARY_PROFILE` is also set. Without Developer ID, builds stay **ad-hoc**.

Publish to GitHub:

```bash
gh release create v1.0.0 dist/Dirscope-1.0.0.zip dist/Dirscope-1.0.0.dmg \
  --notes-file dist/RELEASE-1.0.0.md
```

---

## Troubleshooting

| Problem | Fix |
|---------|-----|
| macOS won’t open the app | [Open Dirscope the first time](#open-dirscope-the-first-time): click **Done**, then **Privacy & Security → Open Anyway** |
| “Damaged and can’t be opened” | Invalid signature — use 1.1.2+ release or `./install-app.sh`. **Open Anyway** does not repair a broken signature |
| Default folder icon / size+count in Quick Look | Enable **Quick Look → Dirscope** (not only Login Items) → close panel → `qlmanage -r` → `killall Finder`. Confirm seal: `codesign --verify --deep --strict /Applications/Dirscope.app`. Confirm sandbox: `codesign -d --entitlements - /Applications/Dirscope.app/Contents/PlugIns/FolderPreviewExtension.appex` |
| Two Dirscope entries in Login Items | Old LaunchAgent pointed at `Contents/MacOS/Dirscope` (exec icon). Turn that leftover **off**, keep the app icon entry, reinstall 1.1.2+ / `./install-app.sh` |
| Extension failed during preview | `./install-app.sh` → `killall Finder` |
| Blank source / code pane after install | Close Quick Look completely and press Space again so the new extension loads |
| Arrow keys don’t move the list | Use the footer **up / down** chevrons (Finder keeps arrow keys in Quick Look) |
| Typing a letter previews a Desktop item instead of searching | Click the search field, then type. Dirscope places its own search field over the preview so typing does not need **System & App Protection Override**. If an older build asked for that permission, you can turn Dirscope off there |
| Image shows a generic PNG icon | File may still be in iCloud; wait for download or check network, then select again |
| Archive list empty | Rebuild; ensure archive is readable |
| Archive open does nothing | Open Dirscope once, or run `./install-app.sh`; check **Behaviors → Archive file opens**; `pgrep -fl backgroundOpenHelper` |
| Search field does not take typing | Open Dirscope once so the background helper is registered, then reopen the preview and click the search field. Check **Behaviors → Archive file opens** shows the helper running |
| Two Dirscope icons in the Dock | Quit Dirscope and install 1.1.5 or later. The archive helper is a background app and should not add a second Dock icon |
| Settings not updating | Close and reopen Quick Look |
| Codesign “resource fork… detritus” | `xattr -cr DerivedData` then rebuild (`install-app.sh` clears this automatically) |
| Extension missing in Settings | Reinstall; verify `Dirscope.app/Contents/PlugIns/FolderPreviewExtension.appex` |
| Build hangs / “Operation timed out” | Project files on Desktop may be iCloud-dataless; download them locally or move the repo off iCloud Desktop |

Inspect preferences:

```bash
plutil -p ~/Library/Containers/com.folderpreview.app.preview/Data/Library/Application\ Support/Dirscope/Preferences.plist
```

---

## Architecture

```mermaid
flowchart LR
  subgraph finder [Finder]
    QL[Quick Look Space]
  end
  subgraph extension [FolderPreviewExtension]
    List[List / Icons]
    Pane[File preview pane]
    Bridge[ArchiveEntryOpenBridge]
  end
  subgraph host [Dirscope app]
    Settings[Settings UI]
    Helper[backgroundOpenHelper]
  end
  QL --> List
  List --> Pane
  Bridge -->|Darwin notify| Helper
  Settings -->|prefs plist| extension
```

**Bundle IDs:** `com.folderpreview.app` (host) · `com.folderpreview.app.preview` (extension)

**Prefs path:**

`~/Library/Containers/com.folderpreview.app.preview/Data/Library/Application Support/Dirscope/Preferences.plist`

---

## Development

See **[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)** for project layout, architecture, `install-app.sh` internals, release signing, key source files, and contributor workflow.

---

## License

MIT License — see [LICENSE](LICENSE).

---

<div align="center">

**Dirscope** — built with Swift, SwiftUI, AppKit, and Quick Look.

Independent open source · not affiliated with Folder Preview or Apple.

</div>
