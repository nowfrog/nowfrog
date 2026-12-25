import Foundation

/// nowfrog Wrapped 2034: the Flemish Masters. Every page is paired with a public-domain panel by Jan van Eyck, Pieter
/// Bruegel the Elder, Hieronymus Bosch, Rogier van der Weyden or Quentin Matsys (sources and licenses in
/// docs/wrapped/CREDITS.md); the words borrow their world: oil paint made new, glaze over glaze, convex mirrors and
/// tiny exact details, village feasts and children's games, hunters in the snow, guilds and markets, and a touch of
/// Bosch's strange imagination.
public struct FlemishMastersTheme: WrappedTheme {
    public init() {}

    public let id = "2034-flemish-masters"
    public let year = 2034
    public let name = "Flemish Masters"
    public let tagline = "Your year, down to the last detail"

    /// Oak-panel dark, linen white, the ultramarine of a Flemish sky, varnished umber, vellum and iron-gall ink.
    public let palette = WrappedPalette(background: 0x15130F, ink: 0xF3ECDD, accent: 0x8FB3E8, muted: 0xB2A893,
                                        paper: 0xEDE4D0, paperInk: 0x1E1A14)
    public let typeface = WrappedTypeface.serif
    public let lettering = WrappedLettering(width: .standard, headlineWeight: .black, italicHeadlines: false,
                                            uppercaseHeadlines: false, eyebrowTracking: 1)

    public func coverLine(year: Int) -> String { "Your \(year), in fine detail." }
    /// The top titles' covers: a cabinet of small panels in a dark wooden grid.
    public let coverStyle = WrappedCoverStyle.cabinet

    public func painting(for page: WrappedPage) -> WrappedPainting {
        switch page {
        case .opening:
            return WrappedPainting(asset: "wrapped-2034-van-eyck-arnolfini", title: "The Arnolfini Portrait",
                                   artist: "Jan van Eyck", year: "1434", focusX: 0.48, focusY: 0.35)
        case .tv:
            return WrappedPainting(asset: "wrapped-2034-bruegel-peasant-wedding", title: "The Peasant Wedding",
                                   artist: "Pieter Bruegel the Elder", year: "c. 1567", focusX: 0.6, focusY: 0.5)
        case .movies:
            return WrappedPainting(asset: "wrapped-2034-bosch-haywain", title: "The Haywain Triptych (central panel)",
                                   artist: "Hieronymus Bosch", year: "c. 1516", focusX: 0.5, focusY: 0.45)
        case .music:
            return WrappedPainting(asset: "wrapped-2034-bruegel-peasant-dance", title: "The Peasant Dance",
                                   artist: "Pieter Bruegel the Elder", year: "c. 1568", focusX: 0.32, focusY: 0.5)
        case .books:
            return WrappedPainting(asset: "wrapped-2034-van-der-weyden-magdalen-reading", title: "The Magdalen Reading",
                                   artist: "Rogier van der Weyden", year: "before 1438", focusX: 0.6, focusY: 0.4)
        case .games:
            return WrappedPainting(asset: "wrapped-2034-bruegel-childrens-games", title: "Children's Games",
                                   artist: "Pieter Bruegel the Elder", year: "1560", focusX: 0.55, focusY: 0.55)
        case .busiestMonth:
            return WrappedPainting(asset: "wrapped-2034-bruegel-hunters-in-the-snow", title: "Hunters in the Snow",
                                   artist: "Pieter Bruegel the Elder", year: "1565", focusX: 0.3, focusY: 0.6)
        case .lifeAdmin:
            return WrappedPainting(asset: "wrapped-2034-matsys-moneylender", title: "The Moneylender and His Wife",
                                   artist: "Quentin Matsys", year: "1514", focusX: 0.4, focusY: 0.55)
        case .words:
            return WrappedPainting(asset: "wrapped-2034-bruegel-proverbs", title: "Netherlandish Proverbs",
                                   artist: "Pieter Bruegel the Elder", year: "1559", focusX: 0.47, focusY: 0.6)
        case .world:
            return WrappedPainting(asset: "wrapped-2034-bruegel-tower-of-babel", title: "The Tower of Babel",
                                   artist: "Pieter Bruegel the Elder", year: "1563", focusX: 0.55, focusY: 0.45)
        case .photos:
            return WrappedPainting(asset: "wrapped-2034-van-eyck-red-turban", title: "Portrait of a Man (Self Portrait?)",
                                   artist: "Jan van Eyck", year: "1433", focusX: 0.45, focusY: 0.4)
        case .closing:
            return WrappedPainting(asset: "wrapped-2034-bruegel-harvesters", title: "The Harvesters",
                                   artist: "Pieter Bruegel the Elder", year: "1565", focusX: 0.68, focusY: 0.7)
        }
    }

    public func line(for page: WrappedPage, in y: WrappedYear) -> WrappedLine {
        switch page {
        case .opening: return opening(y)
        case .tv: return tv(y)
        case .movies: return movies(y)
        case .music: return music(y)
        case .books: return books(y)
        case .games: return games(y)
        case .busiestMonth: return month(y)
        case .lifeAdmin: return life(y)
        case .words: return words(y)
        case .world: return world(y)
        case .photos: return photos(y)
        case .closing: return closing(y)
        }
    }

    // MARK: Lines

    private typealias F = WrappedFormat

    private func opening(_ y: WrappedYear) -> WrappedLine {
        let stories = y.storyMinutes, music = y.music?.minutes ?? 0
        let detail: String
        if stories >= 60 && music >= 60 {
            detail = "\(F.duration(stories)) of stories and \(F.duration(music)) of music, painted the van Eyck way: glaze over glaze, until even the little mirror on the wall shows the whole room."
        } else if stories + music >= 60 {
            detail = "\(F.duration(stories + music)) of it, glaze over glaze — down to the dog's whiskers and the mirror on the wall."
        } else {
            detail = "A fresh oak panel, the first glaze still wet. Here is how it looks up close."
        }
        return WrappedLine(eyebrow: "nowfrog Wrapped", headline: "Your \(y.year), in fine detail.", detail: detail)
    }

    private func tv(_ y: WrappedYear) -> WrappedLine {
        guard let tv = y.tv else { return empty(.tv) }
        let top = tv.top
        let detail: String
        if tv.minutes >= 100 * 60 {
            detail = "\(F.duration(tv.minutes)) at the long table, and nobody went home early. \(top.map { "\($0.name) kept the bowls coming for \(F.plural($0.count, "episode"))." } ?? "")"
        } else if tv.episodes >= 20 {
            detail = WrappedVariant.pick([
                "Course after course, carried in on an old door: \(F.plural(tv.shows, "show")), \(F.duration(tv.minutes)).",
                "A wedding feast that ran all year — \(F.plural(tv.shows, "show")) across \(F.duration(tv.minutes)).",
                "Benches full, jugs topped up: \(F.plural(tv.shows, "show")) over \(F.duration(tv.minutes)).",
            ], year: y.year, page: .tv) + (top.map { " \($0.name) was the dish you came back for (\(F.plural($0.count, "episode")))." } ?? "")
        } else if tv.shows == 1, let top {
            detail = "One show, a few evenings at the long table: all of it \(top.name)."
        } else {
            detail = "A few evenings at the village table\(top.map { ": \($0.name) was the bowl you reached for." } ?? ".")"
        }
        return WrappedLine(eyebrow: "TV Shows", headline: F.plural(tv.episodes, "episode"), detail: detail.trimmingCharacters(in: .whitespaces))
    }

    private func movies(_ y: WrappedYear) -> WrappedLine {
        guard let m = y.movies else { return empty(.movies) }
        var first: String
        if m.films >= 50 {
            first = "\(F.duration(m.minutes)) of wonders — more creatures than Bosch ever fitted on one panel."
        } else if m.films >= 12 {
            first = "\(F.duration(m.minutes)) of strange and marvellous worlds, one panel at a time."
        } else {
            first = "\(F.duration(m.minutes)) of pictures, opened like a triptych: slowly, and with a gasp."
        }
        if let d = m.topDirector {
            first += " \(d.name) painted \(F.plural(d.count, "panel")) of it."
        } else if let g = m.topGenre {
            first += " Mostly \(g.name.lowercased())."
        }
        if let fav = m.favourite { first += " The one you'd hang over the altar: \(fav)." }
        return WrappedLine(eyebrow: "Movies", headline: F.plural(m.films, "film"), detail: first)
    }

    private func music(_ y: WrappedYear) -> WrappedLine {
        guard let m = y.music else { return empty(.music) }
        let headline = m.minutes >= 59.5 ? "\(F.plural(F.hours(m.minutes), "hour")) of music" : "\(F.duration(m.minutes)) of music"
        var detail: String
        if let t = m.topTrack, let a = m.topArtist, t.detail?.lowercased() == a.name.lowercased() {
            detail = "\(a.name) had the bagpipes all year — \(t.name) alone, \(F.plural(t.count, "play"))."
        } else if let t = m.topTrack {
            detail = "The piper struck up \(t.name)\(t.detail.map { " by \($0)" } ?? "") \(F.plural(t.count, "time"))."
            if let a = m.topArtist { detail += " \(a.name) got the village dancing most." }
        } else {
            detail = "Bagpipes on the green, all year long."
        }
        if m.artists >= 50 { detail += " \(F.number(m.artists)) artists joined the round." }
        return WrappedLine(eyebrow: "Music", headline: headline, detail: detail)
    }

    private func books(_ y: WrappedYear) -> WrappedLine {
        guard let b = y.books else { return empty(.books) }
        var detail: String
        if b.pages >= 5000 {
            detail = "\(F.plural(b.pages, "page")) — a whole abbey library, read by a quiet window."
        } else if b.finished >= 6 {
            detail = "\(F.plural(b.pages, "page")), turned as gently as an illuminated manuscript."
        } else if b.finished == 1 {
            detail = "One book, read with the Magdalen's absorption, cover to cover\(b.longest.map { ": \($0.name)" } ?? "")."
        } else {
            detail = "\(F.plural(b.pages, "page")), read slowly in a pool of northern light."
        }
        if b.finished > 1, let l = b.longest { detail += " The longest: \(l.name) (\(F.plural(l.count, "page")))." }
        if let a = b.topAuthor { detail += " \(a.name) came back \(F.plural(a.count, "time"))." }
        return WrappedLine(eyebrow: "Books", headline: F.plural(b.finished, "book"), detail: detail)
    }

    private func games(_ y: WrappedYear) -> WrappedLine {
        guard let g = y.games else { return empty(.games) }
        let headline = "\(F.duration(g.minutes)) played"
        var detail: String
        if g.minutes >= 60 * 60 {
            detail = "\(F.plural(g.sessions, "session")) — more games than Bruegel crammed into one town square."
        } else if g.minutes >= 600 {
            detail = "Hoops, stilts and leapfrog: \(F.plural(g.sessions, "session")) in the square."
        } else {
            detail = "A quick round of knucklebones: \(F.plural(g.sessions, "session")), no hurry."
        }
        if let t = g.top, g.games > 1 { detail += " \(t.name) took \(F.duration(t.minutes)) of it." }
        else if let t = g.top { detail += " All of it \(t.name)." }
        return WrappedLine(eyebrow: "Games", headline: headline, detail: detail)
    }

    private func month(_ y: WrappedYear) -> WrappedLine {
        guard let m = y.busiestMonth else { return empty(.busiestMonth) }
        let total = y.months.reduce(0, +)
        let share = total > 0 ? m.minutes / total : 0
        let name = F.month(m.month)
        let detail: String
        if share >= 0.2 {
            detail = "Your deepest snow: \(F.duration(m.minutes)) of watching, listening and playing — \(Int((share * 100).rounded()))% of the year in one month."
        } else {
            detail = WrappedVariant.pick([
                "Bruegel painted the year as a cycle of months. Your fullest panel was \(name): \(F.duration(m.minutes)).",
                "The hunters came home, the skaters filled the pond, and \(name) was busiest of all: \(F.duration(m.minutes)).",
            ], year: y.year, page: .busiestMonth)
        }
        return WrappedLine(eyebrow: "Busiest month", headline: name, detail: detail)
    }

    private func life(_ y: WrappedYear) -> WrappedLine {
        guard let l = y.life else { return empty(.lifeAdmin) }
        var facts: [String] = []
        let headline: String
        if l.remindersCompleted > 0 {
            headline = "\(F.plural(l.remindersCompleted, "reminder")) done"
        } else if l.counted > 0 {
            headline = "\(F.number(l.counted)) counted"
        } else if let g = l.bestGrowth {
            headline = "+\(F.number(Int(g.gained.rounded()))) \(g.metric.lowercased())"
        } else {
            headline = "Accounts kept"
        }
        if l.counted > 0, l.remindersCompleted > 0 || l.bestGrowth != nil {
            facts.append("\(F.number(l.counted)) taps on \(F.plural(l.countersUsed, "counter"))\(l.topCounter.map { ", \($0.name) most of all" } ?? "")")
        } else if l.counted > 0, let c = l.topCounter, l.countersUsed > 1 {
            facts.append("\(c.name) counted most (\(F.number(c.count)))")
        }
        if let g = l.bestGrowth, l.remindersCompleted > 0 || l.counted > 0 {
            facts.append("+\(F.number(Int(g.gained.rounded()))) \(F.metric(g))")
        }
        let detail = facts.isEmpty
            ? "Weighed and counted, coin by coin: the year's small business, all in order."
            : "Weighed and counted, coin by coin: " + facts.joined(separator: "; ") + "."
        return WrappedLine(eyebrow: "Life", headline: headline, detail: detail)
    }

    private func words(_ y: WrappedYear) -> WrappedLine {
        guard let w = y.words else { return empty(.words) }
        let parts: [(n: Int, text: String)] = [
            (w.notes, "\(F.plural(w.notes, "note")) written"),
            (w.voiceMemos, "\(F.plural(w.voiceMemos, "voice memo")) recorded"),
            (w.articlesRead, "\(F.plural(w.articlesRead, "article")) read"),
        ].filter { $0.n > 0 }
        let best = parts.max { $0.n < $1.n }!
        let detail = parts.count > 1
            ? "A saying in every corner of the panel: " + parts.map(\.text).joined(separator: ", ") + "."
            : "A saying tucked into every corner, like the hundred proverbs on Bruegel's panel."
        return WrappedLine(eyebrow: "Words", headline: best.text, detail: detail)
    }

    private func world(_ y: WrappedYear) -> WrappedLine {
        guard let w = y.world else { return empty(.world) }
        let posts = "\(F.plural(w.postsPublished, "post")) published"
        let sold = "\(F.plural(w.itemsSold, "item")) sold"
        if w.postsPublished > 0 && w.itemsSold > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts,
                               detail: "Every language under the Tower: your words went out \(F.plural(w.postsPublished, "time")), and \(sold) found a new home.")
        }
        if w.postsPublished > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts, detail: "Stone by stone the tower rose, and every post added a storey.")
        }
        return WrappedLine(eyebrow: "Out in the world", headline: sold, detail: "Things you loved once, traded on to new hands at the harbour — good business for any guild.")
    }

    private func photos(_ y: WrappedYear) -> WrappedLine {
        guard let p = y.photos else { return empty(.photos) }
        let headline = p.photos > 0 ? F.plural(p.photos, "photo") : F.plural(p.videos, "video")
        var detail = WrappedVariant.pick([
            "You stopped \(F.number(p.items)) times to keep a moment, with a van Eyck eye for the smallest thing.",
            "\(F.number(p.items)) moments, each caught as well as you could — \"Als Ich Can\", as van Eyck signed his frames.",
        ], year: y.year, page: .photos)
        if p.photos > 0, p.videos > 0 {
            detail += " \(F.plural(p.videos, "video")) among them\(p.videoMinutes >= 1 ? ", \(F.duration(p.videoMinutes)) of it moving" : "")."
        }
        if let m = p.busiestMonth, p.busiestMonthCount > 0 { detail += " \(F.month(m)) kept the easel busiest: \(F.number(p.busiestMonthCount))." }
        if p.places > 1 { detail += " Gathered from \(F.plural(p.places, "place"))." }
        return WrappedLine(eyebrow: "Your year in pictures", headline: headline, detail: detail)
    }

    private func closing(_ y: WrappedYear) -> WrappedLine {
        WrappedLine(eyebrow: "That was \(y.year)", headline: "A whole year, brought in.",
                    detail: "Thank you for spending it here. Rest a while under the pear tree — see you at next year's harvest.")
    }

    private func empty(_ page: WrappedPage) -> WrappedLine {
        WrappedLine(eyebrow: page.title, headline: page.title, detail: "")
    }
}
