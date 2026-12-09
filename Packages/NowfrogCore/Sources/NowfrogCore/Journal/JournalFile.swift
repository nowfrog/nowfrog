import Foundation

public enum JournalFileError: Error, Equatable, LocalizedError {
    case unterminatedFrontMatter

    public var errorDescription: String? {
        switch self {
        case .unterminatedFrontMatter: return "The header (between the --- lines) never ends"
        }
    }
}

/// An entry as a Markdown file: a `---` header of `key: value` lines, then the text exactly as written.
///
///     ---
///     id: 8F3A0000-…
///     date: 2026-12-09T07:30:00Z
///     title: A day at the harbour
///     mood: pleasant
///     tags: harbour, family
///     photos: photo-1.jpg, photo-2.heic
///     ---
///     Walked to the port.
///
/// Files written by hand (no header, or a plain `yyyy-MM-dd` date) are read too; their id comes from the file name.
public enum JournalFile {
    public static func render(_ e: JournalEntry) -> String {
        var lines = ["---", "id: \(e.id.uuidString)", "date: \(stamp(e.date))", "created: \(stamp(e.createdAt))",
                     "updated: \(stamp(e.updatedAt))"]
        func add(_ key: String, _ value: String?) {
            guard let value else { return }
            let clean = oneLine(value)
            if !clean.isEmpty { lines.append("\(key): \(clean)") }
        }
        add("title", e.title)
        add("mood", e.mood?.rawValue)
        add("feelings", list(e.feelings))
        add("tags", list(e.tags))
        if e.bookmarked { lines.append("bookmarked: true") }
        if let loc = e.location {
            add("place", loc.name)
            add("latitude", loc.latitude.map { String($0) })
            add("longitude", loc.longitude.map { String($0) })
        }
        if let w = e.weather {
            add("temperature", String(w.temperatureC))
            add("weather-code", String(w.code))
        }
        for kind in JournalAttachmentKind.allCases {
            add(kind.key, list(e.attachments(kind).map(\.fileName)))
        }
        add("prompt", e.prompt)
        lines.append("---")
        var text = lines.joined(separator: "\n") + "\n"
        if !e.text.isEmpty { text += e.text + "\n" }
        return text
    }

    public static func parse(_ raw: String, fileName: String, calendar: Calendar) throws -> JournalEntry {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var fields: [String: String] = [:]
        var body = text
        let lines = text.components(separatedBy: "\n")
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            guard let close = lines.indices.dropFirst().first(where: { lines[$0].trimmingCharacters(in: .whitespaces) == "---" })
            else { throw JournalFileError.unterminatedFrontMatter }
            for line in lines[1..<close] {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                fields[key] = value
            }
            body = lines[(close + 1)...].joined(separator: "\n")
        }
        // The renderer ends the file with one newline after the text.
        if body.hasSuffix("\n") { body.removeLast() }

        let fileDate = plainDate(String(fileName.prefix(10)), calendar)
        let date = fields["date"].flatMap { parseDate($0, calendar) } ?? fileDate ?? Date(timeIntervalSince1970: 0)
        let id = fields["id"].flatMap(UUID.init(uuidString:)) ?? nameID(fileName)
        let created = fields["created"].flatMap { parseDate($0, calendar) } ?? date
        let updated = fields["updated"].flatMap { parseDate($0, calendar) } ?? created
        var location: JournalLocation?
        if let place = fields["place"], !place.isEmpty {
            location = JournalLocation(name: place, latitude: fields["latitude"].flatMap(Double.init),
                                       longitude: fields["longitude"].flatMap(Double.init))
        }
        var weather: JournalWeather?
        if let t = fields["temperature"].flatMap(Double.init), let c = fields["weather-code"].flatMap(Int.init) {
            weather = JournalWeather(temperatureC: t, code: c)
        }
        var attachments: [JournalAttachment] = []
        for kind in JournalAttachmentKind.allCases {
            attachments += splitList(fields[kind.key]).map { JournalAttachment(kind: kind, fileName: $0) }
        }
        return JournalEntry(id: id, date: date, createdAt: created, updatedAt: updated, title: fields["title"] ?? "",
                            text: body, mood: fields["mood"].flatMap(JournalMood.init(rawValue:)),
                            feelings: splitList(fields["feelings"]), tags: splitList(fields["tags"]),
                            bookmarked: fields["bookmarked"]?.lowercased() == "true", location: location,
                            weather: weather, attachments: attachments,
                            prompt: fields["prompt"].flatMap { $0.isEmpty ? nil : $0 })
    }

    /// `yyyy-MM-dd-<first 8 of the id>`, the day as seen in `calendar`. Also the name of the attachments folder.
    public static func baseName(_ e: JournalEntry, calendar: Calendar) -> String {
        let p = calendar.dateComponents([.year, .month, .day], from: e.date)
        let short = e.id.uuidString.prefix(8).lowercased()
        return String(format: "%04d-%02d-%02d-", p.year ?? 0, p.month ?? 0, p.day ?? 0) + short
    }

    // MARK: Cleaning

    static func oneLine(_ s: String) -> String {
        s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Tags, feelings: one line each, no commas (the list separator), no blanks, no duplicates (case-insensitive).
    public static func cleanList(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in items {
            let clean = oneLine(item.replacingOccurrences(of: ",", with: " "))
                .split(separator: " ").joined(separator: " ")
            guard !clean.isEmpty, seen.insert(clean.lowercased()).inserted else { continue }
            out.append(clean)
        }
        return out
    }

    private static func list(_ items: [String]) -> String? {
        let clean = cleanList(items)
        return clean.isEmpty ? nil : clean.joined(separator: ", ")
    }

    private static func splitList(_ value: String?) -> [String] {
        guard let value else { return [] }
        return cleanList(value.components(separatedBy: ","))
    }

    // MARK: Dates

    static func stamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    static func parseDate(_ s: String, _ calendar: Calendar) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        return plainDate(s, calendar)
    }

    /// `yyyy-MM-dd` → noon that day (noon never slips to another day across zones or DST).
    static func plainDate(_ s: String, _ calendar: Calendar) -> Date? {
        let parts = s.split(separator: "-")
        guard s.count == 10, parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        return calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))
    }

    /// A stable id for a hand-made file: derived from its name, so it stays the same on every load.
    static func nameID(_ fileName: String) -> UUID {
        let hex = Array(SHA256.hex(Data("journal:\(fileName)".utf8)).prefix(32))
        let s = "\(String(hex[0..<8]))-\(String(hex[8..<12]))-\(String(hex[12..<16]))-\(String(hex[16..<20]))-\(String(hex[20..<32]))"
        return UUID(uuidString: s) ?? UUID()
    }
}
