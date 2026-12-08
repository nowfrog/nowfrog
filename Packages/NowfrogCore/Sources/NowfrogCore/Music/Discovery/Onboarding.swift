import Foundation

/// SF onboarding.ts: rules of the first launch (choosing artists): when to show it, initial grid, limits of the
/// choices, similar artists inserted after a choice and the bottom button's text. Pure logic.
public enum Onboarding {
    /// Minimum choices to continue.
    public static let minChoices = 5
    /// Maximum choices: beyond, the other artists are followed from their page.
    public static let maxChoices = 10
    /// Similar artists inserted after each choice.
    public static let similarPerPick = 3
    /// Minimum letters to search for an artist.
    public static let minSearchLength = 2

    /// The first launch shows if it was never completed or skipped ('1') and fewer than 5 artists are followed.
    public static func shouldShow(done: String?, followedCount: Int) -> Bool {
        done != "1" && followedCount < minChoices
    }

    /// Initial grid: followed artists first, then the chart's artists; no duplicates (by id).
    public static func initialGrid(followed: [ArtistSummary], top: [ArtistSummary]) -> [ArtistSummary] {
        var seen = Set<String>()
        return (followed + top).filter { seen.insert($0.id).inserted }
    }

    public enum TapOutcome: String, Equatable, Sendable { case select, deselect, limit }

    /// Outcome of a tap: removing a choice is always allowed; with 10 choices the others are blocked ('limit').
    public static func tapOutcome(selected: Set<String>, id: String) -> TapOutcome {
        if selected.contains(id) { return .deselect }
        return selected.count >= maxChoices ? .limit : .select
    }

    /// Inserts right after artist `afterId` up to `max` similar artists not already present (nor the artist itself,
    /// nor duplicates). Without new similar artists, or if `afterId` is not in the grid, returns the same list.
    public static func insertSimilar(_ grid: [ArtistSummary], afterId: String, similar: [ArtistSummary], max: Int = similarPerPick) -> [ArtistSummary] {
        guard let at = grid.firstIndex(where: { $0.id == afterId }) else { return grid }
        var present = Set(grid.map(\.id))
        var added: [ArtistSummary] = []
        for artist in similar {
            if added.count >= max { break }
            if !present.insert(artist.id).inserted { continue }
            added.append(artist)
        }
        if added.isEmpty { return grid }
        return Array(grid[...at]) + added + Array(grid[(at + 1)...])
    }

    /// Artist chosen from the search results: it goes first in the grid (if not already there).
    public static func withArtist(_ grid: [ArtistSummary], _ artist: ArtistSummary) -> [ArtistSummary] {
        grid.contains { $0.id == artist.id } ? grid : [artist] + grid
    }

    /// Library write for a choice: follow or unfollow, numbered per artist (`seq`).
    public struct ChoiceWrite: Equatable, Sendable {
        public var id: String
        public var follow: Bool
        public var seq: Int
        public init(id: String, follow: Bool, seq: Int) { self.id = id; self.follow = follow; self.seq = seq }
    }

    /// Choices to show after a failed write. It goes back only if it is that artist's latest write (`latestSeq`; a
    /// later one already decided the state) and never beyond the maximum. Without changes returns the same set.
    public static func selectionAfterFailedWrite(_ selected: Set<String>, failed: ChoiceWrite, latestSeq: Int) -> Set<String> {
        if failed.seq != latestSeq { return selected }
        if failed.follow {
            if !selected.contains(failed.id) { return selected }
            var next = selected
            next.remove(failed.id)
            return next
        }
        if selected.contains(failed.id) || selected.count >= maxChoices { return selected }
        return selected.union([failed.id])
    }

    /// "Continue" stays on the first launch if a choice was not saved and fewer than 5 artists are followed.
    public static func finishBlocked(followFailed: Bool, followedCount: Int) -> Bool {
        followFailed && followedCount < minChoices
    }

    public struct CounterButton: Equatable, Sendable {
        public var label: String
        public var enabled: Bool
        public init(label: String, enabled: Bool) { self.label = label; self.enabled = enabled }
    }

    /// Bottom button: "Scegline ancora N" (disabled) while fewer than 5, then "Continua" (active language).
    public static func counterButton(_ count: Int, _ tr: SFTranslator) -> CounterButton {
        let missing = minChoices - count
        return missing > 0
            ? CounterButton(label: tr.t("onboarding.chooseMore", ["count": .number(Double(missing))]), enabled: false)
            : CounterButton(label: tr.t("onboarding.continue"), enabled: true)
    }

    /// Text to search (trimmed), or nil if it is too short for a search.
    public static func searchQuery(_ text: String) -> String? {
        let q = text.jsTrimmed()
        return q.utf16.count >= minSearchLength ? q : nil
    }
}
