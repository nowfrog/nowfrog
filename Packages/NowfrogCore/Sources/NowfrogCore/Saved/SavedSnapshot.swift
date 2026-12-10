import Foundation

/// The whole page in one self-contained HTML file (opens in any browser, offline): scripts removed, stylesheets
/// inlined, images embedded as `data:` URIs, a `<base>` so the remaining links go to the original site.
public enum SavedSnapshot {
    public struct Resource: Sendable {
        public var mime: String
        public var data: Data
        public init(mime: String, data: Data) {
            self.mime = mime
            self.data = data
        }
    }

    /// The images and stylesheets the page uses, absolute, in order, without duplicates.
    public static func resources(in html: String, base: URL) -> (images: [URL], stylesheets: [URL]) {
        var images: [URL] = []
        var sheets: [URL] = []
        for t in HTMLText.tokenize(html) {
            guard case .open(let name, let attrs) = t else { continue }
            if name == "img", let url = Readability.imageURL(attrs, base: base), !images.contains(url) { images.append(url) }
            if name == "link", isStylesheet(attrs), let href = attrs["href"], let url = HTMLText.resolve(href, base: base),
               !sheets.contains(url) { sheets.append(url) }
        }
        return (images, sheets)
    }

    private static func isStylesheet(_ attrs: [String: String]) -> Bool {
        (attrs["rel"] ?? "").lowercased().split(separator: " ").contains("stylesheet")
    }

    /// Put first in `<head>` of every saved page (reader and snapshot): no scripts, no frames, no requests except
    /// images, media and fonts; `file:` so the reader's local images load (a file page's own origin is opaque).
    public static let contentSecurityPolicy = #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src 'self' file: data: https:; style-src 'unsafe-inline'; media-src 'self' file: https:; font-src 'self' data: https:">"#

    /// Elements removed with everything inside them.
    private static let droppedElements = ["script", "iframe", "object", "frameset", "applet", "portal", "noembed", "template"]
    /// Elements removed (no content, or content that is only fallback).
    private static let droppedTags = ["embed", "frame", "base", "param"]
    /// Attributes that hold an address.
    private static let urlAttributes: Set<String> = [
        "href", "src", "action", "formaction", "xlink:href", "poster", "background", "data", "lowsrc", "dynsrc", "cite",
        "ping", "longdesc", "manifest", "codebase", "archive", "usemap", "profile", "itemtype", "srcset",
    ]

    public static func build(_ html: String, base: URL, savedAt: Date, images: [URL: Resource], stylesheets: [URL: String]) -> String {
        var out = html
        for name in droppedElements {
            out = replace(out, "<\(name)\\b[^>]*>[\\s\\S]*?</\(name)\\s*>") { _ in "" }
            out = replace(out, "<\(name)\\b[^>]*>") { _ in "" }
        }
        for name in droppedTags {
            out = replace(out, "</?\(name)\\b[^>]*>") { _ in "" }
        }
        out = replace(out, #"</?noscript\b[^>]*>"#) { _ in "" }
        out = replace(out, #"<meta\b[^>]*http-equiv[^>]*>"#) { _ in "" }
        // <picture><source srcset> would win over the embedded <img>
        out = replace(out, #"<source\b[^>]*\bsrcset\s*=[^>]*>"#) { _ in "" }
        out = replace(out, #"<img\b[^>]*>"#) { tag in rewriteImage(tag, base: base, images: images) }
        out = replace(out, #"<link\b[^>]*>"#) { tag in
            guard case .open(_, let attrs)? = HTMLText.tokenize(tag).first, isStylesheet(attrs),
                  let href = attrs["href"], let url = HTMLText.resolve(href, base: base) else { return tag }
            if let css = stylesheets[url] {
                // "</" inside the CSS could close the <style> element and start markup
                let inline = "/* \(url.absoluteString) */\n\(absoluteCSS(css, base: url))".replacingOccurrences(of: "</", with: "<\\/")
                return "<style>\(inline)\n</style>"
            }
            return "<link rel=\"stylesheet\" href=\"\(HTMLTree.escapeAttribute(url.absoluteString))\">"
        }
        // every remaining tag: no event handlers, no script or data addresses, no form targets
        out = replace(out, #"<[a-zA-Z][a-zA-Z0-9:-]*\b[^>]*>"#) { tag in sanitize(tag) }
        let stamp = ISO8601DateFormatter().string(from: savedAt)
        let header = contentSecurityPolicy + "<meta charset=\"utf-8\"><base href=\"\(HTMLTree.escapeAttribute(base.absoluteString))\">"
            + "<!-- Saved by nowfrog from \(base.absoluteString.replacingOccurrences(of: "--", with: "%2D%2D")) on \(stamp) -->"
        if let r = out.range(of: #"<head\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]) {
            out.insert(contentsOf: header, at: r.upperBound)
        } else {
            out = header + out
        }
        return out
    }

    /// One start tag rewritten without event handlers, `javascript:`/`vbscript:`/`data:` addresses (images may keep
    /// `data:image/`), `srcdoc`, form targets or script in `style`.
    static func sanitize(_ tag: String) -> String {
        guard case .open(let name, let attrs)? = HTMLText.tokenize(tag).first else { return "" }
        if droppedElements.contains(name) || droppedTags.contains(name) { return "" }
        var s = "<" + name
        for key in attrs.keys.sorted() {
            let value = attrs[key]!
            if key.hasPrefix("on") || key == "srcdoc" || key == "action" || key == "formaction" || key == "http-equiv" { continue }
            let squeezed = value.unicodeScalars.filter { $0.value > 0x20 }.map(String.init).joined().lowercased()
            if urlAttributes.contains(key) {
                if squeezed.hasPrefix("javascript:") || squeezed.hasPrefix("vbscript:") || squeezed.contains("javascript:") && key == "srcset" { continue }
                if squeezed.hasPrefix("data:") && !(key == "src" && ["img", "source", "video", "audio"].contains(name) && squeezed.hasPrefix("data:image/")) { continue }
            }
            if key == "style" && (squeezed.contains("expression(") || squeezed.contains("javascript:") || squeezed.contains("behavior:")) { continue }
            s += value.isEmpty && !urlAttributes.contains(key) ? " \(key)" : " \(key)=\"\(HTMLTree.escapeAttribute(value))\""
        }
        return s + ">"
    }

    private static func rewriteImage(_ tag: String, base: URL, images: [URL: Resource]) -> String {
        guard case .open(_, var attrs)? = HTMLText.tokenize(tag).first else { return tag }
        let url = Readability.imageURL(attrs, base: base)
        for key in ["srcset", "data-srcset", "sizes", "loading", "data-src", "data-lazy-src", "data-original", "decoding"] { attrs[key] = nil }
        if let url, let res = images[url] {
            attrs["src"] = "data:\(res.mime);base64,\(res.data.base64EncodedString())"
        } else if let url {
            attrs["src"] = url.absoluteString
        }
        var s = "<img"
        if let src = attrs.removeValue(forKey: "src") { s += " src=\"\(HTMLTree.escapeAttribute(src))\"" }
        for key in attrs.keys.sorted() where !key.hasPrefix("on") {
            s += " \(key)=\"\(HTMLTree.escapeAttribute(attrs[key]!))\""
        }
        return s + ">"
    }

    /// `url(...)` in a stylesheet made absolute against the stylesheet's own address.
    static func absoluteCSS(_ css: String, base: URL) -> String {
        replace(css, #"url\(\s*(['"]?)([^'")]+)\1\s*\)"#) { m in
            let inner = m.replacingOccurrences(of: #"^url\(\s*['"]?|['"]?\s*\)$"#, with: "", options: .regularExpression)
            guard !inner.lowercased().hasPrefix("data:"), let abs = URL(string: inner, relativeTo: base)?.absoluteURL else { return m }
            return "url(\(abs.absoluteString))"
        }
    }

    static func replace(_ s: String, _ pattern: String, _ transform: (String) -> String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += transform(ns.substring(with: m.range))
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }
}
