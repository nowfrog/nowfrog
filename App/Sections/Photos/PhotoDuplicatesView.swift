import SwiftUI
import NowfrogCore

/// Collections › Duplicates: shots of the same scene taken within seconds, side by side with the best one marked.
/// Keep Best moves the others to the Google Drive trash; Keep All leaves them and never asks again.
struct PhotoDuplicatesScreen: View {
    @Environment(AppEnvironment.self) private var env
    /// The photo Andrea chose instead of the proposed best, by group.
    @State private var chosen: [String: String] = [:]
    @State private var request: [String]?
    @State private var working = false
    /// The group being deleted, and the library as it was: the deleted photos' favorite, title and albums go to `keep`.
    @State private var running: Running?

    private struct Running {
        let group: String
        let keep: String
        let before: PhotoLibraryState
    }

    private var model: PhotosModel { env.photos }

    var body: some View {
        let groups = model.similar
        Group {
            if groups.isEmpty {
                ContentUnavailableView("No Duplicates", systemImage: "square.on.square",
                                       description: Text("Similar shots taken seconds apart appear here after the PC has indexed them."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 18) {
                        ForEach(groups) { g in
                            PhotoDuplicateCard(group: g, best: best(g), busy: working && running?.group == g.id, locked: working,
                                               choose: { chosen[g.id] = $0 },
                                               keepBest: { keepBest(g) },
                                               keepAll: { Task { await model.keepSimilar(g.ids) } })
                                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .animation(.snappy, value: groups)
                }
            }
        }
        .navigationTitle("Duplicates")
        .navigationSubtitle(groups.isEmpty ? "" : "\(groups.count.formatted()) Group\(groups.count == 1 ? "" : "s")")
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { PhotoToast() }
        .photoViewerHost()
        .photoDeleteFlow($request, confirms: false, working: $working) { deleted in
            guard let r = running else { return }
            Task { await model.inherit(deleted, by: r.keep, from: r.before) }
        }
    }

    private func best(_ g: PhotoSimilarGroup) -> String {
        chosen[g.id].flatMap { g.ids.contains($0) ? $0 : nil } ?? g.best
    }

    private func keepBest(_ g: PhotoSimilarGroup) {
        guard !working, request == nil else { return }
        let keep = best(g)
        running = Running(group: g.id, keep: keep, before: model.library)
        request = g.ids.filter { $0 != keep }
    }
}

private struct PhotoDuplicateCard: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(PhotoPresenter.self) private var presenter: PhotoPresenter?
    let group: PhotoSimilarGroup
    let best: String
    let busy: Bool
    let locked: Bool
    let choose: (String) -> Void
    let keepBest: () -> Void
    let keepAll: () -> Void

    private var model: PhotosModel { env.photos }

    var body: some View {
        let photos = group.ids.compactMap(model.photo)
        VStack(alignment: .leading, spacing: 12) {
            Text(title(photos)).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(photos) { p in
                        shot(p, upright: (photos.first?.aspect ?? 1) < 1)
                            // Two fill the card; with more, the third peeks in to say the row scrolls.
                            .containerRelativeFrame(.horizontal, count: photos.count > 2 ? 9 : 2, span: photos.count > 2 ? 4 : 1, spacing: 8)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            HStack(spacing: 10) {
                Button(action: keepAll) {
                    Text("Keep All").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button(action: keepBest) {
                    Group {
                        if busy { ProgressView() } else { Text("Keep Best, Delete \(group.ids.count - 1)") }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .controlSize(.large)
            .disabled(locked)
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 24, style: .continuous))
    }

    private func shot(_ p: PhotoEntry, upright: Bool) -> some View {
        let isBest = p.id == best
        return VStack(spacing: 8) {
            Button {
                let list = group.ids.compactMap { model.byID[$0] }
                guard let i = model.byID[p.id], let at = list.firstIndex(of: i) else { return }
                presenter?.open(list, at: at, photos: model.photos)
            } label: {
                Color.clear
                    .aspectRatio(upright ? 3.0 / 4 : 4.0 / 3, contentMode: .fit)
                    .overlay { PhotoThumb(entry: p) }
                    .overlay(alignment: .bottomLeading) {
                        if model.isFavorite(p.id) {
                            Image(systemName: "heart.fill")
                                .font(.footnote)
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.4), radius: 3)
                                .padding(8)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 14, style: .continuous))
                    .overlay {
                        if isBest { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 3) }
                    }
                    .contentShape(.rect(cornerRadius: 14, style: .continuous))
                    .photoZoomSource(p.id, presenter?.namespace)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isBest ? "Photo, best" : "Photo")
            .accessibilityHint("Opens it full screen")
            Button { choose(p.id) } label: {
                Label(isBest ? "Best" : "Choose", systemImage: isBest ? "checkmark.circle.fill" : "circle")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(isBest ? Color.accentColor : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(locked)
            .sensoryFeedback(.selection, trigger: isBest)
        }
    }

    private func title(_ photos: [PhotoEntry]) -> String {
        var parts = ["\(photos.count) photos"]
        if let d = photos.first?.takenDate() { parts.append(d.formatted(date: .abbreviated, time: .shortened)) }
        if let c = photos.first?.city { parts.append(c) }
        return parts.joined(separator: " · ")
    }
}
