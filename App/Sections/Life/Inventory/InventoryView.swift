import SwiftUI
import NowfrogCore

enum InventoryRoute: Hashable {
    case item(UUID)
    case places
    case categories
    case settings
}

/// Life › Inventory: every physical object with its value, grouped by category or place; physical books from Books and
/// the Wardrobe (one row) are shown read-only and open their own section.
struct InventoryView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var query = ""
    @State private var showNew = false
    @State private var pushed: InventoryRoute?
    @AppStorage("inventory.grid") private var grid = false

    var body: some View {
        @Bindable var model = env.inventory
        let all = model.entries
        let filter = currentFilter
        let shown = PossessionQuery.filter(all, filter, in: model.file)
        let groups = PossessionQuery.groups(shown, by: filter.grouping, in: model.file)
        List {
            PageSearchSection(grouped: true)
            if !model.snapshot.available {
                Section {
                    Label("The Inventory can't be read while the phone is locked. Unlock it to see and change your objects.",
                          systemImage: "lock.fill")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                InventoryTotalHeader(entries: shown, wardrobe: showsWardrobe ? model.wardrobeTotals : nil)
            }
            if showsWardrobe, model.activeWardrobeCount > 0 {
                Section {
                    NavigationLink(value: ShellRoute.section(.wardrobe)) {
                        InventoryWardrobeRow(count: model.activeWardrobeCount, totals: model.wardrobeTotals)
                    }
                }
            }
            InventoryFilterChips(filter: $model.filter)
            if all.isEmpty && model.snapshot.available {
                Section {
                    Button { showNew = true } label: { Label("Add Your First Object", systemImage: "plus.circle.fill") }
                } footer: {
                    Text("Photos, the purchase price and where it is. Physical books from Books show up here by themselves.")
                }
            } else if shown.isEmpty {
                Section {
                    ContentUnavailableView.search(text: query)
                }
            }
            ForEach(groups) { g in
                Section {
                    if grid {
                        InventoryGrid(entries: g.entries)
                            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                    } else {
                        ForEach(g.entries) { e in InventoryEntryLink(entry: e) }
                    }
                } header: {
                    InventoryGroupHeader(group: g)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Inventory")
        .sectionSearchable($query, prompt: "Name, brand, place, notes")
        .toolbar { toolbar }
        .sheet(isPresented: $showNew) { InventoryEditorView(itemID: nil) }
        .sheet(item: $model.listSheet) { sheet in
            switch sheet {
            case .ebay(let target): InventoryEbayPickerView(target: target)
            case .bookPrice(let id): InventoryBookPriceView(bookId: id)
            }
        }
        .navigationDestination(for: InventoryRoute.self) { InventoryDestination(route: $0) }
        .navigationDestination(item: $pushed) { InventoryDestination(route: $0) }
        .alert("Inventory", isPresented: $model.hasError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .task {
            env.inventory.start()
            await env.inventory.becameActive()
        }
        .onChange(of: model.pendingOpen, initial: true) { _, id in
            guard let id else { return }
            model.pendingOpen = nil
            pushed = .item(id)
        }
    }

    private var currentFilter: PossessionFilter {
        var f = env.inventory.filter
        f.search = query
        return f
    }

    /// The Wardrobe row and its total belong to the unfiltered view only (it has no place or Inventory category).
    private var showsWardrobe: Bool {
        let f = env.inventory.filter
        return f.category == nil && f.place == nil && !f.unplaced && query.isEmpty
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Sort", selection: Binding(get: { env.inventory.filter.sort }, set: { env.inventory.filter.sort = $0 })) {
                    ForEach(PossessionSort.allCases) { Text($0.label).tag($0) }
                }
                Picker("Group", selection: Binding(get: { env.inventory.filter.grouping }, set: { env.inventory.filter.grouping = $0 })) {
                    ForEach(PossessionGrouping.allCases) { Text("By \($0.label)").tag($0) }
                }
                Toggle(isOn: $grid) { Label("Grid", systemImage: "square.grid.2x2") }
                Divider()
                Button { pushed = .places } label: { Label("Places", systemImage: "mappin.and.ellipse") }
                Button { pushed = .categories } label: { Label("Categories", systemImage: "square.grid.3x2") }
                Button { pushed = .settings } label: { Label("Inventory Settings", systemImage: "gearshape") }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("More")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { showNew = true } label: { Image(systemName: "plus") }
                .accessibilityLabel("New Object")
                .disabled(!env.inventory.snapshot.available)
        }
    }
}

/// Category and place filters as two menus in a row.
private struct InventoryFilterChips: View {
    @Binding var filter: PossessionFilter
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let file = env.inventory.file
        Section {
            HStack(spacing: 10) {
                Menu {
                    Button("All Categories") { filter.category = nil }
                    Divider()
                    ForEach(file.categories) { c in
                        Button { filter.category = c.id } label: { Label(c.name, systemImage: c.symbol ?? "shippingbox") }
                    }
                    Button { filter.category = PossessionEntry.booksCategoryID } label: { Label("Books", systemImage: "books.vertical") }
                } label: {
                    chip(categoryTitle(file), active: filter.category != nil, symbol: "square.grid.2x2")
                }
                Menu {
                    Button("Anywhere") { filter.place = nil; filter.unplaced = false }
                    Button("No Place") { filter.place = nil; filter.unplaced = true }
                    Divider()
                    ForEach(InventoryPlaceRow.rows(file)) { p in
                        Button(String(repeating: "   ", count: p.depth) + p.place.name) {
                            filter.place = p.place.id
                            filter.unplaced = false
                        }
                    }
                } label: {
                    chip(placeTitle(file), active: filter.place != nil || filter.unplaced, symbol: "mappin.and.ellipse")
                }
                Spacer(minLength: 0)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        }
    }

    private func categoryTitle(_ f: PossessionFile) -> String {
        guard let c = filter.category else { return "All Categories" }
        return c == PossessionEntry.booksCategoryID ? "Books" : f.category(c).name
    }

    private func placeTitle(_ f: PossessionFile) -> String {
        if filter.unplaced { return "No Place" }
        guard let p = filter.place, f.place(p) != nil else { return "Anywhere" }
        return f.path(of: p)
    }

    private func chip(_ title: String, active: Bool, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(active ? .semibold : .regular))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(active ? Color.accentColor.opacity(0.18) : Color(.secondarySystemGroupedBackground), in: Capsule())
    }
}

/// The total of what is shown, in euros (Finance's daily rates), and what was left out.
private struct InventoryTotalHeader: View {
    let entries: [PossessionEntry]
    let wardrobe: PossessionTotals?
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        var totals = PossessionTotals()
        for e in entries { totals.add(e.worth, pieces: e.pieces) }
        let all = wardrobe.map { totals + $0 } ?? totals
        let (eur, missing) = env.inventory.eur(all)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Total Value").font(.subheadline).foregroundStyle(.secondary)
            Text(eur.money("EUR"))
                .font(.largeTitle.bold())
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(detail(all, missing: missing))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func detail(_ t: PossessionTotals, missing: [String]) -> String {
        var parts = [t.counted == 1 ? "1 object valued" : "\(t.counted) objects valued"]
        if t.unpriced > 0 { parts.append("\(t.unpriced) without a price") }
        if !missing.isEmpty { parts.append("not counted: \(missing.joined(separator: ", ")) (no exchange rate yet)") }
        return parts.joined(separator: " · ")
    }
}

private struct InventoryGroupHeader: View {
    let group: PossessionGroup
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        HStack {
            if let s = group.symbol { Image(systemName: s) }
            Text(group.title)
            Spacer()
            if group.totals.counted > 0 { Text(env.inventory.eur(group.totals).total.money("EUR")).monospacedDigit() }
        }
    }
}

struct InventoryWardrobeRow: View {
    let count: Int
    let totals: PossessionTotals
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        HStack(spacing: 12) {
            SymbolBadge(symbol: "tshirt.fill", colorHex: "#FF6FAE", size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text("Wardrobe — \(count) \(count == 1 ? "item" : "items")")
                Text(totals.unpriced > 0 ? "\(totals.unpriced) without a price" : "Clothes, at the prices in Wardrobe")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Text(env.inventory.eur(totals).total.money("EUR")).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

/// An object (opens its page) or a physical book (opens it in Books; price, place and net worth from the context
/// menu, price and eBay from a swipe).
struct InventoryEntryLink: View {
    let entry: PossessionEntry
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        if let item = entry.item {
            NavigationLink(value: InventoryRoute.item(item.id)) { InventoryEntryRow(entry: entry) }
                .contextMenu { InventoryItemMenu(item: item) }
                .swipeActions(edge: .leading) {
                    Button { env.inventory.listSheet = .ebay(.item(item.id)) } label: {
                        Label("Search eBay", systemImage: "magnifyingglass")
                    }
                    .tint(.blue)
                }
        } else if let book = entry.book {
            ItemLink(route: .book(book.id)) { InventoryEntryRow(entry: entry) }
                .contextMenu { InventoryBookMenu(book: book, included: entry.included, placeId: entry.placeId) }
                .swipeActions(edge: .leading) {
                    Button { env.inventory.listSheet = .bookPrice(book.id) } label: {
                        Label("Set Price", systemImage: "eurosign")
                    }
                    .tint(.green)
                    Button { env.inventory.listSheet = .ebay(.book(book.id)) } label: {
                        Label("Search eBay", systemImage: "magnifyingglass")
                    }
                    .tint(.blue)
                }
        }
    }
}

/// An object's quick actions: search eBay, whether it counts.
struct InventoryItemMenu: View {
    let item: PossessionItem
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        Button { env.inventory.listSheet = .ebay(.item(item.id)) } label: {
            Label("Search eBay…", systemImage: "magnifyingglass")
        }
        .disabled(!env.inventory.snapshot.available)
        Button {
            let id = item.id, on = !item.includeInNetWorth
            env.inventory.run { try await $0.setIncluded(id, on) }
        } label: {
            Label(item.includeInNetWorth ? "Leave Out of Net Worth" : "Count in Net Worth",
                  systemImage: item.includeInNetWorth ? "minus.circle" : "plus.circle")
        }
    }
}

/// A physical book's Inventory-side settings: its price and value, where it is, whether it counts.
struct InventoryBookMenu: View {
    let book: Book
    let included: Bool
    let placeId: UUID?
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let id = book.id
        Button { env.inventory.listSheet = .bookPrice(id) } label: {
            Label("Set Price…", systemImage: "eurosign")
        }
        .disabled(!env.inventory.snapshot.available)
        Button { env.inventory.listSheet = .ebay(.book(id)) } label: {
            Label("Search eBay…", systemImage: "magnifyingglass")
        }
        .disabled(!env.inventory.snapshot.available)
        Divider()
        Menu {
            Button { env.inventory.run { try await $0.setBookPlace(id, nil) } } label: {
                InventoryCheckLabel(title: "No Place", checked: placeId == nil)
            }
            ForEach(InventoryPlaceRow.rows(env.inventory.file)) { p in
                let pid = p.place.id
                Button { env.inventory.run { try await $0.setBookPlace(id, pid) } } label: {
                    InventoryCheckLabel(title: String(repeating: "   ", count: p.depth) + p.place.name, checked: placeId == pid)
                }
            }
        } label: {
            Label("Place", systemImage: "mappin.and.ellipse")
        }
        Button {
            let on = !included
            env.inventory.run { try await $0.setBookIncluded(id, on) }
        } label: {
            Label(included ? "Leave Out of Net Worth" : "Count in Net Worth", systemImage: included ? "minus.circle" : "plus.circle")
        }
    }
}

struct InventoryEntryRow: View {
    let entry: PossessionEntry
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        HStack(spacing: 12) {
            InventoryEntryThumb(entry: entry, side: 52)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.name).lineLimit(1)
                    InventoryQuantityBadge(pieces: entry.pieces)
                }
                if !entry.subtitle.isEmpty {
                    Text(entry.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                if let w = entry.worth, w.basis == .ebay {
                    Text("eBay").font(.caption2.weight(.semibold)).foregroundStyle(.blue)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(entry.worth.map { $0.amount.money($0.currency) } ?? "No price")
                    .monospacedDigit()
                    .foregroundStyle(entry.worth == nil ? .secondary : .primary)
                if !entry.included {
                    Text("Not in net worth").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The object's first photo (cut-out when there is one), a book's cover, or its category symbol.
struct InventoryEntryThumb: View {
    let entry: PossessionEntry
    let side: CGFloat
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        Group {
            if let book = entry.book {
                BookCoverView(book: book, maxPixel: side * 3, cornerRadius: 6)
            } else if let item = entry.item, let photo = item.photos.first {
                InventoryPhotoImage(name: photo.shown, maxPixel: side * 3, fit: photo.cutout != nil)
            } else {
                let c = env.inventory.file.category(entry.categoryId)
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(hex: 0xc69c6d).opacity(0.2))
                    Image(systemName: c.symbol ?? "shippingbox").foregroundStyle(Color(hex: 0x8a5a2b))
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct InventoryGrid: View {
    let entries: [PossessionEntry]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 12)], spacing: 12) {
            ForEach(entries) { e in
                InventoryGridCell(entry: e)
            }
        }
    }
}

private struct InventoryGridCell: View {
    let entry: PossessionEntry
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let cell = VStack(alignment: .leading, spacing: 4) {
            InventoryEntryThumb(entry: entry, side: 100)
                .overlay(alignment: .topLeading) { InventoryQuantityBadge(pieces: entry.pieces).padding(6) }
            Text(entry.name).font(.caption).lineLimit(1)
            Text(entry.worth.map { $0.amount.money($0.currency) } ?? "No price")
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
        }
        if let item = entry.item {
            NavigationLink(value: InventoryRoute.item(item.id)) { cell }.buttonStyle(.plain)
                .contextMenu { InventoryItemMenu(item: item) }
        } else if let book = entry.book {
            ItemLink(route: .book(book.id)) { cell }.buttonStyle(.plain)
                .contextMenu { InventoryBookMenu(book: book, included: entry.included, placeId: entry.placeId) }
        }
    }
}

/// "×N" for an item standing for several identical objects (nothing for one).
struct InventoryQuantityBadge: View {
    let pieces: Int

    var body: some View {
        if pieces > 1 {
            Text("×\(pieces)")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.thinMaterial, in: Capsule())
                .accessibilityLabel("\(pieces) pieces")
        }
    }
}

/// A photo from Documents/Inventory/Photos, loaded off the main thread.
struct InventoryPhotoImage: View {
    let name: String
    var maxPixel: CGFloat = 400
    var fit = false
    @Environment(AppEnvironment.self) private var env
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(.tertiarySystemFill)
            if let image {
                if fit {
                    Image(uiImage: image).resizable().scaledToFit().padding(4)
                } else {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
        }
        .task(id: "\(name)#\(env.inventory.photoVersion)") {
            image = await WardrobeImaging.load(env.inventory.photoURL(name), maxPixel: Int(maxPixel))
        }
    }
}

struct InventoryDestination: View {
    let route: InventoryRoute

    var body: some View {
        switch route {
        case .item(let id): InventoryItemView(itemID: id)
        case .places: InventoryPlacesView()
        case .categories: InventoryCategoriesView()
        case .settings: InventorySettingsView()
        }
    }
}

/// A menu row with a checkmark when it is the current choice.
struct InventoryCheckLabel: View {
    let title: String
    let checked: Bool

    var body: some View {
        if checked { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
}
