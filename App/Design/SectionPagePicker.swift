import SwiftUI

/// A section's page switcher (Games: Collection / Lists / …, Books: Library / Lists / Stats).
///
/// It is the first row of each page's own scroll content, never a `safeAreaInset` above it. With a large title
/// and a search field, a top inset sits between the navigation bar and the scroll view: the bar grows and shrinks
/// as the title collapses and the search field hides, the inset moves with it, and the content jumps under a
/// control that has no bar background (or, in iOS 26, gets drawn over the title and the search field). As a plain
/// row the scroll view stays the screen's primary content: the title collapses cleanly, the search field stays
/// in the bar, and the picker scrolls under the bar like any other content.
struct SectionPagePicker<Page>: View
where Page: Hashable & Identifiable & CaseIterable & RawRepresentable, Page.RawValue == String,
      Page.AllCases: RandomAccessCollection {
    let title: String
    @Binding var selection: Page

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(Page.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: .infinity)
    }
}

/// `SectionPagePicker` as a List's first section (same reasoning: a row of the scroll content, never an inset).
struct ListPagePickerSection<Page>: View
where Page: Hashable & Identifiable & CaseIterable & RawRepresentable, Page.RawValue == String,
      Page.AllCases: RandomAccessCollection {
    let title: String
    @Binding var selection: Page

    var body: some View {
        Section {
            SectionPagePicker(title: title, selection: $selection)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
    }
}
