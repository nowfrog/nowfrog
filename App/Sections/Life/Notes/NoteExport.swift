import SwiftUI
import UIKit
import NowfrogCore

/// Sharing a note: as plain text, as a PDF (pictures included) or as its Markdown file.
@MainActor
enum NoteExport {
    enum Kind { case text, pdf, markdown }

    static func share(_ kind: Kind, note: Note, document: NoteDocument, format: NoteTextFormat, markdownFile: URL?) {
        var items: [Any] = []
        switch kind {
        case .text:
            items = [document.plainText]
        case .pdf:
            guard let url = pdf(document, title: note.displayTitle, format: format) else { return }
            items = [url]
        case .markdown:
            guard let markdownFile else { return }
            items = [markdownFile]
        }
        present(items)
    }

    static func present(_ items: [Any]) {
        guard let top = MusicShare.topViewController() else { return }
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = top.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
        sheet.popoverPresentationController?.permittedArrowDirections = []
        top.present(sheet, animated: true)
    }

    /// A4 pages laid out by a text view's print formatter (it draws the pictures too).
    static func pdf(_ document: NoteDocument, title: String, format: NoteTextFormat) -> URL? {
        let page = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)
        let margin: CGFloat = 48
        format.width = page.width - 2 * margin
        let rendered = format.render(document)
        let text = NSMutableAttributedString(attributedString: rendered.text)
        // Printed on white: dynamic colours resolved for light mode.
        let light = UITraitCollection(userInterfaceStyle: .light)
        text.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: text.length)) { v, r, _ in
            if let c = v as? UIColor { text.addAttribute(.foregroundColor, value: c.resolvedColor(with: light), range: r) }
        }
        let view = UITextView(frame: CGRect(x: 0, y: 0, width: page.width - 2 * margin, height: page.height))
        view.attributedText = text
        view.backgroundColor = .white
        view.overrideUserInterfaceStyle = .light
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(view.viewPrintFormatter(), startingAtPageAt: 0)
        renderer.setValue(NSValue(cgRect: page), forKey: "paperRect")
        renderer.setValue(NSValue(cgRect: page.insetBy(dx: margin, dy: margin)), forKey: "printableRect")
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, page, [kCGPDFContextTitle as String: title])
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        for i in 0..<renderer.numberOfPages {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: i, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        let name = VoiceMemoNaming.sanitize(title)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).pdf")
        do {
            try (data as Data).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
