import Foundation

public enum NowMoviesFormatError: Error, Equatable {
    case notJSON
}

/// Reads NowMovies' files: `liste/manifest.json` and `liste/<slug>.json` (an object keyed by TMDB id whose values are
/// full TMDB records plus `your-rating`, `added_date`, `screenshots`, `directors`, `cast`). Values have mixed types
/// in the wild (numbers or text, nulls, `[]` for an empty list), so they are read loosely.
public enum NowMoviesFormat {
    public static func decodeList(_ data: Data) throws -> [Movie] {
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw NowMoviesFormatError.notJSON
        }
        var records: [[String: Any]] = []
        if let dict = root as? [String: Any] {
            for (key, value) in dict {
                guard var r = value as? [String: Any] else { continue }
                if r["id"] == nil { r["id"] = key }
                records.append(r)
            }
        } else if let array = root as? [Any] {
            // `create` used to write `[]`; a JSON array of records is read too.
            records = array.compactMap { $0 as? [String: Any] }
        } else {
            throw NowMoviesFormatError.notJSON
        }
        return records.compactMap(movie(from:)).sorted { $0.id < $1.id }
    }

    public static func decodeManifest(_ data: Data) throws -> [MovieList] {
        guard let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { throw NowMoviesFormatError.notJSON }
        var seen = Set<String>()
        var lists: [MovieList] = []
        for item in array {
            let list: MovieList?
            if let slug = item as? String {
                list = MovieList(slug: slug)
            } else if let obj = item as? [String: Any], let slug = string(obj["slug"]), !slug.isEmpty {
                let color = string(obj["color"]).flatMap { $0.isEmpty ? nil : $0 } ?? MovieList.defaultColor
                list = MovieList(slug: slug, name: string(obj["name"]), description: string(obj["description"]) ?? "",
                                 color: color, isProtected: bool(obj["protected"]))
            } else {
                list = nil
            }
            if let list, !list.slug.isEmpty, seen.insert(list.slug).inserted { lists.append(list) }
        }
        return lists
    }

    /// One record from a list file or from the bridge (`tmdb_movie`, `add`, `move`).
    public static func movie(from r: [String: Any]) -> Movie? {
        guard let id = int(r["id"]) else { return nil }
        let title = string(r["original_title"]) ?? string(r["title"]) ?? "Untitled"
        let localized = string(r["title"]).flatMap { $0 == title ? nil : $0 }
        var countries = (r["origin_country"] as? [Any])?.compactMap(string) ?? []
        if countries.isEmpty, let pc = r["production_countries"] as? [[String: Any]] {
            countries = pc.compactMap { string($0["iso_3166_1"]) }
        }
        let collection = (r["belongs_to_collection"] as? [String: Any]).flatMap { string($0["name"]) }
        var imdb = string(r["imdb_id"])
        if imdb == nil, let ext = r["external_ids"] as? [String: Any] { imdb = string(ext["imdb_id"]) }
        return Movie(
            id: id,
            title: title,
            localizedTitle: localized,
            releaseDate: string(r["release_date"]).flatMap { $0.isEmpty ? nil : $0 },
            runtime: int(r["runtime"]).flatMap { $0 > 0 ? $0 : nil },
            overview: string(r["overview"]) ?? "",
            tagline: string(r["tagline"]).flatMap { $0.isEmpty ? nil : $0 },
            posterPath: string(r["poster_path"]).flatMap { $0.isEmpty ? nil : $0 },
            backdropPath: string(r["backdrop_path"]).flatMap { $0.isEmpty ? nil : $0 },
            imdbId: imdb.flatMap { $0.isEmpty ? nil : $0 },
            genres: (r["genres"] as? [[String: Any]])?.compactMap { string($0["name"]) } ?? [],
            originCountry: countries,
            collection: collection,
            directors: people(r["directors"]),
            cast: people(r["cast"]),
            rating: string(r["your-rating"]),
            addedDate: string(r["added_date"]).flatMap { $0.isEmpty ? nil : $0 },
            screenshots: (r["screenshots"] as? [Any])?.compactMap(string) ?? [])
    }

    public static func movie(fromJSON data: Data) -> Movie? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return movie(from: obj)
    }

    static func people(_ value: Any?) -> [MoviePerson] {
        guard let array = value as? [[String: Any]] else { return [] }
        return array.compactMap { p in
            guard let id = int(p["id"]), let name = string(p["name"]) else { return nil }
            return MoviePerson(id: id, name: name, character: string(p["character"]) ?? "",
                               profilePath: string(p["profile_path"]).flatMap { $0.isEmpty ? nil : $0 })
        }
    }

    static func string(_ value: Any?) -> String? {
        switch value {
        case let s as String: return s
        case let n as NSNumber:
            let d = n.doubleValue
            return d == d.rounded() ? String(Int(d)) : String(d)
        default: return nil
        }
    }

    static func int(_ value: Any?) -> Int? {
        switch value {
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    static func bool(_ value: Any?) -> Bool {
        switch value {
        case let b as Bool: return b
        case let n as NSNumber: return n.intValue != 0
        case let s as String: return s == "true" || s == "1"
        default: return false
        }
    }
}
