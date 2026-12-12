import SwiftUI
import NowfrogCore

/// The Finance section as the screens see it. Files in Documents/Finance (complete file protection); the FrogShop
/// inventory is read from the Shop's offline mirror; renewals logged by Subscriptions become payments on their account.
/// Private: nothing goes to Spotlight, widgets or Siri; the in-app search learns names only, never amounts.
@MainActor @Observable
final class FinanceModel {
    private(set) var snapshot = FinanceSnapshot.empty
    private(set) var inventory: FinanceInventoryState = .notSynced
    private(set) var subscriptions: [SubscriptionItem] = []
    /// Euros per unit from `Subscriptions/rates.json` (manual, wins over the ECB for the currencies it lists).
    private(set) var manualRates: [String: Decimal] = [:]
    private(set) var isRefreshing = false
    private(set) var quoteProblem: String?
    /// The "Did it arrive?" sheet to show (from a notification's Edit amount, Today or the overview).
    var incomePrompt: IncomePromptRequest?
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }
    let calendar = Calendar.autoupdatingCurrent

    @ObservationIgnored let store: FinanceStore
    @ObservationIgnored private let transport: any HTTPTransport
    @ObservationIgnored private let search: SearchIndex
    @ObservationIgnored private var shop: ShopStore?
    @ObservationIgnored private weak var subscriptionsModel: SubscriptionsModel?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var recordTask: Task<Void, Never>?
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    @ObservationIgnored private var lastQuotes: Date?
    @ObservationIgnored var incomeTask: Task<Void, Never>?

    init(directory: URL, transport: any HTTPTransport, search: SearchIndex) {
        store = FinanceStore(directory: directory, now: { Date() }, calendar: .autoupdatingCurrent)
        self.transport = transport
        self.search = search
        Self.protect(directory)
        FinanceIncomeNotifications.install { [weak self] answer in await self?.handle(answer) }
    }

    /// Called once by AppEnvironment: the Shop's valuation and the Subscriptions section.
    func connect(shop: ShopStore, subscriptions: SubscriptionsModel) {
        self.shop = shop
        subscriptionsModel = subscriptions
    }

    /// Complete protection on the folder (new files inherit it, restores included); the inbox only "unless open", so
    /// the Apple Pay automation can drop a payment while the phone is locked.
    nonisolated static func protect(_ directory: URL) {
        let fm = FileManager.default
        let inbox = FinanceInbox.directory(in: directory)
        try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: directory.path)
        try? fm.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: inbox.path)
    }

    func start() {
        guard !started else { return }
        started = true
        let store = self.store
        Task { [weak self] in
            for await snapshot in await store.changes() {
                guard let self else { return }
                self.snapshot = snapshot
                self.subscriptionsModel?.financeRates = snapshot.rates?.eurPerUnit ?? [:]
                self.reindex(snapshot)
                self.scheduleRecord()
                self.scheduleIncomeNotifications()
            }
        }
        if let shop {
            Task { [weak self] in
                for await _ in await shop.changes() {
                    guard let self else { return }
                    self.inventory = await FinanceInventory.read(shop)
                    self.scheduleRecord()
                    await self.syncShopSales()
                }
            }
        }
        if let subs = subscriptionsModel?.store {
            Task { [weak self] in
                for await list in await subs.changes() {
                    guard let self else { return }
                    self.subscriptions = list
                    self.manualRates = await subs.rates()
                    let log = await subs.activity
                    let events = (try? log.read().events) ?? []
                    _ = try? await store.recordSubscriptionPayments(events, subscriptions: list)
                }
            }
        }
        Task { await becameActive() }
    }

    /// On launch and each time the app comes back: file Apple Pay payments, refresh rates and prices when stale,
    /// record the investment plans' executions that are due.
    func becameActive() async {
        await ingestInbox()
        await syncShopSales()
        scheduleIncomeNotifications(delay: 0)
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        if await store.ratesAreStale() { await fetchRates() }
        if lastQuotes.map({ Date().timeIntervalSince($0) > 6 * 3600 }) ?? true { await fetchQuotes() }
        await runPlans()
    }

    /// Pull to refresh: rates and prices now.
    func refreshNow() async {
        await ingestInbox()
        isRefreshing = true
        defer { isRefreshing = false }
        await fetchRates()
        await fetchQuotes()
        await runPlans()
        if let shop { inventory = await FinanceInventory.read(shop) }
        scheduleRecord(delay: 0)
    }

    /// FrogShop sales → income on the chosen account (nothing when the link is off or the Shop was never synced).
    func syncShopSales() async {
        guard let shop, let feed = try? await shop.salesFeed() else { return }
        _ = try? await store.syncFrogShop(feed)
    }

    /// "FrogShop sales go to": an account, or nil to switch the link off.
    func setShopSalesAccount(_ id: UUID?) {
        let store = self.store
        Task { [weak self] in
            do {
                try await store.setFrogShopAccount(id)
            } catch {
                self?.errorMessage = error.localizedDescription
                return
            }
            await self?.syncShopSales()
        }
    }

    /// This month and since the link was switched on (Finance screens only).
    var shopSales: FrogShopSalesSummary? {
        guard snapshot.file.settings.frogShopAccount != nil,
              let month = calendar.dateInterval(of: .month, for: Date()) else { return nil }
        return FrogShopFinance.summary(snapshot, month: month)
    }

    func ingestInbox() async {
        do {
            _ = try await store.ingestInbox()
        } catch {
            // Locked or unreadable: the payments stay in the inbox for next time.
        }
    }

    private func fetchRates() async {
        do {
            let response = try await transport.send(HTTPRequest(method: "GET", url: FinanceParse.ecbURL, maxBytes: 200_000))
            guard response.status == 200, let rates = FinanceParse.ecb(response.body, fetchedAt: Date()) else { return }
            try await store.setRates(rates)
        } catch {
            // Offline: yesterday's rates stay.
        }
    }

    private func fetchQuotes() async {
        let holdings = snapshot.file.holdings.filter { !$0.ticker.isEmpty || !$0.isin.isEmpty }
        guard !holdings.isEmpty else { return }
        var failed: [String] = []
        for h in holdings {
            do {
                var symbol = h.ticker
                if symbol.isEmpty, let url = FinanceParse.yahooSearchURL(h.isin) {
                    let r = try await transport.send(HTTPRequest(method: "GET", url: url, headers: Self.quoteHeaders, maxBytes: 500_000))
                    symbol = FinanceParse.yahooSymbol(r.body) ?? ""
                }
                guard let url = FinanceParse.yahooChartURL(symbol) else {
                    failed.append(h.name)
                    continue
                }
                let r = try await transport.send(HTTPRequest(method: "GET", url: url, headers: Self.quoteHeaders, maxBytes: 2_000_000))
                guard r.status == 200, let quote = FinanceParse.yahooQuote(r.body) else {
                    failed.append(h.name)
                    continue
                }
                try await store.applyQuote(quote, to: h.id)
            } catch {
                failed.append(h.name)
            }
        }
        lastQuotes = Date()
        quoteProblem = failed.isEmpty ? nil : "No price for \(failed.joined(separator: ", ")). Check the ticker or enter the price."
    }

    /// Investment plans: daily closes for the executions that need a price (Yahoo chart history, from the earliest
    /// such day), then the run that records what is due. Offline, the latest known price is used as an estimate.
    func runPlans() async {
        let needs = await store.planPriceNeeds()
        var histories: [UUID: FinancePriceHistory] = [:]
        for n in needs {
            var symbol = n.ticker
            if symbol.isEmpty, !n.isin.isEmpty, let url = FinanceParse.yahooSearchURL(n.isin),
               let r = try? await transport.send(HTTPRequest(method: "GET", url: url, headers: Self.quoteHeaders, maxBytes: 500_000)) {
                symbol = FinanceParse.yahooSymbol(r.body) ?? ""
            }
            guard let url = FinanceParse.yahooHistoryURL(symbol, from: n.from.date(hour: 0, calendar), to: Date()),
                  let r = try? await transport.send(HTTPRequest(method: "GET", url: url, headers: Self.quoteHeaders, maxBytes: 4_000_000)),
                  r.status == 200, let history = FinanceParse.yahooHistory(r.body) else { continue }
            histories[n.holdingId] = history
        }
        do {
            _ = try await store.runInvestmentPlans(histories: histories)
        } catch {
            // Locked or unreadable: tried again next time.
        }
    }

    private static let quoteHeaders = ["User-Agent": "Mozilla/5.0", "Accept": "application/json"]

    /// Today's net-worth point, a moment after things stop changing.
    private func scheduleRecord(delay: Int = 1500) {
        recordTask?.cancel()
        let store = self.store
        let inventory = self.inventory.value
        recordTask = Task {
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled else { return }
            _ = try? await store.recordNetWorth(inventory: inventory)
        }
    }

    /// Names only (accounts, payees, categories): amounts never reach the search index.
    private func reindex(_ snapshot: FinanceSnapshot) {
        indexTask?.cancel()
        let search = self.search
        indexTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let items = await Task.detached(priority: .utility) { FinanceModel.searchItems(snapshot) }.value
            await search.replace(section: .finance, items: items)
        }
    }

    nonisolated static func searchItems(_ s: FinanceSnapshot) -> [SearchItem] {
        let names = Dictionary(uniqueKeysWithValues: s.file.accounts.map { ($0.id, $0.name) })
        var items = s.file.accounts.map {
            SearchItem(id: "finance:account:\($0.id.uuidString)", section: .finance, title: $0.name,
                       subtitle: "\($0.kind.label) · \($0.currency)")
        }
        items += s.file.holdings.map {
            SearchItem(id: "finance:holding:\($0.id.uuidString)", section: .finance, title: $0.name,
                       subtitle: [$0.ticker, $0.isin].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        items += s.transactions.prefix(5000).map { t in
            SearchItem(id: "finance:txn:\(t.id.uuidString)", section: .finance, title: t.payee.isEmpty ? "—" : t.payee,
                       subtitle: [names[t.accountId] ?? "", t.category].filter { !$0.isEmpty }.joined(separator: " · "),
                       body: t.notes, date: t.date)
        }
        return items
    }

    // MARK: Derived

    var accounts: [FinanceAccount] { snapshot.file.accounts }
    var openAccounts: [FinanceAccount] { accounts.filter { !$0.archived } }

    var netWorth: NetWorth {
        FinanceMath.netWorth(accounts: accounts, transactions: snapshot.transactions, holdings: snapshot.file.holdings,
                             rates: snapshot.rates, inventory: inventory.value, asOf: nil)
    }

    func balance(_ account: FinanceAccount) -> Decimal {
        FinanceMath.balance(account, snapshot.transactions, asOf: nil)
    }

    /// What the account is worth in the list: cash plus its ETFs and shares at the latest prices,
    /// converted to the account's currency (a holding without a price or a rate is left out).
    func displayBalance(_ account: FinanceAccount) -> Decimal {
        var total = balance(account)
        for h in snapshot.file.holdings where h.accountId == account.id {
            guard let price = h.price else { continue }
            let value = h.units * price
            if h.currency.uppercased() == account.currency.uppercased() {
                total += value
            } else if let converted = snapshot.rates?.convert(value, from: h.currency, to: account.currency) {
                total += converted
            }
        }
        return total
    }

    func summary(_ month: DateInterval) -> FinanceMonthSummary {
        let income = Set(snapshot.file.categories.filter(\.income).map(\.name))
        return FinanceMath.summary(snapshot.transactions, accounts: accounts, in: month, rates: snapshot.rates, incomeCategories: income)
    }

    var recurring: CostTotals { FinanceMath.recurring(subscriptions, rates: snapshot.rates, overrides: manualRates) }

    func transactions(of accountId: UUID) -> [FinanceTransaction] {
        snapshot.transactions.filter { $0.accountId == accountId }
    }

    func category(_ name: String) -> FinanceCategory? { snapshot.file.categories.first { $0.name == name } }

    var payees: [String] {
        var seen = Set<String>()
        return snapshot.transactions.prefix(2000).map(\.payee).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    // MARK: Actions

    func run(_ work: @escaping @Sendable (FinanceStore) async throws -> Void) {
        let store = self.store
        Task { [weak self] in
            do {
                try await work(store)
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func importFile(_ url: URL, into accountId: UUID) async -> String {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return "Couldn't open the file." }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        let ext = url.pathExtension.lowercased()
        let isOFX = ext == "ofx" || ext == "qfx" || text.uppercased().contains("<STMTTRN>")
        let parsed = isOFX ? FinanceOFX.parse(text, calendar: calendar) : FinanceCSV.parse(text, calendar: calendar)
        if let problem = parsed.problem, parsed.rows.isEmpty { return problem }
        do {
            let r = try await store.importRows(parsed.rows, into: accountId, source: isOFX ? .ofx : .csv)
            var parts = ["\(r.added) added"]
            if r.matched > 0 { parts.append("\(r.matched) matched to FrogShop sales") }
            if r.duplicates > 0 { parts.append("\(r.duplicates) already there") }
            if !parsed.skippedLines.isEmpty { parts.append("\(parsed.skippedLines.count) rows not readable") }
            return parts.joined(separator: " · ")
        } catch {
            return error.localizedDescription
        }
    }
}
