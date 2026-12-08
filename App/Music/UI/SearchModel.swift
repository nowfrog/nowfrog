import NowfrogCore
import Observation

/// Search text and results, owned by MusicService so they survive view rebuilds.
@MainActor
@Observable
final class SearchModel {
    var query = ""
    var results: [Track] = []
    var searching = false
    var error: String?
    var lastQuery = ""
}
