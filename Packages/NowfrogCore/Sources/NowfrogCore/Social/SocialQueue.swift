import Foundation

extension ActivityKind {
    /// Handed to the Social queue (or copied for it).
    public static let shared = ActivityKind(rawValue: "shared")
    public static let starred = ActivityKind(rawValue: "starred")
}

/// Something another section wants to post: an article, a page, a photo link.
public struct SocialQueueItem: Equatable, Hashable, Sendable {
    public var title: String
    public var url: URL
    /// The owner's own words, put before the title.
    public var note: String?
    public var source: AppSection

    public init(title: String, url: URL, note: String? = nil, source: AppSection) {
        self.title = title
        self.url = url
        self.note = note
        self.source = source
    }

    /// Text for a draft or the clipboard: note, blank line, title, link.
    public var composedText: String {
        var parts: [String] = []
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { parts.append(t) }
        parts.append(url.absoluteString)
        let body = parts.joined(separator: "\n")
        if let n = note?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty { return n + "\n\n" + body }
        return body
    }
}

public enum SocialQueueOutcome: Equatable, Sendable {
    /// Added to the BufferBuddy queue as a draft.
    case queued
    /// No queue available: the text was copied (or offered to the share sheet) instead.
    case copied
}

/// Where "Send to Social queue" goes. The Social (BufferBuddy) section provides the real one; until it is wired in,
/// the app uses a clipboard/share-sheet fallback.
public protocol SocialQueueSink: Sendable {
    func enqueue(_ item: SocialQueueItem) async throws -> SocialQueueOutcome
}

/// Keeps what it receives (tests, previews).
public actor RecordingSocialQueueSink: SocialQueueSink {
    public private(set) var items: [SocialQueueItem] = []

    public init() {}

    public func enqueue(_ item: SocialQueueItem) async throws -> SocialQueueOutcome {
        items.append(item)
        return .queued
    }
}
