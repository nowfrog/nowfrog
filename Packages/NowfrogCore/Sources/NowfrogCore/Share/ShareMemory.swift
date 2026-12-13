import Foundation

/// The share sheet remembers where each kind of file last went: switch a photo to Saved and the next photos start on
/// Saved. Kept in the App Group's defaults (the app and the share extension both read them). Links and texts are not
/// remembered: the router reads their content (a film page goes to Movies, a feed to RSS, a to-do to Reminders).
public enum ShareMemory {
    public static let defaultsKey = "share.lastDestinationByKind"

    /// One item of a send: its kind, what the router offered and where it went.
    public struct Pick: Sendable {
        public var kind: ShareItemKind
        public var route: ShareRoute
        public var choice: ShareDestination

        public init(kind: ShareItemKind, route: ShareRoute, choice: ShareDestination) {
            self.kind = kind
            self.route = route
            self.choice = choice
        }
    }

    public static func applies(to kind: ShareItemKind) -> Bool { kind != .url && kind != .text }

    /// The remembered destination when the item takes it, otherwise the router's guess.
    public static func preferred(_ route: ShareRoute, kind: ShareItemKind,
                                 remembered: [ShareItemKind: ShareDestination]) -> ShareDestination? {
        if applies(to: kind), let d = remembered[kind], route.options.contains(d) { return d }
        return route.guess
    }

    /// The memory after a send: each kind's last pick; back to the router's guess forgets the kind (the router decides
    /// again, also if its guess changes in a later version).
    public static func updated(_ memory: [ShareItemKind: ShareDestination], with picks: [Pick]) -> [ShareItemKind: ShareDestination] {
        var out = memory
        for p in picks where applies(to: p.kind) && p.route.options.contains(p.choice) {
            out[p.kind] = p.choice == p.route.guess ? nil : p.choice
        }
        return out
    }

    public static func load(from defaults: UserDefaults) -> [ShareItemKind: ShareDestination] {
        guard let raw = defaults.dictionary(forKey: defaultsKey) else { return [:] }
        var out: [ShareItemKind: ShareDestination] = [:]
        for (k, v) in raw {
            guard let kind = ShareItemKind(rawValue: k), applies(to: kind),
                  let name = v as? String, let d = ShareDestination(rawValue: name) else { continue }
            out[kind] = d
        }
        return out
    }

    public static func save(_ memory: [ShareItemKind: ShareDestination], to defaults: UserDefaults) {
        if memory.isEmpty {
            defaults.removeObject(forKey: defaultsKey)
            return
        }
        var raw: [String: String] = [:]
        for (k, d) in memory { raw[k.rawValue] = d.rawValue }
        defaults.set(raw, forKey: defaultsKey)
    }

    public static func remember(_ picks: [Pick], in defaults: UserDefaults) {
        guard !picks.isEmpty else { return }
        let before = load(from: defaults)
        let after = updated(before, with: picks)
        if after != before { save(after, to: defaults) }
    }
}
