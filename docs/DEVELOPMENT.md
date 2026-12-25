# Dirscope — Developer Guide

Technical documentation for contributors and maintainers. For install, features, and user-facing fine print, see the [main README](../README.md).

---

## Requirements

| Requirement | Notes |
|-------------|--------|
| **macOS 13.0+** (Ventura) | Quick Look extension target |
| **Xcode 15+** | Tested with Xcode 16 / macOS 26 SDK |
| **Apple Silicon or Intel** | Universal build |
| **Pillow** (optional) | `pip install Pillow` — only for `scripts/generate-icons.sh` |
| **7zz** (optional) | `./scripts/fetch-7zz.sh` — bundled into app for sandboxed 7z/rar |

---

## Project structure

Dirscope is two Xcode targets plus shared code:

| Target | Role |
|--------|------|
| **Dirscope** (`FolderPreviewApp`) | Host app — onboarding, settings, extension setup |
| **FolderPreviewExtension** | Quick Look preview UI embedded in Finder |

Shared models, settings, theme, and content loaders live in `Shared/` and compile into both targets.

```
Dirscope/
├── FolderPreviewApp/              Host app (SwiftUI)
│   ├── FolderPreviewAppApp.swift  App entry point
│   ├── ContentView.swift          Sidebar navigation shell
│   ├── AppSidebar.swift           Sidebar sections
│   ├── AppVisualKit.swift         SettingsPage shell, cards, brand mark, accent
│   ├── AppBranding.swift          App name, colors, icon helpers
│   ├── DashboardView.swift        Landing page
│   ├── IntroductionView.swift     Onboarding
│   ├── ExtensionPageView.swift    Extension setup guide
│   ├── QuickLookPageView.swift    Quick Look usage guide
│   ├── SettingsPagesView.swift    Appearance & Behaviors pages
│   ├── AboutPageView.swift        About & capabilities
│   ├── DiagnosticsExporter.swift Support bundle export (zip)
│   ├── DirscopeMenuBarExtra.swift Menu bar recents & helper status
│   └── Settings/                  Settings form views
│
├── FolderPreviewExtension/        Quick Look extension (AppKit)
│   ├── PreviewViewController.swift   QL entry point, list ↔ pane layout
│   ├── FolderContentsTableView.swift List view
│   ├── FolderContentsCollectionView.swift  Icon grid view
│   ├── FilePreviewPaneView.swift     Side-panel preview (source canvas, media, Office, QL)
│   ├── FileItemLauncher.swift        Double-click open (extracts archive entries)
│   ├── PreviewFooterView.swift       Path, nav chevrons, count, view switcher, zoom
│   ├── FolderTreeModel.swift         Expandable folder tree
│   ├── ThumbnailProvider.swift       Inline thumbnail generation
│   └── FileIconCache.swift           Cached file type icons
│
├── Shared/                        Shared by app + extension
│   ├── PreviewSettings.swift      Settings accessors, defaults & migrations
│   ├── SharedPreferencesStore.swift  File-backed prefs + Darwin notifications
│   ├── FolderContentLoader.swift  Directory listing
│   ├── ContentSearchIndex.swift   ContentSearchRunner (name/content filter)
│   ├── PreviewSmartFilter.swift   Kind popup filters (images, code, …)
│   ├── ArchiveContentLoader.swift Archive listing & entry extraction
│   ├── ArchiveDMGMountBridge.swift  DMG mount helper (extension ↔ host)
│   ├── ArchiveEntryOpenBridge.swift Staged archive opens (extension → helper)
│   ├── ArchiveSandboxAccess.swift Sandbox-safe archive reads & temp copies
│   ├── ZipArchiveReader.swift     In-process zip parser (store + deflate)
│   ├── TarArchiveReader.swift     In-process tar/gz; xz via subprocess
│   ├── FileItem.swift             File/folder/archive-entry model
│   ├── PreviewColumn.swift        Column definitions
│   ├── PreviewTheme.swift         Colors, fonts, layout constants
│   ├── InlineFilePreviewLoader.swift  Text/code preview detection (2 MB cap)
│   ├── RichTextPreviewSupport.swift   Markdown/HTML helpers + SourceSyntaxHighlighter
│   ├── StructuredDataPreview.swift    CSV table, Parquet schema summaries
│   ├── ParquetFooterReader.swift      Parquet footer metadata
│   ├── CloudFileAccess.swift          iCloud materialize / cancel on selection change
│   └── OfficeDocumentPreview.swift    OOXML/ODF/RTF text extraction
│
├── docs/
│   └── DEVELOPMENT.md             This file
│
├── scripts/
│   ├── generate-icons.sh          Regenerate AppIcon + AppMark assets
│   ├── fetch-7zz.sh               Download or copy 7zz into Vendor/
│   ├── release-build.sh           Release build, optional notarization
│   ├── rebuild-and-install.sh     Debounced rebuild (Cursor hook)
│   └── watch-and-install.sh       Filesystem watcher for continuous rebuilds
│
├── Vendor/
│   └── README.md                  7-Zip bundling notes (binary gitignored)
│
├── .cursor/
│   ├── hooks.json                 Rebuild after agent edits Swift/plist files
│   └── hooks/rebuild-after-edit.sh
│
├── install-app.sh                 Build, install, and reload Quick Look
└── FolderPreviewApp.xcodeproj     Xcode project
```

---

## `install-app.sh` — what it does

From the project root:

```bash
./install-app.sh
```

The script runs these steps in order:

1. **Clear extended attributes** (`xattr -cr`) on `DerivedData` and source folders to avoid codesign “resource fork” failures
2. **Regenerate icons** from `scripts/icon-source.png` (skipped with `--skip-icons`, or when Pillow is missing)
3. **Build** with `xcodebuild -configuration Release` → `DerivedData/Build/Products/Release/Dirscope.app`
4. **Bundle `7zz`** into app Resources when `Vendor/7zz/7zz` exists (or after `fetch-7zz.sh`)
5. **Re-sign** nested `7zz`, any `*.dylib` (including Debug `*.debug.dylib`), the appex (with the Quick Look sandbox entitlements), and the app (ad-hoc), then `codesign --verify --deep --strict`. Re-signing the appex without those entitlements makes PlugInKit drop the extension. Nested dylibs must keep the same runtime flag as the appex or dyld refuses to launch it.
6. **Install** to `/Applications/Dirscope.app`, clear xattrs, **re-sign again**, and fail the install if verification fails or the appex is unsandboxed
7. **Sync legacy preferences** from `~/Library/Application Support/Dirscope/Preferences.plist` into the extension container (if present)
8. **Register** `FolderPreviewExtension.appex` with PlugInKit, fail if the plugin is missing, and **reload Quick Look** (`qlmanage -r`)
9. **Install LaunchAgent** `com.folderpreview.app.openhelper` → `open -na "Dirscope.app/Contents/Helpers/Dirscope Helper.app" --args -backgroundOpenHelper` at login
10. **Remove the DerivedData staging copy** so Finder and Spotlight list only `/Applications/Dirscope.app`
11. **Open the app** (skipped with `--no-open`)

Fast iteration:

```bash
./install-app.sh --no-open --skip-icons
```

---

## Architecture

### Settings storage

Preferences are written to a plist at:

```
~/Library/Containers/com.folderpreview.app.preview/Data/Library/Application Support/Dirscope/Preferences.plist
```

The host app writes to this path explicitly (it is **not** sandboxed). The Quick Look extension reads and writes from its own Application Support directory, which resolves to the same location.

**Legacy migration:** `~/Library/Application Support/Dirscope/Preferences.plist` is copied into the container on install / first host-app launch.

**Schema migration:** `displaySettingsMigratedV2` runs only in the host app and removes the deprecated **Preview** column from saved column layouts (file type icons always appear in the **Name** column now).

**Live updates:** When settings change, `SharedPreferencesStore` posts:

- A `NotificationCenter` notification (in-process)
- A Darwin notify event (cross-process, for the extension)

The extension’s `PreviewViewController` observes both and reapplies settings without closing Quick Look. Preference writes are skipped when values are unchanged. Migrations run only in the host app (not during extension reload) to avoid feedback loops.

**App Groups:** Not used — would require a paid Apple Developer provisioning profile. Prefs sync via explicit container path instead.

### Archive loading

| Layer | Responsibility |
|-------|----------------|
| `ArchiveSandboxAccess` | `NSFileCoordinator` reads; in-memory data cache; temp copies in extension container |
| `ZipArchiveReader` | In-process central directory parse; store + deflate extraction |
| `TarArchiveReader` | USTAR parse; gzip in-process; `.tar.xz` via `/usr/bin/xz` on sandbox copy |
| `ExternalArchiveTool` | Bundled `Contents/Resources/7zz`, then Homebrew paths |
| `ArchiveContentLoader` | Format dispatch, tree building, folder metadata aggregation, listing cache |

Archive entries are `FileItem` values with `isArchiveEntry = true` and a `relativePath` inside the archive.

**Listing cache:** Parsed entry lists keyed by archive path + file size + modification time.

**Zip entry cache:** Raw archive bytes cached per path/size/mtime in `ArchiveSandboxAccess`.

External tools (`unzip`, `tar`, `gzip`) remain fallbacks when in-process parsing is insufficient.

### Archive entry open

The Quick Look extension is sandboxed and cannot open staged files in external apps directly.

```
Extension                          Background helper (Dirscope)
─────────                          ────────────────────────────
extract single entry → stage file
write PendingOpen.plist
post Darwin notify  ──────────────► LaunchAgent wakes helper
                                   NSWorkspace.open(staged file)
```

**LaunchAgent:** `com.folderpreview.app.openhelper` — installed by `install-app.sh` or the first app launch, runs `/usr/bin/open -na "/Applications/Dirscope.app/Contents/Helpers/Dirscope Helper.app" --args -backgroundOpenHelper` at login. The helper is background-only, so it does not add a second Dock icon.

**Staging layout:**

```
~/Library/Containers/com.folderpreview.app.preview/Data/Library/Application Support/Dirscope/
├── Preferences.plist
├── PendingOpen.plist          (written by extension, consumed by helper)
└── OpenStaging/               (extracted files awaiting open)
```

The helper retries pending opens on short delays to avoid races with the extension’s wake request. The main Dirscope window is **not** shown during archive opens.

Status and reinstall: **Behaviors → Archive file opens** in the host app (`ArchiveEntryOpenBridge.backgroundOpenHelperStatus()`).

### Quick Look appearance

The file list, right-hand inspect panel, and footer toolbar share semantic window background via `PreviewTheme.applySurfaceBackground`. Column titles sit in `PreviewDetachedColumnHeaderView` above the list scroll view. On current macOS, rows otherwise paint into an in-scroll table header after scrolling when the list does not fill the preview height. Layer fills update in `viewDidChangeEffectiveAppearance` so the inspect pane and footer stay in sync with light/dark mode.

The footer shows a **clickable path breadcrumb** (optional), **up / down navigation chevrons**, item count, List/Icons switcher, and zoom slider. Finder keeps arrow keys in the Quick Look panel, so list movement is driven from those chevrons (and from clicks).

Above the list, `PreviewViewController` hosts a **filter field** (**Name** filters by file name; **Contents** searches inside file text), a **kind** popup (`PreviewSmartFilter`), and expandable tree state in `FolderTreeModel`. The filter field rasterizes the typed query into an `NSImage` because Quick Look often leaves `NSSearchField` field-editor glyphs blank. Finder keeps keyboard focus during Quick Look, so the sandboxed preview cannot receive typing. `SearchHUDController` in the unsandboxed Dirscope app places a real search field over the preview field and writes the query through `PreviewSearchKeyBridge`. Click the field, then type. This does not use a session event tap or **System & App Protection Override**. The background helper launches Dirscope hidden if needed so the overlay can appear without the main window. The overlay floats above other windows, so `SearchHUDController` shows it only while the Quick Look window (Finder's floating preview panel, matched by process, or `qlmanage`) is on the current desktop, contains the published field frame, and has no other app's window in front of the field. Quick Look keeps the extension alive after a preview closes, so the extension's heartbeat alone is not treated as proof that a preview is open. Contents search (`ContentSearchRunner`) respects **Show hidden files** the same way as folder listing. Switching filter mode, kind, or live settings reloads the root listing without leaving content-search or smart-filter state inconsistent. With a kind or tag filter on, a folder stays listed only while something inside it matches. `FolderMatchIndex` scans folders off the main thread (`FolderMatchScanner`, two seconds per folder) and the list and icon grid drop the folders with no match when the answers arrive. A folder whose scan runs out of time or cannot be read stays listed. Archive files are not scanned, so an archive shows under a filter only if it matches itself or its loaded contents do.

**Columns** — optional **Resolution** (pixel dimensions from `FolderContentLoader.imagePixelDimensions` at listing time), **Tags**, **Owner**, **Permissions**, **Symlink**; presets in `PreviewColumn` / `ColumnPreset`.

### Side-panel preview pipeline

`FilePreviewPaneView` chooses a presentation based on the selected `FileItem`:

| Path | Implementation notes |
|------|----------------------|
| **Source / code** | `SourceSyntaxHighlighter` builds an `NSAttributedString`; `SourceCanvasView` draws it into an `NSImage` so glyphs composite inside Quick Look’s remote ViewBridge surface (live `NSTextView` drawing often stays blank there); text read capped at **2 MB** (`InlineFilePreviewLoader.maxPreviewBytes`) |
| **Markdown / HTML** | Source vs Formatted when a formatted preview is feasible; Source/Formatted controls are hidden when only one mode applies |
| **CSV** | `CSVTablePreview` / `StructuredDataPreview` table HTML when feasible |
| **Parquet** | `ParquetFooterReader` schema summary in source pane |
| **Jupyter (`.ipynb`)** | JSON source with syntax coloring |
| **Fonts / 3D** | System `QLPreviewView` when Quick Look provides a preview |
| **Office** | `OfficeDocumentPreview` extracts text from OOXML/ODF packages and RTF |
| **Images** | Background decode; iCloud dataless files use `CloudFileAccess` (`NSFileCoordinator`) before ImageIO; active downloads cancel when selection changes (`FilePreviewPaneView.show`) |
| **Video / audio** | `AVPlayer` + `AVPlayerView` (`PreviewPlayerView`) for in-process controls |
| **System Quick Look** | Nested `QLPreviewView` for PDF and other types with a real system preview |
| **Folders / archives** | Placeholder copy only |

Archive entries load bytes once for preview (and HTML base URL staging) via `ArchiveContentLoader` / sandbox helpers.

### Host app UI

Guide and settings screens wrap content in `SettingsPage` from `AppVisualKit` (sidebar-driven System Settings–style layout, brand mark, card sections). Accent and chrome follow `AppBranding` / shared visual tokens.

### Bundle identifiers

| Component | Identifier |
|-----------|------------|
| Host app | `com.folderpreview.app` |
| Quick Look extension | `com.folderpreview.app.preview` |

User-facing name: **Dirscope** (bundle IDs unchanged from early development).

---

## Key source files

| File | Purpose |
|------|---------|
| `Shared/PreviewSettings.swift` | All setting keys, accessors, and migrations |
| `Shared/SharedPreferencesStore.swift` | Cross-process preference persistence |
| `Shared/ZipArchiveReader.swift` | In-process zip listing and deflate extraction |
| `Shared/TarArchiveReader.swift` | In-process tar/gz listing and extraction |
| `Shared/ArchiveContentLoader.swift` | Archive format dispatch, tree building, entry I/O |
| `Shared/ArchiveEntryOpenBridge.swift` | Staged archive opens from extension to helper |
| `Shared/RichTextPreviewSupport.swift` | Markdown/HTML rendering + `SourceSyntaxHighlighter` |
| `Shared/OfficeDocumentPreview.swift` | Office / ODF / RTF text extraction for the side pane |
| `FolderPreviewExtension/PreviewViewController.swift` | Quick Look lifecycle, filters, listing restore |
| `Shared/ContentSearchIndex.swift` | Background content search enumerator |
| `Shared/ArchiveDMGMountBridge.swift` | DMG mount/detach helper bridge |
| `FolderPreviewExtension/FilePreviewPaneView.swift` | Side-panel previews (source canvas, media, Office, QL) |
| `FolderPreviewExtension/PreviewFooterView.swift` | Path, selection nav chevrons, view mode, zoom |
| `FolderPreviewApp/AppVisualKit.swift` | `SettingsPage` and shared SwiftUI chrome |

---

## Development workflow

### Auto rebuild and reinstall

**Option A — Cursor hook:** `.cursor/hooks.json` runs `scripts/rebuild-and-install.sh` after Swift/plist edits. Reload Cursor once if hooks do not pick up immediately.

**Option B — File watcher:**

```bash
./scripts/watch-and-install.sh
```

Both paths debounce changes (~3 seconds), install to `/Applications/Dirscope.app`, reload Quick Look, and log to `DerivedData/install.log`. They call `./install-app.sh --no-open --skip-icons`.

### Manual build

```bash
xattr -cr .
xcodebuild -project FolderPreviewApp.xcodeproj \
  -scheme FolderPreviewApp \
  -derivedDataPath ./DerivedData \
  build

open DerivedData/Build/Products/Debug/Dirscope.app
```

### Regenerating icons

Source artwork: `scripts/icon-source.png`

```bash
./scripts/generate-icons.sh
# or
./scripts/generate-icons.sh /path/to/icon-source.png
```

Produces:

- **AppIcon.appiconset** — opaque icons for Dock, Finder, About
- **AppMark.imageset** — transparent squircle for in-app UI heroes

`install-app.sh` skips icon regen when Pillow is missing or when `--skip-icons` is passed.

---

## Release build

### Ad-hoc (default — no Apple Developer account)

```bash
./scripts/fetch-7zz.sh                    # optional
./scripts/release-build.sh --skip-notarize
```

Writes to `dist/`:

- `Dirscope-VERSION.zip`
- `Dirscope-VERSION.dmg`
- `RELEASE-VERSION.md` (install notes for GitHub)

Both app and extension targets enable **Hardened Runtime** (`ENABLE_HARDENED_RUNTIME = YES`).

### Notarized release (optional — paid Apple Developer Program)

```bash
xcrun notarytool store-credentials dirscope-notary \
  --apple-id "you@example.com" \
  --team-id "YOUR_TEAM_ID" \
  --password "app-specific-password"

DEVELOPMENT_TEAM="YOUR_TEAM_ID" NOTARY_PROFILE="dirscope-notary" ./scripts/release-build.sh
```

Environment variables:

| Variable | Purpose |
|----------|---------|
| `DEVELOPMENT_TEAM` | Apple Developer Team ID |
| `NOTARY_PROFILE` | Keychain notarytool profile name |
| `DIRSCOPE_VERSION` | Marketing version (default `1.0.0`) |

The script builds Release, bundles `7zz`, **always** re-signs nested tools, the appex (preserving sandbox entitlements), and the app (ad-hoc or Developer ID — required so Gatekeeper does not report the download as “damaged”), optionally submits to Apple (`notarytool submit` + `stapler staple`), and regenerates zip/dmg.

### Publish to GitHub

```bash
gh release create v1.0.0 dist/Dirscope-1.0.0.zip dist/Dirscope-1.0.0.dmg \
  --title "Dirscope 1.0.0" \
  --notes-file dist/RELEASE-1.0.0.md
```

---

## Troubleshooting (developer)

| Problem | Fix |
|---------|-----|
| Extension crash | `~/Library/Logs/DiagnosticReports/FolderPreviewExtension*.ips` |
| Extension failed during preview | `./install-app.sh`, `killall Finder` |
| Blank source pane after rebuild | Fully close Quick Look, then Space again so the new `.appex` loads |
| Arrow keys don’t change selection | Try **j/k**, Space/←/→ expand, or footer chevrons (`PreviewFooterView`) |
| Image shows generic icon / empty pixels | Dataless iCloud file — wait for download or force materialize, then reselect |
| `xcodebuild` / file I/O “Operation timed out” | Repo on iCloud Desktop with dataless files — download locally or move off iCloud |
| Archive open broken | Reinstall LaunchAgent; `pgrep -fl backgroundOpenHelper` |
| Codesign “resource fork… detritus” | `xattr -cr DerivedData` then rebuild |
| Dock shows old icon | `killall Dock` after reinstall |
| Extension not in System Settings | Verify `Dirscope.app/Contents/PlugIns/FolderPreviewExtension.appex` |
| 7z/rar empty in sandbox | Run `./scripts/fetch-7zz.sh` and reinstall |

Inspect preferences:

```bash
plutil -p ~/Library/Containers/com.folderpreview.app.preview/Data/Library/Application\ Support/Dirscope/Preferences.plist
```

---

## Implementation status / known limitations

- **Zip** — listing, nested folders, nested zips, deflate extraction, image/text side-panel preview, per-entry size/modified date (including aggregated folder totals), open in default app via background helper
- **Tar / `.tar.gz` / `.tar.bz2` / `.tar.xz` / `.tar.zst`** — in-process listing and extraction with metadata; compression sidecars use platform tools on sandbox copies when needed
- **`.iso`** — listing via bundled `7zz l` when present
- **`.dmg`** — `7zz l` when bundled; otherwise `ArchiveDMGMountBridge` mount helper + listing of mounted volume
- **Single `.gz`** — in-process gunzip
- **`.7z` / `.rar`** — bundled `7zz` in app Resources ([`Vendor/README.md`](../Vendor/README.md)); Homebrew fallbacks for local dev
- **Source preview** — language-aware coloring via `SourceSyntaxHighlighter`; rendered through `SourceCanvasView` bitmap (not selectable `NSTextView` text)
- **Office preview** — extracted text for OOXML / ODF / RTF; not layout, charts, or legacy binary Office
- **Media preview** — in-process `AVPlayerView` for video and audio
- **List navigation** — footer up/down chevrons; Finder retains arrow keys in the Quick Look panel
- **HTML in archives** — Source/Formatted preview with staged temp base URL; complex pages with external assets may need a browser
- **Background helper status** — Behaviors settings shows LaunchAgent installed/running + reinstall action
- **Menu bar extra** — recents, reveal recent, helper status, Open Dirscope, Quit (`DirscopeMenuBarExtra`; omitted for `-backgroundOpenHelper`)
- **Open in Terminal / Editor** — `FileItemActions` + `PreviewSettings.terminalBundleID` / `editorBundleID`; configured in Behaviors
- **Diagnostics export** — `DiagnosticsExporter` (About + Behaviors); zip with version, redacted prefs, helper plist, `sw_vers` / `uname`, log path notes
- **Smart views** — `SmartViewsStore` + `PreviewSettings.smartFilterRaw`; Appearance Add Current + QL **Save Current View…** / Views popup
- **Tag filter** — `PreviewSettings.activeTagFilter` + Tags popup beside kind filter
- **Cancel UX / watch folder** — footer Cancel; `FolderWatcher` DispatchSource coalesce reload
- **Duplicates / SHA-256 / zip compress / folder sizes** — `DuplicateFinder`, `FileChecksum`, `ZipCompressBridge`, `FolderSizeRollup`; zip via host helper
- **Open With recents + Always** — `openWithRecentBundleIDs` / `openWithAlwaysByExtension`
- **Path clipboard / archive bookmarks / compare / Trash** — `PathClipboardStore`, `ArchiveBookmarksStore`, `FolderCompareEngine`, Library Trash actions
- **Print / PDF listing** — `ListingPrintExport`
- **Parquet / mail / chat / SQLite / plist / `.env`** — `ParquetFooterReader`, `EmailMessagePreview`, `MailboxPreview`, `MsgMessagePreview`, `ChatExportPreview`, `SQLitePreview`, `PlistPreview`, `EnvSecretsRedactor`
- **UtilityWorkLimiter** — shared concurrency for search / rollups / scans
- **Zip entry cache** — archive bytes and parsed listings cached per path/size/mtime (LRU size/count caps)
- **Ad-hoc signing** — default when no Developer ID Application identity is present; `release-build.sh` auto-detects Developer ID and notarizes when `NOTARY_PROFILE` is set
- **App Group entitlements** — not used (requires paid signing identity)

**Deferred / out of scope:**

- Perfect glyph compositing of every `NSTextView` in remote Quick Look (canvas fallback remains)
- Full custom Office layout engines (slides/sheets as native grids beyond system QL)
- Full in-process 7z parser (bundled binary is sufficient)
- **Notarization / Developer ID distribution** — optional via `release-build.sh` when credentials exist; not shipped as a product feature here
- **Sparkle or Mac App Store auto-update** — use GitHub releases or `./install-app.sh`
- **Batch rename** — not implemented
- **Localization** — English UI only
- **Tree-sitter** syntax highlighting — not implemented (regex/lexer highlighter only)

---

## See also

- [README](../README.md) — features, install, fine print, user troubleshooting
- [Vendor/README.md](../Vendor/README.md) — 7-Zip LGPL bundling
