import SwiftUI

extension EnvironmentValues {
    /// The query of a search field owned by the screen hosting this section (Social's segments). nil when the
    /// section stands alone and owns its field.
    @Entry var hostedSearch: String? = nil
}

extension View {
    /// The one search of a screen whose pages are switched by a picker (Social, Games, Books).
    ///
    /// Attached once, at the root that stays on screen while the pages change, so the query and the active state
    /// (Cancel) outlive the page switches. Each page shows the field as the first row of its own scroll content
    /// (`PageSearchSection` / `PageSearchField`, see `contentSearchable`): it sits under the large title, scrolls
    /// away with the page and slides with it on push and pop.
    func pagedSearchable(_ text: Binding<String>, prompt: String) -> some View {
        contentSearchable(text: text, prompt: prompt)
    }

    /// A section's own search field, or, when a host owns the field (`hostedSearch`), the host's query copied into
    /// `query` so the section filters with it and never adds a second field.
    func sectionSearchable(_ query: Binding<String>, prompt: String) -> some View {
        modifier(SectionSearchable(query: query, prompt: prompt))
    }
}

private struct SectionSearchable: ViewModifier {
    @Binding var query: String
    let prompt: String
    @Environment(\.hostedSearch) private var hosted

    func body(content: Content) -> some View {
        // `hosted` is fixed for the view's whole life (set by the container), so this branch never flips.
        if let hosted {
            content.onChange(of: hosted, initial: true) { _, q in
                if query != q { query = q }
            }
        } else {
            content.pagedSearchable($query, prompt: prompt)
        }
    }
}

/// Case- and accent-insensitive "contains", the way the sections' search fields match.
func searchMatches(_ text: String, _ query: String) -> Bool {
    let q = query.trimmingCharacters(in: .whitespaces)
    return q.isEmpty || text.localizedStandardContains(q)
}
