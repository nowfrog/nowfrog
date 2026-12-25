import Foundation

/// Which sections Siri, Shortcuts and Spotlight may see, and the item link a global-search hit opens.
public enum AssistantRoutes {
    /// Never the Diary (Journal, ExploreIT, SmileAI); never Finance or the Inventory (amounts).
    public static func exposes(_ section: AppSection) -> Bool {
        TodayPrivacy.isAllowed(section) && section != .finance && section != .inventory
    }

    /// The section of a search id ("<section>:<native id>"), nil when it is not exposed.
    public static func section(searchID: String) -> AppSection? {
        guard let colon = searchID.firstIndex(of: ":"), let section = AppSection(rawValue: String(searchID[..<colon])),
              exposes(section) else { return nil }
        return section
    }

    /// The item a search id points at (`SearchRoutes`); nil when its section is not exposed.
    public static func route(searchID: String) -> ItemRoute? {
        guard section(searchID: searchID) != nil else { return nil }
        return SearchRoutes.route(searchID: searchID)
    }
}
