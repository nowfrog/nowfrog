import Foundation

/// nowfrog Wrapped 2031: Renaissance. Every page is paired with a public-domain work by Botticelli, Raphael or Leonardo
/// (sources and licenses in docs/wrapped/CREDITS.md); the words borrow their world: workshops and patrons, notebooks
/// and inventions, perspective, Florence and Rome.
public struct RenaissanceTheme: WrappedTheme {
    public init() {}

    public let id = "2031-renaissance"
    public let year = 2031
    public let name = "Renaissance"
    public let tagline = "Your year, from the masters' workshop"

    /// Lapis night, fresh plaster, Florentine vermilion, old gold, vellum and iron-gall ink.
    public let palette = WrappedPalette(background: 0x15233A, ink: 0xFAF3E3, accent: 0xD06A4E, muted: 0xBFB49D,
                                        paper: 0xF5EDDC, paperInk: 0x2A1F14)
    public let typeface = WrappedTypeface.serif
    /// Roman inscription capitals: upright, semibold, widely spaced eyebrows.
    public let lettering = WrappedLettering(width: .standard, headlineWeight: .semibold, italicHeadlines: false,
                                            uppercaseHeadlines: true, eyebrowTracking: 4)

    public func coverLine(year: Int) -> String { "Your \(year), reborn." }
    /// The top titles' covers: an arched altarpiece, the top title in the middle panel.
    public let coverStyle = WrappedCoverStyle.altarpiece

    public func painting(for page: WrappedPage) -> WrappedPainting {
        switch page {
        case .opening:
            return WrappedPainting(asset: "wrapped-2031-botticelli-birth-of-venus", title: "The Birth of Venus",
                                   artist: "Sandro Botticelli", year: "c. 1485", focusX: 0.54, focusY: 0.35)
        case .tv:
            return WrappedPainting(asset: "wrapped-2031-leonardo-lady-with-an-ermine", title: "Lady with an Ermine",
                                   artist: "Leonardo da Vinci", year: "c. 1489–91", focusX: 0.52, focusY: 0.45)
        case .movies:
            return WrappedPainting(asset: "wrapped-2031-botticelli-adoration-of-the-magi", title: "Adoration of the Magi",
                                   artist: "Sandro Botticelli", year: "c. 1475–76", focusX: 0.5, focusY: 0.45)
        case .music:
            return WrappedPainting(asset: "wrapped-2031-raphael-saint-cecilia", title: "The Ecstasy of Saint Cecilia",
                                   artist: "Raphael", year: "c. 1514–16", focusX: 0.52, focusY: 0.5)
        case .books:
            return WrappedPainting(asset: "wrapped-2031-raphael-school-of-athens", title: "The School of Athens",
                                   artist: "Raphael", year: "1509–11", focusX: 0.51, focusY: 0.52)
        case .games:
            return WrappedPainting(asset: "wrapped-2031-leonardo-vitruvian-man", title: "Vitruvian Man",
                                   artist: "Leonardo da Vinci", year: "c. 1490", focusX: 0.5, focusY: 0.45)
        case .busiestMonth:
            return WrappedPainting(asset: "wrapped-2031-botticelli-primavera", title: "Primavera",
                                   artist: "Sandro Botticelli", year: "c. 1480", focusX: 0.52, focusY: 0.45)
        case .lifeAdmin:
            return WrappedPainting(asset: "wrapped-2031-leonardo-flight-of-birds", title: "Codex on the Flight of Birds",
                                   artist: "Leonardo da Vinci", year: "c. 1505", focusX: 0.5, focusY: 0.4)
        case .words:
            return WrappedPainting(asset: "wrapped-2031-raphael-castiglione", title: "Portrait of Baldassare Castiglione",
                                   artist: "Raphael", year: "c. 1514–15", focusX: 0.5, focusY: 0.38)
        case .world:
            return WrappedPainting(asset: "wrapped-2031-leonardo-annunciation", title: "Annunciation",
                                   artist: "Leonardo da Vinci", year: "c. 1472–76", focusX: 0.27, focusY: 0.45)
        case .photos:
            return WrappedPainting(asset: "wrapped-2031-leonardo-mona-lisa", title: "Mona Lisa",
                                   artist: "Leonardo da Vinci", year: "c. 1503–06", focusX: 0.47, focusY: 0.3)
        case .closing:
            return WrappedPainting(asset: "wrapped-2031-leonardo-last-supper", title: "The Last Supper",
                                   artist: "Leonardo da Vinci", year: "1495–98", focusX: 0.5, focusY: 0.5)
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
            detail = "\(F.duration(stories)) of stories and \(F.duration(music)) of music. Like Venus on her shell, the year arrived all at once."
        } else if stories + music >= 60 {
            detail = "\(F.duration(stories + music)) of it, ground and mixed like pigments in a Florentine workshop."
        } else {
            detail = "A fresh panel, newly primed. Here is what you painted on it."
        }
        return WrappedLine(eyebrow: "nowfrog Wrapped", headline: "Your \(y.year), reborn.", detail: detail)
    }

    private func tv(_ y: WrappedYear) -> WrappedLine {
        guard let tv = y.tv else { return empty(.tv) }
        let top = tv.top
        let detail: String
        if tv.minutes >= 100 * 60 {
            detail = "\(F.duration(tv.minutes)) by lamplight, with good company in your lap. \(top.map { "\($0.name) held court for \(F.plural($0.count, "episode"))." } ?? "")"
        } else if tv.episodes >= 20 {
            detail = WrappedVariant.pick([
                "Evening after evening, a loyal audience of one: \(F.plural(tv.shows, "show")), \(F.duration(tv.minutes)).",
                "Like a court painter on retainer, you kept coming back: \(F.plural(tv.shows, "show")) in \(F.duration(tv.minutes)).",
                "The candles burned low on \(F.plural(tv.shows, "show")) and \(F.duration(tv.minutes)).",
            ], year: y.year, page: .tv) + (top.map { " \($0.name) above all (\(F.plural($0.count, "episode")))." } ?? "")
        } else if tv.shows == 1, let top {
            detail = "One show, faithfully attended, like a standing commission: \(top.name)."
        } else {
            detail = "A few quiet evenings at court\(top.map { ": \($0.name) was the one you returned to." } ?? ".")"
        }
        return WrappedLine(eyebrow: "TV Shows", headline: F.plural(tv.episodes, "episode"), detail: detail.trimmingCharacters(in: .whitespaces))
    }

    private func movies(_ y: WrappedYear) -> WrappedLine {
        guard let m = y.movies else { return empty(.movies) }
        var first: String
        if m.films >= 50 {
            first = "Always in the crowd at the front: \(F.duration(m.minutes)) with every eye on the scene."
        } else if m.films >= 12 {
            first = "Botticelli painted himself into the crowd. You spent \(F.duration(m.minutes)) right beside him."
        } else {
            first = "\(F.duration(m.minutes)) of pictures, watched like a procession passing: unhurried."
        }
        if let d = m.topDirector {
            first += " \(d.name) led the procession \(F.plural(d.count, "time"))."
        } else if let g = m.topGenre {
            first += " Mostly \(g.name.lowercased())."
        }
        if let fav = m.favourite { first += " Your best-rated: \(fav)." }
        return WrappedLine(eyebrow: "Movies", headline: F.plural(m.films, "film"), detail: first)
    }

    private func music(_ y: WrappedYear) -> WrappedLine {
        guard let m = y.music else { return empty(.music) }
        let headline = m.minutes >= 59.5 ? "\(F.plural(F.hours(m.minutes), "hour")) of music" : "\(F.duration(m.minutes)) of music"
        var detail: String
        if let t = m.topTrack, let a = m.topArtist, t.detail?.lowercased() == a.name.lowercased() {
            detail = "\(a.name) had the angels singing along: \(t.name) alone, \(F.plural(t.count, "play"))."
        } else if let t = m.topTrack {
            detail = "You learned \(t.name)\(t.detail.map { " by \($0)" } ?? "") by heart, like a hymn: \(F.plural(t.count, "time"))."
            if let a = m.topArtist { detail += " \(a.name) filled the chapel the most." }
        } else {
            detail = "Music drifting down from the choir loft, all year long."
        }
        if m.artists >= 50 { detail += " \(F.number(m.artists)) artists sang in the choir." }
        return WrappedLine(eyebrow: "Music", headline: headline, detail: detail)
    }

    private func books(_ y: WrappedYear) -> WrappedLine {
        guard let b = y.books else { return empty(.books) }
        var detail: String
        if b.pages >= 5000 {
            detail = "\(F.plural(b.pages, "page")), enough to argue with Plato and Aristotle on the steps."
        } else if b.finished >= 6 {
            detail = "\(F.plural(b.pages, "page")), read on the steps of the academy."
        } else if b.finished == 1 {
            detail = "One book, studied like a master's treatise\(b.longest.map { ": \($0.name)" } ?? "")."
        } else {
            detail = "\(F.plural(b.pages, "page")), turned slowly, the way a scholar turns vellum."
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
            detail = "\(F.plural(g.sessions, "session")), every limb in motion. Leonardo would have measured each move."
        } else if g.minutes >= 600 {
            detail = "Circle and square: \(F.plural(g.sessions, "session")) in perfect proportion."
        } else {
            detail = "A light sketch in the margin: \(F.plural(g.sessions, "session")), for the joy of it."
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
            detail = "Your own Primavera: \(F.duration(m.minutes)) of watching, listening and playing, \(Int((share * 100).rounded()))% of the year in one month."
        } else {
            detail = WrappedVariant.pick([
                "Botticelli gave spring a whole orange grove. Yours came into flower in \(name): \(F.duration(m.minutes)).",
                "Flowers underfoot, all at once: \(name) held \(F.duration(m.minutes)) of watching, listening and playing.",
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
            headline = "Life, invented"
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
            ? "Page after page of the notebook: lists, sketches, small inventions for everyday life."
            : "The notebook filled up, margin to margin: " + facts.joined(separator: "; ") + "."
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
            ? "With a courtier's sprezzatura: " + parts.map(\.text).joined(separator: ", ") + "."
            : "Sprezzatura, Castiglione called it: the art of making words look effortless."
        return WrappedLine(eyebrow: "Words", headline: best.text, detail: detail)
    }

    private func world(_ y: WrappedYear) -> WrappedLine {
        guard let w = y.world else { return empty(.world) }
        let posts = "\(F.plural(w.postsPublished, "post")) published"
        let sold = "\(F.plural(w.itemsSold, "item")) sold"
        if w.postsPublished > 0 && w.itemsSold > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts,
                               detail: "News carried through the garden: your words went out \(F.plural(w.postsPublished, "time")), and \(sold) found a new patron.")
        }
        if w.postsPublished > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts, detail: "Like the angel at the garden wall: each one arrived with news.")
        }
        return WrappedLine(eyebrow: "Out in the world", headline: sold, detail: "Things you loved once, now with new patrons. A fair trade, in the Florentine manner.")
    }

    private func photos(_ y: WrappedYear) -> WrappedLine {
        guard let p = y.photos else { return empty(.photos) }
        let headline = p.photos > 0 ? F.plural(p.photos, "photo") : F.plural(p.videos, "video")
        var detail = WrappedVariant.pick([
            "\(F.number(p.items)) times you stopped to keep a moment, the way Leonardo kept a smile for years.",
            "You held still \(F.number(p.items)) times to keep a moment. The Louvre's crowds would understand.",
        ], year: y.year, page: .photos)
        if p.videos > 0, p.photos > 0 {
            detail += " \(F.plural(p.videos, "video")) too, \(F.duration(p.videoMinutes)) of them."
        } else if p.videos > 0 {
            detail += " \(F.duration(p.videoMinutes)) of moving pictures."
        }
        if let m = p.busiestMonth, p.busiestMonthCount > 0 {
            detail += " \(F.month(m)) filled the gallery most (\(F.number(p.busiestMonthCount)))."
        }
        if p.places > 0 { detail += " Sketched in \(F.plural(p.places, "place"))." }
        return WrappedLine(eyebrow: "Your year in pictures", headline: headline, detail: detail)
    }

    private func closing(_ y: WrappedYear) -> WrappedLine {
        WrappedLine(eyebrow: "That was \(y.year)", headline: "A year worth a fresco.",
                    detail: "Thank you for sharing the table. Same time next year: your seat is kept.")
    }

    private func empty(_ page: WrappedPage) -> WrappedLine {
        WrappedLine(eyebrow: page.title, headline: page.title, detail: "")
    }
}
