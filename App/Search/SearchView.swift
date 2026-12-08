import SwiftUI
import NowfrogCore

/// One search across every section, grouped by section, filtered by tab. Works offline (local index).
struct SearchView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var query = ""
    @State private var scope: RootTab?
    @State private var results: [SearchResultGroup] = []

    private struct Scope: Hashable {
        let name: String
        let tab: RootTab?
    }

    private let scopes = [Scope(name: "All", tab: nil), Scope(name: "Library", tab: .library), Scope(name: "Diary", tab: .diary),
                          Scope(name: "Social", tab: .social), Scope(name: "Life", tab: .life)]

    var body: some View {
        NavigationStack {
            List {
                ForEach(results, id: \.section) { group in
                    Section(SectionRegistry.entry(group.section).title.uppercased()) {
                        ForEach(group.items) { item in
                            NavigationLink(value: item.section) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                    if !item.subtitle.isEmpty {
                                        Text(item.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ContentUnavailableView("Search everything", systemImage: "magnifyingglass",
                                           description: Text("Songs, films, shows, books, games, diary entries, memos, reminders…"))
                } else if scope == .diary && !env.diaryUnlocked {
                    ContentUnavailableView("Diary is locked", systemImage: "lock.fill",
                                           description: Text("Open the Diary tab and unlock it to search your entries."))
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .safeAreaInset(edge: .top) {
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
                    .padding(.vertical, 6)
                }
            }
            .navigationTitle("Search")
            .searchable(text: $query, prompt: "Search nowfrog")
            .task(id: "\(query)|\(String(describing: scope))|\(env.diaryUnlocked)") {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                // The Diary stays out of results until it is unlocked.
                let tabs: [RootTab] = scope.map { [$0] } ?? [.library, .diary, .social, .life]
                let allowed = tabs.filter { $0 != .diary || env.diaryUnlocked }
                let sections = Set(allowed.flatMap { SectionRegistry.entries(in: $0).map(\.id) })
                results = sections.isEmpty ? [] : await env.search.search(query, sections: sections)
            }
            .navigationDestination(for: AppSection.self) { section in
                SectionRegistry.entry(section).destination()
                    .navigationTitle(SectionRegistry.entry(section).title)
            }
        }
    }
}
