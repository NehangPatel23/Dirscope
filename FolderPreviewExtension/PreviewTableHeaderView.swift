import AppKit

/// Column titles live outside the table scroll view. On current macOS, rows paint
/// into an in-scroll `NSTableHeaderView` after scrolling when the list does not
/// fill the preview height.
final class PreviewDetachedColumnHeaderView: NSView {
    weak var tableView: NSTableView?
    var columnMenuProvider: (() -> NSMenu?)?
    var onSortColumn: ((PreviewColumn) -> Void)?

    private var titleLabels: [NSTextField] = []
    private var resizeColumnIndex: Int?
    private var resizeStartX: CGFloat = 0
    private var resizeStartWidth: CGFloat = 0

    override var wantsUpdateLayer: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override func draw(_ dirtyRect: NSRect) {
        PreviewTheme.chromeBackground.setFill()
        bounds.fill()
        PreviewTheme.hairlineColor.setFill()
        NSRect(x: 0, y: bounds.minY, width: bounds.width, height: 1).fill()
    }

    override func layout() {
        super.layout()
        syncLabels()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        columnMenuProvider?()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard let tableView else { return }
        for index in 0..<tableView.numberOfColumns {
            guard let divider = dividerRect(forColumn: index) else { continue }
            addCursorRect(divider, cursor: .resizeLeftRight)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let index = dividerIndex(at: point), let tableView {
            resizeColumnIndex = index
            resizeStartX = point.x
            resizeStartWidth = tableView.tableColumns[index].width
            return
        }
        if let index = columnIndex(at: point),
           let tableView,
           let column = PreviewColumn(rawValue: tableView.tableColumns[index].identifier.rawValue),
           column != .preview {
            onSortColumn?(column)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let index = resizeColumnIndex, let tableView else {
            super.mouseDragged(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let column = tableView.tableColumns[index]
        column.width = max(column.minWidth, resizeStartWidth + (point.x - resizeStartX))
        tableView.sizeLastColumnToFit()
        syncLabels()
        window?.invalidateCursorRects(for: self)
    }

    override func mouseUp(with event: NSEvent) {
        resizeColumnIndex = nil
        super.mouseUp(with: event)
    }

    func reloadFromTable() {
        syncLabels()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private func syncLabels() {
        guard let tableView else { return }
        while titleLabels.count < tableView.numberOfColumns {
            let label = NSTextField(labelWithString: "")
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.drawsBackground = false
            addSubview(label)
            titleLabels.append(label)
        }
        while titleLabels.count > tableView.numberOfColumns {
            titleLabels.removeLast().removeFromSuperview()
        }

        for (index, column) in tableView.tableColumns.enumerated() {
            let label = titleLabels[index]
            let frame = headerRect(forColumn: index)
            label.frame = frame.insetBy(dx: 6, dy: 5)
            label.alignment = column.headerCell.alignment
            label.isHidden = column.isHidden || frame.width < 8

            var title = column.title
            if column.identifier.rawValue == PreviewSettings.sortColumnID {
                title += PreviewSettings.sortAscending ? " ↑" : " ↓"
            }
            label.stringValue = title
        }
    }

    private func headerRect(forColumn index: Int) -> NSRect {
        guard let tableView else { return .zero }
        let tableRect = tableView.rect(ofColumn: index)
        // Use column x/width only. Converting the full table rect into this
        // sibling view shifts y outside the 28-pt header, so titles vanish.
        return NSRect(x: tableRect.minX, y: 0, width: tableRect.width, height: bounds.height)
    }

    private func columnIndex(at point: NSPoint) -> Int? {
        guard let tableView else { return nil }
        for index in 0..<tableView.numberOfColumns {
            if headerRect(forColumn: index).contains(point) { return index }
        }
        return nil
    }

    private func dividerIndex(at point: NSPoint) -> Int? {
        guard let tableView else { return nil }
        for index in 0..<tableView.numberOfColumns {
            guard let divider = dividerRect(forColumn: index), divider.contains(point) else { continue }
            return index
        }
        return nil
    }

    private func dividerRect(forColumn index: Int) -> NSRect? {
        guard tableView != nil else { return nil }
        let rect = headerRect(forColumn: index)
        return NSRect(x: rect.maxX - 4, y: 0, width: 8, height: bounds.height)
    }
}
