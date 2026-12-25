import SwiftUI
import NowfrogCore

/// The reader: the article's text and images laid out natively, with star, unread, Safari, share and
/// "Send to Social queue". Opening an article marks it read and records it in the activity log.
struct RSSReaderView: View {
    @Environment(AppEnvironment.self) private var env
    let siblings: [String]
    @State private var currentID: String
    @State private var article: RSSArticle?
    @State private var blocks: [ReaderBlock] = []
    @State private var safari: SafariTarget?

    init(articleID: String, siblings: [String]) {
        self.siblings = siblings
        _currentID = State(initialValue: articleID)
    }

    var body: some View {
        let model = env.rss
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let article {
                        header(article).id("top")
                        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                            ReaderBlockView(block: block)
                        }
                        if blocks.isEmpty {
                            Text("This feed only sends the title. Open the article in Safari to read it.")
                                .foregroundStyle(.secondary)
                        }
                        if let url = article.linkURL {
                            Button {
                                safari = SafariTarget(url: url)
                            } label: {
                                Label("Read on the Website", systemImage: "safari")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .padding(.top, 8)
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .textSelection(.enabled)
            }
            .onChange(of: currentID) { proxy.scrollTo("top", anchor: .top) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task(id: currentID) { await load() }
        .tracksTimeSpent(.rss)
        .toolbar { toolbar }
        .sheet(item: $safari) { SafariView(url: $0.url).ignoresSafeArea() }
        .socialBanner(Bindable(model).banner)
    }

    private func header(_ a: RSSArticle) -> some View {
        let feed = env.rss.subs.feed(a.feedID)?.title ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            Text(feed.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            Text(a.title.isEmpty ? "Untitled" : a.title)
                .font(.title2.weight(.bold))
            HStack(spacing: 4) {
                if let author = a.author, !author.isEmpty { Text(author); Text("·") }
                Text(a.date.formatted(date: .abbreviated, time: .shortened))
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            if let hero = a.imageURL.flatMap { URL(string: $0) }, !blocks.contains(where: { if case .image(let u, _) = $0 { return u == hero } else { return false } }) {
                ReaderImage(url: hero, alt: "")
                    .padding(.top, 6)
            }
        }
    }

    private func load() async {
        let model = env.rss
        guard let a = await model.article(currentID) else { return }
        let base = a.linkURL ?? env.rss.subs.feed(a.feedID).flatMap { URL(string: $0.homeURL ?? $0.url) }
        let html = a.bodyHTML
        let parsed = await Task.detached(priority: .userInitiated) { HTMLText.blocks(html, base: base) }.value
        article = a
        blocks = parsed
        model.opened(a.id)
        article?.read = true
    }

    private var index: Int? { siblings.firstIndex(of: currentID) }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        let model = env.rss
        ToolbarItemGroup(placement: .bottomBar) {
            if let a = article {
                Button {
                    model.toggleStar(a)
                    article?.starred.toggle()
                } label: {
                    Image(systemName: a.starred ? "star.fill" : "star")
                }
                .accessibilityLabel(a.starred ? "Unstar" : "Star")
                Button {
                    model.setRead([a.id], !a.read)
                    article?.read.toggle()
                } label: {
                    Image(systemName: a.read ? "circle" : "circle.fill")
                }
                .accessibilityLabel(a.read ? "Mark as Unread" : "Mark as Read")
                Spacer()
                if let url = a.linkURL {
                    Button {
                        Task { await model.sendToQueue(a, env: env) }
                    } label: {
                        Image(systemName: "paperplane")
                    }
                    .accessibilityLabel("Send to Social Queue")
                    ShareLink(item: url)
                    Button {
                        safari = SafariTarget(url: url)
                    } label: {
                        Image(systemName: "safari")
                    }
                    .accessibilityLabel("Open in Safari")
                }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                if let i = index, i > 0 { currentID = siblings[i - 1] }
            } label: {
                Image(systemName: "chevron.up")
            }
            .disabled((index ?? 0) == 0)
            .accessibilityLabel("Previous Article")
            Button {
                if let i = index, i + 1 < siblings.count { currentID = siblings[i + 1] }
            } label: {
                Image(systemName: "chevron.down")
            }
            .disabled((index ?? siblings.count) + 1 >= siblings.count)
            .accessibilityLabel("Next Article")
        }
    }
}

private struct ReaderBlockView: View {
    let block: ReaderBlock

    var body: some View {
        switch block {
        case .heading(let text):
            Text(text).font(.title3.weight(.semibold)).padding(.top, 6)
        case .paragraph(let text):
            Text(text).font(.body).lineSpacing(4)
        case .quote(let text):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 2).fill(Color.accentColor.opacity(0.6)).frame(width: 4)
                Text(text).font(.body.italic()).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•")
                Text(text).font(.body)
            }
        case .image(let url, let alt):
            ReaderImage(url: url, alt: alt)
        }
    }
}

private struct ReaderImage: View {
    let url: URL
    let alt: String

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFit()
            case .failure:
                EmptyView()
            default:
                Color(.tertiarySystemFill).frame(height: 180)
            }
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityLabel(alt.isEmpty ? "Image" : alt)
    }
}
