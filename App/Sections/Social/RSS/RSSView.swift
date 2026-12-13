import SwiftUI
import UniformTypeIdentifiers
import UIKit
import NowfrogCore

enum RSSRoute: Hashable {
    case list(RSSScope)
    /// An article, with the ids of the list it was opened from (for Next / Previous).
    case article(String, [String])
}

/// What a name prompt is for.
private enum RSSPrompt: Identifiable {
    case newFolder
    case renameFolder(String)
    case renameFeed(RSSFeed)
    case moveToNewFolder(RSSFeed)

    var id: String {
        switch self {
        case .newFolder: return "new"
        case .renameFolder(let f): return "folder:\(f)"
        case .renameFeed(let f): return "feed:\(f.id)"
        case .moveToNewFolder(let f): return "move:\(f.id)"
        }
    }

    var title: String {
        switch self {
        case .newFolder, .moveToNewFolder: return "New Folder"
        case .renameFolder: return "Rename Folder"
        case .renameFeed: return "Rename Feed"
        }
    }
}

/// Social → RSS: smart feeds, folders and feeds with unread counts (NetNewsWire's sidebar).
struct RSSView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var showAdd = false
    @State private var showSettings = false
    @State private var showImport = false
    @State private var prompt: RSSPrompt?
    @State private var promptText = ""
    @State private var showPrompt = false
    @State private var unsubscribing: RSSFeed?
    @State private var showUnsubscribe = false
    @State private var confirmMarkAll = false
    @State private var query = ""
    @State private var hits: [SearchItem] = []
    @State private var searched = ""

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        @Bindable var model = env.rss
        List {
            // The page's field (its own, or the Social group's: `sectionSearchable`), first row of the content.
            PageSearchSection(grouped: true)
            if isSearching {
                searchResults
            } else {
                smartFeeds
                if !model.subs.feeds(in: nil).isEmpty {
                    Section("Feeds") {
                        ForEach(model.subs.feeds(in: nil)) { feedRow($0) }
                    }
                }
                if !model.subs.folders.isEmpty {
                    Section("Folders") {
                        ForEach(model.subs.folders, id: \.self) { folderRow($0) }
                    }
                }
                if let last = model.lastRefresh {
                    Section {
                    } footer: {
                        Text("Updated \(last.formatted(.relative(presentation: .named)))")
                    }
                }
            }
        }
        .sectionSearchable($query, prompt: "Search articles and feeds")
        .task(id: query) {
            // The global index already holds every article's text: matching is instant and works offline.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let q = query
            hits = isSearching ? (await env.search.search(q, sections: [.rss], limitPerSection: 60)).first?.items ?? [] : []
            searched = q
        }
        .overlay {
            if isSearching && hits.isEmpty && searched == query {
                ContentUnavailableView.search(text: query)
                    .allowsHitTesting(false) // the field is under it, in the list
            } else if !isSearching && model.subs.feeds.isEmpty && model.subs.folders.isEmpty {
                ContentUnavailableView {
                    Label("No Feeds", systemImage: "dot.radiowaves.up.forward")
                } description: {
                    Text("Follow blogs, journals and news sites. Paste a site address or import an OPML file.")
                } actions: {
                    Button("Add Feed") { showAdd = true }.buttonStyle(.borderedProminent)
                    Button("Import OPML…") { showImport = true }
                }
            }
        }
        .navigationTitle("RSS")
        .scrollBounceBehavior(model.subs.feeds.isEmpty ? .basedOnSize : .automatic)
        .refreshable { await model.refresh() }
        .toolbar { toolbar }
        .navigationDestination(for: RSSRoute.self) { route in
            switch route {
            case .list(let scope): RSSArticleListView(scope: scope)
            case .article(let id, let siblings): RSSReaderView(articleID: id, siblings: siblings)
            }
        }
        .sheet(isPresented: $showAdd) { AddFeedSheet() }
        .sheet(isPresented: $showSettings) { RSSSettingsSheet() }
        .fileImporter(isPresented: $showImport, allowedContentTypes: Self.opmlTypes) { result in
            if case .success(let url) = result { Task { await model.importOPML(from: url) } }
        }
        .alert(prompt?.title ?? "", isPresented: $showPrompt, presenting: prompt) { p in
            TextField("Name", text: $promptText)
            Button("Cancel", role: .cancel) {}
            Button("Save") { apply(p) }
        }
        .confirmationDialog("Unsubscribe from \(unsubscribing?.title ?? "this feed")?", isPresented: $showUnsubscribe,
                            titleVisibility: .visible, presenting: unsubscribing) { feed in
            Button("Unsubscribe", role: .destructive) { model.unsubscribe(feed.id) }
        } message: { _ in
            Text("Its articles are removed; starred ones stay in Starred.")
        }
        .confirmationDialog("Mark every article as read?", isPresented: $confirmMarkAll, titleVisibility: .visible) {
            Button("Mark All as Read") { model.markAllRead(.all) }
        }
        .alert("RSS", isPresented: $model.hasError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .socialBanner($model.banner)
    }

    static let opmlTypes: [UTType] = [UTType(filenameExtension: "opml") ?? .xml, .xml, .plainText]

    // MARK: Rows

    /// Search: feeds first, then articles (title, feed, text), each opening as it does from a list.
    @ViewBuilder private var searchResults: some View {
        let feeds = hits.filter { $0.id.hasPrefix("rss:feed:") }
        let articles = hits.filter { !$0.id.hasPrefix("rss:feed:") }
        let ids = articles.map { String($0.id.dropFirst("rss:".count)) }
        if !feeds.isEmpty {
            Section("Feeds") {
                ForEach(feeds) { item in
                    NavigationLink(value: RSSRoute.list(.feed(String(item.id.dropFirst("rss:feed:".count))))) {
                        RSSSearchRow(item: item)
                    }
                }
            }
        }
        if !articles.isEmpty {
            Section("Articles") {
                ForEach(articles) { item in
                    NavigationLink(value: RSSRoute.article(String(item.id.dropFirst("rss:".count)), ids)) {
                        RSSSearchRow(item: item)
                    }
                }
            }
        }
    }

    @ViewBuilder private var smartFeeds: some View {
        let model = env.rss
        Section {
            NavigationLink(value: RSSRoute.list(.today)) {
                SidebarRow(title: "Today", symbol: "sun.max.fill", tint: .orange, count: model.todayUnread)
            }
            NavigationLink(value: RSSRoute.list(.all)) {
                SidebarRow(title: "All Unread", symbol: "tray.full.fill", tint: .blue, count: model.totalUnread)
            }
            NavigationLink(value: RSSRoute.list(.starred)) {
                SidebarRow(title: "Starred", symbol: "star.fill", tint: .yellow, count: model.starredCount)
            }
        }
    }

    private func feedRow(_ feed: RSSFeed) -> some View {
        let model = env.rss
        return NavigationLink(value: RSSRoute.list(.feed(feed.id))) {
            SidebarRow(title: feed.title, symbol: nil, tint: .accentColor, count: model.unread[feed.id] ?? 0,
                       failure: model.failures[feed.id])
        }
        .contextMenu { feedMenu(feed) }
        .swipeActions {
            Button(role: .destructive) {
                unsubscribing = feed
                showUnsubscribe = true
            } label: {
                Label("Unsubscribe", systemImage: "trash")
            }
        }
    }

    private func folderRow(_ folder: String) -> some View {
        let model = env.rss
        return DisclosureGroup {
            ForEach(model.subs.feeds(in: folder)) { feedRow($0) }
        } label: {
            NavigationLink(value: RSSRoute.list(.folder(folder))) {
                SidebarRow(title: folder, symbol: "folder.fill", tint: .accentColor, count: model.unreadCount(folder: folder))
            }
            .contextMenu {
                Button {
                    ask(.renameFolder(folder), text: folder)
                } label: {
                    Label("Rename…", systemImage: "pencil")
                }
                Button {
                    model.markAllRead(.folder(folder))
                } label: {
                    Label("Mark All as Read", systemImage: "checkmark.circle")
                }
                Button(role: .destructive) {
                    model.deleteFolder(folder)
                } label: {
                    Label("Delete Folder (keep feeds)", systemImage: "folder.badge.minus")
                }
            }
        }
    }

    @ViewBuilder private func feedMenu(_ feed: RSSFeed) -> some View {
        let model = env.rss
        Button {
            ask(.renameFeed(feed), text: feed.title)
        } label: {
            Label("Rename…", systemImage: "pencil")
        }
        Menu {
            Button("No Folder") { model.moveFeed(feed.id, to: nil) }
            ForEach(model.subs.folders, id: \.self) { folder in
                Button(folder) { model.moveFeed(feed.id, to: folder) }
            }
            Button("New Folder…") { ask(.moveToNewFolder(feed), text: "") }
        } label: {
            Label("Move to Folder", systemImage: "folder")
        }
        Button {
            model.markAllRead(.feed(feed.id))
        } label: {
            Label("Mark All as Read", systemImage: "checkmark.circle")
        }
        if let home = feed.homeURL.flatMap { URL(string: $0) } {
            Link(destination: home) { Label("Open Website", systemImage: "safari") }
        }
        Button {
            UIPasteboard.general.string = feed.url
        } label: {
            Label("Copy Feed Address", systemImage: "doc.on.doc")
        }
        Divider()
        Button(role: .destructive) {
            unsubscribing = feed
            showUnsubscribe = true
        } label: {
            Label("Unsubscribe…", systemImage: "trash")
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        let model = env.rss
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    confirmMarkAll = true
                } label: {
                    Label("Mark All as Read", systemImage: "checkmark.circle")
                }
                .disabled(model.totalUnread == 0)
                Divider()
                Button {
                    showImport = true
                } label: {
                    Label("Import OPML…", systemImage: "square.and.arrow.down")
                }
                if FileManager.default.fileExists(atPath: model.opmlURL.path) {
                    ShareLink(item: model.opmlURL) {
                        Label("Export OPML…", systemImage: "square.and.arrow.up")
                    }
                }
                Divider()
                Button {
                    showSettings = true
                } label: {
                    Label("Settings…", systemImage: "gearshape")
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("More")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    showAdd = true
                } label: {
                    Label("Add Feed…", systemImage: "dot.radiowaves.up.forward")
                }
                Button {
                    ask(.newFolder, text: "")
                } label: {
                    Label("New Folder…", systemImage: "folder.badge.plus")
                }
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Add")
        }
        ToolbarItem(placement: .topBarLeading) {
            if model.isRefreshing {
                ProgressView()
            } else {
                Button {
                    Task { await model.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh")
            }
        }
    }

    // MARK: Prompts

    private func ask(_ p: RSSPrompt, text: String) {
        promptText = text
        prompt = p
        showPrompt = true
    }

    private func apply(_ p: RSSPrompt) {
        let model = env.rss
        let name = promptText
        switch p {
        case .newFolder: model.addFolder(name)
        case .renameFolder(let old): model.renameFolder(old, name)
        case .renameFeed(let feed): model.renameFeed(feed.id, name)
        case .moveToNewFolder(let feed): model.moveFeed(feed.id, to: name)
        }
    }
}

private struct SidebarRow: View {
    let title: String
    let symbol: String?
    let tint: Color
    let count: Int
    var failure: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                    .frame(width: 26)
            } else {
                Text(String(title.prefix(1)).uppercased())
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(tint.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            Text(title).lineLimit(1)
            Spacer(minLength: 4)
            if let failure {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Last refresh failed: \(failure)")
            }
            if count > 0 {
                Text("\(count)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// A search hit: title, then the feed (or folder) and, for an article, its date.
private struct RSSSearchRow: View {
    let item: SearchItem

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title.isEmpty ? "Untitled" : item.title).lineLimit(2)
            let date = item.date.map { " · " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""
            Text(item.subtitle + date)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
