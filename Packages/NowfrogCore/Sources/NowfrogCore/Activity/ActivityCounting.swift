import Foundation

/// Which logged events count as actions (Activity map, Today's counts, the Journal's "From your day").
///
/// Not counted:
/// - events marked with an `origin` (import, first sync, backfill), written by the sections since `origin` exists;
/// - Presence measurements (`.measured`), automatic readings even in logs written before they were marked `.sync`
///   (the user's action there is Take Snapshot Now, `.snapshotTaken`);
/// - **bursts**, the same rule applied to logs written before that: at least `burstSize` events of one section and
///   one kind, each within `burstGap` of the previous one, at `burstMeanGap` or less apart on average. A person does
///   not create twenty shop items or add twenty books in under two minutes; an importer does (the Shop's inventory
///   was built by importers writing hundreds of items a minute, and its first download logged each as "created").
///
/// Never a burst: counter taps (tapping fast is what a counter is for) and Finance (bank lines carry the day only,
/// so a day's payments share midnight, each a real payment).
public enum ActivityCounting {
    public static let burstSize = 20
    public static let burstGap: TimeInterval = 60
    public static let burstMeanGap: TimeInterval = 5

    /// The events that count, in their original order.
    public static func countable(_ events: [ActivityEvent]) -> [ActivityEvent] {
        let bursts = burstIndices(events)
        return events.enumerated().compactMap { i, e in
            e.isUserAction && !isAutomatic(e) && !bursts.contains(i) ? e : nil
        }
    }

    /// The same events, those inside a burst marked `.import` (an origin already set is kept).
    public static func markingBursts(_ events: [ActivityEvent]) -> [ActivityEvent] {
        let bursts = burstIndices(events)
        guard !bursts.isEmpty else { return events }
        return events.enumerated().map { i, e in
            guard bursts.contains(i), e.origin == nil else { return e }
            var marked = e
            marked.origin = .import
            return marked
        }
    }

    /// Positions (in `events`) of the events that belong to a burst.
    public static func burstIndices(_ events: [ActivityEvent]) -> Set<Int> {
        var groups: [String: [Int]] = [:]
        for (i, e) in events.enumerated() where canBurst(e) {
            groups["\(e.section.rawValue)|\(e.kind.rawValue)", default: []].append(i)
        }
        var out = Set<Int>()
        for indices in groups.values where indices.count >= burstSize {
            let sorted = indices.sorted { events[$0].at < events[$1].at }
            var run: [Int] = []
            func close() {
                defer { run.removeAll(keepingCapacity: true) }
                guard run.count >= burstSize, let first = run.first, let last = run.last else { return }
                let span = events[last].at.timeIntervalSince(events[first].at)
                if span / Double(run.count - 1) <= burstMeanGap { out.formUnion(run) }
            }
            for i in sorted {
                if let previous = run.last, events[i].at.timeIntervalSince(events[previous].at) > burstGap { close() }
                run.append(i)
            }
            close()
        }
        return out
    }

    /// Logged without an origin by older builds, yet never the user's doing.
    static func isAutomatic(_ e: ActivityEvent) -> Bool {
        e.section == .presence && e.kind == .measured
    }

    static func canBurst(_ e: ActivityEvent) -> Bool {
        e.kind != .counted && e.section != .finance
    }
}

extension ActivityStamp {
    /// The heatmap's stamps for logged events: only those that count (see `ActivityCounting`), the Diary left out.
    public static func counted(_ events: [ActivityEvent]) -> [ActivityStamp] {
        ActivityCounting.countable(events).filter { TodayPrivacy.isAllowed($0.section) }.map { ActivityStamp($0) }
    }
}
