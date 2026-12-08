import Foundation

/// A row of the Up Next list; `index` is the position in `PlayQueue.upcoming`.
public struct QueueRow: Equatable, Sendable {
    public let key: String
    public let track: Track
    public let index: Int
}

/// Pure helpers of `SF/src/core/player/progress.ts` (clock texts, stable row keys, Up Next / Autoplay sections).
public enum PlayerProgress {
    /// "0:00", "3:34", "1:02:05"; invalid values → "0:00".
    public static func formatClock(_ sec: Double) -> String {
        let total = sec.isFinite && sec > 0 ? Int(sec.rounded(.down)) : 0
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "−1:58" (typographic minus); unknown duration → "--:--". Elapsed floors, remaining ceils, so they add up.
    public static func formatRemaining(_ positionSec: Double, _ durationSec: Double) -> String {
        guard durationSec.isFinite, durationSec > 0 else { return "--:--" }
        let pos = positionSec.isFinite ? min(max(positionSec, 0), durationSec) : 0
        return "−" + formatClock((durationSec - pos.rounded(.down)).rounded(.up))
    }

    /// SwiftUI `onMove` destination (counted before removal) → final index.
    public static func moveTarget(from: Int, destination: Int) -> Int { from < destination ? destination - 1 : destination }

    public static func upcomingKeys(_ tracks: [Track]) -> [String] {
        var seen: [String: Int] = [:]
        return tracks.map { t in
            let n = seen[t.id, default: 0]
            seen[t.id] = n + 1
            return "\(t.id)#\(n)"
        }
    }

    public static func queueSections(_ q: PlayQueue) -> (next: [QueueRow], autoplay: [QueueRow]) {
        let tracks = q.upcoming
        let keys = upcomingKeys(tracks)
        let u = q.upNext.count
        var next: [QueueRow] = [], auto: [QueueRow] = []
        for (i, t) in tracks.enumerated() {
            let row = QueueRow(key: keys[i], track: t, index: i)
            let generated = i >= u && q.autoplay[q.order[q.index + 1 + (i - u)]]
            if generated { auto.append(row) } else { next.append(row) }
        }
        return (next, auto)
    }

    public static func sectionMove(_ rows: [QueueRow], from: Int, destination: Int) -> (from: Int, to: Int)? {
        guard rows.indices.contains(from) else { return nil }
        let target = min(max(moveTarget(from: from, destination: destination), 0), rows.count - 1)
        return (rows[from].index, rows[target].index)
    }
}

extension PlayerProgress {
    /// Context title in the active language: contexts with a stable identity (Liked, Recent, Downloaded, mixes,
    /// Your Radio, Stats) are re-translated; the others keep the saved title.
    static func localizedTitle(_ c: PlayContext, _ tr: SFTranslator) -> String {
        switch c.type {
        case .liked: return tr.t("tabs.liked")
        case .recent: return tr.t("home.recent")
        case .downloads: return tr.t("library.filter.downloaded")
        case .mix:
            guard let id = c.id else { return c.title }
            if id == "weekly" { return tr.t("home.weekly.title") }
            if id.hasPrefix("daily:"), let n = Int(id.dropFirst(6)), id.dropFirst(6).allSatisfy(\.isNumber) {
                return tr.t("home.mix.title", ["n": .number(Double(n))])
            }
            return c.title
        case .radio: return c.id == "mine" ? tr.t("radio.mine") : c.title
        case .stats:
            if c.id == "topTracks" { return tr.t("stats.topTracks") }
            if c.id == "labels" { return tr.t("stats.title") }
            return c.title
        default: return c.title
        }
    }

    /// Source shown above the cover and in the queue; nothing for search, no context or a blank title.
    public static func sourceTitle(_ context: PlayContext?, _ tr: SFTranslator) -> String? {
        guard let c = context, c.type != .search, !c.title.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let title = localizedTitle(c, tr).trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : title
    }

    /// "Da · <title>" / "Playing from <title>"; "Autoplay" for an autoplay track; a radio's own title as is.
    public static func nowPlayingSource(_ q: PlayQueue, _ tr: SFTranslator) -> String? {
        let context = q.playContext
        if context?.type == .autoplay { return tr.t("player.autoplay") }
        guard let title = sourceTitle(context, tr) else { return nil }
        return context?.type == .radio ? title : tr.t("player.from", ["title": .string(title)])
    }
}
