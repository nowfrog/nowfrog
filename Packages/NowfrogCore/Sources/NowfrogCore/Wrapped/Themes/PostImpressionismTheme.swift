import Foundation

/// nowfrog Wrapped 2029: Post-Impressionism. Every page is paired with a public-domain work by Van Gogh, Gauguin,
/// Cézanne or Toulouse-Lautrec (sources and licenses in docs/wrapped/CREDITS.md); the words borrow their world: colour
/// as feeling, thick strokes, starry nights, apples on a table, Tahiti and the cabarets of Montmartre.
public struct PostImpressionismTheme: WrappedTheme {
    public init() {}

    public let id = "2029-post-impressionism"
    public let year = 2029
    public let name = "Post-Impressionism"
    public let tagline = "Your year in thick, bright strokes"

    /// The Starry Night's blue, warm canvas white, sunflower chrome yellow, olive-grey dust.
    public let palette = WrappedPalette(background: 0x0E1B3D, ink: 0xFFF7DE, accent: 0xF4C430, muted: 0xC5C3A9,
                                        paper: 0xF6EFD9, paperInk: 0x14213D)
    public let typeface = WrappedTypeface.rounded
    public let lettering = WrappedLettering(width: .standard, headlineWeight: .bold, italicHeadlines: false,
                                            uppercaseHeadlines: false, eyebrowTracking: 2)

    public func coverLine(year: Int) -> String { "Your \(year), in bold colour." }
    /// The top titles' covers: canvases leaning at angles in thick coloured borders.
    public let coverStyle = WrappedCoverStyle.leaningCanvases

    public func painting(for page: WrappedPage) -> WrappedPainting {
        switch page {
        case .opening:
            return WrappedPainting(asset: "wrapped-2029-vangogh-starry-night", title: "The Starry Night",
                                   artist: "Vincent van Gogh", year: "1889", focusX: 0.45, focusY: 0.5)
        case .tv:
            return WrappedPainting(asset: "wrapped-2029-vangogh-bedroom", title: "The Bedroom",
                                   artist: "Vincent van Gogh", year: "1889", focusX: 0.62, focusY: 0.5)
        case .movies:
            return WrappedPainting(asset: "wrapped-2029-toulouse-lautrec-moulin-rouge", title: "At the Moulin Rouge",
                                   artist: "Henri de Toulouse-Lautrec", year: "1892–95", focusX: 0.5, focusY: 0.45)
        case .music:
            return WrappedPainting(asset: "wrapped-2029-toulouse-lautrec-la-goulue", title: "Moulin Rouge: La Goulue",
                                   artist: "Henri de Toulouse-Lautrec", year: "1891", focusX: 0.45, focusY: 0.5)
        case .books:
            return WrappedPainting(asset: "wrapped-2029-vangogh-still-life-bible", title: "Still Life with Bible",
                                   artist: "Vincent van Gogh", year: "1885", focusX: 0.55, focusY: 0.5)
        case .games:
            return WrappedPainting(asset: "wrapped-2029-cezanne-card-players", title: "The Card Players",
                                   artist: "Paul Cézanne", year: "1890–92", focusX: 0.52, focusY: 0.5)
        case .busiestMonth:
            return WrappedPainting(asset: "wrapped-2029-vangogh-wheat-field-cypresses", title: "Wheat Field with Cypresses",
                                   artist: "Vincent van Gogh", year: "1889", focusX: 0.75, focusY: 0.5)
        case .lifeAdmin:
            return WrappedPainting(asset: "wrapped-2029-cezanne-basket-of-apples", title: "The Basket of Apples",
                                   artist: "Paul Cézanne", year: "c. 1893", focusX: 0.35, focusY: 0.5)
        case .words:
            return WrappedPainting(asset: "wrapped-2029-cezanne-father-reading",
                                   title: "The Artist's Father, Reading \"L'Événement\"",
                                   artist: "Paul Cézanne", year: "1866", focusX: 0.42, focusY: 0.45)
        case .world:
            return WrappedPainting(asset: "wrapped-2029-gauguin-ta-matete", title: "Ta Matete (The Market)",
                                   artist: "Paul Gauguin", year: "1892", focusX: 0.68, focusY: 0.45)
        case .photos:
            return WrappedPainting(asset: "wrapped-2029-vangogh-self-portrait", title: "Self-Portrait",
                                   artist: "Vincent van Gogh", year: "1887", focusX: 0.47, focusY: 0.4)
        case .closing:
            return WrappedPainting(asset: "wrapped-2029-gauguin-where-do-we-come-from",
                                   title: "Where Do We Come From? What Are We? Where Are We Going?",
                                   artist: "Paul Gauguin", year: "1897–98", focusX: 0.51, focusY: 0.45)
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
            detail = "\(F.duration(stories)) of stories and \(F.duration(music)) of music, laid on thick — like a night sky that refused to keep still."
        } else if stories + music >= 60 {
            detail = "\(F.duration(stories + music)) of it, laid on thick, swirling like a night sky over Saint-Rémy."
        } else {
            detail = "A few bold strokes, straight from the tube. Here is how they look together."
        }
        return WrappedLine(eyebrow: "nowfrog Wrapped", headline: "Your \(y.year), in bold colour.", detail: detail)
    }

    private func tv(_ y: WrappedYear) -> WrappedLine {
        guard let tv = y.tv else { return empty(.tv) }
        let top = tv.top
        let detail: String
        if tv.minutes >= 100 * 60 {
            detail = "\(F.duration(tv.minutes)) in a little room with a yellow bed. \(top.map { "\($0.name) led the way with \(F.plural($0.count, "episode"))." } ?? "")"
        } else if tv.episodes >= 20 {
            detail = WrappedVariant.pick([
                "Shutters closed, chair by the bed: \(F.plural(tv.shows, "show")), \(F.duration(tv.minutes)).",
                "Vincent painted his bedroom three times. You kept coming back to yours: \(F.plural(tv.shows, "show")), \(F.duration(tv.minutes)).",
            ], year: y.year, page: .tv) + (top.map { " \($0.name) most of all (\(F.plural($0.count, "episode")))." } ?? "")
        } else if tv.shows == 1, let top {
            detail = "One show, one small room in Arles: all of it \(top.name)."
        } else {
            detail = "A few quiet nights in the yellow room\(top.map { ": \($0.name) was the one you came back to." } ?? ".")"
        }
        return WrappedLine(eyebrow: "TV Shows", headline: F.plural(tv.episodes, "episode"), detail: detail.trimmingCharacters(in: .whitespaces))
    }

    private func movies(_ y: WrappedYear) -> WrappedLine {
        guard let m = y.movies else { return empty(.movies) }
        var first: String
        if m.films >= 50 {
            first = "A regular at the Moulin Rouge: \(F.duration(m.minutes)) under the gaslight."
        } else if m.films >= 12 {
            first = "A good table near the stage, \(F.duration(m.minutes)) of pictures."
        } else {
            first = "\(F.duration(m.minutes)) of pictures, watched from the edge of the crowd."
        }
        if let d = m.topDirector {
            first += " \(d.name) ran the show \(F.plural(d.count, "time"))."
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
            detail = "\(a.name) had the whole hall dancing — \(t.name) alone, \(F.plural(t.count, "play"))."
        } else if let t = m.topTrack {
            detail = "You kicked up your heels to \(t.name)\(t.detail.map { " by \($0)" } ?? "") \(F.plural(t.count, "time"))."
            if let a = m.topArtist { detail += " \(a.name) topped the bill." }
        } else {
            detail = "A can-can all year long, in poster-bright colours."
        }
        if m.artists >= 50 { detail += " \(F.number(m.artists)) acts on the poster." }
        return WrappedLine(eyebrow: "Music", headline: headline, detail: detail)
    }

    private func books(_ y: WrappedYear) -> WrappedLine {
        guard let b = y.books else { return empty(.books) }
        var detail: String
        if b.pages >= 5000 {
            detail = "\(F.plural(b.pages, "page")) — a whole table of books, stacked the way Vincent liked them."
        } else if b.finished >= 6 {
            detail = "\(F.plural(b.pages, "page")), one candle burned down at a time."
        } else if b.finished == 1 {
            detail = "One book, read to the last page\(b.longest.map { ": \($0.name)" } ?? "")."
        } else {
            detail = "\(F.plural(b.pages, "page")), lying open on the table like Vincent's heavy Bible."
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
            detail = "\(F.plural(g.sessions, "session")), as steady as Cézanne's card players — and nobody left the table."
        } else if g.minutes >= 600 {
            detail = "\(F.plural(g.sessions, "session")) at the table, cards held close, not a word said."
        } else {
            detail = "A few quiet hands: \(F.plural(g.sessions, "session")), nothing on the table but the pipe."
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
            detail = "Your high summer: \(F.duration(m.minutes)) of watching, listening and playing — \(Int((share * 100).rounded()))% of the year in one month."
        } else {
            detail = WrappedVariant.pick([
                "The wheat stood tallest in \(name): \(F.duration(m.minutes)) of watching, listening and playing.",
                "Clouds rolling, cypresses flickering like flames: \(name) burned brightest, \(F.duration(m.minutes)) of it.",
                "Vincent chased the summer light around Saint-Rémy. Yours peaked in \(name): \(F.duration(m.minutes)).",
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
            headline = "Life, arranged"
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
            ? "Cézanne set out his apples one at a time until the table held together. So did your days."
            : "Apple by apple, the table filled up: " + facts.joined(separator: "; ") + "."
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
            ? "Hours in the big armchair with the paper: " + parts.map(\.text).joined(separator: ", ") + "."
            : "Hours in the big armchair, as absorbed as Cézanne's father in his newspaper."
        return WrappedLine(eyebrow: "Words", headline: best.text, detail: detail)
    }

    private func world(_ y: WrappedYear) -> WrappedLine {
        guard let w = y.world else { return empty(.world) }
        let posts = "\(F.plural(w.postsPublished, "post")) published"
        let sold = "\(F.plural(w.itemsSold, "item")) sold"
        if w.postsPublished > 0 && w.itemsSold > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts,
                               detail: "Market day under the palms: your words went out \(F.plural(w.postsPublished, "time")), and \(sold) found a new home.")
        }
        if w.postsPublished > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts, detail: "Market day under the palms: every one of them made somebody stop and look.")
        }
        return WrappedLine(eyebrow: "Out in the world", headline: sold, detail: "Things you loved once, now in new hands — a little market of your own, far from Paris.")
    }

    private func photos(_ y: WrappedYear) -> WrappedLine {
        guard let p = y.photos else { return empty(.photos) }
        let headline = p.photos > 0 ? F.plural(p.photos, "photo") : F.plural(p.videos, "video")
        var detail = "Vincent painted himself again and again. You stopped \(F.number(p.items)) times to keep a moment."
        if p.photos > 0, p.videos > 0 {
            detail += " \(F.plural(p.videos, "video")) among them\(p.videoMinutes >= 1 ? ", \(F.duration(p.videoMinutes)) of colour on the move" : "")."
        }
        if let m = p.busiestMonth, p.busiestMonthCount > 0 {
            detail += " \(F.month(m)) filled the most canvases (\(F.number(p.busiestMonthCount)))."
        }
        if p.places > 1 { detail += " Painted from life in \(F.plural(p.places, "place"))." }
        return WrappedLine(eyebrow: "Your year in pictures", headline: headline, detail: detail)
    }

    private func closing(_ y: WrappedYear) -> WrappedLine {
        WrappedLine(eyebrow: "That was \(y.year)", headline: "A whole year, in full colour.",
                    detail: "Where are we going? Somewhere bright, next year. Thank you for spending this one here.")
    }

    private func empty(_ page: WrappedPage) -> WrappedLine {
        WrappedLine(eyebrow: page.title, headline: page.title, detail: "")
    }
}
