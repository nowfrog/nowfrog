import Foundation

/// The storage room as a flat plan (ported from the phone page: `pareteDi`, `lungoLaParete`, `pileDi`).
/// Three walls; on each, the containers in their stacks, in walking order, top to bottom.
public enum ShopWall: String, CaseIterable, Sendable {
    case left, back, right

    public var title: String {
        switch self {
        case .left: return "Left wall"
        case .back: return "Back wall"
        case .right: return "Right wall"
        }
    }
}

public struct ShopRoomLayout: Equatable, Sendable {
    public struct Wall: Equatable, Sendable {
        public let wall: ShopWall
        /// Stacks in walking order; each stack from top to bottom.
        public let stacks: [[ShopContainer]]
    }

    public struct Group: Equatable, Sendable {
        public let name: String
        public let containers: [ShopContainer]
    }

    /// Walls that hold at least one container.
    public let walls: [Wall]
    /// Same column count on every wall (the busiest wall's), so tiles have one size.
    public let columns: Int
    /// "Outside the storage room": containers with a group, by group in first-seen order.
    public let outside: [Group]
    /// Containers with neither a position nor a group (the old page hid them).
    public let unplaced: [ShopContainer]

    public init(containers: [ShopContainer], room: ShopRoomSize) {
        // Positioned first, then by label, like the server's `stanza` order.
        let ordered = containers.sorted(by: ShopCatalog.containerOrder)
        let inside = ordered.filter { $0.group == nil && $0.isPlaced }
        var walls: [Wall] = []
        for wall in ShopWall.allCases {
            let stacks = Self.stacks(inside, wall: wall, room: room)
            if !stacks.isEmpty { walls.append(Wall(wall: wall, stacks: stacks)) }
        }
        self.walls = walls
        columns = max(walls.map(\.stacks.count).max() ?? 1, 1)
        var groups: [String] = []
        for c in ordered { if let g = c.group, !groups.contains(g) { groups.append(g) } }
        outside = groups.map { g in Group(name: g, containers: ordered.filter { $0.group == g }) }
        unplaced = ordered.filter { $0.group == nil && !$0.isPlaced }
    }

    /// The wall a container leans on: the nearest one.
    public static func wall(of c: ShopContainer, room: ShopRoomSize) -> ShopWall {
        let x = c.posX ?? 0, z = c.posZ ?? 0
        let options: [(ShopWall, Double)] = [(.left, x), (.right, room.width - x), (.back, z)]
        // A stable minimum: on a tie the first wall listed wins, as in the JS sort.
        var best = options[0]
        for o in options.dropFirst() where o.1 < best.1 { best = o }
        return best.0
    }

    /// How far along the wall you walk to reach it.
    public static func along(_ c: ShopContainer, wall: ShopWall, room: ShopRoomSize) -> Double {
        switch wall {
        case .back: return c.posX ?? 0
        case .left: return room.depth - (c.posZ ?? 0)
        case .right: return c.posZ ?? 0
        }
    }

    static func stacks(_ containers: [ShopContainer], wall: ShopWall, room: ShopRoomSize) -> [[ShopContainer]] {
        var piles: [Int: [ShopContainer]] = [:]
        for c in containers where Self.wall(of: c, room: room) == wall {
            // Half a metre of tolerance: closer than that is the same stack. JS Math.round = floor(x + 0.5).
            let slot = Int((along(c, wall: wall, room: room) / 0.5 + 0.5).rounded(.down))
            piles[slot, default: []].append(c)
        }
        return piles.keys.sorted().map { key in
            piles[key]!.enumerated().sorted { a, b in
                let ya = a.element.posY ?? 0, yb = b.element.posY ?? 0
                if ya != yb { return ya > yb }
                return a.offset < b.offset
            }.map(\.element)
        }
    }
}

/// Listing links as the server recognises them (`riconosciLink`): Vinted `/items/<id>`, Wallapop `/item/<slug>-<id>`,
/// eBay `/itm/<id>`. Used to check a link before it is queued.
public enum ShopLinkParser {
    public struct Parsed: Equatable, Sendable {
        public let platform: String
        public let externalId: String
        public let url: String
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case empty
        case unreadable
        case notAListing(String)
        case unknownSite

        public var errorDescription: String? {
            switch self {
            case .empty: return "Paste the link of the published listing."
            case .unreadable: return "That link can't be read."
            case .notAListing(let p): return "This \(ShopPlatform(raw: p).label) link isn't a listing."
            case .unknownSite: return "Only Vinted, Wallapop and eBay links are recognised."
            }
        }
    }

    public static func parse(_ link: String) throws -> Parsed {
        var text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.empty }
        if !text.contains("//") { text = "https://" + text }
        guard let comps = URLComponents(string: text), let host = comps.host, let scheme = comps.scheme else {
            throw Failure.unreadable
        }
        let labels = host.lowercased().split(separator: ".").map(String.init)
        var path = comps.percentEncodedPath
        if path.hasSuffix("/") { path.removeLast() }
        for platform in ["vinted", "wallapop", "ebay"] where labels.contains(platform) {
            guard let id = match(platform, path) else { throw Failure.notAListing(platform) }
            let port = comps.port.map { ":\($0)" } ?? ""
            return Parsed(platform: platform, externalId: id, url: "\(scheme.lowercased()):" + "//\(host)\(port)\(path)")
        }
        throw Failure.unknownSite
    }

    private static func match(_ platform: String, _ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // parts[0] is "" (the path starts with "/")
        guard parts.count >= 3, parts[0].isEmpty else { return nil }
        switch platform {
        case "vinted":
            guard parts[1] == "items" else { return nil }
            let digits = parts[2].prefix { $0.isASCII && $0.isNumber }
            return digits.isEmpty ? nil : String(digits)
        case "ebay":
            guard parts[1] == "itm" else { return nil }
            let digits = parts[2].prefix { $0.isASCII && $0.isNumber }
            return digits.isEmpty ? nil : String(digits)
        case "wallapop":
            // /item/<slug>-<id>, nothing after it
            guard parts.count == 3, parts[1] == "item", let dash = parts[2].lastIndex(of: "-") else { return nil }
            let id = parts[2][parts[2].index(after: dash)...]
            guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else { return nil }
            return String(id)
        default:
            return nil
        }
    }
}
