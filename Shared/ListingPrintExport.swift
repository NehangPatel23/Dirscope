import AppKit
import PDFKit
import UniformTypeIdentifiers

enum ListingPrintExport {
    static func listingPlainText(items: [FileItem], columns: [PreviewColumn]) -> String {
        let visible = columns.filter { $0 != .preview && $0 != .name }
        let hasExtra = !visible.isEmpty

        var lines: [String] = []
        if hasExtra {
            let header = (["Name"] + visible.map(\.title)).joined(separator: "\t")
            lines.append(header)
        }
        for item in items where !item.isLoadMoreRow {
            if hasExtra {
                var fields = [item.name]
                for column in visible {
                    fields.append(item.value(for: column))
                }
                lines.append(fields.joined(separator: "\t"))
            } else {
                lines.append(item.name)
            }
        }
        return lines.joined(separator: "\n")
    }

    @discardableResult
    static func runPrintOperation(text: String, title: String) -> Bool {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 612, height: 792))
        textView.isEditable = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        textView.string = text

        let printInfo = NSPrintInfo.shared
        printInfo.jobDisposition = .preview

        let operation = NSPrintOperation(view: textView, printInfo: printInfo)
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        operation.printPanel.options.insert(.showsPaperSize)
        operation.run()
        return true
    }

    @discardableResult
    static func exportPDF(text: String, title: String) -> Bool {
        let panel = NSSavePanel()
        panel.title = "Export PDF"
        panel.nameFieldStringValue = "\(title).pdf"
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return false }

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 612, height: 792))
        textView.isEditable = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        textView.string = text

        let printInfo = NSPrintInfo.shared
        printInfo.jobDisposition = .save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url

        let operation = NSPrintOperation(view: textView, printInfo: printInfo)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = true
        let success = operation.run()

        if !success {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
            ]
            let attributed = NSAttributedString(string: text, attributes: attrs)
            let pdfData = NSMutableData()
            var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
            guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
                  let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
                return false
            }
            context.beginPDFPage(nil)
            let layoutManager = NSLayoutManager()
            let textContainer = NSTextContainer(size: mediaBox.size)
            let textStorage = NSTextStorage(attributedString: attributed)
            layoutManager.addTextContainer(textContainer)
            textStorage.addLayoutManager(layoutManager)
            let glyphRange = layoutManager.glyphRange(for: textContainer)
            layoutManager.drawGlyphs(forGlyphRange: glyphRange, at: .zero)
            context.endPDFPage()
            context.closePDF()
            try? pdfData.write(to: url)
            return true
        }
        return success
    }
}