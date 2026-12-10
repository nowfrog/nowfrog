import Foundation

/// Presence in the global search: one hit per platform ("presence:<platform>"), opening that platform's page.
public enum PresenceSearch {
    public static func items() -> [SearchItem] {
        PresencePlatform.allCases.map {
            SearchItem(id: "\(AppSection.presence.rawValue):\($0.rawValue)", section: .presence, title: $0.name, subtitle: "Presence")
        }
    }
}
