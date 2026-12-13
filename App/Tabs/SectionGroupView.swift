import SwiftUI
import NowfrogCore

/// Diary and Social: one section of the group at a time, switched from the navigation title ("Journal ⌄"), the way
/// Photos, Mail and Music do it. No NavigationStack: the tab or the pusher owns it, so a section shown here never
/// adds a second bar.
///
/// The group's switch is a title menu, never a segmented control: the section on screen keeps the one segmented
/// control of the screen for its own pages (Journal: Entries / Calendar / Tags / Insights), as the first row of
/// its scroll content, so two segmented controls are never stacked. The group reopens on the section chosen last.
///
/// With `searchPrompts` the group owns ONE search for every section (Social): its query and state outlive the
/// section switches and the query goes to the section on screen (`hostedSearch`), which shows the group's field
/// as the first row of its content instead of a field of its own (`sectionSearchable`, `PageSearchField`).
struct SectionGroupView: View {
    let tab: RootTab
    let initial: AppSection
    var searchPrompts: [AppSection: String]? = nil
    @AppStorage private var stored: String
    @State private var query = ""

    init(group: String, tab: RootTab, initial: AppSection, searchPrompts: [AppSection: String]? = nil) {
        self.tab = tab
        self.initial = initial
        self.searchPrompts = searchPrompts
        _stored = AppStorage(wrappedValue: initial.rawValue, SectionGroupMemory.storageKey(group: group))
    }

    private var entries: [SectionEntry] { SectionRegistry.entries(in: tab) }

    private var selection: AppSection {
        SectionGroupMemory.restore(stored, among: entries.map(\.id), fallback: initial)
    }

    private var selectionBinding: Binding<AppSection> {
        Binding(get: { selection }, set: { stored = $0.rawValue })
    }

    var body: some View {
        if let prompts = searchPrompts {
            page
                .environment(\.hostedSearch, query)
                .pagedSearchable($query, prompt: prompts[selection] ?? "Search")
        } else {
            page
        }
    }

    /// The title stays inline: there the title menu always shows its chevron, and the bar keeps one height while
    /// the sections change (a large title would collapse differently in each section).
    private var page: some View {
        let current = SectionRegistry.entry(selection)
        // Diary destinations come wrapped in the Face ID gate (`SectionRegistry.gated`): a section picked from
        // the menu is gated like any other way of opening it. `id` gives each section a fresh gate and state.
        return current.destination()
            .id(current.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(current.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        Picker("Section", selection: selectionBinding) {
            ForEach(entries) { entry in
                Label(entry.title, systemImage: SectionArt.art(for: entry.id).symbol).tag(entry.id)
            }
        }
        .pickerStyle(.inline)
    }
}

/// The Diary group. Every section in it is behind the Face ID lock through its registry destination, so the menu
/// can switch freely: Journal, ExploreIT and SmileAI each ask before showing anything.
struct DiaryView: View {
    var body: some View {
        SectionGroupView(group: "diary", tab: .diary, initial: .journal)
    }
}

struct SocialView: View {
    var body: some View {
        SectionGroupView(group: "social", tab: .social, initial: .social,
                         searchPrompts: [.social: "Search posts", .presence: "Search platforms", .rss: "Search articles and feeds"])
    }
}
