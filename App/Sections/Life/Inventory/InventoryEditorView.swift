import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import NowfrogCore

/// New or edit: photos (camera or library, background removed like the Wardrobe), what it is, where it is, the
/// purchase and its current value.
struct InventoryEditorView: View {
    let itemID: UUID?
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var draft = PossessionDraft()
    @State private var priceText = ""
    @State private var valueText = ""
    @State private var hasDate = false
    @State private var date = Date()
    @State private var photos: [PossessionPhotoData] = []
    @State private var previews: [UIImage] = []
    /// Photos already saved with the object that Remove Photo took out (by file name), deleted on Save.
    @State private var removedPhotos: Set<String> = []
    @State private var processing = 0
    @State private var saving = false
    @State private var loaded = false
    @State private var newPlace = false
    @State private var newCategory = false
    @State private var newName = ""

    private var isNew: Bool { itemID == nil }

    var body: some View {
        let file = env.inventory.file
        NavigationStack {
            Form {
                Section {
                    if !keptPhotos.isEmpty || !previews.isEmpty || processing > 0 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                // The photos already saved: each can be removed (its files go on Save).
                                ForEach(keptPhotos, id: \.original) { p in
                                    InventoryPhotoImage(name: p.shown, maxPixel: 288, fit: p.cutout != nil)
                                        .frame(width: 96, height: 96)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(alignment: .topTrailing) {
                                            Button {
                                                removedPhotos.insert(p.original)
                                            } label: {
                                                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                                    .foregroundStyle(.white, .black.opacity(0.6))
                                            }
                                            .buttonStyle(.plain)
                                            .padding(4)
                                            .accessibilityLabel("Remove Photo")
                                        }
                                        .contextMenu {
                                            Button(role: .destructive) { removedPhotos.insert(p.original) } label: {
                                                Label("Remove Photo", systemImage: "trash")
                                            }
                                        }
                                }
                                ForEach(Array(previews.enumerated()), id: \.offset) { i, img in
                                    Image(uiImage: img).resizable().scaledToFit()
                                        .frame(width: 96, height: 96)
                                        .background(Color(.tertiarySystemFill))
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(alignment: .topTrailing) {
                                            Button {
                                                photos.remove(at: i)
                                                previews.remove(at: i)
                                            } label: {
                                                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                                    .foregroundStyle(.white, .black.opacity(0.6))
                                            }
                                            .buttonStyle(.plain)
                                            .padding(4)
                                            .accessibilityLabel("Remove Photo")
                                        }
                                }
                                if processing > 0 {
                                    VStack(spacing: 6) {
                                        ProgressView()
                                        Text("Removing the background…").font(.caption2).foregroundStyle(.secondary)
                                    }
                                    .frame(width: 96, height: 96)
                                }
                            }
                        }
                    }
                    ShopPhotoButtons(hasPhotos: !previews.isEmpty || !keptPhotos.isEmpty) { datas in
                        add(datas)
                    }
                } header: {
                    Text("Photos")
                } footer: {
                    if !isNew {
                        Text(removedPhotos.isEmpty ? "New photos are added to the ones already there."
                             : "Removed photos are deleted when you save.")
                    }
                }

                Section {
                    TextField("Name", text: $draft.name)
                    Picker("Category", selection: categoryBinding) {
                        ForEach(file.categories) { c in Label(c.name, systemImage: c.symbol ?? "shippingbox").tag(c.id) }
                        Text("New Category…").tag(Self.newTag)
                    }
                    Picker("Place", selection: placeBinding) {
                        Text("None").tag(Self.noPlace)
                        ForEach(InventoryPlaceRow.rows(file)) { p in
                            Text(String(repeating: "   ", count: p.depth) + p.place.name).tag(p.place.id.uuidString)
                        }
                        Text("New Place…").tag(Self.newTag)
                    }
                    TextField("Brand", text: optional(\.brand))
                    TextField("Model", text: optional(\.model))
                    TextField("Serial Number", text: optional(\.serial))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    TextField("Barcode", text: optional(\.barcode))
                        .keyboardType(.numberPad)
                        .autocorrectionDisabled()
                    Picker("Condition", selection: $draft.condition) {
                        Text("—").tag(PossessionCondition?.none)
                        ForEach(PossessionCondition.allCases) { Text($0.label).tag(PossessionCondition?.some($0)) }
                    }
                }

                Section("Purchase") {
                    HStack {
                        TextField("Price", text: $priceText).keyboardType(.decimalPad)
                        TextField("EUR", text: $draft.currency)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .frame(width: 60)
                            .multilineTextAlignment(.trailing)
                    }
                    // Identical objects (four dining chairs) are one item; the price is per piece.
                    Stepper(value: $draft.quantity, in: PossessionItem.quantityRange) {
                        LabeledContent("Quantity", value: "\(draft.quantity)")
                    }
                    Toggle("Purchase Date", isOn: $hasDate)
                    if hasDate { DatePicker("Bought", selection: $date, displayedComponents: .date) }
                    TextField("Bought from", text: optional(\.store))
                }

                Section {
                    TextField("Current value (optional)", text: $valueText).keyboardType(.decimalPad)
                    Toggle("Count in Net Worth", isOn: $draft.includeInNetWorth)
                } header: {
                    Text("Value")
                } footer: {
                    Text(valueFooter)
                }

                Section("Notes") {
                    TextField("Notes", text: $draft.notes, axis: .vertical).lineLimit(2...6)
                }
            }
            .navigationTitle(isNew ? "New Object" : "Edit Object")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Save") { save() }
                        .disabled(saving || processing > 0 || draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .alert(newPlace ? "New Place" : "New Category", isPresented: Binding(get: { newPlace || newCategory }, set: { if !$0 { newPlace = false; newCategory = false } })) {
                TextField(newPlace ? "Living room, Cabinet 2 — top shelf…" : "Name", text: $newName)
                Button("Cancel", role: .cancel) { newName = "" }
                Button("Add") { addNew() }
            }
            .onAppear(perform: load)
            .interactiveDismissDisabled(processing > 0 || saving)
        }
    }

    static let newTag = "__new__"
    static let noPlace = "__none__"

    private var existing: PossessionItem? { itemID.flatMap { env.inventory.item($0) } }

    /// The saved photos still in the editor (not removed).
    private var keptPhotos: [PossessionPhoto] { (existing?.photos ?? []).filter { !removedPhotos.contains($0.original) } }

    private var valueFooter: String {
        let each = draft.quantity > 1 ? " Prices and values are per piece: the object counts \(draft.quantity) times." : ""
        if let v = existing?.currentValue, v.source == .ebay, PhysicalBooks.parsePrice(valueText) == v.amount {
            return "From eBay, re-priced weekly. Typing another value stops the eBay tracking." + each
        }
        return "Leave it empty to count the purchase price. A value you type wins until you accept an eBay value." + each
    }

    private var categoryBinding: Binding<String> {
        Binding(get: { draft.category }, set: { v in
            if v == Self.newTag { newName = ""; newCategory = true } else { draft.category = v }
        })
    }

    private var placeBinding: Binding<String> {
        Binding(get: { draft.placeId?.uuidString ?? Self.noPlace }, set: { v in
            if v == Self.newTag { newName = ""; newPlace = true } else { draft.placeId = UUID(uuidString: v) }
        })
    }

    private func optional(_ key: WritableKeyPath<PossessionDraft, String?>) -> Binding<String> {
        Binding(get: { draft[keyPath: key] ?? "" }, set: { draft[keyPath: key] = $0.isEmpty ? nil : $0 })
    }

    private func addNew() {
        let name = newName
        newName = ""
        let place = newPlace
        Task {
            if place {
                if let p = await env.inventory.addPlace(name, parent: nil) { draft.placeId = p.id }
            } else {
                if let c = await env.inventory.addCategory(name, symbol: nil) { draft.category = c.id }
            }
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let item = existing else {
            if let c = env.inventory.filter.category, c != PossessionEntry.booksCategoryID { draft.category = c }
            draft.placeId = env.inventory.filter.place
            return
        }
        draft = PossessionDraft(item)
        priceText = item.purchasePrice.map { "\($0)" } ?? ""
        valueText = item.currentValue.map { "\($0.amount)" } ?? ""
        if let d = item.purchaseDate {
            hasDate = true
            date = d.start(in: env.inventory.calendar)
        }
    }

    private func add(_ datas: [Data]) {
        processing += datas.count
        for data in datas {
            Task {
                let prepared = await InventoryImaging.prepare(data)
                processing -= 1
                guard let prepared else { return }
                photos.append(prepared)
                if let img = UIImage(data: prepared.cutout ?? prepared.original) { previews.append(img) }
            }
        }
    }

    private func save() {
        saving = true
        var d = draft
        d.purchasePrice = PhysicalBooks.parsePrice(priceText)
        d.manualValue = PhysicalBooks.parsePrice(valueText)
        d.purchaseDate = hasDate ? EventDay(date, in: env.inventory.calendar) : nil
        if d.currency.trimmingCharacters(in: .whitespaces).isEmpty { d.currency = "EUR" }
        let newPhotos = photos
        let removed = Array(removedPhotos)
        Task {
            if let id = itemID {
                do {
                    try await env.inventory.store.updateItem(id, d)
                    if !removed.isEmpty { try await env.inventory.removePhotos(id, removed) }
                    if !newPhotos.isEmpty { await env.inventory.addPhotos(id, newPhotos) }
                    dismiss()
                } catch {
                    env.inventory.errorMessage = error.localizedDescription
                    saving = false
                }
            } else if await env.inventory.create(d, photos: newPhotos) != nil {
                dismiss()
            } else {
                saving = false
            }
        }
    }
}

/// Photo work for the Inventory, off the main thread, with the Wardrobe's tools: a downscaled JPEG as taken and the
/// subject lifted out (Vision) as a PNG when one is found.
enum InventoryImaging {
    nonisolated static func prepare(_ data: Data) async -> PossessionPhotoData? {
        await Task.detached(priority: .userInitiated) { process(data) }.value
    }

    nonisolated static func process(_ data: Data) -> PossessionPhotoData? {
        guard let cg = WardrobeImaging.downsample(data, maxPixel: WardrobeImaging.originalMaxPixel) else { return nil }
        return process(cg)
    }

    /// A photo Claude sent (already checked by `StagedImage.check`): decoded only through ImageIO's thumbnailer,
    /// which refuses anything above about 100 MP, then the same as a photo picked by hand.
    nonisolated static func processUntrusted(_ data: Data) -> PossessionPhotoData? {
        guard let cg = StagedImage.downsampled(data, maxPixel: WardrobeImaging.originalMaxPixel) else { return nil }
        return process(cg)
    }

    nonisolated static func process(_ cg: CGImage) -> PossessionPhotoData? {
        guard let jpeg = WardrobeImaging.encode(cg, type: .jpeg, quality: 0.85) else { return nil }
        var cutout: Data?
        if let lifted = WardrobeImaging.liftSubject(cg) {
            cutout = WardrobeImaging.encode(WardrobeImaging.scaled(lifted, maxPixel: WardrobeImaging.cutoutMaxPixel), type: .png, quality: 1)
        }
        return PossessionPhotoData(original: jpeg, cutout: cutout)
    }
}

/// New Object's photo pipeline for the photos Claude sends (`inventory.item_create` / `inventory.item_photo`): the
/// same downscale and on-device subject lifting as a photo picked by hand. Nothing leaves the phone.
struct InventoryCommandPhotos: PossessionPhotoPreparing {
    func prepare(_ data: Data) async -> PossessionPhotoData? {
        await Task.detached(priority: .userInitiated) { InventoryImaging.processUntrusted(data) }.value
    }
}
