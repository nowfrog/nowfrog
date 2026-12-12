import SwiftUI
import NowfrogCore

/// A titled run of photos in a grid (a month, or one untitled group for search results and albums).
struct PhotoGroup: Identifiable {
    let id: String
    let title: String?
    let indices: [Int]
}

/// Opens the viewer on a list of photos at a position.
struct PhotoViewerTarget: Identifiable {
    let id = UUID()
    let indices: [Int]
    let start: Int
}

/// The photo grid: square cells, month headers, pinch to change the number of columns (3–7), tap to open or to select.
struct PhotoGridView: View {
    @Environment(AppEnvironment.self) private var env
    let groups: [PhotoGroup]
    @Binding var selecting: Bool
    @Binding var selection: Set<String>
    @AppStorage("photos.columns") private var columns = 4
    @State private var viewer: PhotoViewerTarget?
    @State private var pinch: CGFloat = 1

    private var model: PhotosModel { env.photos }

    var body: some View {
        let all = groups.flatMap(\.indices)
        let cols = Array(repeating: GridItem(.flexible(), spacing: 2), count: max(3, min(7, columns)))
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(groups) { group in
                    Section {
                        LazyVGrid(columns: cols, spacing: 2) {
                            ForEach(group.indices, id: \.self) { i in
                                cell(i, in: all)
                            }
                        }
                        .padding(.bottom, 12)
                    } header: {
                        if let t = group.title {
                            Text(t)
                                .font(.headline)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.bar)
                        }
                    }
                }
            }
            .scaleEffect(pinch, anchor: .top)
        }
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { v in pinch = min(1.15, max(0.87, v.magnification)) }
                .onEnded { v in
                    withAnimation(.snappy) {
                        if v.magnification > 1.15 { columns = max(3, columns - 1) }
                        if v.magnification < 0.87 { columns = min(7, columns + 1) }
                        pinch = 1
                    }
                }
        )
        .fullScreenCover(item: $viewer) { t in
            PhotoViewer(indices: t.indices, start: t.start)
                .environment(env)
        }
    }

    @ViewBuilder
    private func cell(_ i: Int, in all: [Int]) -> some View {
        let p = model.photos[i]
        let selected = selection.contains(p.id)
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { PhotoThumb(entry: p) }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 3) {
                    if p.isVideo { Image(systemName: "video.fill") }
                    if model.library.isFavorite(p.id) { Image(systemName: "heart.fill") }
                }
                .font(.caption2)
                .foregroundStyle(.white)
                .shadow(radius: 2)
                .padding(4)
            }
            .overlay(alignment: .bottomTrailing) {
                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? Color.accentColor : .white)
                        .background(Circle().fill(selected ? Color.white : Color.clear).padding(3))
                        .shadow(radius: 2)
                        .padding(4)
                }
            }
            .opacity(selecting && selected ? 0.75 : 1)
            .contentShape(Rectangle())
            .onTapGesture {
                if selecting {
                    if selected { selection.remove(p.id) } else { selection.insert(p.id) }
                } else {
                    viewer = PhotoViewerTarget(indices: all, start: all.firstIndex(of: i) ?? 0)
                }
            }
            .onLongPressGesture {
                selecting = true
                selection.insert(p.id)
            }
            .accessibilityLabel(p.takenDate()?.formatted(date: .abbreviated, time: .shortened) ?? p.fileName)
    }
}

/// One thumbnail from the packs: the cached image at once, else loaded.
struct PhotoThumb: View {
    @Environment(AppEnvironment.self) private var env
    let entry: PhotoEntry
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color.secondary.opacity(0.15))
            if let img = image ?? env.photos.thumbs.cached(entry.id) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            }
        }
        .task(id: entry.id) {
            if env.photos.thumbs.cached(entry.id) == nil {
                image = await env.photos.thumbs.image(for: entry)
            }
        }
    }
}

/// A face cut out of a photo's thumbnail (people grid).
struct PhotoFaceThumb: View {
    @Environment(AppEnvironment.self) private var env
    let entry: PhotoEntry
    let box: CGRect?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Circle().fill(Color.secondary.opacity(0.2))
            if let img = image {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Image(systemName: "person.fill").font(.largeTitle).foregroundStyle(.secondary)
            }
        }
        .clipShape(Circle())
        .task(id: entry.id) {
            guard let full = await env.photos.thumbs.image(for: entry) else { return }
            image = Self.crop(full, box)
        }
    }

    /// The face box (fractions) widened by 60 % and squared, clamped to the image.
    static func crop(_ img: UIImage, _ box: CGRect?) -> UIImage {
        guard let box, let cg = img.cgImage else { return img }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let side = max(box.width * w, box.height * h) * 1.6
        let cx = (box.midX) * w, cy = (box.midY) * h
        var r = CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side)
        r = r.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard !r.isNull, let out = cg.cropping(to: r.integral) else { return img }
        return UIImage(cgImage: out)
    }
}
