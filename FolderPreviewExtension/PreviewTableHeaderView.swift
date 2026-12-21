import AppKit

final class PreviewTableHeaderView: NSTableHeaderView {
    var columnMenuProvider: (() -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        columnMenuProvider?() ?? super.menu(for: event)
    }

    override var frame: NSRect {
        get { super.frame }
        set {
            var next = newValue
            next.size.height = 28
            super.frame = next
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        PreviewTheme.chromeBackground.setFill()
        bounds.fill()
        super.draw(dirtyRect)
        PreviewTheme.hairlineColor.setFill()
        let y = isFlipped ? bounds.maxY - 1 : bounds.minY
        NSRect(x: 0, y: y, width: bounds.width, height: 1).fill()
    }
}
