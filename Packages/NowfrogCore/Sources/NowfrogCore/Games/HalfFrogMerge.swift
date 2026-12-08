import Foundation

/// A deletion the server knows about.
public struct MergeTombstone: Codable, Equatable, Sendable {
    public let id: String
    public let timestamp: Int64

    public init(id: String, timestamp: Int64) {
        self.id = id
        self.timestamp = timestamp
    }
}

/// A record HalfFrog's merge can compare: an id and a last-modified time.
public protocol MergeRecord: Sendable {
    var mergeId: String { get }
    /// `_ts ?? _added`, 0 when invalid or missing (`sync-core.js` rawTime).
    var mergeTime: Int64 { get }
}

extension GameRecord: MergeRecord {
    public var mergeId: String { id }
    public var mergeTime: Int64 { HalfFrogMerge.rawTime(self) }
}

extension GameTag: MergeRecord {
    public var mergeId: String { id }
    public var mergeTime: Int64 { max(0, ts ?? 0) }
}

public struct MergePlan<R: MergeRecord> {
    public var push: [R] = []
    public var pull: [R] = []
    public var deleteLocal: [String] = []
    public var deferred: [String] = []
}

/// HalfFrog's single merge rule, ported from `js/sync-core.js` planMerge (the web, the PC and this app agree).
public enum HalfFrogMerge {
    /// A wrong clock may push a time at most this far into the future.
    public static let clockToleranceMs: Int64 = 60_000

    public static func rawTime(_ g: GameRecord) -> Int64 {
        // `_ts != null ? _ts : _added`, then a positive finite number or 0: an invalid _ts does not fall back.
        let key = (g.raw["_ts"] != nil && g.raw["_ts"] != .null) ? "_ts" : "_added"
        guard let d = g.double(key), d.isFinite, d > 0, d < 9.0e18 else { return 0 }
        return Int64(d)
    }

    static func effective(_ time: Int64, now: Int64) -> Int64 { min(time, now + clockToleranceMs) }

    public static func plan<R: MergeRecord>(local: [R], remote: [R], tombstones: [MergeTombstone], pending: Set<String>,
                                            full: Bool, now: Int64) -> MergePlan<R> {
        var localMap: [String: R] = [:]
        var order: [String] = []
        func note(_ id: String) { order.append(id) }
        for r in local { if localMap[r.mergeId] == nil { note(r.mergeId) }; localMap[r.mergeId] = r }
        var remoteMap: [String: R] = [:]
        for r in remote { if localMap[r.mergeId] == nil && remoteMap[r.mergeId] == nil { note(r.mergeId) }; remoteMap[r.mergeId] = r }
        var tombMap: [String: MergeTombstone] = [:]
        for t in tombstones {
            if localMap[t.id] == nil && remoteMap[t.id] == nil && tombMap[t.id] == nil { note(t.id) }
            tombMap[t.id] = t
        }

        var plan = MergePlan<R>()
        for id in order {
            let lg = localMap[id], rg = remoteMap[id]
            // A change not yet delivered is the newest truth we have: nobody touches it until the queue is empty.
            if pending.contains(id) { plan.deferred.append(id); continue }
            if let tomb = tombMap[id], rg == nil {
                guard let lg else { continue }
                let delTime = effective(tomb.timestamp, now: now)
                // Edited after the deletion: the user re-created it, it comes back.
                if effective(lg.mergeTime, now: now) > delTime { plan.push.append(lg) } else { plan.deleteLocal.append(id) }
                continue
            }
            if let lg, let rg {
                let lt = effective(lg.mergeTime, now: now), rt = effective(rg.mergeTime, now: now)
                if lt > rt { plan.push.append(lg) } else if rt > lt { plan.pull.append(rg) }
            } else if let rg {
                plan.pull.append(rg)
            } else if let lg, full {
                // Only the full state proves a record is missing; in a delta, absent means unchanged.
                plan.push.append(lg)
            }
        }
        return plan
    }
}

/// Save-file names shared by the web, the PC sync and this app (`sync-core.js` saveFileName).
public enum SaveFileName {
    static let maxTitle = 75

    static func clean(_ text: String) -> String {
        var out = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == ":" {
                // `\s*:\s*` -> " - "
                while let last = out.last, last.isWhitespace { out.removeLast() }
                out += " - "
                i += 1
                while i < chars.count, chars[i].isWhitespace { i += 1 }
                continue
            }
            if c == "\\" || c == "/" {
                out += "-"
                i += 1
                while i < chars.count, chars[i] == "\\" || chars[i] == "/" { i += 1 }
                continue
            }
            if "*?\"<>|".contains(c) { i += 1; continue }
            if let a = c.asciiValue, a < 0x20 { i += 1; continue }
            out.append(c)
            i += 1
        }
        // `\s+` -> " ", then trim.
        var collapsed = ""
        var lastWasSpace = false
        for c in out {
            if c.isWhitespace {
                if !lastWasSpace { collapsed.append(" ") }
                lastWasSpace = true
            } else {
                collapsed.append(c)
                lastWasSpace = false
            }
        }
        return collapsed.trimmingCharacters(in: .whitespaces)
    }

    static func stripTrailingDotsAndSpaces(_ s: String) -> String {
        var s = s
        while let last = s.last, last == "." || last == " " { s.removeLast() }
        return s
    }

    public static func make(title: String, platform: String) -> String {
        var t = clean(title)
        if t.count > maxTitle {
            t = String(t.prefix(maxTitle))
            if let space = t.lastIndex(of: " "), t.distance(from: t.startIndex, to: space) > 20 {
                t = String(t[..<space])
            }
        }
        t = stripTrailingDotsAndSpaces(t)
        if t.isEmpty { t = "Salvataggio" }
        let p = stripTrailingDotsAndSpaces(clean(platform))
        return p.isEmpty ? "\(t).zip" : "\(t) (\(p)).zip"
    }

    /// `make`, unless another game already uses that name: two games with the same title and platform would
    /// otherwise share one R2 object, and deleting one game would delete the other's save (dossier bug 8.8).
    public static func unique(title: String, platform: String, gameId: String, taken: Set<String>) -> String {
        let base = make(title: title, platform: platform)
        guard taken.contains(base) else { return base }
        let tag = String(gameId.filter { $0.isLetter || $0.isNumber }.prefix(6))
        return String(base.dropLast(4)) + " [\(tag.isEmpty ? "2" : tag)].zip"
    }
}
