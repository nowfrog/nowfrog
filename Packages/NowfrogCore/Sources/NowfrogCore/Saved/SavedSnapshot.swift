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

    /// Elements removed with everything inside them (SVG animations can set `href` to `javascript:`).
    private static let droppedElements = ["script", "iframe", "object", "frameset", "applet", "portal", "noembed", "template",
                                          "noframes", "xmp", "title", "animate", "set", "animatetransform", "animatemotion",
                                          "handler", "listener"]
    /// Elements removed (no content, or content that is only fallback).
    private static let droppedTags = ["embed", "frame", "base", "param", "meta", "plaintext"]
    /// Attributes that hold an address.
    private static let urlAttributes: Set<String> = [
        "href", "src", "action", "formaction", "xlink:href", "poster", "background", "data", "lowsrc", "dynsrc", "cite",
        "ping", "longdesc", "manifest", "codebase", "archive", "usemap", "profile", "itemtype", "srcset",
    ]

    /// The page rebuilt around a head nowfrog writes itself: `<meta charset>`, the Content-Security-Policy, `<base>`,
    /// the title, then only the page's own (inlined, sanitised) styles; the body follows, sanitised tag by tag.
    /// Comments go first, so nothing inside them (a fake `<head>`, a conditional comment) can steer what follows.
    public static func build(_ html: String, base: URL, savedAt: Date, images: [URL: Resource], stylesheets: [URL: String]) -> String {
        var out = stripComments(html)
        let title = firstMatch(out, #"<title\b[^>]*>([\s\S]*?)</title\s*>"#)
            .map { HTMLText.decodeEntities(replace($0, "<[^>]*>") { _ in "" }).trimmingCharacters(in: .whitespacesAndNewlines) }
        let lang = firstMatch(out, #"<html\b[^>]*\blang\s*=\s*["']?([A-Za-z0-9-]{1,20})"#)
        for name in droppedElements {
            out = replace(out, "<\(name)\\b[^>]*>[\\s\\S]*?</\(name)\\s*>") { _ in "" }
            out = replace(out, "</?\(name)\\b[^>]*>") { _ in "" }
        }
        for name in droppedTags {
            out = replace(out, "</?\(name)\\b[^>]*>") { _ in "" }
        }
        out = replace(out, #"</?noscript\b[^>]*>"#) { _ in "" }
        out = replace(out, #"<![^>]*>|<\?[^>]*>"#) { _ in "" }
        // <picture><source srcset> would win over the embedded <img>
        out = replace(out, #"<source\b[^>]*\bsrcset\s*=[^>]*>"#) { _ in "" }
        out = replace(out, #"<img\b[^>]*>"#) { tag in rewriteImage(tag, base: base, images: images) }
        out = replace(out, #"<link\b[^>]*>"#) { tag in
            guard case .open(_, let attrs)? = HTMLText.tokenize(tag).first, isStylesheet(attrs),
                  let href = attrs["href"], let url = HTMLText.resolve(href, base: base) else { return "" }
            if let css = stylesheets[url] {
                // "</" inside the CSS could close the <style> element and start markup
                let inline = "/* \(url.absoluteString.replacingOccurrences(of: "*/", with: "%2A/")) */\n\(absoluteCSS(css, base: url))"
                return "<style>\(inline.replacingOccurrences(of: "</", with: "<\\/"))\n</style>"
            }
            return "<link rel=\"stylesheet\" href=\"\(HTMLTree.escapeAttribute(url.absoluteString))\">"
        }
        // every remaining tag: no event handlers, no script or data addresses, no form targets
        out = replace(out, #"<[a-zA-Z][a-zA-Z0-9:-]*\b[^>]*>"#) { tag in sanitize(tag) }

        // inside <style> a "<" is never markup: written as the CSS escape \3c (the "<\/" of inlined sheets stays)
        out = replace(out, #"<style\b[^>]*>[\s\S]*?</style\s*>"#) { block in
            guard let open = block.range(of: ">"), let close = block.range(of: "</style", options: [.backwards, .caseInsensitive]) else { return block }
            let inner = replace(String(block[open.upperBound..<close.lowerBound]), #"<(?!\\/)"#) { _ in "\\3c " }
            return String(block[..<open.upperBound]) + inner + String(block[close.lowerBound...])
        }

        // split: styles of the page's head, then its body
        var headPart = ""
        var bodyPart = out
        if let h = out.range(of: #"<head\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]),
           let e = out.range(of: #"</head\s*>"#, options: [.regularExpression, .caseInsensitive], range: h.upperBound..<out.endIndex) {
            headPart = String(out[h.upperBound..<e.lowerBound])
            bodyPart = String(out[..<h.lowerBound]) + String(out[e.upperBound...])
        }
        let styles = matches(headPart, #"<style\b[^>]*>[\s\S]*?</style\s*>|<link\b[^>]*>"#).joined(separator: "\n")
        var bodyTag = "<body>"
        if let b = bodyPart.range(of: #"<body\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]) {
            bodyTag = String(bodyPart[b])
            bodyPart = String(bodyPart[b.upperBound...])
        }
        bodyPart = replace(bodyPart, #"</?(html|head|body)\b[^>]*>"#) { _ in "" }

        let stamp = ISO8601DateFormatter().string(from: savedAt)
        let source = HTMLTree.escapeAttribute(base.absoluteString).replacingOccurrences(of: "--", with: "%2D%2D")
        var doc = "<!DOCTYPE html>\n<html" + (lang.map { " lang=\"\($0)\"" } ?? "") + "><head><meta charset=\"utf-8\">"
        doc += contentSecurityPolicy
        doc += "<base href=\"\(HTMLTree.escapeAttribute(base.absoluteString))\">"
        if let title, !title.isEmpty { doc += "<title>\(HTMLTree.escape(title))</title>" }
        doc += "<!-- Saved by nowfrog from \(source) on \(stamp) -->\n"
        doc += styles
        doc += "\n</head>\n" + bodyTag + bodyPart + "\n</body></html>\n"
        return doc
    }

    /// Removes `<!-- … -->` (an unclosed one runs to the end, as in a browser).
    static func stripComments(_ html: String) -> String {
        replace(html, #"<!--[\s\S]*?(-->|--!>|$)"#) { _ in "" }
    }

    /// True when a value, decoded as a browser would (entities with or without ';', tabs and newlines dropped),
    /// names a script scheme.
    static func runsScript(_ value: String) -> Bool {
        var v = value
        for _ in 0..<3 { v = lenientDecode(v) }
        let squeezed = String(v.unicodeScalars.filter { $0.value > 0x20 && $0.value != 0x7f }.map(Character.init)).lowercased()
        return squeezed.contains("javascript:") || squeezed.contains("vbscript:") || squeezed.contains("livescript:")
    }

    private static func lenientDecode(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = replace(s, #"&#[xX][0-9a-fA-F]{1,8};?"#) { m in
            UInt32(String(m.dropFirst(3).filter(\.isHexDigit)), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? m
        }
        out = replace(out, #"&#0*([0-9]{1,7});?"#) { m in
            UInt32(m.filter(\.isNumber)).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? m
        }
        for (name, ch) in [("colon", ":"), ("tab", "\t"), ("newline", "\n"), ("lpar", "("), ("rpar", ")")] {
            out = replace(out, "&\(name);?") { _ in ch }
        }
        return HTMLText.decodeEntities(out)
    }

    /// One start tag rewritten without event handlers, script addresses in any attribute, `data:` addresses (images
    /// may keep `data:image/`), `srcdoc`, form targets or script in `style`.
    static func sanitize(_ tag: String) -> String {
        guard case .open(let name, let attrs)? = HTMLText.tokenize(tag).first else { return "" }
        if droppedElements.contains(name) || droppedTags.contains(name) { return "" }
        var s = "<" + name
        for key in attrs.keys.sorted() {
            let value = attrs[key]!
            if key.hasPrefix("on") || key == "srcdoc" || key == "action" || key == "formaction" || key == "http-equiv" { continue }
            if ["values", "to", "from", "by", "attributename"].contains(key) { continue }
            if runsScript(value) { continue }
            let squeezed = String(value.unicodeScalars.filter { $0.value > 0x20 }.map(Character.init)).lowercased()
            if urlAttributes.contains(key), squeezed.hasPrefix("data:"),
               !(key == "src" && ["img", "source", "video", "audio"].contains(name) && squeezed.hasPrefix("data:image/")) { continue }
            if key == "style" && (squeezed.contains("expression(") || squeezed.contains("behavior:") || squeezed.contains("-moz-binding")) { continue }
            s += value.isEmpty && !urlAttributes.contains(key) ? " \(key)" : " \(key)=\"\(HTMLTree.escapeAttribute(value))\""
        }
        return s + ">"
    }

    private static func firstMatch(_ s: String, _ pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)), m.numberOfRanges > 1,
              m.range(at: 1).location != NSNotFound else { return nil }
        return (s as NSString).substring(with: m.range(at: 1))
    }

    private static func matches(_ s: String, _ pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return re.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length)).map { (s as NSString).substring(with: $0.range) }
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
