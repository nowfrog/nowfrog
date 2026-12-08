import SwiftUI
import NowfrogCore

/// Diary and Social: a segmented control switching between the tab's sections.
struct SegmentedSectionsView: View {
    let title: String
    let tab: RootTab
    @State private var selection: AppSection

    init(title: String, tab: RootTab, initial: AppSection) {
        self.title = title
        self.tab = tab
        _selection = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker(title, selection: $selection) {
                    ForEach(SectionRegistry.entries(in: tab)) { entry in
                        Text(entry.title).tag(entry.id)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                SectionRegistry.entry(selection).destination()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(title)
            .navigationDestination(for: AppSection.self) { SectionRegistry.entry($0).destination() }
            .profileToolbar()
        }
    }
}

struct DiaryView: View {
    var body: some View {
        BiometricGate {
            SegmentedSectionsView(title: "Diary", tab: .diary, initial: .journal)
        }
    }
}

struct SocialView: View {
    var body: some View {
        SegmentedSectionsView(title: "Social", tab: .social, initial: .social)
    }
}
