import SwiftUI
import UIKit
import NowfrogCore

/// The list view: the days that have something, from the selected day on. Scrolling up loads earlier weeks and
/// scrolling down later ones, a block at a time (no buttons). Each block is worked out once, for its own days only:
/// building every year at once froze the app. Blocks are fetched ahead, while about a screen and a half is still
/// left to scroll, so the end of what is loaded is never reached; earlier days are added above without moving what is
/// on screen (`AgendaScrollKeeper`).
struct CalendarAgendaView: View {
    @Environment(AppEnvironment.self) private var env
    let start: Date
    let reminders: [Reminder]
    let actions: CalendarActions

    @State private var sections: [CalendarDayItems] = []
    /// The loaded range: `from` included, `to` excluded.
    @State private var from = Date()
    @State private var to = Date()
    /// Earlier blocks load only after the list has settled on the selected day (not on its first layout).
    @State private var ready = false
    @State private var loading = false
    @State private var reachedFirst = false
    @State private var reachedLast = false
    /// The list's scroll view, kept still while days are added above.
    @State private var keeper = AgendaScrollKeeper()

    private static let block = 60
    /// Empty blocks are skipped in one go, up to this many.
    private static let skipLimit = 12
    /// The next block is fetched while this many screen heights are still left to scroll.
    private static let ahead: CGFloat = 1.5

    var body: some View {
        let cal = env.calendar.calendar
        ScrollViewReader { proxy in
            List {
                if !reachedFirst && !sections.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
                ForEach(sections, id: \.day) { day in
                    Section {
                        ForEach(day.all) { entry in
                            CalendarEntryRow(entry: entry, day: day.day, actions: actions)
                        }
                    } header: {
                        Text(CalendarText.dayTitle(day.day, calendar: cal))
                            .background(AgendaScrollFinder(keeper: keeper))
                    }
                    .id(day.day)
                }
                if !reachedLast {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .onAppear { loadLater() }
                }
            }
            .listStyle(.insetGrouped)
            .scrollBounceBehavior(.always)
            .onScrollGeometryChange(for: AgendaScrollMetrics.self) { g in
                AgendaScrollMetrics(above: g.contentOffset.y + g.contentInsets.top,
                                    below: g.contentSize.height + g.contentInsets.bottom - g.contentOffset.y - g.containerSize.height,
                                    screen: g.containerSize.height)
            } action: { old, new in
                keeper.metrics = new
                prefetch(up: new.above < old.above, proxy: proxy)
            }
            .overlay {
                if sections.isEmpty && reachedLast && reachedFirst {
                    ContentUnavailableView("No Events", systemImage: "calendar")
                        .allowsHitTesting(false)
                }
            }
            .task(id: start) { await reset() }
            .onChange(of: env.calendar.events) { reload() }
        }
    }

    /// The first event ever (nothing earlier to load) and the last one that does not repeat forever.
    private var bounds: (first: Date, last: Date?) {
        let cal = env.calendar.calendar
        var first = Date.distantFuture, last = Date.distantPast, endless = false
        for e in env.calendar.events {
            let s: Date
            switch e.time {
            case .allDay(let f, _): s = f.start(in: cal)
            case .timed(let t, _, _): s = t
            }
            first = min(first, s)
            last = max(last, s)
            if e.recurrence != nil { endless = true }
        }
        return (first, endless ? nil : last)
    }

    private func items(_ a: Date, _ b: Date) -> [CalendarDayItems] {
        let cal = env.calendar.calendar
        let days = cal.dateComponents([.day], from: a, to: b).day ?? 0
        return CalendarQueries.agenda(occurrences: env.calendar.occurrences(from: a, to: b),
                                      reminders: CalendarQueries.remindersDue(reminders, from: a, to: b),
                                      from: a, days: days, calendar: cal)
    }

    private func shifted(_ d: Date, _ days: Int) -> Date {
        let cal = env.calendar.calendar
        return EventDay(d, in: cal).adding(days: days).start(in: cal)
    }

    private func reset() async {
        keeper.cancel()
        loading = false
        ready = false
        reachedFirst = false
        reachedLast = false
        from = EventDay(start, in: env.calendar.calendar).start(in: env.calendar.calendar)
        to = from
        sections = []
        loadLater()
        reachedFirst = bounds.first >= from
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        ready = true
        // the block before the selected day is fetched straight away, above what is on screen
        if keeper.canHold { loadEarlier(nil) }
    }

    /// The same range worked out again (an event added, edited or deleted).
    private func reload() {
        sections = items(from, to)
    }

    /// Fetches the next block while there is still `ahead` screens to scroll towards it: later days whenever the
    /// bottom is that near, earlier ones only while scrolling up (adding them scrolls the list down by what they add,
    /// so it can never set off another load by itself).
    private func prefetch(up: Bool, proxy: ScrollViewProxy?) {
        guard let m = keeper.metrics, m.screen > 0 else { return }
        let reach = m.screen * Self.ahead
        if m.below < reach { loadLater() }
        if ready, up, m.above < reach { loadEarlier(proxy) }
    }

    private func loadLater() {
        guard !loading, !reachedLast else { return }
        loading = true
        defer { loading = false }
        let last = bounds.last
        var added: [CalendarDayItems] = []
        var n = 0
        repeat {
            let next = shifted(to, Self.block)
            added += items(to, next)
            to = next
            n += 1
            if let last, to > last { reachedLast = true }
        } while added.isEmpty && !reachedLast && n < Self.skipLimit
        if n >= Self.skipLimit && added.isEmpty { reachedLast = true }
        sections += added
    }

    /// Adds the block before the loaded range. With the list's scroll view at hand (`keeper`) the list is scrolled by
    /// exactly what was added, in the same frame, so nothing on screen moves; without it, the old way: the day that was
    /// on top is put back on top afterwards.
    private func loadEarlier(_ proxy: ScrollViewProxy?) {
        guard !loading, !reachedFirst else { return }
        let keeps = keeper.canHold
        guard keeps || proxy != nil else { return }
        loading = true
        if keeps { keeper.hold() }
        let first = bounds.first
        let anchor = sections.first?.day
        var begin = from
        var hitFirst = false
        var added: [CalendarDayItems] = []
        var n = 0
        repeat {
            let previous = shifted(begin, -Self.block)
            added = items(previous, begin) + added
            begin = previous
            n += 1
            if begin <= first { hitFirst = true }
        } while added.isEmpty && !hitFirst && n < Self.skipLimit
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            from = begin
            if hitFirst { reachedFirst = true }
            if !added.isEmpty { sections = added + sections }
        }
        if keeps {
            keeper.endHold(after: .milliseconds(250)) {
                loading = false
                prefetch(up: false, proxy: nil)
            }
            return
        }
        guard !added.isEmpty, let proxy else { loading = false; return }
        // keep the day that was on top where it was, the earlier days above it
        // (the proxy is only used on the main actor, where it came from)
        nonisolated(unsafe) let scroller = proxy
        Task { @MainActor in
            if let anchor { withTransaction(still) { scroller.scrollTo(anchor, anchor: .top) } }
            loading = false
        }
    }
}

/// Where the list is: the points scrolled above the top, the points left below the bottom, the screen's height.
struct AgendaScrollMetrics: Equatable {
    var above: CGFloat
    var below: CGFloat
    var screen: CGFloat
}

/// The agenda list's scroll view, and what keeps it still while days are added above: from `hold()` until the hold
/// ends, every change of the content's height (the days added, the spinner on top gone) is added to the scroll offset
/// as it happens, inside the same layout pass, so the rows on screen never move or flash. If the list already kept
/// its place itself, nothing is added.
@MainActor
final class AgendaScrollKeeper {
    /// The latest scroll position, for the checks made after a hold.
    var metrics: AgendaScrollMetrics?
    private weak var scrollView: UIScrollView?
    private var observation: NSKeyValueObservation?
    private var holding = false
    private var expected: CGFloat = 0
    private var generation = 0

    var canHold: Bool { scrollView?.window != nil }

    func attach(_ s: UIScrollView) {
        guard s !== scrollView else { return }
        scrollView = s
        observation = s.observe(\.contentSize, options: [.old, .new]) { [weak self] _, change in
            let old = change.oldValue?.height ?? 0, new = change.newValue?.height ?? 0
            MainActor.assumeIsolated { self?.heightChanged(from: old, to: new) }
        }
    }

    func hold() {
        guard let s = scrollView else { return }
        generation += 1
        holding = true
        expected = s.contentOffset.y
    }

    /// Ends the hold after `delay` (time for the list to lay out what was added), then `done`.
    func endHold(after delay: Duration, then done: @escaping @MainActor () -> Void) {
        let g = generation
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, self.generation == g else { return }
            self.holding = false
            done()
        }
    }

    func cancel() {
        generation += 1
        holding = false
    }

    private func heightChanged(from old: CGFloat, to new: CGFloat) {
        guard holding, let s = scrollView, new != old else { return }
        let delta = new - old
        if abs(s.contentOffset.y - (expected + delta)) < 0.5 {
            // the list moved by it already
            expected = s.contentOffset.y
            return
        }
        s.contentOffset.y += delta
        expected = s.contentOffset.y
    }
}

/// Finds the list's scroll view from inside it (a day's header) for the keeper.
private struct AgendaScrollFinder: UIViewRepresentable {
    let keeper: AgendaScrollKeeper

    func makeUIView(context: Context) -> Finder {
        let v = Finder()
        v.keeper = keeper
        return v
    }

    func updateUIView(_ v: Finder, context: Context) {
        v.keeper = keeper
        v.find()
    }

    final class Finder: UIView {
        weak var keeper: AgendaScrollKeeper?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            find()
        }

        func find() {
            guard window != nil, let keeper else { return }
            var up = superview
            while let v = up {
                if let s = v as? UIScrollView {
                    keeper.attach(s)
                    return
                }
                up = v.superview
            }
        }
    }
}

/// Finds events by title, place or notes; upcoming first, then past ones.
struct CalendarSearchSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    let onOpen: (EventOccurrence) -> Void

    var body: some View {
        let model = env.calendar
        let results = CalendarQueries.search(query, events: model.events, now: Date(), calendar: model.calendar)
        NavigationStack {
            List {
                PageSearchSection()
                ForEach(results) { result in
                    Button {
                        onOpen(result.occurrence)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(model.color(result.event))
                                .frame(width: 4)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(result.event.title).foregroundStyle(.primary)
                                Text(whenText(result.occurrence))
                                    .font(.subheadline)
                                    .foregroundStyle(result.isUpcoming ? Color.secondary : Color.secondary.opacity(0.7))
                                if !result.event.location.isEmpty {
                                    Text(result.event.location)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            if result.event.recurrence != nil {
                                Image(systemName: "repeat").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.plain)
            .scrollBounceBehavior(.basedOnSize)
            .overlay {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ContentUnavailableView("Search Events", systemImage: "magnifyingglass",
                                           description: Text("Titles, places and notes, in every calendar."))
                        .allowsHitTesting(false) // the field is under it, in the list
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .allowsHitTesting(false)
                }
            }
            .contentSearchable(text: $query, prompt: "Events, places, notes")
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func whenText(_ o: EventOccurrence) -> String {
        if o.isAllDay { return o.start.formatted(date: .abbreviated, time: .omitted) + " · all-day" }
        return o.start.formatted(date: .abbreviated, time: .shortened)
    }
}
