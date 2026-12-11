import SwiftUI
import NowfrogCore

/// The Shop section: FrogShop's "Where is it?" search, the room plan, the trash and the statistics.
/// Works offline from the mirror; changes queue and sync.
struct ShopView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var tab: ShopTab = .search
    @State private var query = ""
    @State private var showAdd = false
    @State private var opened: Int?
    @State private var showLogin = false

    var body: some View {
        let model = env.shop
        Group {
            if !model.loggedIn && model.catalog.snapshot.isEmpty {
                ShopLoginView()
            } else {
                content
            }
        }
        .navigationDestination(for: ShopRoute.self) { route in
            switch route {
            case .item(let id): ShopItemView(itemId: id)
            case .container(let id): ShopContainerView(containerId: id)
            }
        }
        .navigationDestination(item: $opened) { ShopItemView(itemId: $0) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Task { await model.sync() }
                    } label: {
                        Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                    }
                    if !model.loggedIn {
                        Button {
                            showLogin = true
                        } label: {
                            Label("Log In to FrogShop", systemImage: "person.crop.circle.badge.checkmark")
                        }
                    }
                    if model.loggedIn {
                        Button(role: .destructive) {
                            Task { await model.logOut() }
                        } label: {
                            Label("Log Out of FrogShop", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAdd = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add Item")
                .disabled(!model.loggedIn && model.catalog.snapshot.isEmpty)
            }
        }
        .sheet(isPresented: $showLogin, onDismiss: { Task { await model.refreshLogin(); await model.sync() } }) {
            LoginSheet(service: .frogshop)
        }
        .sheet(isPresented: $showAdd) {
            ShopAddView { id in opened = id }
        }
        .alert("FrogShop", isPresented: Bindable(model).hasError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onChange(of: model.requestedTab) { _, new in
            if let new { tab = new; model.requestedTab = nil }
        }
        .task {
            model.start()
            if model.catalog.snapshot.isEmpty, model.loggedIn { await model.sync() }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            if !env.shop.loggedIn {
                Button {
                    showLogin = true
                } label: {
                    Label("Offline copy · log in to sync", systemImage: "person.crop.circle.badge.exclamationmark")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.orange)
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            Picker("View", selection: $tab) {
                ForEach(ShopTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            switch tab {
            case .search: ShopSearchList(query: query)
            case .room: ShopRoomView()
            case .trash: ShopTrashView()
            case .stats: ShopStatsView()
            }
        }
        .background(Color(.systemGroupedBackground))
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Where is it?")
        .onChange(of: query) { _, q in
            if !q.isEmpty { tab = .search }
        }
    }
}

/// "Where is it?": every word in the item's title or its listings' titles, from the offline copy. With an old
/// server (incomplete copy) the server's own search is merged in for items the copy can't reach.
struct ShopSearchList: View {
    let query: String
    @Environment(AppEnvironment.self) private var env
    @State private var remote: [FrogShopAPI.ListRow] = []

    var body: some View {
        let model = env.shop
        let catalog = model.catalog
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let hits = catalog.search(trimmed)
        let extra = remote.filter { catalog.item($0.id) == nil }
        List {
            Section {
                summary(catalog)
            }
            if trimmed.isEmpty {
                let recent = catalog.snapshot.items.values
                    .filter { !$0.isMerged }
                    .sorted { ($0.updatedAt ?? "", $0.id) > ($1.updatedAt ?? "", $1.id) }
                    .prefix(15)
                if !recent.isEmpty {
                    Section("Recently changed") {
                        ForEach(Array(recent)) { item in
                            NavigationLink(value: ShopRoute.item(item.id)) { ShopItemRow(item: item, catalog: catalog) }
                        }
                    }
                }
            } else {
                Section {
                    ForEach(hits) { item in
                        NavigationLink(value: ShopRoute.item(item.id)) { ShopItemRow(item: item, catalog: catalog) }
                    }
                    ForEach(extra, id: \.id) { row in
                        NavigationLink(value: ShopRoute.item(row.id)) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.titolo).font(.body.weight(.semibold))
                                Text(row.recipiente_numero.map { "in \($0)" } ?? "No container")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    if !hits.isEmpty || !extra.isEmpty { Text("\(hits.count + extra.count) found") }
                }
            }
        }
        .overlay {
            if trimmed.isEmpty && catalog.snapshot.items.isEmpty {
                ContentUnavailableView("What are you looking for?", systemImage: "magnifyingglass",
                                       description: Text("Type part of a name: items and their listings are searched."))
            } else if !trimmed.isEmpty && hits.isEmpty && extra.isEmpty {
                ContentUnavailableView("Nothing by that name", systemImage: "questionmark.folder",
                                       description: Text("No item or listing matches “\(trimmed)”."))
            }
        }
        .scrollBounceBehavior(catalog.snapshot.items.isEmpty ? .basedOnSize : .automatic)
        .refreshable { await model.sync() }
        .task(id: trimmed) {
            remote = []
            guard !trimmed.isEmpty, !catalog.snapshot.complete else { return }
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            let rows = await model.serverSearch(trimmed)
            guard !Task.isCancelled else { return }
            remote = rows
        }
    }

    @ViewBuilder private func summary(_ catalog: ShopCatalog) -> some View {
        let s = catalog.summary
        VStack(alignment: .leading, spacing: 4) {
            Text("\(s.items) items in \(s.usedContainers) containers")
                .font(.headline)
            Text("\(s.containers) containers · \(s.trash) in the trash")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                if env.shop.isSyncing { ProgressView().controlSize(.mini) }
                Text(env.shop.statusLine).font(.caption).foregroundStyle(.secondary)
                if !catalog.snapshot.complete && !catalog.snapshot.isEmpty {
                    Text("· partial copy (server update pending)").font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// The room as a flat plan: three walls, stacks of numbered tiles; then what's outside and what has no place.
struct ShopRoomView: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let catalog = env.shop.catalog
        let layout = ShopRoomLayout(containers: Array(catalog.snapshot.containers.values), room: catalog.snapshot.room)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(layout.walls, id: \.wall) { wall in
                    wallCard(wall.wall.title, stacks: wall.stacks, columns: layout.columns, catalog: catalog)
                }
                if !layout.outside.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Outside the storage room").font(.title3.bold())
                        ForEach(layout.outside, id: \.name) { group in
                            Text(group.name).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            grid(group.containers.map { [$0] }, columns: layout.columns, catalog: catalog)
                        }
                    }
                    .card()
                }
                if !layout.unplaced.isEmpty {
                    wallCard("Not placed", stacks: layout.unplaced.map { [$0] }, columns: layout.columns, catalog: catalog)
                }
                if catalog.snapshot.containers.isEmpty {
                    ContentUnavailableView("No containers yet", systemImage: "square.grid.3x3",
                                           description: Text("Sync to download the room."))
                }
            }
            .padding(16)
        }
        .scrollBounceBehavior(catalog.snapshot.containers.isEmpty ? .basedOnSize : .automatic)
        .refreshable { await env.shop.sync() }
    }

    private func wallCard(_ title: String, stacks: [[ShopContainer]], columns: Int, catalog: ShopCatalog) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.bold())
            grid(stacks, columns: columns, catalog: catalog)
        }
        .card()
    }

    private func grid(_ stacks: [[ShopContainer]], columns: Int, catalog: ShopCatalog) -> some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .top), count: max(columns, 1))
        return LazyVGrid(columns: cols, alignment: .leading, spacing: 6) {
            ForEach(Array(stacks.enumerated()), id: \.offset) { _, stack in
                VStack(spacing: 6) {
                    ForEach(stack) { c in
                        NavigationLink(value: ShopRoute.container(c.id)) {
                            ShopTile(container: c, count: catalog.count(in: c.id))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct ShopTile: View {
    let container: ShopContainer
    let count: Int

    var body: some View {
        VStack(spacing: 0) {
            Text(container.number)
                .font(.system(.title3, design: .rounded, weight: .bold))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
            Text("\(count)").font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(1, contentMode: .fit)
        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Container \(container.number), \(count) items")
    }
}

/// What's in one container (trash included: it's still in the box).
struct ShopContainerView: View {
    let containerId: Int
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let catalog = env.shop.catalog
        let container = catalog.container(containerId)
        let items = catalog.items(in: containerId)
        List {
            if let name = container?.name, !name.isEmpty {
                Section { Text(name).font(.headline) }
            }
            ForEach(items) { item in
                NavigationLink(value: ShopRoute.item(item.id)) { ShopItemRow(item: item, catalog: catalog) }
            }
        }
        .overlay {
            if items.isEmpty {
                ContentUnavailableView("Nothing recorded in here", systemImage: "shippingbox")
            }
        }
        .navigationTitle("Container \(container?.number ?? "")")
        .scrollBounceBehavior(items.isEmpty ? .basedOnSize : .automatic)
        .refreshable { await env.shop.sync() }
    }
}

/// Sold or thrown-away items waiting to be removed for good. Delete forever needs a second tap within 8 seconds.
struct ShopTrashView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var armed: Int?

    var body: some View {
        let model = env.shop
        let catalog = model.catalog
        let trash = catalog.trash
        List {
            Section {
                Text("Sold or thrown-away items stay here until you delete them for good: they're still physically in their box.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(trash) { item in
                VStack(alignment: .leading, spacing: 8) {
                    NavigationLink(value: ShopRoute.item(item.id)) { ShopItemRow(item: item, catalog: catalog) }
                    Button(role: .destructive) {
                        if armed == item.id {
                            armed = nil
                            model.perform(.delete(itemId: item.id))
                        } else {
                            armed = item.id
                            let id = item.id
                            Task {
                                try? await Task.sleep(for: .seconds(8))
                                if armed == id { armed = nil }
                            }
                        }
                    } label: {
                        Text(armed == item.id ? "Tap again: it's forever" : "Delete Forever")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                }
                .swipeActions(edge: .leading) {
                    Button("Restore") { model.perform(.restore(itemId: item.id)) }.tint(.blue)
                }
            }
        }
        .overlay {
            if trash.isEmpty {
                ContentUnavailableView("The trash is empty", systemImage: "trash")
            }
        }
        .scrollBounceBehavior(trash.isEmpty ? .basedOnSize : .automatic)
        .refreshable { await model.sync() }
    }
}

/// Login when nothing has been downloaded yet. After that the section works offline even when logged out.
struct ShopLoginView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var password = ""
    @State private var error: String?
    @State private var working = false

    var body: some View {
        Form {
            Section {
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .onSubmit(submit)
                Button {
                    submit()
                } label: {
                    if working { ProgressView() } else { Text("Log In") }
                }
                .disabled(password.isEmpty || working || !env.shop.hasServer)
            } header: {
                Text("Inventory")
            } footer: {
                if env.shop.hasServer {
                    Text("The FrogShop password. nowfrog keeps only the session, in the Keychain; after five wrong tries the server waits 15 minutes.")
                } else {
                    Text("Set FrogShop's address in Settings › Connections first.")
                }
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
    }

    private func submit() {
        guard !password.isEmpty, !working else { return }
        Task {
            working = true
            error = nil
            do {
                try await env.shop.logIn(password: password)
                password = ""
            } catch APIError.unauthorized {
                error = "Not right. Try again."
            } catch {
                self.error = ShopModel.describe(error)
            }
            working = false
        }
    }
}
