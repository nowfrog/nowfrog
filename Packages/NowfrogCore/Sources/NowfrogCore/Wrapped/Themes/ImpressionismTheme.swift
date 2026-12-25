import Foundation

/// nowfrog Wrapped 2026: Impressionism. Every page is paired with a public-domain Impressionist painting (sources and
/// licenses in docs/wrapped/CREDITS.md); the words borrow the painters' world: light, cafés, boulevards, the pond.
public struct ImpressionismTheme: WrappedTheme {
    public init() {}

    public let id = "2026-impressionism"
    public let year = 2026
    public let name = "Impressionism"
    public let tagline = "Your year in the painters' light"

    /// Twilight blue, warm paper white, Monet's sunrise orange, the haze.
    public let palette = WrappedPalette(background: 0x141A26, ink: 0xFBF6EC, accent: 0xF2A65A, muted: 0xC9C2B4,
                                        paper: 0xF4EEE2, paperInk: 0x1F2633)
    public let typeface = WrappedTypeface.serif
    /// The top titles' covers: little paintings in gilded frames on a museum wall.
    public let coverStyle = WrappedCoverStyle.galleryWall

    public func painting(for page: WrappedPage) -> WrappedPainting {
        switch page {
        case .opening:
            return WrappedPainting(asset: "wrapped-2026-monet-impression-sunrise", title: "Impression, Sunrise",
                                   artist: "Claude Monet", year: "1872", focusX: 0.55, focusY: 0.5)
        case .tv:
            return WrappedPainting(asset: "wrapped-2026-caillebotte-paris-street", title: "Paris Street; Rainy Day",
                                   artist: "Gustave Caillebotte", year: "1877", focusX: 0.63, focusY: 0.47)
        case .movies:
            return WrappedPainting(asset: "wrapped-2026-degas-absinthe", title: "L'Absinthe",
                                   artist: "Edgar Degas", year: "1875–76", focusX: 0.5, focusY: 0.22)
        case .music:
            return WrappedPainting(asset: "wrapped-2026-renoir-moulin-galette", title: "Bal du moulin de la Galette",
                                   artist: "Pierre-Auguste Renoir", year: "1876", focusX: 0.48, focusY: 0.5)
        case .books:
            return WrappedPainting(asset: "wrapped-2026-cassatt-tea-table", title: "Lady at the Tea Table",
                                   artist: "Mary Cassatt", year: "1883–85", focusX: 0.55, focusY: 0.25)
        case .games:
            return WrappedPainting(asset: "wrapped-2026-seurat-grande-jatte", title: "A Sunday on La Grande Jatte",
                                   artist: "Georges Seurat", year: "1884–86", focusX: 0.78, focusY: 0.45)
        case .busiestMonth:
            return WrappedPainting(asset: "wrapped-2026-monet-water-lilies", title: "Water Lilies",
                                   artist: "Claude Monet", year: "1906", focusX: 0.6, focusY: 0.62)
        case .lifeAdmin:
            return WrappedPainting(asset: "wrapped-2026-pissarro-boulevard-montmartre",
                                   title: "The Boulevard Montmartre on a Winter Morning",
                                   artist: "Camille Pissarro", year: "1897", focusX: 0.48, focusY: 0.5)
        case .words:
            return WrappedPainting(asset: "wrapped-2026-morisot-reading", title: "Reading (The Green Umbrella)",
                                   artist: "Berthe Morisot", year: "1873", focusX: 0.43, focusY: 0.4)
        case .world:
            return WrappedPainting(asset: "wrapped-2026-monet-rue-montorgueil", title: "The Rue Montorgueil, Celebration of June 30, 1878",
                                   artist: "Claude Monet", year: "1878", focusX: 0.5, focusY: 0.45)
        case .photos:
            return WrappedPainting(asset: "wrapped-2026-monet-gare-saint-lazare", title: "The Saint-Lazare Station",
                                   artist: "Claude Monet", year: "1877", focusX: 0.47, focusY: 0.6)
        case .closing:
            return WrappedPainting(asset: "wrapped-2026-monet-luncheon-on-the-grass", title: "Luncheon on the Grass",
                                   artist: "Claude Monet", year: "1865–66", focusX: 0.45, focusY: 0.5)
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
            detail = "\(F.duration(stories)) of stories and \(F.duration(music)) of music, seen the way Monet saw a harbour at dawn: in quick, bright strokes."
        } else if stories + music >= 60 {
            detail = "\(F.duration(stories + music)) of it, caught in quick, bright strokes — the way Monet caught a harbour at dawn."
        } else {
            detail = "A few bright strokes on a fresh canvas. Here is how they look together."
        }
        return WrappedLine(eyebrow: "nowfrog Wrapped", headline: "Your \(y.year), painted.", detail: detail)
    }

    private func tv(_ y: WrappedYear) -> WrappedLine {
        guard let tv = y.tv else { return empty(.tv) }
        let top = tv.top
        let detail: String
        if tv.minutes >= 100 * 60 {
            detail = "\(F.duration(tv.minutes)) indoors while the boulevards got wet. \(top.map { "\($0.name) led the way with \(F.plural($0.count, "episode"))." } ?? "")"
        } else if tv.episodes >= 20 {
            detail = WrappedVariant.pick([
                "Rain or shine, you kept pressing play — \(F.plural(tv.shows, "show")), \(F.duration(tv.minutes)).",
                "Umbrella down, remote up: \(F.plural(tv.shows, "show")) across \(F.duration(tv.minutes)).",
            ], year: y.year, page: .tv) + (top.map { " \($0.name) most of all (\(F.plural($0.count, "episode")))." } ?? "")
        } else if tv.shows == 1, let top {
            detail = "One show, a few rainy evenings: all of it \(top.name)."
        } else {
            detail = "A few well-chosen evenings out of the rain\(top.map { ": \($0.name) was the one you came back to." } ?? ".")"
        }
        return WrappedLine(eyebrow: "TV Shows", headline: F.plural(tv.episodes, "episode"), detail: detail.trimmingCharacters(in: .whitespaces))
    }

    private func movies(_ y: WrappedYear) -> WrappedLine {
        guard let m = y.movies else { return empty(.movies) }
        var first: String
        if m.films >= 50 {
            first = "Practically a regular at the café: \(F.duration(m.minutes)) in the dark."
        } else if m.films >= 12 {
            first = "A table for one, \(F.duration(m.minutes)) of pictures."
        } else {
            first = "\(F.duration(m.minutes)) at the café of moving pictures, unhurried."
        }
        if let d = m.topDirector {
            first += " \(d.name) took the chair \(F.plural(d.count, "time"))."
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
            detail = "\(a.name) owned the dance floor — \(t.name) alone, \(F.plural(t.count, "play"))."
        } else if let t = m.topTrack {
            detail = "You danced to \(t.name)\(t.detail.map { " by \($0)" } ?? "") \(F.plural(t.count, "time"))."
            if let a = m.topArtist { detail += " \(a.name) filled the room the most." }
        } else {
            detail = "Music under the trees, all year long."
        }
        if m.artists >= 50 { detail += " \(F.number(m.artists)) artists came to the party." }
        return WrappedLine(eyebrow: "Music", headline: headline, detail: detail)
    }

    private func books(_ y: WrappedYear) -> WrappedLine {
        guard let b = y.books else { return empty(.books) }
        var detail: String
        if b.pages >= 5000 {
            detail = "\(F.plural(b.pages, "page")) — a small library, poured one cup at a time."
        } else if b.finished >= 6 {
            detail = "\(F.plural(b.pages, "page")), one cup of tea at a time."
        } else if b.finished == 1 {
            detail = "One book, savoured to the last page\(b.longest.map { ": \($0.name)" } ?? "")."
        } else {
            detail = "\(F.plural(b.pages, "page")), read slowly, like tea that is still too hot."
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
            detail = "Dot by dot, \(F.plural(g.sessions, "session")) added up to a whole Sunday afternoon — many of them."
        } else if g.minutes >= 600 {
            detail = "Dot by dot, \(F.plural(g.sessions, "session")) became a picture."
        } else {
            detail = "A short stroll in the park: \(F.plural(g.sessions, "session")), no hurry."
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
            detail = "Your deepest pool: \(F.duration(m.minutes)) of watching, listening and playing — \(Int((share * 100).rounded()))% of the year in one month."
        } else {
            detail = WrappedVariant.pick([
                "Monet painted the same pond for years. Your favourite stretch of water was \(name): \(F.duration(m.minutes)).",
                "The lilies were thickest in \(name): \(F.duration(m.minutes)) of watching, listening and playing.",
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
            headline = "Life, kept"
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
            ? "The boulevard kept moving and so did you, one small thing after another."
            : "The boulevard kept moving: " + facts.joined(separator: "; ") + "."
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
            ? "Quiet hours with a page: " + parts.map(\.text).joined(separator: ", ") + "."
            : "Quiet hours with a page, under the green umbrella."
        return WrappedLine(eyebrow: "Words", headline: best.text, detail: detail)
    }

    private func world(_ y: WrappedYear) -> WrappedLine {
        guard let w = y.world else { return empty(.world) }
        let posts = "\(F.plural(w.postsPublished, "post")) published"
        let sold = "\(F.plural(w.itemsSold, "item")) sold"
        if w.postsPublished > 0 && w.itemsSold > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts,
                               detail: "Flags out on the street: your words went out \(F.plural(w.postsPublished, "time")), and \(sold) found a new home.")
        }
        if w.postsPublished > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts, detail: "Flags out on the street: every one of them waved at somebody.")
        }
        return WrappedLine(eyebrow: "Out in the world", headline: sold, detail: "Things you loved once, now in new hands — a little street festival of their own.")
    }

    private func photos(_ y: WrappedYear) -> WrappedLine {
        guard let p = y.photos else { return empty(.photos) }
        let headline = p.photos > 0 ? F.plural(p.photos, "photo") : F.plural(p.videos, "video")
        var detail = WrappedVariant.pick([
            "You stopped \(F.number(p.items)) times to keep a moment, the way Monet kept going back to the station for the steam.",
            "\(F.number(p.items)) times you stopped to catch the light before it moved on.",
        ], year: y.year, page: .photos)
        if p.photos > 0, p.videos > 0 {
            detail += " \(F.plural(p.videos, "video")) among them\(p.videoMinutes >= 1 ? ", \(F.duration(p.videoMinutes)) of moving pictures" : "")."
        }
        if let m = p.busiestMonth, p.busiestMonthCount > 0 { detail += " \(F.month(m)) had the most light: \(F.number(p.busiestMonthCount))." }
        if p.places > 1 { detail += " Painted from \(F.plural(p.places, "place"))." }
        return WrappedLine(eyebrow: "Your year in pictures", headline: headline, detail: detail)
    }

    private func closing(_ y: WrappedYear) -> WrappedLine {
        WrappedLine(eyebrow: "That was \(y.year)", headline: "A whole year, en plein air.",
                    detail: "Thank you for spending it here. See you on the grass next year.")
    }

    private func empty(_ page: WrappedPage) -> WrappedLine {
        WrappedLine(eyebrow: page.title, headline: page.title, detail: "")
    }
}
