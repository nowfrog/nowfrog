import Foundation

public enum AssistantTransactionKind: String, Sendable, CaseIterable {
    case expense, income
}

/// What Siri says back (and Shortcuts shows): one short paragraph per question, worked out from what the app already
/// holds. Never anything from the Diary (Journal, ExploreIT, SmileAI); Finance amounts only when the caller allows it.
public enum AssistantSpeech {
    typealias F = AssistantFormat

    // MARK: Books

    public struct ReadingBook: Equatable, Sendable {
        public var title: String
        public var author: String
        public var page: Int
        public var pages: Int

        public init(title: String, author: String, page: Int, pages: Int) {
            self.title = title
            self.author = author
            self.page = page
            self.pages = pages
        }
    }

    private static func percent(_ page: Int, _ pages: Int) -> Int {
        pages > 0 ? Int((Double(min(page, pages)) / Double(pages) * 100).rounded(.down)) : 0
    }

    private static func byline(_ b: ReadingBook) -> String {
        b.author.isEmpty ? b.title : "\(b.title) by \(b.author)"
    }

    public static func reading(_ books: [ReadingBook]) -> String {
        switch books.count {
        case 0:
            return "You're not reading anything right now."
        case 1:
            let b = books[0]
            var s = "You're reading " + byline(b)
            if b.page > 0 {
                s += ", page \(b.page)"
                if b.pages > 0 { s += " of \(b.pages) (\(percent(b.page, b.pages))%)" }
            }
            return s + "."
        default:
            let parts = books.map { b -> String in
                guard b.page > 0 else { return byline(b) }
                return byline(b) + " (page \(b.page)" + (b.pages > 0 ? " of \(b.pages)" : "") + ")"
            }
            return "You're reading \(books.count) books: " + F.list(parts) + "."
        }
    }

    public static func bookProgress(title: String, page: Int, pages: Int) -> String {
        pages > 0 ? "\(title): page \(page) of \(pages) (\(percent(page, pages))%)." : "\(title): page \(page)."
    }

    // MARK: TV

    public struct EpisodeInfo: Equatable, Sendable {
        public var season: Int
        public var number: Int
        public var name: String
        public var airDate: Date?

        public init(season: Int, number: Int, name: String, airDate: Date?) {
            self.season = season
            self.number = number
            self.name = name
            self.airDate = airDate
        }

        var label: String {
            "season \(season), episode \(number)" + (name.isEmpty ? "" : ", “\(name)”")
        }
    }

    /// `next`: the first aired episode not watched; `left`: aired and unwatched after it; `upcoming`: next to air.
    public static func nextEpisode(show: String, next: EpisodeInfo?, left: Int, upcoming: EpisodeInfo?, now: Date,
                                   calendar: Calendar) -> String {
        if let next {
            var s = "Next for \(show): \(next.label)."
            if left > 0 { s += " \(left) more aired after it." }
            return s
        }
        var s = "You're up to date with \(show)."
        if let upcoming, let date = upcoming.airDate {
            let label = upcoming.label
            s += " " + label.prefix(1).uppercased() + label.dropFirst() + " airs " + F.onDay(date, now: now, calendar: calendar) + "."
        } else {
            s += " No new episode is announced."
        }
        return s
    }

    public static func episodeMarked(show: String, season: Int, number: Int, nextLeft: Int) -> String {
        let tail = nextLeft > 0 ? "\(nextLeft) left to watch." : "You're up to date."
        return "Marked \(show) season \(season), episode \(number) as watched. " + tail
    }

    // MARK: Presence

    /// The platform's first three numbers, the headline with its change over the last week.
    public static func presence(_ platform: PresencePlatform, reading: PresenceReading?, weekChange: Double?) -> String {
        guard let reading, reading.status == .ok, !reading.metrics.isEmpty else {
            return "No \(platform.name) numbers yet. Add your profile in Social › Presence."
        }
        let parts = platform.metrics.compactMap { m -> (PresencePlatform.Metric, Double)? in
            reading.metrics[m.key].map { (m, $0) }
        }.prefix(3)
        var out: [String] = []
        for (i, (metric, value)) in parts.enumerated() {
            var s = F.number(value) + " " + metric.label.lowercased()
            if i == 0, let change = weekChange, change != 0 {
                s += " (" + (change > 0 ? "+" : "") + F.number(change) + " this week)"
            }
            out.append(s)
        }
        return "\(platform.name): " + out.joined(separator: ", ") + "."
    }

    // MARK: Shop

    public static func shopSales(count: Int, revenue: Decimal) -> String {
        guard count > 0 else { return "No FrogShop sales this month yet." }
        let head = F.count(count, "FrogShop sale") + " this month"
        return revenue > 0 ? head + ", for " + F.money(revenue, currency: "EUR") + "." : head + "."
    }

    // MARK: Agenda

    public static func agenda(_ agenda: TodayAgenda, reminders: TodayReminders, now: Date, calendar: Calendar) -> String {
        var sentences: [String] = []
        let today = agenda.today.sorted { a, b in
            if a.isAllDay != b.isAllDay { return a.isAllDay }
            return a.start < b.start
        }
        if today.isEmpty {
            sentences.append(reminders.total == 0 ? "Nothing on today." : "No events today.")
            if let next = agenda.next {
                var s = "Next: \(next.event.title) " + F.onDay(next.start, now: now, calendar: calendar)
                if !next.isAllDay { s += " at " + F.time(next.start, calendar: calendar) }
                sentences.append(s + ".")
            }
        } else {
            let items = today.map { o in
                o.isAllDay ? "\(o.event.title) all day" : "\(o.event.title) at \(F.time(o.start, calendar: calendar))"
            }
            sentences.append("Today: " + F.list(items) + ".")
        }
        if reminders.total > 0 {
            var items = reminders.items.map { r -> String in
                if ReminderQueries.isOverdue(r, now: now, calendar: calendar) { return "\(r.title) (overdue)" }
                if let due = r.due, due.hasTime { return "\(r.title) at \(F.time(due.date, calendar: calendar))" }
                return r.title
            }
            let more = reminders.total - reminders.items.count
            if more > 0 { items.append("\(more) more") }
            sentences.append("Reminders: " + F.list(items) + ".")
        }
        return sentences.joined(separator: " ")
    }

    // MARK: Activity

    /// `sections`: busiest first, with their display names.
    public static func activity(total: Int, sections: [(name: String, count: Int)]) -> String {
        guard total > 0 else { return "Nothing recorded yet today." }
        var parts = sections.prefix(3).map { "\($0.count) in \($0.name)" }
        let rest = sections.dropFirst(3).reduce(0) { $0 + $1.count }
        if rest > 0 { parts.append("\(rest) more") }
        return F.count(total, "thing") + " recorded today: " + F.list(parts) + "."
    }

    // MARK: Queue

    public static func queue(upcoming: Int, overdue: Int, next: (channel: String, at: Date?)?, now: Date, calendar: Calendar) -> String {
        guard upcoming > 0 || overdue > 0 else { return "The Queue is empty." }
        var s = (upcoming > 0 ? F.count(upcoming, "post") : "No posts") + " waiting in the Queue"
        if overdue > 0 { s += ", \(overdue) overdue" }
        s += "."
        if let next {
            if let date = next.at {
                s += " Next: \(next.channel) " + F.onDay(date, now: now, calendar: calendar) + " at " + F.time(date, calendar: calendar) + "."
            } else {
                s += " Next: \(next.channel), at Buffer's next free slot."
            }
        }
        return s
    }

    // MARK: Finance

    public static let financeAmountsSetting = "Allow Siri & Claude to read amounts"

    public static func finance(month: FinanceMonthSummary?, expenses: Int, incomes: Int, amounts: Bool) -> String {
        let e = F.count(expenses, "expense")
        let i = F.count(incomes, "income")
        guard amounts, let month else {
            return "This month: \(e) and \(i). Amounts stay private: turn on “\(financeAmountsSetting)” in Finance settings to hear them."
        }
        let spent = month.spent < 0 ? -month.spent : month.spent
        return "This month: spent \(F.money(spent, currency: "EUR")) in \(e), received \(F.money(month.income, currency: "EUR")) in \(i)."
    }

    public static func transactionLogged(kind: AssistantTransactionKind, amount: Decimal, currency: String, account: String,
                                         payee: String, amounts: Bool) -> String {
        var s = kind == .expense ? "Expense" : "Income"
        if amounts { s += " of " + F.money(amount < 0 ? -amount : amount, currency: currency) }
        if !payee.isEmpty { s += (kind == .expense ? " at " : " from ") + payee }
        return s + " logged in \(account)."
    }
}
