import Foundation

/// nowfrog Wrapped 2028: Ukiyo-e. Every page is paired with a public-domain woodblock print by Hokusai or Hiroshige
/// (sources and licenses in docs/wrapped/CREDITS.md); the words borrow the floating world: waves and Mount Fuji, rain on
/// the bridges, the stations of the Tōkaidō road, the theatre street at night and the turning seasons.
public struct UkiyoeTheme: WrappedTheme {
    public init() {}

    public let id = "2028-ukiyo-e"
    public let year = 2028
    public let name = "Ukiyo-e"
    public let tagline = "Your year as a print of the floating world"

    /// Prussian-blue night, paper white, vermilion seal, the haze over the river, the print's own paper.
    public let palette = WrappedPalette(background: 0x0F2340, ink: 0xF6F0E1, accent: 0xE0533A, muted: 0xA9B6C6,
                                        paper: 0xF3EBD8, paperInk: 0x14213D)
    public let typeface = WrappedTypeface.serif
    /// Upright and quiet, like the title cartouche on a print.
    public let lettering = WrappedLettering(width: .standard, headlineWeight: .medium, italicHeadlines: false,
                                            uppercaseHeadlines: false, eyebrowTracking: 4)

    public func coverLine(year: Int) -> String { "Your \(year), in the floating world." }
    /// The top titles' covers: tall prints side by side, a series of views, with a red seal.
    public let coverStyle = WrappedCoverStyle.printSeries

    public func painting(for page: WrappedPage) -> WrappedPainting {
        switch page {
        case .opening:
            return WrappedPainting(asset: "wrapped-2028-hokusai-great-wave", title: "Under the Wave off Kanagawa (The Great Wave)",
                                   artist: "Katsushika Hokusai", year: "c. 1830–32", focusX: 0.42, focusY: 0.5)
        case .tv:
            return WrappedPainting(asset: "wrapped-2028-hiroshige-sudden-shower", title: "Sudden Shower over Shin-Ōhashi Bridge and Atake",
                                   artist: "Utagawa Hiroshige", year: "1857", focusX: 0.5, focusY: 0.6)
        case .movies:
            return WrappedPainting(asset: "wrapped-2028-hiroshige-fireworks-ryogoku", title: "Fireworks at Ryōgoku",
                                   artist: "Utagawa Hiroshige", year: "1858", focusX: 0.45, focusY: 0.45)
        case .music:
            return WrappedPainting(asset: "wrapped-2028-hiroshige-saruwaka-night", title: "Night View of Saruwaka-machi",
                                   artist: "Utagawa Hiroshige", year: "1856", focusX: 0.5, focusY: 0.6)
        case .books:
            return WrappedPainting(asset: "wrapped-2028-hokusai-poem-narihira", title: "Poem by Ariwara no Narihira",
                                   artist: "Katsushika Hokusai", year: "1839", focusX: 0.45, focusY: 0.45)
        case .games:
            return WrappedPainting(asset: "wrapped-2028-hiroshige-kasumigaseki", title: "Kasumigaseki",
                                   artist: "Utagawa Hiroshige", year: "1857", focusX: 0.5, focusY: 0.5)
        case .busiestMonth:
            return WrappedPainting(asset: "wrapped-2028-hiroshige-kanbara-snow", title: "Evening Snow at Kanbara",
                                   artist: "Utagawa Hiroshige", year: "c. 1833", focusX: 0.55, focusY: 0.55)
        case .lifeAdmin:
            return WrappedPainting(asset: "wrapped-2028-hokusai-totomi-mountains", title: "In the Mountains of Tōtōmi Province",
                                   artist: "Katsushika Hokusai", year: "c. 1830–32", focusX: 0.5, focusY: 0.45)
        case .words:
            return WrappedPainting(asset: "wrapped-2028-hokusai-ejiri", title: "Ejiri in Suruga Province",
                                   artist: "Katsushika Hokusai", year: "c. 1830–32", focusX: 0.55, focusY: 0.55)
        case .world:
            return WrappedPainting(asset: "wrapped-2028-hiroshige-nihonbashi", title: "Nihonbashi: Morning View",
                                   artist: "Utagawa Hiroshige", year: "c. 1833", focusX: 0.5, focusY: 0.5)
        case .photos:
            return WrappedPainting(asset: "wrapped-2028-hiroshige-asakusa-cat", title: "Asakusa Ricefields and Torinomachi Festival",
                                   artist: "Utagawa Hiroshige", year: "1857", focusX: 0.42, focusY: 0.55)
        case .closing:
            return WrappedPainting(asset: "wrapped-2028-hokusai-red-fuji", title: "South Wind, Clear Sky (Red Fuji)",
                                   artist: "Katsushika Hokusai", year: "c. 1830–32", focusX: 0.7, focusY: 0.45)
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
            detail = "\(F.duration(stories)) of stories and \(F.duration(music)) of music: one long wave, carved and printed in a single year."
        } else if stories + music >= 60 {
            detail = "\(F.duration(stories + music)) of it, rising like Hokusai's wave, with Fuji small and steady behind."
        } else {
            detail = "A first block cut, a first colour pressed. Here is the print."
        }
        return WrappedLine(eyebrow: "nowfrog Wrapped", headline: "Your \(y.year), in the floating world.", detail: detail)
    }

    private func tv(_ y: WrappedYear) -> WrappedLine {
        guard let tv = y.tv else { return empty(.tv) }
        let top = tv.top
        let detail: String
        if tv.minutes >= 100 * 60 {
            detail = "\(F.duration(tv.minutes)) under the eaves while the rain swept the bridge. \(top.map { "\($0.name) kept you company for \(F.plural($0.count, "episode"))." } ?? "")"
        } else if tv.episodes >= 20 {
            detail = WrappedVariant.pick([
                "Rain on the river, a lamp lit indoors: \(F.plural(tv.shows, "show")), \(F.duration(tv.minutes)).",
                "Sudden showers, long evenings: \(F.plural(tv.shows, "show")) across \(F.duration(tv.minutes)).",
                "Like travellers caught on the bridge, you stayed for one more: \(F.plural(tv.shows, "show")), \(F.duration(tv.minutes)).",
            ], year: y.year, page: .tv) + (top.map { " \($0.name) most of all (\(F.plural($0.count, "episode")))." } ?? "")
        } else if tv.shows == 1, let top {
            detail = "One show, one quiet shower: all of it \(top.name)."
        } else {
            detail = "A few rainy evenings, well spent\(top.map { ": \($0.name) was the one you returned to." } ?? ".")"
        }
        return WrappedLine(eyebrow: "TV Shows", headline: F.plural(tv.episodes, "episode"), detail: detail.trimmingCharacters(in: .whitespaces))
    }

    private func movies(_ y: WrappedYear) -> WrappedLine {
        guard let m = y.movies else { return empty(.movies) }
        var first: String
        if m.films >= 50 {
            first = "A whole summer of fireworks over Ryōgoku: \(F.duration(m.minutes)) watched from the boats."
        } else if m.films >= 12 {
            first = "\(F.duration(m.minutes)) of pictures, bright as rockets over the river."
        } else {
            first = "\(F.duration(m.minutes)) of moving pictures, each one a single firework in the dark."
        }
        if let d = m.topDirector {
            first += " \(d.name) lit the sky \(F.plural(d.count, "time"))."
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
            detail = "\(a.name) played every night on the theatre street — \(t.name) alone, \(F.plural(t.count, "play"))."
        } else if let t = m.topTrack {
            detail = "\(t.name)\(t.detail.map { " by \($0)" } ?? "") drifted out of the teahouses \(F.plural(t.count, "time"))."
            if let a = m.topArtist { detail += " \(a.name) drew the biggest crowd." }
        } else {
            detail = "Music from the theatres, all year long, under a full moon."
        }
        if m.artists >= 50 { detail += " \(F.number(m.artists)) artists on the bill." }
        return WrappedLine(eyebrow: "Music", headline: headline, detail: detail)
    }

    private func books(_ y: WrappedYear) -> WrappedLine {
        guard let b = y.books else { return empty(.books) }
        var detail: String
        if b.pages >= 5000 {
            detail = "\(F.plural(b.pages, "page")): a hundred poets' worth, and then some."
        } else if b.finished >= 6 {
            detail = "\(F.plural(b.pages, "page")), read like an anthology, one poem at a time."
        } else if b.finished == 1 {
            detail = "One book, read to its last line\(b.longest.map { ": \($0.name)" } ?? "")."
        } else {
            detail = "\(F.plural(b.pages, "page")), read slowly, like a poem on a falling leaf."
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
            detail = "\(F.plural(g.sessions, "session")): kites on long strings, flown from New Year to the last snow."
        } else if g.minutes >= 600 {
            detail = "\(F.plural(g.sessions, "session")), each one a kite let out a little higher."
        } else {
            detail = "A short afternoon of kites: \(F.plural(g.sessions, "session")), no hurry."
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
            detail = "Your deepest snowfall: \(F.duration(m.minutes)) of watching, listening and playing — \(Int((share * 100).rounded()))% of the year in one month."
        } else {
            detail = WrappedVariant.pick([
                "Snow fell thickest at Kanbara; your year fell thickest in \(name): \(F.duration(m.minutes)).",
                "One season outshone the rest. \(name) held \(F.duration(m.minutes)) of watching, listening and playing.",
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
            ? "Like the sawyers in the Tōtōmi hills: steady work, one stroke after another."
            : "Saw, beam, sawdust, again: " + facts.joined(separator: "; ") + "."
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
            ? "Papers on the wind at Ejiri: " + parts.map(\.text).joined(separator: ", ") + "."
            : "Papers on the wind at Ejiri, every one of them caught and kept."
        return WrappedLine(eyebrow: "Words", headline: best.text, detail: detail)
    }

    private func world(_ y: WrappedYear) -> WrappedLine {
        guard let w = y.world else { return empty(.world) }
        let posts = "\(F.plural(w.postsPublished, "post")) published"
        let sold = "\(F.plural(w.itemsSold, "item")) sold"
        if w.postsPublished > 0 && w.itemsSold > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts,
                               detail: "From Nihonbashi down the Tōkaidō: your words set out \(F.plural(w.postsPublished, "time")), and \(sold) found new homes along the road.")
        }
        if w.postsPublished > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts, detail: "From Nihonbashi down the Tōkaidō: every one of them set out at dawn.")
        }
        return WrappedLine(eyebrow: "Out in the world", headline: sold, detail: "Things you loved once, carried down the road to new homes — fifty-three stations and beyond.")
    }

    private func photos(_ y: WrappedYear) -> WrappedLine {
        guard let p = y.photos else { return empty(.photos) }
        let headline = p.photos > 0 ? F.plural(p.photos, "photo") : F.plural(p.videos, "video")
        var detail = "Like the cat at the window, you stopped \(F.plural(p.items, "time")) to keep a moment."
        if p.videos > 0 {
            detail += p.videoMinutes >= 1
                ? " \(F.plural(p.videos, "video")), \(F.duration(p.videoMinutes)) of moving views."
                : " \(F.plural(p.videos, "video")) among them, views that moved."
        }
        if let m = p.busiestMonth, p.busiestMonthCount > 0 {
            detail += " \(F.month(m)) was the fullest window: \(F.number(p.busiestMonthCount))."
        }
        if p.places > 0 { detail += " \(F.plural(p.places, "place")) seen along the way." }
        return WrappedLine(eyebrow: "Your year in pictures", headline: headline, detail: detail)
    }

    private func closing(_ y: WrappedYear) -> WrappedLine {
        WrappedLine(eyebrow: "That was \(y.year)", headline: "A whole year, and Fuji still there.",
                    detail: "Thank you for travelling with us. The next view is already being carved.")
    }

    private func empty(_ page: WrappedPage) -> WrappedLine {
        WrappedLine(eyebrow: page.title, headline: page.title, detail: "")
    }
}
