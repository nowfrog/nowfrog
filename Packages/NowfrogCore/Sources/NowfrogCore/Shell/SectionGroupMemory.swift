import Foundation

/// The section a group screen (Diary, Social) reopens on: the one chosen last from its title menu.
public enum SectionGroupMemory {
    /// The UserDefaults key holding a group's last section (its `AppSection` raw value).
    public static func storageKey(group: String) -> String { "shell.group.\(group).section" }

    /// The stored section when it still belongs to the group; otherwise `fallback`, or the group's first section
    /// when `fallback` is not in the group either.
    public static func restore(_ raw: String?, among sections: [AppSection], fallback: AppSection) -> AppSection {
        if let raw, let section = AppSection(rawValue: raw), sections.contains(section) { return section }
        if sections.contains(fallback) || sections.isEmpty { return fallback }
        return sections[0]
    }
}
