import Foundation

/// nowfrog Wrapped 2035: Beyond Painting. For the tenth year the stories step past the canvas: every page is paired
/// with a public-domain NASA photograph of Earth and space, an antique map or a natural-history plate (sources and
/// licenses in docs/wrapped/CREDITS.md); the words borrow the explorers' world: mission logs and orbits, charts of
/// the known world, and the naturalists who catalogued it one specimen at a time.
public struct BeyondPaintingTheme: WrappedTheme {
    public init() {}

    public let id = "2035-beyond-painting"
    public let year = 2035
    public let name = "Beyond Painting"
    public let tagline = "Your tenth year, past the edge of the canvas"

    /// Deep space, starlight white, the blue of the atmosphere's rim, instrument grey, chart paper and its ink.
    public let palette = WrappedPalette(background: 0x05070D, ink: 0xEAF2FF, accent: 0x7FD1FF, muted: 0x9AA7BA,
                                        paper: 0xF2F4F7, paperInk: 0x0B1220)
    public let typeface = WrappedTypeface.monospaced
    public let lettering = WrappedLettering(width: .standard, headlineWeight: .medium, italicHeadlines: false,
                                            uppercaseHeadlines: false, eyebrowTracking: 3)

    public func coverLine(year: Int) -> String { "Your \(year), seen from orbit." }
    /// The top titles' covers: covers on an orbit, like a star chart.
    public let coverStyle = WrappedCoverStyle.orbit

    public func painting(for page: WrappedPage) -> WrappedPainting {
        switch page {
        case .opening:
            return WrappedPainting(asset: "wrapped-2035-nasa-earthrise", title: "Earthrise",
                                   artist: "NASA / Apollo 8 (William Anders)", year: "1968", focusX: 0.57, focusY: 0.55)
        case .tv:
            return WrappedPainting(asset: "wrapped-2035-nasa-iss-city-lights", title: "Europe at Night from the ISS",
                                   artist: "NASA / ISS Expedition 65 crew", year: "2021", focusX: 0.5, focusY: 0.7)
        case .movies:
            return WrappedPainting(asset: "wrapped-2035-nasa-iss-aurora", title: "Aurora Australis from the ISS",
                                   artist: "NASA / ISS Expedition 44 (Scott Kelly)", year: "2015", focusX: 0.55, focusY: 0.45)
        case .music:
            return WrappedPainting(asset: "wrapped-2035-cellarius-copernican-system",
                                   title: "Scenographia Systematis Copernicani (Harmonia Macrocosmica)",
                                   artist: "Andreas Cellarius", year: "1661", focusX: 0.5, focusY: 0.5)
        case .books:
            return WrappedPainting(asset: "wrapped-2035-merian-metamorphosis",
                                   title: "Metamorphosis insectorum Surinamensium, plate 1",
                                   artist: "Maria Sibylla Merian", year: "1705", focusX: 0.45, focusY: 0.45)
        case .games:
            return WrappedPainting(asset: "wrapped-2035-nasa-apollo-11-launch", title: "Apollo 11 Launch",
                                   artist: "NASA", year: "1969", focusX: 0.47, focusY: 0.5)
        case .busiestMonth:
            return WrappedPainting(asset: "wrapped-2035-redoute-kamtschatka-rose", title: "Rosa Kamtschatica (Les Roses)",
                                   artist: "Pierre-Joseph Redouté", year: "1817", focusX: 0.55, focusY: 0.3)
        case .lifeAdmin:
            return WrappedPainting(asset: "wrapped-2035-haeckel-diatomea", title: "Diatomea (Kunstformen der Natur, plate 84)",
                                   artist: "Ernst Haeckel", year: "1904", focusX: 0.5, focusY: 0.45)
        case .words:
            return WrappedPainting(asset: "wrapped-2035-ortelius-typus-orbis", title: "Typus Orbis Terrarum",
                                   artist: "Abraham Ortelius", year: "1570", focusX: 0.5, focusY: 0.55)
        case .world:
            return WrappedPainting(asset: "wrapped-2035-blaeu-world-map", title: "Nova et Accuratissima Totius Terrarum Orbis Tabula",
                                   artist: "Joan Blaeu", year: "1664", focusX: 0.73, focusY: 0.5)
        case .photos:
            return WrappedPainting(asset: "wrapped-2035-nasa-aldrin-moon", title: "A Man on the Moon (AS11-40-5903)",
                                   artist: "NASA / Apollo 11 (Neil Armstrong)", year: "1969", focusX: 0.51, focusY: 0.3)
        case .closing:
            return WrappedPainting(asset: "wrapped-2035-nasa-blue-marble", title: "The Blue Marble",
                                   artist: "NASA / Apollo 17 crew", year: "1972", focusX: 0.5, focusY: 0.5)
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
            detail = "\(F.duration(stories)) of stories and \(F.duration(music)) of music. After nine painted years, a step past the frame: this is the year as Apollo 8 saw home, rising over the edge."
        } else if stories + music >= 60 {
            detail = "\(F.duration(stories + music)) of it, seen the way Apollo 8 saw home: all at once, rising over the horizon."
        } else {
            detail = "A first look over the lunar horizon. Here is how the year rises."
        }
        return WrappedLine(eyebrow: "nowfrog Wrapped", headline: "Your \(y.year), seen from orbit.", detail: detail)
    }

    private func tv(_ y: WrappedYear) -> WrappedLine {
        guard let tv = y.tv else { return empty(.tv) }
        let top = tv.top
        let detail: String
        if tv.minutes >= 100 * 60 {
            detail = "\(F.duration(tv.minutes)) on the night side, every window lit. \(top.map { "\($0.name) glowed brightest, for \(F.plural($0.count, "episode"))." } ?? "")"
        } else if tv.episodes >= 20 {
            detail = WrappedVariant.pick([
                "Night side, lights on: \(F.plural(tv.shows, "show")), \(F.duration(tv.minutes)).",
                "Orbit after orbit, the screens stayed lit — \(F.plural(tv.shows, "show")) across \(F.duration(tv.minutes)).",
            ], year: y.year, page: .tv) + (top.map { " \($0.name) was the brightest city on the map (\(F.plural($0.count, "episode")))." } ?? "")
        } else if tv.shows == 1, let top {
            detail = "One show, a few passes over the night side: all of it \(top.name)."
        } else {
            detail = "A few quiet passes over the night side\(top.map { ": \($0.name) was the light you looked for." } ?? ".")"
        }
        return WrappedLine(eyebrow: "TV Shows", headline: F.plural(tv.episodes, "episode"), detail: detail.trimmingCharacters(in: .whitespaces))
    }

    private func movies(_ y: WrappedYear) -> WrappedLine {
        guard let m = y.movies else { return empty(.movies) }
        var first: String
        if m.films >= 50 {
            first = "\(F.duration(m.minutes)) of light shows — enough to make the aurora jealous."
        } else if m.films >= 12 {
            first = "\(F.duration(m.minutes)) of curtains of light, rippling across the dark."
        } else {
            first = "\(F.duration(m.minutes)) in the dark, waiting for the sky to put on a show."
        }
        if let d = m.topDirector {
            first += " \(d.name) lit up the sky \(F.plural(d.count, "time"))."
        } else if let g = m.topGenre {
            first += " Mostly \(g.name.lowercased())."
        }
        if let fav = m.favourite { first += " Brightest of all: \(fav)." }
        return WrappedLine(eyebrow: "Movies", headline: F.plural(m.films, "film"), detail: first)
    }

    private func music(_ y: WrappedYear) -> WrappedLine {
        guard let m = y.music else { return empty(.music) }
        let headline = m.minutes >= 59.5 ? "\(F.plural(F.hours(m.minutes), "hour")) of music" : "\(F.duration(m.minutes)) of music"
        var detail: String
        if let t = m.topTrack, let a = m.topArtist, t.detail?.lowercased() == a.name.lowercased() {
            detail = "\(a.name) kept the planets turning — \(t.name) alone, \(F.plural(t.count, "play"))."
        } else if let t = m.topTrack {
            detail = "\(t.name)\(t.detail.map { " by \($0)" } ?? "") came round \(F.plural(t.count, "time")), regular as an orbit."
            if let a = m.topArtist { detail += " \(a.name) was the brightest planet on the chart." }
        } else {
            detail = "The harmony of the spheres, on repeat."
        }
        if m.artists >= 50 { detail += " \(F.number(m.artists)) artists in the constellation." }
        return WrappedLine(eyebrow: "Music", headline: headline, detail: detail)
    }

    private func books(_ y: WrappedYear) -> WrappedLine {
        guard let b = y.books else { return empty(.books) }
        var detail: String
        if b.pages >= 5000 {
            detail = "\(F.plural(b.pages, "page")) — a naturalist's whole expedition, logged and bound."
        } else if b.finished >= 6 {
            detail = "\(F.plural(b.pages, "page")), each one a specimen, pinned and labelled."
        } else if b.finished == 1 {
            detail = "One book, studied the way Merian studied a caterpillar: from egg to wing\(b.longest.map { ": \($0.name)" } ?? "")."
        } else {
            detail = "\(F.plural(b.pages, "page")), read slowly, with a magnifying glass."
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
            detail = "Liftoff, again and again: \(F.plural(g.sessions, "session")) and no shortage of thrust."
        } else if g.minutes >= 600 {
            detail = "\(F.plural(g.sessions, "session")), each one a clean launch off the pad."
        } else {
            detail = "A short hop off the pad: \(F.plural(g.sessions, "session")), no hurry."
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
            detail = "Full bloom: \(F.duration(m.minutes)) of watching, listening and playing — \(Int((share * 100).rounded()))% of the year in one month."
        } else {
            detail = WrappedVariant.pick([
                "Redouté catalogued every rose he could find. Your finest specimen was \(name): \(F.duration(m.minutes)).",
                "Of twelve months pressed in the herbarium, \(name) flowered the most: \(F.duration(m.minutes)).",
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
            headline = "All catalogued"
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
            ? "Sorted and labelled, like Haeckel's diatoms: a year of small things in perfect order."
            : "Sorted and labelled, like Haeckel's diatoms: " + facts.joined(separator: "; ") + "."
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
            ? "Notes in the margins of the map: " + parts.map(\.text).joined(separator: ", ") + "."
            : "Notes in the margins of the map, the way Ortelius framed his world with Cicero."
        return WrappedLine(eyebrow: "Words", headline: best.text, detail: detail)
    }

    private func world(_ y: WrappedYear) -> WrappedLine {
        guard let w = y.world else { return empty(.world) }
        let posts = "\(F.plural(w.postsPublished, "post")) published"
        let sold = "\(F.plural(w.itemsSold, "item")) sold"
        if w.postsPublished > 0 && w.itemsSold > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts,
                               detail: "Charted across both hemispheres: your words went out \(F.plural(w.postsPublished, "time")), and \(sold) found a new home.")
        }
        if w.postsPublished > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts, detail: "New coastlines on the map, one post at a time.")
        }
        return WrappedLine(eyebrow: "Out in the world", headline: sold, detail: "Things you loved once, shipped off to new ports and new hands.")
    }

    private func photos(_ y: WrappedYear) -> WrappedLine {
        guard let p = y.photos else { return empty(.photos) }
        let headline = p.photos > 0 ? F.plural(p.photos, "photo") : F.plural(p.videos, "video")
        var detail = WrappedVariant.pick([
            "You stopped \(F.number(p.items)) times to keep a moment. Look closely: you're in every one, like Armstrong in Aldrin's visor.",
            "\(F.number(p.items)) moments kept, like film magazines carried home from the Moon.",
        ], year: y.year, page: .photos)
        if p.photos > 0, p.videos > 0 {
            detail += " \(F.plural(p.videos, "video")) among them\(p.videoMinutes >= 1 ? ", \(F.duration(p.videoMinutes)) of footage" : "")."
        }
        if let m = p.busiestMonth, p.busiestMonthCount > 0 { detail += " \(F.month(m)) used the most film: \(F.number(p.busiestMonthCount))." }
        if p.places > 1 { detail += " Logged from \(F.plural(p.places, "place"))." }
        return WrappedLine(eyebrow: "Your year in pictures", headline: headline, detail: detail)
    }

    private func closing(_ y: WrappedYear) -> WrappedLine {
        WrappedLine(eyebrow: "That was \(y.year)", headline: "A whole year, once around the Sun.",
                    detail: "Thank you for spending it here. Ten years of Wrapped, and the view keeps getting better — see you on the next orbit.")
    }

    private func empty(_ page: WrappedPage) -> WrappedLine {
        WrappedLine(eyebrow: page.title, headline: page.title, detail: "")
    }
}
