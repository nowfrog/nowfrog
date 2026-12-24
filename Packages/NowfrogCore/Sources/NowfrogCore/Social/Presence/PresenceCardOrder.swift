import Foundation

/// The order the owner gave the Presence cards (Reorder Cards in the ••• menu), kept on the phone.
public enum PresenceCardOrder {
    /// The shown platforms with the saved ones first, in the saved order; the rest keep their default order after them.
    /// Names that are not platforms, or platforms not shown, are ignored.
    public static func apply(_ shown: [PresencePlatform], saved: [String]) -> [PresencePlatform] {
        let ordered = saved.compactMap(PresencePlatform.init(rawValue:)).filter(shown.contains)
        var seen = Set<PresencePlatform>()
        let head = ordered.filter { seen.insert($0).inserted }
        return head + shown.filter { !seen.contains($0) }
    }
}
