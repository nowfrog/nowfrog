import SwiftUI
import PhotosUI
import NowfrogCore

// MARK: Detail

struct WardrobeItemDetailView: View {
    let itemID: UUID
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var editor: WardrobeItemEditorTarget?
    @State private var lookEditor: WardrobeLookEditorTarget?
    @State private var confirmDelete = false
    @State private var showOriginal = false

    var body: some View {
        let model = env.wardrobe
        if let item = model.item(itemID) {
            content(item)
        } else {
            ContentUnavailableView("Item Removed", systemImage: "tshirt")
        }
    }

    private func content(_ item: WardrobeItem) -> some View {
        let model = env.wardrobe
        let usage = model.usage[item.id]
        let wears = model.wears(of: item)
        let looks = model.looks(with: item)
        return List {
            Section {
                MediaFrame(aspect: MediaAspect.square, cornerRadius: 16) {
                    WardrobeItemImage(item: item, maxPixel: 1200, inset: 20)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                if item.cutoutPhoto != nil && item.originalPhoto != nil {
                    Toggle("Background Removed", isOn: Binding(get: { item.usesCutout }, set: { model.setUsesCutout(item, $0) }))
                }
            }
            Section {
                HStack(spacing: 10) {
                    Button {
                        model.wear([item])
                    } label: {
                        Label("Wore Today", systemImage: "checkmark.circle.fill").frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        model.toggleFavorite(item)
                    } label: {
                        Image(systemName: item.favorite ? "heart.fill" : "heart").frame(minWidth: 36, minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .tint(.pink)
                    .accessibilityLabel(item.favorite ? "Remove from Favourites" : "Favourite")
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                Picker("Laundry", selection: Binding(get: { item.laundry }, set: { model.setLaundry([item], $0) })) {
                    ForEach(LaundryState.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if item.wearsBeforeWash > 1 {
                    LabeledContent("Wears since washing", value: "\(item.wearsSinceWash) of \(item.wearsBeforeWash)")
                }
            }
            Section("Worn") {
                LabeledContent("Days worn", value: "\(usage?.count ?? 0)")
                if let usage {
                    LabeledContent("Last worn", value: WardrobeModel.dayText(usage.lastWorn, model.calendar))
                }
                if let cpw = model.costPerWear(item) {
                    LabeledContent("Cost per wear", value: cpw.money(item.currency))
                }
            }
            Section("Details") {
                LabeledContent("Category", value: [item.category.title, item.subcategory].compactMap { $0 }.joined(separator: " · "))
                if !item.colors.isEmpty {
                    LabeledContent("Colour") {
                        HStack(spacing: 6) {
                            WardrobeColorDots(colors: item.colors)
                            Text(item.colors.joined(separator: ", ")).foregroundStyle(.secondary)
                        }
                    }
                }
                LabeledContent("Seasons", value: item.seasons.isEmpty ? "All year" : Season.allCases.filter { item.seasons.contains($0) }.map(\.title).joined(separator: ", "))
                if let brand = item.brand { LabeledContent("Brand", value: brand) }
                if let size = item.size { LabeledContent("Size", value: size) }
                if let price = item.price { LabeledContent("Price", value: price.money(item.currency)) }
                if let day = item.purchaseDate {
                    LabeledContent("Bought", value: day.start(in: model.calendar).formatted(date: .long, time: .omitted))
                }
                if let store = item.store { LabeledContent("From", value: store) }
                if !item.tags.isEmpty { LabeledContent("Tags", value: item.tags.map { "#\($0)" }.joined(separator: " ")) }
                if item.archived { LabeledContent("Status", value: "Archived") }
            }
            if !item.notes.isEmpty {
                Section("Notes") { Text(item.notes) }
            }
            Section("Looks") {
                if !looks.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(looks) { look in
                                NavigationLink(value: WardrobeRoute.look(look.id)) {
                                    WardrobeLookCard(look: look).frame(width: 130)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                Button {
                    lookEditor = WardrobeLookEditorTarget(startWith: [item.id])
                } label: {
                    Label("New Look with This Item", systemImage: "rectangle.3.group")
                }
            }
            if !wears.isEmpty {
                Section("History") {
                    ForEach(wears.prefix(60)) { w in
                        HStack {
                            Text(WardrobeModel.dayText(w.day, model.calendar))
                            Spacer()
                            Text(w.lookId != nil ? model.title(of: w) : "").foregroundStyle(.secondary).lineLimit(1)
                        }
                        .swipeActions {
                            Button(role: .destructive) { model.removeWear(w) } label: { Label("Remove", systemImage: "trash") }
                        }
                    }
                }
            }
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { editor = WardrobeItemEditorTarget(item: item) }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { model.setArchived(item, !item.archived) } label: {
                        Label(item.archived ? "Back to the Closet" : "Archive", systemImage: "archivebox")
                    }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
            }
        }
        .sheet(item: $editor) { WardrobeItemEditor(target: $0) }
        .sheet(item: $lookEditor) { WardrobeLookEditor(target: $0) }
        .confirmationDialog("Delete “\(item.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                model.delete(item)
                dismiss()
            }
        } message: {
            Text("Its file and photos move to Wardrobe/Items/.trash in Files.")
        }
    }
}

// MARK: Editor

struct WardrobeItemEditor: View {
    let target: WardrobeItemEditorTarget
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    @State private var draft = WardrobeItemDraft()
    @State private var prepared: PreparedWardrobePhoto?
    @State private var preview: UIImage?
    @State private var useCutout = true
    @State private var processing = false
    @State private var photoFailed = false
    @State private var priceText = ""
    @State private var hasPurchaseDate = false
    @State private var purchaseDate = Date()
    @State private var tagsText = ""
    @State private var showCamera = false
    @State private var pick: PhotosPickerItem?
    @State private var saving = false
    @State private var loaded = false

    private var isNew: Bool { target.item == nil }

    var body: some View {
        NavigationStack {
            Form {
                photoSection
                Section {
                    TextField(draft.subcategory ?? draft.category.title, text: $draft.name)
                    Picker("Category", selection: $draft.category) {
                        ForEach(categories) { Label($0.title, systemImage: $0.symbol).tag($0) }
                    }
                    TextField("Type, e.g. T-shirt, Sneakers", text: Binding(get: { draft.subcategory ?? "" }, set: { draft.subcategory = $0 }))
                }
                Section("Colour") {
                    WardrobeColorPicker(selection: $draft.colors)
                }
                Section("Seasons") {
                    SeasonToggles(selection: $draft.seasons)
                        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                    Text(draft.seasons.isEmpty ? "None chosen: worn all year." : "Shown when filtering by these seasons.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Details") {
                    TextField("Brand", text: Binding(get: { draft.brand ?? "" }, set: { draft.brand = $0 }))
                    TextField("Size", text: Binding(get: { draft.size ?? "" }, set: { draft.size = $0 }))
                    HStack {
                        TextField("Price", text: $priceText)
                            .keyboardType(.decimalPad)
                        TextField("EUR", text: $draft.currency)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .frame(width: 60)
                            .multilineTextAlignment(.trailing)
                    }
                    Toggle("Purchase Date", isOn: $hasPurchaseDate)
                    if hasPurchaseDate {
                        DatePicker("Bought", selection: $purchaseDate, displayedComponents: .date)
                    }
                    TextField("Bought from", text: Binding(get: { draft.store ?? "" }, set: { draft.store = $0 }))
                }
                Section {
                    Stepper(value: $draft.wearsBeforeWash, in: 1...30) {
                        LabeledContent("Wash after", value: draft.wearsBeforeWash == 1 ? "every wear" : "\(draft.wearsBeforeWash) wears")
                    }
                } header: {
                    Text("Laundry")
                } footer: {
                    Text("After this many wears it moves to To Wash by itself.")
                }
                Section("Notes") {
                    TextField("Tags, separated by commas", text: $tagsText)
                        .textInputAutocapitalization(.never)
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(2...6)
                }
            }
            .navigationTitle(isNew ? "New Item" : "Edit Item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Save") { save() }
                        .disabled(saving || processing)
                }
            }
            .fullScreenCover(isPresented: $showCamera) {
                ShopCameraPicker { data in use(data) }.ignoresSafeArea()
            }
            .onChange(of: pick) { _, item in
                guard let item else { return }
                pick = nil
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) { use(data) }
                }
            }
            .onAppear(perform: load)
            .interactiveDismissDisabled(processing || saving)
        }
    }

    private var categories: [WardrobeCategory] {
        WardrobeCategory.known.contains(draft.category) ? WardrobeCategory.known : WardrobeCategory.known + [draft.category]
    }

    @ViewBuilder private var photoSection: some View {
        Section {
            ZStack {
                Rectangle().fill(Color(.secondarySystemBackground))
                if processing {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Removing the background…").font(.footnote).foregroundStyle(.secondary)
                    }
                } else if let preview {
                    Image(uiImage: preview).resizable().scaledToFit().padding(useCutout ? 16 : 0)
                } else if let item = target.item, item.displayPhoto != nil {
                    WardrobeItemImage(item: item, maxPixel: 900, inset: 16)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "camera").font(.largeTitle).foregroundStyle(.tertiary)
                        Text("Lay it flat or hang it on a plain background.").font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding()
                }
            }
            .frame(height: 260)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            HStack(spacing: 10) {
                Button { showCamera = true } label: {
                    Label("Take Photo", systemImage: "camera.fill").frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                PhotosPicker(selection: $pick, matching: .images) {
                    Label("Choose", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
            }
            .disabled(processing)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            if let prepared, prepared.photo.cutout != nil {
                Toggle("Remove Background", isOn: $useCutout)
                    .onChange(of: useCutout) { _, _ in refreshPreview() }
            }
            if photoFailed {
                Text("That photo could not be read.").font(.footnote).foregroundStyle(.red)
            } else if let prepared, prepared.photo.cutout == nil {
                Text("No subject found: the photo is kept as taken.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let item = target.item {
            draft = WardrobeItemDraft(item)
            useCutout = item.usesCutout
            priceText = item.price.map { "\($0)" } ?? ""
            if let day = item.purchaseDate {
                hasPurchaseDate = true
                purchaseDate = day.start(in: env.wardrobe.calendar)
            }
            tagsText = item.tags.joined(separator: ", ")
        } else if let category = env.wardrobe.filter.category {
            draft.category = category
        }
        if target.camera && target.item == nil && UIImagePickerController.isSourceTypeAvailable(.camera) {
            showCamera = true
        }
    }

    private func use(_ data: Data) {
        processing = true
        photoFailed = false
        Task {
            let result = await WardrobeImaging.prepare(data)
            processing = false
            guard let result else {
                photoFailed = true
                return
            }
            prepared = result
            useCutout = result.photo.cutout != nil
            // The guessed colours fill in only what the user has not chosen.
            if draft.colors.isEmpty { draft.colors = result.colors }
            refreshPreview()
        }
    }

    private func refreshPreview() {
        guard let prepared else { return }
        let data = useCutout ? (prepared.photo.cutout ?? prepared.photo.original) : prepared.photo.original
        preview = UIImage(data: data)
    }

    private func save() {
        var d = draft
        let cleanedPrice = priceText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        if cleanedPrice.isEmpty {
            d.price = nil
        } else if let value = Decimal(string: cleanedPrice, locale: Locale(identifier: "en_US_POSIX")) {
            d.price = value
        } else {
            env.wardrobe.errorMessage = "The price isn't a number."
            return
        }
        d.purchaseDate = hasPurchaseDate ? EventDay(purchaseDate, in: env.wardrobe.calendar) : nil
        d.tags = tagsText.split(separator: ",").map { String($0) }
        let photo = prepared?.photo
        let cutout = useCutout
        saving = true
        let model = env.wardrobe
        Task {
            if let item = target.item {
                if await model.updateItem(item, d, newPhoto: photo, usesCutout: cutout) { dismiss() }
            } else if let created = await model.createItem(d, photo: photo, usesCutout: cutout) {
                model.show("Added “\(created.name)”")
                dismiss()
            }
            saving = false
        }
    }
}
