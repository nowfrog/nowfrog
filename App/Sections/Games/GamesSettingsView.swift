import SwiftUI
import NowfrogCore

/// Games settings: HalfFrog account and sync, lists, hidden games, rating tools, CSV export, downloads.
struct GamesSettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var loggedIn = false
    @State private var password = ""
    @State private var busy = false
    @State private var message: String?
    @State private var newList = ""
    @State private var renaming: GameTag?
    @State private var renameText = ""
    @State private var shareFile: GameSharedFile?

    var body: some View {
        NavigationStack {
            Form {
                accountSection
                listsSection
                hiddenSection
                Section("Ratings") {
                    NavigationLink {
                        GameRateQueueView(mode: .unrated)
                    } label: {
                        LabeledContent("Rate Unrated", value: "\(GameQuery.rateQueue(env.games.games, tags: env.games.tags).count)")
                    }
                    NavigationLink {
                        GameRateQueueView(mode: .revise)
                    } label: {
                        LabeledContent("Review Ratings", value: "\(GameQuery.reviseQueue(env.games.games, tags: env.games.tags).count)")
                    }
                }
                Section {
                    Button {
                        do {
                            shareFile = GameSharedFile(url: try env.games.exportCSV())
                        } catch {
                            message = error.localizedDescription
                        }
                    } label: {
                        Label("Export CSV", systemImage: "tablecells")
                    }
                    Button(role: .destructive) {
                        env.games.images.clearDownloads()
                        message = "Downloaded images removed. They come back when shown."
                    } label: {
                        Label("Clear Downloaded Images", systemImage: "trash")
                    }
                } footer: {
                    Text("The export goes to Files › nowfrog › Exports. Uploads waiting on this iPhone are never cleared.")
                }
            }
            .navigationTitle("Games Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { loggedIn = await env.isLoggedIn(.halffrog) }
            .alert("Games", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
            .alert("Rename List", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $renameText)
                Button("Save") {
                    let n = renameText.trimmingCharacters(in: .whitespaces)
                    if let t = renaming, !n.isEmpty, n != t.label { env.games.renameTag(t.id, n) }
                    renaming = nil
                }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
            .sheet(item: $shareFile) { GameShareSheet(items: [$0.url]) }
        }
    }

    @ViewBuilder private var accountSection: some View {
        let status = env.statuses[.halffrog] ?? ConnectionStatus()
        Section {
            if loggedIn {
                LabeledContent("HalfFrog") {
                    HStack(spacing: 6) {
                        StatusDot(health: status.health)
                        Text("Connected")
                    }
                }
                if case .pending(let n) = status.state, n > 0 {
                    LabeledContent("Waiting to send", value: "\(n)")
                }
                if case .loginExpired = status.state {
                    Text("The login expired: log out and in again.").foregroundStyle(.orange)
                }
                if let error = status.lastError {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    Task {
                        busy = true
                        await env.sync(.halffrog)
                        busy = false
                    }
                } label: {
                    HStack {
                        Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                        if busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(busy)
                Button("Log Out", role: .destructive) {
                    Task {
                        await env.logOut(.halffrog)
                        loggedIn = false
                    }
                }
            } else {
                SecureField("HalfFrog password", text: $password)
                    .textContentType(.password)
                    .onSubmit(logIn)
                Button {
                    logIn()
                } label: {
                    HStack {
                        Text("Log In")
                        if busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(password.isEmpty || busy)
            }
        } header: {
            Text("Account")
        } footer: {
            Text(loggedIn
                 ? "Your games are kept on this iPhone and work offline; changes are sent when the connection is back."
                 : "The password is used once to get a token and is not stored.")
        }
    }

    private func logIn() {
        let pw = password
        guard !pw.isEmpty else { return }
        Task {
            busy = true
            defer { busy = false }
            do {
                try await env.logIn(.halffrog, password: pw)
                password = ""
                loggedIn = true
            } catch {
                message = AppEnvironment.describe(error)
            }
        }
    }

    @ViewBuilder private var listsSection: some View {
        Section {
            ForEach(env.games.tags.sorted { $0.label.localizedLowercase < $1.label.localizedLowercase }) { tag in
                HStack {
                    Text(tag.label).foregroundStyle(tag.hidden ? .secondary : .primary)
                    Spacer()
                    Text("\(env.games.games.filter { $0.tags.contains(tag.label) }.count)")
                        .foregroundStyle(.secondary).monospacedDigit()
                    Button {
                        env.games.setTagHidden(tag.id, !tag.hidden)
                    } label: {
                        Image(systemName: tag.hidden ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(tag.hidden ? "Show list" : "Hide list")
                }
                .swipeActions {
                    Button(role: .destructive) {
                        env.games.deleteTag(tag.id)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    Button {
                        renameText = tag.label
                        renaming = tag
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                }
            }
            HStack {
                TextField("New list", text: $newList)
                    .onSubmit(addList)
                Button("Add", action: addList)
                    .disabled(newList.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text("Lists")
        } footer: {
            Text("Games in a hidden list are hidden everywhere (collection, stats, search).")
        }
    }

    private func addList() {
        let n = newList.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        env.games.createTag(n)
        newList = ""
    }

    @ViewBuilder private var hiddenSection: some View {
        let hidden = env.games.games.filter(\.hidden).sorted { $0.title.localizedLowercase < $1.title.localizedLowercase }
        if !hidden.isEmpty {
            Section("Hidden Games") {
                ForEach(hidden) { g in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(g.title)
                            Text(g.platform).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Unhide") { env.games.setHidden(g.id, false) }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
    }
}

/// The web's "Rate Unrated" flow (and a review of existing ratings): one game at a time.
struct GameRateQueueView: View {
    enum Mode { case unrated, revise }
    let mode: Mode
    @Environment(AppEnvironment.self) private var env
    @State private var queue: [String] = []
    @State private var position = 0
    @State private var rating: Double = 0

    var body: some View {
        VStack(spacing: 18) {
            if let id = queue.indices.contains(position) ? queue[position] : nil, let g = env.games.game(id) {
                Text("\(position + 1) of \(queue.count)").font(.subheadline).foregroundStyle(.secondary)
                GameCoverView(game: g, px: 700, corner: 14).frame(width: 170)
                Text(g.title).font(.title3.weight(.bold)).multilineTextAlignment(.center)
                Text([g.platform, g.releaseYear > 0 ? String(g.releaseYear) : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
                GameRatingPicker(rating: $rating, size: 30, showsClear: false).padding(.horizontal, 20)
                Text(rating > 0 ? GameFormat.ratingText(rating) : "Slide across the stars")
                    .font(.headline).foregroundStyle(rating > 0 ? .primary : .secondary)
                HStack(spacing: 12) {
                    Button("Skip") { advance() }
                        .buttonStyle(.bordered)
                    Button("Save") {
                        env.games.setRating(id, rating)
                        advance()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(GamesPalette.accent)
                    .disabled(rating == 0)
                }
                .controlSize(.large)
            } else {
                ContentUnavailableView(queue.isEmpty ? "Nothing to Rate" : "All Done",
                                       systemImage: "star",
                                       description: Text(mode == .unrated ? "Completed games without a rating appear here."
                                                                          : "Completed games you rated appear here, highest first."))
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTitle(mode == .unrated ? "Rate Unrated" : "Review Ratings")
        .onAppear {
            guard queue.isEmpty else { return }
            let list = mode == .unrated ? GameQuery.rateQueue(env.games.games, tags: env.games.tags)
                                        : GameQuery.reviseQueue(env.games.games, tags: env.games.tags)
            queue = list.map(\.id)
            position = 0
            rating = list.first?.rating ?? 0
        }
    }

    private func advance() {
        position += 1
        rating = queue.indices.contains(position) ? (env.games.game(queue[position])?.rating ?? 0) : 0
    }
}
