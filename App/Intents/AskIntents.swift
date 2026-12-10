import AppIntents
import Foundation
import NowfrogCore

/// What "Ask nowfrog" can answer. Finance is a separate intent (it needs an unlocked phone); the Diary is never here.
enum NowfrogTopic: String, AppEnum {
    case reading, agenda, activity, queue, shopSales
    case youtube, instagram, scholar, scopus, linkedin, tiktok

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Topic" }

    static var caseDisplayRepresentations: [NowfrogTopic: DisplayRepresentation] {
        [
            .reading: DisplayRepresentation(title: "Reading", synonyms: ["books", "current book", "book"]),
            .agenda: DisplayRepresentation(title: "Agenda", synonyms: ["day", "today", "schedule", "calendar", "plans"]),
            .activity: DisplayRepresentation(title: "Activity", synonyms: ["activity count", "activities"]),
            .queue: DisplayRepresentation(title: "Queue", synonyms: ["social queue", "posts", "Buffer queue", "Buffer"]),
            .shopSales: DisplayRepresentation(title: "FrogShop Sales", synonyms: ["sales", "shop sales", "FrogShop"]),
            .youtube: DisplayRepresentation(title: "YouTube Numbers", synonyms: ["YouTube", "YouTube stats", "subscribers"]),
            .instagram: DisplayRepresentation(title: "Instagram Numbers", synonyms: ["Instagram", "Instagram stats", "followers"]),
            .scholar: DisplayRepresentation(title: "Scholar Numbers", synonyms: ["Google Scholar", "Scholar", "citations"]),
            .scopus: DisplayRepresentation(title: "Scopus Numbers", synonyms: ["Scopus"]),
            .linkedin: DisplayRepresentation(title: "LinkedIn Numbers", synonyms: ["LinkedIn"]),
            .tiktok: DisplayRepresentation(title: "TikTok Numbers", synonyms: ["TikTok"]),
        ]
    }

    var platform: PresencePlatform? {
        switch self {
        case .youtube: return .youtube
        case .instagram: return .instagram
        case .scholar: return .scholar
        case .scopus: return .scopus
        case .linkedin: return .linkedin
        case .tiktok: return .tiktok
        default: return nil
        }
    }
}

/// "What am I reading", "my agenda", "my YouTube numbers", "FrogShop sales this month", "my Activity", "my Queue".
struct AskNowfrogIntent: AppIntent {
    static var title: LocalizedStringResource { "Ask nowfrog" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription {
        IntentDescription("Answers from nowfrog: what you're reading, today's agenda, Activity, the Queue, FrogShop sales this month, or your Presence numbers.")
    }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Topic")
    var topic: NowfrogTopic

    @Dependency private var env: AppEnvironment

    static var parameterSummary: some ParameterSummary { Summary("Ask nowfrog about \(\.$topic)") }

    init() {}
    init(topic: NowfrogTopic) { self.topic = topic }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = await NowfrogAnswers.answer(topic, env: env)
        return .result(value: text, dialog: "\(text)")
    }
}

/// The answers themselves (also used by the dedicated intents below).
@MainActor
enum NowfrogAnswers {
    nonisolated static let calendar = Calendar.autoupdatingCurrent

    static func answer(_ topic: NowfrogTopic, env: AppEnvironment) async -> String {
        if let platform = topic.platform { return await presence(platform, env: env) }
        switch topic {
        case .reading: return await reading(env)
        case .agenda: return await agenda(env)
        case .activity: return await activity(env)
        case .queue: return await queue()
        case .shopSales: return shopSales(env)
        default: return ""
        }
    }

    static func reading(_ env: AppEnvironment) async -> String {
        let books = await IntentReads.books(env).books
            .filter { $0.status == .reading }
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        return AssistantSpeech.reading(books.map {
            AssistantSpeech.ReadingBook(title: $0.title, author: $0.firstAuthor, page: $0.lastReadingPage, pages: $0.pageCount)
        })
    }

    static func agenda(_ env: AppEnvironment) async -> String {
        let now = Date()
        let life = LifeStores.shared
        let cal = await life.calendar.snapshot()
        let range = TodayAgenda.range(now: now, calendar: calendar)
        let occurrences = CalendarQueries.visibleOccurrences(cal.events, calendars: cal.calendars, from: range.from, to: range.to,
                                                             calendar: calendar)
        let agenda = TodayAgenda.make(occurrences, now: now, calendar: calendar)
        let reminders = TodayReminders.make(await life.reminders.snapshot().reminders, now: now, calendar: calendar, limit: 5)
        return AssistantSpeech.agenda(agenda, reminders: reminders, now: now, calendar: calendar)
    }

    static func activity(_ env: AppEnvironment) async -> String {
        let model = ActivityModel()
        await model.load(env)
        let sections = ActivityHeatmap.breakdown(model.stamps, day: Date(), calendar: calendar)
        let total = sections.reduce(0) { $0 + $1.count }
        return AssistantSpeech.activity(total: total, sections: sections.map { (SectionRegistry.entry($0.section).title, $0.count) })
    }

    static func queue() async -> String {
        let store = SocialStores.shared.store
        await store.load()
        let snapshot = await store.snapshot()
        let now = Date()
        let defaultChannel = snapshot.state.activeChannelId
        let upcoming = SocialQueries.filter(snapshot.drafts, list: .upcoming, channel: nil, defaultChannel: defaultChannel, now: now)
        let overdue = SocialQueries.filter(snapshot.drafts, list: .overdue, channel: nil, defaultChannel: defaultChannel, now: now)
        let next = upcoming.min { a, b in
            switch (a.scheduledAt, b.scheduledAt) {
            case let (x?, y?): return x < y
            case (.some, .none): return true
            default: return false
            }
        }
        let nextInfo = next.map { d -> (channel: String, at: Date?) in
            let id = SocialQueries.channelId(of: d, defaultChannel: defaultChannel)
            let name = d.channelName ?? snapshot.state.channel(id)?.title ?? "the default channel"
            return (name, d.scheduledAt)
        }
        return AssistantSpeech.queue(upcoming: upcoming.count, overdue: overdue.count, next: nextInfo, now: now, calendar: calendar)
    }

    static func shopSales(_ env: AppEnvironment) -> String {
        let events = (try? ActivityLog(directory: env.folders.url(.shop)).read().events) ?? []
        let month = ShopStats.months(events, months: 1, now: Date(), calendar: calendar).last
        return AssistantSpeech.shopSales(count: month?.sold ?? 0, revenue: month?.revenue ?? 0)
    }

    static func presence(_ platform: PresencePlatform, env: AppEnvironment) async -> String {
        await env.presence.reload()
        let snapshots = env.presence.snapshots
        let good = PresenceTrends.latestGood(snapshots, platform)
        var change: Double?
        if let headline = good?.reading.headline {
            change = PresenceTrends.delta(PresenceTrends.series(snapshots, platform, headline.metric.key), .week)
        }
        return AssistantSpeech.presence(platform, reading: good?.reading, weekChange: change)
    }
}

/// "What's the next episode of Severance?"
struct NextEpisodeIntent: AppIntent {
    static var title: LocalizedStringResource { "Next Episode" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription { IntentDescription("Tells you the next episode to watch of a show, or when the next one airs.") }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Show")
    var show: ShowEntity

    @Dependency private var env: AppEnvironment

    static var parameterSummary: some ParameterSummary { Summary("Next episode of \(\.$show)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let found = try await TVIntentWork.next(show.id, env: env)
        let text = AssistantSpeech.nextEpisode(show: found.show.name, next: found.next.map(TVIntentWork.info), left: found.left,
                                               upcoming: found.upcoming.map(TVIntentWork.info), now: Date(),
                                               calendar: NowfrogAnswers.calendar)
        return .result(value: text, dialog: "\(text)")
    }
}

/// Finance, counts by default; amounts only with "Allow Siri & Claude to read amounts" on, and only on an unlocked phone.
struct FinanceSummaryIntent: AppIntent {
    static var title: LocalizedStringResource { "Finance This Month" }
    static var description: IntentDescription {
        IntentDescription("How many expenses and incomes this month. Amounts only when “Allow Siri & Claude to read amounts” is on in Finance settings.")
    }
    static var openAppWhenRun: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Dependency private var env: AppEnvironment

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let snapshot = await env.finance.store.snapshot()
        let calendar = NowfrogAnswers.calendar
        guard let month = calendar.dateInterval(of: .month, for: Date()) else { return .result(dialog: "No Finance data.") }
        let inMonth = snapshot.transactions.filter { month.contains($0.date) && $0.transferId == nil }
        let income = Set(snapshot.file.categories.filter(\.income).map(\.name))
        let summary = FinanceMath.summary(snapshot.transactions, accounts: snapshot.file.accounts, in: month, rates: snapshot.rates,
                                          incomeCategories: income)
        let text = AssistantSpeech.finance(month: summary, expenses: inMonth.filter { $0.amount < 0 }.count,
                                           incomes: inMonth.filter { $0.amount > 0 }.count,
                                           amounts: snapshot.file.settings.assistantAmounts)
        return .result(dialog: "\(text)")
    }
}
