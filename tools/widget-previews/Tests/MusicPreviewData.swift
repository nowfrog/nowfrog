import Foundation
import NowfrogCore

/// Made-up content for the music widgets' previews, deliberately long (Italian and English names), with the made-up
/// pictures of `PreviewData`. No real listening data.
@MainActor
enum MusicPreviewData {
    static func entry() -> MusicEntry {
        let now = PreviewData.now
        let cal = Calendar.autoupdatingCurrent
        func c(_ source: WidgetMusicSource, _ kind: WidgetMusicCollection.Kind, _ title: String, _ subtitle: String,
               image: String?, plays: Int = 0) -> WidgetMusicCollection {
            WidgetMusicCollection(id: source.token, kind: kind, title: title, subtitle: subtitle, image: image, plays: plays,
                                  lastPlayed: now.addingTimeInterval(Double(-plays) * 3600), link: source.link)
        }
        let playlists = [
            c(.playlist(1), .playlist, "Canzoni per il viaggio in macchina verso la Sicilia", "142 songs", image: "rop.jpg", plays: 40),
            c(.playlist(2), .playlist, "Deep Focus", "18 songs", image: "andor.jpg", plays: 31),
            c(.playlist(3), .playlist, "Sunday Morning Coffee & Slow Jazz", "25 songs", image: "hitch.jpg", plays: 12),
            c(.playlist(4), .playlist, "Running", "31 songs", image: nil, plays: 9),
            c(.playlist(5), .playlist, "Musica classica per studiare", "64 songs", image: "rosa.jpg", plays: 7),
            c(.playlist(6), .playlist, "Everything Everywhere", "12 songs", image: "eeaao.jpg", plays: 5),
            c(.playlist(7), .playlist, "Xenoblade OST", "88 songs", image: "xeno.jpg", plays: 3),
            c(.playlist(8), .playlist, "Zelda Lo-fi", "40 songs", image: "zelda.jpg", plays: 2),
        ]
        let mixes = [c(.weekly, .mix, "Weekly Discoveries", "30 songs", image: "xeno.jpg"),
                     c(.mix("daily:1"), .mix, "Mix 1", "Massive Attack, Portishead and more", image: "andor.jpg"),
                     c(.mix("daily:2"), .mix, "Mix 2", "Queen, David Bowie and more", image: "queen.jpg")]
        var s = WidgetSidecar(generatedAt: now)
        s.musicShelf = WidgetMusicShelf(
            liked: c(.liked, .liked, "Liked Songs", "312 songs", image: "queen.jpg", plays: 20),
            playlists: playlists,
            recents: [c(.album("a"), .album, "A Night at the Opera (2011 Remaster)", "Queen", image: "queen.jpg"),
                      playlists[1], mixes[0], playlists[0]],
            mixes: mixes,
            stats: WidgetMusicStats(day: cal.startOfDay(for: now), weekStart: WidgetMusicStats.weekStart(now, calendar: cal),
                                    todayMinutes: 127, weekMinutes: 1012, topArtist: "Queen, David Bowie & The London Symphony Orchestra"))
        s.nowPlaying = WidgetNowPlaying(title: "Bohemian Rhapsody (Remastered 2011)",
                                        artist: "Queen, David Bowie & The London Symphony Orchestra", image: "queen.jpg",
                                        isPlaying: true, link: "nowfrog://open/music", duration: 354, elapsed: 121, shuffle: true)
        return MusicEntry(date: now, sidecar: s, hasData: true, quick: .lastPlaylist)
    }
}
