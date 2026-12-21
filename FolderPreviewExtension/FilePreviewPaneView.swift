import AppKit
import AVFoundation
import AVKit
import CoreImage
import CoreText
import ImageIO
import ObjectiveC
import PDFKit
import QuickLookThumbnailing
import QuickLookUI
import UniformTypeIdentifiers
import WebKit

private enum OfficePreviewDisplayMode: Int {
    case extracted = 0
    case quickLook = 1
}

final class FilePreviewPaneView: NSView {
    var onArchivePasswordNeeded: ((URL) -> Void)?

    var isImagePreviewActive: Bool {
        !imageInspector.isHidden
    }

    private let fileIconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let modeControl = NSSegmentedControl()
    private let copyButton = NSButton()
    private let encodingPopup = NSPopUpButton()
    private let topSeparator = NSBox()
    private let contentContainer = NSView()
    private let imageInspector = ImageInspectorView()
    private var separatorToSubtitle: NSLayoutConstraint?
    private var separatorToTitle: NSLayoutConstraint?
    private var contentTopToSeparator: NSLayoutConstraint?
    private var contentTopToPane: NSLayoutConstraint?

    private var qlPreviewView: QLPreviewView?
    private var thumbnailToken = UUID()
    private var posterToken = UUID()
    private let playerView = PreviewPlayerView()
    private let videoPlayerView = PreviewVideoPlayerView()
    private var playerStatusObservation: NSKeyValueObservation?
    private var playerFileURL: URL?
    private var playerFileIsSecurityScoped = false
    private var mediaToken: UUID?
    private let sourceScrollView = NSScrollView()
    private let sourceTextView = PreviewTextView()
    private let sourceCanvas = SourceCanvasView()
    private var sourceUsesCanvas = false
    private let renderedScrollView = NSScrollView()
    private let renderedTextView = PreviewTextView()
    private let formattedWebView = FormattedPreviewWebView(frame: .zero)
    private let pdfStripContainer = NSView()
    private let pdfThumbnailScrollView = NSScrollView()
    private let pdfThumbnailStrip = PDFThumbnailStripView()
    private let pdfPageScrollView = NSScrollView()
    private let pdfPageStack = PDFPageStackView()
    private var pdfThumbnailHeight: NSLayoutConstraint?
    private let imageScrollView = NSScrollView()
    private let imagePreviewView = NSImageView()
    private let svgImageView = NSImageView()
    private let placeholderView = PreviewPlaceholderView()
    private let diffPane = SideBySideDiffView()

    private var currentItem: FileItem?
    private var diffLoadToken: UUID?
    private var currentSourceText: String?
    private var currentRichFormat: RichTextPreviewFormat?
    private var displayMode: FilePreviewDisplayMode = .source
    private var extractedTempURL: URL?
    private var archiveEntryData: Data?
    private var archiveLoadToken: UUID?
    private var highlightToken = UUID()
    private var officePreviewActive = false
    private var officeDisplayMode: OfficePreviewDisplayMode = .quickLook
    private var cachedOfficePreview: OfficePreviewDocument?
    private var cachedOfficePreviewURL: URL?
    private var cachedOfficePackageData: Data?
    private var formattedWebFailed = false
    private var hexPreviewActive = false
    private var cloudFetchToken: UUID?
    private var cachedCSVTableHTML: String?
    private var cachedParquetTableHTML: String?
    private var cachedEmailHTML: String?
    private var cachedEmailFormattedText: String?
    private var cachedStructuredHTML: String?
    private var revealEnvSecrets = false
    private var pendingEnvSourceText: String?
    private let revealSecretsButton = NSButton(title: "Reveal secrets", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    func show(item: FileItem?) {
        stopMediaPlayer()
        CloudFileAccess.cancelActive()
        cloudFetchToken = nil
        cachedCSVTableHTML = nil
        cachedParquetTableHTML = nil
        cachedEmailHTML = nil
        cachedEmailFormattedText = nil
        cachedStructuredHTML = nil
        revealEnvSecrets = false
        pendingEnvSourceText = nil
        revealSecretsButton.isHidden = true
        cleanupExtractedTempFile()
        archiveEntryData = nil
        archiveLoadToken = nil
        diffLoadToken = nil
        diffPane.isHidden = true
        currentItem = item
        currentSourceText = nil
        currentRichFormat = nil
        officePreviewActive = false
        cachedOfficePreview = nil
        cachedOfficePreviewURL = nil
        cachedOfficePackageData = nil
        hexPreviewActive = false
        sourceUsesCanvas = false
        formattedWebFailed = false
        modeControl.isHidden = true
        copyButton.isHidden = true
        encodingPopup.isHidden = true
        setDocumentChrome(hidden: false)
        setEmptyInspectChrome(false)

        guard let item else {
            fileIconView.image = nil
            showPlaceholder(message: "Select a file in the list to preview it here.")
            return
        }

        fileIconView.image = FileIconCache.shared.icon(for: item)
        fileIconView.contentTintColor = nil
        titleLabel.stringValue = item.name
        subtitleLabel.stringValue = item.isDirectory ? "Directory" : (item.isBrowsableArchive ? "Archive" : item.kind)
        setSubtitleVisible(true)

        if item.isDirectory {
            placeholderView.configure(
                icon: NSImage(named: NSImage.folderName),
                title: item.name,
                message: "Use the disclosure arrow in the list to open this directory."
            )
            showPlaceholderMode()
            return
        }

        if item.isBrowsableArchive && !item.isArchiveEntry {
            placeholderView.configure(
                icon: NSImage(systemSymbolName: "doc.zipper", accessibilityDescription: nil),
                title: item.name,
                message: "Use the disclosure arrow in the list to browse this archive."
            )
            showPlaceholderMode()
            return
        }

        if item.isArchiveEntry {
            showArchiveEntryPreview(for: item)
            return
        }

        if NotebookPreview.isNotebook(fileName: item.name) {
            previewWhenCloudReady(for: item) { [weak self] in self?.showNotebookPreview(for: item) }
            return
        }

        if EmailMessagePreview.isEmail(fileName: item.name) {
            previewWhenCloudReady(for: item) { [weak self] in self?.showEmailPreview(for: item) }
            return
        }

        if MailboxPreview.isMboxFile(fileName: item.name) {
            previewWhenCloudReady(for: item) { [weak self] in self?.showMboxPreview(for: item) }
            return
        }

        if MsgMessagePreview.isMsg(fileName: item.name) {
            previewWhenCloudReady(for: item) { [weak self] in self?.showMsgPreview(for: item) }
            return
        }

        if SQLitePreview.isSQLite(fileName: item.name) {
            previewWhenCloudReady(for: item) { [weak self] in self?.showSQLitePreview(for: item) }
            return
        }

        if PlistPreview.isPlist(fileName: item.name) {
            previewWhenCloudReady(for: item) { [weak self] in self?.showPlistPreview(for: item) }
            return
        }

        if ParquetFooterReader.isParquet(fileName: item.name) {
            previewWhenCloudReady(for: item) { [weak self] in self?.showParquetPreview(for: item) }
            return
        }

        if Self.isSystemQuickLookAsset(fileName: item.name),
           Self.canOfferSystemPreview(for: item.url) {
            previewWhenCloudReady(for: item) { [weak self] in
                guard let self else { return }
                if Self.isFontFile(named: item.name), self.showFontPreview(for: item.url) { return }
                if self.showQuickLookPreview(for: item.url) { return }
                self.showHexPreview(for: item, data: nil)
            }
            return
        }

        if InlineFilePreviewLoader.isTextPreviewable(item.url) {
            previewWhenCloudReady(for: item) { [weak self] in self?.showDiskTextPreview(for: item) }
            return
        }

        if OfficeDocumentPreview.isLegacyBinaryOffice(fileName: item.name) {
            previewWhenCloudReady(for: item) { [weak self] in self?.showLegacyOfficeFile(item) }
            return
        }

        if OfficeDocumentPreview.isPreviewable(fileName: item.name) {
            previewWhenCloudReady(for: item) { [weak self] in self?.showOfficeFile(item) }
            return
        }

        if Self.isPDFFile(named: item.name) {
            previewWhenCloudReady(for: item) { [weak self] in self?.showPDFFile(item) }
            return
        }

        if Self.isImageFile(named: item.name) {
            previewWhenCloudReady(for: item) { [weak self] in self?.showFileImagePreview(for: item) }
            return
        }

        if Self.isPlayableMedia(named: item.name) {
            previewWhenCloudReady(for: item) { [weak self] in
                self?.showMediaPlayer(url: item.url)
            }
            return
        }

        if Self.canOfferSystemPreview(for: item.url) {
            previewWhenCloudReady(for: item) { [weak self] in
                guard let self else { return }
                if self.showQuickLookPreview(for: item.url) { return }
                self.showDiskFallbackPreview(for: item)
            }
            return
        }

        previewWhenCloudReady(for: item) { [weak self] in
            self?.showDiskFallbackPreview(for: item)
        }
    }

    func showDiff(between left: FileItem, and right: FileItem) {
        stopMediaPlayer()
        cleanupExtractedTempFile()
        archiveEntryData = nil
        currentItem = nil
        currentSourceText = nil
        modeControl.isHidden = true
        copyButton.isHidden = true
        encodingPopup.isHidden = true
        setDocumentChrome(hidden: false)
        setEmptyInspectChrome(false)
        setSubtitleVisible(true)

        fileIconView.image = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: nil)
        titleLabel.stringValue = "Diff"
        subtitleLabel.stringValue = "\(left.name) · \(right.name)"

        let token = UUID()
        diffLoadToken = token
        hideAllContentViews()
        diffPane.isHidden = false
        diffPane.showLoading(leftTitle: left.name, rightTitle: right.name)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let leftText = Self.loadTextForDiff(item: left) ?? ""
            let rightText = Self.loadTextForDiff(item: right) ?? ""
            let rows = TextDiffEngine.sideBySideRows(leftText: leftText, rightText: rightText)
            DispatchQueue.main.async {
                guard let self, self.diffLoadToken == token else { return }
                self.diffPane.display(rows: rows, leftTitle: left.name, rightTitle: right.name)
            }
        }
    }

    private static func loadTextForDiff(item: FileItem) -> String? {
        if item.isArchiveEntry {
            guard let data = ArchiveContentLoader.extractEntryData(from: item.url, path: item.relativePath) else {
                return nil
            }
            return String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
        }
        return InlineFilePreviewLoader.loadText(from: item.url)
    }

    private func previewWhenCloudReady(for item: FileItem, perform: @escaping () -> Void) {
        guard !item.isArchiveEntry else {
            perform()
            return
        }

        let url = item.url
        guard CloudFileAccess.needsDownload(at: url) else {
            perform()
            return
        }

        let token = UUID()
        cloudFetchToken = token
        let itemID = item.id

        placeholderView.configure(
            icon: NSImage(systemSymbolName: "icloud.and.arrow.down", accessibilityDescription: nil),
            title: item.name,
            message: "Download to preview…"
        )
        showPlaceholderMode()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = CloudFileAccess.ensureDownloaded(at: url)
            DispatchQueue.main.async {
                guard let self, self.cloudFetchToken == token, self.currentItem?.id == itemID else { return }
                switch result {
                case .local:
                    perform()
                case .unavailableInCloud:
                    self.placeholderView.configure(
                        icon: NSImage(systemSymbolName: "icloud.and.arrow.down", accessibilityDescription: nil),
                        title: item.name,
                        message: "This file is in iCloud and isn’t on this Mac yet. Check the network connection, then select it again."
                    )
                    self.showPlaceholderMode()
                case .failed:
                    self.placeholderView.configure(
                        icon: FileIconCache.shared.icon(for: item),
                        title: item.name,
                        message: "This file could not be downloaded from iCloud."
                    )
                    self.showPlaceholderMode()
                }
            }
        }
    }

    private func showNotebookPreview(for item: FileItem) {
        let token = UUID()
        archiveLoadToken = token
        placeholderView.configure(
            icon: FileIconCache.shared.icon(for: item),
            title: item.name,
            message: "Loading preview…"
        )
        showPlaceholderMode()

        let url = item.url
        let itemID = item.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let previewData = InlineFilePreviewLoader.readPreviewData(from: url),
                  let rendered = NotebookPreview.render(from: previewData.bytes, fileName: item.name) else {
                DispatchQueue.main.async {
                    guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                    self.showHexPreview(for: item, data: nil)
                }
                return
            }

            DispatchQueue.main.async {
                guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                self.hexPreviewActive = false
                self.subtitleLabel.stringValue = rendered.subtitle
                self.setSubtitleVisible(true)
                self.currentSourceText = rendered.body
                self.showRichOrPlainText(rendered.body, for: item)
            }
        }
    }

    private func showParquetPreview(for item: FileItem) {
        let token = UUID()
        archiveLoadToken = token
        placeholderView.configure(
            icon: FileIconCache.shared.icon(for: item),
            title: item.name,
            message: "Loading preview…"
        )
        showPlaceholderMode()

        let url = item.url
        let itemID = item.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let summary = ParquetFooterReader.readSummary(at: url)
            let sample = ParquetFooterReader.sampleTable(at: url)
            DispatchQueue.main.async {
                guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                guard let summary, summary.footerParsed || !summary.columnNames.isEmpty || summary.numRows != nil else {
                    self.showHexPreview(for: item, data: nil)
                    return
                }
                self.presentParquetMetadata(summary: summary, sample: sample, for: item)
            }
        }
    }

    private func showEmailPreview(for item: FileItem) {
        let token = UUID()
        archiveLoadToken = token
        placeholderView.configure(
            icon: FileIconCache.shared.icon(for: item),
            title: item.name,
            message: "Loading preview…"
        )
        showPlaceholderMode()

        let url = item.url
        let itemID = item.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let previewData = InlineFilePreviewLoader.readPreviewData(from: url),
                  let rendered = EmailMessagePreview.render(
                    from: previewData.bytes,
                    fileName: item.name,
                    maxSourceBytes: InlineFilePreviewLoader.maxPreviewBytes
                  ) else {
                DispatchQueue.main.async {
                    guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                    self.showHexPreview(for: item, data: nil)
                }
                return
            }

            DispatchQueue.main.async {
                guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                self.presentEmailPreview(rendered, for: item)
            }
        }
    }

    private func presentParquetMetadata(
        summary: ParquetFooterReader.Summary,
        sample: ParquetFooterReader.SampleTable?,
        for item: FileItem
    ) {
        let tableNote: String?
        if sample == nil {
            tableNote = "Table sample unavailable (compressed or non-PLAIN encodings). Metadata only."
        } else {
            tableNote = nil
        }
        let text = ParquetFooterReader.formattedSummary(summary, fileName: item.name, tableNote: tableNote)
        hexPreviewActive = false
        currentSourceText = text
        cachedParquetTableHTML = sample.map { ParquetTablePreview.htmlDocument(from: $0, title: item.name) }
        if cachedParquetTableHTML != nil {
            currentRichFormat = .parquet
            modeControl.isHidden = false
            modeControl.setLabel(RichTextPreviewFormat.parquet.sourceLabel, forSegment: 0)
            modeControl.setLabel(RichTextPreviewFormat.parquet.renderedLabel, forSegment: 1)
            displayMode = .source
            modeControl.selectedSegment = displayMode.rawValue
            refreshPreviewControlAccessibility()
        } else {
            currentRichFormat = nil
            modeControl.isHidden = true
        }
        subtitleLabel.stringValue = sample == nil ? "Parquet metadata" : "Parquet · table sample"
        setSubtitleVisible(true)
        applyDisplayMode()
        updateCopyButtonVisibility()
    }

    private func presentEmailPreview(_ rendered: EmailMessagePreview.Rendered, for item: FileItem) {
        hexPreviewActive = false
        currentSourceText = rendered.rawMIME
        cachedEmailHTML = rendered.formattedHTML
        cachedEmailFormattedText = rendered.formattedPlain
        cachedStructuredHTML = nil
        currentRichFormat = .email
        subtitleLabel.stringValue = rendered.subtitle
        setSubtitleVisible(true)
        modeControl.isHidden = false
        modeControl.setLabel(RichTextPreviewFormat.email.sourceLabel, forSegment: 0)
        modeControl.setLabel(RichTextPreviewFormat.email.renderedLabel, forSegment: 1)
        displayMode = .source
        modeControl.selectedSegment = displayMode.rawValue
        refreshPreviewControlAccessibility()
        applyDisplayMode()
        updateCopyButtonVisibility()
    }

    private func showMboxPreview(for item: FileItem) {
        let token = UUID()
        archiveLoadToken = token
        placeholderView.configure(
            icon: FileIconCache.shared.icon(for: item),
            title: item.name,
            message: "Loading mailbox…"
        )
        showPlaceholderMode()
        let url = item.url
        let itemID = item.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
                  let mailbox = MailboxPreview.parseMessages(from: data),
                  let first = mailbox.messages.first,
                  let rendered = EmailMessagePreview.render(
                    from: first,
                    fileName: item.name,
                    maxSourceBytes: InlineFilePreviewLoader.maxPreviewBytes
                  ) else {
                DispatchQueue.main.async {
                    guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                    self.showHexPreview(for: item, data: nil)
                }
                return
            }
            var indexLines = ["\(item.name)", "", "Messages: \(mailbox.messages.count)" + (mailbox.truncated ? " (truncated)" : ""), ""]
            for (idx, message) in mailbox.messages.prefix(40).enumerated() {
                if let r = EmailMessagePreview.render(from: message, fileName: "msg-\(idx)", maxSourceBytes: 64_000) {
                    indexLines.append("\(idx + 1). \(r.subtitle)")
                }
            }
            let indexText = indexLines.joined(separator: "\n")
            DispatchQueue.main.async {
                guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                var combined = rendered
                combined = EmailMessagePreview.Rendered(
                    subtitle: "\(mailbox.messages.count) messages · \(rendered.subtitle)",
                    rawMIME: indexText + "\n\n—— First message ——\n\n" + rendered.rawMIME,
                    formattedPlain: rendered.formattedPlain,
                    formattedHTML: rendered.formattedHTML
                )
                self.presentEmailPreview(combined, for: item)
            }
        }
    }

    private func showMsgPreview(for item: FileItem) {
        let token = UUID()
        archiveLoadToken = token
        placeholderView.configure(
            icon: FileIconCache.shared.icon(for: item),
            title: item.name,
            message: "Loading message…"
        )
        showPlaceholderMode()
        let url = item.url
        let itemID = item.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let data = try? Data(contentsOf: url) else {
                DispatchQueue.main.async {
                    guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                    self.showHexPreview(for: item, data: nil)
                }
                return
            }
            let rendered = MsgMessagePreview.render(from: data, fileName: item.name)
            DispatchQueue.main.async {
                guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                self.presentMsgPreview(rendered, for: item)
            }
        }
    }

    private func presentMsgPreview(_ rendered: MsgMessagePreview.Rendered, for item: FileItem) {
        hexPreviewActive = false
        currentSourceText = rendered.sourceStrings.joined(separator: "\n")
        cachedEmailHTML = nil
        cachedEmailFormattedText = rendered.formattedPlain
        cachedStructuredHTML = nil
        currentRichFormat = .email
        subtitleLabel.stringValue = rendered.subject ?? item.name
        setSubtitleVisible(true)
        modeControl.isHidden = false
        modeControl.setLabel("Strings", forSegment: 0)
        modeControl.setLabel("Formatted", forSegment: 1)
        displayMode = .rendered
        modeControl.selectedSegment = displayMode.rawValue
        refreshPreviewControlAccessibility()
        applyDisplayMode()
        updateCopyButtonVisibility()
    }

    private func showSQLitePreview(for item: FileItem) {
        let token = UUID()
        archiveLoadToken = token
        placeholderView.configure(
            icon: FileIconCache.shared.icon(for: item),
            title: item.name,
            message: "Opening database…"
        )
        showPlaceholderMode()
        let url = item.url
        let itemID = item.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let rendered = SQLitePreview.render(at: url, fileName: item.name)
            DispatchQueue.main.async {
                guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                guard let rendered else {
                    self.showHexPreview(for: item, data: nil)
                    return
                }
                self.presentStructuredPreview(
                    source: rendered.schemaText,
                    html: rendered.htmlTable,
                    format: .sqlite,
                    subtitle: rendered.note ?? "SQLite",
                    for: item
                )
            }
        }
    }

    private func showPlistPreview(for item: FileItem) {
        let token = UUID()
        archiveLoadToken = token
        placeholderView.configure(
            icon: FileIconCache.shared.icon(for: item),
            title: item.name,
            message: "Loading plist…"
        )
        showPlaceholderMode()
        let url = item.url
        let itemID = item.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let data = try? Data(contentsOf: url),
                  let rendered = PlistPreview.render(from: data, fileName: item.name) else {
                DispatchQueue.main.async {
                    guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                    self.showHexPreview(for: item, data: nil)
                }
                return
            }
            DispatchQueue.main.async {
                guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                self.presentStructuredPreview(
                    source: rendered.sourceText,
                    html: rendered.formattedHTML,
                    format: .plist,
                    subtitle: rendered.isBinary ? "Binary plist" : "Property list",
                    for: item
                )
            }
        }
    }

    private func presentStructuredPreview(
        source: String,
        html: String?,
        format: RichTextPreviewFormat,
        subtitle: String,
        for item: FileItem
    ) {
        hexPreviewActive = false
        currentSourceText = source
        cachedStructuredHTML = html
        cachedEmailHTML = nil
        cachedEmailFormattedText = nil
        currentRichFormat = format
        subtitleLabel.stringValue = subtitle
        setSubtitleVisible(true)
        if html != nil {
            modeControl.isHidden = false
            modeControl.setLabel(format.sourceLabel, forSegment: 0)
            modeControl.setLabel(format.renderedLabel, forSegment: 1)
            displayMode = .source
            modeControl.selectedSegment = displayMode.rawValue
        } else {
            modeControl.isHidden = true
            displayMode = .source
        }
        refreshPreviewControlAccessibility()
        applyDisplayMode()
        updateCopyButtonVisibility()
    }

    private func presentChatPreview(_ rendered: ChatExportPreview.Rendered, for item: FileItem) {
        presentStructuredPreview(
            source: rendered.plainTranscript,
            html: rendered.formattedHTML,
            format: .chat,
            subtitle: "\(rendered.kind) chat export",
            for: item
        )
    }

    private func showDiskFallbackPreview(for item: FileItem) {
        let token = UUID()
        archiveLoadToken = token
        let url = item.url
        let itemID = item.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let previewData = InlineFilePreviewLoader.readPreviewData(from: url)
            DispatchQueue.main.async {
                guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                if let previewData, InlineFilePreviewLoader.looksLikeText(previewData.bytes),
                   let chunks = InlineFilePreviewLoader.progressiveChunks(
                    from: previewData.bytes,
                    fileLargerThanCap: previewData.fileExceedsCap
                   ) {
                    self.hexPreviewActive = false
                    self.currentSourceText = chunks.initial
                    self.showRichOrPlainText(chunks.initial, for: item)
                    return
                }
                self.showHexPreview(for: item, data: previewData?.bytes)
            }
        }
    }

    private func showDiskTextPreview(for item: FileItem) {
        let token = UUID()
        archiveLoadToken = token
        placeholderView.configure(
            icon: FileIconCache.shared.icon(for: item),
            title: item.name,
            message: "Loading preview…"
        )
        showPlaceholderMode()

        let url = item.url
        let itemID = item.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let previewData = InlineFilePreviewLoader.readPreviewData(from: url) else {
                DispatchQueue.main.async {
                    guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                    self.showHexPreview(for: item, data: nil)
                }
                return
            }

            let chunks = InlineFilePreviewLoader.progressiveChunks(
                from: previewData.bytes,
                fileLargerThanCap: previewData.fileExceedsCap
            )

            DispatchQueue.main.async {
                guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                if let chat = ChatExportPreview.detectAndRender(from: previewData.bytes, fileName: item.name) {
                    self.presentChatPreview(chat, for: item)
                    return
                }
                guard let chunks else {
                    self.showHexPreview(for: item, data: previewData.bytes)
                    return
                }

                self.hexPreviewActive = false
                self.currentSourceText = chunks.initial
                self.showRichOrPlainText(chunks.initial, for: item)

                guard chunks.initial != chunks.full else { return }
                DispatchQueue.main.async {
                    guard self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                    self.currentSourceText = chunks.full
                    self.applySourceHighlighting(chunks.full)
                    self.updateCopyButtonVisibility()
                }
            }
        }
    }

    private func showArchiveEntryPreview(for item: FileItem) {
        let token = UUID()
        archiveLoadToken = token

        placeholderView.configure(
            icon: FileIconCache.shared.icon(for: item),
            title: item.name,
            message: "Loading preview…"
        )
        showPlaceholderMode()

        let archiveURL = item.url
        let relativePath = item.relativePath
        let itemID = item.id

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }

            guard let data = ArchiveContentLoader.extractEntryData(from: archiveURL, path: relativePath),
                  !data.isEmpty else {
                DispatchQueue.main.async {
                    guard self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                    if ArchiveContentLoader.listingNeedsPassword(for: archiveURL) {
                        self.onArchivePasswordNeeded?(archiveURL)
                    } else {
                        self.showArchivePreviewFailure(for: item)
                    }
                }
                return
            }

            if OfficeDocumentPreview.isPreviewable(fileName: item.name),
               let preview = OfficeDocumentPreview.preview(of: data, fileName: item.name) {
                DispatchQueue.main.async {
                    guard self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                    self.archiveEntryData = data
                    self.cachedOfficePackageData = data
                    self.officePreviewActive = true
                    self.cachedOfficePreview = preview
                    self.currentSourceText = preview.attributedText.string

                    if let tempURL = ArchiveContentLoader.writeEntryDataToTempFile(data, filename: item.name) {
                        self.extractedTempURL = tempURL
                        self.cachedOfficePreviewURL = tempURL
                        if Self.canOfferSystemPreview(for: tempURL) {
                            self.configureOfficeModeControl()
                        }
                    }

                    self.officeDisplayMode = .extracted
                    self.modeControl.selectedSegment = OfficePreviewDisplayMode.extracted.rawValue
                    self.showOfficeExtractedPreview(preview)
                }
                return
            }

            if Self.isImageFile(named: item.name) {
                let loaded = Self.loadPreviewImage(from: data)
                DispatchQueue.main.async {
                    guard self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                    if let loaded {
                        self.archiveEntryData = data
                        self.showImageInspector(loaded.image, metadata: loaded.metadata, item: item)
                    } else {
                        self.showArchivePreviewFailure(for: item)
                    }
                }
                return
            }

            if Self.isPlayableMedia(named: item.name),
               let tempURL = ArchiveContentLoader.writeEntryDataToTempFile(data, filename: item.name) {
                DispatchQueue.main.async {
                    guard self.archiveLoadToken == token, self.currentItem?.id == itemID else {
                        try? FileManager.default.removeItem(at: tempURL)
                        return
                    }
                    self.extractedTempURL = tempURL
                    self.showMediaPlayer(url: tempURL)
                }
                return
            }

            DispatchQueue.main.async {
                guard self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                self.presentArchiveEntryData(data, for: item)
            }
        }
    }

    private func presentArchiveEntryData(_ data: Data, for item: FileItem) {
        archiveEntryData = data

        if NotebookPreview.isNotebook(fileName: item.name),
           let rendered = NotebookPreview.render(from: data, fileName: item.name) {
            hexPreviewActive = false
            subtitleLabel.stringValue = rendered.subtitle
            setSubtitleVisible(true)
            currentSourceText = rendered.body
            showRichOrPlainText(rendered.body, for: item)
            return
        }

        if EmailMessagePreview.isEmail(fileName: item.name),
           let rendered = EmailMessagePreview.render(
               from: data,
               fileName: item.name,
               maxSourceBytes: InlineFilePreviewLoader.maxPreviewBytes
           ) {
            presentEmailPreview(rendered, for: item)
            return
        }

        if MailboxPreview.isMboxFile(fileName: item.name),
           let mailbox = MailboxPreview.parseMessages(from: data),
           let first = mailbox.messages.first,
           let rendered = EmailMessagePreview.render(
               from: first,
               fileName: item.name,
               maxSourceBytes: InlineFilePreviewLoader.maxPreviewBytes
           ) {
            presentEmailPreview(
                EmailMessagePreview.Rendered(
                    subtitle: "\(mailbox.messages.count) messages · \(rendered.subtitle)",
                    rawMIME: rendered.rawMIME,
                    formattedPlain: rendered.formattedPlain,
                    formattedHTML: rendered.formattedHTML
                ),
                for: item
            )
            return
        }

        if MsgMessagePreview.isMsg(fileName: item.name) {
            presentMsgPreview(MsgMessagePreview.render(from: data, fileName: item.name), for: item)
            return
        }

        if PlistPreview.isPlist(fileName: item.name, dataPrefix: data),
           let rendered = PlistPreview.render(from: data, fileName: item.name) {
            presentStructuredPreview(
                source: rendered.sourceText,
                html: rendered.formattedHTML,
                format: .plist,
                subtitle: rendered.isBinary ? "Binary plist" : "Property list",
                for: item
            )
            return
        }

        if let chat = ChatExportPreview.detectAndRender(from: data, fileName: item.name) {
            presentChatPreview(chat, for: item)
            return
        }

        if ParquetFooterReader.isParquet(fileName: item.name),
           let summary = ParquetFooterReader.readSummary(from: data),
           summary.footerParsed || !summary.columnNames.isEmpty || summary.numRows != nil {
            let sample = ParquetFooterReader.sampleTable(from: data)
            presentParquetMetadata(summary: summary, sample: sample, for: item)
            return
        }

        if Self.isSystemQuickLookAsset(fileName: item.name),
           let tempURL = ArchiveContentLoader.writeEntryDataToTempFile(data, filename: item.name),
           Self.canOfferSystemPreview(for: tempURL) {
            extractedTempURL = tempURL
            if showQuickLookPreview(for: tempURL) { return }
            cleanupExtractedTempFile()
        }

        if Self.isPDFFile(named: item.name),
           let tempURL = ArchiveContentLoader.writeEntryDataToTempFile(data, filename: item.name) {
            extractedTempURL = tempURL
            if showPDFKitPreview(for: tempURL) { return }
            if showQuickLookPreview(for: tempURL) { return }
            cleanupExtractedTempFile()
        }

        if InlineFilePreviewLoader.isTextPreviewable(fileName: item.name)
            || InlineFilePreviewLoader.looksLikeText(data) {
            let exceedsCap = data.count > InlineFilePreviewLoader.maxPreviewBytes
            let capped = exceedsCap ? Data(data.prefix(InlineFilePreviewLoader.maxPreviewBytes)) : data
            if let chunks = InlineFilePreviewLoader.progressiveChunks(from: capped, fileLargerThanCap: exceedsCap) {
                hexPreviewActive = false
                currentSourceText = chunks.initial
                showRichOrPlainText(chunks.initial, for: item)
                if chunks.initial != chunks.full {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.currentItem?.id == item.id else { return }
                        self.currentSourceText = chunks.full
                        self.applySourceHighlighting(chunks.full)
                        self.updateCopyButtonVisibility()
                    }
                }
                return
            }
        }

        if BinaryHexPreview.prefersHexPreview(fileName: item.name) {
            showHexPreview(for: item, data: data)
            return
        }

        if Self.isPlayableMedia(named: item.name),
           let tempURL = ArchiveContentLoader.writeEntryDataToTempFile(data, filename: item.name) {
            extractedTempURL = tempURL
            showMediaPlayer(url: tempURL)
            return
        }

        if let tempURL = ArchiveContentLoader.writeEntryDataToTempFile(data, filename: item.name),
           Self.canOfferSystemPreview(for: tempURL) {
            extractedTempURL = tempURL
            if showQuickLookPreview(for: tempURL) {
                return
            }
            cleanupExtractedTempFile()
        }

        showHexPreview(for: item, data: data)
    }

    private func showArchivePreviewFailure(for item: FileItem) {
        placeholderView.configure(
            icon: FileIconCache.shared.icon(for: item),
            title: item.name,
            message: "This file could not be previewed from the archive. Use Open or double-click the file in the list."
        )
        showPlaceholderMode()
    }

    private static func isPDFFile(named name: String) -> Bool {
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        if ext == "pdf" { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .pdf)
    }

    private static func isImageFile(named name: String) -> Bool {
        let ext = URL(fileURLWithPath: name).pathExtension
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .image) && type.identifier != "public.svg-image"
    }

    private static let playableExtensions: Set<String> = [
        "mp4", "m4v", "mov", "qt", "avi", "mpg", "mpeg", "mpe", "3gp", "3g2",
        "mp3", "m4a", "aac", "wav", "aiff", "aif", "caf", "flac"
    ]

    private static func isPlayableMedia(named name: String) -> Bool {
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        if playableExtensions.contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        if type.conforms(to: .image) { return false }
        return type.conforms(to: .movie)
            || type.conforms(to: .video)
            || type.conforms(to: .audio)
            || type.conforms(to: .audiovisualContent)
    }

    private static func isVideoFile(named name: String) -> Bool {
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        if ["mp3", "m4a", "aac", "wav", "aiff", "aif", "caf", "flac"].contains(ext) { return false }
        guard let type = UTType(filenameExtension: ext) else {
            return ["mp4", "m4v", "mov", "qt", "avi", "mpg", "mpeg", "mpe", "3gp", "3g2"].contains(ext)
        }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }

    private static func isFontFile(named name: String) -> Bool {
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        return ["ttf", "otf", "ttc", "woff", "woff2"].contains(ext)
    }

    private static func importedDocumentText(at url: URL) -> NSAttributedString? {
        let ext = url.pathExtension.lowercased()
        let type: NSAttributedString.DocumentType?
        switch ext {
        case "doc": type = .docFormat
        case "docx": type = .officeOpenXML
        case "odt": type = .openDocument
        case "rtf", "rtfd": type = .rtf
        default: type = nil
        }
        var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [:]
        if let type {
            options[.documentType] = type
        }
        return try? NSAttributedString(url: url, options: options, documentAttributes: nil)
    }

    func isHandlingMediaInteraction(for responder: NSResponder?) -> Bool {
        guard let view = responder as? NSView else { return false }
        if !playerView.isHidden, view === playerView || view.isDescendant(of: playerView) {
            return true
        }
        return !videoPlayerView.isHidden && (view === videoPlayerView || view.isDescendant(of: videoPlayerView))
    }

    private func showMediaPlayer(url: URL) {
        hideAllContentViews()
        setDocumentChrome(hidden: false)

        if Self.isVideoFile(named: url.lastPathComponent) {
            showVideoPlayer(url: url)
            return
        }

        let scoped = url.startAccessingSecurityScopedResource()
        playerFileURL = url
        playerFileIsSecurityScoped = scoped

        let token = UUID()
        mediaToken = token
        let player = AVPlayer(url: url)
        player.preventsDisplaySleepDuringVideoPlayback = true
        playerView.player = player
        playerView.isHidden = false
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(playerView)

        playerStatusObservation = player.currentItem?.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, self.mediaToken == token, item.status == .failed else { return }
                self.stopMediaPlayer()
                if !self.showQuickLookPreview(for: url) {
                    self.placeholderView.configure(
                        icon: NSImage(systemSymbolName: "film", accessibilityDescription: nil),
                        title: url.lastPathComponent,
                        message: "This media file could not be played."
                    )
                    self.showPlaceholderMode()
                }
            }
        }
        player.play()
    }

    private func showVideoPlayer(url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        playerFileURL = url
        playerFileIsSecurityScoped = scoped

        let token = UUID()
        mediaToken = token
        videoPlayerView.isHidden = false
        layoutSubtreeIfNeeded()
        videoPlayerView.load(url: url) { [weak self] failed in
            guard let self, self.mediaToken == token, failed else { return }
            self.stopMediaPlayer()
            self.showVideoPoster(for: url)
        }
        window?.makeFirstResponder(videoPlayerView)
    }

    private func stopMediaPlayer() {
        mediaToken = nil
        playerStatusObservation = nil
        playerView.player?.pause()
        playerView.player = nil
        videoPlayerView.stop()
        if playerFileIsSecurityScoped, let playerFileURL {
            playerFileURL.stopAccessingSecurityScopedResource()
        }
        playerFileIsSecurityScoped = false
        playerFileURL = nil
    }

    private func showLegacyOfficeFile(_ item: FileItem) {
        if let attributed = Self.importedDocumentText(at: item.url),
           RichTextPreviewRenderer.hasVisibleText(attributed) {
            currentSourceText = attributed.string
            installRenderedText(attributed)
            updateCopyButtonVisibility()
            return
        }
        if showQuickLookPreview(for: item.url) {
            currentSourceText = nil
            updateCopyButtonVisibility()
            return
        }
        placeholderView.configure(
            icon: FileIconCache.shared.icon(for: item),
            title: item.name,
            message: "This legacy Office document cannot be previewed here. Double-click to open it in its default application."
        )
        showPlaceholderMode()
    }

    private func showOfficeFile(_ item: FileItem) {
        let token = UUID()
        archiveLoadToken = token
        placeholderView.configure(
            icon: FileIconCache.shared.icon(for: item),
            title: item.name,
            message: "Loading preview…"
        )
        showPlaceholderMode()

        let url = item.url
        let fileName = item.name
        let itemID = item.id
        let systemPreview = Self.canOfferSystemPreview(for: url)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let package = OfficeDocumentPreview.loadPackage(at: url)
            let preview = package.flatMap { OfficeDocumentPreview.preview(of: $0, fileName: fileName) }
            DispatchQueue.main.async {
                guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                self.cachedOfficePreviewURL = url
                self.cachedOfficePackageData = package
                self.cachedOfficePreview = preview
                self.officePreviewActive = true
                self.currentSourceText = preview?.attributedText.string

                if let preview {
                    if systemPreview {
                        self.configureOfficeModeControl()
                    }
                    self.officeDisplayMode = .extracted
                    self.modeControl.selectedSegment = OfficePreviewDisplayMode.extracted.rawValue
                    self.showOfficeExtractedPreview(preview)
                    return
                }

                if systemPreview, self.showQuickLookPreview(for: url) {
                    self.updateCopyButtonVisibility()
                    return
                }

                self.officePreviewActive = false
                self.placeholderView.configure(
                    icon: FileIconCache.shared.icon(for: item),
                    title: item.name,
                    message: "This document could not be previewed. Double-click to open it in its default application."
                )
                self.showPlaceholderMode()
            }
        }
    }

    private func configureOfficeModeControl() {
        modeControl.isHidden = false
        modeControl.setLabel("Extracted text", forSegment: 0)
        modeControl.setLabel("Preview", forSegment: 1)
        modeControl.selectedSegment = officeDisplayMode.rawValue
        refreshPreviewControlAccessibility()
        updateCopyButtonVisibility()
    }

    private func applyOfficeDisplayMode() {
        guard let url = cachedOfficePreviewURL else { return }
        switch officeDisplayMode {
        case .quickLook:
            _ = showQuickLookPreview(for: url)
        case .extracted:
            if let preview = cachedOfficePreview {
                showOfficeExtractedPreview(preview)
            }
        }
        updateCopyButtonVisibility()
    }

    private func showOfficeExtractedPreview(_ preview: OfficePreviewDocument) {
        hideAllContentViews()
        setDocumentChrome(hidden: false)
        subtitleLabel.stringValue = preview.summary
        setSubtitleVisible(true)
        encodingPopup.isHidden = true
        currentSourceText = preview.attributedText.string

        if let item = currentItem,
           let data = cachedOfficePackageData ?? archiveEntryData,
           let html = OfficeDocumentPreview.spreadsheetHTML(of: data, fileName: item.name) {
            _ = showFormattedWebPreview(html: html, baseURL: previewBaseURL(for: item))
            updateCopyButtonVisibility()
            return
        }

        installRenderedText(preview.attributedText)
        updateCopyButtonVisibility()
    }

    private func showHexPreview(for item: FileItem, data: Data?) {
        let token = UUID()
        archiveLoadToken = token
        let itemID = item.id

        func presentHex(_ bytes: Data) {
            let dump = BinaryHexPreview.format(data: bytes)
            guard !dump.isEmpty else {
                placeholderView.configure(
                    icon: FileIconCache.shared.icon(for: item),
                    title: item.name,
                    message: "Double-click to launch in its default application."
                )
                showPlaceholderMode()
                return
            }
            hexPreviewActive = true
            officePreviewActive = false
            currentRichFormat = nil
            modeControl.isHidden = true
            subtitleLabel.stringValue = "Hex dump"
            setSubtitleVisible(true)
            currentSourceText = dump
            showSourceText(dump)
            updateCopyButtonVisibility()
        }

        if let data {
            presentHex(data)
            return
        }

        placeholderView.configure(
            icon: FileIconCache.shared.icon(for: item),
            title: item.name,
            message: "Loading preview…"
        )
        showPlaceholderMode()

        let archiveURL = item.url
        let relativePath = item.relativePath
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let bytes: Data?
            if item.isArchiveEntry {
                bytes = ArchiveContentLoader.extractEntryData(from: archiveURL, path: relativePath)
            } else if let preview = InlineFilePreviewLoader.readPreviewData(from: item.url) {
                bytes = preview.bytes
            } else {
                bytes = nil
            }

            DispatchQueue.main.async {
                guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                if let bytes, !bytes.isEmpty {
                    presentHex(bytes)
                } else {
                    self.placeholderView.configure(
                        icon: FileIconCache.shared.icon(for: item),
                        title: item.name,
                        message: "Double-click to launch in its default application."
                    )
                    self.showPlaceholderMode()
                }
            }
        }
    }

    private func showPDFFile(_ item: FileItem) {
        if showPDFKitPreview(for: item.url) {
            return
        }
        if showQuickLookPreview(for: item.url) {
            return
        }
        placeholderView.configure(
            icon: FileIconCache.shared.icon(for: item),
            title: item.name,
            message: "This PDF could not be previewed."
        )
        showPlaceholderMode()
    }

  @discardableResult
    private func showPDFKitPreview(for url: URL) -> Bool {
        guard let document = PDFDocument(url: url), document.pageCount > 0 else { return false }
        hideAllContentViews()
        setDocumentChrome(hidden: false)
        setSubtitleVisible(true)
        subtitleLabel.stringValue = document.pageCount == 1 ? "1 page" : "\(document.pageCount) pages"
        pdfStripContainer.isHidden = false
        let showsThumbnails = document.pageCount > 1
        pdfThumbnailScrollView.isHidden = !showsThumbnails
        pdfThumbnailHeight?.constant = showsThumbnails ? 88 : 0
        pdfPageStack.show(document: document, width: pdfPreviewWidth())
        if showsThumbnails {
            pdfThumbnailStrip.show(document: document)
        } else {
            pdfThumbnailStrip.clear()
        }
        layoutSubtreeIfNeeded()
        layoutPDFPreview()
        pdfPageScrollView.contentView.scroll(to: .zero)
        pdfPageScrollView.reflectScrolledClipView(pdfPageScrollView.contentView)
        return true
    }

    private func showFileImagePreview(for item: FileItem) {
        let token = UUID()
        archiveLoadToken = token
        let url = item.url
        let waitingOnCloud = CloudFileAccess.needsDownload(at: url)
        placeholderView.configure(
            icon: waitingOnCloud
                ? NSImage(systemSymbolName: "icloud.and.arrow.down", accessibilityDescription: nil)
                : FileIconCache.shared.icon(for: item),
            title: item.name,
            message: waitingOnCloud ? "Downloading from iCloud…" : "Loading preview…"
        )
        showPlaceholderMode()

        let itemID = item.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let loaded = Self.loadPreviewImageResolvingCloud(at: url)
            DispatchQueue.main.async {
                guard let self, self.archiveLoadToken == token, self.currentItem?.id == itemID else { return }
                switch loaded {
                case .ready(let image):
                    self.showImageInspector(image.image, metadata: image.metadata, item: item)
                case .unavailableInCloud:
                    self.placeholderView.configure(
                        icon: NSImage(systemSymbolName: "icloud.and.arrow.down", accessibilityDescription: nil),
                        title: item.name,
                        message: "This image is in iCloud and isn’t on this Mac yet. Check the network connection, then select it again."
                    )
                    self.showPlaceholderMode()
                case .failed:
                    self.placeholderView.configure(
                        icon: FileIconCache.shared.icon(for: item),
                        title: item.name,
                        message: "This image could not be previewed."
                    )
                    self.showPlaceholderMode()
                }
            }
        }
    }

    private struct LoadedPreviewImage {
        let image: NSImage
        let metadata: ImageFileMetadata
    }

    private enum ImagePreviewLoad {
        case ready(LoadedPreviewImage)
        case unavailableInCloud
        case failed
    }

    /// iCloud files that are not on disk yet have no pixels for ImageIO to read.
    /// Quick Look then draws the generic document icon, which looks like a broken preview.
    private static func loadPreviewImageResolvingCloud(at url: URL) -> ImagePreviewLoad {
        if CloudFileAccess.needsDownload(at: url) {
            switch CloudFileAccess.ensureDownloaded(at: url, timeout: 45) {
            case .local:
                break
            case .unavailableInCloud:
                return .unavailableInCloud
            case .failed:
                return .failed
            }
        }
        if let loaded = loadPreviewImage(at: url) { return .ready(loaded) }
        if CloudFileAccess.needsDownload(at: url) { return .unavailableInCloud }
        return .failed
    }

    private static func loadPreviewImage(from data: Data) -> LoadedPreviewImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            guard let image = NSImage(data: data), hasDrawableSize(image) else { return nil }
            return LoadedPreviewImage(image: image, metadata: ImageFileMetadata())
        }
        return loadPreviewImage(source: source) ?? nsImageFallback(NSImage(data: data))
    }

    private static func loadPreviewImage(at url: URL) -> LoadedPreviewImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nsImageFallback(NSImage(contentsOf: url))
        }
        if let loaded = loadPreviewImage(source: source) { return loaded }
        if let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) {
            return loadPreviewImage(from: data)
        }
        return nsImageFallback(NSImage(contentsOf: url))
    }

    private static func nsImageFallback(_ image: NSImage?) -> LoadedPreviewImage? {
        guard let image, hasDrawableSize(image) else { return nil }
        return LoadedPreviewImage(image: image, metadata: ImageFileMetadata())
    }

    private static func hasDrawableSize(_ image: NSImage) -> Bool {
        image.size.width > 1 && image.size.height > 1
    }

    private static func loadPreviewImage(source: CGImageSource) -> LoadedPreviewImage? {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = props?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let gps = props?[kCGImagePropertyGPSDictionary] as? [CFString: Any]

        let make = tiff?[kCGImagePropertyTIFFMake] as? String
        let model = tiff?[kCGImagePropertyTIFFModel] as? String
        let lens = exif?[kCGImagePropertyExifLensModel] as? String
            ?? exif?["LensModel" as CFString] as? String
        let date = exif?[kCGImagePropertyExifDateTimeOriginal] as? String
            ?? tiff?[kCGImagePropertyTIFFDateTime] as? String
        let gpsSummary = Self.formatGPS(gps)

        let metadata = ImageFileMetadata(
            pixelWidth: integerProperty(props, kCGImagePropertyPixelWidth),
            pixelHeight: integerProperty(props, kCGImagePropertyPixelHeight),
            profileName: props?[kCGImagePropertyProfileName] as? String,
            cameraMake: make,
            cameraModel: model,
            captureDate: date,
            lensModel: lens,
            gpsSummary: gpsSummary
        )
        guard let image = thumbnailImage(from: source, maxPixelSize: 4096)
            ?? fullSizeImage(from: source, maxPixelSize: 4096) else { return nil }
        return LoadedPreviewImage(image: image, metadata: metadata)
    }

    private static func formatGPS(_ gps: [CFString: Any]?) -> String? {
        guard let gps else { return nil }
        let lat = gps[kCGImagePropertyGPSLatitude] as? Double
            ?? (gps[kCGImagePropertyGPSLatitude] as? NSNumber)?.doubleValue
        let lon = gps[kCGImagePropertyGPSLongitude] as? Double
            ?? (gps[kCGImagePropertyGPSLongitude] as? NSNumber)?.doubleValue
        guard let lat, let lon else { return nil }
        let latRef = (gps[kCGImagePropertyGPSLatitudeRef] as? String) ?? "N"
        let lonRef = (gps[kCGImagePropertyGPSLongitudeRef] as? String) ?? "E"
        let signedLat = latRef.uppercased() == "S" ? -lat : lat
        let signedLon = lonRef.uppercased() == "W" ? -lon : lon
        return String(format: "%.5f, %.5f", signedLat, signedLon)
    }

    private static func integerProperty(_ props: [CFString: Any]?, _ key: CFString) -> Int? {
        switch props?[key] {
        case let value as Int: return value
        case let value as NSNumber: return value.intValue
        default: return nil
        }
    }

    private static func thumbnailImage(from source: CGImageSource, maxPixelSize: CGFloat) -> NSImage? {
        let options: NSDictionary = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: NSNumber(value: Int(maxPixelSize)),
            kCGImageSourceShouldCacheImmediately: true
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            return nil
        }
        return displayImage(cgImage)
    }

    /// PNGs have no embedded thumbnail. If thumbnail creation rejects the file
    /// (16-bit, an unusual color profile, or a mismatched extension), decode it directly.
    private static func fullSizeImage(from source: CGImageSource, maxPixelSize: CGFloat) -> NSImage? {
        let options: NSDictionary = [
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, options) else { return nil }
        return displayImage(downsample(cgImage, maxPixelSize: maxPixelSize))
    }

    private static func displayImage(_ cgImage: CGImage) -> NSImage {
        let fitted = downsample(cgImage, maxPixelSize: 4096)
        let width = fitted.width
        let height = fitted.height
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return NSImage(cgImage: fitted, size: NSSize(width: fitted.width, height: fitted.height))
        }
        context.interpolationQuality = .high
        context.draw(fitted, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let drawn = context.makeImage() else {
            return NSImage(cgImage: fitted, size: NSSize(width: fitted.width, height: fitted.height))
        }
        return NSImage(cgImage: drawn, size: NSSize(width: width, height: height))
    }

    private static func downsample(_ cgImage: CGImage, maxPixelSize: CGFloat) -> CGImage {
        let largest = max(cgImage.width, cgImage.height)
        guard largest > Int(maxPixelSize), largest > 0 else { return cgImage }
        let scale = maxPixelSize / CGFloat(largest)
        let width = max(1, Int((CGFloat(cgImage.width) * scale).rounded(.down)))
        let height = max(1, Int((CGFloat(cgImage.height) * scale).rounded(.down)))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return cgImage }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? cgImage
    }

    private func cleanupExtractedTempFile() {
        guard let extractedTempURL else { return }
        try? FileManager.default.removeItem(at: extractedTempURL)
        self.extractedTempURL = nil
    }

    private func showRichOrPlainText(_ text: String, for item: FileItem) {
        currentSourceText = text
        currentRichFormat = RichTextPreviewFormat.format(forFileName: item.name)

        if let format = currentRichFormat, formattedPreviewIsFeasible(format, text: text, item: item) {
            modeControl.isHidden = false
            modeControl.setLabel(format.sourceLabel, forSegment: 0)
            modeControl.setLabel(format.renderedLabel, forSegment: 1)
            displayMode = .source
            modeControl.selectedSegment = displayMode.rawValue
            refreshPreviewControlAccessibility()
        } else {
            currentRichFormat = nil
            displayMode = .source
            modeControl.isHidden = true
        }

        applyDisplayMode()
        updateCopyButtonVisibility()
    }

    /// Decides whether Formatted is worth offering without rendering the document.
    private func formattedPreviewIsFeasible(_ format: RichTextPreviewFormat, text: String, item: FileItem) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        switch format {
        case .markdown:
            return true
        case .csv:
            return CSVTablePreview.isCSV(fileName: item.name) && !trimmed.isEmpty
        case .parquet:
            return cachedParquetTableHTML != nil
        case .email:
            return true
        case .plist, .chat:
            return cachedStructuredHTML != nil || true
        case .sqlite:
            return cachedStructuredHTML != nil
        case .html:
            return trimmed.contains("<")
        case .svg:
            let lowered = trimmed.lowercased()
            if lowered.contains("<svg") { return true }
            let url = previewContentURL(for: item)
            return NSImage(contentsOf: url) != nil
        }
    }

    private func applyDisplayMode() {
        guard let text = currentSourceText, let item = currentItem else { return }

        if let format = currentRichFormat {
            switch displayMode {
            case .source:
                showSourceText(text)
            case .rendered:
                showRenderedPreview(for: item, format: format, source: text)
            }
            return
        }

        showSourceText(text)
        updateCopyButtonVisibility()
    }

    private func showRenderedPreview(for item: FileItem, format: RichTextPreviewFormat, source: String) {
        let baseURL = previewBaseURL(for: item)

        switch format {
        case .csv:
            let html = cachedCSVTableHTML ?? CSVTablePreview.htmlDocument(from: source, title: item.name)
            cachedCSVTableHTML = html
            if showFormattedWebPreview(html: html, baseURL: baseURL) {
                return
            }
            showSourceText(source)

        case .parquet:
            if let html = cachedParquetTableHTML, showFormattedWebPreview(html: html, baseURL: baseURL) {
                return
            }
            showSourceText(source)

        case .email:
            if let html = cachedEmailHTML, showFormattedWebPreview(html: html, baseURL: baseURL) {
                return
            }
            if let formatted = cachedEmailFormattedText {
                showSourceText(formatted)
            } else {
                showSourceText(source)
            }

        case .plist, .sqlite, .chat:
            if let html = cachedStructuredHTML, showFormattedWebPreview(html: html, baseURL: baseURL) {
                return
            }
            showSourceText(source)

        case .markdown:
            if let attributed = RichTextPreviewRenderer.renderedMarkdown(source, baseURL: baseURL),
               RichTextPreviewRenderer.hasVisibleText(attributed) {
                installRenderedText(attributed)
                return
            }
            if !formattedWebFailed, showFormattedWebPreview(
                html: FormattedPreviewHTML.htmlDocument(fromMarkdown: source)
                    ?? FormattedPreviewHTML.wrapHTMLBody("<pre>\(source)</pre>"),
                baseURL: baseURL
            ) {
                return
            }
            showSourceText(source)

        case .html:
            if !formattedWebFailed, showFormattedWebPreview(
                html: FormattedPreviewHTML.htmlDocument(fromHTML: source),
                baseURL: baseURL
            ) {
                return
            }
            showHTMLAttributedPreview(for: item, source: source, baseURL: baseURL)

        case .svg:
            showSVGPreview(for: previewContentURL(for: item), source: source)
        }
    }

    @discardableResult
    private func showFormattedWebPreview(html: String, baseURL: URL) -> Bool {
        guard !html.isEmpty else { return false }
        // WKWebView stays blank inside Quick Look’s remote surface. Render the
        // formatted document to attributed text, which composites as an image.
        guard let attributed = RichTextPreviewRenderer.renderedHTML(html, baseURL: baseURL),
              RichTextPreviewRenderer.hasVisibleText(attributed) else {
            return false
        }
        installRenderedText(attributed)
        return true
    }

    private func showHTMLAttributedPreview(for item: FileItem, source: String, baseURL: URL) {
        if let attributed = RichTextPreviewRenderer.renderedHTML(source, baseURL: baseURL),
           RichTextPreviewRenderer.hasVisibleText(attributed) {
            installRenderedText(attributed)
            return
        }

        placeholderView.configure(
            icon: NSImage(systemSymbolName: "globe", accessibilityDescription: nil),
            title: item.name,
            message: "This page needs a web browser to display. Switch to Source to read the markup, or double-click to open it externally."
        )
        hideAllContentViews()
        placeholderView.isHidden = false
    }

    private func previewContentURL(for item: FileItem) -> URL {
        if item.isArchiveEntry {
            return URL(fileURLWithPath: item.name)
        }
        return item.url
    }

    private func previewBaseURL(for item: FileItem) -> URL {
        if item.isArchiveEntry,
           let data = archiveEntryData,
           let tempURL = ArchiveContentLoader.writeEntryDataToTempFile(data, filename: item.name) {
            extractedTempURL = tempURL
            return tempURL.deletingLastPathComponent()
        }
        return item.url.deletingLastPathComponent()
    }

    func refreshAppearance() {
        PreviewTheme.refreshInspectBackground(on: self)
        pdfPageScrollView.backgroundColor = PreviewTheme.inspectBackground
        PreviewTheme.applyHairline(topSeparator)
        sourceScrollView.backgroundColor = PreviewTheme.sourceEditorBackground
        sourceCanvas.backgroundColor = PreviewTheme.sourceEditorBackground
        sourceTextView.backgroundColor = PreviewTheme.sourceEditorBackground
        if !sourceScrollView.isHidden, let text = currentSourceText {
            applySourceHighlighting(text)
        }
    }

    private func refreshPreviewControlAccessibility() {
        modeControl.setAccessibilityLabel("Preview mode")
        modeControl.setAccessibilityRole(.tabGroup)
        copyButton.setAccessibilityLabel("Copy source to clipboard")
        copyButton.setAccessibilityRole(.button)
        copyButton.setAccessibilityHelp("Copy the full source text or the current selection")
    }

    private func updateCopyButtonVisibility() {
        let text = currentSourceText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        copyButton.isHidden = text.isEmpty
        refreshPreviewControlAccessibility()
    }

    @objc private func copySourceToPasteboard() {
        if !sourceUsesCanvas, !sourceScrollView.isHidden {
            let range = sourceTextView.selectedRange()
            if range.length > 0 {
                let selected = (sourceTextView.string as NSString).substring(with: range)
                if !selected.isEmpty {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(selected, forType: .string)
                    return
                }
            }
        }

        guard let text = currentSourceText, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    private func setup() {
        _ = PreviewFirstMouse.enable
        wantsLayer = true
        layer?.masksToBounds = true
        PreviewTheme.applyInspectBackground(to: self)

        fileIconView.translatesAutoresizingMaskIntoConstraints = false
        fileIconView.imageScaling = .scaleProportionallyUpOrDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.textColor = .labelColor
        titleLabel.backgroundColor = .clear

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.backgroundColor = .clear
        subtitleLabel.lineBreakMode = .byTruncatingTail

        modeControl.segmentCount = 2
        modeControl.segmentStyle = .automatic
        modeControl.trackingMode = .selectOne
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        modeControl.target = self
        modeControl.action = #selector(modeChanged)
        modeControl.isHidden = true
        modeControl.setContentCompressionResistancePriority(.required, for: .horizontal)

        copyButton.translatesAutoresizingMaskIntoConstraints = false
        copyButton.bezelStyle = .accessoryBarAction
        copyButton.controlSize = .small
        copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy")
        copyButton.imagePosition = .imageOnly
        copyButton.toolTip = "Copy source to clipboard"
        copyButton.target = self
        copyButton.action = #selector(copySourceToPasteboard)
        copyButton.isHidden = true
        copyButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        revealSecretsButton.translatesAutoresizingMaskIntoConstraints = false
        revealSecretsButton.bezelStyle = .accessoryBarAction
        revealSecretsButton.controlSize = .small
        revealSecretsButton.font = .systemFont(ofSize: 11)
        revealSecretsButton.target = self
        revealSecretsButton.action = #selector(toggleRevealSecrets)
        revealSecretsButton.isHidden = true
        revealSecretsButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        refreshPreviewControlAccessibility()

        encodingPopup.translatesAutoresizingMaskIntoConstraints = false
        encodingPopup.controlSize = .small
        encodingPopup.font = .systemFont(ofSize: 11)
        encodingPopup.addItem(withTitle: "UTF-8")
        encodingPopup.isHidden = true
        encodingPopup.setContentCompressionResistancePriority(.required, for: .horizontal)

        topSeparator.translatesAutoresizingMaskIntoConstraints = false
        PreviewTheme.applyHairline(topSeparator)

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.wantsLayer = true
        contentContainer.layer?.masksToBounds = true

        configureSourceTextScroll(sourceScrollView, textView: sourceTextView)
        configureRenderedTextScroll(renderedScrollView, textView: renderedTextView)
        configurePDFPreview()
        configureFormattedWebView()

        imageScrollView.translatesAutoresizingMaskIntoConstraints = false
        imageScrollView.hasVerticalScroller = true
        imageScrollView.hasHorizontalScroller = true
        imageScrollView.autohidesScrollers = true
        imageScrollView.borderType = .noBorder
        imageScrollView.drawsBackground = false
        imagePreviewView.imageScaling = .scaleProportionallyDown
        imagePreviewView.imageAlignment = .alignCenter
        imageScrollView.documentView = imagePreviewView

        svgImageView.translatesAutoresizingMaskIntoConstraints = false
        svgImageView.imageScaling = .scaleProportionallyDown
        svgImageView.imageAlignment = .alignCenter
        svgImageView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        svgImageView.setContentHuggingPriority(.defaultLow, for: .vertical)
        svgImageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        svgImageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        placeholderView.translatesAutoresizingMaskIntoConstraints = false
        diffPane.translatesAutoresizingMaskIntoConstraints = false
        diffPane.isHidden = true

        imageInspector.translatesAutoresizingMaskIntoConstraints = false
        imageInspector.isHidden = true

        let headerControls = NSStackView()
        headerControls.orientation = .horizontal
        headerControls.alignment = .centerY
        headerControls.spacing = 8
        headerControls.detachesHiddenViews = true
        headerControls.translatesAutoresizingMaskIntoConstraints = false
        headerControls.addArrangedSubview(modeControl)
        headerControls.addArrangedSubview(revealSecretsButton)
        headerControls.addArrangedSubview(copyButton)
        headerControls.addArrangedSubview(encodingPopup)

        addSubview(fileIconView)
        addSubview(titleLabel)
        addSubview(headerControls)
        addSubview(subtitleLabel)
        addSubview(topSeparator)
        addSubview(contentContainer)
        addSubview(imageInspector)
        contentContainer.addSubview(sourceScrollView)
        contentContainer.addSubview(renderedScrollView)
        contentContainer.addSubview(formattedWebView)
        contentContainer.addSubview(pdfStripContainer)
        contentContainer.addSubview(imageScrollView)
        contentContainer.addSubview(svgImageView)
        contentContainer.addSubview(placeholderView)
        contentContainer.addSubview(diffPane)

        separatorToSubtitle = topSeparator.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 8)
        separatorToTitle = topSeparator.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10)
        separatorToSubtitle?.isActive = true

        NSLayoutConstraint.activate([
            fileIconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            fileIconView.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            fileIconView.widthAnchor.constraint(equalToConstant: 22),
            fileIconView.heightAnchor.constraint(equalToConstant: 22),

            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: fileIconView.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerControls.leadingAnchor, constant: -8),

            headerControls.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            headerControls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            topSeparator.leadingAnchor.constraint(equalTo: leadingAnchor),
            topSeparator.trailingAnchor.constraint(equalTo: trailingAnchor),
            topSeparator.heightAnchor.constraint(equalToConstant: 1),

            contentContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            sourceScrollView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            sourceScrollView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            sourceScrollView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            sourceScrollView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            renderedScrollView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            renderedScrollView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            renderedScrollView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            renderedScrollView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            formattedWebView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            formattedWebView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            formattedWebView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            formattedWebView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            pdfStripContainer.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            pdfStripContainer.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            pdfStripContainer.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            pdfStripContainer.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            imageScrollView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            imageScrollView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            imageScrollView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            imageScrollView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            svgImageView.topAnchor.constraint(equalTo: contentContainer.topAnchor, constant: 12),
            svgImageView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor, constant: 12),
            svgImageView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor, constant: -12),
            svgImageView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor, constant: -12),

            placeholderView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            placeholderView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            placeholderView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            placeholderView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            diffPane.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            diffPane.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            diffPane.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            diffPane.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            imageInspector.topAnchor.constraint(equalTo: topAnchor),
            imageInspector.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageInspector.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageInspector.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        if let preview = QLPreviewView(frame: .zero, style: .normal) {
            preview.translatesAutoresizingMaskIntoConstraints = false
            preview.autostarts = true
            qlPreviewView = preview
            contentContainer.addSubview(preview)
            NSLayoutConstraint.activate([
                preview.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                preview.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                preview.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                preview.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor)
            ])
            preview.isHidden = true
        }

        playerView.isHidden = true
        contentContainer.addSubview(playerView)
        NSLayoutConstraint.activate([
            playerView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            playerView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            playerView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor)
        ])

        videoPlayerView.translatesAutoresizingMaskIntoConstraints = false
        videoPlayerView.isHidden = true
        contentContainer.addSubview(videoPlayerView)
        NSLayoutConstraint.activate([
            videoPlayerView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            videoPlayerView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            videoPlayerView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            videoPlayerView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor)
        ])

        contentTopToSeparator = contentContainer.topAnchor.constraint(equalTo: topSeparator.bottomAnchor)
        contentTopToPane = contentContainer.topAnchor.constraint(equalTo: topAnchor)
        contentTopToSeparator?.isActive = true

        showPlaceholder(message: "Select a file in the list to preview it here.")
    }

    private func configureSourceTextScroll(_ scrollView: NSScrollView, textView: PreviewTextView) {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = PreviewTheme.sourceEditorBackground
        scrollView.contentView.drawsBackground = false

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.usesAdaptiveColorMappingForDarkAppearance = false
        textView.drawsBackground = true
        textView.backgroundColor = PreviewTheme.sourceEditorBackground
        textView.font = PreviewTheme.sourceEditorFont
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineBreakMode = .byWordWrapping
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        sourceCanvas.autoresizingMask = [.width]
        sourceCanvas.backgroundColor = PreviewTheme.sourceEditorBackground
        scrollView.documentView = textView
    }

    private func configureFormattedWebView() {
        formattedWebView.translatesAutoresizingMaskIntoConstraints = false
        formattedWebView.isHidden = true
    }

    private func configurePDFPreview() {
        pdfStripContainer.translatesAutoresizingMaskIntoConstraints = false
        pdfStripContainer.isHidden = true

        pdfThumbnailScrollView.translatesAutoresizingMaskIntoConstraints = false
        pdfThumbnailScrollView.hasHorizontalScroller = true
        pdfThumbnailScrollView.hasVerticalScroller = false
        pdfThumbnailScrollView.autohidesScrollers = true
        pdfThumbnailScrollView.borderType = .noBorder
        pdfThumbnailScrollView.drawsBackground = false
        pdfThumbnailScrollView.documentView = pdfThumbnailStrip
        pdfThumbnailStrip.onSelectPage = { [weak self] index in
            self?.pdfPageStack.scrollToPage(index, in: self?.pdfPageScrollView)
        }

        // Quick Look composites NSImageView contents. PDFView draws through
        // PDFPageLayer, which stays blank in the remote preview surface.
        pdfPageScrollView.translatesAutoresizingMaskIntoConstraints = false
        pdfPageScrollView.hasVerticalScroller = true
        pdfPageScrollView.hasHorizontalScroller = false
        pdfPageScrollView.autohidesScrollers = true
        pdfPageScrollView.borderType = .noBorder
        pdfPageScrollView.drawsBackground = true
        pdfPageScrollView.backgroundColor = PreviewTheme.inspectBackground
        pdfPageScrollView.documentView = pdfPageStack

        pdfStripContainer.addSubview(pdfThumbnailScrollView)
        pdfStripContainer.addSubview(pdfPageScrollView)

        let thumbnailHeight = pdfThumbnailScrollView.heightAnchor.constraint(equalToConstant: 0)
        pdfThumbnailHeight = thumbnailHeight
        NSLayoutConstraint.activate([
            pdfThumbnailScrollView.topAnchor.constraint(equalTo: pdfStripContainer.topAnchor),
            pdfThumbnailScrollView.leadingAnchor.constraint(equalTo: pdfStripContainer.leadingAnchor),
            pdfThumbnailScrollView.trailingAnchor.constraint(equalTo: pdfStripContainer.trailingAnchor),
            thumbnailHeight,

            pdfPageScrollView.topAnchor.constraint(equalTo: pdfThumbnailScrollView.bottomAnchor),
            pdfPageScrollView.leadingAnchor.constraint(equalTo: pdfStripContainer.leadingAnchor),
            pdfPageScrollView.trailingAnchor.constraint(equalTo: pdfStripContainer.trailingAnchor),
            pdfPageScrollView.bottomAnchor.constraint(equalTo: pdfStripContainer.bottomAnchor)
        ])
    }

    private func pdfPreviewWidth() -> CGFloat {
        max(pdfPageScrollView.contentSize.width, pdfPageScrollView.bounds.width, pdfStripContainer.bounds.width, 1)
    }

    private func layoutPDFPreview() {
        guard !pdfStripContainer.isHidden, pdfPageStack.hasDocument else { return }
        pdfPageStack.relayout(width: pdfPreviewWidth())
        if !pdfThumbnailScrollView.isHidden {
            pdfThumbnailStrip.layoutStrip(height: max(pdfThumbnailScrollView.contentSize.height, 88))
        }
    }

    private func configureRenderedTextScroll(_ scrollView: NSScrollView, textView: NSTextView) {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = true
        textView.usesAdaptiveColorMappingForDarkAppearance = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textColor = .labelColor
        textView.font = .systemFont(ofSize: 13)
        textView.textContainerInset = NSSize(width: 14, height: 14)
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineBreakMode = .byWordWrapping
        scrollView.documentView = textView
    }

    @objc private func modeChanged() {
        guard modeControl.selectedSegment >= 0 else { return }
        if officePreviewActive,
           let officeMode = OfficePreviewDisplayMode(rawValue: modeControl.selectedSegment) {
            officeDisplayMode = officeMode
            applyOfficeDisplayMode()
            return
        }
        guard let mode = FilePreviewDisplayMode(rawValue: modeControl.selectedSegment) else { return }
        displayMode = mode
        applyDisplayMode()
    }

    /// Quick Look only for types that have a real system preview. Everything else
    /// stays on the placeholder instead of an empty preview surface.
    private static func canOfferSystemPreview(for url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .plainText) || type.conforms(to: .sourceCode) || type.conforms(to: .text) {
                return false
            }
            if type.conforms(to: .image)
                || type.conforms(to: .pdf)
                || type.conforms(to: .movie)
                || type.conforms(to: .audio)
                || type.conforms(to: .audiovisualContent) {
                return true
            }
        }
        let known: Set<String> = [
            "doc", "docx", "docm", "dotx", "dotm",
            "xls", "xlsx", "xlsm", "xltx", "xltm",
            "ppt", "pptx", "pptm", "potx", "potm", "ppsx", "ppsm",
            "odt", "ott", "ods", "ots", "odp", "otp",
            "rtf", "rtfd", "pages", "numbers", "key", "keynote",
            "psd", "ai", "eps",
            "ttf", "otf", "ttc", "woff", "woff2",
            "usdz", "reality", "stl", "obj", "ply", "dae", "fbx"
        ]
        if known.contains(ext) { return true }
        if let type = UTType(filenameExtension: ext), type.conforms(to: .font) {
            return true
        }
        return false
    }

    private static func isSystemQuickLookAsset(fileName: String) -> Bool {
        let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        let fontModel: Set<String> = [
            "ttf", "otf", "ttc", "woff", "woff2",
            "usdz", "reality", "stl", "obj", "ply", "dae", "fbx"
        ]
        return fontModel.contains(ext)
    }

    @discardableResult
    private func showQuickLookPreview(for url: URL) -> Bool {
        guard Self.canOfferSystemPreview(for: url) else { return false }
        hideAllContentViews()
        setDocumentChrome(hidden: false)
        let token = UUID()
        thumbnailToken = token
        placeholderView.configure(
            icon: NSWorkspace.shared.icon(forFile: url.path),
            title: url.lastPathComponent,
            message: "Loading preview…"
        )
        placeholderView.isHidden = false

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let side = max(contentContainer.bounds.width, contentContainer.bounds.height, 640)
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: side, height: side),
            scale: scale,
            representationTypes: .all
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            DispatchQueue.main.async {
                guard let self, self.thumbnailToken == token else { return }
                guard let image = representation?.nsImage, image.size.width > 1, image.size.height > 1 else {
                    self.finishQuickLookFallback()
                    return
                }
                // Sandboxed Quick Look often returns the file icon instead of page content.
                let ratio = image.size.width / max(image.size.height, 1)
                if self.officePreviewActive, ratio > 0.82, ratio < 1.22 {
                    self.finishQuickLookFallback()
                    return
                }
                self.placeholderView.isHidden = true
                self.svgImageView.image = image
                self.svgImageView.isHidden = false
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.thumbnailToken == token, self.svgImageView.isHidden else { return }
            self.finishQuickLookFallback()
        }
        return true
    }

    private func finishQuickLookFallback() {
        if officePreviewActive, let preview = cachedOfficePreview {
            officeDisplayMode = .extracted
            showOfficeExtractedPreview(preview)
            modeControl.selectedSegment = OfficePreviewDisplayMode.extracted.rawValue
            return
        }
        let icon = currentItem.map { FileIconCache.shared.icon(for: $0) }
        placeholderView.configure(
            icon: icon,
            title: currentItem?.name ?? titleLabel.stringValue,
            message: "This file could not be previewed. Double-click to open it in its default application."
        )
        placeholderView.isHidden = false
    }

    private func showFontPreview(for url: URL) -> Bool {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let descriptor = descriptors.first else { return false }
        let font = CTFontCreateWithFontDescriptor(descriptor, 34, nil)
        let family = CTFontCopyFamilyName(font) as String
        let sample = "\(family)\nABCDEFGHIJKLMNOPQRSTUVWXYZ\nabcdefghijklmnopqrstuvwxyz\n0123456789"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor
        ]
        let attributed = NSAttributedString(string: sample, attributes: attributes)
        let textSize = attributed.boundingRect(
            with: NSSize(width: 520, height: 400),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).integral.size
        let imageSize = NSSize(width: max(textSize.width + 48, 280), height: max(textSize.height + 48, 180))
        let image = NSImage(size: imageSize, flipped: false) { rect in
            PreviewTheme.inspectBackground.setFill()
            rect.fill()
            attributed.draw(
                with: rect.insetBy(dx: 24, dy: 24),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            return true
        }
        hideAllContentViews()
        setDocumentChrome(hidden: false)
        subtitleLabel.stringValue = family
        setSubtitleVisible(true)
        svgImageView.image = image
        svgImageView.isHidden = false
        return true
    }

    private func showVideoPoster(for url: URL) {
        let token = UUID()
        posterToken = token
        placeholderView.configure(
            icon: NSImage(systemSymbolName: "film", accessibilityDescription: nil),
            title: url.lastPathComponent,
            message: "Loading preview…"
        )
        placeholderView.isHidden = false

        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        let time = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.generateCGImageAsynchronously(for: time) { [weak self] image, _, _ in
            DispatchQueue.main.async {
                guard let self, self.posterToken == token else { return }
                guard let image else {
                    self.placeholderView.configure(
                        icon: NSImage(systemSymbolName: "film", accessibilityDescription: nil),
                        title: url.lastPathComponent,
                        message: "This video could not be previewed."
                    )
                    return
                }
                self.placeholderView.isHidden = true
                self.svgImageView.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
                self.svgImageView.isHidden = false
            }
        }
    }

    private func installRenderedText(_ attributed: NSAttributedString) {
        hideAllContentViews()
        setDocumentChrome(hidden: false)
        setSubtitleVisible(false)
        renderedScrollView.isHidden = false
        layoutSubtreeIfNeeded()
        renderedTextView.resetCompositeState()
        renderedTextView.textStorage?.setAttributedString(attributed)
        layoutRenderedTextView()
        renderedTextView.scrollToBeginningOfDocument(nil)
        scheduleRenderedCompositeCheck(attributed)
    }

    private func scheduleRenderedCompositeCheck(_ attributed: NSAttributedString) {
        let token = highlightToken
        DispatchQueue.main.async { [weak self] in
            guard let self, self.highlightToken == token else { return }
            guard !self.renderedScrollView.isHidden else { return }
            if attributed.length > 0,
               self.renderedTextView.needsBitmapFallback(for: attributed) {
                self.fallbackRenderedTextToCanvas(attributed)
            }
        }
    }

    private func fallbackRenderedTextToCanvas(_ attributed: NSAttributedString) {
        sourceUsesCanvas = true
        hideAllContentViews()
        sourceScrollView.isHidden = false
        sourceScrollView.documentView = sourceCanvas
        layoutSubtreeIfNeeded()
        let width = max(sourceScrollView.contentSize.width, sourceScrollView.bounds.width, 1)
        sourceCanvas.display(attributed, width: width)
        sourceScrollView.contentView.scroll(to: .zero)
        sourceScrollView.reflectScrolledClipView(sourceScrollView.contentView)
    }

    private func showImageInspector(_ image: NSImage, metadata: ImageFileMetadata, item: FileItem) {
        hideAllContentViews()
        setDocumentChrome(hidden: true)
        imageInspector.isHidden = false
        imageInspector.configure(item: item, image: image, metadata: metadata)
    }

    private func setDocumentChrome(hidden: Bool) {
        fileIconView.isHidden = hidden
        titleLabel.isHidden = hidden
        subtitleLabel.isHidden = hidden
        topSeparator.isHidden = hidden
        contentContainer.isHidden = hidden
        if hidden {
            modeControl.isHidden = true
            encodingPopup.isHidden = true
            revealSecretsButton.isHidden = true
        }
    }

    private func setSubtitleVisible(_ visible: Bool) {
        subtitleLabel.isHidden = !visible
        separatorToSubtitle?.isActive = visible
        separatorToTitle?.isActive = !visible
    }

    private func applySourceHighlighting(_ text: String) {
        if hexPreviewActive {
            let foreground = SourceSyntaxHighlighter.foregroundColor(for: effectiveAppearance)
            installSourceText(NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: foreground
            ]))
            return
        }

        let appearance = effectiveAppearance
        let fileName = currentItem?.name ?? ""
        let displayText: String
        if EnvSecretsRedactor.isEnvFile(fileName: fileName) {
            pendingEnvSourceText = text
            revealSecretsButton.isHidden = false
            revealSecretsButton.title = revealEnvSecrets ? "Hide secrets" : "Reveal secrets"
            displayText = revealEnvSecrets ? text : EnvSecretsRedactor.redact(text)
        } else {
            pendingEnvSourceText = nil
            revealSecretsButton.isHidden = true
            displayText = text
        }
        let foreground = SourceSyntaxHighlighter.foregroundColor(for: appearance)
        sourceScrollView.backgroundColor = PreviewTheme.sourceEditorBackground
        sourceCanvas.backgroundColor = PreviewTheme.sourceEditorBackground

        let token = UUID()
        highlightToken = token

        if displayText.count > 60_000 {
            let plain = NSAttributedString(string: displayText, attributes: [
                .font: PreviewTheme.sourceEditorFont,
                .foregroundColor: foreground
            ])
            installSourceText(plain)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let highlighted = SourceSyntaxHighlighter.highlight(displayText, fileName: fileName, appearance: appearance)
                DispatchQueue.main.async {
                    guard let self, self.highlightToken == token else { return }
                    self.installSourceText(highlighted)
                }
            }
            return
        }

        installSourceText(SourceSyntaxHighlighter.highlight(displayText, fileName: fileName, appearance: appearance))
    }

    @objc private func toggleRevealSecrets() {
        revealEnvSecrets.toggle()
        if let pending = pendingEnvSourceText {
            applySourceHighlighting(pending)
        } else if let text = currentSourceText {
            applySourceHighlighting(text)
        }
    }

    private func installSourceText(_ text: NSAttributedString) {
        if sourceUsesCanvas {
            sourceScrollView.documentView = sourceCanvas
            let width = max(sourceScrollView.contentSize.width, sourceScrollView.bounds.width, 1)
            sourceCanvas.display(text, width: width)
            return
        }

        sourceScrollView.documentView = sourceTextView
        sourceTextView.resetCompositeState()
        sourceTextView.textStorage?.setAttributedString(text)
        layoutSourceTextView()
        scheduleSourceCompositeCheck(text)
    }

    private func scheduleSourceCompositeCheck(_ text: NSAttributedString) {
        let token = highlightToken
        sourceTextView.needsDisplay = true
        layoutSourceTextView()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.evaluateSourceCompositeFallback(text, token: token, isFinal: false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.evaluateSourceCompositeFallback(text, token: token, isFinal: true)
        }
    }

    private func evaluateSourceCompositeFallback(_ text: NSAttributedString, token: UUID, isFinal: Bool) {
        guard highlightToken == token else { return }
        guard !sourceScrollView.isHidden, !sourceUsesCanvas else { return }
        guard text.length > 0 else { return }
        let needsFallback = sourceTextView.needsBitmapFallback(for: text)
        if needsFallback, isFinal {
            sourceUsesCanvas = true
            installSourceText(text)
        } else if needsFallback {
            sourceTextView.needsDisplay = true
            layoutSourceTextView()
        }
    }

    private func layoutSourceTextView() {
        let clipWidth = sourceScrollView.contentSize.width
        let width = max(clipWidth, sourceScrollView.bounds.width)
        guard width > 1, let container = sourceTextView.textContainer, let manager = sourceTextView.layoutManager else { return }
        container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        let height = max(ceil(used.height) + sourceTextView.textContainerInset.height * 2 + 16, sourceScrollView.contentSize.height)
        let next = NSRect(x: 0, y: 0, width: width, height: height)
        if abs(sourceTextView.frame.width - next.width) > 0.5 || abs(sourceTextView.frame.height - next.height) > 0.5 {
            sourceTextView.frame = next
        }
        sourceTextView.needsDisplay = true
    }

    private var isLayingOutText = false

    override func layout() {
        super.layout()
        guard !isLayingOutText else { return }
        isLayingOutText = true
        if !sourceScrollView.isHidden {
            if sourceUsesCanvas, let text = sourceCanvas.attributedText {
                let width = max(sourceScrollView.contentSize.width, sourceScrollView.bounds.width, 1)
                sourceCanvas.display(text, width: width)
            } else if !sourceUsesCanvas {
                layoutSourceTextView()
            }
        }
        if !renderedScrollView.isHidden {
            layoutRenderedTextView()
        }
        if !pdfStripContainer.isHidden {
            layoutPDFPreview()
        }
        isLayingOutText = false
    }

    private func layoutRenderedTextView() {
        let clipWidth = renderedScrollView.contentSize.width
        let width = max(clipWidth, renderedScrollView.bounds.width)
        guard width > 1, let container = renderedTextView.textContainer, let manager = renderedTextView.layoutManager else { return }
        container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        let height = max(ceil(used.height) + renderedTextView.textContainerInset.height * 2 + 16, renderedScrollView.contentSize.height)
        let next = NSRect(x: 0, y: 0, width: width, height: height)
        if abs(renderedTextView.frame.width - next.width) > 0.5 || abs(renderedTextView.frame.height - next.height) > 0.5 {
            renderedTextView.frame = next
        }
        renderedTextView.needsDisplay = true
    }

    private func showSVGPreview(for url: URL, source: String) {
        hideAllContentViews()
        svgImageView.isHidden = false

        if let image = NSImage(contentsOf: url) {
            svgImageView.image = image
            return
        }

        if let data = source.data(using: .utf8), let image = NSImage(data: data) {
            svgImageView.image = image
            return
        }

        placeholderView.configure(
            icon: NSImage(systemSymbolName: "photo", accessibilityDescription: nil),
            title: url.lastPathComponent,
            message: "Unable to display this SVG."
        )
        svgImageView.isHidden = true
        placeholderView.isHidden = false
    }

    private func showSourceText(_ text: String) {
        hideAllContentViews()
        setDocumentChrome(hidden: false)
        setSubtitleVisible(false)
        encodingPopup.isHidden = false
        sourceUsesCanvas = false
        sourceScrollView.isHidden = false
        layoutSubtreeIfNeeded()
        applySourceHighlighting(text)
        contentContainer.addSubview(sourceScrollView, positioned: .above, relativeTo: nil)
        sourceScrollView.contentView.scroll(to: .zero)
        sourceScrollView.reflectScrolledClipView(sourceScrollView.contentView)
        updateCopyButtonVisibility()
    }

    private func hideAllContentViews() {
        thumbnailToken = UUID()
        posterToken = UUID()
        stopMediaPlayer()
        playerView.isHidden = true
        videoPlayerView.isHidden = true
        sourceScrollView.isHidden = true
        renderedScrollView.isHidden = true
        formattedWebView.isHidden = true
        pdfStripContainer.isHidden = true
        imageScrollView.isHidden = true
        svgImageView.isHidden = true
        qlPreviewView?.isHidden = true
        placeholderView.isHidden = true
        imageInspector.isHidden = true
        encodingPopup.isHidden = true
        diffPane.isHidden = true
        pdfPageStack.clear()
        pdfThumbnailStrip.clear()
    }

    private func showPlaceholder(message: String) {
        setDocumentChrome(hidden: false)
        setSubtitleVisible(false)
        titleLabel.stringValue = "Inspect"
        subtitleLabel.stringValue = ""
        modeControl.isHidden = true
        setEmptyInspectChrome(true)
        placeholderView.configure(
            icon: NSImage(systemSymbolName: "doc.text.magnifyingglass", accessibilityDescription: nil),
            title: "Nothing selected",
            message: message
        )
        hideAllContentViews()
        placeholderView.isHidden = false
    }

    private func setEmptyInspectChrome(_ empty: Bool) {
        fileIconView.isHidden = empty
        titleLabel.isHidden = empty
        subtitleLabel.isHidden = empty || subtitleLabel.stringValue.isEmpty
        topSeparator.isHidden = empty
        if empty {
            modeControl.isHidden = true
            copyButton.isHidden = true
            encodingPopup.isHidden = true
            revealSecretsButton.isHidden = true
        }
        contentTopToSeparator?.isActive = !empty
        contentTopToPane?.isActive = empty
    }

    private func showPlaceholderMode() {
        setDocumentChrome(hidden: false)
        setEmptyInspectChrome(false)
        modeControl.isHidden = true
        encodingPopup.isHidden = true
        hideAllContentViews()
        placeholderView.isHidden = false
    }
}

private final class PreviewPlaceholderView: NSView {
    private let iconWell = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconWell.translatesAutoresizingMaskIntoConstraints = false
        iconWell.wantsLayer = true
        iconWell.layer?.cornerRadius = 18
        iconWell.layer?.backgroundColor = PreviewTheme.iconWellFill.cgColor

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = PreviewTheme.brandAccent

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.backgroundColor = .clear
        titleLabel.alignment = .center
        titleLabel.maximumNumberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingMiddle

        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.font = .systemFont(ofSize: 12)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.backgroundColor = .clear
        messageLabel.alignment = .center

        addSubview(iconWell)
        iconWell.addSubview(iconView)
        addSubview(titleLabel)
        addSubview(messageLabel)

        NSLayoutConstraint.activate([
            iconWell.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconWell.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -32),
            iconWell.widthAnchor.constraint(equalToConstant: 72),
            iconWell.heightAnchor.constraint(equalToConstant: 72),

            iconView.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 30),
            iconView.heightAnchor.constraint(equalToConstant: 30),

            titleLabel.topAnchor.constraint(equalTo: iconWell.bottomAnchor, constant: 14),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),

            messageLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            messageLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            messageLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        iconWell.layer?.backgroundColor = PreviewTheme.iconWellFill.cgColor
        iconView.contentTintColor = PreviewTheme.brandAccent
    }

    func configure(icon: NSImage?, title: String, message: String) {
        iconView.image = icon
        titleLabel.stringValue = title
        messageLabel.stringValue = message
    }
}

struct ImageFileMetadata {
    var pixelWidth: Int?
    var pixelHeight: Int?
    var profileName: String?
    var cameraMake: String?
    var cameraModel: String?
    var captureDate: String?
    var lensModel: String?
    var gpsSummary: String?
}

private final class ImageInspectorView: NSView {
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let imageWell = NSView()
    private let imageView = NSImageView()
    private let dimensionsLabel = NSTextField(labelWithString: "")
    private let profileLabel = NSTextField(labelWithString: "")
    private let cameraLabel = NSTextField(labelWithString: "")
    private let dateLabel = NSTextField(labelWithString: "")
    private let lensLabel = NSTextField(labelWithString: "")
    private let gpsLabel = NSTextField(labelWithString: "")
    private var displayedImage: NSImage?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    func configure(item: FileItem, image: NSImage, metadata: ImageFileMetadata) {
        iconView.image = FileIconCache.shared.icon(for: item)
        nameLabel.stringValue = item.name

        let width = metadata.pixelWidth ?? Int(image.size.width)
        let height = metadata.pixelHeight ?? Int(image.size.height)
        let dimension = width > 0 && height > 0 ? "\(width)×\(height)" : nil
        let dimensionSpaced = width > 0 && height > 0 ? "\(width) × \(height)" : "—"
        let ext = URL(fileURLWithPath: item.name).pathExtension.uppercased()
        let typeLabel = ext.isEmpty ? item.kind : ext
        let sizeLabel = item.formattedSize == "--" ? nil : item.formattedSize
        detailLabel.stringValue = [dimension, sizeLabel, typeLabel].compactMap { $0 }.joined(separator: "  ·  ")

        dimensionsLabel.stringValue = "Dimensions:  \(dimensionSpaced)"
        let profile = metadata.profileName?.trimmingCharacters(in: .whitespacesAndNewlines)
        profileLabel.stringValue = "Color profile:  \((profile?.isEmpty == false) ? profile! : "—")"

        let cameraParts = [metadata.cameraMake, metadata.cameraModel]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        cameraLabel.stringValue = "Camera:  \(cameraParts.isEmpty ? "—" : cameraParts.joined(separator: " "))"
        cameraLabel.isHidden = cameraParts.isEmpty

        let date = metadata.captureDate?.trimmingCharacters(in: .whitespacesAndNewlines)
        dateLabel.stringValue = "Captured:  \((date?.isEmpty == false) ? date! : "—")"
        dateLabel.isHidden = date?.isEmpty != false

        let lens = metadata.lensModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        lensLabel.stringValue = "Lens:  \((lens?.isEmpty == false) ? lens! : "—")"
        lensLabel.isHidden = lens?.isEmpty != false

        let gps = metadata.gpsSummary?.trimmingCharacters(in: .whitespacesAndNewlines)
        gpsLabel.stringValue = "GPS:  \((gps?.isEmpty == false) ? gps! : "—")"
        gpsLabel.isHidden = gps?.isEmpty != false

        displayedImage = image
        imageView.image = image
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let image = displayedImage, image.size.width > 0, image.size.height > 0 else { return }
        let available = imageWell.bounds.insetBy(dx: 4, dy: 4)
        guard available.width > 1, available.height > 1 else { return }
        let scale = min(available.width / image.size.width, available.height / image.size.height, 1)
        let size = NSSize(width: max(1, floor(image.size.width * scale)), height: max(1, floor(image.size.height * scale)))
        imageView.frame = NSRect(
            x: imageWell.bounds.midX - size.width / 2,
            y: imageWell.bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    private func setup() {
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.backgroundColor = .clear

        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.backgroundColor = .clear

        imageWell.translatesAutoresizingMaskIntoConstraints = false
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 10
        imageView.layer?.masksToBounds = true
        imageWell.addSubview(imageView)

        dimensionsLabel.translatesAutoresizingMaskIntoConstraints = false
        dimensionsLabel.font = .systemFont(ofSize: 12)
        dimensionsLabel.textColor = .secondaryLabelColor
        dimensionsLabel.backgroundColor = .clear

        profileLabel.translatesAutoresizingMaskIntoConstraints = false
        profileLabel.font = .systemFont(ofSize: 12)
        profileLabel.textColor = .secondaryLabelColor
        profileLabel.backgroundColor = .clear

        for label in [cameraLabel, dateLabel, lensLabel, gpsLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            label.backgroundColor = .clear
            label.lineBreakMode = .byTruncatingMiddle
        }

        addSubview(iconView)
        addSubview(nameLabel)
        addSubview(detailLabel)
        addSubview(imageWell)
        addSubview(dimensionsLabel)
        addSubview(profileLabel)
        addSubview(cameraLabel)
        addSubview(dateLabel)
        addSubview(lensLabel)
        addSubview(gpsLabel)

        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            iconView.widthAnchor.constraint(equalToConstant: 32),
            iconView.heightAnchor.constraint(equalToConstant: 32),

            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            nameLabel.topAnchor.constraint(equalTo: iconView.topAnchor, constant: -1),

            detailLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            detailLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),

            imageWell.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 16),
            imageWell.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            imageWell.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            imageWell.bottomAnchor.constraint(equalTo: dimensionsLabel.topAnchor, constant: -14),

            dimensionsLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            dimensionsLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            dimensionsLabel.bottomAnchor.constraint(equalTo: profileLabel.topAnchor, constant: -3),

            profileLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            profileLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            profileLabel.bottomAnchor.constraint(equalTo: cameraLabel.topAnchor, constant: -3),

            cameraLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            cameraLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            cameraLabel.bottomAnchor.constraint(equalTo: dateLabel.topAnchor, constant: -3),

            dateLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            dateLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            dateLabel.bottomAnchor.constraint(equalTo: lensLabel.topAnchor, constant: -3),

            lensLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            lensLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            lensLabel.bottomAnchor.constraint(equalTo: gpsLabel.topAnchor, constant: -3),

            gpsLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            gpsLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            gpsLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16)
        ])
    }
}

/// Quick Look does not make this window key, so the first click on a slider would otherwise be discarded.
private enum PreviewFirstMouse {
    static let enable: Void = {
        let block: @convention(block) (AnyObject, NSEvent?) -> Bool = { _, _ in true }
        let implementation = imp_implementationWithBlock(block)
        let types = "c@:@"
        for control in [NSView.self, NSControl.self, NSSlider.self, NSButton.self, NSPopUpButton.self, NSSegmentedControl.self] {
            if class_addMethod(control, #selector(NSView.acceptsFirstMouse(for:)), implementation, types) {
                continue
            }
            var count: UInt32 = 0
            guard let methods = class_copyMethodList(control, &count) else { continue }
            defer { free(methods) }
            for index in 0..<Int(count) where method_getName(methods[index]) == #selector(NSView.acceptsFirstMouse(for:)) {
                method_setImplementation(methods[index], implementation)
            }
        }
    }()
}

/// Quick Look’s remote host composites NSImageView contents, but not NSTextView / drawRect text.
/// Source is therefore rasterized into a bitmap and shown as an image.
private final class SourceCanvasView: NSImageView {
    private(set) var attributedText: NSAttributedString?
    private var fillColor: NSColor = PreviewTheme.sourceEditorBackground
    private let gutterWidth: CGFloat = 44
    private let textInset = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        imageScaling = .scaleNone
        imageAlignment = .alignTopLeft
        animates = false
    }

    required init?(coder: NSCoder) { fatalError() }

    var backgroundColor: NSColor {
        get { fillColor }
        set { fillColor = newValue }
    }

    func display(_ text: NSAttributedString, width: CGFloat) {
        attributedText = text
        let pixelWidth = max(width, 1)
        let usable = max(pixelWidth - gutterWidth - textInset.left - textInset.right, 40)
        let measure = text.boundingRect(
            with: CGSize(width: usable, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let height = max(ceil(measure.height) + textInset.top + textInset.bottom, 1)
        let size = NSSize(width: pixelWidth, height: height)
        let fill = fillColor
        let gutter = gutterWidth
        let inset = textInset

        let image = NSImage(size: size, flipped: true) { _ in
            fill.setFill()
            NSRect(origin: .zero, size: size).fill()

            PreviewTheme.sourceGutterBackground.setFill()
            NSRect(x: 0, y: 0, width: gutter, height: size.height).fill()
            NSColor.separatorColor.withAlphaComponent(0.45).setStroke()
            let hairline = NSBezierPath()
            hairline.move(to: NSPoint(x: gutter - 0.5, y: 0))
            hairline.line(to: NSPoint(x: gutter - 0.5, y: size.height))
            hairline.lineWidth = 1
            hairline.stroke()

            let textRect = NSRect(
                x: gutter + inset.left,
                y: inset.top,
                width: usable,
                height: max(size.height - inset.top - inset.bottom, 1)
            )
            text.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])

            let numberAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor(srgbRed: 0.55, green: 0.57, blue: 0.60, alpha: 1)
            ]
            let lines = (text.string as NSString).components(separatedBy: "\n")
            let lineHeight = PreviewTheme.sourceEditorFont.boundingRectForFont.height + 1
            for (index, _) in lines.enumerated() {
                let label = "\(index + 1)" as NSString
                let labelSize = label.size(withAttributes: numberAttrs)
                let point = NSPoint(
                    x: gutter - labelSize.width - 10,
                    y: inset.top + CGFloat(index) * lineHeight
                )
                label.draw(at: point, withAttributes: numberAttrs)
            }
            return true
        }

        self.image = image
        setFrameSize(size)
    }
}

/// Quick Look’s own video controls are a nested remote view and do not receive clicks.
/// A normal player view keeps the scrubber, volume, and playback buttons in this process.
private final class PreviewPlayerView: AVPlayerView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        controlsStyle = .inline
        videoGravity = .resizeAspect
        showsFullScreenToggleButton = true
        updatesNowPlayingInfoCenter = false
        allowsVideoFrameAnalysis = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Quick Look composites image views, but not a live video layer. Frames are
/// copied out of the player and shown as images so playback stays visible.
private final class PreviewVideoPlayerView: NSView {
    private let imageView = NSImageView()
    private let playButton = NSButton()
    private let slider = NSSlider()
    private let volumeSlider = NSSlider()
    private let timeLabel = NSTextField(labelWithString: "0:00 / 0:00")
    private let controls = NSView()
    private let imageContext = CIContext(options: [.cacheIntermediates: false])

    private var player: AVPlayer?
    private var videoOutput: AVPlayerItemVideoOutput?
    private var statusObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    private var frameTimer: Timer?
    private var endObserver: NSObjectProtocol?
    private var onFailure: ((Bool) -> Void)?
    private var isScrubbing = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.translatesAutoresizingMaskIntoConstraints = false

        controls.translatesAutoresizingMaskIntoConstraints = false
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.bezelStyle = .rounded
        playButton.isBordered = false
        playButton.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: "Pause")
        playButton.target = self
        playButton.action = #selector(togglePlayback)
        playButton.setAccessibilityLabel("Pause")

        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.minValue = 0
        slider.maxValue = 1
        slider.target = self
        slider.action = #selector(scrubberChanged)
        slider.isContinuous = true

        volumeSlider.translatesAutoresizingMaskIntoConstraints = false
        volumeSlider.minValue = 0
        volumeSlider.maxValue = 1
        volumeSlider.doubleValue = 1
        volumeSlider.isContinuous = true
        volumeSlider.target = self
        volumeSlider.action = #selector(volumeChanged)
        volumeSlider.setAccessibilityLabel("Volume")

        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        timeLabel.textColor = .secondaryLabelColor
        timeLabel.alignment = .right

        addSubview(imageView)
        addSubview(controls)
        controls.addSubview(playButton)
        controls.addSubview(slider)
        controls.addSubview(timeLabel)
        controls.addSubview(volumeSlider)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            imageView.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -8),

            controls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            controls.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            controls.heightAnchor.constraint(equalToConstant: 28),

            playButton.leadingAnchor.constraint(equalTo: controls.leadingAnchor),
            playButton.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 28),
            playButton.heightAnchor.constraint(equalToConstant: 24),

            volumeSlider.trailingAnchor.constraint(equalTo: controls.trailingAnchor),
            volumeSlider.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            volumeSlider.widthAnchor.constraint(equalToConstant: 64),

            timeLabel.trailingAnchor.constraint(equalTo: volumeSlider.leadingAnchor, constant: -8),
            timeLabel.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            timeLabel.widthAnchor.constraint(equalToConstant: 92),

            slider.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: 8),
            slider.trailingAnchor.constraint(equalTo: timeLabel.leadingAnchor, constant: -8),
            slider.centerYAnchor.constraint(equalTo: controls.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func load(url: URL, onFailure: @escaping (Bool) -> Void) {
        stop()
        self.onFailure = onFailure
        let item = AVPlayerItem(url: url)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        videoOutput = output

        let player = AVPlayer(playerItem: item)
        player.preventsDisplaySleepDuringVideoPlayback = true
        self.player = player

        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if item.status == .failed {
                    self.onFailure?(true)
                } else if item.status == .readyToPlay {
                    self.updateTimeLabel()
                    self.captureFrame()
                }
            }
        }

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in
            self?.updateTimeLabel()
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.updatePlayButton(isPlaying: false)
            self?.updateTimeLabel()
            self?.captureFrame()
        }

        player.volume = Float(volumeSlider.doubleValue)
        player.play()
        updatePlayButton(isPlaying: true)
        startFrameTimer()
    }

    func stop() {
        frameTimer?.invalidate()
        frameTimer = nil
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        statusObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        player?.pause()
        player = nil
        videoOutput = nil
        imageView.image = nil
        onFailure = nil
        isScrubbing = false
        slider.doubleValue = 0
        timeLabel.stringValue = "0:00 / 0:00"
        updatePlayButton(isPlaying: false)
    }

    private func startFrameTimer() {
        frameTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.captureFrame()
            if let player = self.player {
                self.updatePlayButton(isPlaying: player.rate > 0)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
    }

    private func captureFrame() {
        guard let player, let output = videoOutput else { return }
        let time = player.currentTime()
        let needsFrame = imageView.image == nil || player.rate == 0 || output.hasNewPixelBuffer(forItemTime: time)
        guard needsFrame,
              let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
        let ciImage = CIImage(cvPixelBuffer: buffer)
        guard let cgImage = imageContext.createCGImage(ciImage, from: ciImage.extent) else { return }
        imageView.image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private func updateTimeLabel() {
        guard let player, let item = player.currentItem else { return }
        let current = player.currentTime().seconds
        let duration = item.duration.seconds
        if !isScrubbing, duration.isFinite, duration > 0, current.isFinite {
            slider.doubleValue = min(max(current / duration, 0), 1)
        }
        timeLabel.stringValue = "\(formatTime(current)) / \(formatTime(duration))"
        updatePlayButton(isPlaying: player.rate > 0)
        if duration.isFinite, duration > 0, current.isFinite, current >= duration - 0.05, player.rate == 0 {
            updatePlayButton(isPlaying: false)
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func updatePlayButton(isPlaying: Bool) {
        let symbol = isPlaying ? "pause.fill" : "play.fill"
        playButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: isPlaying ? "Pause" : "Play")
        playButton.setAccessibilityLabel(isPlaying ? "Pause" : "Play")
    }

    @objc private func volumeChanged() {
        player?.volume = Float(volumeSlider.doubleValue)
    }

    @objc private func togglePlayback() {
        guard let player else { return }
        if player.rate > 0 {
            player.pause()
            updatePlayButton(isPlaying: false)
        } else {
            if let item = player.currentItem,
               item.duration.seconds.isFinite,
               player.currentTime().seconds >= item.duration.seconds - 0.05 {
                player.seek(to: .zero)
            }
            player.play()
            updatePlayButton(isPlaying: true)
        }
    }

    @objc private func scrubberChanged() {
        guard let player, let item = player.currentItem else { return }
        let duration = item.duration.seconds
        guard duration.isFinite, duration > 0 else { return }
        isScrubbing = true
        let target = CMTime(seconds: slider.doubleValue * duration, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                self?.isScrubbing = false
                self?.captureFrame()
                self?.updateTimeLabel()
            }
        }
    }
}

/// TextKit 2 plus a layer-backed ancestor draws the background and skips glyphs,
/// which leaves line numbers with an empty source pane. Opt into TextKit 1 and
/// draw the glyphs directly.
private final class PreviewTextView: NSTextView {
    convenience init() {
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        manager.allowsNonContiguousLayout = false
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: NSSize(width: 320, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.heightTracksTextView = false
        manager.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        usesAdaptiveColorMappingForDarkAppearance = false
        layoutManager?.allowsNonContiguousLayout = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { false }

    private(set) var lastDrawGlyphCount = 0
    private(set) var drawPasses = 0

    func resetCompositeState() {
        lastDrawGlyphCount = 0
        drawPasses = 0
    }

    func needsBitmapFallback(for text: NSAttributedString) -> Bool {
        guard let manager = layoutManager, let container = textContainer else { return text.length > 0 }
        manager.ensureLayout(for: container)
        if text.length > 0, manager.numberOfGlyphs == 0 { return true }
        if drawPasses > 0, text.length > 0, lastDrawGlyphCount == 0 { return true }
        return false
    }

    override func draw(_ dirtyRect: NSRect) {
        if drawsBackground {
            backgroundColor.set()
            dirtyRect.fill()
        }
        guard let layoutManager, let textContainer else { return }
        layoutManager.ensureLayout(for: textContainer)
        let origin = textContainerOrigin
        let containerRect = dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -2, dy: -2)
        let glyphRange = layoutManager.glyphRange(forBoundingRect: containerRect, in: textContainer)
        lastDrawGlyphCount = glyphRange.length
        drawPasses += 1
        super.draw(dirtyRect)
    }
}

private final class SideBySideDiffView: NSView {
    private let leftHeader = NSTextField(labelWithString: "")
    private let rightHeader = NSTextField(labelWithString: "")
    private let separator = NSBox()
    private let leftScroll = NSScrollView()
    private let rightScroll = NSScrollView()
    private let leftText = NSTextView()
    private let rightText = NSTextView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError() }

    func showLoading(leftTitle: String, rightTitle: String) {
        leftHeader.stringValue = leftTitle
        rightHeader.stringValue = rightTitle
        leftText.string = "Loading…"
        rightText.string = "Loading…"
    }

    func display(rows: [TextDiffEngine.Row], leftTitle: String, rightTitle: String) {
        leftHeader.stringValue = leftTitle
        rightHeader.stringValue = rightTitle

        let font = PreviewTheme.sourceEditorFont
        let left = NSMutableAttributedString()
        let right = NSMutableAttributedString()

        for row in rows {
            let leftLine = row.left ?? ""
            let rightLine = row.right ?? ""
            let (leftColor, rightColor) = colors(for: row.kind)
            left.append(NSAttributedString(string: leftLine + "\n", attributes: [.font: font, .foregroundColor: leftColor]))
            right.append(NSAttributedString(string: rightLine + "\n", attributes: [.font: font, .foregroundColor: rightColor]))
        }

        leftText.textStorage?.setAttributedString(left)
        rightText.textStorage?.setAttributedString(right)
        leftScroll.contentView.scroll(to: .zero)
        rightScroll.contentView.scroll(to: .zero)
    }

    private func colors(for kind: TextDiffEngine.Row.Kind) -> (NSColor, NSColor) {
        switch kind {
        case .same:
            return (.labelColor, .labelColor)
        case .leftOnly:
            return (NSColor.systemRed, .tertiaryLabelColor)
        case .rightOnly:
            return (.tertiaryLabelColor, NSColor.systemGreen)
        case .changed:
            return (NSColor.systemOrange, NSColor.systemTeal)
        }
    }

    private func setup() {
        wantsLayer = true
        PreviewTheme.applyInspectBackground(to: self)
        leftHeader.font = .systemFont(ofSize: 11, weight: .semibold)
        rightHeader.font = .systemFont(ofSize: 11, weight: .semibold)
        leftHeader.lineBreakMode = .byTruncatingMiddle
        rightHeader.lineBreakMode = .byTruncatingMiddle

        for (header, scroll, text) in [(leftHeader, leftScroll, leftText), (rightHeader, rightScroll, rightText)] {
            header.translatesAutoresizingMaskIntoConstraints = false
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
            scroll.drawsBackground = true
            scroll.backgroundColor = PreviewTheme.sourceEditorBackground
            text.isEditable = false
            text.isSelectable = true
            text.isRichText = true
            text.font = PreviewTheme.sourceEditorFont
            text.backgroundColor = PreviewTheme.sourceEditorBackground
            text.isVerticallyResizable = true
            text.isHorizontallyResizable = true
            text.textContainer?.widthTracksTextView = false
            text.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            scroll.documentView = text
            addSubview(header)
            addSubview(scroll)
        }

        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        NSLayoutConstraint.activate([
            leftHeader.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            leftHeader.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            leftHeader.trailingAnchor.constraint(equalTo: separator.leadingAnchor, constant: -6),

            rightHeader.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            rightHeader.leadingAnchor.constraint(equalTo: separator.trailingAnchor, constant: 6),
            rightHeader.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),

            separator.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.centerXAnchor.constraint(equalTo: centerXAnchor),
            separator.widthAnchor.constraint(equalToConstant: 1),

            leftScroll.topAnchor.constraint(equalTo: leftHeader.bottomAnchor, constant: 4),
            leftScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            leftScroll.trailingAnchor.constraint(equalTo: separator.leadingAnchor),
            leftScroll.bottomAnchor.constraint(equalTo: bottomAnchor),

            rightScroll.topAnchor.constraint(equalTo: rightHeader.bottomAnchor, constant: 4),
            rightScroll.leadingAnchor.constraint(equalTo: separator.trailingAnchor),
            rightScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            rightScroll.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
}

/// Renders PDF pages to bitmaps. Quick Look’s remote host shows those images,
/// while a live PDFView page layer stays blank.
private enum PDFPageRasterizer {
    static func image(for page: PDFPage, width: CGFloat, scale: CGFloat) -> NSImage {
        let box = page.bounds(for: .cropBox)
        let rotated = page.rotation == 90 || page.rotation == 270
        let upright = rotated ? NSSize(width: box.height, height: box.width) : box.size
        let pageWidth = max(width, 1)
        let pageHeight = max(pageWidth * upright.height / max(upright.width, 1), 1)
        let size = NSSize(width: pageWidth, height: pageHeight)
        let pixel = NSSize(width: size.width * max(scale, 1), height: size.height * max(scale, 1))
        let image = page.thumbnail(of: pixel, for: .cropBox)
        image.size = size
        return image
    }

    static func pageSize(for page: PDFPage, width: CGFloat) -> NSSize {
        let box = page.bounds(for: .cropBox)
        let rotated = page.rotation == 90 || page.rotation == 270
        let upright = rotated ? NSSize(width: box.height, height: box.width) : box.size
        let pageWidth = max(width, 1)
        return NSSize(width: pageWidth, height: max(pageWidth * upright.height / max(upright.width, 1), 1))
    }
}

private final class PDFPageStackView: NSView {
    private var document: PDFDocument?
    private var pageViews: [NSImageView] = []
    private var laidOutWidth: CGFloat = 0
    private var renderToken = UUID()
    private let inset: CGFloat = 16
    private let gap: CGFloat = 14

    override var isFlipped: Bool { true }

    var hasDocument: Bool { document != nil }

    func show(document: PDFDocument, width: CGFloat) {
        self.document = document
        pageViews.forEach { $0.image = nil }
        rebuild(width: width, render: true)
    }

    func clear() {
        renderToken = UUID()
        document = nil
        pageViews.forEach { $0.removeFromSuperview() }
        pageViews.removeAll()
        laidOutWidth = 0
        frame = .zero
    }

    func relayout(width: CGFloat) {
        guard document != nil else { return }
        let nextWidth = max(width, 1)
        if abs(nextWidth - laidOutWidth) > 1 || pageViews.isEmpty {
            rebuild(width: nextWidth, render: abs(nextWidth - laidOutWidth) > 8 || pageViews.contains(where: { $0.image == nil }))
        }
    }

    func scrollToPage(_ index: Int, in scrollView: NSScrollView?) {
        guard pageViews.indices.contains(index), let scrollView else { return }
        let frame = pageViews[index].frame
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(frame.minY - gap, 0)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func rebuild(width: CGFloat, render: Bool) {
        guard let document else { return }
        let contentWidth = max(width, 1)
        let pageWidth = max(contentWidth - inset * 2, 40)
        if pageViews.count != document.pageCount {
            pageViews.forEach { $0.removeFromSuperview() }
            pageViews = (0..<document.pageCount).map { _ in
                let imageView = NSImageView()
                imageView.imageScaling = .scaleProportionallyUpOrDown
                imageView.imageAlignment = .alignCenter
                imageView.wantsLayer = true
                imageView.layer?.backgroundColor = NSColor.white.cgColor
                addSubview(imageView)
                return imageView
            }
        }

        var y = inset
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let size = PDFPageRasterizer.pageSize(for: page, width: pageWidth)
            pageViews[index].frame = NSRect(x: inset, y: y, width: size.width, height: size.height)
            y += size.height + gap
        }
        frame = NSRect(x: 0, y: 0, width: contentWidth, height: max(y - gap + inset, 1))
        laidOutWidth = contentWidth
        if render {
            renderPages(width: pageWidth)
        }
    }

    private func renderPages(width: CGFloat) {
        guard let document else { return }
        let token = UUID()
        renderToken = token
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        renderPage(0, document: document, width: width, scale: scale, token: token)
    }

    private func renderPage(_ index: Int, document: PDFDocument, width: CGFloat, scale: CGFloat, token: UUID) {
        guard renderToken == token, self.document === document else { return }
        guard index < document.pageCount, pageViews.indices.contains(index), let page = document.page(at: index) else { return }
        pageViews[index].image = PDFPageRasterizer.image(for: page, width: width, scale: scale)
        let next = index + 1
        if next < document.pageCount {
            DispatchQueue.main.async { [weak self] in
                self?.renderPage(next, document: document, width: width, scale: scale, token: token)
            }
        }
    }
}

private final class PDFThumbnailStripView: NSView {
    var onSelectPage: ((Int) -> Void)?
    private var document: PDFDocument?
    private var buttons: [NSButton] = []
    private let thumbSize = NSSize(width: 56, height: 72)

    override var isFlipped: Bool { true }

    func show(document: PDFDocument) {
        self.document = document
        buttons.forEach { $0.removeFromSuperview() }
        let scale = window?.backingScaleFactor ?? 2
        buttons = (0..<document.pageCount).map { index in
            let button = NSButton(frame: .zero)
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.tag = index
            button.target = self
            button.action = #selector(thumbnailClicked(_:))
            button.setAccessibilityLabel("Page \(index + 1)")
            if let page = document.page(at: index) {
                button.image = PDFPageRasterizer.image(for: page, width: thumbSize.width, scale: scale)
            }
            addSubview(button)
            return button
        }
        layoutStrip(height: 88)
    }

    func clear() {
        document = nil
        buttons.forEach { $0.removeFromSuperview() }
        buttons.removeAll()
        frame = .zero
    }

    func layoutStrip(height: CGFloat) {
        let stripHeight = max(height, 1)
        var x: CGFloat = 10
        for button in buttons {
            let y = max((stripHeight - thumbSize.height) / 2, 4)
            button.frame = NSRect(x: x, y: y, width: thumbSize.width, height: thumbSize.height)
            x += thumbSize.width + 8
        }
        frame = NSRect(x: 0, y: 0, width: max(x + 2, 1), height: stripHeight)
    }

    @objc private func thumbnailClicked(_ sender: NSButton) {
        onSelectPage?(sender.tag)
    }
}

