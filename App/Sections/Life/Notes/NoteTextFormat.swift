import UIKit
import NowfrogCore

// The Notes editor shows a `NoteDocument` as an attributed string in a UITextView (TextKit 2) and reads it back.
// SwiftUI's rich-text TextEditor (iOS 26, AttributedString) has character styles only: no inline pictures, no
// tappable checkboxes, no list markers, so the editor is a UITextView wrapper.
//
// Every character carries its paragraph's block (`.noteBlock`, "kind|indent|checked"); list markers ("• ", "1. ",
// the checkbox picture) are flagged `.noteMarker` and never read back as text; bold and italic are flags
// (`.noteBold`, `.noteItalic`) the font is derived from; addresses found in the text are `.link` + `.noteAutoLink`
// (shown, not stored).

extension NSAttributedString.Key {
    static let noteBlock = NSAttributedString.Key("nowfrog.noteBlock")
    static let noteMarker = NSAttributedString.Key("nowfrog.noteMarker")
    static let noteBold = NSAttributedString.Key("nowfrog.noteBold")
    static let noteItalic = NSAttributedString.Key("nowfrog.noteItalic")
    static let noteAttachment = NSAttributedString.Key("nowfrog.noteAttachment")
    static let noteAutoLink = NSAttributedString.Key("nowfrog.noteAutoLink")
}

/// A paragraph's style as stored on its characters.
struct NoteBlockStyle: Equatable {
    var kind: NoteBlockKind
    var indent: Int = 0
    var checked: Bool = false

    var raw: String { "\(kind.rawValue)|\(indent)|\(checked ? 1 : 0)" }

    init(kind: NoteBlockKind, indent: Int = 0, checked: Bool = false) {
        self.kind = kind
        self.indent = indent
        self.checked = checked
    }

    init?(raw: Any?) {
        guard let s = raw as? String else { return nil }
        let p = s.split(separator: "|").map(String.init)
        guard p.count == 3, let k = NoteBlockKind(rawValue: p[0]) else { return nil }
        kind = k
        indent = Int(p[1]) ?? 0
        checked = p[2] == "1"
    }

    init(_ b: NoteBlock) {
        self.init(kind: b.kind, indent: b.indent, checked: b.checked)
    }
}

/// Where a paragraph sits in the text view and how long its marker is.
struct NoteParagraph: Equatable {
    /// Without the line break.
    var range: NSRange
    var markerLength: Int
    var contentRange: NSRange { NSRange(location: range.location + markerLength, length: max(0, range.length - markerLength)) }
}

@MainActor
final class NoteTextFormat {
    /// Pictures shown in the note, by attachment name (file reads are slow; re-rendering is frequent).
    private var images: [String: UIImage] = [:]
    let attachmentURL: (String) -> URL?
    var width: CGFloat = 340

    init(attachmentURL: @escaping (String) -> URL?) {
        self.attachmentURL = attachmentURL
    }

    static let listIndent: CGFloat = 26

    // MARK: Fonts and paragraph styles

    static func baseFont(_ kind: NoteBlockKind) -> UIFont {
        switch kind {
        case .title: return UIFont.systemFont(ofSize: 28, weight: .bold)
        case .heading: return UIFont.systemFont(ofSize: 22, weight: .bold)
        case .subheading: return UIFont.systemFont(ofSize: 19, weight: .semibold)
        case .monospaced: return UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        default: return UIFont.preferredFont(forTextStyle: .body)
        }
    }

    static func font(_ kind: NoteBlockKind, bold: Bool, italic: Bool) -> UIFont {
        let base = baseFont(kind)
        var traits = base.fontDescriptor.symbolicTraits
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        guard let d = base.fontDescriptor.withSymbolicTraits(traits) else { return base }
        return UIFont(descriptor: d, size: base.pointSize)
    }

    static func paragraphStyle(_ style: NoteBlockStyle) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.paragraphSpacing = style.kind == .title ? 6 : 2
        switch style.kind {
        case .bulleted, .numbered, .checklist:
            let start = CGFloat(style.indent) * listIndent
            p.firstLineHeadIndent = start
            p.headIndent = start + listIndent
            p.tabStops = [NSTextTab(textAlignment: .left, location: start + listIndent)]
            p.defaultTabInterval = listIndent
        case .quote:
            p.firstLineHeadIndent = 14
            p.headIndent = 14
        case .image, .attachment:
            p.paragraphSpacing = 6
            p.paragraphSpacingBefore = 4
        default:
            break
        }
        return p
    }

    /// The attributes text typed into a paragraph of this style gets.
    static func attributes(_ style: NoteBlockStyle, bold: Bool = false, italic: Bool = false, underline: Bool = false,
                           strike: Bool = false) -> [NSAttributedString.Key: Any] {
        var a: [NSAttributedString.Key: Any] = [
            .noteBlock: style.raw,
            .font: font(style.kind, bold: bold, italic: italic),
            .paragraphStyle: paragraphStyle(style),
            .foregroundColor: (style.kind == .checklist && style.checked) || style.kind == .quote ? UIColor.secondaryLabel : UIColor.label,
        ]
        if bold { a[.noteBold] = true }
        if italic { a[.noteItalic] = true }
        if underline { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if strike { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if style.kind == .monospaced { a[.backgroundColor] = UIColor.secondarySystemFill }
        return a
    }

    // MARK: Document → text

    struct Rendered {
        let text: NSAttributedString
        let paragraphs: [NoteParagraph]
    }

    func render(_ doc: NoteDocument) -> Rendered {
        let out = NSMutableAttributedString()
        var paragraphs: [NoteParagraph] = []
        let blocks = doc.blocks.isEmpty ? [NoteBlock(kind: .title)] : doc.blocks
        let numbers = Self.numbers(blocks)
        for (i, b) in blocks.enumerated() {
            let style = NoteBlockStyle(b)
            let start = out.length
            let marker = self.marker(b, number: numbers[i])
            out.append(marker)
            if b.kind.isAttachment {
                out.append(attachmentString(b))
            } else {
                for r in b.runs {
                    var a = Self.attributes(style, bold: r.bold, italic: r.italic, underline: r.underline, strike: r.strikethrough)
                    if let link = r.link, let url = Self.url(link) { a[.link] = url }
                    out.append(NSAttributedString(string: r.text, attributes: a))
                }
            }
            paragraphs.append(NoteParagraph(range: NSRange(location: start, length: out.length - start), markerLength: marker.length))
            if i < blocks.count - 1 { out.append(NSAttributedString(string: "\n", attributes: Self.attributes(style))) }
        }
        Self.detectLinks(in: out)
        return Rendered(text: out, paragraphs: paragraphs)
    }

    static func numbers(_ blocks: [NoteBlock]) -> [Int?] {
        var counters: [Int] = []
        return blocks.map { b in
            guard b.kind.isList else {
                counters = []
                return nil
            }
            if counters.count > b.indent + 1 { counters.removeLast(counters.count - b.indent - 1) }
            while counters.count < b.indent + 1 { counters.append(0) }
            guard b.kind == .numbered else {
                counters[b.indent] = 0
                return nil
            }
            counters[b.indent] += 1
            return counters[b.indent]
        }
    }

    private func marker(_ b: NoteBlock, number: Int?) -> NSAttributedString {
        let style = NoteBlockStyle(b)
        var a = Self.attributes(style)
        a[.noteMarker] = true
        a[.foregroundColor] = UIColor.secondaryLabel
        switch b.kind {
        case .bulleted:
            return NSAttributedString(string: "•\t", attributes: a)
        case .numbered:
            return NSAttributedString(string: "\(number ?? 1).\t", attributes: a)
        case .checklist:
            let box = NSTextAttachment()
            let config = UIImage.SymbolConfiguration(pointSize: 19, weight: .regular)
            let name = b.checked ? "checkmark.circle.fill" : "circle"
            let color: UIColor = b.checked ? .systemOrange : .tertiaryLabel
            box.image = UIImage(systemName: name, withConfiguration: config)?.withTintColor(color, renderingMode: .alwaysOriginal)
            box.bounds = CGRect(x: 0, y: -4, width: 21, height: 21)
            let s = NSMutableAttributedString(attachment: box)
            s.addAttributes(a, range: NSRange(location: 0, length: s.length))
            s.append(NSAttributedString(string: "\t", attributes: a))
            return s
        default:
            return NSAttributedString()
        }
    }

    private func attachmentString(_ b: NoteBlock) -> NSAttributedString {
        let name = b.attachment ?? ""
        let att = NSTextAttachment()
        let maxWidth = max(120, width - 24)
        if b.kind == .image, let img = image(name) {
            att.image = img
            let scale = min(1, maxWidth / max(1, img.size.width))
            att.bounds = CGRect(x: 0, y: 0, width: img.size.width * scale, height: img.size.height * scale)
        } else {
            let chip = Self.fileChip(name: name, width: min(maxWidth, 320))
            att.image = chip
            att.bounds = CGRect(origin: .zero, size: chip.size)
        }
        let s = NSMutableAttributedString(attachment: att)
        var a = Self.attributes(NoteBlockStyle(b))
        a[.noteAttachment] = name
        s.addAttributes(a, range: NSRange(location: 0, length: s.length))
        return s
    }

    private func image(_ name: String) -> UIImage? {
        if let i = images[name] { return i }
        guard let url = attachmentURL(name), let data = try? Data(contentsOf: url), let img = UIImage(data: data) else { return nil }
        // Shown at most the text width: keep a screen-sized copy, not the camera's 12 MP.
        let target: CGFloat = 1200
        let big = max(img.size.width, img.size.height)
        let shown: UIImage
        if big > target {
            let s = target / big
            let size = CGSize(width: img.size.width * s, height: img.size.height * s)
            shown = UIGraphicsImageRenderer(size: size).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        } else {
            shown = img
        }
        images[name] = shown
        return shown
    }

    func forget(_ name: String) { images[name] = nil }

    /// A rounded "📄 name" chip for files.
    static func fileChip(name: String, width: CGFloat) -> UIImage {
        let size = CGSize(width: width, height: 52)
        let lower = name.lowercased()
        let symbol = lower.hasSuffix(".pdf") ? "doc.richtext" : lower.hasSuffix(".zip") ? "doc.zipper" : "doc"
        return UIGraphicsImageRenderer(size: size).image { _ in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 12)
            UIColor.secondarySystemBackground.setFill()
            path.fill()
            UIColor.separator.setStroke()
            path.stroke()
            let icon = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 22))?
                .withTintColor(.systemOrange, renderingMode: .alwaysOriginal)
            icon?.draw(in: CGRect(x: 14, y: 13, width: 22, height: 26))
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.preferredFont(forTextStyle: .subheadline), .foregroundColor: UIColor.label]
            (name as NSString).draw(with: CGRect(x: 48, y: 16, width: width - 60, height: 22),
                                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs, context: nil)
        }
    }

    static func url(_ s: String) -> URL? {
        URL(string: s) ?? s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:))
    }

    /// Marks web addresses, mail addresses and phone numbers as links (shown only, not stored).
    static func detectLinks(in text: NSMutableAttributedString, range: NSRange? = nil) {
        let full = range ?? NSRange(location: 0, length: text.length)
        guard full.length > 0 else { return }
        text.enumerateAttribute(.noteAutoLink, in: full) { v, r, _ in
            if v != nil {
                text.removeAttribute(.link, range: r)
                text.removeAttribute(.noteAutoLink, range: r)
            }
        }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue | NSTextCheckingResult.CheckingType.phoneNumber.rawValue) else { return }
        for m in detector.matches(in: text.string, range: full) {
            if text.attribute(.link, at: m.range.location, effectiveRange: nil) != nil { continue }
            var url = m.url
            if url == nil, let phone = m.phoneNumber {
                url = URL(string: "tel:" + phone.filter { $0.isNumber || $0 == "+" })
            }
            guard let url else { continue }
            text.addAttribute(.link, value: url, range: m.range)
            text.addAttribute(.noteAutoLink, value: true, range: m.range)
        }
    }

    // MARK: Text → document

    static func paragraphs(_ text: NSAttributedString) -> [NoteParagraph] {
        let ns = text.string as NSString
        var out: [NoteParagraph] = []
        var start = 0
        let length = ns.length
        while true {
            let nl = ns.range(of: "\n", options: [], range: NSRange(location: start, length: length - start))
            let end = nl.location == NSNotFound ? length : nl.location
            let r = NSRange(location: start, length: end - start)
            var marker = 0
            while marker < r.length, text.attribute(.noteMarker, at: r.location + marker, effectiveRange: nil) != nil { marker += 1 }
            out.append(NoteParagraph(range: r, markerLength: marker))
            if nl.location == NSNotFound { break }
            start = end + 1
        }
        return out
    }

    /// The paragraph's style: from its first character, else from its line break, else body.
    static func style(_ text: NSAttributedString, _ p: NoteParagraph) -> NoteBlockStyle {
        if p.range.length > 0, let s = NoteBlockStyle(raw: text.attribute(.noteBlock, at: p.range.location, effectiveRange: nil)) { return s }
        let nl = p.range.location + p.range.length
        if nl < text.length, let s = NoteBlockStyle(raw: text.attribute(.noteBlock, at: nl, effectiveRange: nil)) { return s }
        return NoteBlockStyle(kind: .body)
    }

    static func document(_ text: NSAttributedString) -> NoteDocument {
        var blocks: [NoteBlock] = []
        for p in paragraphs(text) {
            let style = style(text, p)
            let content = p.contentRange
            if content.length > 0, let name = text.attribute(.noteAttachment, at: content.location, effectiveRange: nil) as? String {
                let kind: NoteBlockKind = style.kind == .image ? .image : .attachment
                blocks.append(NoteBlock(kind: kind, attachment: name))
                continue
            }
            var runs: [NoteRun] = []
            if content.length > 0 {
                text.enumerateAttributes(in: content) { a, r, _ in
                    if a[.noteMarker] != nil { return }
                    var s = (text.string as NSString).substring(with: r)
                    // A stray attachment character (a picture pasted mid-line) is not text.
                    s = s.replacingOccurrences(of: "\u{FFFC}", with: "")
                    guard !s.isEmpty else { return }
                    let traits = (a[.font] as? UIFont)?.fontDescriptor.symbolicTraits ?? []
                    let isHeading = style.kind == .title || style.kind == .heading || style.kind == .subheading
                    let bold = a[.noteBold] != nil || (a[.noteBlock] == nil && !isHeading && traits.contains(.traitBold))
                    let italic = a[.noteItalic] != nil || (a[.noteBlock] == nil && traits.contains(.traitItalic))
                    let underline = ((a[.underlineStyle] as? Int) ?? 0) != 0
                    let strike = ((a[.strikethroughStyle] as? Int) ?? 0) != 0
                    var link: String?
                    if a[.noteAutoLink] == nil, let l = a[.link] {
                        link = (l as? URL)?.absoluteString ?? (l as? String)
                    }
                    runs.append(NoteRun(s, bold: bold, italic: italic, underline: underline, strikethrough: strike, link: link))
                }
            }
            let kind = style.kind.isAttachment ? .body : style.kind
            blocks.append(NoteBlock(kind: kind, runs: runs, indent: style.indent, checked: style.checked))
        }
        // An empty note is no blocks at all.
        if blocks.count == 1, blocks[0].text.isEmpty, !blocks[0].kind.isList, blocks[0].attachment == nil { return NoteDocument() }
        return NoteDocument(blocks: blocks).normalized()
    }

    // MARK: Positions

    /// (paragraph, offset in its content) of a text position.
    static func locate(_ location: Int, in paragraphs: [NoteParagraph]) -> (block: Int, offset: Int) {
        for (i, p) in paragraphs.enumerated() where location <= p.range.location + p.range.length {
            return (i, max(0, location - p.range.location - p.markerLength))
        }
        let last = max(0, paragraphs.count - 1)
        return (last, paragraphs.last.map { $0.contentRange.length } ?? 0)
    }

    static func location(block: Int, offset: Int, in paragraphs: [NoteParagraph]) -> Int {
        guard !paragraphs.isEmpty else { return 0 }
        let p = paragraphs[min(max(0, block), paragraphs.count - 1)]
        return p.contentRange.location + min(max(0, offset), p.contentRange.length)
    }
}
