import SwiftUI
import MapKit
import NowfrogCore

/// Info, sliding up over the viewer: title and caption (edited in place), date, camera and lens, place on a small map,
/// people, and the tags and colours the index found, each opening its collection.
struct PhotoInfoView: View {
    @Environment(AppEnvironment.self) private var env
    let entry: PhotoEntry
    /// Shows Adjust Date & Time / Adjust Location (the viewer's Info).
    let canAdjust: Bool
    let onRoute: (PhotosRoute) -> Void
    @State private var title = ""
    @State private var adjustingDate = false
    @State private var adjustingLocation = false

    init(entry: PhotoEntry, canAdjust: Bool = false, onRoute: @escaping (PhotosRoute) -> Void) {
        self.entry = entry
        self.canAdjust = canAdjust
        self.onRoute = onRoute
    }

    private var onAdjustDate: (() -> Void)? { canAdjust ? { adjustingDate = true } : nil }
    private var onAdjustLocation: (() -> Void)? { canAdjust ? { adjustingLocation = true } : nil }
    @State private var caption = ""

    private var model: PhotosModel { env.photos }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Add a Title", text: $title)
                        .font(.title3.weight(.semibold))
                        .submitLabel(.done)
                        .onSubmit(save)
                    TextField("Add a Caption", text: $caption, axis: .vertical)
                        .lineLimit(1...6)
                        .foregroundStyle(.secondary)
                }
                dateBlock
                cameraCard
                placeBlock
                peopleBlock
                tagsBlock
                albumsBlock
                if let text = entry.text, !text.isEmpty {
                    block("Text in the Photo") {
                        Text(text).font(.callout).textSelection(.enabled)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            title = model.library.meta[entry.id]?.title ?? ""
            caption = model.library.meta[entry.id]?.caption ?? ""
        }
        .onDisappear(perform: save)
        .sheet(isPresented: $adjustingDate) {
            PhotoAdjustDateSheet(entry: entry) { date in
                let id = entry.id
                Task { await model.setDate(id, date) }
            }
        }
        .sheet(isPresented: $adjustingLocation) {
            PhotoAdjustLocationSheet(entry: entry) { loc in
                let id = entry.id
                Task { await model.setLocation(id, loc) }
            }
            .environment(env)
        }
    }

    private func save() {
        let m = model.library.meta[entry.id]
        guard title != (m?.title ?? "") || caption != (m?.caption ?? "") else { return }
        let t = title, c = caption, id = entry.id
        Task { await model.setMeta(id, title: t, caption: c) }
    }

    // MARK: Blocks

    private var dateBlock: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                if let d = entry.takenDate() {
                    Text(d.formatted(.dateTime.weekday(.wide).day().month(.wide).year()))
                        .font(.headline)
                    Text(d.formatted(date: .omitted, time: .shortened))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("No Date").font(.headline)
                    Text("The file has no capture date.").font(.subheadline).foregroundStyle(.secondary)
                }
                if model.isEdited(entry.id) {
                    Label("Edited", systemImage: "slider.horizontal.3")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 8)
            if let onAdjustDate {
                Button("Adjust", action: onAdjustDate)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
            }
        }
    }

    private var cameraCard: some View {
        let ext = (entry.fileName as NSString).pathExtension.uppercased()
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(entry.cam ?? "Unknown Camera").font(.subheadline.weight(.semibold))
                Spacer()
                if !ext.isEmpty {
                    Text(ext)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 5))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(.tertiarySystemFill).opacity(0.6))
            VStack(alignment: .leading, spacing: 6) {
                if let lens = entry.lens, !lens.isEmpty {
                    Text(lens).font(.subheadline)
                }
                HStack(spacing: 14) {
                    if let w = entry.w, let h = entry.h {
                        let mp = Double(w * h) / 1_000_000
                        Text(mp >= 1 ? "\(Int(mp.rounded())) MP" : String(format: "%.1f MP", mp))
                        Text(verbatim: "\(w) × \(h)")
                    }
                    if entry.isVideo { Label("Video", systemImage: "video").labelStyle(.titleAndIcon) }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                Text(entry.fileName)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18, style: .continuous))
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private var placeBlock: some View {
        let coordinate = entry.gps.flatMap { $0.count == 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil }
        if entry.place != nil || coordinate != nil {
            VStack(alignment: .leading, spacing: 0) {
                if let c = coordinate {
                    Map(initialPosition: .region(MKCoordinateRegion(center: c, latitudinalMeters: 4000, longitudinalMeters: 4000)),
                        interactionModes: []) {
                        Annotation("", coordinate: c) {
                            PhotoThumb(entry: entry)
                                .frame(width: 46, height: 46)
                                .clipShape(.rect(cornerRadius: 9, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(.white, lineWidth: 2))
                                .shadow(radius: 3)
                                .environment(env)
                        }
                    }
                    .frame(height: 150)
                    .allowsHitTesting(false)
                }
                Button {
                    if let p = entry.place { onRoute(.place(p)) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.place.map(PhotoFacetPicker.cityTitle) ?? "Location").font(.subheadline.weight(.semibold))
                            if let c = coordinate {
                                Text(String(format: "%.4f, %.4f", c.latitude, c.longitude))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if entry.place != nil { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
                    }
                    .padding(14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(entry.place == nil)
                if let onAdjustLocation {
                    Divider().padding(.leading, 14)
                    Button("Adjust Location", action: onAdjustLocation)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .buttonStyle(.borderless)
                }
            }
            .background(Color(.secondarySystemBackground))
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
        } else if let onAdjustLocation {
            Button(action: onAdjustLocation) {
                Label("Add a Location", systemImage: "mappin.and.ellipse")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var peopleBlock: some View {
        let clusters = uniqueClusters
        if !clusters.isEmpty {
            block("People") {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(clusters, id: \.self) { c in
                            Button {
                                onRoute(.person(c))
                            } label: {
                                VStack(spacing: 6) {
                                    PhotoFaceThumb(entry: entry, box: model.faceBox(c, in: entry))
                                        .frame(width: 58, height: 58)
                                    Text(model.library.personName(c) ?? "Add Name")
                                        .font(.caption)
                                        .foregroundStyle(model.library.personName(c) == nil ? .secondary : .primary)
                                        .lineLimit(1)
                                        .frame(maxWidth: 72)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var uniqueClusters: [Int] {
        var seen = Set<Int>()
        return entry.faces.compactMap { f in
            let e = model.library.effectiveCluster(f.c)
            return seen.insert(e).inserted ? e : nil
        }
    }

    @ViewBuilder
    private var tagsBlock: some View {
        let tags = Array((model.extras.tags[entry.id] ?? []).prefix(18))
        let flags = model.extras.flags[entry.id] ?? []
        let colors = model.extras.colors[entry.id] ?? []
        if !tags.isEmpty || !flags.isEmpty {
            block("Tags") {
                ChipFlowLayout(spacing: 8) {
                    ForEach(flags, id: \.self) { f in
                        chip(PhotoCategory.display(f), symbol: "tag") { onRoute(.category(f)) }
                    }
                    ForEach(tags, id: \.t) { t in
                        chip(PhotoCategory.display(t.t), symbol: nil) { onRoute(.category(t.t)) }
                    }
                }
            }
        }
        if !colors.isEmpty {
            block("Colors") {
                ChipFlowLayout(spacing: 8) {
                    ForEach(colors, id: \.self) { c in
                        Button {
                            onRoute(.category(c))
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(PhotoColorName.rgb(c).map { Color(hex: $0) } ?? .gray)
                                    .overlay(Circle().stroke(.primary.opacity(0.15), lineWidth: 1))
                                    .frame(width: 14, height: 14)
                                Text(PhotoCategory.display(c))
                            }
                            .chipStyle()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var albumsBlock: some View {
        let albums = model.library.albums(containing: entry.id)
        if !albums.isEmpty {
            block("Albums") {
                ChipFlowLayout(spacing: 8) {
                    ForEach(albums) { a in
                        chip(a.name, symbol: "rectangle.stack") { onRoute(.album(a.id)) }
                    }
                }
            }
        }
    }

    private func chip(_ title: String, symbol: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.caption) }
                Text(title)
            }
            .chipStyle()
        }
        .buttonStyle(.plain)
    }

    private func block<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content()
        }
    }
}

extension View {
    /// A tappable capsule: tags, colours, places, recent searches.
    func chipStyle(active: Bool = false) -> some View {
        self
            .font(.subheadline)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .foregroundStyle(active ? Color.white : Color.primary)
            .background(active ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color(.tertiarySystemFill)), in: .capsule)
            .contentShape(.capsule)
    }
}
