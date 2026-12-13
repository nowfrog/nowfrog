import Foundation
import NowfrogCore

/// App-side presentation of NowfrogCore's `PhotoCategory` (decoded with the manifest: text, photo count, cover, group).
extension PhotoCategory {
    /// Lower-cased text: the key of `PhotosModel.members`.
    var key: String { t.lowercased() }
    /// As shown: the published text with its first letter capitalised.
    var title: String { PhotoCategory.display(t) }

    static func display(_ s: String) -> String {
        guard let f = s.first else { return s }
        return f.uppercased() + s.dropFirst()
    }

    /// The groups in the order the Collections page lists them, with their English titles.
    static let groups: [(id: String, title: String)] = [
        ("things", "Things"), ("places", "Scenes"), ("food", "Food"), ("animals", "Animals"), ("nature", "Nature"),
        ("events", "Events"), ("activities", "Activities"), ("colors", "Colors"), ("types", "Types"),
    ]

    static func groupTitle(_ g: String) -> String {
        groups.first { $0.id == g }?.title ?? display(g)
    }
}

/// The labels of the manifest by photo id, from NowfrogCore's decoding (`PhotoEntry.tags/colors/flags`,
/// `PhotoManifest.categories`): an older manifest simply yields nothing.
struct PhotoManifestExtras: Sendable {
    typealias Tag = PhotoTag

    var tags: [String: [Tag]] = [:]
    var colors: [String: [String]] = [:]
    var flags: [String: [String]] = [:]
    var categories: [PhotoCategory] = []

    static let empty = PhotoManifestExtras()

    init() {}

    init(manifest: PhotoManifest) {
        for p in manifest.photos {
            if !p.tags.isEmpty { tags[p.id] = p.tags }
            if !p.colors.isEmpty { colors[p.id] = p.colors }
            if !p.flags.isEmpty { flags[p.id] = p.flags }
        }
        categories = manifest.categories.filter { !$0.t.isEmpty }
    }
}

/// The colour names the PC writes (English), as swatches for the colour chips. Italian names are still known for a manifest
/// published before the switch to English.
enum PhotoColorName {
    static func rgb(_ name: String) -> UInt32? {
        switch name.lowercased() {
        case "red", "rosso": return 0xE5383B
        case "orange", "arancione": return 0xF7882F
        case "yellow", "giallo": return 0xF6CD3B
        case "green", "verde": return 0x3BAA5C
        case "blue", "blu": return 0x2F5FD0
        case "light blue", "azzurro", "celeste": return 0x6EC1F0
        case "turquoise", "teal", "turchese": return 0x2BB3A8
        case "purple", "viola": return 0x8A4FD3
        case "pink", "rosa": return 0xF28DB2
        case "brown", "marrone": return 0x8B5A33
        case "black", "nero": return 0x111111
        case "white", "bianco": return 0xF4F4F4
        case "gray", "grey", "grigio": return 0x9A9A9A
        case "beige": return 0xD9C7A3
        case "gold", "oro": return 0xD4AF37
        case "silver", "argento": return 0xC0C0C8
        default: return nil
        }
    }
}
