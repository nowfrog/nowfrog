import Foundation

/// What a handler gets besides its args: the phone's calendar (in the zone the batch is applied in) and the time.
public struct ClaudeCommandContext: Sendable {
    public let calendar: Calendar
    public let now: Date
    /// Where the commands' staged files (photos Claude sent) are downloaded from; nil: none can be.
    public let files: (any ClaudeCommandFiles)?

    public init(calendar: Calendar, now: Date, files: (any ClaudeCommandFiles)? = nil) {
        self.calendar = calendar
        self.now = now
        self.files = files
    }

    /// The args as a typed value; a missing or wrong field throws a `DecodingError` (reported as bad arguments).
    func decode<T: Decodable>(_ type: T.Type, _ args: JSONValue) throws -> T {
        let data = try JSONEncoder().encode(args)
        return try JSONDecoder().decode(T.self, from: data)
    }

    var today: EventDay { EventDay(now, in: calendar) }

    func startOfDay(_ day: EventDay) -> Date { day.start(in: calendar) }

    /// Noon of the day (Finance keeps dated rows at noon so the day never shifts).
    func noon(_ day: EventDay) -> Date {
        EventDay.gregorian(calendar).date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12))
            ?? startOfDay(day)
    }

    /// The wall-clock time on that day in the phone's zone (a time skipped by a daylight-saving change moves on).
    func date(_ day: EventDay, _ time: CommandTime) -> Date {
        EventDay.gregorian(calendar).date(from: DateComponents(year: day.year, month: day.month, day: day.day,
                                                               hour: time.hour, minute: time.minute))
            ?? startOfDay(day).addingTimeInterval(Double(time.hour * 3600 + time.minute * 60))
    }

    func time(of date: Date) -> CommandTime {
        let c = EventDay.gregorian(calendar).dateComponents([.hour, .minute], from: date)
        return CommandTime(hour: c.hour ?? 0, minute: c.minute ?? 0)
    }
}

/// "HH:MM", 24 h.
struct CommandTime: Decodable, Equatable, Sendable {
    let hour: Int
    let minute: Int

    init(hour: Int, minute: Int) {
        self.hour = hour
        self.minute = minute
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let text = try c.decode(String.self).trimmingCharacters(in: .whitespaces)
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
              let h = Int(parts[0]), let m = Int(parts[1]), (0...23).contains(h), (0...59).contains(m) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not a time (HH:MM): \(text)")
        }
        hour = h
        minute = m
    }
}

/// An instant, ISO-8601 with its zone ("2026-12-16T11:00:00Z").
struct CommandInstant: Decodable, Equatable, Sendable {
    let date: Date

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let text = try c.decode(String.self)
        guard let d = ISO8601DateFormatter().date(from: text) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not a date and time (ISO-8601): \(text)")
        }
        date = d
    }
}

/// A decimal string ("12.50", "-3"); a JSON number is accepted too.
struct CommandAmount: Decodable, Equatable, Sendable {
    let value: Decimal

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let text = try? c.decode(String.self) {
            guard let v = Self.parse(text) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not an amount: \(text)")
            }
            value = v
        } else {
            let d = try c.decode(Double.self)
            guard d.isFinite, let v = Decimal(string: String(d), locale: Locale(identifier: "en_US_POSIX")) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not an amount")
            }
            value = v
        }
    }

    static func parse(_ text: String) -> Decimal? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard t.range(of: #"^[+-]?[0-9]{1,15}(\.[0-9]{1,8})?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: t.hasPrefix("+") ? String(t.dropFirst()) : t, locale: Locale(identifier: "en_US_POSIX"))
    }
}

/// "#RRGGBB", stored upper-case.
struct CommandColor: Decodable, Equatable, Sendable {
    let hex: String

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let text = try c.decode(String.self).trimmingCharacters(in: .whitespaces)
        guard text.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not a colour (#RRGGBB): \(text)")
        }
        hex = text.uppercased()
    }
}

extension String {
    /// Trimmed; nil when nothing is left.
    var commandText: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

enum ClaudeCommandArgs {
    /// "missing \"due.day\"", "\"reminderId\": Attempted to decode UUID…".
    static func describe(_ error: DecodingError) -> String {
        func path(_ keys: [CodingKey]) -> String {
            keys.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".").replacingOccurrences(of: ".[", with: "[")
        }
        switch error {
        case .keyNotFound(let key, let c):
            return "missing \"\(path(c.codingPath + [key]))\""
        case .typeMismatch(_, let c), .valueNotFound(_, let c):
            return "wrong type for \"\(path(c.codingPath))\""
        case .dataCorrupted(let c):
            let at = path(c.codingPath)
            return at.isEmpty ? c.debugDescription : "\"\(at)\": \(c.debugDescription)"
        @unknown default:
            return String(describing: error)
        }
    }

    /// Calendar weekdays (1 = Sunday … 7 = Saturday), sorted and unique.
    static func weekdays(_ list: [Int]?) throws -> [Int] {
        let w = list ?? []
        guard w.allSatisfy({ (1...7).contains($0) }) else { throw ClaudeCommandError.badArgument("weekdays are 1 (Sunday) to 7") }
        return Array(Set(w)).sorted()
    }

    static func interval(_ n: Int?, _ name: String) throws -> Int {
        let v = n ?? 1
        guard (1...999).contains(v) else { throw ClaudeCommandError.badArgument("\(name) is 1 to 999") }
        return v
    }
}
