import Foundation

/// One change to the TVfrog file. Every operation is a set add/remove, so replaying it is harmless; the server's
/// `admin/api/ops.php` applies exactly the same rules under a file lock (backend/tvfrog).
public enum TVOp: Equatable, Sendable {
    /// Marks episodes watched. `at` is the ISO timestamp of the viewing, or nil for `true` (no date).
    /// Episodes already marked keep their value.
    case watch(show: ShowID, episodes: [EpisodeKey], at: String?)
    case unwatch(show: ShowID, episodes: [EpisodeKey])
    case follow(ShowID)
    case unfollow(ShowID)
    /// Adds at the end of the list (creating the list if it is gone).
    case listAdd(list: String, show: ShowID)
    case listRemove(list: String, show: ShowID)
    case listCreate(String)
    case listDelete(String)
    /// Stores fresh metadata; the first `added_date` is kept, fields the snapshot lacks survive.
    case upsertShow(ShowSnapshot)
    /// Drops a `showData` entry that is in no list, not followed and has nothing watched.
    case pruneShow(ShowID)

    public var showID: ShowID? {
        switch self {
        case .watch(let s, _, _), .unwatch(let s, _), .follow(let s), .unfollow(let s), .listAdd(_, let s),
             .listRemove(_, let s), .pruneShow(let s):
            return s
        case .upsertShow(let snap):
            return snap.id
        case .listCreate, .listDelete:
            return nil
        }
    }
}

extension TVOp: Codable {
    enum Kind: String, Codable {
        case watch, unwatch, follow, unfollow, listAdd, listRemove, listCreate, listDelete, upsertShow, pruneShow
    }

    enum CodingKeys: String, CodingKey { case type, showId, episodes, at, list, show }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .type) {
        case .watch:
            self = .watch(show: try c.decode(ShowID.self, forKey: .showId), episodes: try c.decode([EpisodeKey].self, forKey: .episodes),
                          at: try c.decodeIfPresent(String.self, forKey: .at))
        case .unwatch:
            self = .unwatch(show: try c.decode(ShowID.self, forKey: .showId), episodes: try c.decode([EpisodeKey].self, forKey: .episodes))
        case .follow: self = .follow(try c.decode(ShowID.self, forKey: .showId))
        case .unfollow: self = .unfollow(try c.decode(ShowID.self, forKey: .showId))
        case .listAdd: self = .listAdd(list: try c.decode(String.self, forKey: .list), show: try c.decode(ShowID.self, forKey: .showId))
        case .listRemove: self = .listRemove(list: try c.decode(String.self, forKey: .list), show: try c.decode(ShowID.self, forKey: .showId))
        case .listCreate: self = .listCreate(try c.decode(String.self, forKey: .list))
        case .listDelete: self = .listDelete(try c.decode(String.self, forKey: .list))
        case .upsertShow: self = .upsertShow(try c.decode(ShowSnapshot.self, forKey: .show))
        case .pruneShow: self = .pruneShow(try c.decode(ShowID.self, forKey: .showId))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .watch(let show, let eps, let at):
            try c.encode(Kind.watch, forKey: .type)
            try c.encode(show, forKey: .showId)
            try c.encode(eps, forKey: .episodes)
            try c.encode(at, forKey: .at)
        case .unwatch(let show, let eps):
            try c.encode(Kind.unwatch, forKey: .type)
            try c.encode(show, forKey: .showId)
            try c.encode(eps, forKey: .episodes)
        case .follow(let show):
            try c.encode(Kind.follow, forKey: .type)
            try c.encode(show, forKey: .showId)
        case .unfollow(let show):
            try c.encode(Kind.unfollow, forKey: .type)
            try c.encode(show, forKey: .showId)
        case .listAdd(let list, let show):
            try c.encode(Kind.listAdd, forKey: .type)
            try c.encode(list, forKey: .list)
            try c.encode(show, forKey: .showId)
        case .listRemove(let list, let show):
            try c.encode(Kind.listRemove, forKey: .type)
            try c.encode(list, forKey: .list)
            try c.encode(show, forKey: .showId)
        case .listCreate(let list):
            try c.encode(Kind.listCreate, forKey: .type)
            try c.encode(list, forKey: .list)
        case .listDelete(let list):
            try c.encode(Kind.listDelete, forKey: .type)
            try c.encode(list, forKey: .list)
        case .upsertShow(let snap):
            try c.encode(Kind.upsertShow, forKey: .type)
            try c.encode(snap.id, forKey: .showId)
            try c.encode(snap, forKey: .show)
        case .pruneShow(let show):
            try c.encode(Kind.pruneShow, forKey: .type)
            try c.encode(show, forKey: .showId)
        }
    }
}

/// What one user action sends: its operations travel and are applied together. `opId` lets the server ignore a
/// batch it has already applied (a retry after a lost answer).
public struct TVOpBatch: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let createdAt: Date
    public let ops: [TVOp]

    public init(id: UUID = UUID(), createdAt: Date, ops: [TVOp]) {
        self.id = id
        self.createdAt = createdAt
        self.ops = ops
    }

    enum CodingKeys: String, CodingKey { case id = "opId", createdAt, ops }
}

extension TVDocument {
    /// Applies one operation; `today` (`YYYY-MM-DD`) is the `added_date` of a show seen for the first time.
    public mutating func apply(_ op: TVOp, today: String) {
        switch op {
        case .watch(let show, let eps, let at):
            var marks = watched[show.key] ?? [:]
            for e in eps where marks[e.key] == nil { marks[e.key] = at.map(WatchMark.stamp) ?? .flag }
            if !marks.isEmpty { watched[show.key] = marks }
        case .unwatch(let show, let eps):
            guard var marks = watched[show.key] else { return }
            for e in eps { marks[e.key] = nil }
            watched[show.key] = marks.isEmpty ? nil : marks
        case .follow(let show):
            if !followed.contains(show) { followed.append(show) }
        case .unfollow(let show):
            followed.removeAll { $0 == show }
        case .listAdd(let list, let show):
            if lists[list] == nil { createList(list) }
            if lists[list]?.contains(show) == false { lists[list]?.append(show) }
        case .listRemove(let list, let show):
            lists[list]?.removeAll { $0 == show }
        case .listCreate(let list):
            if lists[list] == nil { createList(list) }
        case .listDelete(let list):
            lists[list] = nil
            listOrder.removeAll { $0 == list }
        case .upsertShow(let snap):
            var merged = snap
            if let old = shows[snap.id.key] {
                merged.extra = old.extra.merging(snap.extra) { _, new in new }
                merged.addedDate = old.addedDate ?? snap.addedDate ?? today
            } else {
                merged.addedDate = snap.addedDate ?? today
            }
            shows[snap.id.key] = merged
        case .pruneShow(let show):
            if orphanShowKeys.contains(show.key) { shows[show.key] = nil }
        }
    }

    public mutating func apply(_ batch: TVOpBatch, today: String) {
        for op in batch.ops { apply(op, today: today) }
    }

    private mutating func createList(_ name: String) {
        lists[name] = []
        listOrder.removeAll { $0 == name }
        listOrder.append(name)
    }
}
