import SwiftUI
import UIKit
import NowfrogCore

/// What the editor's toolbar asks of the text view: paragraph styles, character styles, attachments.
@MainActor @Observable
final class NoteEditorController {
    /// The style of the paragraph holding the cursor (the format menu ticks it).
    private(set) var currentKind: NoteBlockKind = .body
    private(set) var bold = false
    private(set) var italic = false
    private(set) var underline = false
    private(set) var strike = false
    private(set) var isEditing = false

    @ObservationIgnored weak var coordinator: NoteTextView.Coordinator?

    func setKind(_ kind: NoteBlockKind) { coordinator?.setKind(kind) }
    func toggleChecklist() { coordinator?.setKind(currentKind == .checklist ? .body : .checklist) }
    func indent(_ delta: Int) { coordinator?.indent(delta) }
    func toggle(_ style: NoteCharacterStyle) { coordinator?.toggle(style) }
    func insertAttachment(_ name: String, image: Bool) { coordinator?.insertAttachment(name, image: image) }
    func endEditing() { coordinator?.textView?.resignFirstResponder() }
    func beginEditing() { coordinator?.textView?.becomeFirstResponder() }

    func update(kind: NoteBlockKind, bold: Bool, italic: Bool, underline: Bool, strike: Bool, editing: Bool) {
        if currentKind != kind { currentKind = kind }
        if self.bold != bold { self.bold = bold }
        if self.italic != italic { self.italic = italic }
        if self.underline != underline { self.underline = underline }
        if self.strike != strike { self.strike = strike }
        if isEditing != editing { isEditing = editing }
    }
}

enum NoteCharacterStyle { case bold, italic, underline, strike }

/// Pasting takes the text only, in the style of where it lands (and pictures as pictures).
final class NoteUITextView: UITextView {
    var onPasteImage: ((UIImage) -> Void)?

    override func paste(_ sender: Any?) {
        let board = UIPasteboard.general
        if !board.hasStrings, board.hasImages, let image = board.image {
            onPasteImage?(image)
            return
        }
        guard let text = board.string else {
            super.paste(sender)
            return
        }
        let range = selectedRange
        guard delegate?.textView?(self, shouldChangeTextIn: range, replacementText: text) ?? true else { return }
        textStorage.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: typingAttributes))
        selectedRange = NSRange(location: range.location + (text as NSString).length, length: 0)
        delegate?.textViewDidChange?(self)
    }
}

/// The note's text: a UITextView with the note's formatting (see `NoteTextFormat`).
struct NoteTextView: UIViewRepresentable {
    let initial: NoteDocument
    let controller: NoteEditorController
    let attachmentURL: (String) -> URL?
    let onChange: (NoteDocument) -> Void
    let onOpenAttachment: (String) -> Void
    let onPasteImage: (UIImage) -> Void
    var startEditing = false

    func makeCoordinator() -> Coordinator {
        Coordinator(format: NoteTextFormat(attachmentURL: attachmentURL), onChange: onChange, onOpenAttachment: onOpenAttachment)
    }

    func makeUIView(context: Context) -> NoteUITextView {
        let tv = NoteUITextView(usingTextLayoutManager: true)
        tv.backgroundColor = .clear
        tv.alwaysBounceVertical = true
        tv.keyboardDismissMode = .interactive
        tv.textContainerInset = UIEdgeInsets(top: 12, left: 16, bottom: 120, right: 16)
        tv.adjustsFontForContentSizeCategory = true
        tv.allowsEditingTextAttributes = false
        tv.linkTextAttributes = [.foregroundColor: UIColor.systemOrange, .underlineStyle: NSUnderlineStyle.single.rawValue]
        tv.delegate = context.coordinator
        tv.onPasteImage = onPasteImage
        let c = context.coordinator
        c.textView = tv
        controller.coordinator = c
        c.controller = controller
        c.format.width = UIScreen.main.bounds.width - 32
        c.load(initial)
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = c
        tv.addGestureRecognizer(tap)
        if startEditing {
            DispatchQueue.main.async { tv.becomeFirstResponder() }
        }
        return tv
    }

    func updateUIView(_ tv: NoteUITextView, context: Context) {
        context.coordinator.onChange = onChange
        context.coordinator.onOpenAttachment = onOpenAttachment
        tv.onPasteImage = onPasteImage
        let width = tv.bounds.width - tv.textContainerInset.left - tv.textContainerInset.right
        if width > 50, abs(width - context.coordinator.format.width) > 1 {
            context.coordinator.format.width = width
            // Pictures are sized to the width: lay them out again, after this update pass.
            let c = context.coordinator
            DispatchQueue.main.async { c.resync() }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        let format: NoteTextFormat
        var onChange: (NoteDocument) -> Void
        var onOpenAttachment: (String) -> Void
        weak var textView: UITextView?
        weak var controller: NoteEditorController?
        private var paragraphs: [NoteParagraph] = []
        private var needsResync = false

        init(format: NoteTextFormat, onChange: @escaping (NoteDocument) -> Void, onOpenAttachment: @escaping (String) -> Void) {
            self.format = format
            self.onChange = onChange
            self.onOpenAttachment = onOpenAttachment
        }

        // MARK: Loading and re-rendering

        func load(_ doc: NoteDocument) {
            guard let tv = textView else { return }
            let r = format.render(doc)
            tv.attributedText = r.text
            paragraphs = r.paragraphs
            tv.typingAttributes = NoteTextFormat.attributes(NoteBlockStyle(kind: doc.blocks.isEmpty ? .title : .body))
            if doc.blocks.isEmpty { tv.typingAttributes = NoteTextFormat.attributes(NoteBlockStyle(kind: .title)) }
            refreshState()
        }

        var document: NoteDocument {
            guard let tv = textView else { return NoteDocument() }
            return NoteTextFormat.document(tv.attributedText)
        }

        /// Renders `doc` again and puts the cursor at (block, offset): for structural edits (lists, styles, checkboxes).
        private func apply(_ doc: NoteDocument, cursor: (block: Int, offset: Int), length: Int = 0, notify: Bool = true) {
            guard let tv = textView else { return }
            let offsetY = tv.contentOffset
            let r = format.render(doc)
            tv.attributedText = r.text
            paragraphs = r.paragraphs
            let loc = NoteTextFormat.location(block: cursor.block, offset: cursor.offset, in: paragraphs)
            tv.selectedRange = NSRange(location: loc, length: min(length, max(0, r.text.length - loc)))
            tv.setContentOffset(offsetY, animated: false)
            updateTypingAttributes()
            refreshState()
            if notify { onChange(doc) }
        }

        /// Re-renders in place (width change, marker damaged by an edit).
        func resync() {
            guard let tv = textView else { return }
            let doc = document
            paragraphs = NoteTextFormat.paragraphs(tv.attributedText)
            let pos = NoteTextFormat.locate(tv.selectedRange.location, in: paragraphs)
            apply(doc, cursor: pos, length: tv.selectedRange.length, notify: false)
        }

        // MARK: Typing

        func textView(_ tv: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            paragraphs = NoteTextFormat.paragraphs(tv.attributedText)

            // Return in a list item or quote: a new item (an empty one ends the list); in a heading: body text next.
            if text == "\n", range.length == 0 {
                let (b, offset) = NoteTextFormat.locate(range.location, in: paragraphs)
                var doc = document
                guard b < doc.blocks.count else { return true }
                let block = doc.blocks[b]
                if block.kind.isList || block.kind == .quote {
                    if block.text.isEmpty {
                        doc.blocks[b] = NoteBlock(kind: .body)
                        apply(doc, cursor: (b, 0))
                        return false
                    }
                    let (left, right) = Self.split(block.runs, at: offset)
                    doc.blocks[b].runs = left
                    doc.blocks.insert(NoteBlock(kind: block.kind, runs: right, indent: block.indent), at: b + 1)
                    apply(doc, cursor: (b + 1, 0))
                    return false
                }
                if block.kind == .title || block.kind == .heading || block.kind == .subheading {
                    let (left, right) = Self.split(block.runs, at: offset)
                    doc.blocks[b].runs = left
                    doc.blocks.insert(NoteBlock(kind: .body, runs: right), at: b + 1)
                    apply(doc, cursor: (b + 1, 0))
                    return false
                }
                return true
            }

            // Delete at the very start of a list item or quote: an indented item moves out, else it becomes body text.
            if text.isEmpty, range.length == 1 {
                let cursor = range.location + 1
                if let i = paragraphs.firstIndex(where: { $0.contentRange.location == cursor }) {
                    let p = paragraphs[i]
                    let style = NoteTextFormat.style(tv.attributedText, p)
                    if (style.kind.isList && p.markerLength > 0) || (style.kind == .quote && p.markerLength == 0 && i > 0) {
                        var doc = document
                        guard i < doc.blocks.count else { return true }
                        if doc.blocks[i].indent > 0 {
                            doc.blocks[i].indent -= 1
                        } else {
                            doc.blocks[i] = NoteBlock(kind: .body, runs: doc.blocks[i].runs)
                        }
                        apply(doc, cursor: (i, 0))
                        return false
                    }
                }
            }

            // An edit that cuts through a list marker: tidy the markers once it is done.
            for q in paragraphs where q.markerLength > 0 {
                let m = NSRange(location: q.range.location, length: q.markerLength)
                if NSIntersectionRange(m, range).length > 0 {
                    needsResync = true
                    break
                }
            }
            return true
        }

        func textViewDidChange(_ tv: UITextView) {
            if needsResync {
                needsResync = false
                resync()
            }
            paragraphs = NoteTextFormat.paragraphs(tv.attributedText)
            onChange(document)
        }

        func textViewDidChangeSelection(_ tv: UITextView) {
            // Never leave the cursor inside a list marker.
            paragraphs = NoteTextFormat.paragraphs(tv.attributedText)
            let sel = tv.selectedRange
            if sel.length == 0 {
                for p in paragraphs where p.markerLength > 0 && sel.location >= p.range.location && sel.location < p.contentRange.location {
                    tv.selectedRange = NSRange(location: p.contentRange.location, length: 0)
                    break
                }
            }
            updateTypingAttributes()
            refreshState()
        }

        func textViewDidBeginEditing(_ tv: UITextView) { refreshState() }
        func textViewDidEndEditing(_ tv: UITextView) {
            Self.detectLinks(tv)
            refreshState()
        }

        private static func detectLinks(_ tv: UITextView) {
            let sel = tv.selectedRange
            NoteTextFormat.detectLinks(in: tv.textStorage)
            tv.selectedRange = sel
        }

        /// Typing continues the paragraph's style and the character styles before the cursor, never a marker.
        private func updateTypingAttributes() {
            guard let tv = textView else { return }
            let loc = tv.selectedRange.location
            let (b, _) = NoteTextFormat.locate(loc, in: paragraphs)
            let style = b < paragraphs.count ? NoteTextFormat.style(tv.attributedText, paragraphs[b]) : NoteBlockStyle(kind: .body)
            var source: [NSAttributedString.Key: Any] = [:]
            let p = b < paragraphs.count ? paragraphs[b] : nil
            if let p, loc > p.contentRange.location, loc - 1 < tv.attributedText.length {
                source = tv.attributedText.attributes(at: loc - 1, effectiveRange: nil)
            } else if let p, p.contentRange.length > 0 {
                source = tv.attributedText.attributes(at: p.contentRange.location, effectiveRange: nil)
            }
            let kind = style.kind.isAttachment ? NoteBlockStyle(kind: .body) : style
            tv.typingAttributes = NoteTextFormat.attributes(kind, bold: source[.noteBold] != nil, italic: source[.noteItalic] != nil,
                                                            underline: ((source[.underlineStyle] as? Int) ?? 0) != 0,
                                                            strike: ((source[.strikethroughStyle] as? Int) ?? 0) != 0)
        }

        private func refreshState() {
            guard let tv = textView, let controller else { return }
            let (b, _) = NoteTextFormat.locate(tv.selectedRange.location, in: paragraphs)
            let style = b < paragraphs.count ? NoteTextFormat.style(tv.attributedText, paragraphs[b]) : NoteBlockStyle(kind: .title)
            let a = tv.typingAttributes
            controller.update(kind: style.kind, bold: a[.noteBold] != nil, italic: a[.noteItalic] != nil,
                              underline: ((a[.underlineStyle] as? Int) ?? 0) != 0,
                              strike: ((a[.strikethroughStyle] as? Int) ?? 0) != 0, editing: tv.isFirstResponder)
        }

        static func split(_ runs: [NoteRun], at offset: Int) -> ([NoteRun], [NoteRun]) {
            var left: [NoteRun] = []
            var right: [NoteRun] = []
            var pos = 0
            for r in runs {
                let len = (r.text as NSString).length
                if pos + len <= offset {
                    left.append(r)
                } else if pos >= offset {
                    right.append(r)
                } else {
                    let cut = offset - pos
                    var a = r
                    var b = r
                    a.text = (r.text as NSString).substring(to: cut)
                    b.text = (r.text as NSString).substring(from: cut)
                    left.append(a)
                    right.append(b)
                }
                pos += len
            }
            return (left, right)
        }

        // MARK: Toolbar

        /// The blocks the selection touches.
        private var selectedBlocks: ClosedRange<Int>? {
            guard let tv = textView else { return nil }
            paragraphs = NoteTextFormat.paragraphs(tv.attributedText)
            let sel = tv.selectedRange
            let first = NoteTextFormat.locate(sel.location, in: paragraphs).block
            let last = NoteTextFormat.locate(sel.location + sel.length, in: paragraphs).block
            return first...max(first, last)
        }

        func setKind(_ kind: NoteBlockKind) {
            guard let tv = textView, let blocks = selectedBlocks else { return }
            var doc = document
            if doc.blocks.isEmpty { doc.blocks = [NoteBlock(kind: .title)] }
            let start = NoteTextFormat.locate(tv.selectedRange.location, in: paragraphs)
            for i in blocks where i < doc.blocks.count && !doc.blocks[i].kind.isAttachment {
                let old = doc.blocks[i]
                var runs = old.runs
                if kind == .monospaced { runs = runs.map { NoteRun($0.text) } }
                doc.blocks[i] = NoteBlock(kind: kind, runs: runs, indent: kind.isList && old.kind.isList ? old.indent : 0,
                                          checked: kind == .checklist && old.kind == .checklist ? old.checked : false)
            }
            apply(doc, cursor: start, length: 0)
        }

        func indent(_ delta: Int) {
            guard let tv = textView, let blocks = selectedBlocks else { return }
            var doc = document
            let start = NoteTextFormat.locate(tv.selectedRange.location, in: paragraphs)
            for i in blocks where i < doc.blocks.count && doc.blocks[i].kind.isList {
                let b = doc.blocks[i]
                doc.blocks[i] = NoteBlock(kind: b.kind, runs: b.runs, indent: b.indent + delta, checked: b.checked)
            }
            apply(doc, cursor: start)
        }

        func toggle(_ style: NoteCharacterStyle) {
            guard let tv = textView else { return }
            let sel = tv.selectedRange
            if sel.length == 0 {
                // No selection: the next characters typed.
                var a = tv.typingAttributes
                let block = NoteBlockStyle(raw: a[.noteBlock]) ?? NoteBlockStyle(kind: .body)
                var bold = a[.noteBold] != nil, italic = a[.noteItalic] != nil
                var underline = ((a[.underlineStyle] as? Int) ?? 0) != 0, strike = ((a[.strikethroughStyle] as? Int) ?? 0) != 0
                switch style {
                case .bold: bold.toggle()
                case .italic: italic.toggle()
                case .underline: underline.toggle()
                case .strike: strike.toggle()
                }
                a = NoteTextFormat.attributes(block, bold: bold, italic: italic, underline: underline, strike: strike)
                tv.typingAttributes = a
                refreshState()
                return
            }
            // All of the selection has it → remove; otherwise add.
            let storage = tv.textStorage
            var all = true
            storage.enumerateAttributes(in: sel) { a, _, stop in
                if a[.noteMarker] != nil || a[.noteAttachment] != nil { return }
                let has: Bool
                switch style {
                case .bold: has = a[.noteBold] != nil
                case .italic: has = a[.noteItalic] != nil
                case .underline: has = ((a[.underlineStyle] as? Int) ?? 0) != 0
                case .strike: has = ((a[.strikethroughStyle] as? Int) ?? 0) != 0
                }
                if !has { all = false; stop.pointee = true }
            }
            storage.beginEditing()
            storage.enumerateAttributes(in: sel) { a, r, _ in
                if a[.noteMarker] != nil || a[.noteAttachment] != nil { return }
                switch style {
                case .bold, .italic:
                    let key: NSAttributedString.Key = style == .bold ? .noteBold : .noteItalic
                    if all { storage.removeAttribute(key, range: r) } else { storage.addAttribute(key, value: true, range: r) }
                    let block = NoteBlockStyle(raw: a[.noteBlock]) ?? NoteBlockStyle(kind: .body)
                    let bold = style == .bold ? !all : a[.noteBold] != nil
                    let italic = style == .italic ? !all : a[.noteItalic] != nil
                    storage.addAttribute(.font, value: NoteTextFormat.font(block.kind, bold: bold, italic: italic), range: r)
                case .underline:
                    if all { storage.removeAttribute(.underlineStyle, range: r) } else {
                        storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r)
                    }
                case .strike:
                    if all { storage.removeAttribute(.strikethroughStyle, range: r) } else {
                        storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
                    }
                }
            }
            storage.endEditing()
            tv.selectedRange = sel
            updateTypingAttributes()
            refreshState()
            onChange(document)
        }

        /// A picture or file on its own line after the cursor's paragraph.
        func insertAttachment(_ name: String, image: Bool) {
            guard let tv = textView else { return }
            var doc = document
            paragraphs = NoteTextFormat.paragraphs(tv.attributedText)
            let (b, _) = NoteTextFormat.locate(tv.selectedRange.location, in: paragraphs)
            let at = doc.blocks.isEmpty ? 0 : min(b + 1, doc.blocks.count)
            doc.blocks.insert(NoteBlock(kind: image ? .image : .attachment, attachment: name), at: at)
            if at + 1 >= doc.blocks.count { doc.blocks.append(NoteBlock(kind: .body)) }
            apply(doc, cursor: (at + 1, 0))
        }

        // MARK: Taps on checkboxes, attachments and links

        private enum Hit {
            case checkbox(Int)
            case attachment(String)
            case link(URL)
        }

        private func hit(_ point: CGPoint) -> Hit? {
            guard let tv = textView else { return nil }
            paragraphs = NoteTextFormat.paragraphs(tv.attributedText)
            guard let pos = tv.closestPosition(to: point) else { return nil }
            let loc = tv.offset(from: tv.beginningOfDocument, to: pos)
            let (b, _) = NoteTextFormat.locate(loc, in: paragraphs)
            guard b < paragraphs.count else { return nil }
            let p = paragraphs[b]
            let style = NoteTextFormat.style(tv.attributedText, p)
            if style.kind == .checklist, p.markerLength > 0, let start = tv.position(from: tv.beginningOfDocument, offset: p.range.location),
               let end = tv.position(from: start, offset: p.markerLength), let range = tv.textRange(from: start, to: end) {
                let rect = tv.firstRect(for: range).insetBy(dx: -10, dy: -8)
                if rect.contains(point) { return .checkbox(b) }
            }
            if p.contentRange.length > 0, let name = tv.attributedText.attribute(.noteAttachment, at: p.contentRange.location, effectiveRange: nil) as? String,
               let start = tv.position(from: tv.beginningOfDocument, offset: p.contentRange.location),
               let end = tv.position(from: start, offset: 1), let range = tv.textRange(from: start, to: end),
               tv.firstRect(for: range).contains(point) {
                return .attachment(name)
            }
            if loc < tv.attributedText.length, !tv.isFirstResponder,
               let url = tv.attributedText.attribute(.link, at: loc, effectiveRange: nil) as? URL {
                return .link(url)
            }
            return nil
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let tv = textView else { return false }
            return hit(g.location(in: tv)) != nil
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }

        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard let tv = textView, let h = hit(g.location(in: tv)) else { return }
            switch h {
            case .checkbox(let b):
                var doc = document
                guard b < doc.blocks.count else { return }
                doc.blocks[b].checked.toggle()
                let keep = tv.isFirstResponder ? NoteTextFormat.locate(tv.selectedRange.location, in: paragraphs) : (b, doc.blocks[b].text.utf16.count)
                apply(doc, cursor: keep)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            case .attachment(let name):
                onOpenAttachment(name)
            case .link(let url):
                UIApplication.shared.open(url)
            }
        }
    }
}
