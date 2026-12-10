import Foundation

/// Which notes a list shows.
public enum NotesScope: Hashable, Sendable {
    /// Every note in every folder.
    case all
    /// Notes in no folder (the "Notes" folder).
    case unfiled
    case folder(String)
    case deleted
}

public struct NotesCounts: Equatable, Sendable {
    public var all: Int
    public var unfiled: Int
    public var folders: [String: Int]
    public var deleted: Int
}

/// A header and its notes in a list.
public struct NoteGroup: Equatable, Sendable, Identifiable {
    public var id: String { title }
    public let title: String
    public let notes: [Note]
}

public enum NotesQueries {
    public static func notes(in scope: NotesScope, _ snapshot: NotesSnapshot) -> [Note] {
        switch scope {
        case .all: return snapshot.notes
        case .unfiled: return snapshot.notes.filter { $0.folder == nil }
        case .folder(let f): return snapshot.notes.filter { $0.folder == f }
        case .deleted: return snapshot.deleted
        }
    }

    public static func counts(_ snapshot: NotesSnapshot) -> NotesCounts {
        var folders = Dictionary(uniqueKeysWithValues: snapshot.folders.map { ($0, 0) })
        var unfiled = 0
        for n in snapshot.notes {
            if let f = n.folder { folders[f, default: 0] += 1 } else { unfiled += 1 }
        }
        return NotesCounts(all: snapshot.notes.count, unfiled: unfiled, folders: folders, deleted: snapshot.deleted.count)
    }

    public static func sorted(_ notes: [Note], by sort: NotesSort) -> [Note] {
        notes.sorted { a, b in
            switch sort {
            case .modified:
                if a.modifiedAt != b.modifiedAt { return a.modifiedAt > b.modifiedAt }
            case .created:
                if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            case .title:
                let r = a.displayTitle.localizedStandardCompare(b.displayTitle)
                if r != .orderedSame { return r == .orderedAscending }
            }
            return a.id.uuidString < b.id.uuidString
        }
    }

    /// Pinned notes first, then the rest under date headers (Today, Yesterday, Previous 7 Days, Previous 30 Days, then
    /// month, with the year when it is not this one) or under one "Notes" header.
    public static func groups(_ notes: [Note], sort: NotesSort, groupByDate: Bool, now: Date, calendar: Calendar) -> [NoteGroup] {
        let ordered = sorted(notes, by: sort)
        var out: [NoteGroup] = []
        let pinned = ordered.filter(\.pinned)
        if !pinned.isEmpty { out.append(NoteGroup(title: "Pinned", notes: pinned)) }
        let rest = ordered.filter { !$0.pinned }
        guard !rest.isEmpty else { return out }
        guard groupByDate, sort != .title else {
            out.append(NoteGroup(title: "Notes", notes: rest))
            return out
        }
        var titles: [String] = []
        var buckets: [String: [Note]] = [:]
        for n in rest {
            let t = dateHeader(sort == .created ? n.createdAt : n.modifiedAt, now: now, calendar: calendar)
            if buckets[t] == nil { titles.append(t) }
            buckets[t, default: []].append(n)
        }
        out += titles.map { NoteGroup(title: $0, notes: buckets[$0] ?? []) }
        return out
    }

    public static func dateHeader(_ date: Date, now: Date, calendar: Calendar) -> String {
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        if days <= 0 { return "Today" }
        if days == 1 { return "Yesterday" }
        if days <= 7 { return "Previous 7 Days" }
        if days <= 30 { return "Previous 30 Days" }
        let parts = calendar.dateComponents([.year, .month], from: date)
        let month = calendar.standaloneMonthSymbols[max(0, (parts.month ?? 1) - 1)]
        let year = parts.year ?? 0
        return year == calendar.component(.year, from: now) ? month : "\(month) \(year)"
    }

    /// Notes whose title or text holds every word of the query (case- and accent-insensitive). Locked notes match
    /// on their title only.
    public static func search(_ notes: [Note], texts: [UUID: String], query: String) -> [Note] {
        let terms = SearchIndex.words(SearchIndex.fold(query)).map(String.init)
        guard !terms.isEmpty else { return notes }
        return notes.filter { n in
            let title = SearchIndex.fold(n.displayTitle)
            let body = n.locked ? "" : SearchIndex.fold(texts[n.id] ?? "")
            return terms.allSatisfy { title.contains($0) || body.contains($0) }
        }
    }
}

/// The Today card: pinned notes, then the most recently edited. A locked note shows as "Locked note", no preview.
public enum NotesToday {
    public struct Row: Equatable, Sendable, Identifiable {
        public let id: UUID
        public let title: String
        public let preview: String
        public let modifiedAt: Date
        public let pinned: Bool
        public let locked: Bool
        public var route: ItemRoute { .note(id) }
    }

    public static func rows(_ snapshot: NotesSnapshot, limit: Int = 4) -> [Row] {
        let pinned = NotesQueries.sorted(snapshot.notes.filter(\.pinned), by: .modified)
        let rest = NotesQueries.sorted(snapshot.notes.filter { !$0.pinned }, by: .modified)
        return (pinned + rest).prefix(max(0, limit)).map { n in
            Row(id: n.id, title: n.publicTitle, preview: n.locked ? "" : n.preview, modifiedAt: n.modifiedAt,
                pinned: n.pinned, locked: n.locked)
        }
    }
}

/// What global search holds of the notes: a locked note is only "Locked note", with nothing of its text.
public enum NotesSearch {
    public static func items(_ notes: [Note], documents: [UUID: NoteDocument]) -> [SearchItem] {
        notes.map { n in
            SearchItem(id: "\(AppSection.notes.rawValue):\(n.id.uuidString)", section: .notes, title: n.publicTitle,
                       subtitle: n.folder ?? "Notes", body: n.locked ? "" : (documents[n.id]?.searchText ?? ""),
                       date: n.modifiedAt)
        }
    }
}
