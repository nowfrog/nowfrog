# search-fix-1 ledger (2026-12-13)

Bug (owner, device, latest build): the root Search tab (`Tab(role: .search)`, global search) had no usable search
field, so there was no way to search.

## Root cause

Not the searchbar-1/2 rework: `contentSearchable` was never applied to the Search tab (the ledger kept it on
`.searchable` on purpose) and nothing in `ContentSearchBar.swift` is global. Not Photos either (its tab-bar change
only touches Photos screens).

Commit 6128916 (2026-12-11, "no empty-state bounce") added `.scrollBounceBehavior(.basedOnSize)` to the Search
tab's List. Inside the TabView the system places this tab's `.searchable` field in the navigation bar, where it is
often collapsed until the list is pulled down (Apple forums thread 804537, "initially hidden until pull-down"). With
an empty query the List holds only the scope chips row, which fits on screen, so with bounce `.basedOnSize` the list
could not be pulled at all: the field could never be revealed, and nothing ever activated it programmatically.

## Fix (App/Search/SearchView.swift only)

- `.scrollBounceBehavior(.basedOnSize)` removed from the Search list (comment says why): pulling down reveals the field
  again.
- `.searchable(text:isPresented:prompt:)`: choosing the Search tab (or launching on it) sets `isPresented`, so the
  field is shown and focused right away, like the search tab of Apple's apps; it is not forced when a query is
  already typed or when a result is pushed over the list (`atRoot` from the list's onAppear/onDisappear). The
  activation waits 100 ms after the selection changes so it is not dropped while the tab is still appearing.
- Placement stays `.automatic`, so the system decides top/bottom (tab-bar search field where the OS does that).
- Results still update as you type (the existing `.task(id: query|scope|diary)`, 150 ms debounce).

Other sections' search fields (`contentSearchable` rows) are untouched by this change.

## CI
- Run 49158516131 (xcode-27) on 87e96362cbd07acf4f02a036ed652eb680b2f146: success. main had not moved; pushed to main.
