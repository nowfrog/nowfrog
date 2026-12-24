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
}
