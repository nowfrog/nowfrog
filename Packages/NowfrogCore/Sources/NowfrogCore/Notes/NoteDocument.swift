import Foundation

/// A stretch of text with one style inside a block.
public struct NoteRun: Equatable, Hashable, Sendable, Codable {
    public var text: String
    public var bold: Bool
    public var italic: Bool
    public var underline: Bool
    public var strikethrough: Bool
    /// An explicit link (text that differs from its address). Bare addresses in the text are found when shown.
    public var link: String?

    public init(_ text: String, bold: Bool = false, italic: Bool = false, underline: Bool = false,
                strikethrough: Bool = false, link: String? = nil) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strikethrough = strikethrough
        self.link = link
    }

    func sameStyle(as o: NoteRun) -> Bool {
        bold == o.bold && italic == o.italic && underline == o.underline && strikethrough == o.strikethrough && link == o.link
    }
}

/// The paragraph styles of the Notes editor (Apple Notes' Format menu), plus the two kinds of attachment line.
public enum NoteBlockKind: String, Sendable, Codable, CaseIterable {
    case title, heading, subheading, body, monospaced
    case bulleted, numbered, checklist
    case quote
    /// An inline picture (`attachment` names the file in the note's attachments folder).
    case image
    /// Any other file (PDF, document…), shown as a tappable chip.
    case attachment

    public var isList: Bool { self == .bulleted || self == .numbered || self == .checklist }
    public var isAttachment: Bool { self == .image || self == .attachment }
}

/// One line (paragraph) of a note.
public struct NoteBlock: Equatable, Hashable, Sendable, Codable {
    public static let maxIndent = 4

    public var kind: NoteBlockKind
    public var runs: [NoteRun]
    /// Nesting of list items (0 = top level); 0 for every other kind.
    public var indent: Int
    /// Checklist items only.
    public var checked: Bool
    /// The file name for `.image` and `.attachment`.
    public var attachment: String?

    public init(kind: NoteBlockKind, runs: [NoteRun] = [], indent: Int = 0, checked: Bool = false, attachment: String? = nil) {
        self.kind = kind
        self.runs = runs
        self.indent = kind.isList ? min(max(0, indent), Self.maxIndent) : 0
        self.checked = kind == .checklist ? checked : false
        self.attachment = kind.isAttachment ? attachment : nil
    }

    public var text: String { runs.map(\.text).joined() }

    /// Runs merged where the style does not change, empty ones dropped; attachment lines carry no text.
    func normalized() -> NoteBlock {
        var out: [NoteRun] = []
        if !kind.isAttachment {
            for run in runs where !run.text.isEmpty {
                if let last = out.last, last.sameStyle(as: run) {
                    out[out.count - 1].text += run.text
                } else {
                    out.append(run)
                }
            }
        }
        if kind == .monospaced { out = out.isEmpty ? [] : [NoteRun(out.map(\.text).joined())] }
        return NoteBlock(kind: kind, runs: out, indent: indent, checked: checked, attachment: attachment)
    }
}

/// A note's content: its lines, each with a paragraph style and styled runs. The first line with text is the title.
public struct NoteDocument: Equatable, Hashable, Sendable, Codable {
    public var blocks: [NoteBlock]

    public init(blocks: [NoteBlock] = []) {
        self.blocks = blocks
    }

    /// Lines of plain text, the first one as the title (Siri, Claude, the share sheet).
    public static func plain(_ text: String) -> NoteDocument {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        var blocks: [NoteBlock] = []
        for line in lines {
            let s = String(line)
            let kind: NoteBlockKind = blocks.isEmpty ? .title : .body
            blocks.append(NoteBlock(kind: kind, runs: s.isEmpty ? [] : [NoteRun(s)]))
        }
        if blocks.count == 1, blocks[0].text.isEmpty { return NoteDocument() }
        return NoteDocument(blocks: blocks)
    }

    public func normalized() -> NoteDocument { NoteDocument(blocks: blocks.map { $0.normalized() }) }

    private var titleIndex: Int? {
        blocks.firstIndex { !$0.kind.isAttachment && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// The first line with text, trimmed ("" when there is none: the list shows "New Note").
    public var title: String {
        guard let i = titleIndex else { return "" }
        return String(blocks[i].text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
    }

    /// The next line with text after the title (the list's second line).
    public var preview: String {
        guard let i = titleIndex else { return "" }
        for b in blocks[(i + 1)...] where !b.kind.isAttachment {
            let t = b.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return String(t.prefix(200)) }
        }
        return ""
    }

    /// The files the note shows, in order.
    public var attachments: [String] { blocks.compactMap(\.attachment) }

    /// No text and no attachment: a note like this is dropped when its editor closes.
    public var isEmpty: Bool { titleIndex == nil && attachments.isEmpty }

    public var hasChecklist: Bool { blocks.contains { $0.kind == .checklist } }

    /// Every line's text, for search.
    public var searchText: String {
        blocks.filter { !$0.kind.isAttachment }.map(\.text).joined(separator: "\n")
    }

    /// What "Share as Text" sends: one line per block with list markers, attachments as placeholders.
    public var plainText: String {
        var lines: [String] = []
        var counters: [Int] = []
        for b in blocks {
            if b.kind == .numbered {
                if counters.count > b.indent + 1 { counters.removeLast(counters.count - b.indent - 1) }
                while counters.count < b.indent + 1 { counters.append(0) }
                counters[b.indent] += 1
            } else if !b.kind.isList {
                counters = []
            } else if counters.count > b.indent {
                counters.removeLast(counters.count - b.indent)
            }
            let pad = String(repeating: "\t", count: b.indent)
            switch b.kind {
            case .bulleted: lines.append(pad + "• " + b.text)
            case .numbered: lines.append(pad + "\(counters[b.indent]). " + b.text)
            case .checklist: lines.append(pad + (b.checked ? "☑ " : "☐ ") + b.text)
            case .image: lines.append("[Image]")
            case .attachment: lines.append("[\(b.attachment ?? "Attachment")]")
            default: lines.append(b.text)
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Adds another document's lines at the end (Siri's and Claude's "append"); its title line becomes body text.
    public mutating func append(_ other: NoteDocument) {
        var incoming = other.blocks
        if blocks.isEmpty {
            blocks = incoming
            if let i = blocks.firstIndex(where: { !$0.kind.isAttachment }), blocks[i].kind == .body { blocks[i].kind = .title }
            return
        }
        for i in incoming.indices where incoming[i].kind == .title { incoming[i].kind = .body }
        if let last = blocks.last, last.text.isEmpty, !last.kind.isAttachment, last.kind != .title { blocks.removeLast() }
        blocks.append(contentsOf: incoming)
    }
}
