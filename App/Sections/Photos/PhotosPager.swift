import SwiftUI
import UIKit
import NowfrogCore

/// Library and Collections side by side, switched only by swiping (no visible control). A paging horizontal scroll
/// view, so the system settles every conflict the usual way for nested scroll views: the pages' vertical scrolling
/// and Collections' own carousels take their drags first, a carousel at its edge hands the drag to the pages, and a
/// drag from the left screen edge still goes back in the navigation stack. `PhotoLibraryController` tunes the scroll
/// view further (one finger, so a pinch never turns the page).
///
/// Both pages stay alive, at fixed frames, so a swipe moves them without laying them out again. The scroll view runs
/// edge to edge, so its content has no safe area: each page gets the bars' insets and applies them itself.
struct PhotosPager<Library: View, Collections: View>: View {
    @Binding var page: PhotosPage
    /// Selecting photos: a sideways drag selects, the pages stay where they are.
    let locked: Bool
    let library: (EdgeInsets) -> Library
    /// The second argument is false until the page has come to rest once (see `PhotosPagerState`).
    let collections: (EdgeInsets, Bool) -> Collections

    @State private var state: PhotosPagerState
    @State private var position: ScrollPosition

    init(page: Binding<PhotosPage>, locked: Bool, @ViewBuilder library: @escaping (EdgeInsets) -> Library,
         @ViewBuilder collections: @escaping (EdgeInsets, Bool) -> Collections) {
        _page = page
        self.locked = locked
        self.library = library
        self.collections = collections
        _state = State(initialValue: PhotosPagerState(page: page.wrappedValue))
        _position = State(initialValue: ScrollPosition(edge: Self.edge(page.wrappedValue)))
    }

    private static func edge(_ page: PhotosPage) -> Edge { page == .library ? .leading : .trailing }

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let width = proxy.size.width + insets.leading + insets.trailing
            let height = proxy.size.height + insets.top + insets.bottom
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    library(insets)
                        .frame(width: width, height: height)
                        .accessibilityHidden(state.page != .library)
                    ZStack {
                        if state.collectionsMounted { collections(insets, state.collectionsRested) }
                    }
                    .frame(width: width, height: height)
                    .accessibilityHidden(state.page != .collections)
                }
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition($position)
            .scrollIndicators(.hidden, axes: .horizontal)
            .scrollDisabled(locked)
            .onScrollGeometryChange(for: PhotosPage?.self) { g in
                PhotosPage.at(offset: Double(g.contentOffset.x), width: Double(g.containerSize.width))
            } action: { _, new in
                // Only when the page in the middle changes, never per frame.
                guard let new else { return }
                update { $0.moved(to: new) }
                if page != state.page { page = state.page }
            }
            .onScrollPhaseChange { _, phase in
                switch phase {
                case .idle: update { $0.settled() }
                case .tracking: break // a finger resting on the photos, or scrolling them
                default: update { $0.began() }
                }
            }
            .ignoresSafeArea()
        }
        // The keyboard (New Album) covers the pages, it does not resize them.
        .ignoresSafeArea(.keyboard)
        .onChange(of: page) { _, new in
            var next = state
            let scroll = next.request(new)
            if next != state { state = next }
            if scroll {
                withAnimation(.smooth(duration: 0.35)) { position.scrollTo(edge: Self.edge(new)) }
            }
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .screenChanged, argument: new.title)
            }
        }
    }

    private func update(_ change: (inout PhotosPagerState) -> Void) {
        var next = state
        change(&next)
        if next != state { state = next }
    }
}
