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
                Button {
                    model.toggleFavorite(item)
                } label: {
                    Label(item.favorite ? "Favourite" : "Add to Favourites", systemImage: item.favorite ? "heart.fill" : "heart")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
                .tint(.pink)
                .accessibilityLabel(item.favorite ? "Remove from Favourites" : "Favourite")
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            Section("Details") {
                // the type is the title already
                LabeledContent("Category", value: item.category.title)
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
                LabeledContent("Quantity", value: "\(item.quantity)")
                if item.quantity > 1, let total = item.totalPrice {
                    LabeledContent("Total", value: total.money(item.currency))
                }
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
        }
        .navigationTitle(item.displayTitle)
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
        .confirmationDialog("Delete “\(item.displayTitle)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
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
    /// "Other…" picked: the type is typed in (and offered next time, because the item keeps it).
    @State private var customType = false
    @State private var customText = ""

    private static let noTypeTag = "\u{0}none"
    private static let otherTypeTag = "\u{0}other"

    private var isNew: Bool { target.item == nil }

    var body: some View {
        NavigationStack {
            Form {
                photoSection
                Section {
                    // No name: the item is called by its type, picked from the category's list.
                    Picker("Category", selection: categorySelection) {
                        ForEach(categories) { Label($0.title, systemImage: $0.symbol).tag($0) }
                    }
                    Picker("Type", selection: typeSelection) {
                        if !customType && (draft.subcategory?.trimmingCharacters(in: .whitespaces).isEmpty ?? true) {
                            Text("None").tag(Self.noTypeTag)
                        }
                        ForEach(typeOptions, id: \.self) { Text($0).tag($0) }
                        Text("Other…").tag(Self.otherTypeTag)
                    }
                    if customType {
                        TextField("Type", text: $customText)
                            .textInputAutocapitalization(.sentences)
                            .onChange(of: customText) { _, text in draft.subcategory = text }
                    }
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
                    // Identical pieces (five white T-shirts) are one item; the price is per piece.
                    Stepper(value: $draft.quantity, in: WardrobeItem.quantityRange) {
                        LabeledContent("Quantity", value: "\(draft.quantity)")
                    }
                    Toggle("Purchase Date", isOn: $hasPurchaseDate)
                    if hasPurchaseDate {
                        DatePicker("Bought", selection: $purchaseDate, displayedComponents: .date)
                    }
                    TextField("Bought from", text: Binding(get: { draft.store ?? "" }, set: { draft.store = $0 }))
                }
                Section("Notes") {
                    TextField("Tags, separated by commas", text: $tagsText)
                        .textInputAutocapitalization(.never)
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(2...6)
                }
            }
            // the photo sits just under the bar instead of below the Form's tall first-section gap
            .contentMargins(.top, 8, for: .scrollContent)
            // the price's number pad has no return key: dragging the form or Done puts it away
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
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

    /// Another category starts from that category's usual type.
    private var categorySelection: Binding<WardrobeCategory> {
        Binding(get: { draft.category }, set: { category in
            guard category != draft.category else { return }
            draft.category = category
            customType = false
            customText = ""
            draft.subcategory = WardrobeTypes.defaultType(for: category, items: otherItems)
        })
    }

    private var typeSelection: Binding<String> {
        Binding(get: {
            if customType { return Self.otherTypeTag }
            guard let current = draft.subcategory, !current.trimmingCharacters(in: .whitespaces).isEmpty else { return Self.noTypeTag }
            return typeOptions.first { $0.caseInsensitiveCompare(current.trimmingCharacters(in: .whitespaces)) == .orderedSame } ?? current
        }, set: { tag in
            switch tag {
            case Self.otherTypeTag:
                customType = true
                customText = ""
                draft.subcategory = nil
            case Self.noTypeTag:
                customType = false
                draft.subcategory = nil
            default:
                customType = false
                draft.subcategory = tag
            }
        })
    }

    /// The category's types plus the custom ones in use, and this item's own when it is neither.
    private var typeOptions: [String] {
        var options = WardrobeTypes.options(for: draft.category, items: otherItems)
        if !customType, let current = draft.subcategory?.trimmingCharacters(in: .whitespaces), !current.isEmpty,
           !options.contains(where: { $0.caseInsensitiveCompare(current) == .orderedSame }) {
            options.append(current)
        }
        return options
    }

    /// Every item but the one edited (the defaults and custom types come from them).
    private var otherItems: [WardrobeItem] {
        env.wardrobe.snapshot.items.filter { $0.id != target.item?.id }
    }

    private var categories: [WardrobeCategory] {
        WardrobeCategory.known.contains(draft.category) ? WardrobeCategory.known : WardrobeCategory.known + [draft.category]
    }

    @ViewBuilder private var photoSection: some View {
        Section {
            ZStack {
                // The grouped-cell colour: secondarySystemBackground is the sheet's own grey, so the photo area
                // didn't show as an area at all.
                Rectangle().fill(Color(.secondarySystemGroupedBackground))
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
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            // Clear rows: the separator between them drew a stray line above the buttons.
            .listRowSeparator(.hidden)
            HStack(spacing: 10) {
                Button { showCamera = true } label: {
                    // Icon and text spelled out in white: as a Label the camera icon took the button's own tint
                    // and vanished into it, leaving the text off-centre.
                    HStack(spacing: 6) {
                        Image(systemName: "camera.fill")
                        Text("Take Photo")
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                PhotosPicker(selection: $pick, matching: .images) {
                    HStack(spacing: 6) {
                        Image(systemName: "photo.on.rectangle")
                        Text("Choose")
                    }
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
            }
            .disabled(processing)
            .listRowBackground(Color.clear)
            // a gap between the photo and the buttons (with zero insets they touched)
            .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 0))
            .listRowSeparator(.hidden)
        }
        // Its own section: as a row under the clear button row it got a gap-less top and only its bottom corners rounded
        Section {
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
        } else {
            if let category = env.wardrobe.filter.category { draft.category = category }
            draft.subcategory = WardrobeTypes.defaultType(for: draft.category, items: otherItems)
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
        if customType { d.subcategory = customText }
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
                model.show("Added “\(created.displayTitle)”")
                dismiss()
            }
            saving = false
        }
    }
}
