import Foundation

/// The Markdown a note is stored as (`Documents/Notes/<title>.md`): one line per block, so the file reads as the note
/// does in the Files app and in any text editor, and what it writes reads back exactly.
///
/// - `# ` title, `## ` heading, `### ` subheading (more `#`s read as a subheading), `> ` quote.
/// - `- ` bullet, `1. ` numbered, `- [ ] ` / `- [x] ` checklist; 4 spaces per nesting level.
/// - A run of monospaced lines sits in a ``` fence.
/// - `**bold**`, `*italic*`, `<u>underline</u>`, `~~strikethrough~~`, `[text](address)`; markers are toggles, every
///   line ends with all of them closed; literal `\ * ~ ` [ ] <` are backslash-escaped.
/// - Attachments are lines of their own pointing into the note's attachments folder:
///   `![name](_Attachments/<note id>/<file>)` (picture) or `[name](_Attachments/<note id>/<file>)` (any file).
public enum NoteMarkdown {
    public static let attachmentsFolder = "_Attachments"
    static let indentUnit = "    "

    // MARK: Writing

    /// `attachmentsPath`: the note's attachments folder relative to the note's file (no trailing slash).
    public static func render(_ document: NoteDocument, attachmentsPath: String) -> String {
        let blocks = document.normalized().blocks
        let numbers = numbering(blocks)
        var out = ""
        var i = 0
        while i < blocks.count {
            let b = blocks[i]
            if b.kind == .monospaced {
                var lines: [String] = []
                while i < blocks.count, blocks[i].kind == .monospaced {
                    lines.append(blocks[i].text)
                    i += 1
                }
                let longest = lines.map(longestBacktickRun).max() ?? 0
                let fence = String(repeating: "`", count: max(3, longest + 1))
                out += fence + "\n" + lines.map { $0 + "\n" }.joined() + fence + "\n"
                continue
            }
            out += line(b, number: numbers[i], attachmentsPath: attachmentsPath) + "\n"
            i += 1
        }
        return out
    }

    private static func line(_ b: NoteBlock, number: Int?, attachmentsPath: String) -> String {
        let pad = String(repeating: indentUnit, count: b.indent)
        switch b.kind {
        case .title: return "# " + inline(b.runs)
        case .heading: return "## " + inline(b.runs)
        case .subheading: return "### " + inline(b.runs)
        case .quote: return "> " + inline(b.runs)
        case .bulleted: return pad + "- " + inline(b.runs)
        case .numbered: return pad + "\(number ?? 1). " + inline(b.runs)
        case .checklist: return pad + (b.checked ? "- [x] " : "- [ ] ") + inline(b.runs)
        case .image, .attachment:
            let name = b.attachment ?? ""
            let target = (attachmentsPath.isEmpty ? "" : attachmentsPath + "/") + encodeName(name)
            return (b.kind == .image ? "!" : "") + "[" + escape(name) + "](" + target + ")"
        case .body, .monospaced:
            return escapeLineStart(inline(b.runs))
        }
    }

    /// The number each numbered item shows: counted per nesting level, restarting after any other kind of line.
    static func numbering(_ blocks: [NoteBlock]) -> [Int?] {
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

    private enum Marker: CaseIterable {
        case underline, strike, bold, italic

        var open: String {
            switch self {
            case .underline: return "<u>"
            case .strike: return "~~"
            case .bold: return "**"
            case .italic: return "*"
            }
        }

        var close: String { self == .underline ? "</u>" : open }

        func on(_ r: NoteRun) -> Bool {
            switch self {
            case .underline: return r.underline
            case .strike: return r.strikethrough
            case .bold: return r.bold
            case .italic: return r.italic
            }
        }
    }

    /// Styled runs as Markdown; links group the runs that share an address.
    static func inline(_ runs: [NoteRun]) -> String {
        var out = ""
        var i = 0
        while i < runs.count {
            if let link = runs[i].link {
                var group: [NoteRun] = []
                while i < runs.count, runs[i].link == link {
                    group.append(runs[i])
                    i += 1
                }
                out += "[" + styled(group) + "](" + encodeLink(link) + ")"
            } else {
                var group: [NoteRun] = []
                while i < runs.count, runs[i].link == nil {
                    group.append(runs[i])
                    i += 1
                }
                out += styled(group)
            }
        }
        return out
    }

    /// Runs with their style markers: opened in a fixed order, closed innermost first, all closed at the end.
    private static func styled(_ runs: [NoteRun]) -> String {
        var out = ""
        var open: [Marker] = []
        for run in runs {
            let wanted = Marker.allCases.filter { $0.on(run) }
            if let firstGone = open.firstIndex(where: { !wanted.contains($0) }) {
                for m in open[firstGone...].reversed() { out += m.close }
                open.removeSubrange(firstGone...)
            }
            for m in wanted where !open.contains(m) {
                out += m.open
                open.append(m)
            }
            out += escape(run.text)
        }
        for m in open.reversed() { out += m.close }
        return out
    }

    private static let escaped: Set<Character> = ["\\", "*", "~", "`", "[", "]", "<"]

    static func escape(_ s: String) -> String {
        var out = ""
        for ch in s {
            if escaped.contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    /// A body line that would read back as another kind of line gets its first marker escaped.
    private static func escapeLineStart(_ s: String) -> String {
        let lead = s.prefix { $0 == " " || $0 == "\t" }
        let rest = s.dropFirst(lead.count)
        guard let first = rest.first else { return s }
        if first == "#" || first == ">" { return lead + "\\" + rest }
        if first == "-" || first == "+" {
            let after = rest.dropFirst()
            if after.isEmpty || after.first == " " { return lead + "\\" + rest }
        }
        if first.isASCII, first.isNumber {
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            let after = rest.dropFirst(digits.count)
            if let mark = after.first, mark == "." || mark == ")" {
                let tail = after.dropFirst()
                if tail.isEmpty || tail.first == " " { return lead + digits + "\\" + after }
            }
        }
        return s
    }

    private static func longestBacktickRun(_ s: String) -> Int {
        var best = 0
        var run = 0
        for ch in s {
            run = ch == "`" ? run + 1 : 0
            best = max(best, run)
        }
        return best
    }

    private static let nameAllowed: CharacterSet = {
        var s = CharacterSet.alphanumerics
        s.insert(charactersIn: "-._~")
        return s
    }()

    static func encodeName(_ name: String) -> String {
        name.addingPercentEncoding(withAllowedCharacters: nameAllowed) ?? name
    }

    static func encodeLink(_ url: String) -> String {
        url.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
    }

    static func decodeLink(_ url: String) -> String {
        url.replacingOccurrences(of: "%20", with: " ").replacingOccurrences(of: "%28", with: "(").replacingOccurrences(of: "%29", with: ")")
    }

    // MARK: Reading

    public static func parse(_ markdown: String) -> NoteDocument {
        var text = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if text.hasSuffix("\n") { text.removeLast() }
        if text.isEmpty { return NoteDocument() }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [NoteBlock] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if let fence = fenceLength(line) {
                var j = i + 1
                var body: [String] = []
                var closed = false
                while j < lines.count {
                    if let f = fenceLength(lines[j]), f >= fence, lines[j].trimmingCharacters(in: .whitespaces).allSatisfy({ $0 == "`" }) {
                        closed = true
                        break
                    }
                    body.append(lines[j])
                    j += 1
                }
                for l in body { blocks.append(NoteBlock(kind: .monospaced, runs: l.isEmpty ? [] : [NoteRun(l)])) }
                i = closed ? j + 1 : j
                continue
            }
            blocks.append(block(line))
            i += 1
        }
        return NoteDocument(blocks: blocks).normalized()
    }

    private static func fenceLength(_ line: String) -> Int? {
        let t = line.drop { $0 == " " }
        let n = t.prefix { $0 == "`" }.count
        return n >= 3 ? n : nil
    }

    private static func block(_ line: String) -> NoteBlock {
        var spaces = 0
        for ch in line {
            if ch == " " { spaces += 1 } else if ch == "\t" { spaces += 4 } else { break }
        }
        let rest = Substring(line.drop { $0 == " " || $0 == "\t" })
        let level = (spaces + 3) / 4

        if spaces == 0 {
            if rest.hasPrefix("#") {
                let hashes = rest.prefix { $0 == "#" }.count
                let after = rest.dropFirst(hashes)
                if after.isEmpty || after.first == " " {
                    let kind: NoteBlockKind = hashes == 1 ? .title : hashes == 2 ? .heading : .subheading
                    return NoteBlock(kind: kind, runs: parseInline(String(after.dropFirst())))
                }
            }
            if rest.hasPrefix(">") {
                var after = rest.dropFirst()
                if after.first == " " { after = after.dropFirst() }
                return NoteBlock(kind: .quote, runs: parseInline(String(after)))
            }
            if let a = attachmentLine(rest) { return a }
        }
        if let first = rest.first, first == "-" || first == "*" || first == "+" {
            let after = rest.dropFirst()
            if after.isEmpty || after.first == " " {
                let content = after.dropFirst()
                for (box, checked) in [("[ ]", false), ("[x]", true), ("[X]", true)] where content.hasPrefix(box) {
                    let tail = content.dropFirst(box.count)
                    if tail.isEmpty || tail.first == " " {
                        return NoteBlock(kind: .checklist, runs: parseInline(String(tail.dropFirst())), indent: level, checked: checked)
                    }
                }
                return NoteBlock(kind: .bulleted, runs: parseInline(String(content)), indent: level)
            }
        }
        if let first = rest.first, first.isASCII, first.isNumber {
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            let after = rest.dropFirst(digits.count)
            if digits.count <= 9, let mark = after.first, mark == "." || mark == ")" {
                let tail = after.dropFirst()
                if tail.isEmpty || tail.first == " " {
                    return NoteBlock(kind: .numbered, runs: parseInline(String(tail.dropFirst())), indent: level)
                }
            }
        }
        return NoteBlock(kind: .body, runs: parseInline(line))
    }

    /// `![name](…/_Attachments/<id>/<file>)` or `[name](…/_Attachments/<id>/<file>)` alone on its line.
    private static func attachmentLine(_ s: Substring) -> NoteBlock? {
        let image = s.hasPrefix("![")
        guard image || s.hasPrefix("[") else { return nil }
        guard s.hasSuffix(")"), let open = s.range(of: "](", options: .backwards) else { return nil }
        let target = String(s[open.upperBound..<s.index(before: s.endIndex)])
        guard target.contains(attachmentsFolder + "/"), !target.contains(" ") else { return nil }
        let file = target.split(separator: "/").last.map(String.init) ?? ""
        guard let decoded = file.removingPercentEncoding, let name = safeAttachmentName(decoded) else { return nil }
        return NoteBlock(kind: image ? .image : .attachment, attachment: name)
    }

    /// An attachment name is one plain file name inside the note's folder: never empty, never a path ("/" or "\"),
    /// never "." or "..", never hidden, no NUL. Anything else is refused (nil), so a crafted file cannot point outside.
    public static func safeAttachmentName(_ name: String) -> String? {
        guard !name.isEmpty, name.utf8.count <= 255, !name.hasPrefix("."), name != "..",
              !name.contains("/"), !name.contains("\\"), !name.contains("\u{0}") else { return nil }
        return name
    }

    private struct Style {
        var bold = false, italic = false, underline = false, strike = false
    }

    /// Toggle markers, escapes, `<u>…</u>`, `[text](address)` (and `![alt](address)` read as a link).
    static func parseInline(_ s: String) -> [NoteRun] {
        var runs: [NoteRun] = []
        parseInline(Array(s), link: nil, into: &runs)
        return NoteDocument(blocks: [NoteBlock(kind: .body, runs: runs)]).normalized().blocks[0].runs
    }

    private static func parseInline(_ chars: [Character], link: String?, into runs: inout [NoteRun]) {
        var style = Style()
        var buffer = ""
        func flush() {
            guard !buffer.isEmpty else { return }
            runs.append(NoteRun(buffer, bold: style.bold, italic: style.italic, underline: style.underline,
                                strikethrough: style.strike, link: link))
            buffer = ""
        }
        func starts(_ p: String, at i: Int) -> Bool {
            let p = Array(p)
            guard i + p.count <= chars.count else { return false }
            return Array(chars[i..<(i + p.count)]) == p
        }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count, chars[i + 1].isASCII, chars[i + 1].isPunctuation || chars[i + 1].isSymbol {
                buffer.append(chars[i + 1])
                i += 2
                continue
            }
            if c == "*" {
                flush()
                if starts("**", at: i) {
                    style.bold.toggle()
                    i += 2
                } else {
                    style.italic.toggle()
                    i += 1
                }
                continue
            }
            if starts("~~", at: i) {
                flush()
                style.strike.toggle()
                i += 2
                continue
            }
            if starts("<u>", at: i) {
                flush()
                style.underline = true
                i += 3
                continue
            }
            if starts("</u>", at: i) {
                flush()
                style.underline = false
                i += 4
                continue
            }
            if link == nil, c == "[" || (c == "!" && starts("![", at: i)),
               let found = linkAt(chars, i + (c == "!" ? 1 : 0)) {
                flush()
                var inner: [NoteRun] = []
                parseInline(found.text, link: decodeLink(found.target), into: &inner)
                for r in inner {
                    var r = r
                    r.bold = r.bold || style.bold
                    r.italic = r.italic || style.italic
                    r.underline = r.underline || style.underline
                    r.strikethrough = r.strikethrough || style.strike
                    runs.append(r)
                }
                i = found.end
                continue
            }
            buffer.append(c)
            i += 1
        }
        flush()
    }

    /// `[text](target)` starting at `i` (on the `[`): the text, the target and the index after `)`.
    private static func linkAt(_ chars: [Character], _ i: Int) -> (text: [Character], target: String, end: Int)? {
        guard i < chars.count, chars[i] == "[" else { return nil }
        var j = i + 1
        var depth = 0
        while j < chars.count {
            if chars[j] == "\\" { j += 2; continue }
            if chars[j] == "[" { depth += 1 }
            if chars[j] == "]" {
                if depth == 0 { break }
                depth -= 1
            }
            j += 1
        }
        guard j < chars.count, j + 1 < chars.count, chars[j + 1] == "(" else { return nil }
        var k = j + 2
        while k < chars.count, chars[k] != ")", chars[k] != " " { k += 1 }
        guard k < chars.count, chars[k] == ")", k > j + 2 else { return nil }
        return (Array(chars[(i + 1)..<j]), String(chars[(j + 2)..<k]), k + 1)
    }
}

/// What a note file says about the note besides its text: the front matter between `---` lines.
public struct NoteMeta: Equatable, Sendable {
    public var id: UUID?
    public var created: Date?
    public var modified: Date?
    public var pinned: Bool
    public var locked: Bool
    /// Recently Deleted only: when, and the folder it was in.
    public var deletedAt: Date?
    public var deletedFrom: String?

    public init(id: UUID? = nil, created: Date? = nil, modified: Date? = nil, pinned: Bool = false, locked: Bool = false,
                deletedAt: Date? = nil, deletedFrom: String? = nil) {
        self.id = id
        self.created = created
        self.modified = modified
        self.pinned = pinned
        self.locked = locked
        self.deletedAt = deletedAt
        self.deletedFrom = deletedFrom
    }
}

/// A note file: front matter, then the Markdown body.
public enum NoteFileFormat {
    public static func write(meta: NoteMeta, body: String) -> String {
        var lines = ["---"]
        if let id = meta.id { lines.append("id: \(id.uuidString)") }
        if let d = meta.created { lines.append("created: \(NoteDates.string(d))") }
        if let d = meta.modified { lines.append("modified: \(NoteDates.string(d))") }
        if meta.pinned { lines.append("pinned: true") }
        if meta.locked { lines.append("locked: true") }
        if let d = meta.deletedAt { lines.append("deleted: \(NoteDates.string(d))") }
        if let f = meta.deletedFrom { lines.append("folder: \(f)") }
        lines.append("---")
        return lines.joined(separator: "\n") + "\n" + body
    }

    /// A file with no front matter is an unlocked note. One whose front matter never closes, or whose `locked`
    /// says anything but `false`, is locked: a note is never shown unlocked by mistake.
    public enum FrontMatter: Sendable { case none, closed, unclosed }

    public static func read(_ text: String) -> (meta: NoteMeta, body: String, frontMatter: FrontMatter) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var t = Substring(normalized)
        if t.hasPrefix("\u{FEFF}") { t = t.dropFirst() }
        guard t.hasPrefix("---\n") || t == "---" else { return (NoteMeta(), String(t), .none) }
        let lines = t.split(separator: "\n", omittingEmptySubsequences: false)
        guard let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else {
            return (NoteMeta(locked: true), String(t), .unclosed)
        }
        var meta = NoteMeta()
        for line in lines[1..<end] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "id": meta.id = UUID(uuidString: value)
            case "created": meta.created = ISODate.parse(value)
            case "modified": meta.modified = ISODate.parse(value)
            case "pinned": meta.pinned = value.lowercased() == "true"
            case "locked": meta.locked = value.lowercased() != "false"
            case "deleted": meta.deletedAt = ISODate.parse(value)
            case "folder": meta.deletedFrom = value.isEmpty ? nil : value
            default: continue
            }
        }
        let body = lines[(end + 1)...].joined(separator: "\n")
        return (meta, body, .closed)
    }
}

/// Note dates in files: whole seconds, UTC (`2026-12-10T09:00:00Z`).
enum NoteDates {
    static func string(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}
