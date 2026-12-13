import SwiftUI

/// The app's search field: part of the page, never of the navigation bar.
///
/// `.searchable` puts its field in the navigation bar, and UIKit cross-fades navigation bar content on every push
/// and pop: going back, the field faded out on the spot while the page under it slid away. This field is a
/// `safeAreaBar` of the page itself, so it slides with the page, and it stays pinned at the top of the list while
/// the rows scroll under it (with the iOS 26 scroll edge effect, like the bars of the system).
///
/// It does what the system field did: magnifier, prompt, clear button, Search key on the keyboard (`onSubmit`),
/// a Cancel button while the search is active (it empties the field and ends the search), optional scopes shown
/// while active (`searchScopes(_:activation: .onSearchPresentation)`), and an `isPresented` binding. As with the
/// system field, the search stays active when the keyboard goes away (scrolling, Search key) until Cancel.
struct ContentSearchBar<Scopes: View>: View {
    @Binding var text: String
    let prompt: String
    @Binding var isActive: Bool
    var onSubmit: () -> Void = {}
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
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .animation(.smooth(duration: 0.25), value: isActive)
        .onChange(of: focused) { _, now in
            if now, !isActive { isActive = true }
        }
        .onChange(of: isActive) { _, now in
            // Set from outside (`isPresented`): start or end the search like the system field does.
            if now, !focused { focused = true }
            if !now, focused { focused = false }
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

extension View {
    /// The page's search field (`ContentSearchBar`), pinned at the top of the page: the replacement for
    /// `.searchable`, whose navigation bar field cross-faded on push and pop instead of sliding with the page.
    ///
    /// Attach it where `.searchable` was: on the view that holds the page's scroll view (List, ScrollView), inside
    /// the NavigationStack. `isPresented` mirrors `.searchable(isPresented:)`; `onSubmit` replaces
    /// `.onSubmit(of: .search)`.
    func contentSearchable(text: Binding<String>, isPresented: Binding<Bool>? = nil, prompt: String,
                           onSubmit: @escaping () -> Void = {}) -> some View {
        modifier(ContentSearchable(text: text, isPresented: isPresented, prompt: prompt, onSubmit: onSubmit) { EmptyView() })
    }

    /// `contentSearchable` with scopes: a segmented control under the field while the search is active, like
    /// `.searchScopes` (automatic and `.onSearchPresentation` activation).
    func contentSearchable<Scope: Hashable>(text: Binding<String>, isPresented: Binding<Bool>? = nil, prompt: String,
                                            scope: Binding<Scope>, scopes: [(value: Scope, title: String)],
                                            onSubmit: @escaping () -> Void = {}) -> some View {
        modifier(ContentSearchable(text: text, isPresented: isPresented, prompt: prompt, onSubmit: onSubmit) {
            Picker("Scope", selection: scope) {
                ForEach(scopes.indices, id: \.self) { i in Text(scopes[i].title).tag(scopes[i].value) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        })
    }
}

private struct ContentSearchable<Scopes: View>: ViewModifier {
    @Binding var text: String
    let isPresented: Binding<Bool>?
    let prompt: String
    let onSubmit: () -> Void
    @ViewBuilder let scopes: () -> Scopes
    @State private var active = false

    init(text: Binding<String>, isPresented: Binding<Bool>?, prompt: String, onSubmit: @escaping () -> Void,
         @ViewBuilder scopes: @escaping () -> Scopes) {
        _text = text
        self.isPresented = isPresented
        self.prompt = prompt
        self.onSubmit = onSubmit
        self.scopes = scopes
    }

    func body(content: Content) -> some View {
        content.safeAreaBar(edge: .top, spacing: 0) {
            ContentSearchBar(text: $text, prompt: prompt, isActive: isPresented ?? $active, onSubmit: onSubmit, scopes: scopes)
        }
    }
}
