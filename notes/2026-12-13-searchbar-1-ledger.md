# searchbar-1 ledger (2026-12-13)

Problem: `.searchable` puts the field in the navigation bar; UIKit cross-fades navigation bar content on push/pop,
so going back the field faded out in place while the page slid away.

Fix: `App/Design/ContentSearchBar.swift` - `ContentSearchBar` + `.contentSearchable(...)`. The field is a
`safeAreaBar(edge: .top)` of the page itself (slides with the page, pinned over the scrolling rows with the iOS 26
scroll edge effect). System look and behaviour: magnifier, prompt, clear button, Search key (`onSubmit`), Cancel
(glass xmark) while active, optional segmented scopes while active, `isPresented` binding; the search stays active
when the keyboard is dismissed, until Cancel (like `.searchable`).

## Inventory of nav-bar search fields (before) and status

| Screen | File | Features | Status |
|---|---|---|---|
| Music › Search tab | App/Music/UI/SearchScreen.swift | isPresented, scopes (onSearchPresentation), onSubmit(of: .search), no autocorrect | converted |
| Books (all pages) | App/Sections/Books/BooksView.swift (`pagedSearchable`) | paged field | converted (via SectionSearch.swift) |
| Books › Add to list sheet | App/Sections/Books/BookListsView.swift (BookPickerSheet) | drawer always | converted |
| Games (all pages) | App/Sections/Games/GamesView.swift (`pagedSearchable`) | paged field | converted (via SectionSearch.swift) |
| Games › Search IGDB sheet | App/Sections/Games/GameEditorView.swift (IGDBSearchView) | onSubmit(of: .search) | converted |
| Calendar › Search sheet | App/Sections/Life/Calendar/CalendarAgendaView.swift | drawer always | converted |
| Finance (all pages) | App/Sections/Life/Finance/FinanceView.swift (`pagedSearchable`) | paged field | converted (via SectionSearch.swift) |
| Finance › Currency | App/Sections/Life/Finance/CurrencyPicker.swift | drawer always | converted |
| Finance › Account | App/Sections/Life/Finance/FinanceDetailViews.swift | filter | converted |
| Finance › FrogShop Sales | App/Sections/Life/Finance/FinanceFilterViews.swift | filter | converted |
| Notes › Folders | App/Sections/Life/Notes/NotesView.swift:51 | filter | converted |
| Notes › Note list | App/Sections/Life/Notes/NotesView.swift:172 | filter | converted |
| Voice Memos | App/Sections/Life/VoiceMemos/VoiceMemosView.swift (`pagedSearchable`) | filter | converted (via SectionSearch.swift) |
| Movies | App/Sections/Movies/MoviesView.swift | scopes This List / All Lists | converted |
| Saved | App/Sections/Saved/SavedView.swift | filter | converted |
| FrogShop | App/Sections/Shop/ShopView.swift | drawer always | converted |
| SmileAI gallery | App/Sections/SmileAI/SmileGalleryView.swift | filter | converted |
| Presence › Papers | App/Sections/Social/Presence/PresencePapersView.swift | filter | converted |
| Social group (Queue, Presence, RSS) | App/Tabs/SectionGroupView.swift (`pagedSearchable`, `hostedSearch`) | one hosted field | converted (via SectionSearch.swift) |
| Social Queue / Presence / RSS standalone | `sectionSearchable` in SocialQueueView, PresenceView, RSSView | own field when not hosted | converted (via SectionSearch.swift) |
| TV Shows › Add Show sheet | App/Sections/TVShows/TVSearchSheet.swift | onSubmit(of: .search) | converted |
| Wardrobe (all pages) | App/Sections/Wardrobe/WardrobeView.swift (`pagedSearchable`) | paged field | converted (via SectionSearch.swift) |
| Search tab | App/Search/SearchView.swift | `Tab(role: .search)` field | NOT converted: in iOS 26 the search tab's field is the tab bar's search field (bottom), not a navigation bar field; replacing it would break the tab's built-in search |
| Photos | App/Sections/Photos/PhotosView.swift, PhotoFilterBar.swift | | NOT touched: Photos is rewritten on branch photos-ui-2 |

No screen used `@Environment(\.isSearching)`, `dismissSearch`, `searchSuggestions` or search tokens.
`ArtistOnboardingView` (Music) already had its own in-content field.

## Log
- Component + conversions, CI runs: see commits on branch searchbar-1.

## searchbar-2 (2026-12-13): the field is the first row of the content

Problem with searchbar-1: the `safeAreaBar` field stayed pinned under the navigation bar, so the large title scrolled
UNDER the field (HalfFrog, Saved, ...).

Fix: `contentSearchable` no longer adds a bar; it publishes the search to the page's content (`\.pageSearch`), and the
page places the field as the FIRST row of its scroll content: `PageSearchSection()` in a List or Form (own section,
clear row, no separator, `grouped: true` for insetGrouped/Form, `margin:` for plain lists) or `PageSearchField()` in a
ScrollView stack or grid page. Large title on top, field under it, the field scrolls away and the title collapses
normally, as in Notes and Mail; as content it slides with the page on push and pop. The active state (Cancel, scopes)
lives in the modifier, outside the lazy rows. When typing switches the page (Stats -> Library/Collection, FrogShop ->
Search) the old field hands the keyboard focus to the new one (`PageSearchFocusHandoff`).

| Screen | Placement |
|---|---|
| Music Search | `PageSearchSection(margin: 20)`, plain List |
| Books Library / Stats, Lists, Add-to-list sheet | `PageSearchField` in the stacks; `PageSearchSection(grouped:)` in the Lists |
| Games (HalfFrog) Collection / Lists / Screenshots / Stats, IGDB sheet | `PageSearchField` above the page picker; IGDB `PageSearchSection(grouped:)` |
| Calendar search sheet, TV Add Show, Voice Memos | `PageSearchSection()` (plain) |
| Currency, Finance (all pages), Account, FrogShop Sales, Notes x2, Saved, Presence Papers, RSS, Queue | `PageSearchSection(grouped: true)` |
| Wardrobe Items / Looks (stacks), Calendar / Laundry / Stats (Lists) | `PageSearchField` / `PageSearchSection(grouped: true)` |
| Movies, SmileAI gallery, Presence | `PageSearchField` first in the stack |
| FrogShop | the offline banner and the page picker were a pinned VStack above the pages: now `ShopPageTop` (field, banner, picker) is the first row of every page |

SmileAI keeps its pinned brand header (`safeAreaBar` in SmileAIView, inline title, no large title): the field is the
first row under it. Overlays (`ContentUnavailableView`) over a List with the field got `.allowsHitTesting(false)`
where they have no buttons, so they never cover the field.
