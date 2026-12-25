import Foundation

/// nowfrog Wrapped 2027: Futurism. Every page is paired with a public-domain Futurist work by Boccioni, Russolo,
/// Sant'Elia, Marinetti and their Russian friends Popova and Rozanova (sources and licenses in docs/wrapped/CREDITS.md);
/// the words borrow the movement's world: speed, machines, the electric city, noise music and manifestos.
public struct FuturismTheme: WrappedTheme {
    public init() {}

    public let id = "2027-futurism"
    public let year = 2027
    public let name = "Futurism"
    public let tagline = "Your year in speed, noise and light"

    /// Night-time asphalt, white headlights, Futurist red, smoke grey, a manifesto's paper.
    public let palette = WrappedPalette(background: 0x101010, ink: 0xFFFFFF, accent: 0xE8412C, muted: 0xB5B5B5,
                                        paper: 0xF1EEE6, paperInk: 0x121212)
    public let typeface = WrappedTypeface.standard
    /// Heavy, slanted, condensed capitals: a manifesto shouted from a poster.
    public let lettering = WrappedLettering(width: .condensed, headlineWeight: .heavy, italicHeadlines: true,
                                            uppercaseHeadlines: true, eyebrowTracking: 3)

    public func coverLine(year: Int) -> String { "Your \(year), at full speed." }
    /// The top titles' covers: covers streaming along diagonals, lines of force behind them.
    public let coverStyle = WrappedCoverStyle.diagonalFlow

    public func painting(for page: WrappedPage) -> WrappedPainting {
        switch page {
        case .opening:
            return WrappedPainting(asset: "wrapped-2027-boccioni-city-rises", title: "The City Rises",
                                   artist: "Umberto Boccioni", year: "1910", focusX: 0.45, focusY: 0.5)
        case .tv:
            return WrappedPainting(asset: "wrapped-2027-rozanova-room", title: "Room",
                                   artist: "Olga Rozanova", year: "1915", focusX: 0.45, focusY: 0.5)
        case .movies:
            return WrappedPainting(asset: "wrapped-2027-boccioni-laugh", title: "The Laugh",
                                   artist: "Umberto Boccioni", year: "1911", focusX: 0.28, focusY: 0.35)
        case .music:
            return WrappedPainting(asset: "wrapped-2027-russolo-music", title: "Music",
                                   artist: "Luigi Russolo", year: "1911–12", focusX: 0.5, focusY: 0.55)
        case .books:
            return WrappedPainting(asset: "wrapped-2027-popova-philosopher", title: "Portrait of a Philosopher",
                                   artist: "Lyubov Popova", year: "1915", focusX: 0.48, focusY: 0.4)
        case .games:
            return WrappedPainting(asset: "wrapped-2027-boccioni-cyclist", title: "Dynamism of a Cyclist",
                                   artist: "Umberto Boccioni", year: "1913", focusX: 0.45, focusY: 0.45)
        case .busiestMonth:
            return WrappedPainting(asset: "wrapped-2027-russolo-solidity-fog", title: "Solidity of Fog",
                                   artist: "Luigi Russolo", year: "1912", focusX: 0.45, focusY: 0.5)
        case .lifeAdmin:
            return WrappedPainting(asset: "wrapped-2027-boccioni-street-pavers", title: "The Street Pavers",
                                   artist: "Umberto Boccioni", year: "1914", focusX: 0.58, focusY: 0.5)
        case .words:
            return WrappedPainting(asset: "wrapped-2027-marinetti-tumultuous-assembly",
                                   title: "A Tumultuous Assembly (Numerical Sensibility)",
                                   artist: "Filippo Tommaso Marinetti", year: "1919", focusX: 0.42, focusY: 0.5)
        case .world:
            return WrappedPainting(asset: "wrapped-2027-santelia-station", title: "Station for Airplanes and Trains (La Città Nuova)",
                                   artist: "Antonio Sant'Elia", year: "1914", focusX: 0.5, focusY: 0.5)
        case .photos:
            return WrappedPainting(asset: "wrapped-2027-boccioni-street-enters-house", title: "The Street Enters the House",
                                   artist: "Umberto Boccioni", year: "1911", focusX: 0.58, focusY: 0.55)
        case .closing:
            return WrappedPainting(asset: "wrapped-2027-boccioni-farewells", title: "States of Mind I: The Farewells",
                                   artist: "Umberto Boccioni", year: "1911", focusX: 0.55, focusY: 0.45)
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
            detail = "\(F.duration(stories)) of stories and \(F.duration(music)) of music, all moving at once — the way Boccioni painted a city rising."
        } else if stories + music >= 60 {
            detail = "\(F.duration(stories + music)) of it, in one great forward rush, like Boccioni's city rising."
        } else {
            detail = "A first spark, an engine turning over. Here is where it took you."
        }
        return WrappedLine(eyebrow: "nowfrog Wrapped", headline: "Your \(y.year), at full speed.", detail: detail)
    }

    private func tv(_ y: WrappedYear) -> WrappedLine {
        guard let tv = y.tv else { return empty(.tv) }
        let top = tv.top
        let detail: String
        if tv.minutes >= 100 * 60 {
            detail = "\(F.duration(tv.minutes)) with the curtains drawn while the city roared outside. \(top.map { "\($0.name) set the pace with \(F.plural($0.count, "episode"))." } ?? "")"
        } else if tv.episodes >= 20 {
            detail = WrappedVariant.pick([
                "The city rushed past the window and you pressed play — \(F.plural(tv.shows, "show")), \(F.duration(tv.minutes)).",
                "Curtains up, engines on: \(F.plural(tv.shows, "show")) across \(F.duration(tv.minutes)).",
                "Episode after episode, like carriages on a fast train: \(F.plural(tv.shows, "show")), \(F.duration(tv.minutes)).",
            ], year: y.year, page: .tv) + (top.map { " \($0.name) most of all (\(F.plural($0.count, "episode")))." } ?? "")
        } else if tv.shows == 1, let top {
            detail = "One show, one lit window in the night: all of it \(top.name)."
        } else {
            detail = "A few evenings behind the curtain\(top.map { ": \($0.name) was the one you came back to." } ?? ".")"
        }
        return WrappedLine(eyebrow: "TV Shows", headline: F.plural(tv.episodes, "episode"), detail: detail.trimmingCharacters(in: .whitespaces))
    }

    private func movies(_ y: WrappedYear) -> WrappedLine {
        guard let m = y.movies else { return empty(.movies) }
        var first: String
        if m.films >= 50 {
            first = "A season ticket to the electric night: \(F.duration(m.minutes)) in the dark."
        } else if m.films >= 12 {
            first = "Lights down, laughter up: \(F.duration(m.minutes)) of pictures."
        } else {
            first = "\(F.duration(m.minutes)) of moving pictures, the newest machine of them all."
        }
        if let d = m.topDirector {
            first += " \(d.name) took the stage \(F.plural(d.count, "time"))."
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
            detail = "\(a.name) turned the noise into music — \(t.name) alone, \(F.plural(t.count, "play"))."
        } else if let t = m.topTrack {
            detail = "You played \(t.name)\(t.detail.map { " by \($0)" } ?? "") \(F.plural(t.count, "time")), loud as Russolo's noise machines."
            if let a = m.topArtist { detail += " \(a.name) was the loudest voice in the room." }
        } else {
            detail = "Russolo wanted the whole city to sing. You kept it playing all year."
        }
        if m.artists >= 50 { detail += " \(F.number(m.artists)) artists joined the orchestra." }
        return WrappedLine(eyebrow: "Music", headline: headline, detail: detail)
    }

    private func books(_ y: WrappedYear) -> WrappedLine {
        guard let b = y.books else { return empty(.books) }
        var detail: String
        if b.pages >= 5000 {
            detail = "\(F.plural(b.pages, "page")) — a whole library, read at full throttle."
        } else if b.finished >= 6 {
            detail = "\(F.plural(b.pages, "page")), each book read like a manifesto: in one breath."
        } else if b.finished == 1 {
            detail = "One book, read right to the last page\(b.longest.map { ": \($0.name)" } ?? "")."
        } else {
            detail = "\(F.plural(b.pages, "page")) — even a Futurist slows down for a good sentence."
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
            detail = "Head down, pedals spinning: \(F.plural(g.sessions, "session")) of speed, then more speed."
        } else if g.minutes >= 600 {
            detail = "\(F.plural(g.sessions, "session")), each one a sprint to the line."
        } else {
            detail = "A quick ride round the block: \(F.plural(g.sessions, "session")), no need to race."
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
            detail = "Your densest stretch: \(F.duration(m.minutes)) of watching, listening and playing — \(Int((share * 100).rounded()))% of the year in one month."
        } else {
            detail = WrappedVariant.pick([
                "Russolo painted fog thick enough to lean on. \(name) was yours: \(F.duration(m.minutes)) of watching, listening and playing.",
                "The year ran fastest in \(name): \(F.duration(m.minutes)), lamps blazing through the fog.",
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
            headline = "Life, in motion"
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
            ? "The street never stopped working, and neither did you: one stone, then the next."
            : "Stone by stone, the street got built: " + facts.joined(separator: "; ") + "."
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
            ? "Words in freedom: " + parts.map(\.text).joined(separator: ", ") + "."
            : "Words in freedom, let loose across the page the way Marinetti liked them."
        return WrappedLine(eyebrow: "Words", headline: best.text, detail: detail)
    }

    private func world(_ y: WrappedYear) -> WrappedLine {
        guard let w = y.world else { return empty(.world) }
        let posts = "\(F.plural(w.postsPublished, "post")) published"
        let sold = "\(F.plural(w.itemsSold, "item")) sold"
        if w.postsPublished > 0 && w.itemsSold > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts,
                               detail: "All platforms open: your words left the station \(F.plural(w.postsPublished, "time")), and \(sold) caught the next train out.")
        }
        if w.postsPublished > 0 {
            return WrappedLine(eyebrow: "Out in the world", headline: posts, detail: "All platforms open: every one of them left right on time.")
        }
        return WrappedLine(eyebrow: "Out in the world", headline: sold, detail: "Things you loved once, now on their way to new homes — first class.")
    }

    private func photos(_ y: WrappedYear) -> WrappedLine {
        guard let p = y.photos else { return empty(.photos) }
        let headline = p.photos > 0 ? F.plural(p.photos, "photo") : F.plural(p.videos, "video")
        var detail = "You leaned out of the window \(F.plural(p.items, "time")) to catch a moment rushing by."
        if p.videos > 0 {
            detail += p.videoMinutes >= 1
                ? " \(F.plural(p.videos, "video")), \(F.duration(p.videoMinutes)) of pure motion."
                : " \(F.plural(p.videos, "video")) of pure motion."
        }
        if let m = p.busiestMonth, p.busiestMonthCount > 0 {
            detail += " \(F.month(m)) was the busiest street: \(F.number(p.busiestMonthCount)) of them."
        }
        if p.places > 0 { detail += " Caught in \(F.plural(p.places, "place"))." }
        return WrappedLine(eyebrow: "Your year in pictures", headline: headline, detail: detail)
    }

    private func closing(_ y: WrappedYear) -> WrappedLine {
        WrappedLine(eyebrow: "That was \(y.year)", headline: "The train pulls out. What a ride.",
                    detail: "Thank you for riding with us. Next year leaves from the same platform.")
    }

    private func empty(_ page: WrappedPage) -> WrappedLine {
        WrappedLine(eyebrow: page.title, headline: page.title, detail: "")
    }
}
