import SwiftUI
import NowfrogCore

/// The articles of a smart feed, folder or feed. Read articles stay visible until the list is left, like NetNewsWire,
/// so marking read (by opening, swiping or scrolling past) never makes rows jump away.
struct RSSArticleListView: View {
    @Environment(AppEnvironment.self) private var env
    let scope: RSSScope
    @State private var rows: [RSSRow] = []
    @State private var loaded = false
    @State private var unreadOnly = true
    @State private var shown: Set<String> = []
    /// Indexes of rows on screen, for "mark read on scroll".
    @State private var visible: Set<Int> = []
    @State private var pendingRead: Set<String> = []
    @State private var safari: SafariTarget?
    @State private var confirmMarkAll = false

    var body: some View {
        let model = env.rss
        let ids = rows.map(\.id)
        List {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                NavigationLink(value: RSSRoute.article(row.id, ids)) {
                    ArticleRow(row: row)
                }
                .onAppear { visible.insert(index) }
                .onDisappear { scrolledAway(index) }
                .swipeActions(edge: .leading) {
                    Button {
                        model.setRead([row.id], !row.article.read)
                    } label: {
                        Label(row.article.read ? "Unread" : "Read", systemImage: row.article.read ? "circle.fill" : "checkmark.circle")
                    }
                    .tint(.blue)
                }
                .swipeActions(edge: .trailing) {
                    Button {
                        model.toggleStar(row.article)
                    } label: {
                        Label(row.article.starred ? "Unstar" : "Star", systemImage: row.article.starred ? "star.slash" : "star.fill")
                    }
                    .tint(.yellow)
                }
                .contextMenu { menu(row.article) }
            }
        }
        .listStyle(.plain)
        .scrollBounceBehavior(rows.isEmpty ? .basedOnSize : .automatic)
        .overlay {
            if loaded && rows.isEmpty {
                ContentUnavailableView(emptyTitle, systemImage: scope == .starred ? "star" : "checkmark.circle",
                                       description: Text(emptyText))
            }
        }
        .navigationTitle(model.title(scope))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if scope != .starred {
                    Button {
                        unreadOnly.toggle()
                        shown = []
                    } label: {
                        Image(systemName: unreadOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityLabel(unreadOnly ? "Show All Articles" : "Show Unread Only")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    confirmMarkAll = true
                } label: {
                    Image(systemName: "checkmark.circle")
                }
                .accessibilityLabel("Mark All as Read")
                .disabled(!rows.contains { !$0.article.read })
            }
        }
        .confirmationDialog("Mark all as read?", isPresented: $confirmMarkAll, titleVisibility: .visible) {
            Button("Mark All as Read") { model.markAllRead(scope) }
        }
        .refreshable { await model.refresh() }
        .task(id: "\(model.revision)|\(unreadOnly)") { await load() }
        .onAppear {
            if !loaded { unreadOnly = scope == .starred ? false : (scope == .all || model.settings.hideReadArticles) }
        }
        .onDisappear { flushRead() }
        .sheet(item: $safari) { SafariView(url: $0.url).ignoresSafeArea() }
        .socialBanner(Bindable(model).banner)
    }

    private var emptyTitle: String {
        switch scope {
        case .starred: return "No Starred Articles"
        default: return unreadOnly ? "All Read" : "No Articles"
        }
    }

    private var emptyText: String {
        switch scope {
        case .starred: return "Swipe left on an article to star it. Starred articles are kept for ever."
        default: return unreadOnly ? "Nothing new here. Pull to refresh." : "Pull to refresh."
        }
    }

    private func load() async {
        let model = env.rss
        // Ask for everything when filtering, then keep rows already shown even if they were read meanwhile.
        let all = await model.rows(scope, unreadOnly: false)
        let keep = shown
        let next = unreadOnly ? all.filter { !$0.article.read || keep.contains($0.id) } : all
        rows = next
        shown.formUnion(next.map(\.id))
        loaded = true
    }

    /// A row that left the screen above the first visible one was scrolled past.
    private func scrolledAway(_ index: Int) {
        visible.remove(index)
        guard env.rss.settings.markReadOnScroll, index < rows.count, let top = visible.min(), index < top else { return }
        let row = rows[index]
        guard !row.article.read else { return }
        pendingRead.insert(row.id)
        if pendingRead.count >= 5 { flushRead() }
    }

    private func flushRead() {
        guard !pendingRead.isEmpty else { return }
        env.rss.setRead(Array(pendingRead), true)
        pendingRead = []
    }

    @ViewBuilder private func menu(_ a: RSSArticle) -> some View {
        let model = env.rss
        Button {
            model.setRead([a.id], !a.read)
        } label: {
            Label(a.read ? "Mark as Unread" : "Mark as Read", systemImage: a.read ? "circle.fill" : "checkmark.circle")
        }
        Button {
            model.toggleStar(a)
        } label: {
            Label(a.starred ? "Unstar" : "Star", systemImage: a.starred ? "star.slash" : "star")
        }
        if let url = a.linkURL {
            Button {
                safari = SafariTarget(url: url)
            } label: {
                Label("Open in Safari", systemImage: "safari")
            }
            ShareLink(item: url) { Label("Share…", systemImage: "square.and.arrow.up") }
            Button {
                Task { await model.sendToQueue(a, env: env) }
            } label: {
                Label("Send to Social Queue", systemImage: "paperplane")
            }
        }
    }
}

struct ArticleRow: View {
    let row: RSSRow

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(row.article.read ? Color.clear : Color.accentColor)
                .frame(width: 9, height: 9)
                .padding(.top, 6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.article.title.isEmpty ? "Untitled" : row.article.title)
                    .font(.headline.weight(row.article.read ? .regular : .semibold))
                    .foregroundStyle(row.article.read ? .secondary : .primary)
                    .lineLimit(3)
                if !row.snippet.isEmpty {
                    Text(row.snippet)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 4) {
                    if row.article.starred {
                        Image(systemName: "star.fill").foregroundStyle(.yellow)
                    }
                    Text(row.feedTitle).lineLimit(1)
                    Text("·")
                    Text(row.article.date.formatted(.relative(presentation: .named)))
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            if let image = row.article.imageURL.flatMap { URL(string: $0) } {
                AsyncImage(url: image) { phase in
                    if let img = phase.image {
                        img.resizable().scaledToFill()
                    } else {
                        Color(.tertiarySystemFill)
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityValue(row.article.read ? "" : "Unread")
    }
}
