import CoreText
import NowfrogCore
import SwiftUI
import UIKit

/// Made-up content for the previews, deliberately long (Italian and English names), with made-up pictures. No real
/// personal data, no money amounts, nothing from the Journal or Photos.
@MainActor
enum PreviewData {
    /// Today at 08:30, so the agenda is full.
    static var now: Date {
        let cal = Calendar.autoupdatingCurrent
        return cal.date(bySettingHour: 8, minute: 30, second: 0, of: Date()) ?? Date()
    }

    static func registerFonts() {
        let bundle = Bundle.widgetResources
        for name in ["PatrickHand-Regular", "VT323-Regular", "PressStart2P-Regular"] {
            if let url = bundle.url(forResource: name, withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }

    // MARK: Pictures

    /// Posters made of colour bands and shapes, a light one among them (the veil under white type must hold).
    static func images() -> [String: UIImage] {
        let specs: [(String, [UInt32], CGSize)] = [
            ("rop.jpg", [0xE9C46A, 0xF4A261, 0xFFF3D6], CGSize(width: 400, height: 600)),
            ("rop-wide.jpg", [0xFFF3D6, 0xE9C46A, 0x2A9D8F], CGSize(width: 800, height: 450)),
            ("andor.jpg", [0x264653, 0x2A9D8F, 0xE76F51], CGSize(width: 400, height: 600)),
            ("eeaao.jpg", [0xFF66C4, 0xFFD166, 0x06D6A0], CGSize(width: 400, height: 600)),
            ("hitch.jpg", [0xFFFFFF, 0xFFE066, 0x4D96FF], CGSize(width: 400, height: 600)),
            ("rosa.jpg", [0x3D0C11, 0x9E2A2B, 0xE09F3E], CGSize(width: 400, height: 600)),
            ("xeno.jpg", [0x89C2D9, 0xE0FBFC, 0xF9C74F], CGSize(width: 400, height: 600)),
            ("zelda.jpg", [0x386641, 0xA7C957, 0xF2E8CF], CGSize(width: 400, height: 600)),
            ("queen.jpg", [0xF8F9FA, 0xADB5BD, 0xE63946], CGSize(width: 500, height: 500)),
        ]
        var out: [String: UIImage] = [:]
        for (name, colors, size) in specs {
            out[name] = UIGraphicsImageRenderer(size: size).image { ctx in
                let band = size.height / CGFloat(colors.count)
                for (i, c) in colors.enumerated() {
                    UIColor(Color(hex: c)).setFill()
                    ctx.fill(CGRect(x: 0, y: CGFloat(i) * band, width: size.width, height: band + 1))
                }
                UIColor.white.withAlphaComponent(0.55).setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: size.width * 0.15, y: size.height * 0.2, width: size.width * 0.7,
                                                     height: size.width * 0.7))
            }
        }
        return out
    }

    // MARK: Today

    static func snapshot() -> WidgetSnapshot {
        let now = now
        let cal = Calendar.autoupdatingCurrent
        let start = cal.startOfDay(for: now)
        func at(_ h: Double) -> Date { start.addingTimeInterval(h * 3600) }
        var s = WidgetSnapshot.empty(now)
        let evt = "nowfrog://open/calendar"
        s.events = [
            WidgetEvent(id: "e1", title: "Riunione di dipartimento: revisione del piano triennale", start: at(10), end: at(11.5),
                        isAllDay: false, colorHex: "#3D7BFF", link: evt),
            WidgetEvent(id: "e2", title: "Pranzo con Giulia e Marco al ristorante giapponese", start: at(13), end: at(14),
                        isAllDay: false, colorHex: "#34C759", link: evt),
            WidgetEvent(id: "e3", title: "Lezione di Lean Management — Ingegneria Gestionale", start: at(15), end: at(17),
                        isAllDay: false, colorHex: "#FF9F0A", link: evt),
            WidgetEvent(id: "e4", title: "Call with the Tokyo office about the Q1 roadmap", start: at(18.5), end: at(19),
                        isAllDay: false, colorHex: "#AF52DE", link: evt),
            WidgetEvent(id: "e5", title: "Dentist appointment — check-up and cleaning", start: at(24 + 9), end: at(24 + 10),
                        isAllDay: false, colorHex: "#FF2BD6", link: evt),
            WidgetEvent(id: "e6", title: "Conference call: European research consortium kick-off", start: at(24 + 11),
                        end: at(24 + 12), isAllDay: false, colorHex: "#3D7BFF", link: evt),
        ]
        let r = (0..<5).map { _ in UUID() }
        s.reminders = [
            WidgetReminder(id: r[0], title: "Chiamare l'assistenza clienti per il rimborso del volo", due: at(12), hasTime: true,
                           flagged: true, link: "nowfrog://open/reminders"),
            WidgetReminder(id: r[1], title: "Renew the car insurance before the end of the month", due: at(-20), hasTime: false,
                           flagged: false, link: "nowfrog://open/reminders"),
            WidgetReminder(id: r[2], title: "Buy a birthday present for Francesca", due: nil, hasTime: false, flagged: false,
                           link: "nowfrog://open/reminders"),
            WidgetReminder(id: r[3], title: "Prenotare il tagliando della macchina", due: nil, hasTime: false, flagged: false,
                           link: "nowfrog://open/reminders"),
        ]
        s.tv = [
            WidgetItem(id: "rop", kind: .episode, title: "The Lord of the Rings: The Rings of Power",
                       subtitle: "S02E08 · Shadow and Flame", airs: at(21), image: "rop.jpg", backdrop: "rop-wide.jpg",
                       link: "nowfrog://open/tv/1", season: 2, episodeNumber: 8, episodeName: "Shadow and Flame"),
            WidgetItem(id: "andor", kind: .episode, title: "Andor", subtitle: "S02E03 · Harvest", image: "andor.jpg",
                       link: "nowfrog://open/tv/2", season: 2, episodeNumber: 3, episodeName: "Harvest"),
        ]
        s.movie = WidgetItem(id: "m", kind: .movie, title: "Everything Everywhere All at Once", subtitle: "2022",
                             image: "eeaao.jpg", link: "nowfrog://open/movies/1")
        s.books = [
            WidgetItem(id: "b1", kind: .book, title: "The Hitchhiker's Guide to the Galaxy", subtitle: "Douglas Adams",
                       progress: 0.37, image: "hitch.jpg", link: "nowfrog://open/books/1"),
            WidgetItem(id: "b2", kind: .book, title: "Il nome della rosa", subtitle: "Umberto Eco", progress: 0.8,
                       image: "rosa.jpg", link: "nowfrog://open/books/2"),
        ]
        s.games = [
            WidgetItem(id: "g1", kind: .game, title: "Xenoblade Chronicles 2: Torna – The Golden Country",
                       subtitle: "Nintendo Switch", image: "xeno.jpg", link: "nowfrog://open/games/1"),
            WidgetItem(id: "g2", kind: .game, title: "The Legend of Zelda: Tears of the Kingdom", subtitle: "Nintendo Switch",
                       image: "zelda.jpg", link: "nowfrog://open/games/2"),
        ]
        s.music = WidgetMusic(title: "Recently played", subtitle: "Queen", isWeekly: false,
                              items: [WidgetItem(id: "t", kind: .track, title: "Bohemian Rhapsody (Remastered 2011)",
                                                 subtitle: "Queen, David Bowie & The London Symphony Orchestra",
                                                 image: "queen.jpg", link: "nowfrog://open/music")],
                              link: "nowfrog://open/music")
        s.renewals = [WidgetRenewal(id: UUID(), name: "Amazon Prime Video", date: at(30), link: "nowfrog://open/subscriptions")]
        s.rssUnread = 23
        s.rssHeadlines = [WidgetHeadline(id: "h", title: "The quiet revolution of small language models in research labs",
                                         feed: "Tech Daily", link: "nowfrog://open/rss")]
        s.socialPending = 2
        s.socialQueued = 5
        s.socialNext = at(11)
        s.counters = [
            WidgetCounter(id: UUID(), name: "Bicchieri d'acqua", symbol: "drop", colorHex: "#3D7BFF", today: 5, goal: 8,
                          link: "nowfrog://open/counters"),
            WidgetCounter(id: UUID(), name: "Caffè", symbol: "cup.and.saucer", colorHex: "#C8844E", today: 2, goal: 3,
                          link: "nowfrog://open/counters"),
            WidgetCounter(id: UUID(), name: "Push-ups", symbol: "figure.strengthtraining.traditional", colorHex: "#34C759",
                          today: 140, goal: nil, link: "nowfrog://open/counters"),
            WidgetCounter(id: UUID(), name: "Pagine lette", symbol: "book", colorHex: "#FF9F0A", today: 34, goal: 50,
                          link: "nowfrog://open/counters"),
        ]
        s.shop = WidgetShop(listed: 6, sold: 2)
        s.presence = [WidgetMetric(id: "scholar", platform: "Google Scholar", label: "Citations", value: 1312, delta: 9,
                                   link: "nowfrog://open/presence")]
        s.memos = WidgetMemos(count: 4, lastTitle: "Idee per la presentazione del progetto", lastDate: at(-15),
                              link: "nowfrog://open/memos")
        s.notes = [WidgetNote(id: UUID(), title: "Lista della spesa per il weekend in montagna", link: "nowfrog://open/notes"),
                   WidgetNote(id: UUID(), title: "Gift ideas", link: "nowfrog://open/notes")]
        s.activity = WidgetActivity(today: 6, yesterday: 14, top: [.init(section: "books", today: 3)])
        return s
    }

    static func moment() -> WidgetMoment {
        WidgetMoment(snapshot(), at: now, calendar: .autoupdatingCurrent)
    }

    static func today() -> TodayEntry {
        TodayEntry(date: now, moment: moment(), hasData: true)
    }

    // MARK: The newer kinds

    static func new() -> NewEntry {
        let now = now
        let cal = Calendar.autoupdatingCurrent
        var s = WidgetSidecar(generatedAt: now)
        s.life = WidgetLife(weekIndex: 2311, weekStart: now.addingTimeInterval(-2 * 86_400), totalWeeks: 4174,
                            expectedEnd: now.addingTimeInterval(1863 * LifeClock.secondsPerWeek),
                            span: 4174 * LifeClock.secondsPerWeek)
        s.timeSpent = WidgetTimeSpent(day: cal.startOfDay(for: now), minutes: 214, tvMinutes: 95, limitMinutes: 180,
                                      top: [.init(category: "tv", title: "TV Shows and Documentaries", minutes: 95),
                                            .init(category: "games", title: "Video games", minutes: 80),
                                            .init(category: "books", title: "Books", minutes: 39)])
        s.remindersDone = 3
        s.releases = [
            WidgetRelease(id: "r1", kind: .episode, title: "The Lord of the Rings: The Rings of Power",
                          subtitle: "S02E08 · Shadow and Flame", date: now.addingTimeInterval(4 * 86_400), hasTime: false,
                          image: "rop.jpg", backdrop: "rop-wide.jpg", link: "nowfrog://open/tv/1"),
            WidgetRelease(id: "r2", kind: .movie, title: "Dune: Part Three", subtitle: "Denis Villeneuve",
                          date: now.addingTimeInterval(9 * 86_400), hasTime: false, image: "eeaao.jpg", link: "nowfrog://open/movies/2"),
            WidgetRelease(id: "r3", kind: .episode, title: "Andor", subtitle: "S02E04", date: now.addingTimeInterval(11 * 86_400),
                          hasTime: false, image: "andor.jpg", link: "nowfrog://open/tv/2"),
        ]
        s.nowPlaying = WidgetNowPlaying(title: "Bohemian Rhapsody (Remastered 2011)",
                                        artist: "Queen, David Bowie & The London Symphony Orchestra", image: "queen.jpg",
                                        isPlaying: true, link: "nowfrog://open/music", duration: 354, elapsed: 121, shuffle: true)
        s.backlog = [
            WidgetItem(id: "g1", kind: .game, title: "Xenoblade Chronicles 2: Torna – The Golden Country",
                       subtitle: "Nintendo Switch", image: "xeno.jpg", link: "nowfrog://open/games/1"),
            WidgetItem(id: "m1", kind: .movie, title: "Everything Everywhere All at Once", subtitle: "2022", image: "eeaao.jpg",
                       link: "nowfrog://open/movies/1"),
            WidgetItem(id: "g2", kind: .game, title: "The Legend of Zelda: Tears of the Kingdom", subtitle: "Nintendo Switch",
                       image: "zelda.jpg", link: "nowfrog://open/games/2"),
        ]
        s.ticker = [
            WidgetTickerRow(id: "scholar", platform: "Google Scholar", label: "Citations", value: 1312, delta: 9,
                            spark: [0, 0.1, 0.3, 0.3, 0.6, 0.9, 1], link: "nowfrog://open/presence"),
            WidgetTickerRow(id: "youtube", platform: "YouTube", label: "Subscribers", value: 12_480, delta: 132,
                            spark: [0, 0.2, 0.15, 0.4, 0.55, 0.7, 1], link: "nowfrog://open/presence"),
            WidgetTickerRow(id: "researchgate", platform: "ResearchGate", label: "Reads", value: 860, delta: -4,
                            spark: [0.8, 1, 0.7, 0.6, 0.5, 0.4, 0], link: "nowfrog://open/presence"),
        ]
        s.shelf = [
            WidgetItem(id: "b1", kind: .book, title: "The Hitchhiker's Guide to the Galaxy", subtitle: "Douglas Adams",
                       progress: 0.37, image: "hitch.jpg", link: "nowfrog://open/books/1"),
            WidgetItem(id: "b2", kind: .book, title: "Il nome della rosa", subtitle: "Umberto Eco", progress: 0.8,
                       image: "rosa.jpg", link: "nowfrog://open/books/2"),
            WidgetItem(id: "b3", kind: .book, title: "Cent'anni di solitudine", subtitle: "Gabriel García Márquez",
                       progress: 0.12, link: "nowfrog://open/books/3"),
        ]
        return NewEntry(date: now, moment: moment(), sidecar: s, hasData: true,
                        wheelSeed: BacklogWheel.dailySeed(now, calendar: cal))
    }
}
