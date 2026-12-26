import SwiftUI
import NowfrogCore

/// The item sheet: photos, where it is, listings with prices and links, move, correct, sell, throw away, restore.
struct ShopItemView: View {
    @State private var itemId: Int
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var selectedPhoto: Int?
    @State private var fields = ShopItemFields()
    @State private var feedback: String?
    @State private var showSold = false
    @State private var confirmDiscard = false
    @State private var confirmDelete = false
    @State private var priceFor: ShopListing?
    @State private var priceText = ""
    @State private var showLink = false
    @State private var linkText = ""
    @State private var loading = false

    init(itemId: Int) {
        _itemId = State(initialValue: itemId)
    }

    var body: some View {
        let model = env.shop
        let catalog = model.catalog
        Group {
            if let item = catalog.item(itemId) {
                content(item, catalog: catalog)
            } else if loading {
                ProgressView()
            } else {
                ContentUnavailableView("Item not found", systemImage: "shippingbox",
                                       description: Text("It may have been deleted, or it isn't in the offline copy yet."))
            }
        }
        .navigationTitle(catalog.item(itemId) == nil ? "Item" : catalog.displayName(of: itemId))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: itemId) {
            // Fill the fields from the offline copy now: waiting for the server left Name blank on a slow network.
            let before = catalog.item(itemId)
            if let before { fields = ShopItemFields(before) } else { loading = true }
            await model.refreshItem(itemId)
            loading = false
            if let now = env.shop.catalog.item(itemId) { fields = fields.refilled(from: before, to: now) }
        }
        .onChange(of: catalog.item(itemId) == nil) { _, missing in
            // A local id becomes the server's once the item is sent.
            guard missing, itemId < 0 else { return }
            Task { itemId = await model.currentId(itemId) }
        }
        .sheet(isPresented: $showSold) {
            if let item = catalog.item(itemId) {
                ShopSoldSheet(item: item, listings: catalog.listings(of: item.id)) { amount, listing in
                    model.perform(.sold(itemId: item.id, amount: amount, listingId: listing))
                    model.requestedTab = .trash
                    dismiss()
                }
            }
        }
        .alert("Asking price", isPresented: Binding(get: { priceFor != nil }, set: { if !$0 { priceFor = nil } })) {
            TextField("€", text: $priceText).keyboardType(.decimalPad)
            Button("Save") { savePrice() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The new asking price of this \(priceFor.map { ShopPlatform(raw: $0.platform).label } ?? "") listing, in euros.")
        }
        .alert("Attach a listing", isPresented: $showLink) {
            TextField("https://www.vinted.it/items/…", text: $linkText)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
            Button("Attach") { attachLink() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Paste the link of the Vinted, Wallapop or eBay listing.")
        }
    }

    // MARK: Content

    @ViewBuilder
    private func content(_ item: ShopItem, catalog: ShopCatalog) -> some View {
        let photos = catalog.photos(of: item.id)
        let listings = catalog.listings(of: item.id)
        let names = catalog.names(of: item.id)
        List {
            // The name first: under a full-width photo it was below the fold, and the inline title cuts long names.
            Section {
                Text(names.first ?? "Untitled item").font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if names.count > 1 {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Also listed as").font(.caption).foregroundStyle(.secondary)
                        ForEach(names.dropFirst(), id: \.self) { name in
                            Text(name).font(.subheadline).textSelection(.enabled)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if let c = catalog.container(item.containerId) {
                            ShopPill(text: "in \(c.number)", systemImage: "shippingbox")
                        } else {
                            ShopPill(text: "No container", systemImage: "shippingbox", tint: .secondary)
                        }
                        ShopPill(text: item.status.label, systemImage: "tag", tint: item.status.tint)
                        if item.lots > 1 { ShopPill(text: "\(item.lots) lots", systemImage: "square.stack.3d.up", tint: .purple) }
                        if item.isLego { ShopPill(text: "LEGO", systemImage: "cube", tint: .orange) }
                        if item.id < 0 { ShopPill(text: "Not sent yet", systemImage: "icloud.and.arrow.up", tint: .orange) }
                    }
                }
                if let c = catalog.container(item.containerId), let name = c.name, !name.isEmpty {
                    Text(name).font(.subheadline).foregroundStyle(.secondary)
                }
                if let created = item.createdAt {
                    LabeledContent("Added", value: ShopFormat.day(created))
                }
            }

            Section {
                photoBlock(photos, item: item)
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))

            listingSection(item, listings: listings, catalog: catalog)
            moveSection(item, catalog: catalog)
            correctSection(item)
            disposalSection(item, catalog: catalog)

            if let feedback {
                Section { Text(feedback).foregroundStyle(.secondary) }
            }
        }
        .refreshable {
            await env.shop.sync()
            await env.shop.refreshItem(itemId)
        }
        .confirmationDialog("Throw “\(names.first ?? "this item")” away?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Throw Away", role: .destructive) {
                env.shop.perform(.discard(itemId: item.id))
                env.shop.requestedTab = .trash
                dismiss()
            }
        } message: {
            Text("It goes to the trash without recording a sale.")
        }
        .confirmationDialog("Delete “\(names.first ?? "this item")” forever?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Forever", role: .destructive) {
                env.shop.perform(.delete(itemId: item.id))
                dismiss()
            }
        } message: {
            Text("Its photos and position go too. This can't be undone.")
        }
    }

    @ViewBuilder
    private func photoBlock(_ photos: [ShopPhoto], item: ShopItem) -> some View {
        VStack(spacing: 10) {
            if photos.isEmpty {
                Text("No photo of this item.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                let current = photos.first { $0.id == selectedPhoto } ?? photos[0]
                ShopPhotoView(photo: current, cornerRadius: 16)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                if photos.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(photos) { p in
                                Button {
                                    selectedPhoto = p.id
                                } label: {
                                    ShopPhotoView(photo: p, cornerRadius: 8)
                                        .frame(width: 56, height: 56)
                                        .overlay {
                                            if p.id == current.id {
                                                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Photo")
                            }
                        }
                    }
                }
            }
            ShopPhotoButtons(hasPhotos: !photos.isEmpty) { images in
                env.shop.addPhotos(images, to: item.id)
            }
        }
    }

    @ViewBuilder
    private func listingSection(_ item: ShopItem, listings: [ShopListing], catalog: ShopCatalog) -> some View {
        Section {
            ForEach(listings) { l in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(l.platformKind.label).font(.headline)
                        // The catalog's reading: a sold item's listing stays `attivo` on the server until Delete Forever.
                        Text(catalog.stateLabel(of: l)).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(ShopFormat.money(l.price, l.currency)).font(.headline.monospacedDigit())
                    }
                    if let title = l.title, title != item.title {
                        Text(title).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if let final = l.finalPrice {
                        Text("Sold for \(final.money(l.currency ?? "EUR"))").font(.subheadline).foregroundStyle(.green)
                    }
                    HStack(spacing: 10) {
                        if let url = l.openURL {
                            Button("Open") { openURL(url) }.buttonStyle(.bordered)
                        }
                        Button("Change Price") {
                            priceText = l.price.map(ShopMoney.plain) ?? ""
                            priceFor = l
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .opacity(l.openURL == nil ? 0.75 : 1)
            }
            if let own = item.finalPrice {
                LabeledContent("Received", value: own.money("EUR"))
            }
            Button {
                linkText = ""
                showLink = true
            } label: {
                Label("Attach a Listing Link", systemImage: "link.badge.plus")
            }
        } header: {
            Text(listings.isEmpty ? "No listings" : "Listings")
        }
    }

    @ViewBuilder
    private func moveSection(_ item: ShopItem, catalog: ShopCatalog) -> some View {
        Section("Move") {
            ShopContainerPicker(title: "Container", catalog: catalog, selection: $fields.containerId)
            Button("Move Here") {
                env.shop.perform(.move(itemId: item.id, containerId: fields.containerId))
                feedback = "Moved."
            }
            .disabled(fields.containerId == item.containerId)
        }
    }

    @ViewBuilder
    private func correctSection(_ item: ShopItem) -> some View {
        Section("Correct") {
            TextField("Name", text: $fields.title, axis: .vertical)   // a long eBay-style name wraps, it is not cut
            Button("Save Name") {
                env.shop.perform(.rename(itemId: item.id, title: fields.title.trimmingCharacters(in: .whitespacesAndNewlines)))
                feedback = "Saved."
            }
            .disabled(fields.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || fields.title == item.title)
            TextField("Note", text: $fields.note, axis: .vertical)
                .lineLimit(1...5)
            Button("Save Note") {
                let note = fields.note.trimmingCharacters(in: .whitespacesAndNewlines)
                env.shop.perform(.setNote(itemId: item.id, note: note.isEmpty ? nil : note))
                feedback = "Saved."
            }
            .disabled(fields.note == (item.note ?? ""))
        }
    }

    @ViewBuilder
    private func disposalSection(_ item: ShopItem, catalog: ShopCatalog) -> some View {
        if item.isTrashed {
            Section("In the trash") {
                if item.isSold {
                    Text("Marked sold on \(ShopFormat.day(item.trashedAt))")
                    if let amount = ShopActivity.saleAmount(item, in: catalog.snapshot) {
                        LabeledContent("Received", value: amount.money("EUR"))
                    }
                } else {
                    Text("Thrown away on \(ShopFormat.day(item.trashedAt))")
                }
                Button("Put Back on Sale") {
                    env.shop.perform(.restore(itemId: item.id))
                    feedback = "Restored."
                }
                Button("Delete Forever", role: .destructive) { confirmDelete = true }
            }
        } else {
            Section("Get rid of it") {
                Button {
                    showSold = true
                } label: {
                    Label("Mark Sold", systemImage: "checkmark.seal")
                }
                Button(role: .destructive) {
                    confirmDiscard = true
                } label: {
                    Label("Throw Away", systemImage: "trash")
                }
            }
        }
    }

    // MARK: Actions

    private func savePrice() {
        guard let listing = priceFor else { return }
        let trimmed = priceText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            env.shop.perform(.price(listingId: listing.id, price: nil))
        } else if let value = ShopMoney.parse(trimmed) {
            env.shop.perform(.price(listingId: listing.id, price: value))
        } else {
            env.shop.errorMessage = "“\(trimmed)” isn't a price."
        }
        priceFor = nil
    }

    private func attachLink() {
        let url = linkText
        let id = itemId
        Task {
            do {
                try await env.shop.attachLink(url, to: id)
                feedback = "Listing attached."
            } catch {
                env.shop.errorMessage = ShopModel.describe(error)
            }
        }
    }
}

/// "Mark sold": the amount received (prefilled with the asking price when there's one listing) and, with several
/// listings, which one sold. Without a listing the amount is kept on the item (server update).
struct ShopSoldSheet: View {
    let item: ShopItem
    let listings: [ShopListing]
    let onSold: (Decimal?, Int?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var amountText = ""
    @State private var listingId: Int?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Amount received (€)", text: $amountText)
                        .keyboardType(.decimalPad)
                        .onSubmit(confirm)
                } footer: {
                    if !amountText.isEmpty && amount == nil {
                        Text("That isn't an amount.").foregroundStyle(.red)
                    } else if listings.isEmpty {
                        Text("This item has no listing: the amount is kept on the item itself.")
                    } else {
                        Text("What you actually received, not the asking price. Leave it empty if you don't know.")
                    }
                }
                if listings.count > 1 {
                    Section("Which listing sold?") {
                        Picker("Listing", selection: $listingId) {
                            Text("Choose…").tag(Int?.none)
                            ForEach(listings) { l in
                                Text("\(l.platformKind.label) · \(ShopFormat.money(l.price, l.currency))").tag(Int?.some(l.id))
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                }
            }
            .navigationTitle("Mark Sold")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Never Mind") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sold", action: confirm).disabled(!canConfirm)
                }
            }
            .onAppear {
                if listings.count == 1, let price = listings[0].price { amountText = ShopMoney.plain(price) }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var amount: Decimal? { ShopMoney.parse(amountText) }

    private var canConfirm: Bool {
        if !amountText.trimmingCharacters(in: .whitespaces).isEmpty && amount == nil { return false }
        if listings.count > 1 && amount != nil && listingId == nil { return false }
        return true
    }

    private func confirm() {
        guard canConfirm else { return }
        let a = amountText.trimmingCharacters(in: .whitespaces).isEmpty ? nil : amount
        onSold(a, listings.count > 1 ? listingId : nil)
        dismiss()
    }
}
