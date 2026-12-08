import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public struct ParsedItem: Equatable, Sendable {
    /// guid / id, else the link, else title + date: what identifies the item inside its feed.
    public var externalID: String
    public var title: String
    public var link: String?
    public var author: String?
    public var summaryHTML: String?
    public var contentHTML: String?
    public var imageURL: String?
    public var published: Date?
    public var updated: Date?
}

public struct ParsedFeed: Equatable, Sendable {
    public var title: String?
    public var homeURL: String?
    public var items: [ParsedItem]
}

public enum FeedParserError: Error, Equatable, LocalizedError {
    /// A web page (or something else) rather than a feed.
    case notAFeed
    case malformed(String)

    public var errorDescription: String? {
        switch self {
        case .notAFeed: return "This address is not a feed."
        case .malformed(let why): return "The feed could not be read (\(why))."
        }
    }
}

/// RSS 2.0, RSS 1.0 (RDF), Atom and JSON Feed.
public enum FeedParser {
    public static func parse(_ data: Data) throws -> ParsedFeed {
        let head = String(decoding: data.prefix(2048), as: UTF8.self)
        let trimmed = head.drop { $0.isWhitespace || $0 == "\u{feff}" }
        if trimmed.first == "{" { return try jsonFeed(data) }
        // Undeclared HTML entities (&nbsp; &eacute;…) are the most common breakage: write them as numeric references.
        let source = numericEntities(data) ?? data
        do {
            return try xml(source)
        } catch FeedParserError.malformed(let why) {
            if head.lowercased().contains("<html") { throw FeedParserError.notAFeed }
            throw FeedParserError.malformed(why)
        }
    }

    // MARK: XML

    private static func xml(_ data: Data) throws -> ParsedFeed {
        let parser = XMLParser(data: data)
        let delegate = FeedXMLDelegate()
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        let ok = parser.parse()
        guard let root = delegate.root else {
            throw FeedParserError.malformed(parser.parserError.map { String(describing: $0) } ?? "empty")
        }
        guard ["rss", "feed", "rdf:rdf", "rdf"].contains(root) else { throw FeedParserError.notAFeed }
        if !ok && delegate.items.isEmpty {
            throw FeedParserError.malformed(parser.parserError.map { String(describing: $0) } ?? "parse error")
        }
        return ParsedFeed(title: delegate.feedTitle, homeURL: delegate.feedLink, items: delegate.items)
    }

    /// The text with every known HTML entity written as a numeric reference (and the encoding declared as UTF-8);
    /// nil when there is none, so the original bytes (and their declared encoding) are parsed as they are.
    static func numericEntities(_ data: Data) -> Data? {
        guard data.contains(UInt8(ascii: "&")),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        var changed = false
        var out = ""
        var i = text.startIndex
        let xmlNames: Set<String> = ["amp", "lt", "gt", "quot", "apos"]
        while i < text.endIndex {
            let ch = text[i]
            if ch == "&", let semi = text[i...].prefix(12).firstIndex(of: ";") {
                let name = String(text[text.index(after: i)..<semi])
                if !name.hasPrefix("#"), !xmlNames.contains(name), let value = HTMLText.entity(name) {
                    out += value.unicodeScalars.map { "&#\($0.value);" }.joined()
                    changed = true
                    i = text.index(after: semi)
                    continue
                }
            }
            out.append(ch)
            i = text.index(after: i)
        }
        guard changed else { return nil }
        if let decl = out.range(of: "encoding=[\"'][^\"']*[\"']", options: .regularExpression) {
            out.replaceSubrange(decl, with: "encoding=\"UTF-8\"")
        }
        return Data(out.utf8)
    }

    // MARK: JSON Feed

    private struct JSONFeed: Decodable {
        struct Author: Decodable { let name: String? }
        struct Item: Decodable {
            let id: String?
            let url: String?
            let external_url: String?
            let title: String?
            let content_html: String?
            let content_text: String?
            let summary: String?
            let image: String?
            let banner_image: String?
            let date_published: String?
            let date_modified: String?
            let author: Author?
            let authors: [Author]?

            private enum K: String, CodingKey {
                case id, url, external_url, title, content_html, content_text, summary, image, banner_image
                case date_published, date_modified, author, authors
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: K.self)
                // Some feeds write numeric ids.
                if let s = try? c.decode(String.self, forKey: .id) { id = s } else if let n = try? c.decode(Int.self, forKey: .id) { id = String(n) } else { id = nil }
                url = try? c.decode(String.self, forKey: .url)
                external_url = try? c.decode(String.self, forKey: .external_url)
                title = try? c.decode(String.self, forKey: .title)
                content_html = try? c.decode(String.self, forKey: .content_html)
                content_text = try? c.decode(String.self, forKey: .content_text)
                summary = try? c.decode(String.self, forKey: .summary)
                image = try? c.decode(String.self, forKey: .image)
                banner_image = try? c.decode(String.self, forKey: .banner_image)
                date_published = try? c.decode(String.self, forKey: .date_published)
                date_modified = try? c.decode(String.self, forKey: .date_modified)
                author = try? c.decode(Author.self, forKey: .author)
                authors = try? c.decode([Author].self, forKey: .authors)
            }
        }
        let version: String?
        let title: String?
        let home_page_url: String?
        let items: [Item]?
    }

    private static func jsonFeed(_ data: Data) throws -> ParsedFeed {
        let feed: JSONFeed
        do {
            feed = try JSONDecoder().decode(JSONFeed.self, from: data)
        } catch {
            throw FeedParserError.malformed("JSON")
        }
        guard feed.version?.contains("jsonfeed") == true || feed.items != nil else { throw FeedParserError.notAFeed }
        let items = (feed.items ?? []).compactMap { i -> ParsedItem? in
            let link = i.url ?? i.external_url
            let title = i.title ?? ""
            let published = i.date_published.flatMap(FeedDates.parse)
            guard let key = i.id ?? link ?? (title.isEmpty ? nil : title + (i.date_published ?? "")) else { return nil }
            let content = i.content_html ?? i.content_text.map { HTMLText.escape($0) }
            return ParsedItem(externalID: key, title: title, link: link, author: i.authors?.first?.name ?? i.author?.name,
                              summaryHTML: i.summary, contentHTML: content, imageURL: i.image ?? i.banner_image,
                              published: published, updated: i.date_modified.flatMap(FeedDates.parse))
        }
        return ParsedFeed(title: feed.title, homeURL: feed.home_page_url, items: items)
    }
}

extension HTMLText {
    /// Plain text made safe to show as HTML.
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// Collects a feed's fields while XMLParser walks it. Element names are matched lowercased with their usual prefix
/// (`content:encoded`, `dc:creator`, `media:thumbnail`), which every real feed uses.
private final class FeedXMLDelegate: NSObject, XMLParserDelegate {
    private struct Builder {
        var id: String?
        var title = ""
        var link: String?
        var author: String?
        var summary: String?
        var content: String?
        var image: String?
        var published: Date?
        var updated: Date?
        var publishedText: String?
    }

    var root: String?
    var feedTitle: String?
    var feedLink: String?
    var items: [ParsedItem] = []

    private var path: [String] = []
    private var text = ""
    private var item: Builder?
    /// Atom `type="xhtml"` content: its child elements are markup, rebuilt as text.
    private var xhtmlDepth = 0
    private var xhtmlTarget = ""
    private var xhtml = ""

    private var parent: String? { path.dropLast().last }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let name = elementName.lowercased()
        if xhtmlDepth > 0 {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            let attrs = attributeDict.filter { !$0.key.hasPrefix("xmlns") }
                .sorted { $0.key < $1.key }
                .map { " \($0.key)=\"\(HTMLText.escape($0.value))\"" }
                .joined()
            xhtml += "<\(local)\(attrs)>"
            xhtmlDepth += 1
            return
        }
        if root == nil { root = name }
        path.append(name)
        text = ""
        let attrs = Dictionary(attributeDict.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })

        switch name {
        case "item", "entry":
            item = Builder()
        case "content", "summary" where item != nil && attrs["type"]?.lowercased() == "xhtml":
            xhtmlDepth = 1
            xhtmlTarget = name
            xhtml = ""
        case "link":
            guard let href = attrs["href"], !href.isEmpty else { break }
            let rel = attrs["rel"]?.lowercased() ?? "alternate"
            guard rel == "alternate" else { break }
            if item != nil {
                if item?.link == nil || attrs["type"]?.lowercased() == "text/html" { item?.link = href }
            } else if feedLink == nil {
                feedLink = href
            }
        case "enclosure":
            if let url = attrs["url"], attrs["type"]?.lowercased().hasPrefix("image") == true, item?.image == nil { item?.image = url }
        case "media:thumbnail":
            if let url = attrs["url"], item != nil, item?.image == nil { item?.image = url }
        case "media:content":
            let isImage = attrs["medium"]?.lowercased() == "image" || attrs["type"]?.lowercased().hasPrefix("image") == true
            if isImage, let url = attrs["url"], item != nil, item?.image == nil { item?.image = url }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if xhtmlDepth > 0 {
            xhtmlDepth -= 1
            if xhtmlDepth > 0 {
                let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
                xhtml += "</\(local)>"
                return
            }
            let html = xhtml.trimmingCharacters(in: .whitespacesAndNewlines)
            if xhtmlTarget == "content" { item?.content = html } else { item?.summary = html }
            path.removeLast()
            text = ""
            return
        }
        let name = path.popLast() ?? elementName.lowercased()
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        let parent = path.last

        if item != nil {
            if name == "item" || name == "entry" {
                finishItem()
                return
            }
            let atItemLevel = parent == "item" || parent == "entry"
            guard !value.isEmpty else { return }
            switch name {
            case "title" where atItemLevel: item?.title = value
            case "link" where atItemLevel: if item?.link == nil { item?.link = value }
            case "guid" where atItemLevel, "id" where atItemLevel: item?.id = value
            case "description" where atItemLevel, "summary" where atItemLevel: item?.summary = value
            case "content:encoded", "content" where atItemLevel: item?.content = value
            case "pubdate", "published", "dc:date", "issued":
                if item?.published == nil { item?.published = FeedDates.parse(value); item?.publishedText = value }
            case "updated", "modified", "dc:modified":
                item?.updated = FeedDates.parse(value)
            case "author" where atItemLevel, "dc:creator":
                if item?.author == nil { item?.author = value }
            case "name" where parent == "author":
                item?.author = value
            default:
                break
            }
        } else if !value.isEmpty {
            let atFeedLevel = parent == "channel" || parent == "feed"
            if name == "title" && atFeedLevel && feedTitle == nil { feedTitle = value }
            if name == "link" && parent == "channel" && feedLink == nil { feedLink = value }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if xhtmlDepth > 0 { xhtml += HTMLText.escape(string) } else { text += string }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        let s = String(decoding: CDATABlock, as: UTF8.self)
        if xhtmlDepth > 0 { xhtml += s } else { text += s }
    }

    private func finishItem() {
        guard let b = item else { return }
        item = nil
        let key = b.id ?? b.link ?? (b.title.isEmpty ? nil : b.title + (b.publishedText ?? ""))
        guard let key else { return }
        items.append(ParsedItem(externalID: key, title: b.title, link: b.link, author: b.author,
                                summaryHTML: b.summary, contentHTML: b.content, imageURL: b.image,
                                published: b.published ?? b.updated, updated: b.updated))
    }
}
