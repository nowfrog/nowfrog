import Foundation

/// The readable part of a page: clean HTML (site styling, scripts, menus and comments gone), its text and images.
public struct ReadableArticle: Equatable, Sendable {
    /// Paragraphs, headings, lists, quotes, figures and links; absolute addresses; no classes or styles.
    public var html: String
    /// One line per block.
    public var text: String
    /// Article images, absolute, in order, without duplicates.
    public var images: [URL]
    public var wordCount: Int
}

/// A readability-style extractor (after Mozilla's Readability): paragraphs score their ancestors by length and
/// commas, ancestors are weighted by tag and by class names ("content", "article" up; "sidebar", "comment" down),
/// the best candidate wins after a link-density penalty, and its siblings with enough content join it.
public enum Readability {
    static let unlikely = try! NSRegularExpression(pattern:
        #"-ad-|ai2html|banner|breadcrumb|byline|combx|comment|community|cover-wrap|disqus|extra|footer|gdpr|header|legends|menu|related|remark|replies|rss|shoutbox|sidebar|skyscraper|social|sponsor|supplemental|ad-break|agegate|pagination|pager|popup|yom-remote|share|sharing|newsletter|subscribe|cookie|promo|signup|navbar|author-bio|tags"#,
        options: [.caseInsensitive])
    static let maybe = try! NSRegularExpression(pattern: #"and|article|body|column|content|main|shadow"#, options: [.caseInsensitive])
    static let positive = try! NSRegularExpression(pattern:
        #"article|body|content|entry|hentry|h-entry|main|page|post|text|blog|story"#, options: [.caseInsensitive])
    static let negative = try! NSRegularExpression(pattern:
        #"-ad-|hidden|^hid$| hid$| hid |^hid |banner|combx|comment|com-|contact|foot|footer|footnote|gdpr|masthead|media|meta|outbrain|promo|related|scroll|share|shoutbox|sidebar|skyscraper|sponsor|shopping|tags|tool|widget"#,
        options: [.caseInsensitive])

    private static let removedTags: Set<String> = [
        "head", "title", "meta", "link", "nav", "aside", "footer", "form", "button", "select", "input", "textarea", "object",
        "embed", "canvas", "dialog", "menu", "label",
    ]
    private static let unlikelyRoles: Set<String> = ["menu", "menubar", "complementary", "navigation", "alert", "alertdialog", "dialog"]
    private static let divToParagraph: Set<String> = ["blockquote", "dl", "div", "img", "ol", "p", "pre", "table", "ul", "figure", "section", "article", "h1", "h2", "h3", "h4", "h5", "h6"]

    /// nil when the page has no readable article (an app shell, a login wall, a list of links).
    public static func extract(_ html: String, url: URL, title: String? = nil) -> ReadableArticle? {
        guard !html.isEmpty else { return nil }
        var fallback: ReadableArticle?
        for strict in [true, false] {
            let root = HTMLTree.parse(html)
            prepare(root, strict: strict)
            guard let content = grab(root) else { continue }
            let article = serialize(content, base: url, title: title)
            if article.text.count >= 500 { return article }
            if fallback == nil || article.text.count > fallback!.text.count { fallback = article }
        }
        guard let fallback, fallback.text.count >= 140 else { return nil }
        return fallback
    }

    // MARK: Preparing

    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static func prepare(_ root: HTMLNode, strict: Bool) {
        var stack = [root]
        while let node = stack.popLast() {
            for child in node.children where !child.isText {
                if shouldRemove(child, strict: strict) {
                    child.remove()
                } else {
                    stack.append(child)
                }
            }
        }
    }

    private static func shouldRemove(_ n: HTMLNode, strict: Bool) -> Bool {
        if removedTags.contains(n.tag) { return true }
        if n.tag == "header" && n.innerText.count < 300 { return true }
        if let role = n.attrs["role"]?.lowercased(), unlikelyRoles.contains(role) { return true }
        if n.attrs["hidden"] != nil || n.attrs["aria-hidden"] == "true" && n.tag != "img" { return true }
        if let style = n.attrs["style"]?.lowercased().replacingOccurrences(of: " ", with: ""),
           style.contains("display:none") || style.contains("visibility:hidden") { return true }
        guard strict, !["body", "html", "article", "main", "a", "#root"].contains(n.tag) else { return false }
        let names = n.classAndID
        guard names.trimmingCharacters(in: .whitespaces).count > 0 else { return false }
        return matches(unlikely, names) && !matches(maybe, names)
    }

    // MARK: Scoring

    private static func classWeight(_ n: HTMLNode) -> Double {
        var w = 0.0
        for value in [n.attrs["class"], n.attrs["id"]] {
            guard let v = value, !v.isEmpty else { continue }
            if matches(negative, v) { w -= 25 }
            if matches(positive, v) { w += 25 }
        }
        return w
    }

    private static func tagWeight(_ tag: String) -> Double {
        switch tag {
        case "div": return 5
        case "pre", "td", "blockquote": return 3
        case "address", "ol", "ul", "dl", "dd", "dt", "li", "form": return -3
        case "h1", "h2", "h3", "h4", "h5", "h6", "th": return -5
        default: return 0
        }
    }

    static func linkDensity(_ n: HTMLNode) -> Double {
        let total = n.innerText.count
        guard total > 0 else { return 0 }
        let linked = n.descendants(["a"]).reduce(0) { $0 + $1.innerText.count }
        return Double(linked) / Double(total)
    }

    private static func hasBlockChild(_ n: HTMLNode) -> Bool {
        !n.descendants(divToParagraph).isEmpty
    }

    private static func grab(_ root: HTMLNode) -> HTMLNode? {
        var scores: [ObjectIdentifier: Double] = [:]
        var candidates: [HTMLNode] = []
        var scorable: [HTMLNode] = root.descendants(["p", "pre", "td"])
        scorable += root.descendants(["div"]).filter { !hasBlockChild($0) }
        for node in scorable {
            let text = node.innerText
            guard text.count >= 25 else { continue }
            var score = 1.0
            score += Double(text.filter { $0 == "," || $0 == "，" }.count)
            score += min(Double(text.count / 100), 3)
            var ancestor = node.parent
            var level = 0
            while let a = ancestor, a.tag != "#root", level < 5 {
                let id = ObjectIdentifier(a)
                if scores[id] == nil {
                    scores[id] = tagWeight(a.tag) + classWeight(a)
                    candidates.append(a)
                }
                let divider = level == 0 ? 1.0 : level == 1 ? 2.0 : Double(level) * 3
                scores[id]! += score / divider
                ancestor = a.parent
                level += 1
            }
        }
        guard !candidates.isEmpty else { return nil }
        var best: HTMLNode?
        var bestScore = -Double.infinity
        for c in candidates {
            let s = scores[ObjectIdentifier(c)]! * (1 - linkDensity(c))
            scores[ObjectIdentifier(c)] = s
            if s > bestScore { best = c; bestScore = s }
        }
        guard let top = best else { return nil }
        // siblings that belong to the article (a lead paragraph outside the main box, a second content box)
        guard let parent = top.parent, parent.tag != "#root" else { return top }
        let threshold = max(10, bestScore * 0.2)
        let container = HTMLNode(tag: "div")
        for sibling in parent.children where !sibling.isText {
            var keep = sibling === top
            if !keep, let s = scores[ObjectIdentifier(sibling)], s >= threshold { keep = true }
            if !keep, sibling.tag == "p" {
                let text = sibling.innerText
                let density = linkDensity(sibling)
                if text.count > 80 && density < 0.25 { keep = true }
                if text.count > 0 && text.count <= 80 && density == 0 && text.range(of: #"\.( |$)"#, options: .regularExpression) != nil { keep = true }
            }
            if keep { container.children.append(sibling) }
        }
        return container.children.count == 1 ? top : container
    }

    // MARK: Writing

    private struct Writer {
        let base: URL
        let title: String?
        var html = ""
        var images: [URL] = []

        static let blocks: Set<String> = ["p", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li", "blockquote", "pre", "figure",
                                          "figcaption", "table", "thead", "tbody", "tr", "td", "th", "dl", "dt", "dd", "hr"]
        static let inline: Set<String> = ["em", "strong", "code", "sup", "sub", "small", "mark", "s", "u", "abbr", "q", "cite", "time", "kbd", "del", "ins"]

        mutating func write(_ n: HTMLNode, inPre: Bool = false) {
            if n.isText {
                html += HTMLTree.escape(inPre ? n.text : collapseKeepingEdges(n.text))
                return
            }
            switch n.tag {
            case "img":
                if let url = Readability.imageURL(n.attrs, base: base) {
                    if !images.contains(url) { images.append(url) }
                    html += "<img src=\"\(HTMLTree.escapeAttribute(url.absoluteString))\" alt=\"\(HTMLTree.escapeAttribute(HTMLText.collapse(n.attrs["alt"] ?? "")))\">"
                }
            case "picture":
                // the <img> inside carries the choice
                if let img = n.first("img") { write(img) }
            case "br": html += "<br>"
            case "hr": html += "<hr>"
            case "h1":
                let text = n.innerText
                if let title, SearchIndex.fold(text) == SearchIndex.fold(title) || text.isEmpty { return }
                wrap("h2", n)
            case "b": wrap("strong", n)
            case "i": wrap("em", n)
            case "a":
                let href = (n.attrs["href"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                // only web and mail links survive: javascript:, data:, file: and app schemes keep their text, lose the link
                if let url = Readability.safeLink(href, base: base) {
                    html += "<a href=\"\(HTMLTree.escapeAttribute(url.absoluteString))\">"
                    children(n)
                    html += "</a>"
                } else {
                    children(n)
                }
            case "pre":
                html += "<pre>"
                for c in n.children { write(c, inPre: true) }
                html += "</pre>"
            case "div", "section", "article", "main", "header", "span", "font", "center":
                if n.tag == "div" && !Readability.hasBlockChild(n) && !n.innerText.isEmpty {
                    wrap("p", n)
                } else {
                    children(n, inPre: inPre)
                }
            default:
                if Self.blocks.contains(n.tag) || Self.inline.contains(n.tag) {
                    if isEmptyBlock(n) { return }
                    wrap(n.tag, n)
                } else {
                    children(n, inPre: inPre)
                }
            }
        }

        private func isEmptyBlock(_ n: HTMLNode) -> Bool {
            ["p", "li", "figcaption", "blockquote", "td", "h2", "h3", "h4", "h5", "h6"].contains(n.tag)
                && n.innerText.isEmpty && n.descendants(["img", "picture"]).isEmpty
        }

        private mutating func wrap(_ tag: String, _ n: HTMLNode) {
            html += "<\(tag)>"
            children(n)
            html += "</\(tag)>"
        }

        private mutating func children(_ n: HTMLNode, inPre: Bool = false) {
            for c in n.children { write(c, inPre: inPre) }
        }

        private func collapseKeepingEdges(_ s: String) -> String {
            var out = ""
            var space = false
            for ch in s {
                if ch.isWhitespace { space = true } else {
                    if space { out.append(" ") }
                    space = false
                    out.append(ch)
                }
            }
            if space { out.append(" ") }
            return out
        }
    }

    private static func clean(_ content: HTMLNode) {
        // boxes of links (related stories, tag clouds) and boxes the class names call clutter
        for n in content.descendants(["div", "ul", "ol", "section", "table", "figure"]) where n.parent != nil {
            if classWeight(n) < 0 && n.descendants(["p"]).count < 2 { n.remove(); continue }
            let text = n.innerText
            if n.tag != "figure" && linkDensity(n) > 0.5 && text.count < 300 && n.descendants(["img"]).isEmpty { n.remove() }
        }
    }

    private static func serialize(_ content: HTMLNode, base: URL, title: String?) -> ReadableArticle {
        clean(content)
        var w = Writer(base: base, title: title)
        if content.tag == "div" && content.parent == nil {
            // the siblings gathered around the best candidate (a removed one has no parent any more)
            for c in content.children where c.parent != nil { w.write(c) }
        } else if content.tag == "div" && !hasBlockChild(content) {
            w.write(content)
        } else {
            for c in content.children { w.write(c) }
        }
        let html = w.html.replacingOccurrences(of: "> <", with: "><").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = HTMLText.plainText(html)
        let words = text.split(whereSeparator: { $0.isWhitespace }).count
        return ReadableArticle(html: html, text: text, images: w.images, wordCount: words)
    }

    // MARK: Addresses

    /// An http(s) link (relative ones resolved) or a mailto: address; nil for every other scheme and for in-page anchors.
    static func safeLink(_ raw: String, base: URL) -> URL? {
        let href = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !href.isEmpty, !href.hasPrefix("#") else { return nil }
        if href.lowercased().hasPrefix("mailto:") {
            guard let url = URL(string: href), url.scheme?.lowercased() == "mailto" else { return nil }
            return url
        }
        return HTMLText.resolve(href, base: base)
    }

    // MARK: Images

    /// The image an `<img>` shows best: the largest `srcset` candidate, a lazy-loading attribute, or `src`.
    static func imageURL(_ attrs: [String: String], base: URL) -> URL? {
        if attrs["width"] == "1" || attrs["height"] == "1" || attrs["width"] == "0" || attrs["height"] == "0" { return nil }
        for key in ["srcset", "data-srcset"] {
            if let set = attrs[key], let best = largest(srcset: set), let url = HTMLText.resolve(best, base: base) { return url }
        }
        for key in ["data-src", "data-lazy-src", "data-original", "data-url", "src"] {
            if let raw = attrs[key], let url = HTMLText.resolve(raw, base: base) { return url }
        }
        return nil
    }

    static func largest(srcset: String) -> String? {
        var best: (String, Double)?
        for candidate in srcset.split(separator: ",") {
            let parts = candidate.trimmingCharacters(in: .whitespaces).split(separator: " ", omittingEmptySubsequences: true)
            guard let first = parts.first else { continue }
            var size = 1.0
            if parts.count > 1 {
                let d = parts[1].lowercased()
                if d.hasSuffix("w"), let v = Double(d.dropLast()) { size = v }
                if d.hasSuffix("x"), let v = Double(d.dropLast()) { size = v * 1000 }
            }
            if best == nil || size > best!.1 { best = (String(first), size) }
        }
        return best?.0
    }
}

/// The page the Saved reader shows: the clean article in a template that follows light and dark mode.
public enum SavedReaderPage {
    /// Points `<img src>` at the local copies (`images/1.jpg`); images not downloaded keep their address.
    public static func localizeImages(_ html: String, _ map: [URL: String]) -> String {
        var out = html
        for (url, local) in map {
            out = out.replacingOccurrences(of: "src=\"\(HTMLTree.escapeAttribute(url.absoluteString))\"",
                                           with: "src=\"\(HTMLTree.escapeAttribute(local))\"")
        }
        return out
    }

    public static func html(title: String, byline: String?, site: String?, date: Date?, source: URL?, body: String) -> String {
        var meta: [String] = []
        if let byline, !byline.isEmpty { meta.append(HTMLTree.escape(byline)) }
        if let site, !site.isEmpty { meta.append(HTMLTree.escape(site)) }
        if let date {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_GB")
            f.dateStyle = .long
            f.timeStyle = .none
            meta.append(f.string(from: date))
        }
        let sourceLink = source.map { "<p class=\"source\"><a href=\"\(HTMLTree.escapeAttribute($0.absoluteString))\">\(HTMLTree.escape($0.host ?? $0.absoluteString))</a></p>" } ?? ""
        return """
        <!DOCTYPE html>
        <html><head>\(SavedSnapshot.contentSecurityPolicy)<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(HTMLTree.escape(title))</title>
        <style>
        :root { color-scheme: light dark; }
        body { font: -apple-system-body; font-family: -apple-system, system-ui, sans-serif; font-size: 19px; line-height: 1.55;
               margin: 0 auto; padding: 20px 18px 60px; max-width: 680px; color: #1c1c1e; background: #fff; }
        h1 { font-size: 1.6em; line-height: 1.2; margin: 0.2em 0 0.3em; }
        h2, h3, h4 { line-height: 1.25; }
        .meta { color: #6e6e73; font-size: 0.85em; margin-bottom: 1.6em; }
        .source a { color: #6e6e73; font-size: 0.85em; }
        img, video { max-width: 100%; height: auto; border-radius: 8px; }
        figure { margin: 1.2em 0; } figcaption { color: #6e6e73; font-size: 0.85em; margin-top: 0.4em; }
        blockquote { margin: 1em 0; padding-left: 1em; border-left: 3px solid #d1d1d6; color: #3a3a3c; }
        pre { white-space: pre-wrap; background: #f2f2f7; padding: 12px; border-radius: 8px; font-size: 0.8em; }
        a { color: #0a84ff; }
        table { border-collapse: collapse; } td, th { border: 1px solid #d1d1d6; padding: 4px 8px; }
        @media (prefers-color-scheme: dark) {
          body { color: #f2f2f7; background: #000; }
          .meta, .source a, figcaption { color: #98989d; }
          blockquote { color: #d1d1d6; border-color: #48484a; }
          pre { background: #1c1c1e; }
        }
        </style></head>
        <body>
        <h1>\(HTMLTree.escape(title))</h1>
        <div class="meta">\(meta.joined(separator: " · "))</div>
        \(body)
        \(sourceLink)
        </body></html>
        """
    }
}
