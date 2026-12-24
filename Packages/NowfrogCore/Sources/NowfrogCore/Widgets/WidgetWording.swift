import Foundation

/// The short texts the widgets print next to an episode and a reminder. Pure: the widget passes its own time and
/// date formatting, so the rules can be tested without a locale.
public enum WidgetWording {
    // MARK: Episodes

    /// "S13 · E1": no zero padding, readable at a glance.
    public static func episodeCode(season: Int, number: Int) -> String { "S\(season) · E\(number)" }

    /// The episode's name when it is a real title; nil for an empty name or one that only repeats a number
    /// ("13", "Episode 13", "Ep. 13", "Episodio 13", "#13", "第13話") or is a placeholder ("TBA").
    public static func episodeTitle(_ name: String?) -> String? {
        guard let t = name?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        let lower = t.lowercased()
        if ["tba", "tbd", "tbc", "untitled", "n/a", "-", "—"].contains(lower) { return nil }
        let numbered = #"^(episode|episodio|episodi|épisode|episódio|ep|puntata|folge|capitulo|capítulo|chapter|part|parte|#)?\s*\.?\s*#?\s*\d+$"#
        if lower.range(of: numbered, options: .regularExpression) != nil { return nil }
        if t.range(of: #"^第\s*\d+\s*[話话回集]$"#, options: .regularExpression) != nil { return nil }
        return t
    }

    /// "S13 · E1 · The Title", or just "S13 · E1" when the name is not a real title. Other items keep their
    /// subtitle. A snapshot written before the episode fields existed has "S13E01 · name": read the same way.
    public static func episodeHeadline(_ item: WidgetItem) -> String {
        guard item.kind == .episode else { return item.subtitle }
        if let s = item.season, let n = item.episodeNumber {
            return [episodeCode(season: s, number: n), episodeTitle(item.episodeName)].compactMap { $0 }.joined(separator: " · ")
        }
        return legacyHeadline(item.subtitle)
    }

    static func legacyHeadline(_ subtitle: String) -> String {
        let pattern = #"^S(\d+)E(\d+)(?:\s*·\s*(.*))?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: subtitle, range: NSRange(subtitle.startIndex..., in: subtitle)),
              let sr = Range(m.range(at: 1), in: subtitle), let nr = Range(m.range(at: 2), in: subtitle),
              let s = Int(subtitle[sr]), let n = Int(subtitle[nr]) else { return subtitle }
        let name = Range(m.range(at: 3), in: subtitle).map { String(subtitle[$0]) }
        return [episodeCode(season: s, number: n), episodeTitle(name)].compactMap { $0 }.joined(separator: " · ")
    }

    public enum EpisodeWhen: Equatable, Sendable {
        /// Still to come today, at this time.
        case airs(Date)
        /// Came out today.
        case new
    }

    /// An air time still to come, or "New" on the day it came out; nil for an episode from the backlog.
    public static func episodeWhen(_ item: WidgetItem, now: Date, calendar: Calendar) -> EpisodeWhen? {
        guard item.kind == .episode else { return nil }
        if let a = item.airs, a > now { return .airs(a) }
        if let r = item.released ?? item.airs, r <= now, calendar.isDate(r, inSameDayAs: now) { return .new }
        return nil
    }

    public static func episodeWhenText(_ when: EpisodeWhen, time: (Date) -> String) -> String {
        switch when {
        case .airs(let d): return time(d)
        case .new: return "New"
        }
    }

    /// The whole line: "S13 · E1 · The Title · 21:00", "S13 · E1 · New", "S2 · E3".
    public static func episodeLine(_ item: WidgetItem, now: Date, calendar: Calendar, time: (Date) -> String) -> String {
        let when = episodeWhen(item, now: now, calendar: calendar).map { episodeWhenText($0, time: time) }
        return [episodeHeadline(item), when].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: Reminders

    /// What a reminder row shows on the right: nothing without a date; the time on its day ("Today" when it has no
    /// time); "Tomorrow", "Yesterday"; the weekday within a week either way; else the date. Overdue is shown by colour.
    public static func reminderDue(_ r: WidgetReminder, now: Date, calendar: Calendar, time: (Date) -> String,
                                   weekday: (Date) -> String, date: (Date) -> String) -> String? {
        guard let d = r.due else { return nil }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: d)).day ?? 0
        switch days {
        case 0: return r.hasTime ? time(d) : "Today"
        case 1: return r.hasTime ? "Tomorrow " + time(d) : "Tomorrow"
        case -1: return "Yesterday"
        case -6 ... -2, 2...6: return weekday(d)
        default: return date(d)
        }
    }
}
