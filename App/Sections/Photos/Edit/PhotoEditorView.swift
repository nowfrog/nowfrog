import SwiftUI
import UIKit
import NowfrogCore

private enum PhotoEditTab: String, CaseIterable, Identifiable {
    case adjust, filters, crop, markup

    var id: String { rawValue }

    var title: String {
        switch self {
        case .adjust: return "Adjust"
        case .filters: return "Filters"
        case .crop: return "Crop"
        case .markup: return "Markup"
        }
    }

    var symbol: String {
        switch self {
        case .adjust: return "dial.medium"
        case .filters: return "camera.filters"
        case .crop: return "crop.rotate"
        case .markup: return "pencil.tip.crop.circle"
        }
    }
}

private enum PhotoEditTool: Hashable {
    case auto
    case adjustment(PhotoAdjustment)
}

private enum PhotoCropDial: String, CaseIterable, Identifiable {
    case straighten, vertical, horizontal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .straighten: return "Straighten"
        case .vertical: return "Vertical"
        case .horizontal: return "Horizontal"
        }
    }
}

/// One undo step: the recipe and the absolute rotation.
private struct PhotoEditSnapshot: Equatable {
    var recipe: PhotoEditRecipe
    var rotate: Int
}

private let markupColors: [(name: String, hex: String)] = [
    ("White", "#FFFFFF"), ("Black", "#000000"), ("Red", "#FF3B30"),
    ("Yellow", "#FFCC00"), ("Blue", "#007AFF"), ("Green", "#34C759"),
]

/// The photo editor, full screen and black like Photos: Adjust (Auto and the light, colour and detail sliders on a
/// ruler dial), Filters, Crop (rotate, flip, aspect, straighten, perspective) and Markup (PencilKit and text). The
/// preview renders off the main thread; touch and hold it to see the original. Undo and redo within the session.
struct PhotoEditorView: View {
    let title: String
    let source: UIImage
    let baseRotate: Int
    let isEdited: Bool
    let onDone: (PhotoEditRecipe, Int) -> Void
    let onRevert: () -> Void
    let onCancel: () -> Void

    private let initial: PhotoEditSnapshot
    @State private var recipe: PhotoEditRecipe
    @State private var rotate: Int
    @State private var history: [PhotoEditSnapshot]
    @State private var historyIndex = 0
    @State private var session: PhotoEditSession
    @State private var tab: PhotoEditTab = .adjust
    @State private var tool: PhotoEditTool = .adjustment(.exposure)
    @State private var cropDial: PhotoCropDial = .straighten
    @State private var straightening = false
    @State private var confirmingRevert = false
    @State private var confirmingDiscard = false
    @GestureState private var holding = false
    // Markup
    @State private var markupInset: CGFloat = 0
    @State private var selectedText: String?
    @State private var editingText = false
    @State private var textTarget: String?
    @State private var textDraft = ""
    @State private var canvasFocus = 0

    init(title: String, source: UIImage, recipe: PhotoEditRecipe, rotate: Int, baseRotate: Int, isEdited: Bool,
         onDone: @escaping (PhotoEditRecipe, Int) -> Void, onRevert: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.title = title
        self.source = source
        self.baseRotate = PhotoEdit.normalized(baseRotate)
        self.isEdited = isEdited
        self.onDone = onDone
        self.onRevert = onRevert
        self.onCancel = onCancel
        let snap = PhotoEditSnapshot(recipe: recipe, rotate: PhotoEdit.normalized(rotate))
        initial = snap
        _recipe = State(initialValue: snap.recipe)
        _rotate = State(initialValue: snap.rotate)
        _history = State(initialValue: [snap])
        _session = State(initialValue: PhotoEditSession(source: source))
    }

    /// The clockwise turn the preview adds to `source` (which already carries `baseRotate`).
    private var turn: Int { PhotoEdit.normalized(rotate - baseRotate) }

    /// Width / height of the photo after turn, flip, straighten and perspective (what crop fractions refer to).
    private var geometryAspect: CGFloat {
        let s = source.size
        guard s.width > 0, s.height > 0 else { return 1 }
        return turn % 180 == 90 ? s.height / s.width : s.width / s.height
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                previewArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                controls
                    .padding(.top, 8)
                tabBar
            }
            // The tool picker docks at the bottom in Markup: the controls and tabs sit above it, the photo shrinks.
            .padding(.bottom, tab == .markup ? markupInset : 0)
            .animation(.snappy, value: markupInset)
        }
        .environment(\.colorScheme, .dark)
        .task {
            await session.prepare()
            requestPreview()
        }
        .onChange(of: recipe) { _, _ in requestPreview() }
        .onChange(of: rotate) { _, _ in requestPreview() }
        .onChange(of: tab) { _, new in
            if new != .markup {
                markupInset = 0
                selectedText = nil
            }
            requestPreview()
        }
        .confirmationDialog("Revert to Original", isPresented: $confirmingRevert, titleVisibility: .visible) {
            Button("Revert to Original", role: .destructive) { onRevert() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All edits made to this photo will be removed.")
        }
        .confirmationDialog("Discard Changes", isPresented: $confirmingDiscard, titleVisibility: .hidden) {
            Button("Discard Changes", role: .destructive) { onCancel() }
            Button("Keep Editing", role: .cancel) {}
        }
        .alert("Text", isPresented: $editingText) {
            TextField("Text", text: $textDraft)
            Button("Cancel", role: .cancel) { finishEditing(save: false) }
            Button("Done") { finishEditing(save: true) }
        }
    }

    // MARK: - Rendering

    private var previewKind: PhotoEditPreviewKind {
        switch tab {
        case .crop: return .uncropped
        case .markup: return .noMarkup
        default: return .full
        }
    }

    private func requestPreview() {
        session.request(recipe, turn: turn, kind: previewKind)
        if tab == .filters { session.makeFilterThumbs(recipe, turn: turn) }
    }

    // MARK: - History

    /// Records an undo step (called when a gesture or slider ends).
    private func commit() {
        let s = PhotoEditSnapshot(recipe: recipe, rotate: rotate)
        guard s != history[historyIndex] else { return }
        history.removeSubrange((historyIndex + 1)...)
        history.append(s)
        if history.count > 200 { history.removeFirst() }
        historyIndex = history.count - 1
    }

    private func undo() {
        guard historyIndex > 0 else { return }
        historyIndex -= 1
        restore(history[historyIndex])
    }

    private func redo() {
        guard historyIndex < history.count - 1 else { return }
        historyIndex += 1
        restore(history[historyIndex])
    }

    private func restore(_ s: PhotoEditSnapshot) {
        recipe = s.recipe
        rotate = s.rotate
        selectedText = nil
    }

    /// The recipe as handed back: no full crop, no empty texts, no empty markup.
    private static func cleaned(_ r: PhotoEditRecipe) -> PhotoEditRecipe {
        var out = r
        if out.crop?.isFull ?? false { out.crop = nil }
        if var m = out.markup {
            m.texts.removeAll { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if (m.drawing ?? "").isEmpty { m.drawing = nil }
            out.markup = m.isEmpty ? nil : m
        }
        if out.filter == nil { out.filterAmount = 1 }
        return out
    }

    /// For "did anything change": the canvas size alone (the layout) is not a change.
    private static func comparable(_ r: PhotoEditRecipe) -> PhotoEditRecipe {
        var out = cleaned(r)
        if out.markup != nil {
            out.markup?.canvasW = 0
            out.markup?.canvasH = 0
        }
        return out
    }

    private var hasChanges: Bool {
        rotate != initial.rotate || Self.comparable(recipe) != Self.comparable(initial.recipe)
    }

    private func done() {
        if hasChanges {
            onDone(Self.cleaned(recipe), PhotoEdit.normalized(rotate))
        } else {
            onCancel()
        }
    }

    private func cancel() {
        if hasChanges { confirmingDiscard = true } else { onCancel() }
    }

    // MARK: - Top bar

    private var topBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Button(action: cancel) {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Cancel")
                Spacer(minLength: 0)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .glassEffect(.regular, in: .capsule)
                Spacer(minLength: 0)
                Button(action: done) {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(width: 44, height: 44)
                }
                .glassEffect(.regular.tint(.yellow).interactive(), in: .circle)
                .accessibilityLabel("Done")
            }
            HStack(spacing: 12) {
                HStack(spacing: 0) {
                    Button(action: undo) {
                        Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 36)
                    }
                    .disabled(historyIndex == 0)
                    .accessibilityLabel("Undo")
                    Button(action: redo) {
                        Image(systemName: "arrow.uturn.forward").frame(width: 44, height: 36)
                    }
                    .disabled(historyIndex >= history.count - 1)
                    .accessibilityLabel("Redo")
                }
                .font(.subheadline.weight(.semibold))
                .glassEffect(.regular.interactive(), in: .capsule)
                Spacer(minLength: 0)
                if isEdited {
                    Button("Revert") { confirmingRevert = true }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .frame(height: 36)
                        .glassEffect(.regular.interactive(), in: .capsule)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    // MARK: - Preview

    @ViewBuilder
    private var previewArea: some View {
        switch tab {
        case .crop:
            PhotoEditCropArea(image: session.imageKind == .uncropped ? session.image : nil, crop: cropBinding,
                              ratio: PhotoCropAspect.ratio(recipe.aspect, imageAspect: geometryAspect),
                              straightening: straightening, onCommit: commit)
        case .markup:
            markupArea
        default:
            photoArea
        }
    }

    /// Touch and hold: the original, as in Photos.
    private var holdGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.2)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($holding) { value, state, _ in
                switch value {
                case .second(true, _): state = true
                default: break
                }
            }
    }

    private var photoArea: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                if let shown = holding ? Optional(source) : session.image {
                    Image(uiImage: shown)
                        .resizable()
                        .scaledToFit()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    ProgressView()
                        .tint(.white)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                if holding {
                    Text("Original")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.top, 14)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(holdGesture)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Edited photo")
            .accessibilityAddTraits(.isImage)
        }
    }

    private var markupArea: some View {
        GeometryReader { geo in
            let bounds = CGRect(origin: .zero, size: geo.size).insetBy(dx: 12, dy: 8)
            if let img = session.image {
                let frame = PhotoEditGeometry.fit(img.size, in: bounds)
                ZStack(alignment: .topLeading) {
                    Image(uiImage: img)
                        .resizable()
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                    PhotoMarkupCanvas(drawing: recipe.markup?.drawing,
                                      savedSize: CGSize(width: recipe.markup?.canvasW ?? 0, height: recipe.markup?.canvasH ?? 0),
                                      focus: canvasFocus,
                                      onChange: { s, size, user in drawingChanged(s, size: size, user: user) },
                                      onObscured: { h in markupInset = h })
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                    PhotoMarkupTextLayer(texts: recipe.markup?.texts ?? [], size: frame.size, selected: $selectedText,
                                         onMove: moveText, onScale: scaleText, onEdit: beginEditing)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                }
            } else {
                ProgressView()
                    .tint(.white)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }

    // MARK: - Controls

    @ViewBuilder
    private var controls: some View {
        switch tab {
        case .adjust: adjustControls
        case .filters: filterControls
        case .crop: cropControls
        case .markup: markupControls
        }
    }

    private func toolTitle(_ t: PhotoEditTool) -> String {
        switch t {
        case .auto: return "Auto"
        case .adjustment(let a): return a.title
        }
    }

    private func toolValueText(_ t: PhotoEditTool) -> String {
        switch t {
        case .auto: return recipe.auto ? "On" : "Off"
        case .adjustment(let a): return "\(Int((recipe.value(a) * 100).rounded()))"
        }
    }

    private var adjustControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Text(toolTitle(tool).uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Text(toolValueText(tool))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        toolButton(.auto, symbol: "wand.and.stars", value: recipe.auto ? 1 : 0)
                        ForEach(PhotoAdjustment.allCases) { a in
                            toolButton(.adjustment(a), symbol: a.symbol, value: recipe.value(a))
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .onChange(of: tool) { _, t in
                    withAnimation(.snappy) { proxy.scrollTo(t, anchor: .center) }
                }
            }
            switch tool {
            case .auto:
                Text(recipe.auto ? "Auto is adjusting light and color. Tap to turn off." : "Tap Auto to adjust light and color.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(height: 44)
            case .adjustment(let a):
                PhotoEditDial(value: Binding(get: { recipe.value(a) * 100 }, set: { recipe.set(a, $0 / 100) }),
                              range: (a.range.lowerBound * 100)...(a.range.upperBound * 100),
                              step: 2, spacing: 7,
                              onEditingChanged: { editing in if !editing { commit() } },
                              accessibilityName: a.title)
                    .id(a)
                    .padding(.horizontal, 16)
            }
        }
    }

    private func toolButton(_ t: PhotoEditTool, symbol: String, value: Double) -> some View {
        Button {
            if t == .auto {
                recipe.auto.toggle()
                commit()
            }
            tool = t
        } label: {
            PhotoEditToolButton(symbol: symbol, value: value, selected: tool == t)
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { reset(t) })
        .id(t)
        .accessibilityLabel(toolTitle(t))
        .accessibilityValue(toolValueText(t))
        .accessibilityHint("Tap twice quickly to reset")
    }

    private func reset(_ t: PhotoEditTool) {
        switch t {
        case .auto: recipe.auto = false
        case .adjustment(let a): recipe.set(a, 0)
        }
        commit()
    }

    private var filterControls: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    filterCell(nil)
                    ForEach(PhotoFilterPreset.allCases) { p in filterCell(p) }
                }
                .padding(.horizontal, 16)
            }
            if let f = recipe.filter {
                HStack(spacing: 8) {
                    Text(f.title.uppercased())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.7))
                    Text("\(Int((recipe.filterAmount * 100).rounded()))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                }
                PhotoEditDial(value: Binding(get: { recipe.filterAmount * 100 },
                                             set: { recipe.filterAmount = min(max($0 / 100, 0), 1) }),
                              range: 0...100, step: 2, spacing: 7,
                              onEditingChanged: { editing in if !editing { commit() } },
                              accessibilityName: "\(f.title) intensity")
                    .id(f)
                    .padding(.horizontal, 16)
            } else {
                Color.clear.frame(height: 62)
            }
        }
    }

    private func filterCell(_ p: PhotoFilterPreset?) -> some View {
        let selected = recipe.filter == p
        return Button {
            if recipe.filter != p {
                recipe.filter = p
                recipe.filterAmount = 1
                commit()
            }
        } label: {
            VStack(spacing: 6) {
                Group {
                    if let img = session.filterThumbs[p?.rawValue ?? "original"] {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.1)
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(selected ? Color.yellow : Color.clear, lineWidth: 2)
                }
                Text(p?.title ?? "Original")
                    .font(.caption2.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.yellow : Color.white.opacity(0.8))
                    .lineLimit(1)
            }
            .frame(width: 76)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(p?.title ?? "Original")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Crop

    private var cropBinding: Binding<PhotoEditRect> {
        Binding(get: { recipe.crop ?? .full }, set: { recipe.crop = $0.isFull ? nil : $0 })
    }

    private var aspectBinding: Binding<String> {
        Binding(get: { recipe.aspect ?? "freeform" }, set: { setAspect($0) })
    }

    private var geometryChanged: Bool { recipe.hasGeometry || rotate != 0 }

    private func setAspect(_ key: String) {
        recipe.aspect = key
        if let r = PhotoCropAspect.ratio(key, imageAspect: geometryAspect) {
            let c = PhotoCropAspect.fit(ratio: r, imageAspect: geometryAspect, around: recipe.crop ?? .full)
            recipe.crop = c.isFull ? nil : c
        }
        commit()
    }

    /// Turns the photo a quarter counterclockwise as seen (a flipped photo turns the other way underneath); the crop,
    /// perspective and aspect turn with it.
    private func rotateLeft() {
        rotate = PhotoEdit.normalized(rotate + (recipe.flipH ? 90 : -90))
        if let c = recipe.crop {
            recipe.crop = PhotoEditRect(x: c.y, y: 1 - c.x - c.w, w: c.h, h: c.w).clamped
        }
        let v = recipe.vertical, h = recipe.horizontal
        recipe.vertical = h
        recipe.horizontal = h == 0 && v == 0 ? 0 : -v
        if recipe.aspect != "original" { recipe.aspect = PhotoCropAspect.turned(recipe.aspect) }
        commit()
    }

    /// Mirrors the photo as seen: straighten and horizontal perspective change sign, the crop mirrors.
    private func flip() {
        recipe.flipH.toggle()
        if recipe.straighten != 0 { recipe.straighten = -recipe.straighten }
        if recipe.horizontal != 0 { recipe.horizontal = -recipe.horizontal }
        if let c = recipe.crop {
            recipe.crop = PhotoEditRect(x: 1 - c.x - c.w, y: c.y, w: c.w, h: c.h).clamped
        }
        commit()
    }

    private func resetGeometry() {
        recipe.flipH = false
        recipe.straighten = 0
        recipe.vertical = 0
        recipe.horizontal = 0
        recipe.crop = nil
        recipe.aspect = nil
        rotate = 0
        commit()
    }

    private func cropDialValue(_ d: PhotoCropDial) -> Double {
        switch d {
        case .straighten: return recipe.straighten
        case .vertical: return recipe.vertical * 100
        case .horizontal: return recipe.horizontal * 100
        }
    }

    private func setCropDial(_ d: PhotoCropDial, _ v: Double) {
        switch d {
        case .straighten: recipe.straighten = min(max(v, -45), 45)
        case .vertical: recipe.vertical = min(max(v / 100, -1), 1)
        case .horizontal: recipe.horizontal = min(max(v / 100, -1), 1)
        }
    }

    private var cropControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button(action: rotateLeft) {
                    Image(systemName: "rotate.left").frame(width: 44, height: 44)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Rotate Left")
                Button(action: flip) {
                    Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right").frame(width: 44, height: 44)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Flip Horizontal")
                Menu {
                    Picker("Aspect Ratio", selection: aspectBinding) {
                        ForEach(PhotoCropAspect.all, id: \.key) { a in
                            Text(a.title).tag(a.key)
                        }
                    }
                } label: {
                    Image(systemName: "aspectratio").frame(width: 44, height: 44)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Aspect Ratio")
                Spacer(minLength: 0)
                if geometryChanged {
                    Button("Reset", action: resetGeometry)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .glassEffect(.regular.interactive(), in: .capsule)
                }
            }
            .font(.body.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            HStack(spacing: 8) {
                ForEach(PhotoCropDial.allCases) { d in
                    let v = cropDialValue(d)
                    let selected = cropDial == d
                    Button {
                        cropDial = d
                    } label: {
                        VStack(spacing: 2) {
                            Text(d.title).font(.caption.weight(.semibold))
                            Text(d == .straighten ? "\(Int(v.rounded()))°" : "\(Int(v.rounded()))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(abs(v) >= 0.5 ? Color.yellow : Color.white.opacity(0.6))
                        }
                        .foregroundStyle(selected ? Color.white : Color.white.opacity(0.7))
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background {
                            if selected { Capsule().fill(Color.white.opacity(0.16)) }
                        }
                    }
                    .buttonStyle(.plain)
                    .simultaneousGesture(TapGesture(count: 2).onEnded {
                        setCropDial(d, 0)
                        commit()
                    })
                    .accessibilityLabel(d.title)
                    .accessibilityValue("\(Int(v.rounded()))")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            PhotoEditDial(value: Binding(get: { cropDialValue(cropDial) }, set: { setCropDial(cropDial, $0) }),
                          range: cropDial == .straighten ? -45...45 : -100...100,
                          step: cropDial == .straighten ? 1 : 2,
                          spacing: cropDial == .straighten ? 9 : 7,
                          onEditingChanged: { editing in
                              straightening = editing && cropDial == .straighten
                              if !editing { commit() }
                          },
                          accessibilityName: cropDial.title)
                .id(cropDial)
                .padding(.horizontal, 16)
        }
    }

    // MARK: Markup

    private func updateMarkup(_ change: (inout PhotoMarkup) -> Void) {
        var m = recipe.markup ?? PhotoMarkup()
        change(&m)
        recipe.markup = (m.drawing ?? "").isEmpty && m.texts.isEmpty ? nil : m
    }

    private func drawingChanged(_ base64: String?, size: CGSize, user: Bool) {
        updateMarkup { m in
            m.drawing = base64
            m.canvasW = Double(size.width)
            m.canvasH = Double(size.height)
        }
        if user {
            selectedText = nil
            commit()
        }
    }

    private func markupText(_ id: String) -> PhotoMarkupText? {
        recipe.markup?.texts.first { $0.id == id }
    }

    private func changeText(_ id: String, _ change: (inout PhotoMarkupText) -> Void) {
        updateMarkup { m in
            if let i = m.texts.firstIndex(where: { $0.id == id }) { change(&m.texts[i]) }
        }
    }

    private func addText() {
        let t = PhotoMarkupText(text: "", x: 0.5, y: 0.5, size: 0.06, color: "#FFFFFF")
        updateMarkup { $0.texts.append(t) }
        selectedText = t.id
        beginEditing(t.id)
    }

    private func beginEditing(_ id: String) {
        selectedText = id
        textTarget = id
        textDraft = markupText(id)?.text ?? ""
        editingText = true
    }

    private func finishEditing(save: Bool) {
        guard let id = textTarget else { return }
        textTarget = nil
        if save { changeText(id) { $0.text = textDraft } }
        if (markupText(id)?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updateMarkup { $0.texts.removeAll { $0.id == id } }
            if selectedText == id { selectedText = nil }
        }
        commit()
        canvasFocus += 1
    }

    private func moveText(_ id: String, _ p: CGPoint) {
        changeText(id) { t in
            t.x = Double(p.x)
            t.y = Double(p.y)
        }
        commit()
    }

    private func scaleText(_ id: String, _ factor: Double) {
        changeText(id) { t in t.size = min(max(t.size * factor, 0.015), 0.4) }
        commit()
    }

    private func deleteText(_ id: String) {
        updateMarkup { $0.texts.removeAll { $0.id == id } }
        selectedText = nil
        commit()
    }

    private var markupControls: some View {
        HStack(spacing: 10) {
            Button(action: addText) {
                Label("Add Text", systemImage: "textformat")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .frame(height: 44)
            }
            .glassEffect(.regular.interactive(), in: .capsule)
            Spacer(minLength: 0)
            if let id = selectedText, let t = markupText(id) {
                let c = PhotoEditRenderer.rgba(t.color)
                Menu {
                    ForEach(markupColors, id: \.hex) { color in
                        Button {
                            changeText(id) { $0.color = color.hex }
                            commit()
                        } label: {
                            if t.color.uppercased() == color.hex {
                                Label(color.name, systemImage: "checkmark")
                            } else {
                                Text(color.name)
                            }
                        }
                    }
                } label: {
                    Circle()
                        .fill(Color(.sRGB, red: Double(c.r), green: Double(c.g), blue: Double(c.b), opacity: 1))
                        .overlay { Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5) }
                        .frame(width: 24, height: 24)
                        .frame(width: 40, height: 44)
                }
                .accessibilityLabel("Text Color")
                Button { scaleText(id, 1 / 1.2) } label: {
                    Image(systemName: "textformat.size.smaller").frame(width: 36, height: 44)
                }
                .accessibilityLabel("Smaller Text")
                Button { scaleText(id, 1.2) } label: {
                    Image(systemName: "textformat.size.larger").frame(width: 36, height: 44)
                }
                .accessibilityLabel("Larger Text")
                Button { beginEditing(id) } label: {
                    Image(systemName: "pencil").frame(width: 36, height: 44)
                }
                .accessibilityLabel("Edit Text")
                Button(role: .destructive) { deleteText(id) } label: {
                    Image(systemName: "trash").frame(width: 36, height: 44)
                }
                .accessibilityLabel("Delete Text")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
    }

    // MARK: - Tabs

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(PhotoEditTab.allCases) { t in
                let selected = tab == t
                Button {
                    withAnimation(.snappy) { tab = t }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.symbol).font(.system(size: 18, weight: .medium))
                        Text(t.title).font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(selected ? Color.yellow : Color.white.opacity(0.85))
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background {
                        if selected { Capsule().fill(Color.white.opacity(0.14)) }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }
}
