import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public enum OPMLError: Error, Equatable, LocalizedError {
    case invalid

    public var errorDescription: String? { "This is not an OPML file." }
}

/// OPML subscription lists (import, export, and the RSS section's own `feeds.opml`).
public enum OPML {
    public static func parse(_ data: Data) throws -> RSSSubscriptions {
        let parser = XMLParser(data: data)
        let delegate = OPMLDelegate()
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        let ok = parser.parse()
        guard delegate.sawOPML, ok || !delegate.subs.feeds.isEmpty else { throw OPMLError.invalid }
        return delegate.subs
    }

    public static func export(_ subs: RSSSubscriptions, title: String, now: Date = Date()) -> Data {
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<opml version=\"1.1\">\n  <head>\n"
        out += "    <title>\(esc(title))</title>\n    <dateCreated>\(ISODate.string(now))</dateCreated>\n  </head>\n  <body>\n"
        for f in subs.feeds(in: nil) { out += "    " + outline(f) + "\n" }
        for folder in subs.folders {
            let inside = subs.feeds(in: folder)
            if inside.isEmpty {
                out += "    <outline text=\"\(esc(folder))\" title=\"\(esc(folder))\"/>\n"
                continue
            }
            out += "    <outline text=\"\(esc(folder))\" title=\"\(esc(folder))\">\n"
            for f in inside { out += "      " + outline(f) + "\n" }
            out += "    </outline>\n"
        }
        out += "  </body>\n</opml>\n"
        return Data(out.utf8)
    }

    private static func outline(_ f: RSSFeed) -> String {
        var s = "<outline text=\"\(esc(f.title))\" title=\"\(esc(f.title))\" type=\"rss\" xmlUrl=\"\(esc(f.url))\""
        if let h = f.homeURL, !h.isEmpty { s += " htmlUrl=\"\(esc(h))\"" }
        return s + "/>"
    }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\n", with: "&#10;")
    }
}

private final class OPMLDelegate: NSObject, XMLParserDelegate {
    var subs = RSSSubscriptions()
    var sawOPML = false
    /// One entry per open outline: the folder it opened, if any.
    private var stack: [String?] = []

    private var topFolder: String? { stack.compactMap { $0 }.first }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let name = elementName.lowercased()
        if name == "opml" { sawOPML = true }
        guard name == "outline" else { return }
        let attrs = Dictionary(attributeDict.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        let label = (attrs["title"].flatMap { $0.isEmpty ? nil : $0 } ?? attrs["text"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = attrs["xmlurl"]?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
            if !subs.feeds.contains(where: { $0.url == url }) {
                let home = attrs["htmlurl"].flatMap { $0.isEmpty ? nil : $0 }
                subs.feeds.append(RSSFeed(url: url, title: label.isEmpty ? url : label, homeURL: home, folder: topFolder))
            }
            stack.append(nil)
        } else if topFolder == nil, !label.isEmpty {
            if !subs.folders.contains(label) { subs.folders.append(label) }
            stack.append(label)
        } else {
            // A folder inside a folder: its feeds go to the top-level folder.
            stack.append(nil)
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName.lowercased() == "outline", !stack.isEmpty { stack.removeLast() }
    }
}
