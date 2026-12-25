import Foundation

/// nowfrog Wrapped 2030: Baroque. Every page is paired with a public-domain painting by Caravaggio, Rembrandt or
/// Vermeer (sources and licenses in docs/wrapped/CREDITS.md); the words borrow their world: light out of darkness,
/// a single beam across a table, letters by the window, pearls, the night watch and the theatre of it all.
public struct BaroqueTheme: WrappedTheme {
    public init() {}

    public let id = "2030-baroque"
    public let year = 2030
    public let name = "Baroque"
    public let tagline = "Your year, in light and shade"

    /// Lamp-black, candlelit parchment, gilt-frame gold, smoky umber.
    public let palette = WrappedPalette(background: 0x0B0907, ink: 0xF3E6CC, accent: 0xC9A04A, muted: 0xA39783,
                                        paper: 0xEFE6D4, paperInk: 0x1A140D)
    public let typeface = WrappedTypeface.serif
    public let lettering = WrappedLettering(width: .standard, headlineWeight: .bold, italicHeadlines: false,
                                            uppercaseHeadlines: false, eyebrowTracking: 3)

    public func coverLine(year: Int) -> String { "Your \(year), out of the dark." }
    /// The top titles' covers: oval gilt frames coming out of the dark.
    public let coverStyle = WrappedCoverStyle.candlelitOvals

    public func painting(for page: WrappedPage) -> WrappedPainting {
        switch page {
        case .opening:
            return WrappedPainting(asset: "wrapped-2030-caravaggio-calling-of-saint-matthew",
                                   title: "The Calling of Saint Matthew",
                                   artist: "Caravaggio", year: "1599–1600", focusX: 0.42, focusY: 0.55)
        case .tv:
            return WrappedPainting(asset: "wrapped-2030-rembrandt-philosopher", title: "Philosopher in Meditation",
                                   artist: "Rembrandt van Rijn", year: "1632", focusX: 0.5, focusY: 0.55)
        case .movies:
            return WrappedPainting(asset: "wrapped-2030-rembrandt-night-watch", title: "The Night Watch",
                                   artist: "Rembrandt van Rijn", year: "1642", focusX: 0.52, focusY: 0.6)
        case .music:
            return WrappedPainting(asset: "wrapped-2030-caravaggio-musicians", title: "The Musicians",
                                   artist: "Caravaggio", year: "1597", focusX: 0.5, focusY: 0.45)
        case .books:
            return WrappedPainting(asset: "wrapped-2030-rembrandt-old-woman-reading",
                                   title: "Old Woman Reading, Probably the Prophetess Hannah",
                                   artist: "Rembrandt van Rijn", year: "1631", focusX: 0.55, focusY: 0.5)
        case .games:
            return WrappedPainting(asset: "wrapped-2030-caravaggio-cardsharps", title: "The Cardsharps",
                                   artist: "Caravaggio", year: "c. 1595", focusX: 0.4, focusY: 0.4)
        case .busiestMonth:
            return WrappedPainting(asset: "wrapped-2030-vermeer-view-of-delft", title: "View of Delft",
                                   artist: "Johannes Vermeer", year: "c. 1660–61", focusX: 0.55, focusY: 0.55)
        case .lifeAdmin:
            return WrappedPainting(asset: "wrapped-2030-vermeer-milkmaid", title: "The Milkmaid",
                                   artist: "Johannes Vermeer", year: "c. 1660", focusX: 0.5, focusY: 0.5)
        case .words:
            return WrappedPainting(asset: "wrapped-2030-vermeer-girl-reading-letter",
                                   title: "Girl Reading a Letter at an Open Window",
                                   artist: "Johannes Vermeer", year: "c. 1657–59", focusX: 0.45, focusY: 0.6)
        case .world:
            return WrappedPainting(asset: "wrapped-2030-vermeer-geographer", title: "The Geographer",
                                   artist: "Johannes Vermeer", year: "c. 1669", focusX: 0.42, focusY: 0.5)
        case .photos:
            return WrappedPainting(asset: "wrapped-2030-vermeer-pearl-earring", title: "Girl with a Pearl Earring",
                                   artist: "Johannes Vermeer", year: "c. 1665", focusX: 0.52, focusY: 0.5)
        case .closing:
            return WrappedPainting(asset: "wrapped-2030-caravaggio-fortune-teller", title: "The Fortune Teller",
                                   artist: "Caravaggio", year: "c. 1595", focusX: 0.38, focusY: 0.4)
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
            detail = "\(F.duration(stories)) of stories and \(F.duration(music)) of music, caught in one beam of light — like Caravaggio's men at their table."
        } else if stories + music >= 60 {
            detail = "\(F.duration(stories + music)) of it, pulled out of the dark by a single beam of light."
        } else {
            detail = "A dark canvas and one beam of light. Here is what it picked out."
        }
        return WrappedLine(eyebrow: "nowfrog Wrapped", headline: "Your \(y.year), out of the dark.", detail: detail)
    }

    private func tv(_ y: WrappedYear) -> WrappedLine {
        guard let tv = y.tv else { return empty(.tv) }
        let top = tv.top
        let detail: String
        if tv.minutes >= 100 * 60 {
            detail = "\(F.duration(tv.minutes)) by the fire, while the stair wound up into the dark. \(top.map { "\($0.name) led the way with \(F.plural($0.count, "episode"))." } ?? "")"
        } else if tv.episodes >= 20 {
            detail = WrappedVariant.pick([
                "Fire lit, stair in shadow: \(F.plural(tv.shows, "show")), \(F.duration(tv.minutes)).",
                "A quiet room, a low fire, one glowing window: \(F.plural(tv.shows, "show")) across \(F.duration(tv.minutes)).",
            ], year: y.year, page: .tv) + (top.map { " \($0.name) most of all (\(F.plural($0.count, "episode")))." } ?? "")
        } else if tv.shows == 1, let top {
            detail = "One show, one warm corner of a dark room: all of it \(top.name)."
        } else {
            detail = "A few evenings by the fire\(top.map { ": \($0.name) was the one you came back to." } ?? ".")"
        }
        return WrappedLine(eyebrow: "TV Shows", headline: F.plural(tv.episodes, "episode"), detail: detail.trimmingCharacters(in: .whitespaces))
    }

    private func movies(_ y: WrappedYear) -> WrappedLine {
        guard let m = y.movies else { return empty(.movies) }
        var first: String
        if m.films >= 50 {
            first = "Out with the night watch: \(F.duration(m.minutes)) of drums, banners and drama."
        } else if m.films >= 12 {
            first = "A front-row view as the company marched out: \(F.duration(m.minutes)) of pictures."
        } else {
            first = "\(F.duration(m.minutes)) of pictures, the whole crowd stepping out of the shadows."
        }
        if let d = m.topDirector {
            first += " \(d.name) took the captain's place \(F.plural(d.count, "time"))."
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
            detail = "\(a.name) tuned up and played on — \(t.name) alone, \(F.plural(t.count, "play"))."
        } else if let t = m.topTrack {
            detail = "The lute kept returning to \(t.name)\(t.detail.map { " by \($0)" } ?? ""): \(F.plural(t.count, "time"))."
            if let a = m.topArtist { detail += " \(a.name) led the little band." }
        } else {
            detail = "Lute, violin and song, by daylight and by candle."
        }
        if m.artists >= 50 { detail += " \(F.number(m.artists)) players passed through the room." }
        return WrappedLine(eyebrow: "Music", headline: headline, detail: detail)
    }

    private func books(_ y: WrappedYear) -> WrappedLine {
        guard let b = y.books else { return empty(.books) }
        var detail: String
        if b.pages >= 5000 {
            detail = "\(F.plural(b.pages, "page")) — a lifetime's reading, with the light falling right on the page."
        } else if b.finished >= 6 {
            detail = "\(F.plural(b.pages, "page")), turned one by one in a pool of light."
        } else if b.finished == 1 {
            detail = "One book, read to the last page by a good light\(b.longest.map { ": \($0.name)" } ?? "")."
        } else {
            detail = "\(F.plural(b.pages, "page")), read up close, one hand flat on the page like Rembrandt's old reader."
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
            detail = "\(F.plural(g.sessions, "session")) at the table, cards held close — and an ace or two behind somebody's back."
        } else if g.minutes >= 600 {
            detail = "\(F.plural(g.sessions, "session")) of play. Caravaggio's cardsharps would have pulled up a chair."
        } else {
            detail = "A few hands, played straight: \(F.plural(g.sessions, "session")), nothing up anyone's sleeve."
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
            detail = "The sun broke through over Delft: \(F.duration(m.minutes)) of watching, listening and playing — \(Int((share * 100).rounded()))% of the year in one month."
        } else {
            detail = WrappedVariant.pick([
                "The clouds parted over the water in \(name): \(F.duration(m.minutes)) of watching, listening and playing.",
                "Vermeer waited for the light to reach the roofs of Delft. Yours arrived in \(name): \(F.duration(m.minutes)).",
                "Brightest on the canal in \(name): \(F.duration(m.minutes)) of watching, listening and playing.",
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
            headline = "Life, kept steady"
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
            ? "One steady pour, one small task after another: the quiet work of a whole year."
            : "Poured slowly, without spilling a drop: " + facts.joined(separator: "; ") + "."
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
            ? "Letters by the open window: " + parts.map(\.text).joined(separator: ", ") + "."
            : "A letter by the open window, read in the soft light from the left."
        return WrappedLine(eyebrow: "Words", headline: best.text, detail: detail)
    }

    private func world(_ y: WrappedYear) -> WrappedLine {
        guard let w = y.world else { return empty(.world) }
        let posts = "\(F.plural(w.postsPublished, "post")) published"
        let sold = "\(F.plural(w.itemsSold, "item")) sold"
        if w.postsPublished > 0 && w.itemsSold > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts,
                               detail: "Dividers out, chart unrolled: your words went out \(F.plural(w.postsPublished, "time")), and \(sold) sailed for a new home.")
        }
        if w.postsPublished > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts, detail: "Dividers out, chart unrolled: every one of them landed somewhere on the map.")
        }
        return WrappedLine(eyebrow: "Out in the world", headline: sold, detail: "Things you loved once, shipped to new harbours — a small trade route of your own.")
    }

    private func photos(_ y: WrappedYear) -> WrappedLine {
        guard let p = y.photos else { return empty(.photos) }
        let headline = p.photos > 0 ? F.plural(p.photos, "photo") : F.plural(p.videos, "video")
        var detail = "One glance over the shoulder, kept for centuries. You stopped \(F.number(p.items)) times to keep a moment."
        if p.photos > 0, p.videos > 0 {
            detail += " \(F.plural(p.videos, "video")) among them\(p.videoMinutes >= 1 ? ", \(F.duration(p.videoMinutes)) of the scene in motion" : "")."
        }
        if let m = p.busiestMonth, p.busiestMonthCount > 0 {
            detail += " \(F.month(m)) was your brightest window (\(F.number(p.busiestMonthCount)))."
        }
        if p.places > 1 { detail += " Light caught in \(F.plural(p.places, "place"))." }
        return WrappedLine(eyebrow: "Your year in pictures", headline: headline, detail: detail)
    }

    private func closing(_ y: WrappedYear) -> WrappedLine {
        WrappedLine(eyebrow: "That was \(y.year)", headline: "A whole year, in light and shade.",
                    detail: "The fortune teller reads your palm: more light next year. Thank you for spending this one here.")
    }

    private func empty(_ page: WrappedPage) -> WrappedLine {
        WrappedLine(eyebrow: page.title, headline: page.title, detail: "")
    }
}
