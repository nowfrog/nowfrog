import SwiftUI
import Charts
import NowfrogCore

/// One object: photos, value (and where it comes from), the eBay check and weekly tracking, the details.
struct InventoryItemView: View {
    let itemID: UUID
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var checkingEbay = false
    @State private var confirmDelete = false
    @State private var viewing: Int?

    var body: some View {
        if let item = env.inventory.item(itemID) {
            content(item)
        } else {
            ContentUnavailableView("Object Deleted", systemImage: "shippingbox")
        }
    }

    @ViewBuilder private func content(_ item: PossessionItem) -> some View {
        let model = env.inventory
        let file = model.file
        let worth = model.worth(item)
        List {
            if !item.photos.isEmpty {
                Section {
                    TabView {
                        ForEach(Array(item.photos.enumerated()), id: \.offset) { i, p in
                            InventoryPhotoImage(name: p.shown, maxPixel: 1200, fit: p.cutout != nil)
                                .onTapGesture { viewing = i }
                                .contextMenu {
                                    if i > 0 {
                                        Button { model.run { try await $0.makeCover(item.id, photoAt: i) } } label: {
                                            Label("Show First", systemImage: "star")
                                        }
                                    }
                                    Button(role: .destructive) {
                                        let name = p.original
                                        Task { try? await model.removePhotos(item.id, [name]) }
                                    } label: {
                                        Label("Remove Photo", systemImage: "trash")
                                    }
                                }
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: item.photos.count > 1 ? .automatic : .never))
                    .frame(height: 280)
                    .listRowInsets(EdgeInsets())
                }
            }

            Section {
                // The name on the page itself, not only in the inline title, which cuts a long one.
                Text(item.name).font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Current Value").font(.subheadline).foregroundStyle(.secondary)
                    Text(worth.map { $0.amount.money($0.currency) } ?? "No price")
                        .font(.largeTitle.bold()).monospacedDigit()
                    Text(valueDetail(item, worth)).font(.footnote).foregroundStyle(.secondary)
                    if let t = item.ebayTracking, t.history.count >= 2 {
                        InventorySparkline(points: t.history).frame(height: 60).padding(.top, 4)
                    }
                }
                .padding(.vertical, 4)
                // Always there: when eBay or the Worker fails, the picker says why instead of the button going away.
                Button { checkingEbay = true } label: {
                    Label("Search eBay…", systemImage: "magnifyingglass")
                }
                .disabled(!model.snapshot.available)
                if let t = item.ebayTracking {
                    Toggle("Track eBay Price", isOn: Binding(get: { true }, set: { on in
                        if !on { model.run { try await $0.stopTracking(item.id) } }
                    }))
                    Toggle("Notify on Big Rises", isOn: Binding(get: { t.notifyRises }, set: { on in
                        model.run { try await $0.setNotifyRises(item.id, on) }
                    }))
                    .disabled(!file.notifyEbayRises)
                }
                Toggle("Count in Net Worth", isOn: Binding(get: { item.includeInNetWorth }, set: { on in
                    model.run { try await $0.setIncluded(item.id, on) }
                }))
            } footer: {
                if item.ebayTracking != nil {
                    Text("Re-priced every Monday from the median asking price of the matching eBay listings (not sold prices). A value you type stops it. A rise over 50% sends a notification without the amount. Search eBay again to change the listings it follows.")
                } else {
                    Text("Search eBay for \(item.ebayQuery.isEmpty ? "this object" : "“\(item.ebayQuery)”"), tick the listings that are this object and use their median as its value.")
                }
            }

            Section("Details") {
                let category = file.category(item.category)
                LabeledContent("Name") { Text(item.name).multilineTextAlignment(.trailing).textSelection(.enabled) }
                LabeledContent("Category") {
                    // An HStack, not a Label: a Label inside LabeledContent grew the row to twice its height
                    HStack(spacing: 6) {
                        Image(systemName: category.symbol ?? "shippingbox").foregroundStyle(.tint)
                        Text(category.name)
                    }
                }
                LabeledContent("Place", value: item.placeId.map { file.path(of: $0) }.flatMap { $0.isEmpty ? nil : $0 } ?? "None")
                if let b = item.brand { LabeledContent("Brand", value: b) }
                if let m = item.model { LabeledContent("Model", value: m) }
                if let s = item.serial {
                    LabeledContent("Serial Number") { Text(s).textSelection(.enabled) }
                }
                if let b = item.barcode {
                    LabeledContent("Barcode") { Text(b).monospacedDigit().textSelection(.enabled) }
                }
                if let c = item.condition { LabeledContent("Condition", value: c.label) }
            }

            Section("Purchase") {
                LabeledContent("Price", value: item.purchasePrice.map { $0.money(item.currency) } ?? "—")
                LabeledContent("Quantity", value: "\(item.quantity)")
                if item.quantity > 1, let total = item.totalPurchasePrice {
                    LabeledContent("Total", value: total.money(item.currency))
                }
                if let d = item.purchaseDate {
                    LabeledContent("Bought", value: d.start(in: model.calendar).formatted(date: .abbreviated, time: .omitted))
                }
                if let s = item.store { LabeledContent("From", value: s) }
            }

            if !item.notes.isEmpty {
                Section("Notes") { Text(item.notes).textSelection(.enabled) }
            }

            Section {
                Button("Delete Object", role: .destructive) { confirmDelete = true }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { editing = true }.disabled(!model.snapshot.available)
            }
        }
        .sheet(isPresented: $editing) { InventoryEditorView(itemID: item.id) }
        .sheet(isPresented: $checkingEbay) { InventoryEbayPickerView(target: .item(item.id)) }
        .fullScreenCover(item: Binding(get: { viewing.map { InventoryPhotoIndex(index: $0) } }, set: { viewing = $0?.index })) { v in
            InventoryPhotoViewer(itemID: item.id, start: v.index)
        }
        .confirmationDialog("Delete \(item.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                let id = item.id
                model.run { try await $0.deleteItem(id) }
                dismiss()
            }
        } message: {
            Text("Its photos are deleted too.")
        }
    }

    private func valueDetail(_ item: PossessionItem, _ worth: PossessionWorth?) -> String {
        guard let worth else { return "Add a purchase price or a current value to count it." }
        let source = sourceDetail(item, worth)
        // The value is per piece: say what one is worth when there are several.
        guard item.quantity > 1, let unit = env.inventory.unitWorth(item) else { return source }
        return "×\(item.quantity) at \(unit.amount.money(unit.currency)) each · " + source
    }

    private func sourceDetail(_ item: PossessionItem, _ worth: PossessionWorth) -> String {
        let day: (Date) -> String = { $0.formatted(date: .abbreviated, time: .omitted) }
        switch worth.basis {
        case .ebay:
            var parts = ["eBay · updated \(day(worth.at ?? Date()))"]
            if let e = item.currentValue?.ebay {
                parts.append("\(e.p25.money(e.currency))–\(e.p75.money(e.currency)) · \(e.count) listings")
            }
            if item.ebayTracking?.notEnoughListings == true {
                parts.append("not enough listings at the last check: value kept")
            }
            return parts.joined(separator: " · ")
        case .manual:
            return "Set by hand · \(day(worth.at ?? Date()))"
        case .purchase:
            return "Purchase price"
        case .depreciated:
            return "Purchase price less the category's depreciation"
        }
    }
}

struct InventoryPhotoIndex: Identifiable {
    let index: Int
    var id: Int { index }
}

/// The photos full screen, swiping between them (as taken, not the cut-out); the shown one can be removed.
struct InventoryPhotoViewer: View {
    let itemID: UUID
    let start: Int
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var confirmRemove = false

    private var photos: [PossessionPhoto] { env.inventory.item(itemID)?.photos ?? [] }

    var body: some View {
        NavigationStack {
            TabView(selection: $page) {
                ForEach(Array(photos.enumerated()), id: \.element.original) { i, p in
                    InventoryPhotoImage(name: p.original, maxPixel: 2400, fit: true)
                        .tag(i)
                }
            }
            .tabViewStyle(.page)
            .background(Color.black)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .bottomBar) {
                    Button(role: .destructive) { confirmRemove = true } label: {
                        Label("Remove Photo", systemImage: "trash")
                    }
                    .disabled(!photos.indices.contains(page) || !env.inventory.snapshot.available)
                }
            }
            .confirmationDialog("Remove this photo?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove Photo", role: .destructive) { remove() }
            } message: {
                Text("Its file is deleted from the phone.")
            }
        }
        .onAppear { page = start }
    }

    private func remove() {
        guard photos.indices.contains(page) else { return }
        let name = photos[page].original
        let last = photos.count == 1
        Task {
            do {
                try await env.inventory.removePhotos(itemID, [name])
                if last { dismiss() } else { page = min(page, photos.count - 1) }
            } catch {
                env.inventory.errorMessage = error.localizedDescription
            }
        }
    }
}

/// The weekly eBay medians.
struct InventorySparkline: View {
    let points: [PossessionValuePoint]

    var body: some View {
        Chart(points, id: \.at) { p in
            LineMark(x: .value("Day", p.at), y: .value("Value", NSDecimalNumber(decimal: p.value).doubleValue))
                .interpolationMethod(.monotone)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: .automatic(includesZero: false))
        .foregroundStyle(Color.blue)
        .accessibilityLabel("eBay value over time")
    }
}
