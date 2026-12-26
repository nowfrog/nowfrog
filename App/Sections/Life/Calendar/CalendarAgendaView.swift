import SwiftUI
import UIKit
import NowfrogCore

/// The list view: the days that have something, from the selected day on. Scrolling up loads earlier weeks and
/// scrolling down later ones, a block at a time (no buttons). Each block is worked out once, for its own days only:
/// building every year at once froze the app. Blocks are fetched ahead, while about a screen and a half is still
/// left to scroll, so the end of what is loaded is never reached; earlier days are added above without moving what is
/// on screen (`AgendaScrollKeeper`), and nothing else ever moves the list.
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
        // one change at a time: the keeper counts on the list holding only what it was told when the days go in above
        if m.below < reach, loadLater() { return }
        if ready, up, m.above < reach { loadEarlier(proxy) }
    }

    /// Adds the block after the loaded range; true when the list changed.
    @discardableResult
    private func loadLater() -> Bool {
        guard !loading, !reachedLast else { return false }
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
        return !added.isEmpty || reachedLast
    }

    /// Adds the block before the loaded range. With the list's collection view at hand (`keeper`) a row on screen is
    /// put back exactly where it was once the days are laid out, in the same frame, so nothing on screen moves; without
    /// it, the old way: the day that was on top is put back on top afterwards.
    private func loadEarlier(_ proxy: ScrollViewProxy?) {
        guard !loading, !reachedFirst else { return }
        guard keeper.canHold || proxy != nil else { return }
        loading = true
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
        // with the keeper each step changes the list's sections above the screen by a count known ahead: the days
        // added, the spinner on top (a section of its own) going; that one goes in a step of its own, once the days
        // are in, so a step never adds and removes as many
        let spinnerBefore = !reachedFirst && !sections.isEmpty
        let dropAfter = hitFirst && spinnerBefore && !added.isEmpty
        let reachNow = hitFirst && !dropAfter
        let spinnerAfter = !(reachedFirst || reachNow) && !(sections.isEmpty && added.isEmpty)
        let shift = added.count + (spinnerAfter ? 1 : 0) - (spinnerBefore ? 1 : 0)
        var held = false
        if shift != 0 {
            held = keeper.hold(shift: shift) {
                if dropAfter { dropTopSpinner() } else { loadedEarlier() }
            }
        }
        withTransaction(Self.still) {
            from = begin
            if hitFirst && !(held && dropAfter) { reachedFirst = true }
            if !added.isEmpty { sections = added + sections }
        }
        if held { return }
        guard !added.isEmpty, let proxy else { loading = false; return }
        // keep the day that was on top where it was, the earlier days above it
        // (the proxy is only used on the main actor, where it came from)
        nonisolated(unsafe) let scroller = proxy
        Task { @MainActor in
            if let anchor { withTransaction(Self.still) { scroller.scrollTo(anchor, anchor: .top) } }
            loading = false
        }
    }

    /// The first event's days are in: the spinner above them goes, the screen kept where it is.
    private func dropTopSpinner() {
        let held = keeper.hold(shift: -1) { loadedEarlier() }
        withTransaction(Self.still) { reachedFirst = true }
        if !held { loadedEarlier() }
    }

    private func loadedEarlier() {
        loading = false
        prefetch(up: false, proxy: nil)
    }

    private static var still: Transaction {
        var t = Transaction()
        t.disablesAnimations = true
        return t
    }
}

/// Where the list is: the points scrolled above the top, the points left below the bottom, the screen's height.
struct AgendaScrollMetrics: Equatable {
    var above: CGFloat
    var below: CGFloat
    var screen: CGFloat
}

/// The agenda list's collection view, and what keeps it still while days are added above. Before the days go in it
/// notes where a row on screen sits; once the list has laid them out (the content's height changes with the sections
/// counted in), it finds that same row again and scrolls by exactly how far the row moved, once, in the same layout
/// pass, so nothing on screen moves or flashes. Nothing else ever touches the scroll position: the rows sizing
/// themselves as they come into view while scrolling are the list's own business. If the list already kept its place,
/// the row did not move and nothing is added.
@MainActor
final class AgendaScrollKeeper {
    /// The latest scroll position, for the checks made after a prepend.
    var metrics: AgendaScrollMetrics?
    private weak var list: UICollectionView?
    private var observation: NSKeyValueObservation?
    private var pending: Pending?
    private var generation = 0

    /// A prepend waiting for the list to lay it out.
    private struct Pending {
        /// A row on screen (the lowest one: always below everything that changes) and its distance from the top of
        /// the visible area before the prepend.
        let item: IndexPath
        let top: CGFloat
        /// The list's sections before and the sections the prepend adds above that row (the spinner on top going
        /// counts as one less).
        let sections: Int
        let shift: Int
        let done: @MainActor () -> Void
    }

    var canHold: Bool { list?.window != nil }

    func attach(_ list: UICollectionView) {
        guard list !== self.list else { return }
        self.list = list
        observation = list.observe(\.contentSize, options: [.old, .new]) { [weak self] _, change in
            let changed = change.oldValue != change.newValue
            MainActor.assumeIsolated { if changed { self?.settle(final: false) } }
        }
    }

    /// Before days are added above: notes a row on screen. `shift` is the sections the change adds above it. Returns
    /// false (and `done` is never called) when there is no row on screen to keep.
    func hold(shift: Int, then done: @escaping @MainActor () -> Void) -> Bool {
        guard let cv = list, cv.window != nil, let item = cv.indexPathsForVisibleItems.max(),
              let frame = cv.layoutAttributesForItem(at: item)?.frame else { return false }
        generation += 1
        let g = generation
        pending = Pending(item: item, top: frame.minY - cv.contentOffset.y, sections: cv.numberOfSections, shift: shift, done: done)
        // in case no layout pass reported the new height: checked on the next turns of the run loop, then given up
        Task { @MainActor [weak self] in
            for delay in [0, 100, 400] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard let self, self.generation == g, self.pending != nil else { return }
                self.list?.layoutIfNeeded()
                self.settle(final: delay == 400)
            }
        }
        return true
    }

    func cancel() {
        generation += 1
        pending = nil
    }

    /// The prepend is laid out: the noted row is put back where it was, once. Until then (the sections not counted in
    /// yet) nothing happens; `final` gives up and lets the next load go.
    private func settle(final: Bool) {
        guard let p = pending, let cv = list else { return }
        guard cv.numberOfSections == p.sections + p.shift else {
            if final { finish() }
            return
        }
        let item = IndexPath(item: p.item.item, section: p.item.section + p.shift)
        if item.section >= 0, item.section < cv.numberOfSections, item.item < cv.numberOfItems(inSection: item.section),
           let frame = cv.layoutAttributesForItem(at: item)?.frame {
            let moved = (frame.minY - cv.contentOffset.y) - p.top
            if abs(moved) > 0.5 { cv.contentOffset.y += moved }
        }
        finish()
    }

    private func finish() {
        guard let p = pending else { return }
        pending = nil
        generation += 1
        p.done()
    }
}

/// Finds the list's collection view from inside it (a day's header) for the keeper.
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
                if let list = v as? UICollectionView {
                    keeper.attach(list)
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
