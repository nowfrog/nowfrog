import Foundation

/// A `nowfrog://` link the app is asked to open (a reminder's link, a widget, Shortcuts "Open URL", Safari):
/// `nowfrog://open/<section>/<id>[?ctx=…]` is that item (`ItemRoute`), `nowfrog://open/<section>` the whole section.
/// The scheme is registered in the app's Info.plist (project.yml, CFBundleURLTypes).
public enum OpenLink: Equatable, Sendable {
    case item(ItemRoute)
    case section(AppSection)

    public init?(url: URL) {
        self.init(string: url.absoluteString)
    }

    public init?(string: String) {
        let prefix = "\(ItemRoute.scheme)://\(ItemRoute.host)/"
        guard string.count >= prefix.count, string.prefix(prefix.count).lowercased() == prefix else { return nil }
        // the item route's own parser, on the canonical (lowercase) scheme and host
        let canonical = prefix + string.dropFirst(prefix.count)
        if let route = ItemRoute(string: canonical) {
            self = .item(route)
            return
        }
        var rest = canonical.dropFirst(prefix.count)
        if let q = rest.firstIndex(of: "?") { rest = rest[..<q] }
        if rest.hasSuffix("/") { rest = rest.dropLast() }
        guard !rest.isEmpty, !rest.contains("/"), let section = AppSection(rawValue: String(rest)) else { return nil }
        self = .section(section)
    }
}
