import Foundation

/// A forgiving DOM built from `HTMLText`'s tokens: enough structure for the reader extraction. Scripts, styles and
/// comments are already gone; unclosed paragraphs and list items close themselves, stray closing tags are ignored.
final class HTMLNode {
    let tag: String
    var attrs: [String: String]
    var children: [HTMLNode] = []
    weak var parent: HTMLNode?
    /// Text nodes only.
    var text: String

    init(tag: String, attrs: [String: String] = [:], text: String = "") {
        self.tag = tag
        self.attrs = attrs
        self.text = text
    }

    var isText: Bool { tag == "#text" }

    func append(_ child: HTMLNode) {
        child.parent = self
        children.append(child)
    }

    func remove() {
        guard let parent else { return }
        parent.children.removeAll { $0 === self }
        self.parent = nil
    }

    /// The visible text, whitespace collapsed.
    var innerText: String { HTMLText.collapse(rawText) }

    var rawText: String {
        if isText { return text }
        var out = ""
        collectText(&out)
        return out
    }

    private func collectText(_ out: inout String) {
        for c in children {
            if c.isText { out += c.text } else {
                if c.tag == "br" { out += " " }
                c.collectText(&out)
                if HTMLTree.blockTags.contains(c.tag) { out += " " }
            }
        }
    }

    func descendants(_ tags: Set<String>) -> [HTMLNode] {
        var out: [HTMLNode] = []
        var stack = Array(children.reversed())
        while let n = stack.popLast() {
            if tags.contains(n.tag) { out.append(n) }
            stack.append(contentsOf: n.children.reversed())
        }
        return out
    }

    func first(_ tag: String) -> HTMLNode? {
        var stack = Array(children.reversed())
        while let n = stack.popLast() {
            if n.tag == tag { return n }
            stack.append(contentsOf: n.children.reversed())
        }
        return nil
    }

    var classAndID: String { ((attrs["class"] ?? "") + " " + (attrs["id"] ?? "")).lowercased() }
}

enum HTMLTree {
    static let voidTags: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param",
                                        "source", "track", "wbr", "keygen"]
    static let blockTags: Set<String> = [
        "address", "article", "aside", "blockquote", "dd", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer",
        "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "nav", "ol", "p", "pre", "section",
        "table", "tbody", "thead", "tfoot", "tr", "td", "th", "ul", "details", "summary",
    ]
    /// Opening one of these closes an open `<p>`.
    private static let closesParagraph: Set<String> = [
        "address", "article", "aside", "blockquote", "div", "dl", "fieldset", "figure", "footer", "form", "h1", "h2", "h3",
        "h4", "h5", "h6", "header", "hr", "main", "nav", "ol", "p", "pre", "section", "table", "ul", "details",
    ]

    static func parse(_ html: String) -> HTMLNode {
        let root = HTMLNode(tag: "#root")
        var stack: [HTMLNode] = [root]
        func close(_ name: String, stopAt barriers: Set<String> = []) {
            guard let i = stack.lastIndex(where: { $0.tag == name }), i > 0 else { return }
            if !barriers.isEmpty, stack[(i + 1)...].contains(where: { barriers.contains($0.tag) }) { return }
            stack.removeSubrange(i...)
        }
        for token in HTMLText.tokenize(html) {
            switch token {
            case .text(let s):
                guard !s.isEmpty else { continue }
                if let last = stack.last!.children.last, last.isText {
                    last.text += s
                } else {
                    stack.last!.append(HTMLNode(tag: "#text", text: s))
                }
            case .open(let name, let attrs):
                // dropped wholesale with their content (the tokenizer already skipped the body of raw-text tags)
                if ["script", "style", "noscript", "template", "svg", "iframe"].contains(name) { continue }
                if closesParagraph.contains(name) { close("p", stopAt: ["div", "article", "section", "td", "li", "blockquote"]) }
                if name == "li" { close("li", stopAt: ["ul", "ol"]) }
                if name == "dt" || name == "dd" { close("dt", stopAt: ["dl"]); close("dd", stopAt: ["dl"]) }
                if name == "tr" { close("tr", stopAt: ["table"]) }
                if name == "td" || name == "th" { close("td", stopAt: ["tr"]); close("th", stopAt: ["tr"]) }
                let node = HTMLNode(tag: name, attrs: attrs)
                stack.last!.append(node)
                if !voidTags.contains(name) { stack.append(node) }
            case .close(let name):
                if ["script", "style", "noscript", "template", "svg", "iframe"].contains(name) { continue }
                close(name)
            }
        }
        return root
    }

    /// Escapes text for HTML.
    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            default: out.append(ch)
            }
        }
        return out
    }

    static func escapeAttribute(_ s: String) -> String {
        escape(s).replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// `<meta>` tags by name or property (Open Graph, Twitter cards, author…). Keys are lowercased.
public struct MetaTags: Sendable {
    public private(set) var pairs: [(key: String, value: String)] = []

    public static func parse(_ html: String) -> MetaTags {
        var tags = MetaTags()
        for t in HTMLText.tokenize(html) {
            guard case .open("meta", let attrs) = t else { continue }
            guard let key = attrs["property"] ?? attrs["name"] ?? attrs["itemprop"], let value = attrs["content"] else { continue }
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !v.isEmpty else { continue }
            tags.pairs.append((key.lowercased(), v))
        }
        return tags
    }

    public func first(_ key: String) -> String? {
        let k = key.lowercased()
        return pairs.first { $0.key == k }?.value
    }

    public func all(_ key: String) -> [String] {
        let k = key.lowercased()
        return pairs.filter { $0.key == k }.map(\.value)
    }

    /// The first of several keys that is present.
    public func first(of keys: [String]) -> String? {
        for k in keys { if let v = first(k) { return v } }
        return nil
    }
}

/// What a page says about itself: title, author, date, site, lead image (Open Graph, JSON-LD, plain HTML).
public struct PageMetadata: Equatable, Sendable {
    public var title: String?
    public var author: String?
    public var siteName: String?
    public var published: Date?
    public var image: URL?
    public var description: String?
    public var canonical: URL?
    public var language: String?

    public static func parse(_ html: String, url: URL) -> PageMetadata {
        let meta = MetaTags.parse(html)
        let ld = JSONLD.article(in: html)
        var m = PageMetadata()
        var titleTag: String?
        var timeTag: String?
        var canonical: String?
        var h1: String?
        var inTitle = false
        var inH1 = false
        var buffer = ""
        for t in HTMLText.tokenize(html) {
            switch t {
            case .open("html", let a): m.language = a["lang"]?.split(separator: "-").first.map(String.init) ?? m.language
            case .open("title", _): inTitle = true; buffer = ""
            case .close("title"): if titleTag == nil { titleTag = HTMLText.collapse(buffer) }; inTitle = false
            case .open("h1", _): if h1 == nil { inH1 = true; buffer = "" }
            case .close("h1"): if inH1 { h1 = HTMLText.collapse(buffer); inH1 = false }
            case .open("time", let a): if timeTag == nil { timeTag = a["datetime"] }
            case .open("link", let a):
                if canonical == nil, (a["rel"] ?? "").lowercased().split(separator: " ").contains("canonical") { canonical = a["href"] }
            case .text(let s): if inTitle || inH1 { buffer += s }
            default: break
            }
        }
        m.title = clean(meta.first(of: ["og:title", "twitter:title"]) ?? ld.headline ?? titleTag.map(stripSiteSuffix) ?? h1)
        // JSON-LD's headline is the article's own title; the Open Graph one sometimes carries the site name
        if let headline = clean(ld.headline), meta.first("og:title") == nil { m.title = headline }
        m.author = clean(meta.first(of: ["author", "article:author", "parsely-author", "sailthru.author", "dc.creator"]).flatMap {
            $0.hasPrefix("http") ? nil : $0
        } ?? ld.author)
        m.siteName = clean(meta.first(of: ["og:site_name", "application-name"]) ?? ld.publisher)
            ?? url.host?.lowercased().replacingOccurrences(of: "www.", with: "")
        m.published = (meta.first(of: ["article:published_time", "og:published_time", "datepublished", "date", "dc.date",
                                        "parsely-pub-date", "sailthru.date"]) ?? ld.datePublished ?? timeTag).flatMap(SavedDates.parse)
        m.image = (meta.first(of: ["og:image:secure_url", "og:image", "og:image:url", "twitter:image", "twitter:image:src"]) ?? ld.image)
            .flatMap { HTMLText.resolve($0, base: url) }
        m.description = clean(meta.first(of: ["og:description", "description", "twitter:description"]))
        m.canonical = (canonical ?? meta.first("og:url")).flatMap { HTMLText.resolve($0, base: url) }
        return m
    }

    static func clean(_ s: String?) -> String? {
        guard let s else { return nil }
        let t = HTMLText.collapse(HTMLText.decodeEntities(s))
        return t.isEmpty ? nil : t
    }

    /// "The story | Site" → "The story" (only when the rest is short, like a site name).
    static func stripSiteSuffix(_ title: String) -> String {
        for sep in [" | ", " - ", " — ", " – ", " · ", " :: "] {
            if let r = title.range(of: sep, options: .backwards) {
                let head = String(title[..<r.lowerBound]), tail = title[r.upperBound...]
                if tail.count <= 40 && head.count >= 10 { return head }
            }
        }
        return title
    }
}

/// The schema.org article in a page's `application/ld+json` scripts.
enum JSONLD {
    struct Article {
        var headline: String?
        var author: String?
        var datePublished: String?
        var image: String?
        var publisher: String?
    }

    private static let articleTypes: Set<String> = [
        "article", "newsarticle", "blogposting", "reportagenewsarticle", "techarticle", "scholarlyarticle", "socialmediaposting",
        "analysisnewsarticle", "opinionnewsarticle", "webpage", "videoobject",
    ]

    static func scripts(in html: String) -> [String] {
        var out: [String] = []
        let pattern = #"<script[^>]*type\s*=\s*["']?application/ld\+json["']?[^>]*>([\s\S]*?)</script>"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges > 1 {
            out.append(ns.substring(with: m.range(at: 1)))
        }
        return out
    }

    static func article(in html: String) -> Article {
        var best: [String: Any]?
        var bestRank = Int.max
        for script in scripts(in: html) {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(script.utf8)) else { continue }
            for node in flatten(obj) {
                let types = typeNames(node["@type"])
                guard let rank = types.compactMap({ t -> Int? in
                    guard articleTypes.contains(t) else { return nil }
                    return t == "webpage" ? 2 : t == "videoobject" ? 1 : 0
                }).min() else { continue }
                if rank < bestRank { best = node; bestRank = rank }
            }
        }
        guard let node = best else { return Article() }
        var a = Article()
        a.headline = (node["headline"] as? String) ?? (node["name"] as? String)
        a.author = name(node["author"]) ?? name(node["creator"])
        a.datePublished = (node["datePublished"] as? String) ?? (node["dateCreated"] as? String) ?? (node["uploadDate"] as? String)
        a.image = url(node["image"]) ?? url(node["thumbnailUrl"])
        a.publisher = name(node["publisher"])
        return a
    }

    private static func flatten(_ obj: Any) -> [[String: Any]] {
        if let arr = obj as? [Any] { return arr.flatMap(flatten) }
        guard let dict = obj as? [String: Any] else { return [] }
        var out = [dict]
        if let graph = dict["@graph"] { out += flatten(graph) }
        return out
    }

    private static func typeNames(_ v: Any?) -> [String] {
        if let s = v as? String { return [s.lowercased()] }
        if let a = v as? [Any] { return a.compactMap { ($0 as? String)?.lowercased() } }
        return []
    }

    private static func name(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let d = v as? [String: Any] { return d["name"] as? String }
        if let a = v as? [Any] {
            let names = a.compactMap { name($0) }
            return names.isEmpty ? nil : names.joined(separator: ", ")
        }
        return nil
    }

    private static func url(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let d = v as? [String: Any] { return (d["url"] as? String) ?? (d["contentUrl"] as? String) }
        if let a = v as? [Any] { return a.lazy.compactMap { url($0) }.first }
        return nil
    }
}

/// Dates as pages write them: ISO 8601 with or without time, fractions or zone; Unix seconds.
public enum SavedDates {
    public static func parse(_ raw: String) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Double(s) {
            return Date(timeIntervalSince1970: n > 100_000_000_000 ? n / 1000 : n)
        }
        let iso = ISO8601DateFormatter()
        for opts: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]] {
            iso.formatOptions = opts
            if let d = iso.date(from: s) { return d }
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd'T'HH:mm:ss.SSSZ", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mmZ",
                       "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd", "EEE, dd MMM yyyy HH:mm:ss Z", "MMMM d, yyyy"] {
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        if s.count >= 10, let d = { () -> Date? in f.dateFormat = "yyyy-MM-dd"; return f.date(from: String(s.prefix(10))) }() { return d }
        return nil
    }
}
