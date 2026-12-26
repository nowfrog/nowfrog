import Foundation
import NowfrogCore
import SwiftUI
import UIKit

/// The widgets of the "covers vanish" report (Terminal theme): the small Play widget (a game, PC), the large backlog
/// wheel (films and games) and the Playlists widget with a letter-spaced name. Made-up pictures only: each "cover" is
/// colour bands with the title's initial, so a sheet shows at a glance whether a picture or a title tile was drawn.
@MainActor
enum ArtPreviewData {
    static let gameNames = ["gta3.jpg", "splinter.jpg", "tomodachi.jpg"]
    static let movieNames = ["iwojima.jpg", "beckham.jpg", "belle.jpg"]

    /// The pictures by file name.
    static func images() -> [String: UIImage] {
        let specs: [(String, [UInt32], String)] = [
            ("gta3.jpg", [0x1B1B1B, 0xF2A900, 0x7A1F1F], "G"),
            ("iwojima.jpg", [0x3B3A36, 0x8C7853, 0xD9CBA3], "L"),
            ("splinter.jpg", [0x0B1F0E, 0x2E7D32, 0xA5D6A7], "S"),
            ("beckham.jpg", [0xFFB703, 0xFB8500, 0x219EBC], "B"),
            ("tomodachi.jpg", [0xFFFFFF, 0xFFD6E0, 0x7BDFF2], "T"),
            ("belle.jpg", [0x5E0B15, 0x90323D, 0xD9CAB3], "B"),
            ("rockstar.jpg", [0x111111, 0xE63946, 0xF1FAEE], "R"),
        ]
        var out: [String: UIImage] = [:]
        for (name, colors, letter) in specs {
            let size = CGSize(width: 360, height: name == "rockstar.jpg" ? 360 : 540)
            out[name] = UIGraphicsImageRenderer(size: size).image { ctx in
                let band = size.height / CGFloat(colors.count)
                for (i, c) in colors.enumerated() {
                    UIColor(Color(hex: c)).setFill()
                    ctx.fill(CGRect(x: 0, y: CGFloat(i) * band, width: size.width, height: band + 1))
                }
                let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 180, weight: .black),
                                                            .foregroundColor: UIColor.white.withAlphaComponent(0.85)]
                let text = NSAttributedString(string: letter, attributes: attrs)
                let s = text.size()
                text.draw(at: CGPoint(x: (size.width - s.width) / 2, y: (size.height - s.height) / 2))
            }
        }
        return out
    }

    /// Today's snapshot with one game being played (the Play widget).
    static func today() -> TodayEntry {
        var s = PreviewData.snapshot()
        // the game is the hero (the small Today widget shows it as the Play widget does)
        s.tv = []
        s.movie = nil
        s.books = []
        s.games = [WidgetItem(id: "gta3", kind: .game, title: "Grand Theft Auto III", subtitle: "PC", image: "gta3.jpg",
                              link: "nowfrog://open/games/gta3")]
        let now = PreviewData.now
        return TodayEntry(date: now, moment: WidgetMoment(s, at: now, calendar: .autoupdatingCurrent), hasData: true)
    }

    /// The backlog wheel landing on a film, four more waiting.
    static func wheel() -> NewEntry {
        var e = PreviewData.new()
        var s = e.sidecar
        s.backlog = [
            WidgetItem(id: "1", kind: .movie, title: "Letters from Iwo Jima", subtitle: "2006", image: "iwojima.jpg",
                       link: "nowfrog://open/movies/1"),
            WidgetItem(id: "sc", kind: .game, title: "Tom Clancy's Splinter Cell", subtitle: "PC", image: "splinter.jpg",
                       link: "nowfrog://open/games/sc"),
            WidgetItem(id: "2", kind: .movie, title: "Bend It Like Beckham", subtitle: "2002", image: "beckham.jpg",
                       link: "nowfrog://open/movies/2"),
            WidgetItem(id: "tl", kind: .game, title: "Tomodachi Life", subtitle: "Nintendo 3DS", image: "tomodachi.jpg",
                       link: "nowfrog://open/games/tl"),
            WidgetItem(id: "3", kind: .movie, title: "Belle de jour", subtitle: "1967", image: "belle.jpg",
                       link: "nowfrog://open/movies/3"),
        ]
        // a seed that lands on the first item (Letters from Iwo Jima)
        let seed = (UInt64(0)..<10_000).first { BacklogWheel.pick(count: s.backlog.count, seed: $0) == 0 } ?? 0
        e = NewEntry(date: e.date, moment: e.moment, sidecar: s, hasData: true, theme: e.theme, wheelSeed: seed)
        return e
    }

    /// The Playlists widget with "R O C K S T A R" (a name written with a space between its letters) first.
    static func playlists() -> MusicEntry {
        var e = MusicPreviewData.entry()
        var s = e.sidecar
        if var shelf = s.musicShelf {
            let rockstar = WidgetMusicCollection(id: WidgetMusicSource.playlist(4).token, kind: .playlist, title: "R O C K S T A R",
                                                 subtitle: "4 songs", image: "rockstar.jpg", plays: 99,
                                                 lastPlayed: PreviewData.now, link: WidgetMusicSource.playlist(4).link)
            shelf.playlists = [rockstar] + shelf.playlists.filter { $0.id != rockstar.id }
            s.musicShelf = shelf
        }
        e = MusicEntry(date: e.date, sidecar: s, hasData: true, quick: e.quick)
        return e
    }
}
