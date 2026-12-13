import SwiftUI
import PhotosUI
import NowfrogCore

enum WardrobePage: String, CaseIterable, Identifiable {
    case items = "Items"
    case looks = "Looks"
    case calendar = "Calendar"
    case laundry = "Laundry"
    case stats = "Stats"

    var id: String { rawValue }
}

enum WardrobeRoute: Hashable {
    case item(UUID)
    case look(UUID)
}

/// What the item editor opens with.
struct WardrobeItemEditorTarget: Identifiable {
    let id = UUID()
    var item: WardrobeItem?
    /// Start with the camera.
    var camera = false
}

/// What the look editor opens with.
struct WardrobeLookEditorTarget: Identifiable {
    let id = UUID()
    var look: WardrobeLook?
    var startWith: [UUID] = []
}

/// The Wardrobe: photograph clothes (background removed on the phone), compose looks, log what you wore,
/// follow the laundry, see the numbers. Everything is files in Documents/Wardrobe.
struct WardrobeView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var page: WardrobePage = .items
    @State private var itemEditor: WardrobeItemEditorTarget?
    @State private var lookEditor: WardrobeLookEditorTarget?
    @State private var logWear: WardrobeWearTarget?
    @State private var bulkPicks: [PhotosPickerItem] = []
    @State private var showBulkPicker = false

    var body: some View {
        @Bindable var model = env.wardrobe
        content
            .navigationTitle("Wardrobe")
            // One search for every page, attached where it outlives the page switches; each page shows the field
            // as its first row (see `pagedSearchable`).
            .pagedSearchable($model.filter.text, prompt: "Name, brand, colour, tag")
            .onChange(of: model.filter.text) { _, q in
                // Only the items are searched: typing on another page shows the matching items.
                if page != .items, !q.trimmingCharacters(in: .whitespaces).isEmpty { page = .items }
            }
            .navigationDestination(for: WardrobeRoute.self) { route in
                switch route {
                case .item(let id): WardrobeItemDetailView(itemID: id)
                case .look(let id): WardrobeLookDetailView(lookID: id)
                }
            }
            .toolbar { toolbar }
            .sheet(item: $itemEditor) { WardrobeItemEditor(target: $0) }
            .sheet(item: $lookEditor) { WardrobeLookEditor(target: $0) }
            .sheet(item: $logWear) { WardrobeLogWearSheet(target: $0) }
            .photosPicker(isPresented: $showBulkPicker, selection: $bulkPicks, maxSelectionCount: 30,
                          selectionBehavior: .ordered, matching: .images)
            .onChange(of: bulkPicks) { _, picks in
                guard !picks.isEmpty else { return }
                bulkPicks = []
                Task {
                    var datas: [Data] = []
                    for p in picks {
                        if let d = try? await p.loadTransferable(type: Data.self) { datas.append(d) }
                    }
                    model.addFromPhotos(datas)
                }
            }
            .alert("Wardrobe", isPresented: $model.hasError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            // The animation is scoped to the toast: on the whole view it also animated the closet grid whenever an
            // action that shows a toast moved items (cells cross-fading in place instead of moving).
            .overlay(alignment: .bottom) { WardrobeToast().animation(.snappy, value: model.toast) }
            .task { model.start() }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .items:
            WardrobeItemsPage(page: $page, add: { itemEditor = WardrobeItemEditorTarget(camera: true) })
        case .looks:
            WardrobeLooksPage(page: $page, add: { lookEditor = WardrobeLookEditorTarget() })
        case .calendar:
            WardrobeCalendarPage(page: $page, log: { logWear = WardrobeWearTarget(day: $0) })
        case .laundry:
            WardrobeLaundryPage(page: $page)
        case .stats:
            WardrobeStatsPage(page: $page)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                logWear = WardrobeWearTarget(day: env.wardrobe.today)
            } label: {
                Image(systemName: "calendar.badge.plus")
            }
            .accessibilityLabel("Log What You Wore")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { itemEditor = WardrobeItemEditorTarget(camera: true) } label: {
                    Label("Photograph an Item", systemImage: "camera")
                }
                Button { itemEditor = WardrobeItemEditorTarget() } label: {
                    Label("Add Item", systemImage: "square.and.pencil")
                }
                Button { showBulkPicker = true } label: {
                    Label("Add Several from Photos…", systemImage: "photo.stack")
                }
                Divider()
                Button { lookEditor = WardrobeLookEditorTarget() } label: {
                    Label("New Look", systemImage: "rectangle.3.group")
                }
            } label: {
                Image(systemName: "plus")
            } primaryAction: {
                if page == .looks {
                    lookEditor = WardrobeLookEditorTarget()
                } else {
                    itemEditor = WardrobeItemEditorTarget(camera: true)
                }
            }
            .accessibilityLabel("Add")
        }
    }
}

// MARK: Items

struct WardrobeItemsPage: View {
    @Binding var page: WardrobePage
    let add: () -> Void
    @Environment(AppEnvironment.self) private var env
    @AppStorage("wardrobe.columns") private var columns = 3
    @State private var deleting: WardrobeItem?

    var body: some View {
        @Bindable var model = env.wardrobe
        let items = model.visibleItems
        let available = Self.categories(in: model.snapshot.items)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PageSearchField()
                SectionPagePicker(title: "View", selection: $page)
                if !model.snapshot.items.isEmpty {
                    WardrobeCategoryChips(selection: $model.filter.category, available: available)
                    activeFilters
                }
                if items.isEmpty {
                    emptyState
                } else {
                    MediaGrid(.count(columns), rowSpacing: 16) {
                        ForEach(items) { item in
                            NavigationLink(value: WardrobeRoute.item(item.id)) {
                                WardrobeItemCard(item: item, usage: model.usage[item.id])
                            }
                            .buttonStyle(.plain)
                            .contextMenu { menu(item) }
                        }
                    }
                }
            }
            .padding(.horizontal, MediaLayout.margin)
            .padding(.top, 4)
            .padding(.bottom, 80)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(.systemGroupedBackground))
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { filterMenu }
        }
        .confirmationDialog("Delete this item?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { item in
            Button("Delete “\(item.name)”", role: .destructive) { model.delete(item) }
        } message: { _ in
            Text("Its file and photos move to Wardrobe/Items/.trash in Files. Looks lose it; worn days keep it.")
        }
    }

    /// The known categories in use, in order, then any others found in the files.
    static func categories(in items: [WardrobeItem]) -> [WardrobeCategory] {
        let used = Set(items.map(\.category))
        let known = WardrobeCategory.known.filter { used.contains($0) }
        let others = used.filter { !WardrobeCategory.known.contains($0) }.sorted { $0.rawValue < $1.rawValue }
        return known + others
    }

    @ViewBuilder private var activeFilters: some View {
        let f = env.wardrobe.filter
        let parts = Self.describe(f)
        if !parts.isEmpty {
            HStack {
                Text(parts.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("Clear") {
                    let text = env.wardrobe.filter.text, category = env.wardrobe.filter.category, sort = env.wardrobe.filter.sort
                    var fresh = WardrobeFilter()
                    fresh.text = text
                    fresh.category = category
                    fresh.sort = sort
                    env.wardrobe.filter = fresh
                }
                .font(.footnote)
            }
        }
    }

    /// The filters set beyond the category chips and the search text, for the line above the grid.
    static func describe(_ f: WardrobeFilter) -> [String] {
        var parts: [String] = []
        if let c = f.color { parts.append("Colour: \(c)") }
        if let s = f.season { parts.append("Season: \(s.title)") }
        if let l = f.laundry { parts.append(l.title) }
        if f.favoritesOnly { parts.append("Favourites") }
        if f.includeArchived { parts.append("With archived") }
        return parts
    }

    private var filterMenu: some View {
        @Bindable var model = env.wardrobe
        return Menu {
            Picker(selection: $model.filter.sort) {
                ForEach(WardrobeSort.allCases) { Text($0.title).tag($0) }
            } label: {
                Label("Sort: \(model.filter.sort.title)", systemImage: "arrow.up.arrow.down")
            }
            .pickerStyle(.menu)
            Picker(selection: $model.filter.season) {
                Text("Any Season").tag(Season?.none)
                ForEach(Season.allCases) { Text($0.title).tag(Season?.some($0)) }
            } label: {
                Label("Season", systemImage: "leaf")
            }
            .pickerStyle(.menu)
            Picker(selection: $model.filter.color) {
                Text("Any Colour").tag(String?.none)
                ForEach(WardrobePalette.colors) { Text($0.name.capitalized).tag(String?.some($0.name)) }
            } label: {
                Label("Colour", systemImage: "paintpalette")
            }
            .pickerStyle(.menu)
            Picker(selection: $model.filter.laundry) {
                Text("Any State").tag(LaundryState?.none)
                ForEach(LaundryState.allCases) { Text($0.title).tag(LaundryState?.some($0)) }
            } label: {
                Label("Laundry", systemImage: "washer")
            }
            .pickerStyle(.menu)
            Toggle(isOn: $model.filter.favoritesOnly) { Label("Favourites Only", systemImage: "heart") }
            Toggle(isOn: $model.filter.includeArchived) { Label("Show Archived", systemImage: "archivebox") }
            Section {
                Button {
                    columns = columns == 3 ? 2 : 3
                } label: {
                    Label(columns == 3 ? "Two Columns" : "Three Columns", systemImage: "square.grid.2x2")
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel("Filter and Sort")
    }

    @ViewBuilder private var emptyState: some View {
        let model = env.wardrobe
        if model.snapshot.items.isEmpty {
            ContentUnavailableView {
                Label("Your Wardrobe Is Empty", systemImage: "tshirt")
            } description: {
                Text("Photograph a piece of clothing: the background is removed on your iPhone and the colour guessed.")
            } actions: {
                Button("Photograph an Item", action: add).buttonStyle(.borderedProminent)
            }
            .padding(.top, 40)
        } else {
            ContentUnavailableView("No Matching Items", systemImage: "line.3.horizontal.decrease.circle",
                                   description: Text("Try another category or clear the filters."))
                .padding(.top, 40)
        }
    }

    @ViewBuilder private func menu(_ item: WardrobeItem) -> some View {
        let model = env.wardrobe
        Button { model.wear([item]) } label: { Label("Wore Today", systemImage: "checkmark.circle") }
        Picker(selection: Binding(get: { item.laundry }, set: { model.setLaundry([item], $0) })) {
            ForEach(LaundryState.allCases) { Text($0.title).tag($0) }
        } label: {
            Label("Laundry", systemImage: "washer")
        }
        Button { model.toggleFavorite(item) } label: {
            Label(item.favorite ? "Remove from Favourites" : "Favourite", systemImage: item.favorite ? "heart.slash" : "heart")
        }
        Button { model.setArchived(item, !item.archived) } label: {
            Label(item.archived ? "Back to the Closet" : "Archive", systemImage: "archivebox")
        }
        Button(role: .destructive) { deleting = item } label: { Label("Delete", systemImage: "trash") }
    }
}

// MARK: Looks

struct WardrobeLooksPage: View {
    /// Favourites first, then newest first.
    static func ordered(_ looks: [WardrobeLook]) -> [WardrobeLook] {
        looks.sorted { a, b in
            if a.favorite != b.favorite { return a.favorite }
            return a.createdAt > b.createdAt
        }
    }

    @Binding var page: WardrobePage
    let add: () -> Void
    @Environment(AppEnvironment.self) private var env
    @State private var deleting: WardrobeLook?

    var body: some View {
        let model = env.wardrobe
        let looks = Self.ordered(model.snapshot.looks)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PageSearchField()
                SectionPagePicker(title: "View", selection: $page)
                if looks.isEmpty {
                    ContentUnavailableView {
                        Label("No Looks Yet", systemImage: "rectangle.3.group")
                    } description: {
                        Text(model.activeItems.isEmpty ? "Add some items first, then put them together into looks."
                                                       : "Put items together on a canvas and save the outfit.")
                    } actions: {
                        if !model.activeItems.isEmpty {
                            Button("New Look", action: add).buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(.top, 40)
                } else {
                    MediaGrid(.count(2), rowSpacing: 16) {
                        ForEach(looks) { look in
                            NavigationLink(value: WardrobeRoute.look(look.id)) {
                                WardrobeLookCard(look: look)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button { model.wear(look) } label: { Label("Wore Today", systemImage: "checkmark.circle") }
                                Button { model.toggleFavorite(look) } label: {
                                    Label(look.favorite ? "Remove from Favourites" : "Favourite", systemImage: look.favorite ? "heart.slash" : "heart")
                                }
                                Button(role: .destructive) { deleting = look } label: { Label("Delete", systemImage: "trash") }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, MediaLayout.margin)
            .padding(.top, 4)
            .padding(.bottom, 80)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(.systemGroupedBackground))
        .confirmationDialog("Delete this look?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { look in
            Button("Delete “\(model.lookName(look))”", role: .destructive) { model.delete(look) }
        } message: { _ in
            Text("The items stay. Days you wore it keep its items.")
        }
    }
}
