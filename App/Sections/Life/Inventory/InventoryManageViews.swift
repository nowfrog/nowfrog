import SwiftUI
import NowfrogCore

/// Places: rooms, cabinets, shelves… nested as deep as wanted. Deleting one leaves its objects with no place (its
/// sub-places move up a level).
struct InventoryPlacesView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var adding: InventoryPlaceAdd?
    @State private var renaming: PossessionPlace?
    @State private var moving: PossessionPlace?
    @State private var name = ""

    var body: some View {
        let file = env.inventory.file
        List {
            if file.places.isEmpty {
                Section {
                    Text("Add the places where your objects are: a room, then a cabinet or a shelf inside it.")
                        .foregroundStyle(.secondary)
                }
            }
            InventoryPlaceLevel(parent: nil, depth: 0, adding: $adding, renaming: $renaming, moving: $moving, name: $name)
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Places")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
            ToolbarItem(placement: .topBarTrailing) {
                Button { name = ""; adding = InventoryPlaceAdd(parent: nil) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New Place")
                    .disabled(!env.inventory.snapshot.available)
            }
        }
        .alert("New Place", isPresented: Binding(get: { adding != nil }, set: { if !$0 { adding = nil } })) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Add") {
                let n = name, parent = adding?.parent
                env.inventory.mutate { f in _ = try f.addPlace(n, parent: parent) }
            }
        } message: {
            if let p = adding?.parent { Text("Inside \(file.path(of: p))") }
        }
        .alert("Rename Place", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                guard let id = renaming?.id else { return }
                let n = name
                env.inventory.mutate { f in try f.renamePlace(id, to: n) }
            }
        }
        .sheet(item: $moving) { p in InventoryMovePlaceSheet(place: p) }
    }
}

struct InventoryPlaceAdd: Equatable {
    let parent: UUID?
}

/// One level of the place tree; sub-places follow their parent, indented, and reorder among themselves.
private struct InventoryPlaceLevel: View {
    let parent: UUID?
    let depth: Int
    @Binding var adding: InventoryPlaceAdd?
    @Binding var renaming: PossessionPlace?
    @Binding var moving: PossessionPlace?
    @Binding var name: String
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let file = env.inventory.file
        let level = file.children(of: parent)
        if !level.isEmpty {
            Section {
                ForEach(level) { p in
                    row(p, file: file)
                }
                .onMove { from, to in
                    let parent = self.parent
                    env.inventory.mutate { f in f.movePlaces(under: parent, from: from, to: to) }
                }
                .onDelete { offsets in
                    let ids = offsets.map { level[$0].id }
                    env.inventory.mutate { f in for id in ids { try f.deletePlace(id) } }
                }
            } header: {
                if let parent { Text(file.path(of: parent)) }
            }
            ForEach(level) { p in
                InventoryPlaceLevel(parent: p.id, depth: depth + 1, adding: $adding, renaming: $renaming, moving: $moving, name: $name)
            }
        }
    }

    private func row(_ p: PossessionPlace, file: PossessionFile) -> some View {
        // Pieces: an item with a quantity counts that many objects.
        let count = file.items.filter { $0.placeId == p.id }.reduce(0) { $0 + $1.quantity } + file.bookPlaces.values.filter { $0 == p.id }.count
        let subs = file.children(of: p.id).count
        return HStack {
            Image(systemName: depth == 0 ? "house" : "square.stack.3d.up")
                .foregroundStyle(.secondary)
            Text(p.name)
            Spacer()
            Text(detail(count, subs)).font(.subheadline).foregroundStyle(.secondary)
        }
        .contextMenu {
            Button { name = ""; adding = InventoryPlaceAdd(parent: p.id) } label: { Label("Add Place Inside", systemImage: "plus") }
            Button { name = p.name; renaming = p } label: { Label("Rename", systemImage: "pencil") }
            Button { moving = p } label: { Label("Move", systemImage: "arrow.up.and.down.and.arrow.left.and.right") }
            Button(role: .destructive) {
                let id = p.id
                env.inventory.mutate { f in try f.deletePlace(id) }
            } label: { Label("Delete", systemImage: "trash") }
        }
        .swipeActions(edge: .leading) {
            Button { name = ""; adding = InventoryPlaceAdd(parent: p.id) } label: { Label("Inside", systemImage: "plus") }
                .tint(.blue)
        }
    }

    private func detail(_ count: Int, _ subs: Int) -> String {
        var parts: [String] = []
        if count > 0 { parts.append(count == 1 ? "1 object" : "\(count) objects") }
        if subs > 0 { parts.append(subs == 1 ? "1 place" : "\(subs) places") }
        return parts.joined(separator: " · ")
    }
}

/// Picks a new parent for a place (never itself or one of its own sub-places).
private struct InventoryMovePlaceSheet: View {
    let place: PossessionPlace
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let file = env.inventory.file
        let blocked = file.subtree(of: place.id)
        NavigationStack {
            List {
                Button { move(to: nil) } label: {
                    InventoryCheckLabel(title: "Top Level", checked: place.parentId == nil)
                }
                ForEach(InventoryPlaceRow.rows(file).filter { !blocked.contains($0.place.id) }) { p in
                    Button { move(to: p.place.id) } label: {
                        InventoryCheckLabel(title: String(repeating: "   ", count: p.depth) + p.place.name,
                                            checked: place.parentId == p.place.id)
                    }
                }
            }
            .navigationTitle("Move \(place.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func move(to parent: UUID?) {
        let id = place.id
        env.inventory.mutate { f in try f.movePlace(id, under: parent) }
        dismiss()
    }
}

// MARK: Categories

/// Categories: add, rename, icon, reorder, delete (its objects move to Other), and an optional depreciation.
struct InventoryCategoriesView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var editing: PossessionCategory?
    @State private var creating = false

    var body: some View {
        let file = env.inventory.file
        List {
            Section {
                ForEach(file.categories) { c in
                    Button { editing = c } label: {
                        HStack {
                            Label(c.name, systemImage: c.symbol ?? "shippingbox")
                                .foregroundStyle(.primary)
                            Spacer()
                            if c.depreciates {
                                Text("−\(Int((c.depreciation.annual * 100).rounded()))%/yr")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Text("\(file.items.filter { $0.category == c.id }.reduce(0) { $0 + $1.quantity })")
                                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .deleteDisabled(c.isOther)
                }
                .onMove { from, to in env.inventory.mutate { f in f.moveCategories(from: from, to: to) } }
                .onDelete { offsets in
                    let ids = offsets.map { file.categories[$0].id }
                    env.inventory.mutate { f in for id in ids { try f.deleteCategory(id) } }
                }
            } footer: {
                Text("Deleting a category moves its objects to Other. Depreciation is off unless you turn it on for a category; a value you set or an accepted eBay value always wins.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Categories")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
            ToolbarItem(placement: .topBarTrailing) {
                Button { creating = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New Category")
                    .disabled(!env.inventory.snapshot.available)
            }
        }
        .sheet(item: $editing) { c in InventoryCategoryEditor(category: c) }
        .sheet(isPresented: $creating) { InventoryCategoryEditor(category: nil) }
    }
}

private struct InventoryCategoryEditor: View {
    let category: PossessionCategory?
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var symbol = ""
    @State private var depreciates = false
    @State private var firstYear = 10.0
    @State private var annual = 10.0
    @State private var floor = 10.0
    @State private var loaded = false

    static let symbols = ["shippingbox", "desktopcomputer", "laptopcomputer", "iphone", "headphones", "camera", "gamecontroller",
                          "tv", "sofa", "bed.double", "lamp.desk", "guitars", "pianokeys", "star", "trophy", "wrench.and.screwdriver",
                          "hammer", "bicycle", "figure.run", "tennis.racket", "refrigerator", "washer", "oven", "car", "watch.analog",
                          "eyeglasses", "bag", "paintpalette", "book.closed", "puzzlepiece", "music.note", "leaf", "cup.and.saucer",
                          "fork.knife", "gift", "suitcase", "briefcase", "archivebox"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                }
                Section("Icon") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))], spacing: 10) {
                        ForEach(Self.symbols, id: \.self) { s in
                            Button { symbol = s } label: {
                                Image(systemName: s)
                                    .frame(width: 40, height: 40)
                                    .background(symbol == s ? Color.accentColor.opacity(0.25) : Color(.tertiarySystemFill),
                                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(s)
                            .accessibilityAddTraits(symbol == s ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    Toggle("Depreciate", isOn: $depreciates)
                    if depreciates {
                        Stepper("First year −\(Int(firstYear))%", value: $firstYear, in: 0...90, step: 5)
                        Stepper("Each year after −\(Int(annual))%", value: $annual, in: 0...90, step: 5)
                        Stepper("Never below \(Int(floor))%", value: $floor, in: 0...100, step: 5)
                    }
                } header: {
                    Text("Depreciation")
                } footer: {
                    Text("Only for objects with no value set by hand or from eBay: the purchase price goes down by these rates since the purchase date.")
                }
            }
            .navigationTitle(category == nil ? "New Category" : "Edit Category")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let c = category else { return }
        name = c.name
        symbol = c.symbol ?? ""
        depreciates = c.depreciates
        let d = c.depreciation.isNone ? PossessionDepreciation.custom : c.depreciation
        firstYear = (d.firstYear * 100).rounded()
        annual = (d.annual * 100).rounded()
        floor = (d.floor * 100).rounded()
    }

    private func save() {
        let rule = PossessionDepreciation(firstYear: firstYear / 100, annual: annual / 100, floor: floor / 100)
        let n = name, s = symbol.isEmpty ? nil : symbol, on = depreciates
        if var c = category {
            c.name = n
            c.symbol = s
            c.depreciates = on
            c.depreciation = rule
            let updated = c
            env.inventory.mutate { f in try f.updateCategory(updated) }
        } else {
            env.inventory.mutate { f in
                var c = try f.addCategory(n, symbol: s, depreciation: rule)
                c.depreciates = on
                try f.updateCategory(c)
            }
        }
        dismiss()
    }
}

// MARK: Settings

struct InventorySettingsView: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.inventory
        let file = model.file
        Form {
            Section {
                Toggle("Notify on Big eBay Rises", isOn: Binding(get: { file.notifyEbayRises }, set: { on in
                    model.run { try await $0.setNotifyEbayRises(on) }
                }))
            } footer: {
                Text("When a tracked object's weekly eBay price goes up by more than 50%, a notification names the object, without the amount. Each object also has its own switch.")
            }
            Section {
                Toggle("Depreciate Clothes", isOn: Binding(get: { file.wardrobeDepreciates }, set: { on in
                    model.run { try await $0.setWardrobeDepreciates(on) }
                }))
            } header: {
                Text("Wardrobe")
            } footer: {
                Text("Off: the Wardrobe counts at the prices you paid. On: −50% the first year, −20% each year after, never below 5%.")
            }
            Section {
                Label("Asking prices of current eBay.it listings, through your nowfrog server.", systemImage: "magnifyingglass")
                    .foregroundStyle(.secondary)
                if let problem = model.lastEbayProblem {
                    Label("Last search: \(problem)", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("eBay")
            } footer: {
                Text("Only the search (words, barcode or ISBN, product id, words to leave out) is sent; never photos, names of places or anything else.")
            }
            Section {
                NavigationLink(value: InventoryRoute.places) { Label("Places", systemImage: "mappin.and.ellipse") }
                NavigationLink(value: InventoryRoute.categories) { Label("Categories", systemImage: "square.grid.3x2") }
            }
        }
        .navigationTitle("Inventory Settings")
    }
}
