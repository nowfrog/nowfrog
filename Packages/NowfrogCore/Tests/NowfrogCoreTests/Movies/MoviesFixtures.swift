import Foundation
@testable import NowfrogCore

/// Made-up records in the NowMovies list-file format (a TMDB `/movie` answer plus the app's own fields).
enum MoviesFixtures {
    static let manifest = """
    [
      {"slug": "favourites", "description": "The best.", "color": "#ff3b30", "protected": true},
      {"slug": "watchlist", "description": "The queue.", "color": "#30d158", "protected": true},
      {"slug": "seen_in_2025", "description": "2025.", "color": "#007aff"},
      {"slug": "seen_before_2024", "description": "Before.", "color": "#8e8e93"},
      {"slug": "cronenberg", "description": "Flesh.", "color": "#ff9500", "name": "The Baron"},
      "legacy_list"
    ]
    """

    static let seen2025 = """
    {
      "603": {
        "id": 603, "title": "Matrix", "original_title": "The Matrix", "release_date": "1999-03-31",
        "runtime": 136, "overview": "A hacker learns the truth.", "tagline": "Welcome to the Real World.",
        "poster_path": "/p603.jpg", "backdrop_path": "/b603.jpg", "imdb_id": "tt0133093",
        "genres": [{"id": 28, "name": "Action"}, {"id": 878, "name": "Science Fiction"}],
        "origin_country": ["US"],
        "belongs_to_collection": {"id": 2344, "name": "The Matrix Collection", "poster_path": null},
        "directors": [{"id": 1, "name": "Lana Wachowski", "profile_path": null},
                      {"id": 2, "name": "Lilly Wachowski", "profile_path": "/l.jpg"}],
        "cast": [{"id": 6384, "name": "Keanu Reeves", "character": "Neo", "profile_path": "/k.jpg"}],
        "your-rating": "9", "added_date": "2025-02-01",
        "screenshots": ["screenshots/603/abc_IMG_1.png"],
        "vote_average": 8.2, "adult": false
      },
      "105": {
        "id": 105, "original_title": "Back to the Future", "release_date": "1985-07-03",
        "runtime": null, "overview": "", "poster_path": null, "imdb_id": null,
        "your-rating": "7,5", "added_date": "2025-06-10",
        "genres": [{"id": 12, "name": "Adventure"}], "production_countries": [{"iso_3166_1": "US", "name": "USA"}]
      },
      "9999": {
        "id": "9999", "original_title": "Numbers", "release_date": "", "runtime": 95,
        "your-rating": 8, "cast": [{"id": 6384, "name": "Keanu Reeves", "character": null, "profile_path": null}]
      }
    }
    """

    static let favourites = """
    {
      "603": {"id": 603, "original_title": "The Matrix", "release_date": "1999-03-31", "runtime": 136,
              "your-rating": "9", "genres": [{"id": 28, "name": "Action"}]},
      "238": {"id": 238, "original_title": "Il Padrino", "title": "The Godfather", "release_date": "1972-03-14",
              "runtime": 175, "your-rating": "10", "origin_country": ["US"],
              "directors": [{"id": 1776, "name": "Francis Ford Coppola", "profile_path": "/c.jpg"}]}
    }
    """

    static let watchlist = """
    {
      "155": {"id": 155, "original_title": "The Dark Knight", "release_date": "2008-07-16", "runtime": 152,
              "your-rating": "-", "added_date": "2026-06-06"}
    }
    """

    static let emptyArray = "[]"

    static func movie(_ id: Int, _ title: String, year: Int = 2000, rating: String? = nil, added: String? = nil,
                      runtime: Int? = 100) -> Movie {
        Movie(id: id, title: title, releaseDate: "\(year)-01-01", runtime: runtime, rating: rating, addedDate: added)
    }
}
