import Foundation

// FrogShop sales as Finance income. When Finance Settings names an account ("FrogShop sales go to"), every sale in the
// Shop's offline mirror (an item marked sold: `stato = venduto` in the trash since `cestinato_il`, amount from
// `oggetto.prezzo_finale` or the sold listing's `prezzo_finale`) becomes one income transaction on that account:
//   externalId "frogshop-sale:<item id>", source .frogshop, payee = item title, category "FrogShop", date = sale date.
// Only sales from the day the link was switched on count. The transaction follows the Shop: a new price changes the
// amount, a sale undone (item back in the inventory) removes it; deleting the sold item from the trash keeps it. A bank statement line for the same
// money (same account, within 5 % or 50 cents, ±3 days) is folded into the sale instead of being counted twice.

/// One sale as the Shop knows it.
public struct FrogShopSale: Equatable, Sendable {
    public var itemId: Int
    public var title: String
    public var soldAt: Date
    /// In euros; nil when no amount was entered.
    public var amount: Decimal?

    public init(itemId: Int, title: String, soldAt: Date, amount: Decimal?) {
        self.itemId = itemId
        self.title = title
        self.soldAt = soldAt
        self.amount = amount
    }
}

/// Every sale in the Shop's copy, plus which items exist (to tell "undone" from "not in this copy").
public struct FrogShopSalesFeed: Equatable, Sendable {
    /// Oldest first.
    public var sales: [FrogShopSale]
    /// Every server-numbered item in the copy, sold or not.
    public var itemIds: Set<Int>
    /// The copy holds every row: an item missing from it was deleted.
    public var complete: Bool

    public init(sales: [FrogShopSale], itemIds: Set<Int>, complete: Bool) {
        self.sales = sales
        self.itemIds = itemIds
        self.complete = complete
    }

    /// From what the Shop shows (pending changes included). Items made here and not numbered by the server yet, and
    /// merged items, are left out.
    public static func from(_ snapshot: ShopSnapshot) -> FrogShopSalesFeed {
        var sales: [FrogShopSale] = []
        var ids = Set<Int>()
        for item in snapshot.items.values where item.id > 0 && !item.isMerged {
            ids.insert(item.id)
            guard item.isSold, let at = ShopDate.parse(item.trashedAt) else { continue }
            sales.append(FrogShopSale(itemId: item.id, title: item.title, soldAt: at,
                                      amount: ShopActivity.saleAmount(item, in: snapshot)))
        }
        sales.sort { ($0.soldAt, $0.itemId) < ($1.soldAt, $1.itemId) }
        return FrogShopSalesFeed(sales: sales, itemIds: ids, complete: snapshot.complete)
    }
}

public struct FrogShopSyncResult: Equatable, Sendable {
    public var added = 0
    public var updated = 0
    public var removed = 0
    /// Sales that took over a bank line already on file.
    public var matched = 0
    /// Sales without an amount yet (or without an exchange rate for the account's currency).
    public var waiting = 0

    public init() {}

    public var changed: Bool { added + updated + removed + matched > 0 }
}

/// FrogShop figures for the Finance screens only (never Today, widgets or notifications).
public struct FrogShopSalesSummary: Equatable, Sendable {
    public var monthCount = 0
    /// In euros.
    public var monthTotal: Decimal = 0
    public var totalCount = 0
    public var total: Decimal = 0
    public var since: Date?
    public var missingRates: [String] = []
}

public enum FrogShopFinance {
    public static let category = "FrogShop"
    public static let externalPrefix = "frogshop-sale:"
    /// A bank line may be this many days from the sale, either side.
    public static let matchDays = 3
    public static let tolerancePercent: Decimal = 5
    public static let minimumTolerance: Decimal = Decimal(string: "0.50")!

    public static let categoryDefinition = FinanceCategory(name: category, symbol: "shippingbox.fill", colorHex: "#30D158", income: true)

    public static func externalId(_ itemId: Int) -> String { "\(externalPrefix)\(itemId)" }

    /// The Shop item a transaction records the sale of.
    public static func itemId(_ t: FinanceTransaction) -> Int? {
        guard t.source == .frogshop, let ext = t.externalId, ext.hasPrefix(externalPrefix) else { return nil }
        return Int(ext.dropFirst(externalPrefix.count))
    }

    /// Is this bank line (money in) the sale's money?
    public static func matches(bankAmount: Decimal, bankDate: Date, saleAmount: Decimal, saleDate: Date, calendar: Calendar) -> Bool {
        guard bankAmount > 0, saleAmount > 0 else { return false }
        let gap = abs(IncomeDay.of(saleDate, calendar).days(to: IncomeDay.of(bankDate, calendar), calendar))
        guard gap <= matchDays else { return false }
        let tolerance = max(minimumTolerance, saleAmount * tolerancePercent / 100)
        return abs(bankAmount - saleAmount) <= tolerance
    }

    /// Sales recorded in `month`, and since the link was switched on, in euros.
    public static func summary(_ s: FinanceSnapshot, month: DateInterval) -> FrogShopSalesSummary {
        var out = FrogShopSalesSummary()
        out.since = s.file.settings.frogShopSince
        let currencies = Dictionary(s.file.accounts.map { ($0.id, $0.currency) }, uniquingKeysWith: { a, _ in a })
        var missing = Set<String>()
        for t in s.transactions where t.source == .frogshop {
            if let since = out.since, t.date < since { continue }
            guard let currency = currencies[t.accountId] else { continue }
            guard let eur = currency == "EUR" ? t.amount : s.rates?.toEUR(t.amount, currency) else {
                missing.insert(currency)
                continue
            }
            out.totalCount += 1
            out.total += eur
            if month.contains(t.date) {
                out.monthCount += 1
                out.monthTotal += eur
            }
        }
        out.total = FinanceMath.round(out.total)
        out.monthTotal = FinanceMath.round(out.monthTotal)
        out.missingRates = missing.sorted()
        return out
    }
}

public extension FinanceStore {
    /// Switches the link on (an account), moves it to another account, or switches it off (nil). Switching on stores
    /// the start of today as the cutoff; moving keeps it and moves the sales not confirmed by a bank line. Switching
    /// off keeps what was recorded.
    func setFrogShopAccount(_ id: UUID?) throws {
        try ensureWritable()
        var years = Set<Int>()
        if let id {
            guard file.accounts.contains(where: { $0.id == id }) else { throw LifeStoreError.notFound }
            if let old = file.settings.frogShopAccount, file.settings.frogShopSince != nil {
                if old != id {
                    for i in transactions.indices where transactions[i].accountId == old && transactions[i].bankMatch == nil
                        && FrogShopFinance.itemId(transactions[i]) != nil {
                        transactions[i].accountId = id      // the amount is converted by the next sync if the currency differs
                        years.insert(year(transactions[i]))
                    }
                }
            } else {
                file.settings.frogShopSince = calendar.startOfDay(for: now())
                file.settings.frogShopDismissed = []
            }
            file.settings.frogShopAccount = id
            if !file.categories.contains(where: { $0.name.caseInsensitiveCompare(FrogShopFinance.category) == .orderedSame }) {
                file.categories.append(FrogShopFinance.categoryDefinition)
            }
        } else {
            file.settings.frogShopAccount = nil
            file.settings.frogShopSince = nil
        }
        try saveFile(notify: years.isEmpty)
        if !years.isEmpty { try saveYears(years) }
    }

    /// Brings the FrogShop transactions in step with the Shop's sales. Safe to call as often as wanted: each sale has
    /// exactly one transaction, keyed by its item id.
    @discardableResult
    func syncFrogShop(_ feed: FrogShopSalesFeed) throws -> FrogShopSyncResult {
        try ensureWritable()
        var result = FrogShopSyncResult()
        let settings = file.settings
        guard let accountId = settings.frogShopAccount, let since = settings.frogShopSince else { return result }
        let sales = Dictionary(feed.sales.map { ($0.itemId, $0) }, uniquingKeysWith: { a, _ in a })
        let currencies = Dictionary(file.accounts.map { ($0.id, $0.currency) }, uniquingKeysWith: { a, _ in a })
        func native(_ eur: Decimal, on account: UUID) -> Decimal? {
            guard let currency = currencies[account] else { return nil }
            return currency == "EUR" ? eur : rates?.convert(eur, from: "EUR", to: currency)
        }
        var years = Set<Int>()
        var remove = Set<UUID>()
        var recorded = Set<Int>()

        // What is on file: follow the Shop.
        for i in transactions.indices {
            let t = transactions[i]
            guard let item = FrogShopFinance.itemId(t) else { continue }
            let duplicate = !recorded.insert(item).inserted
            let sale = sales[item]
            // Only a sale undone (the item is back, not sold) takes the money away. A sold item deleted from the
            // trash is gone from the copy because Andrea emptied the trash once paid: the income stays.
            let gone = sale == nil && feed.itemIds.contains(item)
            if duplicate || gone {
                years.insert(year(t))
                if let bank = t.bankMatch {
                    transactions[i] = Self.bankLine(t, bank, category: FinanceMath.category(forPayee: bank.payee, in: transactions))
                    years.insert(year(transactions[i]))
                } else {
                    remove.insert(t.id)
                }
                result.removed += 1
                continue
            }
            guard let sale else { continue }       // not in an incomplete copy: leave it
            var copy = t
            copy.payee = sale.title.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.date = sale.soldAt
            if t.bankMatch == nil, let eur = sale.amount, eur > 0, let value = native(eur, on: t.accountId) {
                copy.amount = value
            }
            if copy != t {
                years.formUnion([year(t), year(copy)])
                transactions[i] = copy
                result.updated += 1
            }
        }
        transactions.removeAll { remove.contains($0.id) }

        // New sales since the cutoff.
        let dismissed = Set(settings.frogShopDismissed)
        let incomeLinked = Set(income.records.compactMap(\.transactionId))
        var added: [FinanceTransaction] = []
        if file.accounts.contains(where: { $0.id == accountId }) {
            for sale in feed.sales where !recorded.contains(sale.itemId) && !dismissed.contains(sale.itemId) && sale.soldAt >= since {
                guard let eur = sale.amount, eur > 0, let value = native(eur, on: accountId) else {
                    result.waiting += 1
                    continue
                }
                let title = sale.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if let i = adoptableBankLine(amount: value, date: sale.soldAt, accountId: accountId, excluding: incomeLinked) {
                    let line = transactions[i]
                    years.insert(year(line))
                    var t = line
                    t.bankMatch = FinanceBankMatch(externalId: line.externalId ?? "", source: line.source, payee: line.payee,
                                                   amount: line.amount, date: line.date)
                    t.source = .frogshop
                    t.externalId = FrogShopFinance.externalId(sale.itemId)
                    t.payee = title.isEmpty ? "FrogShop sale" : title
                    t.category = FrogShopFinance.category
                    t.date = sale.soldAt
                    transactions[i] = t
                    years.insert(year(t))
                    result.matched += 1
                } else {
                    added.append(try insert(FinanceTransaction(accountId: accountId, date: sale.soldAt, amount: value,
                                                               payee: title.isEmpty ? "FrogShop sale" : title,
                                                               category: FrogShopFinance.category, source: .frogshop,
                                                               externalId: FrogShopFinance.externalId(sale.itemId))))
                    result.added += 1
                }
                recorded.insert(sale.itemId)
            }
        }
        years.formUnion(added.map(year))
        guard result.changed else { return result }
        transactions = Self.sorted(transactions)
        try saveYears(years)
        try reconcileIncome()       // a bank line given back by an undone sale may be someone's salary
        return result
    }
}

extension FinanceStore {
    /// The unconfirmed FrogShop sale on this account whose money a bank line is (closest day, then closest amount).
    func frogShopSaleIndex(forBankAmount amount: Decimal, date: Date, accountId: UUID) -> Int? {
        var best: (index: Int, score: (Int, Decimal))?
        for (i, t) in transactions.enumerated() where t.accountId == accountId && t.bankMatch == nil
            && FrogShopFinance.itemId(t) != nil {
            guard FrogShopFinance.matches(bankAmount: amount, bankDate: date, saleAmount: t.amount, saleDate: t.date,
                                          calendar: calendar) else { continue }
            let score = (abs(IncomeDay.of(t.date, calendar).days(to: IncomeDay.of(date, calendar), calendar)), abs(t.amount - amount))
            if best == nil || score < best!.score { best = (i, score) }
        }
        return best?.index
    }

    /// An imported bank line (money in, not already someone's salary or sale) that is this sale's money.
    func adoptableBankLine(amount: Decimal, date: Date, accountId: UUID, excluding linked: Set<UUID>) -> Int? {
        var best: (index: Int, score: (Int, Decimal))?
        for (i, t) in transactions.enumerated() where t.accountId == accountId && (t.source == .csv || t.source == .ofx)
            && !linked.contains(t.id) {
            guard FrogShopFinance.matches(bankAmount: t.amount, bankDate: t.date, saleAmount: amount, saleDate: date,
                                          calendar: calendar) else { continue }
            let score = (abs(IncomeDay.of(date, calendar).days(to: IncomeDay.of(t.date, calendar), calendar)), abs(t.amount - amount))
            if best == nil || score < best!.score { best = (i, score) }
        }
        return best?.index
    }

    /// The sale is gone: what stays is the bank's own line, as it was imported.
    static func bankLine(_ t: FinanceTransaction, _ bank: FinanceBankMatch, category: String?) -> FinanceTransaction {
        var out = t
        out.source = bank.source
        out.externalId = bank.externalId
        out.payee = bank.payee
        out.amount = bank.amount
        out.date = bank.date
        out.category = category ?? ""
        out.bankMatch = nil
        return out
    }
}
