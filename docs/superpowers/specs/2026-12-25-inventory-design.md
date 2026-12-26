# Inventory (Life) and Finance › Other assets — design

Andrea's request: put the Wardrobe's value in Finance under "Other assets"; add a section for the physical objects
(physical books from Books included), each with photos and a purchase price; if possible estimate the current value
from eBay. Later: places, user-managed categories, opt-in depreciation, weekly eBay re-pricing with a rise
notification, and exact-product matching.

## Where it lives

- Life › Inventory (`AppSection.inventory`), after Finance. Life goes from 7 to 8 tiles, still fewer rows than
  Library, so the grid keeps its size.
- Data: `Documents/Inventory/inventory.json` plus `Documents/Inventory/Photos/`. Written atomically with
  `completeFileProtectionUntilFirstUserAuthentication`.
- Lock-safe loading: a file that can't be read (protected before the first unlock) gives `available = false` and every
  change is refused with "Unlock the phone and try again". It is never read as an empty list that a save would then
  overwrite. A file that is there but corrupt is moved aside (`inventory.unreadable-<t>.json`), never deleted.
- Private like Finance:
  - never indexed (`SearchIndex.neverIndexed`), no Spotlight, no assistant routes, no `ItemRoute` kind;
  - nothing in Today or widgets;
  - the only notification carries no amount.

## Model (NowfrogCore/Inventory; the type prefix is `Possession` because `InventoryValue`/`InventoryRow` belong to the Shop)

- `PossessionItem` fields:
  - name, category id, brand, model, serial;
  - purchase price and currency, purchase date (`EventDay`), store, condition, notes;
  - place id, photos (`original` JPEG plus an optional `cutout` PNG lifted with the Wardrobe's Vision code);
  - `currentValue`, `ebayTracking`, `includeInNetWorth` (default on).
- `PossessionFile` holds:
  - items, user-managed `categories` and `places`;
  - `bookPlaces [bookId: placeId]`, `excludedBooks` and `bookRecords [bookId: {currentValue}]`, the Inventory-side
    settings of physical books;
  - `wardrobeDepreciates` (off by default) and `notifyEbayRises` (on by default).
- Categories:
  - Defaults: Tech, Furniture, Instruments, Collectibles, Tools, Sports, Appliances, Other.
  - Add, rename, set an SF Symbol, reorder, delete. Deleting a category moves its items to Other, and Other can't be
    deleted.
  - Each category has a depreciation rule (first year, each year after, floor) and a `depreciates` switch, OFF by
    default. New categories get 10%/yr with a 10% floor, used only once switched on.
  - Years count by anniversary, plus the remaining days / 365.
- Places:
  - A tree (`parentId`): add, rename, move (no cycles), reorder among siblings.
  - Deleting a place moves its sub-places up a level and leaves its items and books with no place.
  - Shown as a path ("Home › Bedroom › Wardrobe").

## Value

- An item's worth, in order of precedence:
  1. its `currentValue`: the manual value or the accepted eBay value, whichever was set last;
  2. otherwise its purchase price, depreciated only when its category's depreciation is switched on;
  3. otherwise none, counted as "without a price".
- A typed value becomes the manual value and stops eBay tracking. Accepting an eBay value replaces the manual value.
- Physical books:
  - These are books not on the wishlist whose format is hardcover or paperback, or that are tagged "Physical" or are in
    a list named "Physical".
  - Their worth: the Inventory-side current value (`bookRecords`, typed by hand or accepted from eBay) when there is
    one, else BookFrog's `purchasePrice` text, parsed ("€ 12,50", "12.50", "1.234,56"), with `purchaseCurrency`.
  - "Set Price…" writes the purchase price to BookFrog's own `purchasePrice`/`purchaseCurrency` (the field the Books
    editor already edits; only those keys are patched, queued like any Books edit). The current value stays in the
    Inventory file and never reaches BookFrog.
  - No depreciation. Books are not re-priced weekly (the Worker's watch list holds objects only).
- Wardrobe: each non-archived item's `price` (read only; Wardrobe files are never written from here). The optional
  clothing depreciation is −50% the first year, −20% each year after, never below 5%, behind the "Depreciate Clothes"
  switch (default off).
- Totals per currency, converted to EUR with Finance's ECB rates. A currency with no rate is listed as not counted.

## Aggregated sources (read-only in Inventory)

- Physical books: rows with the cover, title, author and price, in a "Books" group. Tapping a row opens the book.
  The context menu has "Set Price…" (purchase price and current value), "Search eBay…" (by the ISBN as a GTIN, the
  title and author to fall back on), an optional place (stored on the Inventory side) and the "count in net worth"
  switch; a leading swipe has "Set Price" and "Search eBay".
- Wardrobe: one row, "Wardrobe — N items", with its total. Tapping it opens Wardrobe. It is shown only when no filter or
  search is active, because clothes have no Inventory place or category.

## Views

- Inventory:
  - header with the total value in EUR and counts (valued, without a price, currencies not counted);
  - category and place filter menus, "No Place" included; a place filter includes its sub-places;
  - search across name, brand, model, serial, notes, store, category and place path;
  - sort by value, date or name; group by category, place or none; list or grid;
  - a locked state when the file can't be read.
- Object page:
  - photos (swipe, full screen, make first, delete);
  - the value with its basis:
    - "eBay · updated <date>", with the p25–p75 range, the listing count, and "not enough listings" when the last check
      had too few;
    - a sparkline of the weekly medians;
  - "Search eBay…", always shown (it never hides when eBay or the Worker fails: the picker says why), the "Track eBay
    Price" and "Notify on Big Rises" switches, and "Count in Net Worth";
  - the object rows' context menu and leading swipe have "Search eBay…" too;
  - details, purchase, notes, delete.
- Editor:
  - photos from the camera or library (`ShopPhotoButtons`), with the background removed (`WardrobeImaging`, read-only
    reuse);
  - a category picker with "New Category…" and a place picker with "New Place…";
  - condition, purchase, and the current value field.
- Places, Categories (with the depreciation editor) and Inventory Settings: the global notify switch, wardrobe
  depreciation and the eBay status.

## Finance › Other assets

- Two derived, read-only rows under the FrogShop stock row:
  - "Wardrobe" opens Wardrobe;
  - "Physical items" (Inventory objects plus physical books) opens Inventory.
- Each row appears only when its source has something. It respects the per-item include switches and has its own
  "Count … in Net Worth" toggle (`FinanceSettings.excludedDerivedAssets`). The value still shows when the row is
  excluded.
- The rows are computed live by `InventoryModel` and pushed into `FinanceModel.derivedAssets`. They are never
  transactions.
  - Net worth adds `NetWorthLine` kind `.derived` with id `derived:<id>`.
  - The daily net-worth point records them too.

## eBay

- Worker (`worker/src/inventory.ts`, behind the app token):
  - Uses the client-credentials token from `EBAY_CLIENT_ID`/`EBAY_CLIENT_SECRET` (scope
    `https://api.ebay.com/oauth/api_scope`), cached until shortly before it expires.
  - Uses Browse `item_summary/search` with `X-EBAY-C-MARKETPLACE-ID: EBAY_IT`, fixed-price listings only, an optional
    New/Used condition filter, `epid`, `gtin` or `category_ids`.
  - Caches responses for 24 h in the Cache API.
  - Without the secrets it answers 503 `{error:"not_configured"}`. When eBay fails (token refused, call limit, search
    error, unreachable) it answers 502 `{error:"ebay_error", detail}` with eBay's status and message (never the keys)
    and logs the same line.
  - The picker shows any failure as "eBay didn't answer: <reason>" (no eBay keys, eBay's own message, the login, the
    connection) with "Try Again". 1.3.0 remembered a `not_configured` answer for good and hid the button; that flag
    is cleared at launch.
  - Routes:
    - `GET /inventory/ebay-search` returns up to 50 listings for the picker (id, title, price, currency, condition,
      epid, categoryId, image, url);
    - `GET /inventory/ebay-estimate` returns server-side stats for a match;
    - `PUT /inventory/ebay-watch` takes the full list of tracked matches (idempotent, at most 300);
    - `GET /inventory/ebay-watch/results` returns the latest weekly readings.
- Picker ("Search eBay"):
  - The query text is editable, prefilled from brand, model and name (a book: title and author, with its ISBN-13 as the
    barcode). A barcode scan (EAN/UPC, a DataScanner GTIN variant of the ISBN scanner) searches by GTIN. With a
    barcode the search is by the barcode alone; when nothing carries it, the words are searched instead. Condition can
    be Any, New or Used.
  - Default ticks: every listing except IQR outliers (when there are 4 or more) and titles with junk words
    (per/for/cover/custodia/case/ricambi/parts/broken/rotto/guasto/non funzionante/box only/scatola/solo…) that aren't
    part of the query.
  - Median, p25 and p75 update live from the ticked set. The quantile uses linear interpolation, the same in Swift and
    TS.
  - Learnt match:
    - `epid` when more than half of 2 or more ticked listings share one ("Match by eBay Product");
    - the dominant categoryId;
    - exclude words (3+ letters, in unticked titles and in no ticked one, not in the query), shown as removable chips;
      Andrea can add more;
    - the condition;
    - a sanity range of 0.3×–3× the median.
  - "Use This Value" sets the current value. With "Track eBay Price Weekly" (default on) it also stores the match and
    starts tracking.
  - Honest wording: these are asking prices of current listings, not sold prices.
  - Thumbnails load straight from eBay's URLs and are never stored.
- Weekly re-pricing:
  - The phone PUTs the watch list whenever it changes. The payload is `{id, q, epid?, gtin?, categoryId?, exclude[],
    condition, min?, max?, marketplace}`, with no names, places, photos or amounts paid.
  - The Worker cron `0 4 * * 1` refreshes each watch:
    - with concurrency 2 and the 24 h cache;
    - skipping a watch with the same match checked less than 6 days ago;
    - excluding words and out-of-range prices, then dropping IQR outliers;
    - keeping the previous reading if eBay fails.
  - The phone fetches the results on launch, on becoming active (at most every 3 h) and when Inventory opens. For each
    result newer than the last check:
    - with 3 or more listings, it sets the value (`source = ebay`) and appends to the history (at most 156 points);
    - with fewer, it keeps the value and shows "not enough listings".
- Rise notification:
  - Fires when the new median is more than 1.5× the reference: the value at the last notification, else at acceptance.
    Exactly +50% doesn't fire. After a notification the reference moves to the new value, so there is one notification
    per +50% step.
  - Text: "<name>: eBay price up over 50%". No amount.
  - Tapping it opens the item.
  - Controlled by a per-item switch plus the global switch.
  - It is a local notification posted when the phone reads the results, because the app has no background refresh
    task.

## Claude

- No MCP tool for now. The Inventory isn't in the phone backup sections the MCP reads. Adding it needs a new
  phone-section gate, and the request called the tool optional.
