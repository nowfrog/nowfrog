import Foundation
import NowfrogCore
import Observation

/// Lyrics loaded this session, per track (SF `state/lyrics.ts`): reopening the view shows them at once; at most 30
/// tracks kept (oldest out); one load per track at a time; an earlier error is retried, a ready result is not.
@MainActor
@Observable
final class LyricsStore {
    static let maxEntries = 30

    enum State: Equatable {
        case loading
        case ready(Lyrics)
        /// Nothing cached and no network ("Lyrics Unavailable Offline").
        case error
    }

    private(set) var entries: [String: LyricsLoad] = [:]
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var inflight: Set<String> = []
    @ObservationIgnored private let library: MusicLibrary
    @ObservationIgnored private let lrclib: LrclibClient

    init(library: MusicLibrary, lrclib: LrclibClient) {
        self.library = library
        self.lrclib = lrclib
    }

    func state(_ trackId: String) -> State {
        switch entries[trackId] {
        case nil: .loading
        case .error: .error
        case .ready(let l): .ready(l)
        }
    }

    /// Cache, then LRCLIB. The result stays tied to its track: if the track changed meanwhile it is still cached, but
    /// the view (reading the current track) does not show it. `playerDuration` is used when the track has none.
    func ensure(_ track: Track, playerDuration: Double) {
        if case .ready = entries[track.id] { return }
        guard !inflight.contains(track.id) else { return }
        if entries[track.id] != nil { forget(track.id) }
        inflight.insert(track.id)
        let library = self.library, lrclib = self.lrclib
        let deps = LyricsLoadDeps(
            cached: { id in try await library.cachedLyrics(id) },
            fetch: { t, d in try await lrclib.fetchLyrics(t, durationSec: d) },
            save: { id, l in try await library.saveLyrics(id, l) },
            now: { Int64(Date().timeIntervalSince1970 * 1000) })
        let duration = LyricsLoader.durationSec(track: Double(track.durationSec), player: playerDuration)
        Task { [weak self] in
            let result = await LyricsLoader.load(deps, track, durationSec: duration)
            guard let self else { return }
            self.remember(track.id, result)
            self.inflight.remove(track.id)
        }
    }

    private func remember(_ id: String, _ result: LyricsLoad) {
        order.removeAll { $0 == id }
        order.append(id)
        while order.count > Self.maxEntries { entries[order.removeFirst()] = nil }
        entries[id] = result
    }

    private func forget(_ id: String) {
        order.removeAll { $0 == id }
        entries[id] = nil
    }
}
