import Foundation

/// How much of each block a Home Screen widget shows so that everything fits its real height. Heights are the
/// widget's estimates in points (fonts and covers it draws); the plan only adds them up, so it is pure.
///
/// Priorities: the date header always; then the agenda (events and reminders) — at least a few rows, as many as fit
/// once the compact blocks below have their room; then the hero banner (compact, growing back when the agenda is
/// short); then the shelves or cover row; the footer last. When space is short the footer goes first, then shelf rows,
/// then the hero shrinks and goes.
public enum WidgetLayout {
    public struct Agenda: Equatable, Sendable {
        /// Events plus reminders that could be listed.
        public var items: Int
        /// Never more rows than this.
        public var cap: Int
        public var rowHeight: Double
        public var rowGap: Double

        public init(items: Int, cap: Int, rowHeight: Double, rowGap: Double) {
            self.items = items
            self.cap = cap
            self.rowHeight = rowHeight
            self.rowGap = rowGap
        }

        /// Rows wanted: one for an empty list ("All clear" or the next event).
        var wanted: Int { max(1, min(cap, items)) }
        /// Rows kept before anything below the agenda is given room.
        var minimum: Int { min(wanted, 3) }

        func height(_ rows: Int) -> Double { rows <= 0 ? 0 : Double(rows) * rowHeight + Double(rows - 1) * rowGap }

        func rows(fitting h: Double) -> Int { max(0, Int(((h + rowGap) / (rowHeight + rowGap)).rounded(.down))) }
    }

    public struct Plan: Equatable, Sendable {
        public var agendaRows: Int
        /// 0: no hero.
        public var heroHeight: Double
        /// Shelf rows (Magazine) or the cover row (Large: 0 or 1) kept, from the top.
        public var shelfRows: Int
        /// The cover row's height (Large); 0 when dropped.
        public var coverHeight: Double
        public var showsFooter: Bool

        /// Total height of the planned blocks, spacing included.
        public var used: Double = 0
    }

    /// The extra-large portrait page: header, agenda, hero banner, shelf rows, footer.
    /// - Parameters:
    ///   - height: the content height (padding taken off).
    ///   - hero: `(compact, full, minimum)`; nil when there is no hero.
    ///   - shelfRows: each row's height, top first.
    ///   - footer: the footer's height, nil when there is none.
    public static func magazine(height: Double, header: Double, gap: Double, agenda: Agenda,
                                hero: (compact: Double, full: Double, minimum: Double)?,
                                shelfRows: [Double], footer: Double?) -> Plan {
        var heroH = hero?.compact ?? 0
        var shelves = shelfRows
        var footerOn = footer != nil
        func below() -> Double {
            (heroH > 0 ? heroH + gap : 0) + shelves.reduce(0) { $0 + $1 + gap } + (footerOn ? (footer ?? 0) + gap : 0)
        }
        let forAgenda = { height - header - gap - below() }
        while forAgenda() < agenda.height(agenda.minimum) {
            if footerOn { footerOn = false; continue }
            if shelves.count > 1 { shelves.removeLast(); continue }
            if let hero, heroH > hero.minimum { heroH = hero.minimum; continue }
            if !shelves.isEmpty { shelves.removeLast(); continue }
            if heroH > 0 { heroH = 0; continue }
            break
        }
        let rows = max(1, min(agenda.wanted, agenda.rows(fitting: forAgenda())))
        if let hero, heroH > 0 {
            // a short agenda gives its room back to the hero, up to its full height
            let spare = forAgenda() - agenda.height(rows)
            heroH = min(hero.full, heroH + max(0, spare))
        }
        var plan = Plan(agendaRows: rows, heroHeight: heroH, shelfRows: shelves.count, coverHeight: 0, showsFooter: footerOn)
        plan.used = header + gap + agenda.height(rows) + below()
        return plan
    }

    /// The large widget: header, agenda first, then the cover row (shrunk to what is left, dropped below
    /// `cover.minimum`), then the music strip or footer line.
    public static func large(height: Double, header: Double, gap: Double, agenda: Agenda,
                             cover: (full: Double, minimum: Double)?, bottom: Double?) -> Plan {
        var bottomOn = bottom != nil
        func reserved() -> Double { bottomOn ? (bottom ?? 0) + gap : 0 }
        let forAgenda = { height - header - gap - reserved() }
        if forAgenda() < agenda.height(agenda.minimum) { bottomOn = false }
        let rows = max(1, min(agenda.wanted, agenda.rows(fitting: forAgenda())))
        var coverH = 0.0
        if let cover {
            let left = forAgenda() - agenda.height(rows) - gap
            if left >= cover.minimum { coverH = min(cover.full, left) }
        }
        var plan = Plan(agendaRows: rows, heroHeight: 0, shelfRows: coverH > 0 ? 1 : 0, coverHeight: coverH,
                        showsFooter: bottomOn)
        plan.used = header + gap + agenda.height(rows) + (coverH > 0 ? coverH + gap : 0) + reserved()
        return plan
    }

    /// A one-list page (the Reminders and Agenda widgets): the header pinned, as many rows as fit (up to the cap),
    /// then the footer line when the minimum rows still fit with it.
    public static func list(height: Double, header: Double, gap: Double, rows: Agenda, footer: Double?) -> Plan {
        large(height: height, header: header, gap: gap, agenda: rows, cover: nil, bottom: footer)
    }

    // MARK: Focus (extra-large portrait)

    public struct FocusPlan: Equatable, Sendable {
        public var agendaRows: Int
        /// The Up Next strip: 0 (none), the one-line height or the small strip's.
        public var upNextHeight: Double
        public var showsFooter: Bool
        public var used: Double = 0
    }

    /// The Focus page: the agenda and reminders get the page (up to `agenda.cap`, about 14 rows); Up Next is a small
    /// strip (or a single line) that is always shorter than the list above it; a small footer when there is room.
    /// When space is short the footer goes first, then the strip shrinks to one line, then it goes.
    /// - Parameter upNext: `(strip, line)` heights; nil when there is nothing up next.
    public static func focus(height: Double, header: Double, gap: Double, agenda: Agenda,
                             upNext: (strip: Double, line: Double)?, footer: Double?) -> FocusPlan {
        var strip = upNext?.strip ?? 0
        var footerOn = footer != nil
        func below() -> Double { (strip > 0 ? strip + gap : 0) + (footerOn ? (footer ?? 0) + gap : 0) }
        let forAgenda = { height - header - gap - below() }
        while forAgenda() < agenda.height(agenda.minimum) {
            if footerOn { footerOn = false; continue }
            if let upNext, strip > upNext.line { strip = upNext.line; continue }
            if strip > 0 { strip = 0; continue }
            break
        }
        let rows = max(1, min(agenda.wanted, agenda.rows(fitting: forAgenda())))
        // Up Next never takes more room than the list: a short list gets the one-line version, or none.
        if let upNext, strip > 0, strip >= agenda.height(rows) {
            strip = upNext.line < agenda.height(rows) ? upNext.line : 0
        }
        var plan = FocusPlan(agendaRows: rows, upNextHeight: strip, showsFooter: footerOn)
        plan.used = header + gap + agenda.height(rows) + below()
        return plan
    }

    /// How a list of `limit` rows is shared: today's events first (at most half while reminders wait), then the
    /// reminders, then whatever is left back to today's events, then tomorrow's events.
    public static func split(events: Int, reminders: Int, tomorrow: Int, limit: Int) -> (events: Int, reminders: Int, tomorrow: Int) {
        let limit = max(0, limit)
        let half = reminders > 0 ? (limit + 1) / 2 : limit
        var e = min(events, half)
        let r = min(reminders, limit - e)
        e = min(events, limit - r)
        let t = min(tomorrow, limit - e - r)
        return (e, r, t)
    }

    // MARK: Dashboard (extra-large portrait "Everything")

    /// One block of the dashboard. Half-width blocks pair up, two per row, in display order.
    public struct Block: Equatable, Sendable {
        public var id: String
        public var height: Double
        /// Higher stays longer: the lowest goes first when the page is full.
        public var priority: Int
        public var halfWidth: Bool

        public init(id: String, height: Double, priority: Int, halfWidth: Bool) {
            self.id = id
            self.height = height
            self.priority = priority
            self.halfWidth = halfWidth
        }
    }

    public struct Dashboard: Equatable, Sendable {
        public var agendaRows: Int
        /// The blocks kept, row by row (one or two ids each), in display order.
        public var rows: [[String]]
        public var showsFooter: Bool
        public var used: Double = 0

        public var blocks: [String] { rows.flatMap { $0 } }
    }

    /// Rows of blocks: a half-width block shares its row with the next one when that is half-width too.
    public static func pack(_ blocks: [Block]) -> [[Block]] {
        var rows: [[Block]] = []
        var pending: Block?
        for b in blocks {
            if b.halfWidth {
                if let p = pending {
                    rows.append([p, b])
                    pending = nil
                } else {
                    pending = b
                }
            } else {
                if let p = pending { rows.append([p]) }
                pending = nil
                rows.append([b])
            }
        }
        if let p = pending { rows.append([p]) }
        return rows
    }

    /// The packed blocks' height, a gap after each row.
    public static func stackHeight(_ blocks: [Block], gap: Double) -> Double {
        pack(blocks).reduce(0) { $0 + ($1.map(\.height).max() ?? 0) + gap }
    }

    /// The Everything page: the header pinned, the agenda (a few rows, more when there is room), then every block
    /// with data. When the page is full the footer goes first, then the lowest-priority blocks (the later one on a
    /// tie); the agenda keeps its minimum rows and the header always stays.
    public static func dashboard(height: Double, header: Double, gap: Double, agenda: Agenda?, blocks: [Block],
                                 footer: Double?) -> Dashboard {
        var kept = blocks
        var footerOn = footer != nil
        let minRows = agenda?.minimum ?? 0
        func agendaHeight(_ rows: Int) -> Double { agenda.map { $0.height(rows) + gap } ?? 0 }
        func total(_ rows: Int) -> Double {
            header + gap + agendaHeight(rows) + stackHeight(kept, gap: gap) + (footerOn ? (footer ?? 0) + gap : 0)
        }
        while total(minRows) > height {
            if footerOn {
                footerOn = false
                continue
            }
            guard let drop = kept.indices.min(by: { a, b in
                kept[a].priority != kept[b].priority ? kept[a].priority < kept[b].priority : a > b
            }) else { break }
            kept.remove(at: drop)
        }
        var rows = minRows
        if let agenda {
            let spare = max(0, height - total(minRows))
            rows = max(1, min(agenda.wanted, agenda.rows(fitting: agenda.height(minRows) + spare)))
        }
        var plan = Dashboard(agendaRows: rows, rows: pack(kept).map { $0.map(\.id) }, showsFooter: footerOn)
        plan.used = total(rows)
        return plan
    }

    // MARK: Everything (extra-large portrait, the approved 4-block page)

    /// The three cover slots of the Everything page, left to right.
    public enum CoverSlot: String, CaseIterable, Sendable {
        case watch, read, play
    }

    /// The slots with something in them, in page order: an empty slot leaves no hole, the others widen.
    public static func coverSlots(watch: Bool, read: Bool, play: Bool) -> [CoverSlot] {
        CoverSlot.allCases.filter { slot in
            switch slot {
            case .watch: return watch
            case .read: return read
            case .play: return play
            }
        }
    }

    /// The width of each of `count` slots sharing `width` with `gap` between them (whole points).
    public static func slotWidth(count: Int, width: Double, gap: Double) -> Double {
        guard count > 0 else { return 0 }
        return max(0, ((width - gap * Double(count - 1)) / Double(count)).rounded(.down))
    }

    public struct EverythingPlan: Equatable, Sendable {
        /// Agenda rows (1 for the "All clear" row when there is nothing).
        public var agendaRows: Int
        /// The covers' picture height (their captions come on top of it); 0 without covers.
        public var coverHeight: Double
        public var showsMusic: Bool
        public var showsSummary: Bool
        /// Total height of the planned blocks, gaps included (the covers at `coverHeight`).
        public var used: Double = 0

        /// Header excluded: agenda, covers, music, summary.
        public var blockCount: Int { 1 + (coverHeight > 0 ? 1 : 0) + (showsMusic ? 1 : 0) + (showsSummary ? 1 : 0) }

        /// What each gap between blocks (the header's included) grows by when the page is taller than the plan, up to
        /// `maximum`: the blocks spread over the page instead of leaving its bottom empty.
        public func extraGap(height: Double, maximum: Double) -> Double {
            guard blockCount > 0, height > used else { return 0 }
            return min(maximum, ((height - used) / Double(blockCount)).rounded(.down))
        }
    }

    /// The Everything page, at most four blocks under the date header: the agenda (up to 3 rows), three big covers
    /// (watching, reading, playing), one music line, one summary line. Type never shrinks to make room: when the page
    /// is short whole blocks go, the summary first, then the music line, then the agenda gives up its third row. The
    /// covers take the room left, up to `covers.maximum` (their width at 2:3), never less than `covers.minimum`.
    /// - Parameters:
    ///   - agendaItems: events, open reminders and tomorrow's events that could be listed.
    ///   - covers: the caption under each cover (title and meta line) and the picture's least and largest height; nil
    ///     when nothing is being watched, read or played.
    ///   - music, summary: each line's height; nil when there is nothing to show.
    public static func everything(height: Double, header: Double, gap: Double, agendaItems: Int, rowHeight: Double,
                                  rowGap: Double, covers: (caption: Double, minimum: Double, maximum: Double)?,
                                  music: Double?, summary: Double?) -> EverythingPlan {
        var rows = max(1, min(3, agendaItems))
        var musicOn = music != nil
        var summaryOn = summary != nil
        func agendaHeight(_ r: Int) -> Double { Double(r) * rowHeight + Double(max(0, r - 1)) * rowGap }
        func fixed() -> Double {
            header + gap + agendaHeight(rows) + (musicOn ? gap + (music ?? 0) : 0) + (summaryOn ? gap + (summary ?? 0) : 0)
        }
        func coversNeed() -> Double { covers.map { gap + $0.caption + $0.minimum } ?? 0 }
        while fixed() + coversNeed() > height {
            if summaryOn { summaryOn = false; continue }
            if musicOn { musicOn = false; continue }
            if rows > 2 { rows = 2; continue }
            break
        }
        var coverH = 0.0
        if let covers {
            let room = height - fixed() - gap - covers.caption
            coverH = max(covers.minimum, min(covers.maximum, room)).rounded(.down)
        }
        var plan = EverythingPlan(agendaRows: rows, coverHeight: coverH, showsMusic: musicOn, showsSummary: summaryOn)
        plan.used = fixed() + (covers.map { gap + $0.caption + coverH } ?? 0)
        return plan
    }
}
