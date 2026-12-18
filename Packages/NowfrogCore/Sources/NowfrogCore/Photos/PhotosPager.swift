import Foundation

/// The two pages of Photos, side by side: Library first, Collections to its right.
public enum PhotosPage: Hashable, Sendable {
    case library
    case collections

    public var title: String {
        switch self {
        case .library: return "Library"
        case .collections: return "Collections"
        }
    }

    public var other: PhotosPage { self == .library ? .collections : .library }

    /// The VoiceOver action that switches page (there is no visible control, only the swipe).
    public var switchTitle: String { "Show \(other.title)" }

    /// The page covering most of the screen at a horizontal scroll offset; nil before the pages have a width.
    public static func at(offset: Double, width: Double) -> PhotosPage? {
        guard width > 0 else { return nil }
        return offset > width / 2 ? .collections : .library
    }
}

/// What the swipe between the pages has done so far: the page it is on, and how much of Collections exists.
/// Collections is built when the first swipe starts (opening Photos does not pay for it), its map only once the page
/// has come to rest (a live map would stall the swipe); after that both pages stay, with their scroll position.
public struct PhotosPagerState: Equatable, Sendable {
    public private(set) var page: PhotosPage
    public private(set) var collectionsMounted: Bool
    public private(set) var collectionsRested: Bool
    /// The pages have moved at least once: before that, offsets reported by the first layout passes mean nothing.
    private var hasMoved = false

    public init(page: PhotosPage) {
        self.page = page
        collectionsMounted = page == .collections
        collectionsRested = page == .collections
    }

    /// A swipe (or an animated change of page) started.
    public mutating func began() {
        hasMoved = true
        collectionsMounted = true
    }

    /// Another page now covers most of the screen.
    public mutating func moved(to new: PhotosPage) {
        guard hasMoved else { return }
        page = new
    }

    /// The pages came to rest.
    public mutating func settled() {
        if page == .collections { collectionsRested = true }
    }

    /// A page asked for without a swipe. True when the pages have to scroll to it.
    public mutating func request(_ new: PhotosPage) -> Bool {
        guard new != page else { return false }
        page = new
        hasMoved = true
        if new == .collections { collectionsMounted = true }
        return true
    }
}
