import Foundation

/// Where the photos and videos of a saved item go from its menu: Photos, ExploreIT or SmileAI.
public enum SavedMediaTarget: String, CaseIterable, Identifiable, Sendable {
    case photos, exploreIT, smileAI

    public var id: String { rawValue }

    /// ExploreIT takes photos only; Photos and SmileAI take photos and videos.
    public func accepts(_ role: SavedFileRole) -> Bool {
        switch self {
        case .exploreIT: return role == .image
        case .photos, .smileAI: return role == .image || role == .video
        }
    }

    /// The share intake destination of an upload (nil for Photos, saved on the phone).
    public var shareDestination: ShareDestination? {
        switch self {
        case .photos: return nil
        case .exploreIT: return .exploreIT
        case .smileAI: return .smileAI
        }
    }

    /// The picker's confirm button.
    public var confirmTitle: String { self == .photos ? "Save" : "Upload" }

    /// The line under the picker's title.
    public var prompt: String {
        switch self {
        case .photos: return "Choose what to save to Photos."
        case .exploreIT: return "Choose the photos to upload to ExploreIT."
        case .smileAI: return "Choose what to upload to SmileAI."
        }
    }
}

/// Choosing which photos and videos of a saved post (a carousel, photos and videos mixed) go to Photos, ExploreIT or
/// SmileAI: one file goes as it is, several open a picker where nothing is selected at first.
public enum SavedMediaPick {
    /// The item's files the target takes, in the item's order (a carousel keeps its order).
    public static func eligible(_ item: SavedItem, for target: SavedMediaTarget) -> [SavedFile] {
        item.files.filter { target.accepts($0.role) }
    }

    /// More than one file: the picker opens first. One goes directly; none hides the action.
    public static func needsPicker(_ item: SavedItem, for target: SavedMediaTarget) -> Bool {
        eligible(item, for: target).count > 1
    }

    /// The selected files in the item's order, whatever order they were tapped in; paths no longer eligible are
    /// left out.
    public static func ordered(_ selected: Set<String>, in eligible: [SavedFile]) -> [SavedFile] {
        eligible.filter { selected.contains($0.path) }
    }

    /// Tapping a tile selects it, tapping it again deselects it.
    public static func toggled(_ selected: Set<String>, _ path: String) -> Set<String> {
        var next = selected
        if next.contains(path) { next.remove(path) } else { next.insert(path) }
        return next
    }

    /// Select All, or Deselect All when everything already is.
    public static func toggledAll(_ selected: Set<String>, in eligible: [SavedFile]) -> Set<String> {
        allSelected(selected, in: eligible) ? [] : Set(eligible.map(\.path))
    }

    public static func allSelected(_ selected: Set<String>, in eligible: [SavedFile]) -> Bool {
        !eligible.isEmpty && eligible.allSatisfy { selected.contains($0.path) }
    }

    /// The picker's title: "2 of 7 selected".
    public static func counter(selected: Int, of total: Int) -> String {
        "\(selected) of \(total) selected"
    }

    /// SmileAI asks AI Photos or Shorts only when a video is going (photos always go to AI Photos).
    public static func needsSmileChoice(_ files: [SavedFile], for target: SavedMediaTarget) -> Bool {
        target == .smileAI && files.contains { $0.role == .video }
    }

    /// A video tile's length: "0:07", "12:05", "1:02:03".
    public static func durationText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
