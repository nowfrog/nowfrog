import Foundation

// Finance (design §6, §13): accounts each in its own currency, transactions, holdings, budgets, net worth in EUR.
// Files in `Documents/Finance/` (private: written with complete file protection, never indexed outside the app):
//   finance.json              accounts, categories, budgets, holdings, settings
//   Transactions/<year>.json  transactions by the year of their date
//   rates.json                the ECB reference rates of the day (units per euro)
//   networth.json             one net-worth point per day
//   Inbox/<id>.json           Apple Pay payments from the Shortcuts automation, waiting to be filed
//   income.json               expected income (salary…) and what happened to each occurrence
//   plans.json                investment plans (monthly ETF purchases), their executions and broker corrections
//   activity.jsonl            money spent / received, for statistics

public enum FinanceAccountKind: String, Codable, CaseIterable, Sendable {
    case bank, card, cash, wallet, savings, investment, property, loan, creditCard, other

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = FinanceAccountKind(rawValue: raw) ?? .other
    }

    public var label: String {
        switch self {
        case .bank: return "Bank"
        case .card: return "Card"
        case .cash: return "Cash"
        case .wallet: return "Wallet"
        case .savings: return "Savings"
        case .investment: return "Investments"
        case .property: return "Property"
        case .loan: return "Loan"
        case .creditCard: return "Credit Card"
        case .other: return "Other"
        }
    }

    public var symbol: String {
        switch self {
        case .bank: return "building.columns.fill"
        case .card: return "creditcard.fill"
        case .cash: return "banknote.fill"
        case .wallet: return "wallet.bifold.fill"
        case .savings: return "banknote.fill"
        case .investment: return "chart.line.uptrend.xyaxis"
        case .property: return "house.fill"
        case .loan: return "doc.text.fill"
        case .creditCard: return "creditcard.trianglebadge.exclamationmark"
        case .other: return "square.stack.fill"
        }
    }

    /// Shown under Liabilities (its balance is normally negative).
    public var isLiability: Bool { self == .loan || self == .creditCard }
}

public struct FinanceAccount: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var kind: FinanceAccountKind
    /// ISO 4217, upper case. The account's transactions are in this currency.
    public var currency: String
    /// The balance on `openingDate` (negative for what is owed).
    public var openingBalance: Decimal
    public var openingDate: Date
    /// Apple Pay card names (as Shortcuts reports them) that pay from this account.
    public var cards: [String]
    public var colorHex: String
    public var archived: Bool
    public var notes: String

    public init(id: UUID = UUID(), name: String, kind: FinanceAccountKind, currency: String = "EUR", openingBalance: Decimal = 0,
                openingDate: Date, cards: [String] = [], colorHex: String = "#34C759", archived: Bool = false, notes: String = "") {
        self.id = id
        self.name = name
        self.kind = kind
        self.currency = currency
        self.openingBalance = openingBalance
        self.openingDate = openingDate
        self.cards = cards
        self.colorHex = colorHex
        self.archived = archived
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, currency, openingBalance, openingDate, cards, colorHex, archived, notes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decodeIfPresent(FinanceAccountKind.self, forKey: .kind) ?? .other
        currency = try c.decodeIfPresent(String.self, forKey: .currency)?.uppercased() ?? "EUR"
        openingBalance = try c.decodeIfPresent(Decimal.self, forKey: .openingBalance) ?? 0
        openingDate = try c.decodeIfPresent(Date.self, forKey: .openingDate) ?? Date(timeIntervalSince1970: 0)
        cards = try c.decodeIfPresent([String].self, forKey: .cards) ?? []
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex) ?? "#34C759"
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }
}

/// Where a transaction came from.
public enum FinanceSource: String, Codable, Sendable, CaseIterable {
    case manual, applePay, csv, ofx, subscription, transfer, adjustment
    /// A FrogShop sale, recorded and kept in step by the Shop link (see FinanceFrogShop.swift).
    case frogshop

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = FinanceSource(rawValue: raw) ?? .manual
    }

    /// Transfers and balance corrections move money around; they are neither spending nor income.
    public var isMovement: Bool { self == .transfer || self == .adjustment }

    public var label: String {
        switch self {
        case .manual: return "Manual"
        case .applePay: return "Apple Pay"
        case .csv: return "CSV import"
        case .ofx: return "OFX import"
        case .subscription: return "Subscription"
        case .transfer: return "Transfer"
        case .adjustment: return "Balance correction"
        case .frogshop: return "FrogShop sale"
        }
    }
}

public struct FinanceTransaction: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var accountId: UUID
    public var date: Date
    /// In the account's currency; negative = money out.
    public var amount: Decimal
    public var payee: String
    public var category: String
    public var notes: String
    public var source: FinanceSource
    /// The import's own id (OFX FITID, CSV row key, Apple Pay inbox id, subscription event id), to skip duplicates.
    public var externalId: String?
    /// Both halves of a transfer share it.
    public var transferId: UUID?
    /// A FrogShop sale the bank statement confirmed: the bank line, folded into the sale instead of counted twice.
    public var bankMatch: FinanceBankMatch?

    public init(id: UUID = UUID(), accountId: UUID, date: Date, amount: Decimal, payee: String, category: String = "",
                notes: String = "", source: FinanceSource = .manual, externalId: String? = nil, transferId: UUID? = nil,
                bankMatch: FinanceBankMatch? = nil) {
        self.id = id
        self.accountId = accountId
        self.date = date
        self.amount = amount
        self.payee = payee
        self.category = category
        self.notes = notes
        self.source = source
        self.externalId = externalId
        self.transferId = transferId
        self.bankMatch = bankMatch
    }

    private enum CodingKeys: String, CodingKey {
        case id, accountId, date, amount, payee, category, notes, source, externalId, transferId, bankMatch
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        accountId = try c.decode(UUID.self, forKey: .accountId)
        date = try c.decode(Date.self, forKey: .date)
        amount = try c.decode(Decimal.self, forKey: .amount)
        payee = try c.decodeIfPresent(String.self, forKey: .payee) ?? ""
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        source = try c.decodeIfPresent(FinanceSource.self, forKey: .source) ?? .manual
        externalId = try c.decodeIfPresent(String.self, forKey: .externalId)
        transferId = try c.decodeIfPresent(UUID.self, forKey: .transferId)
        bankMatch = try? c.decodeIfPresent(FinanceBankMatch.self, forKey: .bankMatch)
    }
}

/// The bank statement line a FrogShop sale was matched with, kept whole so it comes back if the sale is undone and
/// so importing the same statement again skips it.
public struct FinanceBankMatch: Codable, Equatable, Hashable, Sendable {
    /// The imported line's external id (as `importRows` writes it).
    public var externalId: String
    public var source: FinanceSource
    public var payee: String
    /// In the account's currency.
    public var amount: Decimal
    public var date: Date

    public init(externalId: String, source: FinanceSource, payee: String, amount: Decimal, date: Date) {
        self.externalId = externalId
        self.source = source
        self.payee = payee
        self.amount = amount
        self.date = date
    }
}

/// An ETF or share held in an investment account; valued at its last known market price.
public struct FinanceHolding: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var accountId: UUID
    public var name: String
    /// Market symbol as the price source knows it ("VWCE.DE"); found from the ISIN when empty.
    public var ticker: String
    public var isin: String
    public var units: Decimal
    /// Last known price per unit, in `currency`.
    public var price: Decimal?
    public var currency: String
    public var priceAt: Date?
    /// What was paid in total, in `currency` (optional, for gain/loss).
    public var costBasis: Decimal?

    public init(id: UUID = UUID(), accountId: UUID, name: String, ticker: String, isin: String, units: Decimal, price: Decimal?,
                currency: String, priceAt: Date?, costBasis: Decimal? = nil) {
        self.id = id
        self.accountId = accountId
        self.name = name
        self.ticker = ticker
        self.isin = isin
        self.units = units
        self.price = price
        self.currency = currency
        self.priceAt = priceAt
        self.costBasis = costBasis
    }

    public var value: Decimal? { price.map { $0 * units } }
}

public struct FinanceCategory: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var name: String
    public var symbol: String
    public var colorHex: String
    public var income: Bool
    public var id: String { name }

    public init(name: String, symbol: String, colorHex: String, income: Bool = false) {
        self.name = name
        self.symbol = symbol
        self.colorHex = colorHex
        self.income = income
    }

    /// Spending without a category is grouped under this name.
    public static let uncategorized = "Uncategorized"
    public static let transfer = "Transfer"
    public static let adjustment = "Balance correction"
    public static let subscriptions = "Subscriptions"

    public static let defaults: [FinanceCategory] = [
        FinanceCategory(name: "Groceries", symbol: "cart.fill", colorHex: "#34C759"),
        FinanceCategory(name: "Eating out", symbol: "fork.knife", colorHex: "#FF9F0A"),
        FinanceCategory(name: "Transport", symbol: "car.fill", colorHex: "#3D7BFF"),
        FinanceCategory(name: "Home", symbol: "house.fill", colorHex: "#A2845E"),
        FinanceCategory(name: "Bills", symbol: "bolt.fill", colorHex: "#FFD60A"),
        FinanceCategory(name: "Shopping", symbol: "bag.fill", colorHex: "#FF6FAE"),
        FinanceCategory(name: "Health", symbol: "cross.case.fill", colorHex: "#FF453A"),
        FinanceCategory(name: "Entertainment", symbol: "film.fill", colorHex: "#BF5AF2"),
        FinanceCategory(name: "Travel", symbol: "airplane", colorHex: "#30B0C7"),
        FinanceCategory(name: subscriptions, symbol: "repeat", colorHex: "#FF9F0A"),
        FinanceCategory(name: "Gifts", symbol: "gift.fill", colorHex: "#FF6FAE"),
        FinanceCategory(name: "Other", symbol: "ellipsis.circle.fill", colorHex: "#8E8E93"),
        FinanceCategory(name: "Salary", symbol: "briefcase.fill", colorHex: "#34C759", income: true),
        FinanceCategory(name: "Sales", symbol: "tag.fill", colorHex: "#8E5CF0", income: true),
        FinanceCategory(name: "Refunds", symbol: "arrow.uturn.backward", colorHex: "#30B0C7", income: true),
        FinanceCategory(name: "Other income", symbol: "plus.circle.fill", colorHex: "#5E5CE6", income: true),
    ]
}

/// A monthly limit for a category, in euros.
public struct FinanceBudget: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var category: String
    public var monthly: Decimal
    public var id: String { category }

    public init(category: String, monthly: Decimal) {
        self.category = category
        self.monthly = monthly
    }
}

public struct FinanceSettings: Codable, Equatable, Sendable {
    /// Where Apple Pay payments go when their card matches no account.
    public var applePayAccount: UUID?
    /// "Did your salary arrive?" notifications show the amount (off: the lock screen shows no money).
    public var incomeAmountsInNotifications: Bool
    /// FrogShop sales go to this account as income (nil: the link is off).
    public var frogShopAccount: UUID?
    /// Start of the day the link was switched on: earlier sales are never recorded.
    public var frogShopSince: Date?
    /// Shop items whose sale transaction was deleted here by hand: not recorded again.
    public var frogShopDismissed: [Int]
    /// "Allow Siri & Claude to read amounts": off, Siri and Shortcuts get counts only (and only on an unlocked phone).
    public var assistantAmounts: Bool
    /// Today's Finance lines (investment plans) show amounts and units (off: names only).
    public var amountsInToday: Bool
    /// "Other assets" rows worked out from other sections (`FinanceDerivedAsset.id`) left out of net worth.
    public var excludedDerivedAssets: [String]

    public init(applePayAccount: UUID? = nil, incomeAmountsInNotifications: Bool = false, frogShopAccount: UUID? = nil,
                frogShopSince: Date? = nil, frogShopDismissed: [Int] = [], assistantAmounts: Bool = false,
                amountsInToday: Bool = false, excludedDerivedAssets: [String] = []) {
        self.applePayAccount = applePayAccount
        self.incomeAmountsInNotifications = incomeAmountsInNotifications
        self.frogShopAccount = frogShopAccount
        self.frogShopSince = frogShopSince
        self.frogShopDismissed = frogShopDismissed
        self.assistantAmounts = assistantAmounts
        self.amountsInToday = amountsInToday
        self.excludedDerivedAssets = excludedDerivedAssets
    }

    private enum CodingKeys: String, CodingKey {
        case applePayAccount, incomeAmountsInNotifications, frogShopAccount, frogShopSince, frogShopDismissed, assistantAmounts
        case amountsInToday, excludedDerivedAssets
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        applePayAccount = try c.decodeIfPresent(UUID.self, forKey: .applePayAccount)
        incomeAmountsInNotifications = try c.decodeIfPresent(Bool.self, forKey: .incomeAmountsInNotifications) ?? false
        frogShopAccount = try c.decodeIfPresent(UUID.self, forKey: .frogShopAccount)
        frogShopSince = try c.decodeIfPresent(Date.self, forKey: .frogShopSince)
        frogShopDismissed = try c.decodeIfPresent([Int].self, forKey: .frogShopDismissed) ?? []
        assistantAmounts = try c.decodeIfPresent(Bool.self, forKey: .assistantAmounts) ?? false
        amountsInToday = try c.decodeIfPresent(Bool.self, forKey: .amountsInToday) ?? false
        excludedDerivedAssets = try c.decodeIfPresent([String].self, forKey: .excludedDerivedAssets) ?? []
    }

    /// Whether a derived "Other assets" row counts in net worth (on unless switched off).
    public func counts(_ derivedID: String) -> Bool { !excludedDerivedAssets.contains(derivedID) }

    public mutating func setCounts(_ derivedID: String, _ on: Bool) {
        var set = Set(excludedDerivedAssets)
        if on { set.remove(derivedID) } else { set.insert(derivedID) }
        excludedDerivedAssets = set.sorted()
    }

    /// The rows that count.
    public func counted(_ derived: [FinanceDerivedAsset]) -> [FinanceDerivedAsset] { derived.filter { counts($0.id) } }
}

/// `Finance/finance.json`
public struct FinanceFile: Codable, Equatable, Sendable {
    public var accounts: [FinanceAccount]
    public var categories: [FinanceCategory]
    public var budgets: [FinanceBudget]
    public var holdings: [FinanceHolding]
    public var settings: FinanceSettings

    public init(accounts: [FinanceAccount] = [], categories: [FinanceCategory] = FinanceCategory.defaults,
                budgets: [FinanceBudget] = [], holdings: [FinanceHolding] = [], settings: FinanceSettings = FinanceSettings()) {
        self.accounts = accounts
        self.categories = categories
        self.budgets = budgets
        self.holdings = holdings
        self.settings = settings
    }

    private enum CodingKeys: String, CodingKey { case accounts, categories, budgets, holdings, settings }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accounts = try c.decodeIfPresent([FinanceAccount].self, forKey: .accounts) ?? []
        categories = try c.decodeIfPresent([FinanceCategory].self, forKey: .categories) ?? FinanceCategory.defaults
        budgets = try c.decodeIfPresent([FinanceBudget].self, forKey: .budgets) ?? []
        holdings = try c.decodeIfPresent([FinanceHolding].self, forKey: .holdings) ?? []
        settings = try c.decodeIfPresent(FinanceSettings.self, forKey: .settings) ?? FinanceSettings()
    }
}

/// `Finance/Transactions/<year>.json`
public struct FinanceTransactionsFile: Codable, Equatable, Sendable {
    public var transactions: [FinanceTransaction]
    public init(transactions: [FinanceTransaction]) { self.transactions = transactions }
}

/// The ECB euro reference rates of one day: how many units of each currency one euro buys.
public struct FinanceRates: Codable, Equatable, Sendable {
    /// The ECB's date ("2026-12-08").
    public var day: String
    public var perEUR: [String: Decimal]
    public var fetchedAt: Date

    public init(day: String, perEUR: [String: Decimal], fetchedAt: Date) {
        self.day = day
        self.perEUR = Dictionary(perEUR.map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        self.fetchedAt = fetchedAt
    }

    func rate(_ currency: String) -> Decimal? {
        let code = currency.uppercased()
        if code == "EUR" { return 1 }
        guard let r = perEUR[code], r > 0 else { return nil }
        return r
    }

    /// The amount in euros, rounded to the cent; nil without a rate.
    public func toEUR(_ amount: Decimal, _ currency: String) -> Decimal? {
        exactEUR(amount, currency).map { FinanceMath.round($0) }
    }

    func exactEUR(_ amount: Decimal, _ currency: String) -> Decimal? {
        guard let r = rate(currency) else { return nil }
        return r == 1 ? amount : amount / r
    }

    /// From one currency to another through the euro, rounded to the cent.
    public func convert(_ amount: Decimal, from: String, to: String) -> Decimal? {
        if from.uppercased() == to.uppercased() { return amount }
        guard let a = rate(from), let b = rate(to) else { return nil }
        return FinanceMath.round(amount / a * b)
    }

    /// Euros per unit (the Subscriptions section's form), six decimals.
    public var eurPerUnit: [String: Decimal] {
        var out = perEUR.compactMapValues { $0 > 0 ? FinanceMath.round(1 / $0, scale: 6) : nil }
        out["EUR"] = 1
        return out
    }
}

/// `Finance/networth.json`: one point per day (the last of the day wins).
public struct NetWorthPoint: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// "2026-12-09" in the phone's calendar.
    public var day: String
    public var total: Decimal
    public var assets: Decimal
    public var liabilities: Decimal
    /// The FrogShop inventory part of `assets`, when the Shop had been synced.
    public var inventory: Decimal?
    public var id: String { day }

    public init(day: String, total: Decimal, assets: Decimal, liabilities: Decimal, inventory: Decimal?) {
        self.day = day
        self.total = total
        self.assets = assets
        self.liabilities = liabilities
        self.inventory = inventory
    }
}

public struct NetWorthHistoryFile: Codable, Equatable, Sendable {
    public var points: [NetWorthPoint]
    public init(points: [NetWorthPoint]) { self.points = points }
}

/// Everything the Finance screens show, at once.
public struct FinanceSnapshot: Equatable, Sendable {
    public var file: FinanceFile
    /// Newest first.
    public var transactions: [FinanceTransaction]
    public var rates: FinanceRates?
    /// Oldest first.
    public var history: [NetWorthPoint]
    /// Expected income (salary…) and the state of its occurrences.
    public var income: FinanceIncomeFile
    /// Investment plans and their executions.
    public var plans: FinancePlansFile

    public init(file: FinanceFile, transactions: [FinanceTransaction], rates: FinanceRates?, history: [NetWorthPoint],
                income: FinanceIncomeFile = FinanceIncomeFile(), plans: FinancePlansFile = FinancePlansFile()) {
        self.file = file
        self.transactions = transactions
        self.rates = rates
        self.history = history
        self.income = income
        self.plans = plans
    }

    public static let empty = FinanceSnapshot(file: FinanceFile(), transactions: [], rates: nil, history: [])

    public func account(_ id: UUID) -> FinanceAccount? { file.accounts.first { $0.id == id } }
}
