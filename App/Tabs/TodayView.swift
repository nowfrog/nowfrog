import SwiftUI
import NowfrogCore

/// Today: a glanceable feed of what matters today, from every section's data already on the phone (no waiting for
/// a server). Each card opens its section; the owner reorders and hides cards with Edit. The Diary never appears here.
struct TodayView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var editing = false

    var body: some View {
        let model = env.today
        let content = TodayContent(env: env, model: model)
        let cards = model.preferences.visible(available: content.available)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(content.now.formatted(.dateTime.weekday(.wide).day().month(.wide)).uppercased())
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)

                attention
                FinanceIncomeTodayRow()
                FinancePlanTodayRow()

                // this year's Wrapped (December) leads the feed while it is out
                if cards.contains(.wrapped) {
                    TodayWrappedCard()
                }

                ForEach(cards.filter { $0 != .wrapped }) { card in
                    cardView(card, content)
                }

                if cards.allSatisfy({ $0 == .lifeClock || $0 == .wrapped }) {
                    quietDay
                }

                connectRow(content.connect)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Today")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { editing = true }
                    .accessibilityLabel("Edit Today")
            }
        }
        .sheet(isPresented: $editing) {
            TodayEditSheet(available: content.available)
        }
        .onAppear {
            env.tvShows.tick()
            model.appeared(env)
            env.wrapped.refresh(env)
        }
        .onChange(of: env.showMusic) { _, open in
            // Back from the Spotifrog world: what was just played becomes "Continue listening".
            if !open { Task { await model.refreshMusic(env) } }
        }
        .onChange(of: env.rss.revision) {
            Task { await model.refreshRSS(env) }
        }
        .onChange(of: env.games.activityRevision) {
            model.reloadActivity()
        }
        .refreshable {
            await env.syncAll()
            await model.refresh(env)
        }
    }

    @ViewBuilder private func cardView(_ card: TodayCard, _ c: TodayContent) -> some View {
        switch card {
        case .lifeClock: TodayLifeClockCard()
        case .timeSpent: TodayTimeSpentCard()
        case .calendar: TodayCalendarCard(agenda: c.agenda, now: c.now)
        case .reminders: TodayRemindersCard(summary: c.reminders, now: c.now)
        case .subscriptions: TodayRenewalsCard(renewals: c.renewals)
        case .counters: TodayCountersCard(rows: c.counters)
        case .music: TodayMusicCard(music: c.music, weekly: c.freshWeekly)
        case .tvShows: TodayTVCard(tv: c.tv)
        case .movies:
            if let m = c.moviePick { TodayMovieCard(movie: m, watchlistCount: c.watchlistCount, list: c.watchlistSlug) }
        case .books: TodayBooksCard(books: c.books)
        case .games: TodayGamesCard(games: c.games)
        case .social: TodaySocialCard(social: c.social)
        case .shop: TodayShopCard(shop: c.shop, now: c.now)
        case .presence: TodayPresenceCard(rows: c.presence)
        case .rss: TodayRSSCard(unread: c.rssUnread, today: c.rssToday, top: c.rssTop)
        case .activity: TodayActivityCard(activity: c.activity)
        case .voiceMemos:
            if let m = c.lastMemo { TodayVoiceMemoCard(memo: m, count: c.memoCount) }
        case .notes: TodayNotesCard(rows: c.notes, count: c.noteCount)
        case .wrapped: EmptyView()
        }
    }

    private var quietDay: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("A quiet day").font(.headline)
            Text("Events, reminders, renewals, what you're watching, reading and playing show up here as they come.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .card()
    }

    /// One compact row for the services that need a login before their card can show anything.
    @ViewBuilder private func connectRow(_ services: [ServiceID]) -> some View {
        if !services.isEmpty {
            Button {
                env.showSettings = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "link")
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Connect").font(.subheadline.weight(.semibold))
                        Text(services.map { ServiceCatalog.descriptor($0).name }.joined(separator: ", "))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18, style: .continuous))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Settings to log in")
        }
    }

    /// Services that need the user (login expired, errors), as in the mockup's connection hint.
    @ViewBuilder private var attention: some View {
        let problems = ServiceCatalog.all.filter { (env.statuses[$0.id] ?? ConnectionStatus()).health == .bad }
        if !problems.isEmpty {
            Button {
                env.showSettings = true
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    Label("\(problems.count) connection\(problems.count == 1 ? "" : "s") need attention", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(.red)
                    ForEach(problems, id: \.id) { d in
                        HStack {
                            StatusDot(health: .bad)
                            Text(d.name).foregroundStyle(.primary)
                            Spacer()
                            Text((env.statuses[d.id] ?? ConnectionStatus()).summary(now: .now))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .card()
            }
            .buttonStyle(.plain)
        }
    }
}

/// Edit: drag to reorder, switch cards off. Saved at once in Documents/Profile/today.json.
struct TodayEditSheet: View {
    let available: Set<TodayCard>
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let model = env.today
        NavigationStack {
            List {
                Section {
                    ForEach(model.preferences.order) { card in
                        Toggle(isOn: binding(card)) {
                            HStack(spacing: 12) {
                                TodayCardIcon(card: card, size: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(card.title)
                                    if !available.contains(card) {
                                        Text("Nothing to show today")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .onMove { from, to in
                        model.update { $0.move(fromOffsets: from, toOffset: to) }
                    }
                } footer: {
                    Text("Cards with nothing to show today stay out of the way on their own. The Diary never appears on Today.")
                }

                Section {
                    Button("Reset to Default Order") {
                        model.update { $0 = TodayPreferences() }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Edit Today")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Couldn't save", isPresented: Binding(get: { model.errorMessage != nil },
                                                        set: { if !$0 { model.errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
        }
    }

    private func binding(_ card: TodayCard) -> Binding<Bool> {
        let model = env.today
        return Binding(get: { !model.preferences.isHidden(card) },
                       set: { on in model.update { $0.setHidden(card, !on) } })
    }
}
