import Foundation

/// nowfrog Wrapped 2032: Romanticism. Every page is paired with a public-domain Romantic painting, mostly by Turner and
/// Caspar David Friedrich (sources and licenses in docs/wrapped/CREDITS.md); the words borrow their world: the sublime,
/// fog and moonrise, storms and sunsets, steam and speed, and a little longing.
public struct RomanticismTheme: WrappedTheme {
    public init() {}

    public let id = "2032-romanticism"
    public let year = 2032
    public let name = "Romanticism"
    public let tagline = "Your year, above the sea of fog"

    /// Slate storm, moonlit paper, Turner's sunset amber, sea mist.
    public let palette = WrappedPalette(background: 0x1B2226, ink: 0xF4EFE6, accent: 0xEBA94A, muted: 0xAEB7B8,
                                        paper: 0xEEE9E0, paperInk: 0x1B2226)
    public let typeface = WrappedTypeface.serif
    /// Light italics, sentence case: a line from a poem rather than a title.
    public let lettering = WrappedLettering(width: .standard, headlineWeight: .light, italicHeadlines: true,
                                            uppercaseHeadlines: false, eyebrowTracking: 1.5)

    public func coverLine(year: Int) -> String { "Your \(year), sublime." }
    /// The top titles' covers: sketches pinned at loose angles.
    public let coverStyle = WrappedCoverStyle.sketchbook

    public func painting(for page: WrappedPage) -> WrappedPainting {
        switch page {
        case .opening:
            return WrappedPainting(asset: "wrapped-2032-friedrich-wanderer", title: "Wanderer above the Sea of Fog",
                                   artist: "Caspar David Friedrich", year: "c. 1817", focusX: 0.5, focusY: 0.45)
        case .tv:
            return WrappedPainting(asset: "wrapped-2032-friedrich-moonrise-over-the-sea", title: "Moonrise over the Sea",
                                   artist: "Caspar David Friedrich", year: "1822", focusX: 0.45, focusY: 0.5)
        case .movies:
            return WrappedPainting(asset: "wrapped-2032-turner-burning-of-parliament",
                                   title: "The Burning of the Houses of Lords and Commons",
                                   artist: "J. M. W. Turner", year: "1835", focusX: 0.52, focusY: 0.5)
        case .music:
            return WrappedPainting(asset: "wrapped-2032-delacroix-chopin", title: "Frédéric Chopin",
                                   artist: "Eugène Delacroix", year: "1838", focusX: 0.55, focusY: 0.45)
        case .books:
            return WrappedPainting(asset: "wrapped-2032-friedrich-chalk-cliffs", title: "Chalk Cliffs on Rügen",
                                   artist: "Caspar David Friedrich", year: "1818", focusX: 0.5, focusY: 0.55)
        case .games:
            return WrappedPainting(asset: "wrapped-2032-turner-rain-steam-speed",
                                   title: "Rain, Steam and Speed – The Great Western Railway",
                                   artist: "J. M. W. Turner", year: "1844", focusX: 0.66, focusY: 0.55)
        case .busiestMonth:
            return WrappedPainting(asset: "wrapped-2032-friedrich-winter-landscape", title: "Winter Landscape with Church",
                                   artist: "Caspar David Friedrich", year: "1811", focusX: 0.45, focusY: 0.45)
        case .lifeAdmin:
            return WrappedPainting(asset: "wrapped-2032-constable-hay-wain", title: "The Hay Wain",
                                   artist: "John Constable", year: "1821", focusX: 0.62, focusY: 0.6)
        case .words:
            return WrappedPainting(asset: "wrapped-2032-friedrich-two-men-moon", title: "Two Men Contemplating the Moon",
                                   artist: "Caspar David Friedrich", year: "c. 1825–30", focusX: 0.35, focusY: 0.5)
        case .world:
            return WrappedPainting(asset: "wrapped-2032-turner-venice",
                                   title: "View of Venice: The Ducal Palace, Dogana and Part of San Giorgio",
                                   artist: "J. M. W. Turner", year: "1841", focusX: 0.6, focusY: 0.6)
        case .photos:
            return WrappedPainting(asset: "wrapped-2032-friedrich-woman-at-a-window", title: "Woman at a Window",
                                   artist: "Caspar David Friedrich", year: "1822", focusX: 0.48, focusY: 0.5)
        case .closing:
            return WrappedPainting(asset: "wrapped-2032-turner-fighting-temeraire",
                                   title: "The Fighting Temeraire",
                                   artist: "J. M. W. Turner", year: "1839", focusX: 0.33, focusY: 0.55)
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
            detail = "\(F.duration(stories)) of stories and \(F.duration(music)) of music. Step up to the rock and look down at it all."
        } else if stories + music >= 60 {
            detail = "\(F.duration(stories + music)) of it, rolling below you like fog in the valleys."
        } else {
            detail = "The fog is lifting. Here is the view from up here."
        }
        return WrappedLine(eyebrow: "nowfrog Wrapped", headline: "Your \(y.year), sublime.", detail: detail)
    }

    private func tv(_ y: WrappedYear) -> WrappedLine {
        guard let tv = y.tv else { return empty(.tv) }
        let top = tv.top
        let detail: String
        if tv.minutes >= 100 * 60 {
            detail = "\(F.duration(tv.minutes)) on the rocks, side by side, watching the light come up. \(top.map { "\($0.name) rose highest, \(F.plural($0.count, "episode"))." } ?? "")"
        } else if tv.episodes >= 20 {
            detail = WrappedVariant.pick([
                "Night after night you sat and waited for the moon: \(F.plural(tv.shows, "show")), \(F.duration(tv.minutes)).",
                "Some evenings are made for sitting still and watching: \(F.plural(tv.shows, "show")) over \(F.duration(tv.minutes)).",
                "The ships came in one by one, \(F.plural(tv.shows, "show")) across \(F.duration(tv.minutes)).",
            ], year: y.year, page: .tv) + (top.map { " \($0.name) most of all (\(F.plural($0.count, "episode")))." } ?? "")
        } else if tv.shows == 1, let top {
            detail = "One show, one shoreline, every evening: \(top.name)."
        } else {
            detail = "A few evenings by the sea\(top.map { ": \($0.name) was the light you waited for." } ?? ".")"
        }
        return WrappedLine(eyebrow: "TV Shows", headline: F.plural(tv.episodes, "episode"), detail: detail.trimmingCharacters(in: .whitespaces))
    }

    private func movies(_ y: WrappedYear) -> WrappedLine {
        guard let m = y.movies else { return empty(.movies) }
        var first: String
        if m.films >= 50 {
            first = "Half of London came to the river to watch the sky burn. You came back for \(F.duration(m.minutes))."
        } else if m.films >= 12 {
            first = "\(F.duration(m.minutes)) in the crowd on the bridge, faces lit by the spectacle."
        } else {
            first = "\(F.duration(m.minutes)) of night skies on fire, taken in from the riverbank."
        }
        if let d = m.topDirector {
            first += " \(d.name) set the sky alight \(F.plural(d.count, "time"))."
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
            detail = "\(a.name) played like Chopin in a candlelit salon: \(t.name) alone, \(F.plural(t.count, "play"))."
        } else if let t = m.topTrack {
            detail = "\(t.name)\(t.detail.map { " by \($0)" } ?? "") came back \(F.plural(t.count, "time")), like a nocturne you can't put down."
            if let a = m.topArtist { detail += " \(a.name) owned the piano." }
        } else {
            detail = "A nocturne in the next room, all year long."
        }
        if m.artists >= 50 { detail += " \(F.number(m.artists)) artists in the salon." }
        return WrappedLine(eyebrow: "Music", headline: headline, detail: detail)
    }

    private func books(_ y: WrappedYear) -> WrappedLine {
        guard let b = y.books else { return empty(.books) }
        var detail: String
        if b.pages >= 5000 {
            detail = "\(F.plural(b.pages, "page")), every one of them leaning out over the edge."
        } else if b.finished >= 6 {
            detail = "\(F.plural(b.pages, "page")), read on the cliff edge, the sea far below."
        } else if b.finished == 1 {
            detail = "One book, and you peered into it to the very bottom\(b.longest.map { ": \($0.name)" } ?? "")."
        } else {
            detail = "\(F.plural(b.pages, "page")), taken slowly, like a long look down from the cliffs."
        }
        if b.finished > 1, let l = b.longest { detail += " The longest: \(l.name) (\(F.plural(l.count, "page")))." }
        if let a = b.topAuthor { detail += " \(a.name) called you back \(F.plural(a.count, "time"))." }
        return WrappedLine(eyebrow: "Books", headline: F.plural(b.finished, "book"), detail: detail)
    }

    private func games(_ y: WrappedYear) -> WrappedLine {
        guard let g = y.games else { return empty(.games) }
        let headline = "\(F.duration(g.minutes)) played"
        var detail: String
        if g.minutes >= 60 * 60 {
            detail = "Full steam through the rain: \(F.plural(g.sessions, "session")), and the hare never stood a chance."
        } else if g.minutes >= 600 {
            detail = "Rain, steam and speed: \(F.plural(g.sessions, "session")) across the viaduct."
        } else {
            detail = "A short run on the Great Western: \(F.plural(g.sessions, "session")), the windows streaked."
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
            detail = "The drifts piled highest here: \(F.duration(m.minutes)) of watching, listening and playing, \(Int((share * 100).rounded()))% of the year in one month."
        } else {
            detail = WrappedVariant.pick([
                "Out of the mist, one month stood tallest: \(name), with \(F.duration(m.minutes)).",
                "Every year has its deep snow. Yours fell in \(name): \(F.duration(m.minutes)) of watching, listening and playing.",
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
            headline = "Life, carried on"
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
            ? "Under the big clouds, the wagon still crossed the ford, one chore after another."
            : "The hay still got across the river: " + facts.joined(separator: "; ") + "."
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
            ? "Thoughts shared under a thin moon: " + parts.map(\.text).joined(separator: ", ") + "."
            : "Quiet thoughts by moonlight, the kind you only say to a friend."
        return WrappedLine(eyebrow: "Words", headline: best.text, detail: detail)
    }

    private func world(_ y: WrappedYear) -> WrappedLine {
        guard let w = y.world else { return empty(.world) }
        let posts = "\(F.plural(w.postsPublished, "post")) published"
        let sold = "\(F.plural(w.itemsSold, "item")) sold"
        if w.postsPublished > 0 && w.itemsSold > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts,
                               detail: "Gondolas out on the lagoon: your words set sail \(F.plural(w.postsPublished, "time")), and \(sold) went home with someone new.")
        }
        if w.postsPublished > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts, detail: "Sails on the lagoon, each one bound for somebody's shore.")
        }
        return WrappedLine(eyebrow: "Out in the world", headline: sold, detail: "Things you loved once, ferried across the water to new hands.")
    }

    private func photos(_ y: WrappedYear) -> WrappedLine {
        guard let p = y.photos else { return empty(.photos) }
        let headline = p.photos > 0 ? F.plural(p.photos, "photo") : F.plural(p.videos, "video")
        var detail = WrappedVariant.pick([
            "\(F.number(p.items)) times you went to the window to keep a moment.",
            "You stopped \(F.number(p.items)) times to hold on to a moment before it sailed away.",
        ], year: y.year, page: .photos)
        if p.videos > 0, p.photos > 0 {
            detail += " \(F.plural(p.videos, "video")) as well, \(F.duration(p.videoMinutes)) of them."
        } else if p.videos > 0 {
            detail += " \(F.duration(p.videoMinutes)) of moving pictures."
        }
        if let m = p.busiestMonth, p.busiestMonthCount > 0 {
            detail += " \(F.month(m)) had the most to see (\(F.number(p.busiestMonthCount)))."
        }
        if p.places > 0 { detail += " Seen from \(F.plural(p.places, "place"))." }
        return WrappedLine(eyebrow: "Your year in pictures", headline: headline, detail: detail)
    }

    private func closing(_ y: WrappedYear) -> WrappedLine {
        WrappedLine(eyebrow: "That was \(y.year)", headline: "A whole year, into the sunset.",
                    detail: "Thank you for sailing it here. A new tide comes in next year.")
    }

    private func empty(_ page: WrappedPage) -> WrappedLine {
        WrappedLine(eyebrow: page.title, headline: page.title, detail: "")
    }
}
