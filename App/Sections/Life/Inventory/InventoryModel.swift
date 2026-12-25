import SwiftUI
import UserNotifications
import NowfrogCore

/// Life › Inventory as the screens see it: the objects in Documents/Inventory, plus the physical books (Books) and the
/// Wardrobe's value, read from their sections and never changed here. Works out Finance's two "Other assets" rows.
/// Private like Finance: nothing goes to search, Spotlight, Siri, Today or widgets; the one notification (a tracked
/// item's eBay price up over 50%) carries no amount.
@MainActor @Observable
final class InventoryModel {
    private(set) var snapshot = PossessionSnapshot.empty
    private(set) var physicalBooks: [Book] = []
    private(set) var wardrobeItems: [WardrobeItem] = []
    var filter = PossessionFilter()
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }
    /// The eBay keys are missing on the Worker (it said `not_configured`): the "Check eBay" button hides.
    private(set) var ebayNotConfigured = UserDefaults.standard.bool(forKey: "inventory.ebay.notConfigured") {
        didSet { UserDefaults.standard.set(ebayNotConfigured, forKey: "inventory.ebay.notConfigured") }
    }
    /// An item to open (a tapped rise notification).
    var pendingOpen: UUID?
    /// Bumped when photos change, so thumbnails load again.
    private(set) var photoVersion = 0

    @ObservationIgnored let store: PossessionStore
    @ObservationIgnored var api: (@MainActor () async -> APIClient?)?
    @ObservationIgnored private weak var books: BooksModel?
    @ObservationIgnored private weak var wardrobe: WardrobeModel?
    @ObservationIgnored private weak var finance: FinanceModel?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var lastWatchPut: [PossessionEbayWatch]?
    @ObservationIgnored private var lastResultsFetch: Date?
    @ObservationIgnored private var fetching = false
    let calendar = Calendar.autoupdatingCurrent

    nonisolated static let notificationKey = "inventoryItem"

    init(directory: URL) {
        store = PossessionStore(directory: directory, now: { Date() })
    }

    func connect(books: BooksModel, wardrobe: WardrobeModel, finance: FinanceModel) {
        self.books = books
        self.wardrobe = wardrobe
        self.finance = finance
    }

    func start() {
        guard !started else { return }
        started = true
        let store = self.store
        Task { [weak self] in
            for await snap in await store.changes() {
                guard let self else { return }
                let watchChanged = snap.file.ebayWatchList != self.snapshot.file.ebayWatchList
                self.snapshot = snap
                self.publishToFinance()
                if watchChanged, snap.available { Task { await self.syncWatch() } }
            }
        }
        if let books {
            Task { [weak self] in
                for await lib in await books.store.changes() {
                    guard let self else { return }
                    self.physicalBooks = PhysicalBooks.books(in: lib)
                    self.publishToFinance()
                }
            }
        }
        if let wardrobe {
            Task { [weak self] in
                for await snap in await wardrobe.store.changes() {
                    guard let self else { return }
                    self.wardrobeItems = snap.items
                    self.publishToFinance()
                }
            }
        }
        AppNotifications.shared.setResponder("inventory") { _, response in
            let info = response.notification.request.content.userInfo
            guard let raw = info[InventoryModel.notificationKey] as? String, let id = UUID(uuidString: raw) else { return }
            await MainActor.run { InventoryModel.openFromNotification?(id) }
        }
        InventoryModel.openFromNotification = { [weak self] id in
            self?.pendingOpen = id
            IntentRouter.shared.target = .section(.inventory)
        }
        Task { await becameActive() }
    }

    /// Set by `start`: a tapped notification opens the item.
    static var openFromNotification: (@MainActor (UUID) -> Void)?

    /// On launch and each time the app comes back: the latest weekly eBay readings (at most every few hours).
    func becameActive() async {
        if snapshot.file.ebayWatchList.isEmpty { return }
        if let last = lastResultsFetch, Date().timeIntervalSince(last) < 3 * 3600 { return }
        await fetchResults()
    }

    // MARK: Reading

    var file: PossessionFile { snapshot.file }
    var today: EventDay { EventDay(Date(), in: calendar) }

    var entries: [PossessionEntry] {
        PossessionQuery.entries(file, books: physicalBooks, today: today, calendar: calendar)
    }

    func item(_ id: UUID) -> PossessionItem? { file.item(id) }

    func worth(_ item: PossessionItem) -> PossessionWorth? {
        PossessionValuation.worth(item, in: file, today: today, calendar: calendar)
    }

    var wardrobeTotals: PossessionTotals {
        PossessionValuation.wardrobe(wardrobeItems, depreciates: file.wardrobeDepreciates, today: today, calendar: calendar)
    }

    var activeWardrobeCount: Int { wardrobeItems.filter { !$0.archived }.count }

    /// Finance's ECB rates of the day (nil before the first fetch).
    var rates: FinanceRates? { finance?.snapshot.rates }

    func eur(_ totals: PossessionTotals) -> (total: Decimal, missing: [String]) { totals.eur(rates) }

    func photoURL(_ name: String) -> URL { store.photoURL(name) }

    private func publishToFinance() {
        finance?.derivedAssets = PossessionValuation.financeRows(file, physicalBooks: physicalBooks, wardrobe: wardrobeItems,
                                                                 today: today, calendar: calendar)
    }

    // MARK: Writing

    func run(_ work: @escaping @Sendable (PossessionStore) async throws -> Void) {
        let store = self.store
        Task { [weak self] in
            do {
                try await work(store)
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func mutate(_ change: @escaping @Sendable (inout PossessionFile) throws -> Void) {
        run { store in try await store.mutate { f in try change(&f) } }
    }

    @discardableResult
    func create(_ draft: PossessionDraft, photos: [PossessionPhotoData]) async -> PossessionItem? {
        do {
            let item = try await store.createItem(draft, photos: photos)
            photoVersion += 1
            return item
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func addPhotos(_ id: UUID, _ photos: [PossessionPhotoData]) async {
        do {
            try await store.addPhotos(id, photos)
            photoVersion += 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// A new place from a picker's "New Place…"; returns it so the picker can select it.
    func addPlace(_ name: String, parent: UUID?) async -> PossessionPlace? {
        do {
            return try await store.mutate { f in try f.addPlace(name, parent: parent) }
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func addCategory(_ name: String, symbol: String?) async -> PossessionCategory? {
        do {
            return try await store.mutate { f in try f.addCategory(name, symbol: symbol) }
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    // MARK: eBay

    private func client() async -> PossessionEbayClient? {
        guard let api = await api?() else { return nil }
        return PossessionEbayClient(api: api)
    }

    /// Listings for the picker; nil when not logged in or eBay is not set up (then the button hides).
    func searchEbay(_ match: PossessionEbayMatch) async throws -> [PossessionEbayListing]? {
        guard let c = await client() else { throw PossessionError.invalid("Log in to nowfrog in Settings to search eBay.") }
        switch try await c.search(match) {
        case .notConfigured:
            ebayNotConfigured = true
            return nil
        case .listings(let l):
            ebayNotConfigured = false
            return l
        }
    }

    /// Settings › "Check again": shows the button again so the next tap asks the Worker.
    func resetEbaySetup() { ebayNotConfigured = false }

    /// Sends the full list of tracked matches (only when it changed since the last successful PUT).
    func syncWatch() async {
        let list = file.ebayWatchList
        guard list != lastWatchPut, let c = await client() else { return }
        do {
            try await c.putWatch(list)
            lastWatchPut = list
        } catch {
            // Offline or logged out: sent again at the next change or launch.
        }
    }

    func fetchResults() async {
        guard !fetching, let c = await client() else { return }
        fetching = true
        defer { fetching = false }
        await syncWatch()
        do {
            let results = try await c.results()
            lastResultsFetch = Date()
            let alerts = try await store.applyWatchResults(results)
            for a in alerts { Self.notify(a) }
        } catch {
            // Offline, locked or logged out: tried again next time.
        }
    }

    /// "<name>: eBay price up over 50%". No amount, ever; tapping opens the item.
    static func notify(_ alert: PossessionRiseAlert) {
        let body = alert.text, id = alert.itemId.uuidString
        Task {
            let center = UNUserNotificationCenter.current()
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Inventory"
            content.body = body
            content.sound = .default
            content.userInfo = [notificationKey: id]
            try? await center.add(UNNotificationRequest(identifier: "inventory.rise.\(id)", content: content, trigger: nil))
        }
    }
}

/// A place in tree order with its depth, for pickers and menus.
struct InventoryPlaceRow: Identifiable {
    let place: PossessionPlace
    let depth: Int
    var id: UUID { place.id }

    static func rows(_ file: PossessionFile) -> [InventoryPlaceRow] {
        file.placeTree().map { InventoryPlaceRow(place: $0.place, depth: $0.depth) }
    }
}
