import Foundation

/// Downloadable collections (same `kind` values as the downloader and `collection_downloads`).
public enum CollectionKind: String, Codable, Sendable { case album, playlist, liked }

public enum TrackDownloadAction: String, Sendable { case download, retry, remove }

public enum CollectionDownloadState: Equatable, Sendable {
    case none
    /// Tracks still queued or downloading.
    case downloading(done: Int, total: Int)
    /// Nothing left in the queue but some tracks failed.
    case incomplete(done: Int, total: Int, failed: Int)
    case done(total: Int)
}

public enum DownloadButtonShape: String, Sendable { case arrow, ring, filled }

/// The queue's pause as the downloader reports it.
public struct DownloadPause: Equatable, Sendable {
    public var reason: PauseReason?
    /// With a space pause: bytes to free, if known.
    public var missingBytes: Int64?
    public init(reason: PauseReason?, missingBytes: Int64? = nil) { self.reason = reason; self.missingBytes = missingBytes }
}

/// Download state as the UI shows it (SF `core/downloads/view.ts`): track menu, page button and label.
public enum DownloadView {
    /// "Liked Songs" is a single collection: fixed id.
    public static let likedCollectionId = "liked"

    /// R22: every track with a download (any state) has Remove; a failed one also Retry; none → Download.
    public static func trackActions(status: DownloadStatus?) -> [TrackDownloadAction] {
        guard let status else { return [.download] }
        return status == .failed ? [.retry, .remove] : [.remove]
    }

    /// Collection state from its tracks' states (one per unique track; nil = no download row yet).
    public static func collectionState(downloaded: Bool, _ statuses: [DownloadStatus?]) -> CollectionDownloadState {
        guard downloaded else { return .none }
        let total = statuses.count
        let done = statuses.filter { $0 == .done }.count
        let failed = statuses.filter { $0 == .failed }.count
        if done == total { return .done(total: total) }
        if total - done - failed == 0 { return .incomplete(done: done, total: total, failed: failed) }
        return .downloading(done: done, total: total)
    }

    public static func buttonShape(_ s: CollectionDownloadState) -> DownloadButtonShape {
        switch s {
        case .none: .arrow
        case .done: .filled
        case .downloading, .incomplete: .ring
        }
    }

    private static func failed(_ n: Int, _ tr: SFTranslator) -> SFParam { .string(tr.t("downloads.failed", ["count": .number(Double(n))])) }

    /// Line under the page title; nil when the collection is not downloaded.
    public static func label(_ s: CollectionDownloadState, _ pause: DownloadPause, _ tr: SFTranslator) -> String? {
        switch s {
        case .none: return nil
        case .done: return tr.t("downloads.downloaded")
        case .incomplete(let done, let total, let f):
            return tr.t("downloads.incomplete", ["done": .number(Double(done)), "total": .number(Double(total)), "failed": failed(f, tr)])
        case .downloading(let done, let total):
            if pause.reason == .space {
                if let m = pause.missingBytes, m > 0 { return tr.t("downloads.pausedSpaceNeed", ["size": .string(StorageLabels.format(Double(m), tr))]) }
                return tr.t("downloads.pausedSpace")
            }
            if pause.reason == .network { return tr.t("downloads.waitingNetwork") }
            return tr.t("downloads.progress", ["done": .number(Double(done)), "total": .number(Double(total))])
        }
    }

    /// VoiceOver label of the page button: like the visible line (pause included), with "songs".
    public static func a11yLabel(_ s: CollectionDownloadState, _ pause: DownloadPause, _ tr: SFTranslator) -> String {
        switch s {
        case .none: return tr.t("downloads.a11y.download")
        case .done: return tr.t("downloads.downloaded")
        case .incomplete(let done, let total, let f):
            return tr.t("downloads.a11y.incomplete", ["done": .number(Double(done)), "total": .number(Double(total)), "failed": failed(f, tr)])
        case .downloading(let done, let total):
            let progress = SFParam.string(tr.t("downloads.a11y.progress", ["done": .number(Double(done)), "total": .number(Double(total))]))
            if pause.reason == .space {
                if let m = pause.missingBytes, m > 0 {
                    return tr.t("downloads.a11y.pausedSpaceNeed", ["size": .string(StorageLabels.format(Double(m), tr)), "progress": progress])
                }
                return tr.t("downloads.a11y.pausedSpace", ["progress": progress])
            }
            if pause.reason == .network { return tr.t("downloads.a11y.waitingNetwork", ["progress": progress]) }
            return tr.t("downloads.a11y.downloading", ["done": .number(Double(done)), "total": .number(Double(total))])
        }
    }

    /// Ring progress (0–1): finished tracks plus the written part of those downloading.
    public static func fraction(done: Int, total: Int, partial: Double = 0) -> Double {
        guard total > 0 else { return 1 }
        return min(1, max(0, (Double(done) + partial) / Double(total)))
    }

    /// Track ids without duplicates, in first-occurrence order.
    public static func uniqueTrackIds(_ tracks: [Track]) -> [String] {
        var seen = Set<String>()
        return tracks.compactMap { seen.insert($0.id).inserted ? $0.id : nil }
    }
}

/// Settings storage text (SF `core/settings/labels.ts` formatStorage): decimal MB/GB as iOS Settings, at most one
/// decimal without a trailing ",0", the active language's separator; "0,1 MB" minimum for a non-zero value.
public enum StorageLabels {
    private static func round1(_ x: Double) -> Double { ((x * 10) + 0.5).rounded(.down) / 10 }
    private static func round0(_ x: Double) -> Double { (x + 0.5).rounded(.down) }

    public static func format(_ bytes: Double, _ tr: SFTranslator) -> String {
        guard bytes.isFinite, bytes > 0 else { return "0 MB" }
        let mb = bytes / 1_000_000
        if mb < 10 { return "\(tr.number(max(0.1, round1(mb)), maxFractionDigits: 1)) MB" }
        if round0(mb) < 1000 { return "\(tr.number(round0(mb))) MB" }
        let gb = bytes / 1_000_000_000
        if round1(gb) < 100 { return "\(tr.number(round1(gb), maxFractionDigits: 1)) GB" }
        return "\(tr.number(round0(gb))) GB"
    }
}
