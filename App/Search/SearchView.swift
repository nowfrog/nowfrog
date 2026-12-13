import SwiftUI
import NowfrogCore

/// One search across every section, grouped by section, filtered by tab. Works offline (local index).
struct SearchView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var query = ""
    @State private var scope: RootTab?
    @State private var results: [SearchResultGroup] = []
    /// The system search field is active (focused, Cancel shown). Set when the Search tab is chosen, so the field is
    /// on screen and typing goes straight into it.
    @State private var searching = false
    /// The results list is the top of the stack (nothing pushed over it): only then does choosing the tab start a search.
    @State private var atRoot = true

    private struct Scope: Hashable {
        let name: String
        let tab: RootTab?
    }

    private let scopes = [Scope(name: "All", tab: nil), Scope(name: "Library", tab: .library), Scope(name: "Diary", tab: .diary),
                          Scope(name: "Social", tab: .social), Scope(name: "Life", tab: .life)]

    var body: some View {
        NavigationStack {
            List {
                // The scope chips are the first row: they scroll away with the results, nothing is pinned over them.
                scopeChips
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowSeparator(.hidden)
                if !isEmptyQuery {
                    sectionMatches
                }
                ForEach(results, id: \.section) { group in
                    Section(SectionRegistry.entry(group.section).title.uppercased()) {
                        ForEach(group.items) { item in
                            // Each hit opens its own item, the way its section does (pushed, sheet or full screen);
                            // Diary hits are only listed while the Diary is unlocked and open behind its lock.
                            ItemLink(route: SearchRoutes.route(searchID: item.id), fallback: item.section, allowsDiary: true) {
                                SearchHitRow(item: item)
                            }
                        }
                    }
                }
            }
            // Sections never stick: no header pins over the rows.
            .listStyle(.insetGrouped)
            // An empty page (only the chips row) does not scroll or bounce: pulling it used to slide the chips over the
            // large title. The field no longer needs a pull to appear (it is always shown, below).
            .scrollBounceBehavior(.basedOnSize)
            .onAppear { atRoot = true }
            .onDisappear { atRoot = false }
            .overlay {
                emptyState
                    .allowsHitTesting(false) // no buttons in it: taps reach the chips row under it
            }
            .navigationTitle("Search")
            // Always shown under the title (never collapsed until a pull), so the chips row below it is plain content:
            // it cannot slide over the title.
            .searchable(text: $query, isPresented: $searching,
                        placement: .navigationBarDrawer(displayMode: .always), prompt: "Search nowfrog")
            // Choosing the Search tab (or launching on it) starts a search: the field is shown and focused, like the
            // search tab of Apple's apps. A query already typed is left as it is, and so is a result pushed on top.
            .onChange(of: env.shell.selection, initial: true) { _, tab in
                guard tab == .search, !searching, query.isEmpty else { return }
                Task { @MainActor in
                    // After the tab switch settles (the list's onAppear has run, and an activation sent while the
                    // tab is still appearing would be dropped).
                    try? await Task.sleep(for: .milliseconds(100))
                    if env.shell.selection == .search, atRoot, !searching { searching = true }
                }
            }
            .task(id: "\(query)|\(String(describing: scope))|\(env.diaryUnlocked)") {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                // The Diary stays out of results until it is unlocked.
                let tabs: [RootTab] = scope.map { [$0] } ?? [.library, .diary, .social, .life]
                let allowed = tabs.filter { $0 != .diary || env.diaryUnlocked }
                let sections = Set(allowed.flatMap { SectionRegistry.entries(in: $0).map(\.id) })
                results = sections.isEmpty ? [] : await env.search.search(query, sections: sections)
            }
            .profileToolbar()
            .shellDestinations()
        }
    }

    /// The scope chips (All, Library, Diary, Social, Life): the list's first row, never pinned.
    private var scopeChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(scopes, id: \.self) { item in
                    Button(item.name) { scope = item.tab }
                        .buttonStyle(.borderedProminent)
                        .tint(scope == item.tab ? Color.primary : Color(.systemGray5))
                        .foregroundStyle(scope == item.tab ? Color(.systemBackground) : Color.primary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder private var emptyState: some View {
        if isEmptyQuery {
            ContentUnavailableView("Search everything", systemImage: "magnifyingglass",
                                   description: Text("Sections, films, shows, books, games, reminders, events, memos, feeds…"))
        } else if scope == .diary && !env.diaryUnlocked {
            ContentUnavailableView("Diary is locked", systemImage: "lock.fill",
                                   description: Text("Open the Diary tab and unlock it to search your entries."))
        } else if results.isEmpty && !hasSectionMatch {
            ContentUnavailableView.search(text: query)
        }
    }

    private var hasSectionMatch: Bool {
        SectionRegistry.entries.contains { SectionNameMatch.matches(query, [$0.title, $0.subtitle]) }
    }

    private var isEmptyQuery: Bool { query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Sections whose name (or subtitle) starts with the query: typing "count" offers Counters itself.
    @ViewBuilder private var sectionMatches: some View {
        let tabs: [RootTab] = scope.map { [$0] } ?? [.library, .diary, .social, .life]
        let matches = tabs.flatMap { SectionRegistry.entries(in: $0) }
            .filter { SectionNameMatch.matches(query, [$0.title, $0.subtitle]) }
        if !matches.isEmpty {
            Section("SECTIONS") {
                ForEach(matches) { entry in
                    if entry.id == .music {
                        Button { env.openMusic() } label: { SectionResultRow(entry: entry) }
                            .buttonStyle(.plain)
                    } else {
                        NavigationLink(value: ShellRoute.section(entry.id)) { SectionResultRow(entry: entry) }
                    }
                }
            }
        }
    }
}

/// A hit: its title and subtitle, the whole row tappable (sheet and full-screen hits are buttons, not links).
private struct SearchHitRow: View {
    let item: SearchItem

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens it")
    }
}

private struct SectionResultRow: View {
    let entry: SectionEntry

    var body: some View {
        HStack(spacing: 12) {
            TabBadge(tab: .section(entry.id))
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title)
                Text(entry.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the section")
    }
}
