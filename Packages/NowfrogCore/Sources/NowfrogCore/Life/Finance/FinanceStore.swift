import Foundation

/// An Apple Pay payment as the Shortcuts automation reports it, waiting in `Finance/Inbox/` to be filed.
/// The automation may run while the phone is locked, when the Finance files can't be read: it only drops this file.
public struct FinanceInboxEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var at: Date
    /// As Shortcuts wrote it ("€12,50").
    public var amount: String
    public var merchant: String
    /// The card or pass name, used to find the account.
    public var card: String

    public init(id: UUID = UUID(), at: Date, amount: String, merchant: String, card: String) {
        self.id = id
        self.at = at
        self.amount = amount
        self.merchant = merchant
        self.card = card
    }
}

public enum FinanceInbox {
    public static func directory(in finance: URL) -> URL { finance.appendingPathComponent("Inbox", isDirectory: true) }

    /// Writes one entry. "Complete unless open" protection: a new file can be created while the phone is locked,
    /// and read again only after it is unlocked.
    public static func write(_ entry: FinanceInboxEntry, to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONFileStore.makeEncoder().encode(entry)
        try data.write(to: directory.appendingPathComponent("\(entry.id.uuidString).json"),
                       options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}

public struct FinanceInboxResult: Equatable, Sendable {
    public var added = 0
    /// Kept for later (no account yet, or no exchange rate yet).
    public var waiting = 0
    /// Moved to `Inbox/Unreadable/`.
    public var unreadable = 0
}

public struct FinanceImportSummary: Equatable, Sendable {
    public var added = 0
    public var duplicates = 0
    /// Lines that are the money of a FrogShop sale already on file: folded into it, not added.
    public var matched = 0
}

/// The FrogShop inventory as Finance sees it.
public enum FinanceInventoryState: Equatable, Sendable {
    case valued(InventoryValue)
    /// The Shop has never been synced on this phone.
    case notSynced
    case failed(String)

    public var value: InventoryValue? {
        if case .valued(let v) = self { return v }
        return nil
    }
}

public enum FinanceInventory {
    /// Reads the Shop's valuation (from its offline mirror; never calls the server).
    public static func read(_ provider: any InventoryValuation) async -> FinanceInventoryState {
        do {
            return .valued(try await provider.inventoryValue())
        } catch FrogShopError.notSynced {
            return .notSynced
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

/// The Finance section's files (see FinanceModels.swift). Everything is written with complete file protection.
public actor FinanceStore {
    public let directory: URL
    public let activity: ActivityLog
    let now: @Sendable () -> Date
    let calendar: Calendar

    var file = FinanceFile()
    var transactions: [FinanceTransaction] = []
    var rates: FinanceRates?
    /// Expected income and what happened to each occurrence (`income.json`, see FinanceIncome.swift).
    var income = FinanceIncomeFile()
    /// Investment plans and their executions (`plans.json`, see FinancePlans.swift).
    var plans = FinancePlansFile()
    private var history: [NetWorthPoint] = []
    private var loaded = false
    /// A file exists but could not be read (phone locked, I/O error): nothing is written until it can be.
    private var unreadable = false
    public private(set) var lastReport = LoadReport(loaded: 0, skipped: [])
    var listeners = Broadcaster<FinanceSnapshot>()

    static let staleAfter: TimeInterval = 12 * 3600

    public init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current) {
        self.directory = directory
        self.activity = ActivityLog(directory: directory)
        self.now = now
        self.calendar = calendar
    }

    var transactionsDirectory: URL { directory.appendingPathComponent("Transactions", isDirectory: true) }
    public var inboxDirectory: URL { FinanceInbox.directory(in: directory) }

    // MARK: Reading

    @discardableResult
    public func load() -> LoadReport {
        var skipped: [SkippedFile] = []
        var blocked = false
        func read<T: Decodable>(_ type: T.Type, _ name: String, in dir: URL, label: String) -> T? {
            do {
                return try JSONFileStore(directory: dir).read(type, name: name)
            } catch JSONFileError.corrupt(let movedTo) {
                skipped.append(SkippedFile(name: label, reason: "Unreadable, moved to \(movedTo.lastPathComponent)"))
            } catch {
                blocked = true
                skipped.append(SkippedFile(name: label, reason: SectionFiles.describe(error)))
            }
            return nil
        }
        let main = read(FinanceFile.self, "finance", in: directory, label: "finance.json")
        var all: [FinanceTransaction] = []
        for url in SectionFiles.jsonFiles(in: transactionsDirectory) {
            let name = url.deletingPathExtension().lastPathComponent
            guard name.count == 4, Int(name) != nil else { continue }
            if let f = read(FinanceTransactionsFile.self, name, in: transactionsDirectory, label: "Transactions/\(name).json") {
                all += f.transactions
            }
        }
        let r = read(FinanceRates.self, "rates", in: directory, label: "rates.json")
        let h = read(NetWorthHistoryFile.self, "networth", in: directory, label: "networth.json")
        let inc = read(FinanceIncomeFile.self, "income", in: directory, label: "income.json")
        let pl = read(FinancePlansFile.self, "plans", in: directory, label: "plans.json")

        file = main ?? FinanceFile()
        var seen = Set<UUID>()
        transactions = Self.sorted(all.filter { seen.insert($0.id).inserted })
        rates = r
        history = (h?.points ?? []).sorted { $0.day < $1.day }
        income = inc ?? FinanceIncomeFile()
        plans = pl ?? FinancePlansFile()
        unreadable = blocked
        loaded = !blocked
        lastReport = LoadReport(loaded: file.accounts.count + transactions.count, skipped: skipped)
        listeners.send(current)
        return lastReport
    }

    private func ensureLoaded() {
        if !loaded { load() }
    }

    func ensureWritable() throws {
        ensureLoaded()
        if unreadable { throw LifeStoreError.invalid("The Finance files can't be read right now. Unlock the phone and try again.") }
    }

    var current: FinanceSnapshot {
        FinanceSnapshot(file: file, transactions: transactions, rates: rates, history: history, income: income, plans: plans)
    }

    public func snapshot() -> FinanceSnapshot {
        ensureLoaded()
        return current
    }

    public func changes() -> AsyncStream<FinanceSnapshot> {
        ensureLoaded()
        return listeners.subscribe(initial: current)
    }

    /// True when there are no rates or they are more than 12 hours old.
    public func ratesAreStale() -> Bool {
        ensureLoaded()
        guard let rates else { return true }
        return now().timeIntervalSince(rates.fetchedAt) > Self.staleAfter
    }

    // MARK: Accounts

    public func addAccount(_ draft: FinanceAccount) throws -> FinanceAccount {
        try ensureWritable()
        var a = try normalized(draft)
        if file.accounts.contains(where: { $0.id == a.id }) { a.id = UUID() }
        file.accounts.append(a)
        try saveFile()
        return a
    }

    public func updateAccount(_ account: FinanceAccount) throws {
        try ensureWritable()
        guard let i = file.accounts.firstIndex(where: { $0.id == account.id }) else { throw LifeStoreError.notFound }
        file.accounts[i] = try normalized(account)
        try saveFile()
    }

    /// Removes the account with its transactions and holdings (the other halves of its transfers stay).
    public func deleteAccount(_ id: UUID) throws {
        try ensureWritable()
        guard file.accounts.contains(where: { $0.id == id }) else { throw LifeStoreError.notFound }
        let years = Set(transactions.filter { $0.accountId == id }.map(year))
        file.accounts.removeAll { $0.id == id }
        file.holdings.removeAll { $0.accountId == id }
        if file.settings.applePayAccount == id { file.settings.applePayAccount = nil }
        if file.settings.frogShopAccount == id {
            file.settings.frogShopAccount = nil
            file.settings.frogShopSince = nil
        }
        transactions.removeAll { $0.accountId == id }
        try dropPlans { p in p.fromAccountId == id || !self.file.holdings.contains { $0.id == p.holdingId } }
        let gone = Set(income.incomes.filter { $0.accountId == id }.map(\.id))
        if !gone.isEmpty {
            income.incomes.removeAll { gone.contains($0.id) }
            income.records.removeAll { gone.contains($0.incomeId) }
            try saveIncomeFile(notify: false)
        }
        try saveFile(notify: false)
        try saveYears(years)
        try reconcileIncome()
    }

    public func moveAccounts(_ ids: [UUID]) throws {
        try ensureWritable()
        let order = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        file.accounts = file.accounts.enumerated().sorted { a, b in
            (order[a.element.id] ?? ids.count + a.offset) < (order[b.element.id] ?? ids.count + b.offset)
        }.map(\.element)
        try saveFile()
    }

    private func normalized(_ draft: FinanceAccount) throws -> FinanceAccount {
        var a = draft
        a.name = a.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.name.isEmpty else { throw LifeStoreError.invalid("Give the account a name.") }
        if file.accounts.contains(where: { $0.id != a.id && $0.name.caseInsensitiveCompare(a.name) == .orderedSame }) {
            throw LifeStoreError.invalid("There is already an account called \(a.name).")
        }
        a.currency = try Self.currencyCode(a.currency)
        var seen = Set<String>()
        a.cards = a.cards.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        return a
    }

    static func currencyCode(_ text: String) throws -> String {
        let code = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.count == 3, code.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) }) else {
            throw LifeStoreError.invalid("Use a three-letter currency code, like EUR or USD.")
        }
        return code
    }

    // MARK: Transactions

    @discardableResult
    public func addTransaction(_ draft: FinanceTransaction) throws -> FinanceTransaction {
        try ensureWritable()
        let t = try insert(draft)
        try saveYears([year(t)])
        log([t])
        try reconcileIncome()
        return t
    }

    public func updateTransaction(_ t: FinanceTransaction) throws {
        try ensureWritable()
        guard let i = transactions.firstIndex(where: { $0.id == t.id }) else { throw LifeStoreError.notFound }
        guard file.accounts.contains(where: { $0.id == t.accountId }) else { throw LifeStoreError.notFound }
        let oldYear = year(transactions[i])
        var copy = t
        copy.payee = copy.payee.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.category = copy.category.trimmingCharacters(in: .whitespacesAndNewlines)
        transactions[i] = copy
        transactions = Self.sorted(transactions)
        try saveYears([oldYear, year(copy)])
        try reconcileIncome()
    }

    /// Deletes a transaction (both halves, for a transfer).
    public func deleteTransaction(_ id: UUID) throws {
        try ensureWritable()
        guard let t = transactions.first(where: { $0.id == id }) else { throw LifeStoreError.notFound }
        let gone = transactions.filter { $0.id == id || (t.transferId != nil && $0.transferId == t.transferId) }
        let ids = Set(gone.map(\.id))
        transactions.removeAll { ids.contains($0.id) }
        if let item = FrogShopFinance.itemId(t), !file.settings.frogShopDismissed.contains(item) {
            file.settings.frogShopDismissed.append(item)     // deleted by hand: the next sync must not bring it back
            try saveFile(notify: false)
        }
        try saveYears(Set(gone.map(year)))
        try reconcileIncome()
    }

    /// Money moved between two accounts. `receivedAmount` is what arrives (another currency); by default the same,
    /// or converted with the day's rates.
    public func addTransfer(from: UUID, to: UUID, amount: Decimal, receivedAmount: Decimal?, date: Date, notes: String) throws {
        try ensureWritable()
        guard from != to else { throw LifeStoreError.invalid("Choose two different accounts.") }
        guard amount > 0 else { throw LifeStoreError.invalid("Enter an amount above zero.") }
        guard let a = file.accounts.first(where: { $0.id == from }), let b = file.accounts.first(where: { $0.id == to }) else {
            throw LifeStoreError.notFound
        }
        let received: Decimal
        if let receivedAmount {
            received = receivedAmount
        } else if let converted = rates?.convert(amount, from: a.currency, to: b.currency) ?? (a.currency == b.currency ? amount : nil) {
            received = converted
        } else {
            throw LifeStoreError.invalid("Enter the amount received in \(b.currency).")
        }
        let link = UUID()
        let out = try insert(FinanceTransaction(accountId: a.id, date: date, amount: -amount, payee: "Transfer to \(b.name)",
                                                category: FinanceCategory.transfer, notes: notes, source: .transfer, transferId: link))
        let inn = try insert(FinanceTransaction(accountId: b.id, date: date, amount: received, payee: "Transfer from \(a.name)",
                                                category: FinanceCategory.transfer, notes: notes, source: .transfer, transferId: link))
        try saveYears([year(out), year(inn)])
    }

    /// Records the difference between the balance on file and the real one as a balance correction.
    public func setBalance(of accountId: UUID, to target: Decimal, on date: Date) throws {
        try ensureWritable()
        guard let a = file.accounts.first(where: { $0.id == accountId }) else { throw LifeStoreError.notFound }
        let diff = target - FinanceMath.balance(a, transactions, asOf: nil)
        guard diff != 0 else { return }
        let t = try insert(FinanceTransaction(accountId: a.id, date: date, amount: diff, payee: FinanceCategory.adjustment,
                                              category: FinanceCategory.adjustment, source: .adjustment))
        try saveYears([year(t)])
    }

    /// Files bank rows into an account, skipping those already imported. Rows in another currency are converted.
    public func importRows(_ rows: [FinanceImportRow], into accountId: UUID, source: FinanceSource) throws -> FinanceImportSummary {
        try ensureWritable()
        guard let a = file.accounts.first(where: { $0.id == accountId }) else { throw LifeStoreError.notFound }
        var known = Set(transactions.compactMap(\.externalId))
        known.formUnion(transactions.compactMap { $0.bankMatch?.externalId })
        var summary = FinanceImportSummary()
        var added: [FinanceTransaction] = []
        var matchedYears = Set<Int>()
        for row in rows {
            let externalId = "\(a.id.uuidString.prefix(8)):\(row.externalId)"
            if known.contains(externalId) || added.contains(where: { $0.externalId == externalId }) {
                summary.duplicates += 1
                continue
            }
            var amount = row.amount
            var notes = row.notes
            if let c = row.currency, c != a.currency {
                guard let converted = rates?.convert(row.amount, from: c, to: a.currency) else {
                    throw LifeStoreError.invalid("No exchange rate for \(c) yet. Open Finance while online, then import again.")
                }
                amount = converted
                notes = [notes, "\(SubscriptionMath.format(row.amount)) \(c)"].filter { !$0.isEmpty }.joined(separator: " · ")
            }
            if amount < 0, let i = planDebitIndex(forBankAmount: amount, date: row.date, accountId: a.id) {
                // The direct debit of an investment plan already recorded: the bank line confirms it.
                transactions[i].bankMatch = FinanceBankMatch(externalId: externalId, source: source, payee: row.payee,
                                                             amount: amount, date: row.date)
                known.insert(externalId)
                matchedYears.insert(year(transactions[i]))
                summary.matched += 1
                continue
            }
            if amount > 0, let i = frogShopSaleIndex(forBankAmount: amount, date: row.date, accountId: a.id) {
                transactions[i].bankMatch = FinanceBankMatch(externalId: externalId, source: source, payee: row.payee,
                                                             amount: amount, date: row.date)
                transactions[i].amount = amount        // what really arrived
                known.insert(externalId)
                matchedYears.insert(year(transactions[i]))
                summary.matched += 1
                continue
            }
            let category = row.category ?? FinanceMath.category(forPayee: row.payee, in: transactions + added) ?? ""
            added.append(try insert(FinanceTransaction(accountId: a.id, date: row.date, amount: amount, payee: row.payee,
                                                       category: category, notes: notes, source: source, externalId: externalId)))
        }
        summary.added = added.count
        if added.isEmpty && !matchedYears.isEmpty { try saveYears(matchedYears) }
        if !added.isEmpty {
            try saveYears(Set(added.map(year)).union(matchedYears))
            // A bank line that replaces a "Yes" payment was already counted once.
            let replacements = Set(try reconcileIncome())
            log(added.filter { !replacements.contains($0.id) })
        }
        return summary
    }

    /// Files the Apple Pay payments waiting in the inbox. Each goes to the account whose cards include the payment's
    /// card, else the chosen Apple Pay account, else the first account.
    public func ingestInbox() throws -> FinanceInboxResult {
        try ensureWritable()
        var result = FinanceInboxResult()
        let fm = FileManager.default
        let decoder = JSONFileStore.makeDecoder()
        var added: [FinanceTransaction] = []
        var done: [URL] = []
        for url in SectionFiles.jsonFiles(in: inboxDirectory) {
            guard let data = try? Data(contentsOf: url) else {
                result.waiting += 1          // not readable yet (locked): try again later
                continue
            }
            guard let entry = try? decoder.decode(FinanceInboxEntry.self, from: data),
                  let parsed = FinanceParse.amount(entry.amount) else {
                try? moveAside(url)
                result.unreadable += 1
                continue
            }
            let externalId = "applepay:\(entry.id.uuidString)"
            if transactions.contains(where: { $0.externalId == externalId }) {
                done.append(url)
                continue
            }
            guard let account = account(forCard: entry.card) else {
                result.waiting += 1
                continue
            }
            var amount = -abs(parsed.value)
            var notes = ""
            if let c = parsed.currency, c != account.currency {
                guard let converted = rates?.convert(amount, from: c, to: account.currency) else {
                    result.waiting += 1
                    continue
                }
                amount = converted
                notes = "Paid \(SubscriptionMath.format(abs(parsed.value))) \(c)"
            }
            let merchant = entry.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
            let category = FinanceMath.category(forPayee: merchant, in: transactions) ?? ""
            added.append(try insert(FinanceTransaction(accountId: account.id, date: entry.at, amount: amount,
                                                       payee: merchant.isEmpty ? "Apple Pay" : merchant, category: category,
                                                       notes: notes, source: .applePay, externalId: externalId)))
            done.append(url)
        }
        if !added.isEmpty {
            try saveYears(Set(added.map(year)))
            log(added)
        }
        for url in done { try? fm.removeItem(at: url) }
        result.added = added.count
        return result
    }

    private func account(forCard card: String) -> FinanceAccount? {
        let open = file.accounts.filter { !$0.archived }
        let key = card.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !key.isEmpty {
            if let exact = open.first(where: { $0.cards.contains { $0.lowercased() == key } }) { return exact }
            if let near = open.first(where: { $0.cards.contains { c in key.contains(c.lowercased()) || c.lowercased().contains(key) } }) {
                return near
            }
        }
        if let id = file.settings.applePayAccount, let a = open.first(where: { $0.id == id }) { return a }
        return open.first
    }

    private func moveAside(_ url: URL) throws {
        let fm = FileManager.default
        let dir = inboxDirectory.appendingPathComponent("Unreadable", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(url.lastPathComponent)
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.moveItem(at: url, to: target)
    }

    /// Each renewal the Subscriptions section logged becomes a payment on the subscription's account (matched by name),
    /// once, from the account's opening date on. Returns how many were added.
    @discardableResult
    public func recordSubscriptionPayments(_ events: [ActivityEvent], subscriptions: [SubscriptionItem]) throws -> Int {
        try ensureWritable()
        let subs = Dictionary(subscriptions.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { a, _ in a })
        let known = Set(transactions.compactMap(\.externalId))
        var added: [FinanceTransaction] = []
        for e in events where e.section == .subscriptions && e.kind == .spent {
            guard let value = e.value, let s = subs[e.itemId],
                  let name = s.paymentAccount?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let a = file.accounts.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }),
                  e.at >= a.openingDate else { continue }
            let externalId = "subscription:\(e.id.uuidString)"
            guard !known.contains(externalId) else { continue }
            guard let amount = s.currency == a.currency ? value : rates?.convert(value, from: s.currency, to: a.currency) else { continue }
            let notes = s.currency == a.currency ? "" : "\(SubscriptionMath.format(value)) \(s.currency)"
            added.append(try insert(FinanceTransaction(accountId: a.id, date: e.at, amount: -abs(amount), payee: s.name,
                                                       category: s.category.isEmpty ? FinanceCategory.subscriptions : s.category,
                                                       notes: notes, source: .subscription, externalId: externalId)))
        }
        if !added.isEmpty { try saveYears(Set(added.map(year))) }
        return added.count
    }

    func insert(_ draft: FinanceTransaction) throws -> FinanceTransaction {
        guard file.accounts.contains(where: { $0.id == draft.accountId }) else { throw LifeStoreError.notFound }
        var t = draft
        if transactions.contains(where: { $0.id == t.id }) { t.id = UUID() }
        t.payee = t.payee.trimmingCharacters(in: .whitespacesAndNewlines)
        t.category = t.category.trimmingCharacters(in: .whitespacesAndNewlines)
        let index = transactions.firstIndex { ($0.date, $0.id.uuidString) < (t.date, t.id.uuidString) } ?? transactions.endIndex
        transactions.insert(t, at: index)
        return t
    }

    // MARK: Categories, budgets, holdings, settings

    public func saveCategories(_ categories: [FinanceCategory]) throws {
        try ensureWritable()
        var seen = Set<String>()
        file.categories = categories.map {
            var c = $0
            c.name = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return c
        }.filter { !$0.name.isEmpty && seen.insert($0.name.lowercased()).inserted }
        try saveFile()
    }

    /// Sets (or with nil / zero removes) a category's monthly budget in euros.
    public func setBudget(_ category: String, monthly: Decimal?) throws {
        try ensureWritable()
        file.budgets.removeAll { $0.category == category }
        if let monthly, monthly > 0 { file.budgets.append(FinanceBudget(category: category, monthly: monthly)) }
        file.budgets.sort { $0.category.localizedCaseInsensitiveCompare($1.category) == .orderedAscending }
        try saveFile()
    }

    @discardableResult
    public func addHolding(_ draft: FinanceHolding) throws -> FinanceHolding {
        try ensureWritable()
        var h = try normalized(draft)
        if file.holdings.contains(where: { $0.id == h.id }) { h.id = UUID() }
        file.holdings.append(h)
        try saveFile()
        return h
    }

    public func updateHolding(_ holding: FinanceHolding) throws {
        try ensureWritable()
        guard let i = file.holdings.firstIndex(where: { $0.id == holding.id }) else { throw LifeStoreError.notFound }
        file.holdings[i] = try normalized(holding)
        try saveFile()
    }

    public func deleteHolding(_ id: UUID) throws {
        try ensureWritable()
        file.holdings.removeAll { $0.id == id }
        try dropPlans { $0.holdingId == id }
        try saveFile()
    }

    /// A market price for a holding (and its symbol, when it was found from the ISIN).
    public func applyQuote(_ quote: FinanceQuote, to holdingId: UUID) throws {
        try ensureWritable()
        guard let i = file.holdings.firstIndex(where: { $0.id == holdingId }) else { throw LifeStoreError.notFound }
        file.holdings[i].price = quote.price
        file.holdings[i].currency = quote.currency
        file.holdings[i].priceAt = quote.at ?? now()
        if file.holdings[i].ticker.isEmpty { file.holdings[i].ticker = quote.symbol }
        try saveFile()
    }

    private func normalized(_ draft: FinanceHolding) throws -> FinanceHolding {
        var h = draft
        h.name = h.name.trimmingCharacters(in: .whitespacesAndNewlines)
        h.ticker = h.ticker.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        h.isin = h.isin.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if h.name.isEmpty { h.name = h.ticker.isEmpty ? h.isin : h.ticker }
        guard !h.name.isEmpty else { throw LifeStoreError.invalid("Give the holding a name, ticker or ISIN.") }
        guard h.units >= 0 else { throw LifeStoreError.invalid("Units can't be negative.") }
        guard file.accounts.contains(where: { $0.id == h.accountId }) else { throw LifeStoreError.notFound }
        h.currency = try Self.currencyCode(h.currency)
        return h
    }

    public func updateSettings(_ change: @Sendable (inout FinanceSettings) -> Void) throws {
        try ensureWritable()
        change(&file.settings)
        try saveFile()
    }

    // MARK: Rates and net worth

    public func setRates(_ new: FinanceRates) throws {
        try ensureWritable()
        rates = new
        try Self.write(new, to: directory.appendingPathComponent("rates.json"))
        listeners.send(current)
    }

    /// Today's net worth (FrogShop inventory included when given), kept as the day's point in `networth.json`.
    @discardableResult
    public func recordNetWorth(inventory: InventoryValue?, derived: [FinanceDerivedAsset] = []) throws -> NetWorth {
        try ensureWritable()
        let at = now()
        let nw = FinanceMath.netWorth(accounts: file.accounts, transactions: transactions, holdings: file.holdings, rates: rates,
                                      inventory: inventory, derived: file.settings.counted(derived), asOf: nil)
        let point = NetWorthPoint(day: FinanceDates.dayKey(at, calendar), total: nw.total, assets: nw.assets,
                                  liabilities: nw.liabilities, inventory: nw.inventory)
        if let i = history.firstIndex(where: { $0.day == point.day }) {
            guard history[i] != point else { return nw }
            history[i] = point
        } else {
            history.append(point)
            history.sort { $0.day < $1.day }
        }
        try Self.write(NetWorthHistoryFile(points: history), to: directory.appendingPathComponent("networth.json"))
        listeners.send(current)
        return nw
    }

    // MARK: Files

    func year(_ t: FinanceTransaction) -> Int { calendar.component(.year, from: t.date) }

    static func sorted(_ list: [FinanceTransaction]) -> [FinanceTransaction] {
        list.sorted { ($0.date, $0.id.uuidString) > ($1.date, $1.id.uuidString) }
    }

    func saveFile(notify: Bool = true) throws {
        try Self.write(file, to: directory.appendingPathComponent("finance.json"))
        if notify { listeners.send(current) }
    }

    func saveYears(_ years: Set<Int>) throws {
        let fm = FileManager.default
        for y in years.sorted() {
            let url = transactionsDirectory.appendingPathComponent(String(format: "%04d.json", y))
            // Oldest first inside a file: appending keeps diffs small.
            let list = transactions.filter { year($0) == y }.reversed()
            if list.isEmpty {
                if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            } else {
                try Self.write(FinanceTransactionsFile(transactions: Array(list)), to: url)
            }
        }
        listeners.send(current)
    }

    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONFileStore.makeEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtection])
    }

    /// Spending and income go to `activity.jsonl` (subscriptions log their own; transfers aren't spending).
    func log(_ list: [FinanceTransaction]) {
        let currencies = Dictionary(uniqueKeysWithValues: file.accounts.map { ($0.id, $0.currency) })
        let events = list.filter { !$0.source.isMovement && $0.source != .subscription && $0.amount != 0 }.map { t -> ActivityEvent in
            let currency = currencies[t.accountId] ?? "EUR"
            let eur = currency == "EUR" ? t.amount : rates?.toEUR(t.amount, currency)
            return ActivityEvent(section: .finance, kind: t.amount < 0 ? .spent : .received, itemId: t.id.uuidString,
                                 title: t.payee, at: t.date, value: abs(eur ?? t.amount))
        }
        try? activity.append(events)
    }
}

public extension ActivityKind {
    static let received = ActivityKind(rawValue: "received")
}
