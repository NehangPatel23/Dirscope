import AppKit

final class FolderNameCellView: NSTableCellView {
    private let disclosureView = NSImageView()
    private let fileIconView = NSImageView()
    private let nameField = NSTextField(labelWithString: "")
    private let gitBadge = NSTextField(labelWithString: "")
    private var indentConstraint: NSLayoutConstraint?
    private var nameTrailingConstraint: NSLayoutConstraint?
    private var isFolderRow = false

    private var disclosureHitRect: NSRect {
        disclosureView.frame.insetBy(dx: -4, dy: -4)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    func configure(
        item: FileItem,
        depth: Int,
        isExpanded: Bool,
        textSize: PreviewTextSize,
        gitStatus: GitEntryStatus? = nil
    ) {
        if item.isLoadMoreRow {
            indentConstraint?.constant = PreviewTheme.treeIndent(for: depth) + 4
            disclosureView.alphaValue = 0
            disclosureView.image = nil
            nameField.font = PreviewTheme.bodyFont(size: textSize)
            nameField.textColor = .linkColor
            nameField.stringValue = item.name
            fileIconView.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
            fileIconView.contentTintColor = .linkColor
            gitBadge.isHidden = true
            applyAccessibility(item: item, isExpanded: false, gitStatus: nil)
            return
        }

        isFolderRow = item.isContainer
        indentConstraint?.constant = PreviewTheme.treeIndent(for: depth) + 4

        if item.isContainer {
            disclosureView.alphaValue = 1
            let symbol = isExpanded ? "chevron.down" : "chevron.right"
            disclosureView.image = NSImage(
                systemSymbolName: symbol,
                accessibilityDescription: isExpanded ? "Expanded" : "Collapsed"
            )
            disclosureView.contentTintColor = .secondaryLabelColor

            let attrs: [NSAttributedString.Key: Any] = [
                .font: PreviewTheme.bodyFont(size: textSize),
                .foregroundColor: NSColor.labelColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ]
            nameField.attributedStringValue = NSAttributedString(string: item.name, attributes: attrs)
        } else {
            disclosureView.alphaValue = 0
            disclosureView.image = nil
            nameField.font = PreviewTheme.bodyFont(size: textSize)
            nameField.textColor = depth > 0 ? .secondaryLabelColor : .labelColor
            nameField.stringValue = item.name
        }

        fileIconView.image = FileIconCache.shared.icon(for: item)
        applyGitBadge(gitStatus)
        applyAccessibility(item: item, isExpanded: isExpanded, gitStatus: gitStatus)
        window?.invalidateCursorRects(for: self)
    }

    private func applyAccessibility(item: FileItem, isExpanded: Bool, gitStatus: GitEntryStatus?) {
        if item.isLoadMoreRow {
            setAccessibilityLabel("Load more items")
            setAccessibilityRole(.button)
            disclosureView.setAccessibilityHidden(true)
            gitBadge.setAccessibilityHidden(true)
            return
        }

        var label = item.name
        if item.isContainer {
            label += ", folder"
        }
        if let gitStatus {
            label += ", git status \(gitStatus.badgeLetter)"
        }
        setAccessibilityLabel(label)
        setAccessibilityRole(.row)
        setAccessibilityHelp(item.isContainer ? "Double-click to open" : "Click to preview")

        if item.isContainer, disclosureView.alphaValue > 0 {
            disclosureView.setAccessibilityHidden(false)
            disclosureView.setAccessibilityRole(.disclosureTriangle)
            disclosureView.setAccessibilityExpanded(isExpanded)
            disclosureView.setAccessibilityLabel(isExpanded ? "Expanded" : "Collapsed")
        } else {
            disclosureView.setAccessibilityHidden(true)
        }

        fileIconView.setAccessibilityHidden(true)
        nameField.setAccessibilityHidden(true)

        if let gitStatus {
            gitBadge.setAccessibilityHidden(false)
            gitBadge.setAccessibilityLabel("Git status \(gitStatus.badgeLetter)")
            gitBadge.setAccessibilityRole(.staticText)
        } else {
            gitBadge.setAccessibilityHidden(true)
        }
    }

    private func applyGitBadge(_ status: GitEntryStatus?) {
        guard let status else {
            gitBadge.isHidden = true
            nameTrailingConstraint?.constant = -4
            return
        }
        gitBadge.isHidden = false
        gitBadge.stringValue = status.badgeLetter
        gitBadge.textColor = GitStatusBadgeColors.foreground(for: status)
        gitBadge.backgroundColor = GitStatusBadgeColors.background(for: status)
        nameTrailingConstraint?.constant = -22
    }

    func containsDisclosure(atWindowPoint windowPoint: NSPoint) -> Bool {
        guard isFolderRow, disclosureView.alphaValue > 0 else { return false }
        let localPoint = convert(windowPoint, from: nil)
        return disclosureHitRect.contains(localPoint)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard isFolderRow, disclosureView.alphaValue > 0 else { return }
        addCursorRect(disclosureHitRect, cursor: .pointingHand)
    }

    override func cursorUpdate(with event: NSEvent) {
        if containsDisclosure(atWindowPoint: event.locationInWindow) {
            NSCursor.pointingHand.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    private func setup() {
        disclosureView.translatesAutoresizingMaskIntoConstraints = false
        disclosureView.imageScaling = .scaleProportionallyDown

        fileIconView.translatesAutoresizingMaskIntoConstraints = false
        fileIconView.imageScaling = .scaleProportionallyUpOrDown

        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.isSelectable = false

        gitBadge.translatesAutoresizingMaskIntoConstraints = false
        gitBadge.font = .systemFont(ofSize: 9, weight: .semibold)
        gitBadge.alignment = .center
        gitBadge.wantsLayer = true
        gitBadge.layer?.cornerRadius = 3
        gitBadge.layer?.masksToBounds = true
        gitBadge.isHidden = true

        addSubview(disclosureView)
        addSubview(fileIconView)
        addSubview(nameField)
        addSubview(gitBadge)

        imageView = fileIconView
        textField = nameField

        indentConstraint = disclosureView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4)

        NSLayoutConstraint.activate([
            indentConstraint!,
            disclosureView.centerYAnchor.constraint(equalTo: centerYAnchor),
            disclosureView.widthAnchor.constraint(equalToConstant: 14),
            disclosureView.heightAnchor.constraint(equalToConstant: 14),

            fileIconView.leadingAnchor.constraint(equalTo: disclosureView.trailingAnchor, constant: 4),
            fileIconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            fileIconView.widthAnchor.constraint(equalToConstant: 16),
            fileIconView.heightAnchor.constraint(equalToConstant: 16),

            nameField.leadingAnchor.constraint(equalTo: fileIconView.trailingAnchor, constant: 8),
            nameField.centerYAnchor.constraint(equalTo: centerYAnchor),

            gitBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            gitBadge.centerYAnchor.constraint(equalTo: centerYAnchor),
            gitBadge.widthAnchor.constraint(equalToConstant: 14),
            gitBadge.heightAnchor.constraint(equalToConstant: 14)
        ])
        nameTrailingConstraint = nameField.trailingAnchor.constraint(equalTo: gitBadge.leadingAnchor, constant: -4)
        nameTrailingConstraint?.isActive = true
    }
}

enum GitStatusBadgeColors {
    static func foreground(for status: GitEntryStatus) -> NSColor {
        switch status {
        case .added, .copied: return .white
        case .untracked: return .secondaryLabelColor
        default: return .white
        }
    }

    static func background(for status: GitEntryStatus) -> NSColor {
        switch status {
        case .modified: return NSColor.systemOrange
        case .added, .copied: return NSColor.systemGreen
        case .deleted: return NSColor.systemRed
        case .untracked: return NSColor.quaternaryLabelColor
        case .renamed: return NSColor.systemBlue
        case .conflicted: return NSColor.systemPink
        }
    }
}
