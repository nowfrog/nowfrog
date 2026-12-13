import SwiftUI

/// The app's search field: a row of the page's scroll content, never part of the navigation bar or pinned over it.
///
/// History. `.searchable` puts its field in the navigation bar, and UIKit cross-fades navigation bar content on every
/// push and pop: going back, the field faded out on the spot while the page under it slid away. A `safeAreaBar` of
/// the page fixed the fade but stayed pinned under the bar, so the large title scrolled under the field. Now the
/// field is the first row of the page's List, Form or ScrollView, as in Notes and Mail: large title on top, the field
/// right under it, and scrolling down takes the field away with the content while the title collapses normally into
/// the inline one. Being content, it slides with the page on push and pop.
///
/// It does what the system field did: magnifier, prompt, clear button, Search key on the keyboard (`onSubmit`),
/// a Cancel button while the search is active (it empties the field and ends the search), optional scopes shown
/// under the field while active (`searchScopes(_:activation: .onSearchPresentation)`), and an `isPresented`
/// binding. As with the system field, the search stays active when the keyboard goes away (scrolling, Search key)
/// until Cancel.
struct ContentSearchBar<Scopes: View>: View {
    @Binding var text: String
    let prompt: String
    @Binding var isActive: Bool
    var onSubmit: () -> Void = {}
    /// Shared by the fields of one search (`contentSearchable`): carries the keyboard focus to the next field.
    var handoff: PageSearchFocusHandoff? = nil
    @ViewBuilder var scopes: () -> Scopes
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                field
                if isActive {
                    Button(action: cancel) {
                        Image(systemName: "xmark")
                            .font(.body.weight(.medium))
                            .frame(width: 44, height: 44)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Cancel")
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            if isActive {
                scopes()
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: isActive)
        .onChange(of: focused) { _, now in
            if now, !isActive { isActive = true }
        }
        .onChange(of: isActive) { _, now in
            // Set from outside (`isPresented`): start or end the search like the system field does.
            if now, !focused { focused = true }
            if !now, focused { focused = false }
        }
        // Typing can switch the page (Books, Games, FrogShop: Stats has nothing to filter), and every page has its
        // own field: the field that goes away while focused hands the keyboard to the one that comes, so typing
        // goes on. A field scrolled away alone hands it to nobody (the hand-off expires).
        .onDisappear {
            if focused { handoff?.since = Date() }
        }
        .task {
            guard let handoff else { return }
            // The new page can appear just before the old one disappears: look once both have happened.
            try? await Task.sleep(for: .milliseconds(60))
            if let since = handoff.since, Date().timeIntervalSince(since) < 0.6, isActive {
                handoff.since = nil
                focused = true
            }
        }
    }

    private var field: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .focused($focused)
                .submitLabel(.search)
                .onSubmit(onSubmit)
                .accessibilityAddTraits(.isSearchField)
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear text")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, text.isEmpty ? 14 : 8)
        .frame(minHeight: 44)
        .contentShape(.capsule)
        // A tap on the magnifier or the padding starts typing too, like the system field.
        .onTapGesture { focused = true }
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func cancel() {
        text = ""
        focused = false
        isActive = false
    }
}

extension ContentSearchBar where Scopes == EmptyView {
    init(text: Binding<String>, prompt: String, isActive: Binding<Bool>, onSubmit: @escaping () -> Void = {}) {
        self.init(text: text, prompt: prompt, isActive: isActive, onSubmit: onSubmit) { EmptyView() }
    }
}

/// When a focused field of the page's search went away (see `ContentSearchBar.handoff`). Not observed: it never
/// redraws anything.
final class PageSearchFocusHandoff {
    var since: Date?
}

// MARK: - The page's search, published by `contentSearchable`, shown by `PageSearchField` / `PageSearchSection`

/// What `contentSearchable` gives the page's content: the field's text, prompt, active state, submit action and
/// scopes. The field itself is placed by the page, as the first row of its scroll content.
struct PageSearch {
    var text: Binding<String>
    var prompt: String
    var isActive: Binding<Bool>
    var onSubmit: () -> Void
    var scopes: AnyView?
    var handoff: PageSearchFocusHandoff
}

extension EnvironmentValues {
    /// The search of the page this view is in (`contentSearchable`). nil: the page has no search field.
    @Entry var pageSearch: PageSearch? = nil
}

/// The page's search field (from `contentSearchable`) as the first element of a ScrollView's stack or grid page.
/// No horizontal padding of its own: put it inside the stack that already has the page's margins (or add them).
/// Nothing when the page has no search.
struct PageSearchField: View {
    @Environment(\.pageSearch) private var search

    var body: some View {
        if let search {
            ContentSearchBar(text: search.text, prompt: search.prompt, isActive: search.isActive,
                             onSubmit: search.onSubmit, handoff: search.handoff) { search.scopes }
                .frame(maxWidth: .infinity)
        }
    }
}

/// The page's search field (from `contentSearchable`) as the first section of a List or Form: its own section (so
/// the next section's card keeps its rounded top), clear background, no separator, never selectable, deletable
/// or movable.
///
/// `grouped`: the list is `.insetGrouped` or a Form, where the field lines up with the cards' edges. Plain lists
/// (default) inset the field by `margin`, the side margin of their rows.
struct PageSearchSection: View {
    var grouped = false
    var margin: CGFloat = 16
    @Environment(\.pageSearch) private var search

    var body: some View {
        if search != nil {
            Section {
                PageSearchField()
                    .listRowInsets(grouped ? EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
                                           : EdgeInsets(top: 4, leading: margin, bottom: 8, trailing: margin))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
                    .deleteDisabled(true)
                    .moveDisabled(true)
            }
        }
    }
}

extension View {
    /// The page's search field: the replacement for `.searchable`, whose navigation bar field cross-faded on push
    /// and pop instead of sliding with the page.
    ///
    /// Attach it where `.searchable` was: on the view that holds the page's scroll view (List, ScrollView), inside
    /// the NavigationStack. It publishes the search to the page's content (`pageSearch`); the page shows the field as
    /// the FIRST row of its scroll content with `PageSearchSection()` (List, Form) or `PageSearchField()` (ScrollView
    /// stacks and grids), so the field sits under the large title and scrolls away with the content.
    /// `isPresented` mirrors `.searchable(isPresented:)`; `onSubmit` replaces `.onSubmit(of: .search)`.
    func contentSearchable(text: Binding<String>, isPresented: Binding<Bool>? = nil, prompt: String,
                           onSubmit: @escaping () -> Void = {}) -> some View {
        modifier(ContentSearchable(text: text, isPresented: isPresented, prompt: prompt, onSubmit: onSubmit, scopes: nil))
    }

    /// `contentSearchable` with scopes: a segmented control under the field while the search is active, like
    /// `.searchScopes` (automatic and `.onSearchPresentation` activation).
    func contentSearchable<Scope: Hashable>(text: Binding<String>, isPresented: Binding<Bool>? = nil, prompt: String,
                                            scope: Binding<Scope>, scopes: [(value: Scope, title: String)],
                                            onSubmit: @escaping () -> Void = {}) -> some View {
        modifier(ContentSearchable(text: text, isPresented: isPresented, prompt: prompt, onSubmit: onSubmit, scopes: AnyView(
            Picker("Scope", selection: scope) {
                ForEach(scopes.indices, id: \.self) { i in Text(scopes[i].title).tag(scopes[i].value) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        )))
    }
}

private struct ContentSearchable: ViewModifier {
    let text: Binding<String>
    let isPresented: Binding<Bool>?
    let prompt: String
    let onSubmit: () -> Void
    let scopes: AnyView?
    // The active state lives here, outside the scroll content: the field's row can leave a lazy List while the
    // search goes on, and comes back still active.
    @State private var active = false
    @State private var handoff = PageSearchFocusHandoff()

    func body(content: Content) -> some View {
        content.environment(\.pageSearch, PageSearch(text: text, prompt: prompt, isActive: isPresented ?? $active,
                                                     onSubmit: onSubmit, scopes: scopes, handoff: handoff))
    }
}
