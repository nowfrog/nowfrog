import Foundation

/// nowfrog Wrapped 2033: Art Nouveau and the Vienna Secession. Every page is paired with a public-domain poster by
/// Alphonse Mucha or a painting by Gustav Klimt (sources and licenses in docs/wrapped/CREDITS.md); the words borrow
/// their world: whiplash lines and garlands, the seasons as muses, gold leaf, a poster for everything, and the
/// Secession's motto, "to every age its art, to art its freedom".
public struct ArtNouveauTheme: WrappedTheme {
    public init() {}

    public let id = "2033-art-nouveau"
    public let year = 2033
    public let name = "Art Nouveau"
    public let tagline = "Your year in gold and flowing lines"

    /// Secession green, cream of a lithograph, Klimt's gold, sage, poster paper and its sepia ink.
    public let palette = WrappedPalette(background: 0x1E2A1F, ink: 0xF7EFD8, accent: 0xD9A441, muted: 0xBDB68F,
                                        paper: 0xF1E7CC, paperInk: 0x2B2416)
    public let typeface = WrappedTypeface.standard
    public let lettering = WrappedLettering(width: .expanded, headlineWeight: .light, italicHeadlines: false,
                                            uppercaseHeadlines: true, eyebrowTracking: 5)

    public func coverLine(year: Int) -> String { "Your \(year), in gold and flowing lines." }
    /// The top titles' covers: arch-topped panels with a thin gold rule.
    public let coverStyle = WrappedCoverStyle.archedPanels

    public func painting(for page: WrappedPage) -> WrappedPainting {
        switch page {
        case .opening:
            return WrappedPainting(asset: "wrapped-2033-klimt-the-kiss", title: "The Kiss (Lovers)",
                                   artist: "Gustav Klimt", year: "1907–08", focusX: 0.5, focusY: 0.3)
        case .tv:
            return WrappedPainting(asset: "wrapped-2033-klimt-schubert-piano", title: "Schubert at the Piano",
                                   artist: "Gustav Klimt", year: "1899", focusX: 0.38, focusY: 0.45)
        case .movies:
            return WrappedPainting(asset: "wrapped-2033-mucha-gismonda", title: "Gismonda",
                                   artist: "Alphonse Mucha", year: "1894", focusX: 0.5, focusY: 0.3)
        case .music:
            return WrappedPainting(asset: "wrapped-2033-klimt-music", title: "Music",
                                   artist: "Gustav Klimt", year: "1895", focusX: 0.3, focusY: 0.4)
        case .books:
            return WrappedPainting(asset: "wrapped-2033-mucha-reverie", title: "Reverie",
                                   artist: "Alphonse Mucha", year: "1897", focusX: 0.5, focusY: 0.4)
        case .games:
            return WrappedPainting(asset: "wrapped-2033-mucha-cycles-perfecta", title: "Cycles Perfecta",
                                   artist: "Alphonse Mucha", year: "1902", focusX: 0.4, focusY: 0.4)
        case .busiestMonth:
            return WrappedPainting(asset: "wrapped-2033-mucha-the-seasons", title: "The Seasons",
                                   artist: "Alphonse Mucha", year: "1896", focusX: 0.37, focusY: 0.45)
        case .lifeAdmin:
            return WrappedPainting(asset: "wrapped-2033-mucha-times-of-the-day", title: "The Times of the Day",
                                   artist: "Alphonse Mucha", year: "1899", focusX: 0.37, focusY: 0.4)
        case .words:
            return WrappedPainting(asset: "wrapped-2033-mucha-poetry", title: "The Arts: Poetry",
                                   artist: "Alphonse Mucha", year: "1898", focusX: 0.45, focusY: 0.3)
        case .world:
            return WrappedPainting(asset: "wrapped-2033-mucha-monaco-monte-carlo", title: "Monaco · Monte-Carlo",
                                   artist: "Alphonse Mucha", year: "1897", focusX: 0.45, focusY: 0.35)
        case .photos:
            return WrappedPainting(asset: "wrapped-2033-klimt-adele-bloch-bauer", title: "Portrait of Adele Bloch-Bauer I",
                                   artist: "Gustav Klimt", year: "1907", focusX: 0.62, focusY: 0.25)
        case .closing:
            return WrappedPainting(asset: "wrapped-2033-klimt-attersee", title: "Attersee",
                                   artist: "Gustav Klimt", year: "1900", focusX: 0.6, focusY: 0.45)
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
            detail = "\(F.duration(stories)) of stories and \(F.duration(music)) of music, laid down the way Klimt laid his gold: leaf by leaf, until the whole wall shone."
        } else if stories + music >= 60 {
            detail = "\(F.duration(stories + music)) of it, laid down leaf by leaf until it shone — the way Klimt gilded a kiss."
        } else {
            detail = "A first leaf of gold on a bare wall. Here is how it catches the light."
        }
        return WrappedLine(eyebrow: "nowfrog Wrapped", headline: "Your \(y.year), in gold leaf.", detail: detail)
    }

    private func tv(_ y: WrappedYear) -> WrappedLine {
        guard let tv = y.tv else { return empty(.tv) }
        let top = tv.top
        let detail: String
        if tv.minutes >= 100 * 60 {
            detail = "\(F.duration(tv.minutes)) of candlelit evenings at home, the Viennese way. \(top.map { "\($0.name) held the room for \(F.plural($0.count, "episode"))." } ?? "")"
        } else if tv.episodes >= 20 {
            detail = WrappedVariant.pick([
                "Evening after evening the candles were lit: \(F.plural(tv.shows, "show")), \(F.duration(tv.minutes)).",
                "A salon that never quite closed — \(F.plural(tv.shows, "show")) across \(F.duration(tv.minutes)).",
            ], year: y.year, page: .tv) + (top.map { " \($0.name) was the guest of honour (\(F.plural($0.count, "episode")))." } ?? "")
        } else if tv.shows == 1, let top {
            detail = "One show, a few candlelit evenings: all of it \(top.name)."
        } else {
            detail = "A handful of evenings by candlelight\(top.map { ": \($0.name) was the one you lingered over." } ?? ".")"
        }
        return WrappedLine(eyebrow: "TV Shows", headline: F.plural(tv.episodes, "episode"), detail: detail.trimmingCharacters(in: .whitespaces))
    }

    private func movies(_ y: WrappedYear) -> WrappedLine {
        guard let m = y.movies else { return empty(.movies) }
        var first: String
        if m.films >= 50 {
            first = "A season ticket to the Théâtre de la Renaissance: \(F.duration(m.minutes)) of drama."
        } else if m.films >= 12 {
            first = "\(F.duration(m.minutes)) under the footlights, one premiere after another."
        } else {
            first = "\(F.duration(m.minutes)) of footlights, each night picked like a Mucha poster: with care, and a flourish."
        }
        if let d = m.topDirector {
            first += " \(d.name) got top billing \(F.plural(d.count, "time"))."
        } else if let g = m.topGenre {
            first += " Mostly \(g.name.lowercased())."
        }
        if let fav = m.favourite { first += " Your standing ovation: \(fav)." }
        return WrappedLine(eyebrow: "Movies", headline: F.plural(m.films, "film"), detail: first)
    }

    private func music(_ y: WrappedYear) -> WrappedLine {
        guard let m = y.music else { return empty(.music) }
        let headline = m.minutes >= 59.5 ? "\(F.plural(F.hours(m.minutes), "hour")) of music" : "\(F.duration(m.minutes)) of music"
        var detail: String
        if let t = m.topTrack, let a = m.topArtist, t.detail?.lowercased() == a.name.lowercased() {
            detail = "\(a.name) kept the golden lyre all year — \(t.name) alone, \(F.plural(t.count, "play"))."
        } else if let t = m.topTrack {
            detail = "\(t.name)\(t.detail.map { " by \($0)" } ?? "") rang out \(F.plural(t.count, "time"))."
            if let a = m.topArtist { detail += " \(a.name) kept the strings warm the most." }
        } else {
            detail = "A golden lyre, hardly ever put down."
        }
        if m.artists >= 50 { detail += " \(F.number(m.artists)) artists joined the chorus." }
        return WrappedLine(eyebrow: "Music", headline: headline, detail: detail)
    }

    private func books(_ y: WrappedYear) -> WrappedLine {
        guard let b = y.books else { return empty(.books) }
        var detail: String
        if b.pages >= 5000 {
            detail = "\(F.plural(b.pages, "page")) — a library's worth, read across a garland of afternoons."
        } else if b.finished >= 6 {
            detail = "\(F.plural(b.pages, "page")), each one turned like a daydream."
        } else if b.finished == 1 {
            detail = "One book, dreamed through to the last page\(b.longest.map { ": \($0.name)" } ?? "")."
        } else {
            detail = "\(F.plural(b.pages, "page")), lingered over like the portfolio in Mucha's Reverie."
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
            detail = "Hair in the wind for \(F.plural(g.sessions, "session")) — a long ride, and you never let go of the handlebars."
        } else if g.minutes >= 600 {
            detail = "\(F.plural(g.sessions, "session")) of freewheeling, curls flying in the slipstream."
        } else {
            detail = "A short spin round the park: \(F.plural(g.sessions, "session")), no hurry."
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
            detail = "Your fullest season: \(F.duration(m.minutes)) of watching, listening and playing — \(Int((share * 100).rounded()))% of the year in one month."
        } else {
            detail = WrappedVariant.pick([
                "Mucha gave every season its own muse. Yours wore \(name)'s colours: \(F.duration(m.minutes)).",
                "Of all twelve months, \(name) bloomed the most: \(F.duration(m.minutes)) of watching, listening and playing.",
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
            headline = "Every hour, kept"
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
            ? "From morning's waking to night's rest, the small things got done, one hour at a time."
            : "From morning's waking to night's rest: " + facts.joined(separator: "; ") + "."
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
            ? "A laurel wreath for the quiet hours: " + parts.map(\.text).joined(separator: ", ") + "."
            : "A laurel wreath for the quiet hours, and for the words that filled them."
        return WrappedLine(eyebrow: "Words", headline: best.text, detail: detail)
    }

    private func world(_ y: WrappedYear) -> WrappedLine {
        guard let w = y.world else { return empty(.world) }
        let posts = "\(F.plural(w.postsPublished, "post")) published"
        let sold = "\(F.plural(w.itemsSold, "item")) sold"
        if w.postsPublished > 0 && w.itemsSold > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts,
                               detail: "First class to the Riviera: your words went out \(F.plural(w.postsPublished, "time")), and \(sold) found a new home.")
        }
        if w.postsPublished > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts, detail: "A poster on every station wall, and each one caught somebody's eye.")
        }
        return WrappedLine(eyebrow: "Out in the world", headline: sold, detail: "Things you loved once, now off down the line to new hands — a ticket south for each.")
    }

    private func photos(_ y: WrappedYear) -> WrappedLine {
        guard let p = y.photos else { return empty(.photos) }
        let headline = p.photos > 0 ? F.plural(p.photos, "photo") : F.plural(p.videos, "video")
        var detail = WrappedVariant.pick([
            "You stopped \(F.number(p.items)) times to keep a moment — tiles enough for one of Klimt's mosaics.",
            "\(F.number(p.items)) moments kept, set side by side like the spirals on Adele's gown.",
        ], year: y.year, page: .photos)
        if p.photos > 0, p.videos > 0 {
            detail += " \(F.plural(p.videos, "video")) among them\(p.videoMinutes >= 1 ? ", \(F.duration(p.videoMinutes)) in motion" : "")."
        }
        if let m = p.busiestMonth, p.busiestMonthCount > 0 { detail += " \(F.month(m)) glittered the most: \(F.number(p.busiestMonthCount))." }
        if p.places > 1 { detail += " Gathered in \(F.plural(p.places, "place"))." }
        return WrappedLine(eyebrow: "Your year in pictures", headline: headline, detail: detail)
    }

    private func closing(_ y: WrappedYear) -> WrappedLine {
        WrappedLine(eyebrow: "That was \(y.year)", headline: "A whole year, in one flowing line.",
                    detail: "Thank you for spending it here. To every age its art — see you by the lake next year.")
    }

    private func empty(_ page: WrappedPage) -> WrappedLine {
        WrappedLine(eyebrow: page.title, headline: page.title, detail: "")
    }
}
