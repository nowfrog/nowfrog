import SwiftUI
import NowfrogCore

// MARK: Detail

struct WardrobeLookDetailView: View {
    let lookID: UUID
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var editor: WardrobeLookEditorTarget?
    @State private var confirmDelete = false

    var body: some View {
        if let look = env.wardrobe.look(lookID) {
            content(look)
        } else {
            ContentUnavailableView("Look Removed", systemImage: "rectangle.3.group")
        }
    }

    private func content(_ look: WardrobeLook) -> some View {
        let model = env.wardrobe
        let items = look.itemIds.reversed().compactMap { model.item($0) }
        return List {
            Section {
                ZStack {
                    Rectangle().fill(Color(.secondarySystemBackground))
                    LookCanvasView(look: look, maxPixel: 900).padding(12)
                }
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            Section {
                Button {
                    model.toggleFavorite(look)
                } label: {
                    Label(look.favorite ? "Favourite" : "Add to Favourites", systemImage: look.favorite ? "heart.fill" : "heart")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
                .tint(.pink)
                .accessibilityLabel(look.favorite ? "Remove from Favourites" : "Favourite")
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            Section("Items") {
                ForEach(items) { item in
                    NavigationLink(value: WardrobeRoute.item(item.id)) {
                        HStack(spacing: 12) {
                            WardrobeItemImage(item: item, maxPixel: 200, inset: 3)
                                .frame(width: 44, height: 44)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.displayTitle)
                                if let subtitle = item.displaySubtitle {
                                    Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            if !look.seasons.isEmpty || !look.tags.isEmpty || !look.notes.isEmpty {
                Section("Details") {
                    if !look.seasons.isEmpty {
                        LabeledContent("Seasons", value: Season.allCases.filter { look.seasons.contains($0) }.map(\.title).joined(separator: ", "))
                    }
                    if !look.tags.isEmpty { LabeledContent("Tags", value: look.tags.map { "#\($0)" }.joined(separator: " ")) }
                    if !look.notes.isEmpty { Text(look.notes) }
                }
            }
        }
        .navigationTitle(model.lookName(look))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { editor = WardrobeLookEditorTarget(look: look) }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
            }
        }
        .sheet(item: $editor) { WardrobeLookEditor(target: $0) }
        .confirmationDialog("Delete “\(model.lookName(look))”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                model.delete(look)
                dismiss()
            }
        } message: {
            Text("The items stay. Its file moves to Wardrobe/Looks/.trash.")
        }
    }
}

// MARK: Editor

/// Compose a look: items on a square canvas, dragged and pinched into place.
struct WardrobeLookEditor: View {
    let target: WardrobeLookEditorTarget
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var pieces: [LookPiece] = []
    @State private var seasons: Set<Season> = []
    @State private var notes = ""
    @State private var tagsText = ""
    @State private var selected: UUID?
    @State private var pickerCategory: WardrobeCategory?
    @State private var saving = false
    @State private var loaded = false
    /// A piece is being dragged or pinched: the page doesn't scroll meanwhile, or its pan fights the drag.
    @State private var manipulating = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    canvas
                    pieceControls
                    itemPicker
                    VStack(spacing: 12) {
                        TextField("Name (optional)", text: $name)
                            .textFieldStyle(.roundedBorder)
                        SeasonToggles(selection: $seasons)
                        TextField("Tags, separated by commas", text: $tagsText)
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                        TextField("Notes", text: $notes, axis: .vertical)
                            .lineLimit(2...5)
                            .textFieldStyle(.roundedBorder)
                    }
                }
                .padding(.horizontal, MediaLayout.margin)
                .padding(.bottom, 32)
            }
            .scrollDisabled(manipulating)
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(target.look == nil ? "New Look" : "Edit Look")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(pieces.isEmpty || saving)
                }
            }
            .onAppear(perform: load)
        }
    }

    // MARK: Canvas

    private var canvas: some View {
        GeometryReader { geo in
            let side = geo.size.width
            ZStack(alignment: .topLeading) {
                Color(.secondarySystemBackground)
                    .contentShape(.rect)
                    .onTapGesture { selected = nil }
                ForEach(pieces.sorted { $0.z < $1.z }, id: \.itemId) { p in
                    if let item = env.wardrobe.item(p.itemId) {
                        LookPieceView(item: item, piece: p, side: side, selected: selected == p.itemId,
                                      onSelect: { selected = p.itemId },
                                      onManipulating: { manipulating = $0 },
                                      onMove: { move(p.itemId, dx: $0, dy: $1) },
                                      onScale: { resize(p.itemId, by: $0) })
                    }
                }
                if pieces.isEmpty {
                    Text("Tap items below to add them.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: side, height: side)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: side, height: side)
            // The pieces measure their drags here: in their own space the moving piece shifted the origin under the
            // finger every frame and the translation fed back into itself (the piece jittered left and right).
            .coordinateSpace(.named(LookPieceView.canvasSpace))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .aspectRatio(1, contentMode: .fit)
    }

    @ViewBuilder private var pieceControls: some View {
        HStack(spacing: 8) {
            Button {
                arrange()
            } label: {
                Label("Arrange", systemImage: "wand.and.stars")
            }
            .disabled(pieces.isEmpty)
            Spacer()
            if let id = selected {
                Button { restack(id, up: false) } label: { Image(systemName: "square.2.layers.3d.bottom.filled") }
                    .accessibilityLabel("Send Backward")
                Button { restack(id, up: true) } label: { Image(systemName: "square.2.layers.3d.top.filled") }
                    .accessibilityLabel("Bring Forward")
                Button { resize(id, by: 0.85) } label: { Image(systemName: "minus.magnifyingglass") }
                    .accessibilityLabel("Smaller")
                Button { resize(id, by: 1.18) } label: { Image(systemName: "plus.magnifyingglass") }
                    .accessibilityLabel("Bigger")
                Button(role: .destructive) { toggle(id) } label: { Image(systemName: "trash") }
                    .accessibilityLabel("Remove from Look")
            }
        }
        .buttonStyle(.bordered)
        .font(.subheadline)
    }

    private var itemPicker: some View {
        let model = env.wardrobe
        let all = model.activeItems.sorted { a, b in
            if a.category != b.category {
                return (WardrobeCategory.known.firstIndex(of: a.category) ?? 99) < (WardrobeCategory.known.firstIndex(of: b.category) ?? 99)
            }
            return a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
        }
        let shown = pickerCategory.map { c in all.filter { $0.category == c } } ?? all
        return VStack(alignment: .leading, spacing: 10) {
            WardrobeCategoryChips(selection: $pickerCategory, available: WardrobeItemsPage.categories(in: all))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(shown) { item in
                        let on = pieces.contains { $0.itemId == item.id }
                        Button { toggle(item.id) } label: {
                            WardrobeItemImage(item: item, maxPixel: 240, inset: 4)
                                .frame(width: 76, height: 76)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(on ? Color.accentColor : .clear, lineWidth: 3)
                                }
                                .overlay(alignment: .topTrailing) {
                                    if on {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.white, Color.accentColor)
                                            .padding(4)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.displayTitle)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(height: 84)
        }
    }

    // MARK: Changes

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let look = target.look {
            name = look.name
            pieces = look.pieces
            seasons = look.seasons
            notes = look.notes
            tagsText = look.tags.joined(separator: ", ")
        } else {
            let items = target.startWith.compactMap { env.wardrobe.item($0) }
            pieces = LookLayout.arrange(items)
        }
    }

    private func move(_ id: UUID, dx: Double, dy: Double) {
        guard let i = pieces.firstIndex(where: { $0.itemId == id }) else { return }
        pieces[i].x = min(max(pieces[i].x + dx, 0), 1)
        pieces[i].y = min(max(pieces[i].y + dy, 0), 1)
    }

    /// Adds the item where `LookLayout` would put it among the others, or takes it out.
    private func toggle(_ id: UUID) {
        if pieces.contains(where: { $0.itemId == id }) {
            pieces.removeAll { $0.itemId == id }
            if selected == id { selected = nil }
            return
        }
        guard let item = env.wardrobe.item(id) else { return }
        let others = pieces.compactMap { env.wardrobe.item($0.itemId) }
        guard var placed = LookLayout.arrange(others + [item]).first(where: { $0.itemId == id }) else { return }
        placed.z = (pieces.map(\.z).max() ?? 0) + 1
        withAnimation(.snappy) { pieces.append(placed) }
        selected = id
    }

    private func arrange() {
        let items = pieces.compactMap { env.wardrobe.item($0.itemId) }
        withAnimation(.snappy) { pieces = LookLayout.arrange(items) }
    }

    private func restack(_ id: UUID, up: Bool) {
        var ordered = pieces.sorted { $0.z < $1.z }
        guard let i = ordered.firstIndex(where: { $0.itemId == id }) else { return }
        let j = up ? i + 1 : i - 1
        guard ordered.indices.contains(j) else { return }
        ordered.swapAt(i, j)
        for k in ordered.indices { ordered[k].z = k }
        pieces = ordered
    }

    private func resize(_ id: UUID, by factor: Double) {
        guard let i = pieces.firstIndex(where: { $0.itemId == id }) else { return }
        pieces[i].scale = min(max(pieces[i].scale * factor, LookPiece.minScale), LookPiece.maxScale)
    }

    private func save() {
        var draft = WardrobeLookDraft(name: name, pieces: pieces)
        draft.seasons = seasons
        draft.notes = notes
        draft.tags = tagsText.split(separator: ",").map { String($0) }
        saving = true
        let model = env.wardrobe
        let editing = target.look
        Task {
            if await model.saveLook(draft, editing: editing) != nil {
                if editing == nil { model.show("Look saved") }
                dismiss()
            }
            saving = false
        }
    }
}

/// One item on the editor's canvas: drag to move, pinch to resize, tap to select. The piece shows its stored
/// position plus the live translation (measured in the canvas's fixed space) until the gesture ends, which commits it.
private struct LookPieceView: View {
    static let canvasSpace = "wardrobe.look.canvas"

    let item: WardrobeItem
    let piece: LookPiece
    let side: CGFloat
    let selected: Bool
    let onSelect: () -> Void
    let onManipulating: (Bool) -> Void
    /// The committed changes, applied by the editor to its current piece: a drag and a pinch ending together
    /// both count (each one replacing the whole piece lost the other).
    let onMove: (_ dx: Double, _ dy: Double) -> Void
    let onScale: (Double) -> Void
    @GestureState private var drag: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1

    private var active: Bool { drag != .zero || pinch != 1 }

    var body: some View {
        let size = CGFloat(piece.scale) * side * pinch
        let moving = active
        WardrobePieceImage(item: item, maxPixel: 700)
            .frame(width: size, height: size)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor.opacity(0.8), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                }
            }
            .contentShape(.rect)
            .onTapGesture(perform: onSelect)
            .gesture(moveGesture.simultaneously(with: scaleGesture))
            .position(x: CGFloat(piece.x) * side + drag.width, y: CGFloat(piece.y) * side + drag.height)
            // Follows the finger exactly: no implicit animation from elsewhere (adding a piece animates) while moving.
            .transaction { if moving { $0.animation = nil } }
            .onChange(of: moving) { _, on in onManipulating(on) }
            .accessibilityLabel(item.displayTitle)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.canvasSpace))
            .updating($drag) { value, state, _ in state = value.translation }
            .onChanged { _ in if !selected { onSelect() } }
            .onEnded { value in
                onMove(Double(value.translation.width / side), Double(value.translation.height / side))
            }
    }

    private var scaleGesture: some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value.magnification }
            .onChanged { _ in if !selected { onSelect() } }
            .onEnded { value in onScale(Double(value.magnification)) }
    }
}
