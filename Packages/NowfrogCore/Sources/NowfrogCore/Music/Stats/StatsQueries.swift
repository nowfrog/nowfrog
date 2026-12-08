import Foundation

/// Aggregate stats queries (SF `core/stats/queries.ts`): totals, local-time distributions and rankings of artists,
/// tracks and albums. Minutes = SUM(listened_sec) / 60. Totals and distributions count every row; rankings only
/// counted plays (counted = 1). First aggregate per track on plays, then join tracks and group.
///
/// Indexes are named with INDEXED BY (without the index the query fails instead of slowing down, and tests see it):
/// - plays_time_cover (started_at, ...): short periods and every read by time slice or offset span;
/// - plays_track_cover (counted, track_id, started_at, listened_sec): per-track aggregations on long periods, loops
///   and the first play of a track.
public struct StatsQueries: Sendable {
    /// SF `ANALYSIS_VERSION` (automix/analysis.ts): analyses from v1 up to this one feed the energy.
    public static let analysisVersion = AutoMixAnalysis.analysisVersion
    /// End (excluded) of the night hours of the milestones: midnight to 5.
    public static let nightEndHour = 5
    /// Explorer warm-up (SF Ruling R1, 18/11): neither the local month of the first counted play ever nor the months
    /// starting within 30 days of it count, otherwise a new user would win it at once.
    public static let explorerWarmupMs: Int64 = 30 * 86_400_000
    /// Consecutive plays from the same album for it to count as «played in a row».
    public static let albumRunMin = 8
    /// Artist group key: first artist of the track, lower-cased and trimmed.
    public static let artistKeySql = "lower(trim(json_extract(t.artists_json, '$[0]')))"

    public let db: SQLiteDB
    public init(db: SQLiteDB) { self.db = db }

    // MARK: SQL pieces

    private static let hourMs: Int64 = 3_600_000
    private static let dayMs: Int64 = 86_400_000
    /// From this length on a period is read per track (plays_track_cover): measured, year yes, month no.
    private static let longRangeMs: Int64 = 120 * dayMs
    private static let timeCover = MusicSchema.playsTimeCover
    private static let trackCover = MusicSchema.playsTrackCover

    /// Album key: album_id, otherwise name + artist key (NULL without album or without artist).
    private static let albumKeySql = "COALESCE(t.album_id, 'name:' || lower(t.album) || '|' || NULLIF(\(artistKeySql), ''))"

    private static let trackCols = "t.id, t.title, t.artists_json, t.artist_id, t.album, t.album_id, t.duration_sec, t.artwork_url"

    /// Index for a period's counted plays grouped by track.
    private static func countedIndex(_ r: StatsTimeRange) -> String {
        r.end - r.start >= longRangeMs ? trackCover : timeCover
    }

    /// Counted plays per track in the period: seconds `s`, count `n`, last start `last`. Params: start, end.
    private static func ptSql(_ r: StatsTimeRange, materialized: Bool = false) -> String {
        let mat = materialized ? "MATERIALIZED " : ""
        return """
            pt AS \(mat)(
              SELECT track_id, SUM(listened_sec) s, COUNT(*) n, MAX(started_at) last FROM plays INDEXED BY \(countedIndex(r))
              WHERE counted = 1 AND started_at >= ? AND started_at < ? GROUP BY track_id)
            """
    }

    /// Local instant of a play `p` in its span `seg`, integer: a fractional started_at from a backup must not give
    /// fractional hours or days.
    private static let locSql = "(CAST(p.started_at AS INTEGER) + seg.o)"
    private static let hourSql = "((\(locSql) / \(hourMs)) % 24)"

    /// Weekday (Monday = 0) of an integer local day (`localDay` number): day 0 is a Thursday.
    private static func weekdaySql(_ daySql: String) -> String { "((\(daySql) + 3) % 7)" }

    /// Plays `p` in the spans `seg` (clipped on the period by segmentsCte): only the span bounds, no WHERE on the period.
    private static let joinSegSql = "FROM plays p INDEXED BY \(timeCover) JOIN seg ON p.started_at >= seg.a AND p.started_at < seg.b"

    /// Local days `d(k, kmax, o, a, b)` of every span of `seg`; a day split between two spans comes out twice.
    private static let daysCte = """
        d(k, kmax, o, a, b) AS (
                   SELECT (a + o) / \(dayMs), (b - 1 + o) / \(dayMs), o, a, b FROM seg
                   UNION ALL SELECT k + 1, kmax, o, a, b FROM d WHERE k < kmax
                 )
        """
    private static let dayRangeSql = "started_at >= MAX(d.a, d.k * \(dayMs) - d.o) AND started_at < MIN(d.b, (d.k + 1) * \(dayMs) - d.o)"

    /// CTE `seg(a, b, o)` of the offset spans, to put after `WITH`, clipped on `within` if given (spans outside are
    /// dropped). Values cast to integer. Without spans: an empty table.
    public static func segmentsCte(_ segs: [OffsetSegment], within: StatsTimeRange? = nil) -> (sql: String, params: [Int64]) {
        let clipped: [OffsetSegment]
        if let within {
            clipped = segs.map { OffsetSegment(start: max($0.start, within.start), end: min($0.end, within.end), offsetMs: $0.offsetMs) }
        } else {
            clipped = segs
        }
        let rows = clipped.filter { $0.end > $0.start }
        if rows.isEmpty { return ("seg(a, b, o) AS (SELECT 0, 0, 0 WHERE 0)", []) }
        let one = "(CAST(? AS INTEGER), CAST(? AS INTEGER), CAST(? AS INTEGER))"
        let values = Array(repeating: one, count: rows.count).joined(separator: ", ")
        let params = rows.flatMap { [$0.start, $0.end, $0.offsetMs] }
        return ("seg(a, b, o) AS (VALUES \(values))", params)
    }

    /// Artist ranking CTEs on `pt` (then artistCols and artistFrom). One parameter: the limit (-1 = all).
    private static func artistCtes(_ keyFilter: String = "") -> String {
        """
        aj AS MATERIALIZED (
                   SELECT \(artistKeySql) AS k, t.artists_json, t.id, t.artist_id, t.artwork_url, pt.s, pt.n, pt.last
                   FROM pt JOIN tracks t ON t.id = pt.track_id
                 ),
                 ag AS MATERIALIZED (
                   SELECT k, SUM(s) AS s, SUM(n) AS n, MAX(last) AS last
                   FROM aj WHERE k IS NOT NULL AND k <> '' \(keyFilter)
                   GROUP BY k ORDER BY s DESC, n DESC, last DESC, k LIMIT ?
                 ),
                 aw AS (
                   SELECT aj.k,
                     FIRST_VALUE(trim(json_extract(aj.artists_json, '$[0]'))) OVER byId AS name,
                     FIRST_VALUE(aj.artist_id) OVER byId AS artist_id,
                     FIRST_VALUE(aj.artwork_url)
                       OVER (PARTITION BY aj.k ORDER BY aj.artwork_url IS NULL, aj.s DESC, aj.n DESC, aj.last DESC, aj.id) AS track_art
                   FROM aj WHERE aj.k IN (SELECT k FROM ag)
                   WINDOW byId AS (PARTITION BY aj.k ORDER BY aj.artist_id IS NULL, aj.last DESC, aj.id)
                 ),
                 anm AS (SELECT k, MAX(name) AS name, MAX(artist_id) AS artist_id, MAX(track_art) AS track_art FROM aw GROUP BY k)
        """
    }

    private static let artistFrom = "FROM ag JOIN anm ON anm.k = ag.k LEFT JOIN followed_artists fa ON fa.artist_id = anm.artist_id"
    private static let artistCols = "ag.k, anm.name, anm.artist_id, COALESCE(fa.artwork_url, anm.track_art) AS artwork_url, ag.s, ag.n"
    private static let artistOrder = "ag.s DESC, ag.n DESC, ag.last DESC, ag.k"

    /// Album ranking CTEs on `pt` (then albumFrom). One parameter: the limit.
    private static let albumCtes = """
        bj AS MATERIALIZED (
                   SELECT \(albumKeySql) AS k, t.id, t.album_id, t.album, t.artists_json, t.artwork_url, pt.s, pt.n, pt.last
                   FROM pt JOIN tracks t ON t.id = pt.track_id
                   WHERE t.album IS NOT NULL
                 ),
                 bg AS MATERIALIZED (
                   SELECT k, MAX(album_id) AS album_id, SUM(s) AS s, SUM(n) AS n, MAX(last) AS last
                   FROM bj WHERE k IS NOT NULL
                   GROUP BY k ORDER BY s DESC, n DESC, last DESC, k LIMIT ?
                 ),
                 bw AS (
                   SELECT bj.k,
                     FIRST_VALUE(bj.album) OVER recent AS title,
                     FIRST_VALUE(trim(json_extract(bj.artists_json, '$[0]'))) OVER recent AS artist,
                     FIRST_VALUE(bj.artwork_url)
                       OVER (PARTITION BY bj.k ORDER BY bj.artwork_url IS NULL, bj.last DESC, bj.id) AS artwork_url
                   FROM bj WHERE bj.k IN (SELECT k FROM bg)
                   WINDOW recent AS (PARTITION BY bj.k ORDER BY bj.last DESC, bj.id)
                 ),
                 bnm AS (SELECT k, MAX(title) AS title, MAX(artist) AS artist, MAX(artwork_url) AS artwork_url FROM bw GROUP BY k)
        """
    private static let albumFrom = "FROM bg JOIN bnm ON bnm.k = bg.k LEFT JOIN saved_albums sa ON sa.album_id = bg.album_id"
    private static let albumArtists = "COALESCE(sa.artists_json, CASE WHEN bnm.artist IS NULL THEN '[]' ELSE json_array(bnm.artist) END)"
    private static let albumOrder = "bg.s DESC, bg.n DESC, bg.last DESC, bg.k"

    /// Track order on `pt` JOIN tracks t: plays, minutes, most recent play.
    private static let trackOrder = "pt.n DESC, pt.s DESC, pt.last DESC, t.id"

    // MARK: row helpers

    private static func ints(_ values: [Int64]) -> [SQLValue] { values.map { .int($0) } }
    private static func minutes(_ v: SQLValue?) -> Double { (v?.double ?? 0) / 60 }
    private static func count(_ v: SQLValue?) -> Int { Int(v?.int ?? 0) }

    private static func artist(_ row: SQLRow) -> RankedArtist {
        RankedArtist(key: row["k"]?.string ?? "", name: row["name"]?.string ?? "", artistId: row["artist_id"]?.string,
                     artworkUrl: row["artwork_url"]?.string, minutes: minutes(row["s"]), plays: count(row["n"]))
    }

    private static func album(_ row: SQLRow, title: String?) -> RankedAlbum {
        RankedAlbum(key: row["k"]?.string ?? "", title: title ?? "", albumId: row["album_id"]?.string,
                    artists: MusicLibrary.strings(row["artists_json"]?.string ?? "[]"), artworkUrl: row["artwork_url"]?.string,
                    minutes: minutes(row["s"]), plays: count(row["n"]))
    }

    private static func rankedTrack(_ row: SQLRow) -> RankedTrack {
        RankedTrack(track: MusicLibrary.rowToTrack(row), minutes: minutes(row["s"]), plays: count(row["n"]))
    }

    // MARK: queries

    /// First and last start of a play (provisional rows included); nil without plays.
    public func playBounds() async throws -> PlayBounds? {
        let row = try await db.query("SELECT MIN(started_at) AS first, MAX(started_at) AS last FROM plays").first
        guard let first = row?["first"]?.int, let last = row?["last"]?.int else { return nil }
        return PlayBounds(first: first, last: last)
    }

    /// Fingerprint of plays for the stats memo: changes with a new play, with the end of a recent one (the last 16
    /// rows) and, in practice, with a restore (row count, last id, first and last start). Index reads only.
    public func playsStamp() async throws -> PlaysStamp {
        let row = try await db.query("""
            SELECT (SELECT COUNT(*) FROM plays) AS n, (SELECT MAX(id) FROM plays) AS id,
              (SELECT MIN(started_at) FROM plays) AS f, (SELECT MAX(started_at) FROM plays) AS l,
              (SELECT group_concat(id || ':' || listened_sec || ':' || counted || ':' || skipped, ',')
                 FROM (SELECT id, listened_sec, counted, skipped FROM plays ORDER BY id DESC LIMIT 16)) AS tail
            """).first ?? [:]
        let parts = [Self.render(row["n"]) ?? "0", Self.render(row["id"]) ?? "", Self.render(row["f"]) ?? "",
                     Self.render(row["l"]) ?? "", Self.render(row["tail"]) ?? ""]
        return PlaysStamp(stamp: parts.joined(separator: "|"), first: row["f"]?.int)
    }

    private static func render(_ v: SQLValue?) -> String? {
        switch v {
        case .int(let i)?: return String(i)
        case .real(let d)?: return String(d)
        case .text(let s)?: return s
        default: return nil
        }
    }

    public func totals(_ r: StatsTimeRange) async throws -> StatsTotals {
        // distinct tracks apart: with the per-track index (long periods) they are already in order, no sorting
        let sql = """
            SELECT SUM(listened_sec) AS s,
              COUNT(CASE WHEN counted = 1 THEN 1 END) AS plays,
              COUNT(CASE WHEN skipped = 1 THEN 1 END) AS skips,
              (SELECT COUNT(DISTINCT track_id) FROM plays INDEXED BY \(Self.countedIndex(r))
                 WHERE counted = 1 AND started_at >= ? AND started_at < ?) AS tracks
            FROM plays INDEXED BY \(Self.timeCover) WHERE started_at >= ? AND started_at < ?
            """
        let row = try await db.query(sql, Self.ints([r.start, r.end, r.start, r.end])).first ?? [:]
        return StatsTotals(minutes: Self.minutes(row["s"]), plays: Self.count(row["plays"]), skips: Self.count(row["skips"]),
                           tracks: Self.count(row["tracks"]))
    }

    /// `segs` covers `r` (offsetSegments): rows outside the spans are not counted.
    public func buckets(_ r: StatsTimeRange, segs: [OffsetSegment]) async throws -> StatsBuckets {
        var out = StatsBuckets()
        if segs.isEmpty || r.end <= r.start { return out }
        // Per day: one sum over an index range per local day of every span; per hour: one aggregation on the spans.
        let seg = Self.segmentsCte(segs, within: r)
        let sql = """
            WITH \(seg.sql),
             \(Self.daysCte)
             SELECT 0 AS kind, k, \(Self.weekdaySql("k")) AS wd,
               (SELECT SUM(listened_sec) FROM plays INDEXED BY \(Self.timeCover) WHERE \(Self.dayRangeSql)) AS s
             FROM d
             UNION ALL
             SELECT 1 AS kind, \(Self.hourSql) AS k, 0 AS wd, SUM(p.listened_sec) AS s \(Self.joinSegSql) GROUP BY k
            """
        let rows = try await db.query(sql, Self.ints(seg.params))
        for row in rows {
            guard let s = row["s"]?.double, let k = row["k"]?.int else { continue }
            let min = s / 60
            if row["kind"]?.int == 1 {
                if (0..<24).contains(k) { out.byHour[Int(k)] += min }
            } else {
                out.byDay[k, default: 0] += min
                let wd = Int(row["wd"]?.int ?? 0)
                if (0..<7).contains(wd) { out.byWeekday[wd] += min }
            }
        }
        return out
    }

    /// By minutes, then plays, then most recent play.
    public func topArtists(_ r: StatsTimeRange, limit: Int) async throws -> [RankedArtist] {
        let sql = """
            WITH \(Self.ptSql(r)),
             \(Self.artistCtes())
             SELECT \(Self.artistCols) \(Self.artistFrom) ORDER BY \(Self.artistOrder)
            """
        return try await db.query(sql, Self.ints([r.start, r.end, Int64(limit)])).map(Self.artist)
    }

    /// By plays, then minutes, then most recent play.
    public func topTracks(_ r: StatsTimeRange, limit: Int, options: TopTracksOptions = TopTracksOptions()) async throws -> [RankedTrack] {
        var params: [SQLValue] = []
        let cte: String
        if let hours = options.hours {
            let seg = Self.segmentsCte(hours.segs, within: r)
            let h = Self.hourSql
            let hourCond = hours.from < hours.to ? "\(h) >= ? AND \(h) < ?" : "(\(h) >= ? OR \(h) < ?)"
            cte = """
                \(seg.sql),
                 pt AS (SELECT p.track_id, SUM(p.listened_sec) s, COUNT(*) n, MAX(p.started_at) last \(Self.joinSegSql)
                   WHERE p.counted = 1 AND \(hourCond) GROUP BY p.track_id)
                """
            params += Self.ints(seg.params)
            params += Self.ints([Int64(hours.from), Int64(hours.to)])
        } else {
            cte = Self.ptSql(r)
            params += Self.ints([r.start, r.end])
        }
        var whereSql = ""
        if let key = options.artistKey {
            whereSql = "WHERE \(Self.artistKeySql) = ?"
            params.append(.text(key))
        }
        params.append(.int(Int64(limit)))
        let sql = """
            WITH \(cte)
             SELECT \(Self.trackCols), pt.s, pt.n FROM pt JOIN tracks t ON t.id = pt.track_id
             \(whereSql)
             ORDER BY \(Self.trackOrder)
             LIMIT ?
            """
        return try await db.query(sql, params).map(Self.rankedTrack)
    }

    /// By minutes, then plays, then most recent play.
    public func topAlbums(_ r: StatsTimeRange, limit: Int) async throws -> [RankedAlbum] {
        let sql = """
            WITH \(Self.ptSql(r)),
             \(Self.albumCtes)
             SELECT bg.k, bg.album_id, bnm.title, \(Self.albumArtists) AS artists_json, bnm.artwork_url, bg.s, bg.n
             \(Self.albumFrom) ORDER BY \(Self.albumOrder)
            """
        let rows = try await db.query(sql, Self.ints([r.start, r.end, Int64(limit)]))
        return rows.map { Self.album($0, title: $0["title"]?.string) }
    }

    /// Totals and the three rankings of the period in one statement: the per-track aggregation runs once.
    public func periodSummary(_ r: StatsTimeRange, limit: Int) async throws -> StatsPeriodSummary {
        let sql = """
            WITH \(Self.ptSql(r, materialized: true)),
             tot AS (
               SELECT SUM(listened_sec) AS s, COUNT(CASE WHEN skipped = 1 THEN 1 END) AS skips
               FROM plays INDEXED BY \(Self.timeCover) WHERE started_at >= ? AND started_at < ?
             ),
             \(Self.artistCtes()),
             \(Self.albumCtes),
             tt AS (
               SELECT \(Self.trackCols), pt.s, pt.n, ROW_NUMBER() OVER (ORDER BY \(Self.trackOrder)) AS pos
               FROM pt JOIN tracks t ON t.id = pt.track_id ORDER BY \(Self.trackOrder) LIMIT ?
             )
             SELECT 0 AS kind, ROW_NUMBER() OVER (ORDER BY \(Self.artistOrder)) AS pos, ag.k, anm.name, NULL AS artists_json,
               anm.artist_id, NULL AS album, NULL AS album_id, NULL AS duration_sec,
               COALESCE(fa.artwork_url, anm.track_art) AS artwork_url, NULL AS id, ag.s, ag.n, NULL AS skips, NULL AS tracks
             \(Self.artistFrom)
             UNION ALL
             SELECT 1, pos, NULL, title, artists_json, artist_id, album, album_id, duration_sec, artwork_url, id, s, n, NULL, NULL
             FROM tt
             UNION ALL
             SELECT 2, ROW_NUMBER() OVER (ORDER BY \(Self.albumOrder)), bg.k, bnm.title, \(Self.albumArtists), NULL, NULL, bg.album_id,
               NULL, bnm.artwork_url, NULL, bg.s, bg.n, NULL, NULL
             \(Self.albumFrom)
             UNION ALL
             SELECT 3, 0, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, tot.s,
               (SELECT SUM(n) FROM pt), tot.skips, (SELECT COUNT(*) FROM pt)
             FROM tot
             ORDER BY kind, pos
            """
        let l = Int64(limit)
        let rows = try await db.query(sql, Self.ints([r.start, r.end, r.start, r.end, l, l, l]))
        var out = StatsPeriodSummary(totals: .zero, artists: [], tracks: [], albums: [])
        for row in rows {
            switch row["kind"]?.int ?? 3 {
            case 0:
                out.artists.append(Self.artist(row))
            case 1:
                out.tracks.append(Self.summaryTrack(row))
            case 2:
                out.albums.append(Self.album(row, title: row["name"]?.string))
            default:
                out.totals = StatsTotals(minutes: Self.minutes(row["s"]), plays: Self.count(row["n"]),
                                         skips: Self.count(row["skips"]), tracks: Self.count(row["tracks"]))
            }
        }
        return out
    }

    private static func summaryTrack(_ row: SQLRow) -> RankedTrack {
        let track = Track(id: row["id"]?.string ?? "", title: row["name"]?.string ?? "",
                          artists: MusicLibrary.strings(row["artists_json"]?.string ?? "[]"), album: row["album"]?.string,
                          durationSec: Int(row["duration_sec"]?.int ?? 0), artworkUrl: row["artwork_url"]?.string,
                          albumId: row["album_id"]?.string, artistId: row["artist_id"]?.string)
        return RankedTrack(track: track, minutes: minutes(row["s"]), plays: count(row["n"]))
    }

    /// First counted play ever per artist key; keys without counted plays are missing.
    public func firstPlays(_ keys: [String]) async throws -> [String: Int64] {
        if keys.isEmpty { return [:] }
        // only the tracks of the asked keys; for each the first counted play is the first entry of the per-track index
        let sql = """
            WITH kt AS MATERIALIZED (SELECT t.id, \(Self.artistKeySql) AS k FROM tracks t
               WHERE \(Self.artistKeySql) IN (SELECT value FROM json_each(?))),
             tf AS (SELECT kt.k, (SELECT MIN(started_at) FROM plays INDEXED BY \(Self.trackCover)
               WHERE counted = 1 AND track_id = kt.id) AS f FROM kt)
             SELECT k, MIN(f) AS f FROM tf WHERE f IS NOT NULL GROUP BY k
            """
        let rows = try await db.query(sql, [.text(MusicLibrary.json(keys))])
        var out: [String: Int64] = [:]
        for row in rows {
            if let k = row["k"]?.string, let f = row["f"]?.int { out[k] = f }
        }
        return out
    }

    /// Artists whose first counted play ever falls in `[max(r.start, warmupEnd), r.end)`, ordered like topArtists,
    /// and their share (0...1) of the period's counted minutes (0 if the period is empty).
    public func discovery(_ r: StatsTimeRange, warmupEnd: Int64) async throws -> StatsDiscovery {
        let none = StatsDiscovery(artists: [], minutesShare: 0)
        let from = max(r.start, warmupEnd)
        if r.end <= r.start { return none }
        let totalSql = """
            SELECT SUM(listened_sec) AS s FROM plays INDEXED BY \(Self.timeCover)
             WHERE counted = 1 AND started_at >= ? AND started_at < ?
            """
        let total = try await db.query(totalSql, Self.ints([r.start, r.end])).first
        let totalMin = Self.minutes(total?["s"])
        if !(totalMin > 0) || from >= r.end { return none }
        // an artist of the period is new if it has no counted plays before `from`
        let sql = """
            WITH \(Self.ptSql(r)),
             ok AS MATERIALIZED (
               SELECT DISTINCT \(Self.artistKeySql) AS k
               FROM (SELECT DISTINCT track_id FROM plays INDEXED BY \(Self.trackCover) WHERE counted = 1 AND started_at < ?) x
               JOIN tracks t ON t.id = x.track_id
               WHERE \(Self.artistKeySql) IS NOT NULL
             ),
             \(Self.artistCtes("AND k NOT IN (SELECT k FROM ok)"))
             SELECT \(Self.artistCols) \(Self.artistFrom) ORDER BY \(Self.artistOrder)
            """
        let rows = try await db.query(sql, Self.ints([r.start, r.end, from, -1]))
        let artists = rows.map(Self.artist)
        let newMin = artists.reduce(0) { $0 + $1.minutes }
        return StatsDiscovery(artists: artists, minutesShare: min(1, newMin / totalMin))
    }

    /// Artists back in the period after at least `minGapMs` (>= 1 ms) without counted plays: one per artist (the
    /// longest pause), longest pause first.
    public func comebacks(_ r: StatsTimeRange, minGapMs: Int64) async throws -> [Comeback] {
        if r.end <= r.start { return [] }
        // Buckets of minGapMs: inside a bucket two plays are less than minGapMs apart, so the pause between consecutive
        // non-empty buckets of a key is enough (exact result, far fewer rows to sort).
        let bucket = max(1, minGapMs)
        let sql = """
            WITH tb AS MATERIALIZED (
               SELECT track_id, MIN(started_at) AS f, MAX(started_at) AS l FROM plays INDEXED BY \(Self.countedIndex(r))
               WHERE counted = 1 AND started_at >= ? AND started_at < ?
               GROUP BY track_id, started_at / CAST(? AS INTEGER)
             ),
             tk AS MATERIALIZED (
               SELECT t.id, \(Self.artistKeySql) AS k, trim(json_extract(t.artists_json, '$[0]')) AS name, t.artist_id
               FROM tracks t
             ),
             pk AS MATERIALIZED (
               SELECT DISTINCT tk.k FROM (SELECT DISTINCT track_id FROM tb) x JOIN tk ON tk.id = x.track_id
               WHERE tk.k IS NOT NULL AND tk.k <> ''
             ),
             pb AS (
               SELECT track_id, MAX(started_at) AS l FROM plays INDEXED BY \(Self.trackCover)
               WHERE counted = 1 AND started_at < ? GROUP BY track_id
             ),
             u AS MATERIALIZED (
               SELECT tk.k, tb.track_id, tb.f, tb.l FROM tb JOIN tk ON tk.id = tb.track_id WHERE tk.k IN (SELECT k FROM pk)
               UNION ALL
               SELECT tk.k, pb.track_id, pb.l, pb.l FROM pb JOIN tk ON tk.id = pb.track_id WHERE tk.k IN (SELECT k FROM pk)
             ),
             kb AS (SELECT k, MIN(f) AS f, MAX(l) AS l FROM u GROUP BY k, f / CAST(? AS INTEGER)),
             g AS (SELECT k, f AS at, f - LAG(l) OVER (PARTITION BY k ORDER BY f) AS gap FROM kb),
             c AS MATERIALIZED (
               SELECT k, at, gap FROM (
                 SELECT k, at, gap, ROW_NUMBER() OVER (PARTITION BY k ORDER BY gap DESC, at DESC) AS rn
                 FROM g WHERE at >= ? AND gap >= ?
               ) WHERE rn = 1
             ),
             nm AS (
               SELECT tl.k, FIRST_VALUE(tk.name) OVER byId AS name, FIRST_VALUE(tk.artist_id) OVER byId AS artist_id
               FROM (SELECT k, track_id, MAX(l) AS last FROM u WHERE k IN (SELECT k FROM c) GROUP BY track_id) tl
               JOIN tk ON tk.id = tl.track_id
               WINDOW byId AS (PARTITION BY tl.k ORDER BY tk.artist_id IS NULL, tl.last DESC, tk.id)
             ),
             n1 AS (SELECT k, MAX(name) AS name, MAX(artist_id) AS artist_id FROM nm GROUP BY k)
             SELECT c.k, n1.name, n1.artist_id, c.at, c.gap FROM c JOIN n1 ON n1.k = c.k
             ORDER BY c.gap DESC, c.at DESC, c.k
            """
        let params = Self.ints([r.start, r.end, bucket, r.start, bucket, r.start, minGapMs])
        let rows = try await db.query(sql, params)
        return rows.map { row in
            let gap = row["gap"]?.int ?? 0
            return Comeback(key: row["k"]?.string ?? "", name: row["name"]?.string ?? "", artistId: row["artist_id"]?.string,
                            gapDays: Int(StatsTime.floorDiv(gap, Self.dayMs)), at: row["at"]?.int ?? 0)
        }
    }

    /// Tracks with at least `minPlays` counted plays of the period within `windowMs` (each track's best window).
    public func loops(_ r: StatsTimeRange, minPlays: Int, windowMs: Int64) async throws -> [LoopTrack] {
        if r.end <= r.start { return [] }
        // for every counted play: how many plays of the same track in the windowMs before (itself included)
        let sql = """
            WITH w AS (
               SELECT track_id, started_at AS at,
                 COUNT(*) OVER (PARTITION BY track_id ORDER BY started_at RANGE BETWEEN ? PRECEDING AND CURRENT ROW) AS c
               FROM plays INDEXED BY \(Self.countedIndex(r)) WHERE counted = 1 AND started_at >= ? AND started_at < ?
             ),
             b AS (
               SELECT track_id, c, at, ROW_NUMBER() OVER (PARTITION BY track_id ORDER BY c DESC, at DESC) AS rn
               FROM w WHERE c >= ?
             )
             SELECT \(Self.trackCols), b.c, b.at FROM b JOIN tracks t ON t.id = b.track_id
             WHERE b.rn = 1
             ORDER BY b.c DESC, b.at DESC, t.id
            """
        let rows = try await db.query(sql, Self.ints([windowMs, r.start, r.end, Int64(minPlays)]))
        return rows.map { LoopTrack(track: MusicLibrary.rowToTrack($0), plays: Self.count($0["c"]), at: $0["at"]?.int ?? 0) }
    }

    /// Tracks skipped at least `minSkips` times: by skips, then most recent skip.
    public func mostSkipped(_ r: StatsTimeRange, limit: Int, minSkips: Int) async throws -> [SkippedTrack] {
        let sql = """
            WITH sk AS (
               SELECT track_id, COUNT(*) AS n, MAX(started_at) AS last FROM plays
               WHERE skipped = 1 AND started_at >= ? AND started_at < ?
               GROUP BY track_id HAVING COUNT(*) >= ?
             )
             SELECT \(Self.trackCols), sk.n FROM sk JOIN tracks t ON t.id = sk.track_id
             ORDER BY sk.n DESC, sk.last DESC, t.id
             LIMIT ?
            """
        let rows = try await db.query(sql, Self.ints([r.start, r.end, Int64(minSkips), Int64(limit)]))
        return rows.map { SkippedTrack(track: MusicLibrary.rowToTrack($0), skips: Self.count($0["n"])) }
    }

    /// Local days (`localDay` numbers) with at least one counted play in the spans `segs`, ascending.
    public func activeDays(_ segs: [OffsetSegment]) async throws -> [Int64] {
        if segs.isEmpty { return [] }
        // per local day one counted play in its index range is enough (stops at the first)
        let seg = Self.segmentsCte(segs)
        let sql = """
            WITH \(seg.sql),
             \(Self.daysCte)
             SELECT DISTINCT k AS d FROM d
             WHERE EXISTS (SELECT 1 FROM plays INDEXED BY \(Self.timeCover) WHERE \(Self.dayRangeSql) AND counted = 1)
             ORDER BY d
            """
        return try await db.query(sql, Self.ints(seg.params)).compactMap { $0["d"]?.int }
    }

    /// Energy of the counted plays with a valid analysis, from v1 up to the current version.
    public func energy(_ r: StatsTimeRange, segs: [OffsetSegment]) async throws -> StatsEnergy {
        var byHour = [EnergySums](repeating: EnergySums(), count: 24)
        var byWeekday = [EnergySums](repeating: EnergySums(), count: 7)
        var analyzedTracks = 0
        if !segs.isEmpty && r.end > r.start {
            let seg = Self.segmentsCte(segs, within: r)
            // analyses v1...current with numeric values (an unreadable row counts as missing); then three
            // aggregations: per hour, per weekday and the distinct tracks
            let sql = """
                WITH \(seg.sql),
                 an AS MATERIALIZED (
                   SELECT track_id, l, e FROM (
                     SELECT a.track_id,
                       CASE WHEN json_valid(a.data) THEN json_extract(a.data, '$.loudnessLufs') END AS l,
                       CASE WHEN json_valid(a.data)
                         THEN (json_extract(a.data, '$.introEnergy') + json_extract(a.data, '$.outroEnergy')) / 2.0 END AS e
                     FROM track_analysis a WHERE a.version BETWEEN 1 AND ?
                   ) WHERE typeof(l) IN ('integer', 'real') AND typeof(e) IN ('integer', 'real')
                 ),
                 b AS MATERIALIZED (
                   SELECT p.track_id, \(Self.locSql) AS loc, an.l, an.e
                   \(Self.joinSegSql) JOIN an ON an.track_id = p.track_id
                   WHERE p.counted = 1
                 )
                 SELECT 0 AS kind, (loc / \(Self.hourMs)) % 24 AS k, COUNT(*) AS n, SUM(l) AS l, SUM(e) AS e FROM b GROUP BY k
                 UNION ALL
                 SELECT 1 AS kind, \(Self.weekdaySql("loc / \(Self.dayMs)")) AS k, COUNT(*) AS n, SUM(l) AS l, SUM(e) AS e FROM b GROUP BY k
                 UNION ALL
                 SELECT 2 AS kind, 0 AS k, COUNT(DISTINCT track_id) AS n, 0 AS l, 0 AS e FROM b
                """
            var params = Self.ints(seg.params)
            params.append(.int(Int64(Self.analysisVersion)))
            let rows = try await db.query(sql, params)
            for row in rows {
                let kind = row["kind"]?.int ?? 0
                let n = Self.count(row["n"])
                if kind == 2 {
                    analyzedTracks = n
                    continue
                }
                let k = Int(row["k"]?.int ?? -1)
                let sums = EnergySums(n: n, l: row["l"]?.double ?? 0, e: row["e"]?.double ?? 0)
                if kind == 0, (0..<24).contains(k) { byHour[k] = sums }
                if kind == 1, (0..<7).contains(k) { byWeekday[k] = sums }
            }
        }
        var all = EnergySums()
        for s in byHour {
            all.n += s.n
            all.l += s.l
            all.e += s.e
        }
        return StatsEnergy(analyzedTracks: analyzedTracks, byHour: byHour.map(\.bucket), byWeekday: byWeekday.map(\.bucket),
                           overall: all.n > 0 ? all.bucket : nil)
    }

    /// Sums of an energy bucket: plays `n`, sum of loudness `l` and of RMS `e`.
    private struct EnergySums {
        var n = 0
        var l = 0.0
        var e = 0.0
        var bucket: EnergyBucket { n > 0 ? EnergyBucket(plays: n, loudness: l / Double(n), rms: e / Double(n)) : .empty }
    }

    /// Minutes (every row) of the mood radios with a known title, most listened first.
    public func moodListening(_ r: StatsTimeRange) async throws -> [MoodListening] {
        let sql = """
            SELECT m.params, m.title, SUM(p.listened_sec) AS s
             FROM plays p JOIN mood_titles m ON m.params = substr(p.context_id, 6)
             WHERE p.context_type = 'radio' AND substr(p.context_id, 1, 5) = 'mood:' AND p.started_at >= ? AND p.started_at < ?
             GROUP BY m.params
             ORDER BY s DESC, m.params
            """
        let rows = try await db.query(sql, Self.ints([r.start, r.end]))
        return rows.map {
            MoodListening(params: $0["params"]?.string ?? "", title: $0["title"]?.string ?? "", minutes: Self.minutes($0["s"]))
        }
    }

    /// Valid palettes (9 #rrggbb colours) saved for the covers (paletteKey), in `urls` order; missing ones are skipped.
    public func palettes(_ urls: [String]) async throws -> [[String]] {
        if urls.isEmpty { return [] }
        let keys = urls.map(AuroraPalette.paletteKey)
        var unique: [String] = []
        var seen = Set<String>()
        for k in keys where seen.insert(k).inserted { unique.append(k) }
        let rows = try await db.query("SELECT url, colors FROM artwork_palettes WHERE url IN (SELECT value FROM json_each(?))",
                                      [.text(MusicLibrary.json(unique))])
        var byKey: [String: [String]] = [:]
        for row in rows {
            guard let url = row["url"]?.string, let raw = row["colors"]?.string,
                  let colors = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)),
                  AuroraPalette.valid(colors) else { continue }
            byKey[url] = colors
        }
        return keys.compactMap { byKey[$0] }
    }

    /// All-time counts for the milestones; `segs` (offsetSegments of All Time) gives local hour and month: rows outside
    /// the spans do not count for the night and for the month of the new artists.
    public func milestoneCounts(_ segs: [OffsetSegment]) async throws -> MilestoneCounts {
        let seg = Self.segmentsCte(segs)
        let key = Self.artistKeySql
        let sql = """
            WITH \(seg.sql),
             tf AS (
               SELECT track_id, COUNT(*) AS n, MIN(started_at) AS f FROM plays INDEXED BY \(Self.trackCover)
               WHERE counted = 1 GROUP BY track_id
             ),
             ka AS MATERIALIZED (
               SELECT \(key) AS k, SUM(tf.n) AS n, MIN(tf.f) AS f FROM tf JOIN tracks t ON t.id = tf.track_id
               WHERE \(key) IS NOT NULL AND \(key) <> ''
               GROUP BY \(key)
             ),
             km AS (
               SELECT strftime('%Y-%m', (CAST(ka.f AS INTEGER) + seg.o) / 1000, 'unixepoch') AS m, COUNT(*) AS c
               FROM ka JOIN seg ON ka.f >= seg.a AND ka.f < seg.b GROUP BY m
             ),
             warm AS (SELECT CAST(MIN(f) AS INTEGER) + ? AS w FROM tf),
             cut AS (
               SELECT strftime('%Y-%m', (warm.w + seg.o) / 1000, 'unixepoch') AS m
               FROM warm JOIN seg ON warm.w >= seg.a AND warm.w < seg.b
             )
             SELECT (SELECT COUNT(*) FROM ka) AS artists, (SELECT MAX(n) FROM ka) AS fan,
               (SELECT MAX(c) FROM km WHERE m > (SELECT m FROM cut)) AS explorer,
               (SELECT COUNT(*) \(Self.joinSegSql) WHERE p.counted = 1 AND \(Self.hourSql) < ?) AS night
            """
        var params = Self.ints(seg.params)
        params += Self.ints([Self.explorerWarmupMs, Int64(Self.nightEndHour)])
        let row = try await db.query(sql, params).first ?? [:]
        // Albums in a row, in (started_at, id) order: only counted, non-skipped plays from an album context (`a`, one
        // table scan); any other row breaks the run. One of them opens a run if the play before it is not one of them
        // from the same album; the running sum of the openings numbers the runs.
        let runsSql = """
            WITH a AS MATERIALIZED (
               SELECT id, started_at, context_id AS c FROM plays NOT INDEXED
               WHERE counted = 1 AND skipped = 0 AND context_type = 'album' AND context_id IS NOT NULL
             ),
             s AS (
               SELECT a.id, a.started_at, COALESCE((
                 SELECT CASE WHEN p.counted = 1 AND p.skipped = 0 AND p.context_type = 'album' AND p.context_id = a.c THEN 0 ELSE 1 END
                 FROM plays p INDEXED BY \(MusicSchema.playsStartedAt)
                 WHERE p.started_at <= a.started_at AND NOT (p.started_at = a.started_at AND p.id >= a.id)
                 ORDER BY p.started_at DESC, p.id DESC LIMIT 1), 1) AS st
               FROM a
             ),
             r AS (SELECT SUM(st) OVER (ORDER BY started_at, id ROWS UNBOUNDED PRECEDING) AS k FROM s)
             SELECT COUNT(*) AS n FROM (SELECT 1 FROM r GROUP BY k HAVING COUNT(*) >= ?)
            """
        let runs = try await db.query(runsSql, [.int(Int64(Self.albumRunMin))]).first
        return MilestoneCounts(artists: Self.count(row["artists"]), night: Self.count(row["night"]), fan: Self.count(row["fan"]),
                               explorer: Self.count(row["explorer"]), album: Self.count(runs?["n"]))
    }

    /// History page: plays with `id > afterId`, by ascending id, at most `limit`. Provisional rows (play in progress:
    /// 0 seconds and not counted) stay out.
    public func historyPage(afterId: Int64, limit: Int) async throws -> [HistoryRow] {
        let sql = """
            SELECT p.id, p.started_at, t.title, t.artists_json, t.album, p.listened_sec, p.counted, p.skipped, p.context_type
             FROM plays p JOIN tracks t ON t.id = p.track_id
             WHERE p.id > ? AND (p.counted = 1 OR p.listened_sec > 0)
             ORDER BY p.id LIMIT ?
            """
        let rows = try await db.query(sql, Self.ints([afterId, Int64(limit)]))
        return rows.map { r in
            let album = r["album"]?.string
            let context = r["context_type"]?.string
            return HistoryRow(id: r["id"]?.int ?? 0, startedAt: r["started_at"]?.int ?? 0, title: r["title"]?.string ?? "",
                              artists: MusicLibrary.strings(r["artists_json"]?.string), album: album?.isEmpty == false ? album : nil,
                              listenedSec: r["listened_sec"]?.double ?? 0, counted: r["counted"]?.int == 1,
                              skipped: r["skipped"]?.int == 1, contextType: context?.isEmpty == false ? context : nil)
        }
    }
}

extension MusicLibrary {
    /// Stats queries on this library's database (SF `createStatsQueries(db)`).
    public nonisolated var stats: StatsQueries { StatsQueries(db: db) }
}
