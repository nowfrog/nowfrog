import SwiftUI
import NowfrogCore

/// Liked Photos (Profile.tsx): rows of three in the saved order, an optional caption under each row (Georgia
/// italic, alignment cycling right / centre / left). Edit mode: captions and tap-to-move. Outside edit mode a
/// photo opens in the viewer (the web could not: bug B21).
struct ExploreProfileView: View {
    @Binding var page: ExplorePage
    @Environment(AppEnvironment.self) private var env
    @State private var editing = false
    @State private var draftOrder: [ExplorePhoto] = []
    @State private var draftTexts: [Int: String] = [:]
    @State private var selected: Int?
    @State private var saving = false
    @State private var viewer: ExploreViewerItem?

    private var photos: [ExplorePhoto] { editing ? draftOrder : env.exploreit.liked }
    private var texts: [Int: String] { editing ? draftTexts : env.exploreit.rowTexts }

    var body: some View {
        let list = photos
        let rows = stride(from: 0, to: list.count, by: ExploreProfile.rowSize).map {
            Array(list[$0..<min($0 + ExploreProfile.rowSize, list.count)])
        }
        ScrollView {
            VStack(spacing: 0) {
                ExplorePagePicker(page: $page)
                header(count: list.count)
                if editing { editBanner }
                if env.exploreit.loaded && list.isEmpty {
                    Text("Photos you like show here. Tap the heart on a photo.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(24)
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                    rowView(r, row)
                }
            }
        }
        .refreshable { if !editing { await env.exploreit.syncNow() } }
        .exploreViewer($viewer)
    }

    private func header(count: Int) -> some View {
        HStack(spacing: 18) {
            Circle()
                .fill(LinearGradient(colors: [Color(hex: 0xffb347), Color(hex: 0xc2541a)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 80, height: 80)
                .overlay {
                    Image(systemName: "camera.aperture").font(.system(size: 34)).foregroundStyle(.white)
                }
            VStack(alignment: .leading, spacing: 4) {
                Text("Liked Photos").font(.headline)
                Text("**\(count)** \(count == 1 ? "post" : "posts")").font(.subheadline)
            }
            Spacer()
            if !editing {
                Button {
                    draftOrder = env.exploreit.liked
                    draftTexts = env.exploreit.rowTexts
                    selected = nil
                    withAnimation { editing = true }
                } label: {
                    Image(systemName: "pencil").font(.title3)
                }
                .accessibilityLabel("Edit profile")
                .disabled(count == 0)
            }
        }
        .padding(16)
    }

    private var editBanner: some View {
        HStack {
            Text("Edit texts & tap photos to reorder").font(.subheadline.weight(.medium))
            Spacer()
            Button("Cancel") {
                withAnimation { editing = false }
                selected = nil
            }
            Button {
                save()
            } label: {
                if saving { ProgressView() } else { Text("Save").bold() }
            }
            .disabled(saving)
            .tint(ExplorePalette.action)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground))
    }

    @ViewBuilder private func rowView(_ r: Int, _ row: [ExplorePhoto]) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 1) {
                ForEach(Array(row.enumerated()), id: \.element.id) { c, photo in
                    let index = r * ExploreProfile.rowSize + c
                    ExploreThumb(photo: photo, selected: editing && selected == index)
                        .opacity(editing && selected == index ? 0.7 : 1)
                        .overlay {
                            if editing && selected == index {
                                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                                    .font(.title2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .shadow(radius: 3)
                            }
                        }
                        .onTapGesture { tap(index) }
                        .accessibilityAddTraits(.isButton)
                }
                ForEach(0..<(ExploreProfile.rowSize - row.count), id: \.self) { _ in
                    Color.clear.aspectRatio(1, contentMode: .fit)
                }
            }
            caption(r)
        }
        .padding(.bottom, 1)
    }

    @ViewBuilder private func caption(_ r: Int) -> some View {
        let alignments: [TextAlignment] = [.trailing, .center, .leading]
        let frames: [Alignment] = [.trailing, .center, .leading]
        let alignment = alignments[r % 3]
        let frameAlignment = frames[r % 3]
        if editing {
            TextField("Write something...", text: Binding(get: { draftTexts[r] ?? "" }, set: { draftTexts[r] = $0 }), axis: .vertical)
                .lineLimit(2...4)
                .font(.custom("Georgia-Italic", size: 14))
                .multilineTextAlignment(alignment)
                .padding(8)
                .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
        } else if let text = texts[r], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(text)
                .font(.custom("Georgia-Italic", size: 14))
                .multilineTextAlignment(alignment)
                .frame(maxWidth: .infinity, alignment: frameAlignment)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
    }

    private func tap(_ index: Int) {
        guard editing else {
            let list = env.exploreit.liked
            guard list.indices.contains(index) else { return }
            viewer = ExploreViewerItem(ids: list.map(\.id), start: list[index].id)
            return
        }
        if let s = selected {
            if s != index { draftOrder = ExploreProfile.move(draftOrder, from: s, to: index) }
            selected = nil
        } else {
            selected = index
        }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        Task {
            // The order covers the liked photos only, like the web.
            let ok = await env.exploreit.saveProfile(order: draftOrder.map(\.id), rowTexts: draftTexts)
            saving = false
            if ok { withAnimation { editing = false }; selected = nil }
        }
    }
}
