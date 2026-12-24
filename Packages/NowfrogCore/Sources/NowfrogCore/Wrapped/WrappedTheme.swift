import Foundation

/// A year's look and voice: colours, typeface, one painting (or picture) per page and the lines written from the
/// numbers. One file per theme under Wrapped/Themes, registered in `WrappedThemes.all` and never removed: a saved
/// Wrapped is always re-watched in the theme it was made with. Next year's theme is a new file (and its images in the
/// app's asset catalog), nothing else.
public protocol WrappedTheme: Sendable {
    /// Stable, stored in the snapshots: "2026-impressionism".
    var id: String { get }
    /// The year it was made for.
    var year: Int { get }
    /// "Impressionism".
    var name: String { get }
    /// One line under the name in the archive.
    var tagline: String { get }
    var palette: WrappedPalette { get }
    var typeface: WrappedTypeface { get }
    func painting(for page: WrappedPage) -> WrappedPainting
    /// The page's words; called only for pages that have data (`WrappedPages.pages`).
    func line(for page: WrappedPage, in year: WrappedYear) -> WrappedLine
}

/// An artwork shown full screen behind a page, with its credit (title, artist, year in small type).
public struct WrappedPainting: Codable, Equatable, Sendable {
    /// Image name in the app's asset catalog.
    public var asset: String
    public var title: String
    public var artist: String
    /// As captions show it: "1872", "1875–76".
    public var year: String
    /// Where the subject is (0…1 of the width and height): the point kept on screen when a landscape canvas fills a
    /// portrait phone.
    public var focusX: Double
    public var focusY: Double

    public init(asset: String, title: String, artist: String, year: String, focusX: Double = 0.5, focusY: Double = 0.5) {
        self.asset = asset; self.title = title; self.artist = artist; self.year = year
        self.focusX = focusX; self.focusY = focusY
    }

    /// "Impression, Sunrise · Claude Monet, 1872".
    public var credit: String { "\(title) · \(artist), \(year)" }
}

/// Colours as 0xRRGGBB (the app turns them into SwiftUI colours).
public struct WrappedPalette: Equatable, Sendable {
    /// Behind everything (and the share card's paper).
    public var background: UInt32
    /// Text over the paintings' dark gradient.
    public var ink: UInt32
    /// Numbers and highlights.
    public var accent: UInt32
    /// Captions, credits.
    public var muted: UInt32
    /// The share card's text on `paper`.
    public var paper: UInt32
    public var paperInk: UInt32

    public init(background: UInt32, ink: UInt32, accent: UInt32, muted: UInt32, paper: UInt32, paperInk: UInt32) {
        self.background = background; self.ink = ink; self.accent = accent; self.muted = muted
        self.paper = paper; self.paperInk = paperInk
    }
}

/// The type family of a theme (the app maps it to a font design).
public enum WrappedTypeface: String, Sendable {
    case serif, rounded, standard, monospaced
}

/// What a page says: a small eyebrow, the big headline (usually the number) and a sentence under it.
public struct WrappedLine: Codable, Equatable, Sendable {
    public var eyebrow: String
    public var headline: String
    public var detail: String

    public init(eyebrow: String, headline: String, detail: String) {
        self.eyebrow = eyebrow; self.headline = headline; self.detail = detail
    }
}

/// Every theme ever made, oldest first.
public enum WrappedThemes {
    public static let all: [any WrappedTheme] = [ImpressionismTheme()]

    public static func theme(id: String) -> (any WrappedTheme)? { all.first { $0.id == id } }

    /// The theme made for `year`; else the latest one made before it; else the first.
    public static func theme(forYear year: Int) -> any WrappedTheme {
        if let exact = all.last(where: { $0.year == year }) { return exact }
        if let before = all.last(where: { $0.year < year }) { return before }
        return all[0]
    }

    /// A snapshot's own theme (an id this version does not know: the year's).
    public static func theme(for snapshot: WrappedSnapshot) -> any WrappedTheme {
        theme(id: snapshot.themeId) ?? theme(forYear: snapshot.year)
    }
}

/// Picks one of a few phrasings, the same every time for the same year and page (so a re-save in December does not
/// shuffle the words while the numbers stay put).
enum WrappedVariant {
    static func pick<T>(_ options: [T], year: Int, page: WrappedPage) -> T {
        var h: UInt64 = 1469598103934665603
        for b in "\(year):\(page.rawValue)".utf8 {
            h ^= UInt64(b)
            h = h &* 1099511628211
        }
        return options[Int(h % UInt64(options.count))]
    }
}
