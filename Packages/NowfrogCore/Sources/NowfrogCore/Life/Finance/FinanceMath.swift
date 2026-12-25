import Foundation

public enum NetWorthLineKind: String, Sendable {
    case account, holding, inventory
    /// Worked out live from another section (the Wardrobe, the Inventory's physical items): read-only, never a transaction.
    case derived
}

/// An "Other assets" row Finance doesn't own: its value comes from another section, recomputed every time.
public struct FinanceDerivedAsset: Equatable, Sendable, Identifiable {
    public static let wardrobeID = "wardrobe"
    public static let physicalItemsID = "physical"

    /// `wardrobeID`, `physicalItemsID`.
    public let id: String
    public let name: String
    /// Per currency (each object keeps its own until converted with the day's rates).
    public let byCurrency: [String: Decimal]
    /// Objects counted / left out because they have no price.
    public let counted: Int
    public let unpriced: Int

    public init(id: String, name: String, byCurrency: [String: Decimal], counted: Int, unpriced: Int) {
        self.id = id
        self.name = name
        self.byCurrency = byCurrency
        self.counted = counted
        self.unpriced = unpriced
    }

    /// In euros; nil when a currency has no rate yet (the line is left out rather than guessed).
    public func eur(_ rates: FinanceRates?) -> Decimal? {
        var total: Decimal = 0
        for (currency, amount) in byCurrency where amount != 0 {
            if currency.uppercased() == "EUR" { total += amount; continue }
            guard let v = rates?.exactEUR(amount, currency) else { return nil }
            total += v
        }
        return FinanceMath.round(total)
    }

    public var detail: String {
        var parts = [counted == 1 ? "1 item" : "\(counted) items"]
        if unpriced > 0 { parts.append(unpriced == 1 ? "1 without a price not counted" : "\(unpriced) without a price not counted") }
        return parts.joined(separator: " · ")
    }
}

/// One line of the net worth: an account's balance, a holding's market value, or the FrogShop inventory.
public struct NetWorthLine: Equatable, Sendable, Identifiable {
    public let id: String
    public let kind: NetWorthLineKind
    public let name: String
    /// In `currency`, exact.
    public let native: Decimal
    public let currency: String
    /// In euros, rounded to the cent; nil when there is no rate (or no price).
    public let eur: Decimal?
    /// The account the line belongs to (holdings, accounts).
    public let accountId: UUID?
    /// The account kind is a liability (loan, credit card); the totals still go by sign.
    public let liabilityKind: Bool
    /// How the value was found, when it isn't a plain balance (inventory, prices).
    public let detail: String?
}

public struct NetWorth: Equatable, Sendable {
    public var lines: [NetWorthLine]
    /// Positive lines, in euros.
    public var assets: Decimal
    /// Negative lines, as a positive amount.
    public var liabilities: Decimal
    public var total: Decimal
    /// The inventory's euro value when it was available.
    public var inventory: Decimal?
    /// The derived rows counted (Wardrobe, physical items), in euros.
    public var derived: Decimal = 0
    /// Currencies without a rate: their lines are left out.
    public var missingRates: [String]
}

public struct FinanceCategorySpend: Equatable, Sendable, Identifiable {
    public var category: String
    /// Net of refunds, in euros (can be negative when refunds exceed spending).
    public var spent: Decimal
    public var id: String { category }

    public init(category: String, spent: Decimal) {
        self.category = category
        self.spent = spent
    }
}

public struct FinanceMonthSummary: Equatable, Sendable {
    public var spent: Decimal
    public var income: Decimal
    /// Largest first.
    public var byCategory: [FinanceCategorySpend]
    public var missingRates: [String]
}

public struct FinanceBudgetStatus: Equatable, Sendable, Identifiable {
    public var category: String
    public var budget: Decimal
    public var spent: Decimal
    public var remaining: Decimal { budget - spent }
    public var over: Bool { spent > budget }
    /// spent ÷ budget (for progress bars only).
    public var fraction: Double {
        guard budget > 0 else { return spent > 0 ? 1 : 0 }
        return NSDecimalNumber(decimal: spent / budget).doubleValue
    }
    public var id: String { category }
}

public struct FinanceInventoryRow: Equatable, Sendable, Identifiable {
    public var category: String
    public var items: Int
    public var native: Decimal
    public var eur: Decimal?
    public var id: String { category }
}

/// Money math for Finance: Decimal throughout, euros rounded to the cent once per line.
public enum FinanceMath {
    public static func round(_ value: Decimal, scale: Int = 2) -> Decimal {
        var input = value
        var result = Decimal()
        NSDecimalRound(&result, &input, scale, .plain)
        return result
    }

    /// What the inventory line is worth and how it was valued.
    public static func inventoryBasis(unpriced: Int) -> String {
        let base = "Asking prices of owned stock"
        switch unpriced {
        case 0: return base
        case 1: return base + " · 1 item without a price not counted"
        default: return base + " · \(unpriced) items without a price not counted"
        }
    }

    public static let inventoryName = "FrogShop inventory"

    // MARK: Balances

    /// Opening balance plus every transaction up to `asOf` (all of them when nil).
    public static func balance(_ account: FinanceAccount, _ transactions: [FinanceTransaction], asOf: Date?) -> Decimal {
        transactions.reduce(account.openingBalance) { sum, t in
            guard t.accountId == account.id else { return sum }
            if let asOf, t.date > asOf { return sum }
            return sum + t.amount
        }
    }

    /// Balances of every account at once (one pass).
    public static func balances(_ accounts: [FinanceAccount], _ transactions: [FinanceTransaction], asOf: Date?) -> [UUID: Decimal] {
        var out = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.openingBalance) })
        for t in transactions {
            guard out[t.accountId] != nil else { continue }
            if let asOf, t.date > asOf { continue }
            out[t.accountId]! += t.amount
        }
        return out
    }

    // MARK: Net worth

    public static func netWorth(accounts: [FinanceAccount], transactions: [FinanceTransaction], holdings: [FinanceHolding],
                                rates: FinanceRates?, inventory: InventoryValue?, derived: [FinanceDerivedAsset] = [],
                                asOf: Date?) -> NetWorth {
        var lines: [NetWorthLine] = []
        var missing = Set<String>()
        func eur(_ amount: Decimal, _ currency: String) -> Decimal? {
            if currency.uppercased() == "EUR" { return round(amount) }
            guard let v = rates?.toEUR(amount, currency) else {
                missing.insert(currency.uppercased())
                return nil
            }
            return v
        }
        let balances = balances(accounts, transactions, asOf: asOf)
        let kinds = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.kind) })
        for a in accounts {
            let native = balances[a.id] ?? a.openingBalance
            lines.append(NetWorthLine(id: "account:\(a.id.uuidString)", kind: .account, name: a.name, native: native,
                                      currency: a.currency, eur: native == 0 ? 0 : eur(native, a.currency), accountId: a.id,
                                      liabilityKind: a.kind.isLiability, detail: nil))
        }
        for h in holdings {
            let value = h.value
            lines.append(NetWorthLine(id: "holding:\(h.id.uuidString)", kind: .holding, name: h.name, native: value ?? 0,
                                      currency: h.currency, eur: value.flatMap { eur($0, h.currency) }, accountId: h.accountId,
                                      liabilityKind: kinds[h.accountId]?.isLiability ?? false,
                                      detail: value == nil ? "No price yet" : nil))
        }
        var inventoryEUR: Decimal?
        if let inventory {
            inventoryEUR = eur(inventory.total, inventory.currency)
            lines.append(NetWorthLine(id: "inventory", kind: .inventory, name: inventoryName, native: inventory.total,
                                      currency: inventory.currency, eur: inventoryEUR, accountId: nil, liabilityKind: false,
                                      detail: inventoryBasis(unpriced: inventory.unpriced)))
        }
        var derivedEUR: Decimal = 0
        for d in derived {
            let v = d.eur(rates)
            if v == nil {
                for c in d.byCurrency.keys where c.uppercased() != "EUR" && rates?.exactEUR(1, c) == nil { missing.insert(c.uppercased()) }
            }
            derivedEUR += v ?? 0
            let native = d.byCurrency.count == 1 ? d.byCurrency.values.first! : (v ?? 0)
            let currency = d.byCurrency.count == 1 ? d.byCurrency.keys.first! : "EUR"
            lines.append(NetWorthLine(id: "derived:\(d.id)", kind: .derived, name: d.name, native: native, currency: currency,
                                      eur: v, accountId: nil, liabilityKind: false, detail: d.detail))
        }
        var assets: Decimal = 0, liabilities: Decimal = 0
        for v in lines.compactMap(\.eur) {
            if v >= 0 { assets += v } else { liabilities -= v }
        }
        return NetWorth(lines: lines, assets: assets, liabilities: liabilities, total: assets - liabilities,
                        inventory: inventoryEUR, derived: derivedEUR, missingRates: missing.sorted())
    }

    /// The inventory per category, in euros (each rounded to the cent).
    public static func inventoryRows(_ inventory: InventoryValue, rates: FinanceRates?) -> [FinanceInventoryRow] {
        inventory.byCategory.map { c in
            let eur: Decimal? = inventory.currency.uppercased() == "EUR" ? round(c.value) : rates?.toEUR(c.value, inventory.currency)
            return FinanceInventoryRow(category: c.category, items: c.items, native: c.value, eur: eur)
        }
    }

    // MARK: Months, spending, budgets

    public static func month(containing date: Date, calendar: Calendar) -> DateInterval {
        calendar.dateInterval(of: .month, for: date) ?? DateInterval(start: date, duration: 0)
    }

    /// Spending (net of refunds) per category and income in the period, in euros. Transfers and balance corrections
    /// are left out; income categories count as income, everything else as spending.
    public static func summary(_ transactions: [FinanceTransaction], accounts: [FinanceAccount], in period: DateInterval,
                               rates: FinanceRates?, incomeCategories: Set<String> = defaultIncome) -> FinanceMonthSummary {
        let currencies = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.currency) })
        var byCategory: [String: Decimal] = [:]
        var income: Decimal = 0
        var missing = Set<String>()
        for t in transactions where !t.source.isMovement && t.date >= period.start && t.date < period.end {
            guard let currency = currencies[t.accountId] else { continue }
            let value: Decimal
            if currency.uppercased() == "EUR" {
                value = t.amount
            } else if let v = rates?.exactEUR(t.amount, currency) {
                value = v
            } else {
                missing.insert(currency.uppercased())
                continue
            }
            let category = t.category.isEmpty ? FinanceCategory.uncategorized : t.category
            if incomeCategories.contains(category) || (t.amount > 0 && t.category.isEmpty) {
                income += value
            } else {
                byCategory[category, default: 0] -= value
            }
        }
        let rows = byCategory.map { FinanceCategorySpend(category: $0.key, spent: round($0.value)) }
            .sorted { $0.spent != $1.spent ? $0.spent > $1.spent : $0.category < $1.category }
        return FinanceMonthSummary(spent: rows.reduce(0) { $0 + $1.spent }, income: round(income), byCategory: rows,
                                   missingRates: missing.sorted())
    }

    public static let defaultIncome = Set(FinanceCategory.defaults.filter(\.income).map(\.name))

    public static func budgets(_ budgets: [FinanceBudget], spending: [FinanceCategorySpend]) -> [FinanceBudgetStatus] {
        let table = Dictionary(spending.map { ($0.category, $0.spent) }, uniquingKeysWith: +)
        return budgets.map { FinanceBudgetStatus(category: $0.category, budget: $0.monthly, spent: table[$0.category] ?? 0) }
    }

    /// Monthly and yearly cost of the active subscriptions, in euros, with Finance's daily rates
    /// (the Subscriptions section's own `rates.json`, if any, wins for the currencies it lists).
    public static func recurring(_ subscriptions: [SubscriptionItem], rates: FinanceRates?,
                                 overrides: [String: Decimal] = [:]) -> CostTotals {
        let table = (rates?.eurPerUnit ?? ["EUR": 1]).merging(overrides) { _, manual in manual }
        let t = SubscriptionMath.totals(subscriptions, eurPerUnit: table)
        return CostTotals(monthlyEUR: round(t.monthlyEUR), yearlyEUR: round(t.yearlyEUR), missingRates: t.missingRates,
                          excluded: t.excluded)
    }

    /// The most recent category used for this payee (case-insensitive), to file new payments the same way.
    public static func category(forPayee payee: String, in transactions: [FinanceTransaction]) -> String? {
        let key = payee.trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty else { return nil }
        return transactions.filter { !$0.category.isEmpty && !$0.source.isMovement && $0.payee.lowercased() == key }
            .max { $0.date < $1.date }?.category
    }
}
