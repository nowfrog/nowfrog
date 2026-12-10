import Foundation

/// Where a transaction came from, as the filter chips group it.
public enum FinanceSourceFilter: String, CaseIterable, Sendable, Identifiable {
    case all, frogshop, imported, manual, salary, applePay, subscriptions, transfers

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "All"
        case .frogshop: return "FrogShop"
        case .imported: return "Imported"
        case .manual: return "Manual"
        case .salary: return "Salary"
        case .applePay: return "Apple Pay"
        case .subscriptions: return "Subscriptions"
        case .transfers: return "Transfers"
        }
    }

    /// Always offered, in this order; the others only when some transaction has that source.
    public static let main: [FinanceSourceFilter] = [.all, .frogshop, .imported, .manual, .salary]
}

/// The transaction lists' filter: a source chip, a category and words to find in the payee, notes or category.
public struct FinanceTransactionFilter: Equatable, Sendable {
    public var source: FinanceSourceFilter
    public var category: String?
    public var query: String
    public var accountId: UUID?

    public init(source: FinanceSourceFilter = .all, category: String? = nil, query: String = "", accountId: UUID? = nil) {
        self.source = source
        self.category = category
        self.query = query
        self.accountId = accountId
    }

    public var isActive: Bool { source != .all || category != nil || !Self.words(query).isEmpty }

    /// The transactions that pass, in their order. Salary means linked to an expected income (a bank line it matched
    /// or a payment recorded by "Yes").
    public func apply(_ list: [FinanceTransaction], income: FinanceIncomeFile) -> [FinanceTransaction] {
        let words = Self.words(query)
        let salary = source == .salary ? Set(income.records.compactMap(\.transactionId)) : []
        return list.filter { t in
            if let accountId, t.accountId != accountId { return false }
            if let category, t.category != category { return false }
            guard matches(t, salary: salary) else { return false }
            guard !words.isEmpty else { return true }
            let text = Self.fold("\(t.payee) \(t.notes) \(t.category)")
            return words.allSatisfy { text.contains($0) }
        }
    }

    private func matches(_ t: FinanceTransaction, salary: Set<UUID>) -> Bool {
        switch source {
        case .all: return true
        case .frogshop: return t.source == .frogshop
        case .imported: return t.source == .csv || t.source == .ofx
        case .manual: return t.source == .manual && !IncomeMatcher.isPromptTransaction(t)
        case .salary: return salary.contains(t.id) || IncomeMatcher.isPromptTransaction(t)
        case .applePay: return t.source == .applePay
        case .subscriptions: return t.source == .subscription
        case .transfers: return t.source.isMovement
        }
    }

    /// The categories used in the list, alphabetical.
    public static func categories(in list: [FinanceTransaction]) -> [String] {
        Set(list.map(\.category).filter { !$0.isEmpty }).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// The chips to show for a list.
    public static func chips(for list: [FinanceTransaction]) -> [FinanceSourceFilter] {
        var out = FinanceSourceFilter.main
        if list.contains(where: { $0.source == .applePay }) { out.append(.applePay) }
        if list.contains(where: { $0.source == .subscription }) { out.append(.subscriptions) }
        if list.contains(where: { $0.source.isMovement }) { out.append(.transfers) }
        return out
    }

    static func words(_ text: String) -> [String] {
        fold(text).split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
    }
}
