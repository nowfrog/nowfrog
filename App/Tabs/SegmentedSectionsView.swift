import SwiftUI
import NowfrogCore

/// Diary and Social: a segmented control switching between the group's sections. No NavigationStack: the tab or the
/// pusher owns it, so a section shown here never adds a second bar.
///
/// With `searchPrompts` the group owns ONE search field for every segment (Social): it stays put while the
/// segments change and its query goes to the segment on screen (`hostedSearch`), whose own field then stays off.
struct SegmentedSectionsView: View {
    let title: String
    let tab: RootTab
    var searchPrompts: [AppSection: String]? = nil
    @State private var selection: AppSection
    @State private var query = ""

    init(title: String, tab: RootTab, initial: AppSection, searchPrompts: [AppSection: String]? = nil) {
        self.title = title
        self.tab = tab
        self.searchPrompts = searchPrompts
        _selection = State(initialValue: initial)
    }

    var body: some View {
        if let prompts = searchPrompts {
            segments
                .environment(\.hostedSearch, query)
                .pagedSearchable($query, prompt: prompts[selection] ?? "Search")
        } else {
            segments
        }
    }

    /// The segmented control sits in the navigation bar, not in a row pinned above the section: a fixed row over a
    /// large-title scroll view made the content jump and overlap while the title collapsed, and the bar (with the
    /// search field) changed height on every switch. In the bar it never moves; the title is inline.
    private var segments: some View {
        SectionRegistry.entry(selection).destination()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker(title, selection: $selection) {
                        ForEach(SectionRegistry.entries(in: tab)) { entry in
                            Text(entry.title).tag(entry.id)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 320)
                }
            }
    }
}

struct DiaryView: View {
    var body: some View {
        BiometricGate {
            SegmentedSectionsView(title: "Diary", tab: .diary, initial: .journal)
        }
        .navigationTitle("Diary")
    }
}

struct SocialView: View {
    var body: some View {
        SegmentedSectionsView(title: "Social", tab: .social, initial: .social,
                              searchPrompts: [.social: "Search posts", .presence: "Search platforms", .rss: "Search articles and feeds"])
    }
}
