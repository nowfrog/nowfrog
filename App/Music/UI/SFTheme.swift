import NowfrogCore
import SwiftUI
import UIKit

/// Spotifrog's look (`SF/src/ui/theme.ts`, `SF/src/app/player.tsx`): same colours and measures, unchanged.
enum SFTheme {
    static let darkAccent = Color(hex: 0xFF4D5E)
    static let lightAccent = Color(hex: 0xD7263D)
    static let nowPlayingBackground = Color(hex: 0x060608)
    static let contentMargin: CGFloat = 20
    static let playerMargin: CGFloat = 28
    static let bigArtRadius: CGFloat = 14
    static let playerSecondary = Color.white.opacity(0.6)
    static let playerTertiary = Color.white.opacity(0.55)

    static func accent(_ scheme: ColorScheme) -> Color { scheme == .light ? lightAccent : darkAccent }
    static func text(_ scheme: ColorScheme) -> Color { scheme == .light ? Color(hex: 0x111114) : Color(hex: 0xF5F5F7) }
    static func secondaryText(_ scheme: ColorScheme) -> Color { scheme == .light ? Color(hex: 0x5E5E68) : Color(hex: 0xB4B4BE) }
    static func background(_ scheme: ColorScheme) -> Color { scheme == .light ? Color(hex: 0xF6F6F8) : Color(hex: 0x0B0B0F) }
    static func fill(_ scheme: ColorScheme) -> Color { scheme == .light ? Color(hex: 0x111114).opacity(0.08) : Color.white.opacity(0.10) }
}

/// Spotifrog keeps its Italian/English strings (`SF/src/core/i18n`, generated into NowfrogCore), following the
/// phone's language (per-app language included). A few nowfrog-only strings (import, "coming soon") live here.
enum SFText {
    static let resolved = SFLanguage.resolve(Locale.preferredLanguages)
    static let translator = SFTranslator(language: resolved.language, locale: resolved.locale)
    static var italian: Bool { resolved.language == .it }
    /// Spotifrog's number and date formats in the resolved locale (SF `fmt()`).
    nonisolated(unsafe) static let formats = SFFormats(locale: resolved.locale)

    private static let extraIt: [String: String] = [
        "soon.title": "In arrivo", "soon.message": "Questa parte di Spotifrog arriva nelle prossime versioni di nowfrog.",
        "search.error": "Ricerca non riuscita",
        "import.title": "Importa backup di Spotifrog", "import.choose": "Scegli il file spotifrog-backup.json",
        "import.confirm": "Sostituisci la libreria", "import.replaceWarning": "La libreria musicale di nowfrog verrà sostituita con quella del backup.",
        "import.done": "Backup importato", "import.current": "Libreria attuale", "import.inBackup": "Nel backup",
        "count.tracks": "Brani", "count.liked": "Mi piace", "count.playlists": "Playlist", "count.artists": "Artisti seguiti",
        "count.albums": "Album salvati", "count.plays": "Ascolti",
        // nowfrog: the Milestones page
        "milestones.intro": "I traguardi sono obiettivi che raggiungi semplicemente ascoltando: ore di musica, ascolti, giorni di fila, artisti nuovi e altro. Ogni tipo ha più livelli: quando ne raggiungi uno arrivano la festa e una notifica.",
        "milestones.all": "Tutti i traguardi", "milestones.empty": "Ancora nessun traguardo: continua ad ascoltare!",
        "milestones.reachedOn": "Raggiunto: {date}", "milestones.unknownDate": "Raggiunto prima che le date venissero registrate",
        "milestones.kind.hours": "Ore di musica ascoltate in totale", "milestones.kind.plays": "Ascolti contati in totale",
        "milestones.kind.streak": "La tua serie migliore di giorni di fila con musica", "milestones.kind.artists": "Artisti diversi ascoltati",
        "milestones.kind.tracks": "Brani diversi ascoltati", "milestones.kind.likes": "Brani tra i Mi piace",
        "milestones.kind.playlists": "Playlist che hai creato", "milestones.kind.night": "Ascolti tra mezzanotte e le 5",
        "milestones.kind.fan": "Ascolti del tuo artista più ascoltato", "milestones.kind.explorer": "Artisti nuovi scoperti nel tuo mese migliore",
        "milestones.kind.album": "Album ascoltati tutti di fila, senza saltare brani",
    ]
    private static let extraEn: [String: String] = [
        "soon.title": "Coming soon", "soon.message": "This part of Spotifrog arrives in the next nowfrog versions.",
        "search.error": "Search failed",
        "import.title": "Import Spotifrog backup", "import.choose": "Choose the spotifrog-backup.json file",
        "import.confirm": "Replace library", "import.replaceWarning": "nowfrog's music library will be replaced with the backup's.",
        "import.done": "Backup imported", "import.current": "Current library", "import.inBackup": "In the backup",
        "count.tracks": "Songs", "count.liked": "Liked", "count.playlists": "Playlists", "count.artists": "Followed artists",
        "count.albums": "Saved albums", "count.plays": "Plays",
        // nowfrog: the Milestones page
        "milestones.intro": "Milestones are goals you reach just by listening: hours of music, plays, days in a row, new artists and more. Each kind has several levels: when you reach one you get a celebration and a notification.",
        "milestones.all": "All milestones", "milestones.empty": "No milestones yet: keep listening!",
        "milestones.reachedOn": "Reached {date}", "milestones.unknownDate": "Reached before dates were recorded",
        "milestones.kind.hours": "Hours of music listened, in total", "milestones.kind.plays": "Counted plays, in total",
        "milestones.kind.streak": "Your best run of days in a row with music", "milestones.kind.artists": "Different artists listened to",
        "milestones.kind.tracks": "Different songs listened to", "milestones.kind.likes": "Songs in your Favorites",
        "milestones.kind.playlists": "Playlists you created", "milestones.kind.night": "Plays between midnight and 5 am",
        "milestones.kind.fan": "Plays of your most played artist", "milestones.kind.explorer": "New artists discovered in your best month",
        "milestones.kind.album": "Albums played straight through, no skips",
    ]

    static func t(_ key: String, _ params: [String: SFParam] = [:]) -> String {
        if let extra = (italian ? extraIt : extraEn)[key] { return SFTranslator(messages: [key: .text(extra)], locale: resolved.locale).t(key, params) }
        return translator.t(key, params)
    }
}

/// Square artwork with Spotifrog's placeholder fill.
struct SFArtwork: View {
    let url: String?
    let size: CGFloat
    let radius: CGFloat
    /// Fill and note while loading; false = transparent (tiles over a colour: mix covers, Weekly mosaic).
    var placeholder = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @State private var loaded: (url: String, image: UIImage)?

    /// SF `Artwork.tsx`: the image at the smallest bucket covering size × screen scale (no blurry thumbnails).
    private var px: Int { ArtworkSize.bucket(Int((size * displayScale).rounded(.up))) }
    // a downloaded track's artwork comes from disk (offline listening), any size of it
    private var source: String? { ArtworkSize.atSize(url, px, local: { name in OfflineArtwork.shared.local(name).map { "\($0)#\(px)" } }) }

    var body: some View {
        let src = source
        let cache = ArtworkImageCache.shared
        // exact size if in memory, else what this view loaded, else any size of the same artwork
        let shown = src.flatMap { cache.image($0) ?? (loaded?.url == $0 ? loaded?.image : nil) ?? cache.fallback($0) }
        ZStack {
            if let shown {
                Image(uiImage: shown).resizable().aspectRatio(contentMode: .fill)
            } else if placeholder {
                SFTheme.fill(scheme).overlay(Image(systemName: "music.note").foregroundStyle(.secondary))
            } else {
                Color.clear
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .task(id: src) {
            guard let src, cache.image(src) == nil else { return }
            if let image = await cache.load(src, px: px) { loaded = (src, image) }
        }
    }
}

extension Font {
    /// A Spotifrog size that follows the iPhone's text size like React Native text does (SF `fontScale`): smaller
    /// with a smaller system text size, larger up to 1.3× (SF caps its texts at 1.2–1.4×).
    static func sf(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        let scaled = UIFontMetrics.default.scaledValue(for: size)
        return .system(size: min(scaled, size * 1.3), weight: weight, design: design)
    }
}
