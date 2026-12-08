import Foundation

// Result types of the stats queries (SF `core/stats/queries.ts`). Minutes = SUM(listened_sec) / 60.

/// First and last start of a play (provisional rows included).
public struct PlayBounds: Equatable, Sendable {
    public var first: Int64
    public var last: Int64
    public init(first: Int64, last: Int64) { self.first = first; self.last = last }
}

/// Fingerprint of `plays` for the stats memo, with the first start of a play (nil without plays).
public struct PlaysStamp: Equatable, Sendable {
    public var stamp: String
    public var first: Int64?
    public init(stamp: String, first: Int64?) { self.stamp = stamp; self.first = first }
}

/// SF `Totals`.
public struct StatsTotals: Equatable, Sendable {
    public var minutes: Double
    /// Counted plays.
    public var plays: Int
    public var skips: Int
    /// Distinct tracks with at least one counted play.
    public var tracks: Int
    public init(minutes: Double, plays: Int, skips: Int, tracks: Int) {
        self.minutes = minutes; self.plays = plays; self.skips = skips; self.tracks = tracks
    }
    public static let zero = StatsTotals(minutes: 0, plays: 0, skips: 0, tracks: 0)
}

public struct RankedArtist: Equatable, Sendable {
    public var key: String
    public var name: String
    public var artistId: String?
    /// `followed_artists.artwork_url`, otherwise the cover of the group's most played track.
    public var artworkUrl: String?
    public var minutes: Double
    public var plays: Int
    public init(key: String, name: String, artistId: String? = nil, artworkUrl: String? = nil, minutes: Double, plays: Int) {
        self.key = key; self.name = name; self.artistId = artistId; self.artworkUrl = artworkUrl
        self.minutes = minutes; self.plays = plays
    }
}

public struct RankedTrack: Equatable, Sendable {
    public var track: Track
    public var minutes: Double
    /// Counted plays, exact: the UI shows it ("12 plays").
    public var plays: Int
    public init(track: Track, minutes: Double, plays: Int) { self.track = track; self.minutes = minutes; self.plays = plays }
}

public struct RankedAlbum: Equatable, Sendable {
    public var key: String
    public var title: String
    /// Only for albums grouped by id.
    public var albumId: String?
    public var artists: [String]
    public var artworkUrl: String?
    public var minutes: Double
    public var plays: Int
    public init(key: String, title: String, albumId: String? = nil, artists: [String], artworkUrl: String? = nil,
                minutes: Double, plays: Int) {
        self.key = key; self.title = title; self.albumId = albumId; self.artists = artists; self.artworkUrl = artworkUrl
        self.minutes = minutes; self.plays = plays
    }
}

/// SF `Buckets`: minutes per local day (`localDay` number), per hour (24) and per weekday (Monday = 0).
public struct StatsBuckets: Equatable, Sendable {
    public var byDay: [Int64: Double]
    public var byHour: [Double]
    public var byWeekday: [Double]
    public init(byDay: [Int64: Double] = [:], byHour: [Double] = Array(repeating: 0, count: 24),
                byWeekday: [Double] = Array(repeating: 0, count: 7)) {
        self.byDay = byDay; self.byHour = byHour; self.byWeekday = byWeekday
    }
}

/// Local hours `[from, to)`; with `to <= from` the window crosses midnight (night 23–5). `segs` from offsetSegments.
public struct StatsHourWindow: Equatable, Sendable {
    public var from: Int
    public var to: Int
    public var segs: [OffsetSegment]
    public init(from: Int, to: Int, segs: [OffsetSegment]) { self.from = from; self.to = to; self.segs = segs }
}

public struct TopTracksOptions: Equatable, Sendable {
    /// Only the tracks of an artist group (`RankedArtist.key`).
    public var artistKey: String?
    /// Only the plays in these local hours.
    public var hours: StatsHourWindow?
    public init(artistKey: String? = nil, hours: StatsHourWindow? = nil) { self.artistKey = artistKey; self.hours = hours }
}

/// An artist back after a long pause: `at` is the comeback play, `gapDays` the whole days of pause.
public struct Comeback: Equatable, Sendable {
    public var key: String
    public var name: String
    public var artistId: String?
    public var gapDays: Int
    public var at: Int64
    public init(key: String, name: String, artistId: String? = nil, gapDays: Int, at: Int64) {
        self.key = key; self.name = name; self.artistId = artistId; self.gapDays = gapDays; self.at = at
    }
}

/// Track on repeat: `plays` counted plays in the best window, which ends with the play `at`.
public struct LoopTrack: Equatable, Sendable {
    public var track: Track
    public var plays: Int
    public var at: Int64
    public init(track: Track, plays: Int, at: Int64) { self.track = track; self.plays = plays; self.at = at }
}

public struct SkippedTrack: Equatable, Sendable {
    public var track: Track
    public var skips: Int
    public init(track: Track, skips: Int) { self.track = track; self.skips = skips }
}

/// Per-play weighted means: integrated loudness (LUFS) and linear RMS (mean of track start and end).
public struct EnergyBucket: Equatable, Sendable {
    public var plays: Int
    public var loudness: Double
    public var rms: Double
    public init(plays: Int, loudness: Double, rms: Double) { self.plays = plays; self.loudness = loudness; self.rms = rms }
    public static let empty = EnergyBucket(plays: 0, loudness: 0, rms: 0)
}

/// SF `Energy`.
public struct StatsEnergy: Equatable, Sendable {
    /// Distinct tracks with a valid analysis among the period's counted plays.
    public var analyzedTracks: Int
    /// 24 entries (local hour); without plays `EnergyBucket.empty`.
    public var byHour: [EnergyBucket]
    /// 7 entries, Monday = 0.
    public var byWeekday: [EnergyBucket]
    /// nil without analysed plays.
    public var overall: EnergyBucket?
    public init(analyzedTracks: Int, byHour: [EnergyBucket], byWeekday: [EnergyBucket], overall: EnergyBucket?) {
        self.analyzedTracks = analyzedTracks; self.byHour = byHour; self.byWeekday = byWeekday; self.overall = overall
    }
}

public struct MoodListening: Equatable, Sendable {
    public var params: String
    /// Original title saved in mood_titles.
    public var title: String
    public var minutes: Double
    public init(params: String, title: String, minutes: Double) { self.params = params; self.title = title; self.minutes = minutes }
}

/// SF `PeriodSummary`.
public struct StatsPeriodSummary: Equatable, Sendable {
    public var totals: StatsTotals
    public var artists: [RankedArtist]
    public var tracks: [RankedTrack]
    public var albums: [RankedAlbum]
    public init(totals: StatsTotals, artists: [RankedArtist], tracks: [RankedTrack], albums: [RankedAlbum]) {
        self.totals = totals; self.artists = artists; self.tracks = tracks; self.albums = albums
    }
}

/// Result of `StatsQueries.discovery`: new artists and their share (0...1) of the period's counted minutes.
public struct StatsDiscovery: Equatable, Sendable {
    public var artists: [RankedArtist]
    public var minutesShare: Double
    public init(artists: [RankedArtist], minutesShare: Double) { self.artists = artists; self.minutesShare = minutesShare }
}

/// All-time counts for the milestones (counted plays). `night`: local hour in [0, nightEndHour); `fan`: plays of the
/// most played artist; `explorer`: artists with their first play in the local month that has most, after the warm-up;
/// `album`: times an album was played in a row (albumRunMin consecutive plays from the same album context, no skips).
public struct MilestoneCounts: Equatable, Sendable {
    /// Distinct artists (key of the track's first artist).
    public var artists: Int
    public var night: Int
    public var fan: Int
    public var explorer: Int
    public var album: Int
    public init(artists: Int, night: Int, fan: Int, explorer: Int, album: Int) {
        self.artists = artists; self.night = night; self.fan = fan; self.explorer = explorer; self.album = album
    }
}

/// A play of the history, for the export (CSV and JSON).
public struct HistoryRow: Equatable, Sendable {
    public var id: Int64
    public var startedAt: Int64
    public var title: String
    public var artists: [String]
    public var album: String?
    public var listenedSec: Double
    public var counted: Bool
    public var skipped: Bool
    public var contextType: String?
    public init(id: Int64, startedAt: Int64, title: String, artists: [String], album: String?, listenedSec: Double,
                counted: Bool, skipped: Bool, contextType: String?) {
        self.id = id; self.startedAt = startedAt; self.title = title; self.artists = artists; self.album = album
        self.listenedSec = listenedSec; self.counted = counted; self.skipped = skipped; self.contextType = contextType
    }
}
