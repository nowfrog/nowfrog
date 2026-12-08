import Foundation

extension AlbumSummary {
    /// SF `withArtistCredit`: an album without artists (the artist page's carousels often omit them) takes the name and
    /// id of the page's artist. An album that has its artist stays as it is; the id is added only if missing and the
    /// name is the fallback artist's.
    public func withArtistCredit(id: String?, name: String?) -> AlbumSummary {
        guard let name, !name.isEmpty else { return self }
        var a = self
        if artists.isEmpty {
            a.artists = [name]
            a.artistId = artistId ?? id
        } else if artistId == nil, let id, !id.isEmpty, artists.first == name {
            a.artistId = id
        }
        return a
    }

    /// Release subtitle as in Apple Music (SF discography `releaseSubtitle`): "Single · 2018", "EP · 2017", only the
    /// year for albums.
    public func releaseSubtitle(_ tr: SFTranslator) -> String? {
        let label: String? = switch kind {
        case .single: tr.t("home.release.single")
        case .ep: tr.t("home.release.ep")
        case .album, nil: nil
        }
        guard let label else { return year }
        if let year, !year.isEmpty { return "\(label) · \(year)" }
        return label
    }
}
