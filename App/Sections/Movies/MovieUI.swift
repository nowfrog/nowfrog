import SwiftUI
import NowfrogCore

extension Color {
    /// A NowMovies list colour (`#rrggbb`); unreadable values fall back to the default grey.
    init(movieHex hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        self.init(hex: UInt32(digits, radix: 16) ?? 0x8e8e93)
    }
}

/// The web app's traffic-light badge: green ≥ 7, yellow ≥ 5, red below, grey "?" when unrated.
struct MovieRatingBadge: View {
    let rating: String?
    var large = false

    var body: some View {
        let value = MovieRating.value(rating)
        Text(value.map(MovieRating.text) ?? "?")
            .font(large ? .title3.weight(.bold) : .subheadline.weight(.bold))
            .monospacedDigit()
            .foregroundStyle(foreground(value))
            .padding(.horizontal, large ? 12 : 8)
            .padding(.vertical, large ? 6 : 3)
            .background(background(value), in: .rect(cornerRadius: large ? 10 : 7, style: .continuous))
            .accessibilityLabel(value.map { "Rating \(MovieRating.text($0)) out of 10" } ?? "Not rated")
    }

    private func background(_ v: Double?) -> Color {
        switch MovieRating.tone(v) {
        case .high: return Color(hex: 0x34c759)
        case .medium: return Color(hex: 0xffcc00)
        case .low: return Color(hex: 0xff3b30)
        case .none: return Color(.systemGray4)
        }
    }

    private func foreground(_ v: Double?) -> Color {
        MovieRating.tone(v) == .medium ? .black : .white
    }
}

/// A coloured chip naming a list.
struct MovieListTag: View {
    let list: MovieList

    var body: some View {
        Text(list.displayName)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color(movieHex: list.color), in: Capsule())
    }
}

/// Lays chips out in rows that wrap.
struct MovieTagFlow: Layout {
    var spacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct MovieListTags: View {
    let lists: [MovieList]

    var body: some View {
        if !lists.isEmpty {
            MovieTagFlow {
                ForEach(lists) { MovieListTag(list: $0) }
            }
        }
    }
}

struct MoviePoster: View {
    let path: String?
    var size: MovieImages.Size = .w342
    var corner: CGFloat = 10

    var body: some View {
        MoviesRemoteImage(MovieImages.poster(path, size: size), maxPixel: size == .w92 ? 200 : 700)
            .aspectRatio(2 / 3, contentMode: .fit)
            .clipShape(.rect(cornerRadius: corner, style: .continuous))
    }
}

/// The "Cards" view: poster, title, meta, added date, other lists, overview, IMDb and rating.
struct MovieCard: View {
    let movie: Movie
    let otherLists: [MovieList]

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            MoviePoster(path: movie.posterPath, size: .w342)
                .frame(width: 96)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top) {
                    Text(movie.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    MovieRatingBadge(rating: movie.rating)
                }
                if !movie.metaLine.isEmpty {
                    Text(movie.metaLine).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if let added = movie.addedDate {
                    Text("Added \(MovieDates.display(added))").font(.caption2).foregroundStyle(.secondary)
                }
                MovieListTags(lists: otherLists)
                if !movie.overview.isEmpty {
                    Text(movie.overview)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                if !movie.screenshots.isEmpty {
                    Label("\(movie.screenshots.count)", systemImage: "photo.on.rectangle")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20, style: .continuous))
    }
}

/// The "Grid" view: posters only, with the rating in the corner.
struct MoviePosterCell: View {
    let movie: Movie

    var body: some View {
        MoviePoster(path: movie.posterPath, size: .w342, corner: 8)
            .overlay(alignment: .bottomLeading) {
                if movie.posterPath == nil {
                    Text(movie.title)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(3)
                        .padding(6)
                }
            }
            .overlay(alignment: .topTrailing) {
                if MovieRating.value(movie.rating) != nil {
                    MovieRatingBadge(rating: movie.rating).scaleEffect(0.8).padding(2)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(movie.title)
    }
}

/// A person in the cast strip or the stats people grid.
struct MoviePersonCell: View {
    let name: String
    let detail: String
    let profilePath: String?

    var body: some View {
        VStack(spacing: 4) {
            MoviesRemoteImage(MovieImages.poster(profilePath, size: .w185), maxPixel: 300, placeholder: "person.fill")
                .frame(width: 64, height: 64)
                .clipShape(Circle())
            Text(name).font(.caption.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
            if !detail.isEmpty {
                Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
            }
        }
        .frame(width: 84, alignment: .top)
    }
}

/// Markdown `**bold**` from the stats copy.
func moviesMarkdown(_ text: String) -> AttributedString {
    (try? AttributedString(markdown: text)) ?? AttributedString(text)
}
