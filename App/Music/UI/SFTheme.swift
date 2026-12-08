import SwiftUI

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

/// Spotifrog keeps its Italian/English strings (`SF/src/core/i18n`), following the phone's language.
enum SFText {
    static var italian: Bool { (Locale.preferredLanguages.first ?? "en").hasPrefix("it") }

    private static let it: [String: String] = [
        "tabs.home": "Home", "tabs.radio": "Radio", "tabs.library": "Libreria", "tabs.search": "Cerca",
        "search.placeholder": "Artisti, brani, album",
        "player.empty.title": "Niente in riproduzione", "player.empty.message": "Scegli un brano da ascoltare.",
        "player.previous": "Brano precedente", "player.next": "Brano successivo", "player.pause": "Pausa", "common.play": "Riproduci",
        "player.from": "Da · {title}", "common.shuffle": "Casuale", "queue.repeat": "Ripeti", "queue.repeatOne": "Ripeti brano",
        "soon.title": "In arrivo", "soon.message": "Questa parte di Spotifrog arriva nelle prossime versioni di nowfrog.",
        "search.empty": "Nessun risultato", "search.error": "Ricerca non riuscita", "close": "Chiudi",
        "import.title": "Importa backup di Spotifrog", "import.choose": "Scegli il file spotifrog-backup.json",
        "import.confirm": "Sostituisci la libreria", "import.replaceWarning": "La libreria musicale di nowfrog verrà sostituita con quella del backup.",
        "import.done": "Backup importato", "import.invalid": "File non valido",
        "count.tracks": "Brani", "count.liked": "Mi piace", "count.playlists": "Playlist", "count.artists": "Artisti seguiti",
        "count.albums": "Album salvati", "count.plays": "Ascolti",
    ]
    private static let en: [String: String] = [
        "tabs.home": "Home", "tabs.radio": "Radio", "tabs.library": "Library", "tabs.search": "Search",
        "search.placeholder": "Artists, songs, albums",
        "player.empty.title": "Nothing Playing", "player.empty.message": "Choose a song to listen to.",
        "player.previous": "Previous Song", "player.next": "Next Song", "player.pause": "Pause", "common.play": "Play",
        "player.from": "Playing from {title}", "common.shuffle": "Shuffle", "queue.repeat": "Repeat", "queue.repeatOne": "Repeat Song",
        "soon.title": "Coming soon", "soon.message": "This part of Spotifrog arrives in the next nowfrog versions.",
        "search.empty": "No results", "search.error": "Search failed", "close": "Close",
        "import.title": "Import Spotifrog backup", "import.choose": "Choose the spotifrog-backup.json file",
        "import.confirm": "Replace library", "import.replaceWarning": "nowfrog's music library will be replaced with the backup's.",
        "import.done": "Backup imported", "import.invalid": "Invalid file",
        "count.tracks": "Songs", "count.liked": "Liked", "count.playlists": "Playlists", "count.artists": "Followed artists",
        "count.albums": "Saved albums", "count.plays": "Plays",
    ]

    static func t(_ key: String, _ args: [String: String] = [:]) -> String {
        var s = (italian ? it : en)[key] ?? key
        for (k, v) in args { s = s.replacingOccurrences(of: "{\(k)}", with: v) }
        return s
    }
}

/// Square artwork with Spotifrog's placeholder fill.
struct SFArtwork: View {
    let url: String?
    let size: CGFloat
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        AsyncImage(url: url.flatMap(URL.init(string:))) { phase in
            if let image = phase.image {
                image.resizable().aspectRatio(contentMode: .fill)
            } else {
                SFTheme.fill(scheme).overlay(Image(systemName: "music.note").foregroundStyle(.secondary))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}
