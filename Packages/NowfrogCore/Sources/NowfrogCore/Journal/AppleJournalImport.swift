import Foundation

public struct AppleJournalAsset: Equatable, Sendable {
    public var kind: JournalAttachmentKind
    /// As written in the page (`../Resources/IMG1.heic`), relative to the page's folder.
    public var path: String
}

/// One page of an Apple Journal HTML export, read into plain values.
public struct AppleJournalPage: Equatable, Sendable {
    public var date: Date?
    public var title = ""
    public var text = ""
    /// State of Mind labels ("Calm", "Grateful").
    public var feelings: [String] = []
    public var place: String?
    public var prompt: String?
    /// Songs, podcasts, workouts, contacts… as short lines ("Music: Running Up That Hill").
    public var extras: [String] = []
    public var assets: [AppleJournalAsset] = []
}

/// Reads Apple Journal's export (iOS 26: Journal › Settings › Export, one HTML page per entry in `Entries/`,
/// media in `Resources/`). Built from the published shape of the export; unknown blocks are skipped, never fatal.
public enum AppleJournalImport {
    public static func parse(html: String, fileName: String, calendar: Calendar) -> AppleJournalPage {
        var page = AppleJournalPage()
        if let header = firstMatch(#"<div class=["']pageHeader["']>(.*?)</div>"#, in: html) {
            page.date = headerDate(plainText(header), calendar: calendar)
        }
        if page.date == nil { page.date = JournalFile.plainDate(String(fileName.prefix(10)), calendar) }
        page.title = firstMatch(#"<div class=["']title["']>(.*?)</div>"#, in: html).map(plainText) ?? ""
        page.prompt = firstMatch(#"<div class=["']reflectionPrompt["']>(.*?)</div>"#, in: html).map(plainText)
            .flatMap { $0.isEmpty ? nil : $0 }

        for item in gridItems(html) {
            let type = item.type
            switch type {
            case "photo", "livePhoto", "video":
                let kind: JournalAttachmentKind = type == "video" ? .video : .photo
                let src = attribute("src", in: item.html, tags: ["video", "source", "img"])
                if let src { page.assets.append(AppleJournalAsset(kind: kind, path: src)) }
            case "audio":
                if let src = attribute("src", in: item.html, tags: ["audio", "source"]) {
                    page.assets.append(AppleJournalAsset(kind: .audio, path: src))
                }
            case "stateOfMind":
                if let header = firstMatch(#"gridItemOverlayHeader["']>(.*?)</div>"#, in: item.html) {
                    page.feelings += plainText(header).components(separatedBy: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                }
            case "multiPinMap", "map", "location", "visit":
                if page.place == nil,
                   let name = firstMatch(#"gridItemOverlay(?:Footer|Header)["'][^>]*>(.*?)</div>"#, in: item.html).map(plainText),
                   !name.isEmpty {
                    page.place = name
                }
            case "thirdPartyMedia", "music", "podcast", "book":
                let title = firstMatch(#"mediaTitle["']>(.*?)</div>"#, in: item.html).map(plainText) ?? ""
                let category = firstMatch(#"mediaCategory["']>(.*?)</div>"#, in: item.html).map(plainText) ?? "Media"
                if !title.isEmpty { page.extras.append("\(category): \(title)") }
            case "motionActivity", "workout":
                let what = firstMatch(#"activityType["']>(.*?)</div>"#, in: item.html).map(plainText) ?? ""
                let metrics = firstMatch(#"activityMetrics["']>(.*?)</div>"#, in: item.html).map(plainText) ?? ""
                let line = [what, metrics].filter { !$0.isEmpty }.joined(separator: " · ")
                if !line.isEmpty { page.extras.append("Activity: \(line)") }
            case "contact":
                if let who = firstMatch(#"gridItemOverlayHeader["']>(.*?)</div>"#, in: item.html).map(plainText), !who.isEmpty {
                    page.extras.append("With: \(who)")
                }
            default:
                break
            }
        }

        if let start = html.range(of: #"<div class=["']bodyText["']>"#, options: .regularExpression) {
            let rest = String(html[start.upperBound...])
            var paragraphs = matches(#"<p\b[^>]*>(.*?)</p>"#, in: rest).map(plainText)
            // The page's closing tags sit in a last empty paragraph; blank lines at either end are layout.
            while paragraphs.last?.isEmpty == true { paragraphs.removeLast() }
            while paragraphs.first?.isEmpty == true { paragraphs.removeFirst() }
            page.text = paragraphs.joined(separator: "\n")
        }
        return page
    }

    // MARK: Safety

    /// Where a page's media reference points, only if it stays inside the export folder `root`: no absolute or
    /// drive paths, no URL schemes, and after `..` and symbolic links are resolved the file must still be under
    /// `root`. Apple's own pages use `../Resources/…` (from `Entries/` to its sibling), so `..` is allowed as long
    /// as the result does not leave the export.
    public static func resolve(_ src: String, from pageFolder: URL, within root: URL) -> URL? {
        let decoded = (src.removingPercentEncoding ?? src).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty, !decoded.contains(":"), !decoded.contains("\0"),
              !decoded.hasPrefix("/"), !decoded.hasPrefix("\\"), !decoded.hasPrefix("~") else { return nil }
        var url = pageFolder
        for part in decoded.replacingOccurrences(of: "\\", with: "/").split(separator: "/") {
            switch part {
            case ".": continue
            case "..": url = url.deletingLastPathComponent()
            default: url = url.appendingPathComponent(String(part))
            }
        }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard isInside(resolved, root) else { return nil }
        // Belt and braces where the platform does not resolve links: a link itself is never followed.
        if let type = (try? FileManager.default.attributesOfItem(atPath: resolved.path))?[.type] as? FileAttributeType,
           type == .typeSymbolicLink { return nil }
        return resolved
    }

    /// `url` is `root` itself or below it (compared on whole path components, links resolved).
    static func isInside(_ url: URL, _ root: URL) -> Bool {
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return path == base || path.hasPrefix(prefix)
    }

    // MARK: Dates

    /// "Sunday, 3 November 2024", "domenica 3 novembre 2024", "Sunday, November 3, 2024"… at noon.
    static func headerDate(_ s: String, calendar: Calendar) -> Date? {
        let text = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let locales = ["en_GB", "en_US", "it_IT", "fr_FR", "de_DE", "es_ES"].map(Locale.init(identifier:)) + [Locale.current]
        let formats = ["EEEE, d MMMM yyyy", "EEEE d MMMM yyyy", "EEEE, MMMM d, yyyy", "EEEE d MMMM 'de' yyyy",
                       "EEEE, d. MMMM yyyy", "d MMMM yyyy", "MMMM d, yyyy"]
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        for locale in locales {
            f.locale = locale
            for format in formats {
                f.dateFormat = format
                if let d = f.date(from: text) {
                    let p = calendar.dateComponents([.year, .month, .day], from: d)
                    return calendar.date(from: DateComponents(year: p.year, month: p.month, day: p.day, hour: 12))
                }
            }
        }
        return nil
    }

    // MARK: HTML

    struct GridItem {
        let type: String
        let html: String
    }

    /// The `gridItem assetType_X` blocks, each up to the next one (or the end of the grid).
    static func gridItems(_ html: String) -> [GridItem] {
        guard let re = try? NSRegularExpression(pattern: #"<div[^>]*class=["'][^"']*assetType_([A-Za-z]+)[^"']*["'][^>]*>"#,
                                                options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        let found = re.matches(in: html, range: NSRange(location: 0, length: ns.length))
        let bodyStart = (html.range(of: #"class=["']title["']|class=["']bodyText["']"#, options: .regularExpression)
            .map { NSRange($0, in: html).location }) ?? ns.length
        return found.enumerated().map { index, m in
            let start = m.range.location
            let end = index + 1 < found.count ? found[index + 1].range.location : max(bodyStart, start)
            let type = ns.substring(with: m.range(at: 1))
            return GridItem(type: type, html: ns.substring(with: NSRange(location: start, length: max(0, end - start))))
        }
    }

    static func attribute(_ name: String, in html: String, tags: [String]) -> String? {
        for tag in tags {
            if let v = firstMatch("<\(tag)\\b[^>]*\\b\(name)=[\"']([^\"']+)[\"']", in: html) { return decodeEntities(v) }
        }
        return nil
    }

    static func firstMatch(_ pattern: String, in s: String) -> String? {
        matches(pattern, in: s).first
    }

    /// Capture group 1 of every match (`.` matches newlines).
    static func matches(_ pattern: String, in s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound else { return nil }
            return ns.substring(with: m.range(at: 1))
        }
    }

    /// Tags removed (`<br>` becomes a line break), entities decoded, spaces tidied.
    static func plainText(_ html: String) -> String {
        var s = html.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        s = decodeEntities(s)
        let lines = s.components(separatedBy: "\n").map {
            $0.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" }).joined(separator: " ")
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let name = String(s[s.index(after: i)..<semi])
                if let ch = entity(name) {
                    out.append(ch)
                    i = s.index(after: semi)
                    continue
                }
            }
            out.append(s[i])
            i = s.index(after: i)
        }
        return out
    }

    private static func entity(_ name: String) -> Character? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return " "
        default:
            var code: UInt32?
            if name.hasPrefix("#x") || name.hasPrefix("#X") { code = UInt32(name.dropFirst(2), radix: 16) }
            else if name.hasPrefix("#") { code = UInt32(name.dropFirst()) }
            return code.flatMap(Unicode.Scalar.init).map(Character.init)
        }
    }
}
