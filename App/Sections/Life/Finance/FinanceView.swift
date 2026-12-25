import SwiftUI
import Charts
import NowfrogCore

enum FinancePage: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case transactions = "Transactions"
    case budget = "Budget"
    var id: String { rawValue }
}

/// What a Finance sheet edits.
enum FinanceSheet: Identifiable {
    case newTransaction(UUID?)
    case editTransaction(FinanceTransaction)
    case newAccount
    case editAccount(FinanceAccount)
    case transfer(UUID?)
    case newHolding(UUID)
    case editHolding(FinanceHolding)
    case balance(FinanceAccount)
    case budget(String)
    case importFile(UUID?)
    case settings
    case newIncome
    case editIncome(ExpectedIncome)

    var id: String {
        switch self {
        case .newTransaction(let a): return "newTransaction-\(a?.uuidString ?? "")"
        case .editTransaction(let t): return "transaction-\(t.id.uuidString)"
        case .newAccount: return "newAccount"
        case .editAccount(let a): return "account-\(a.id.uuidString)"
        case .transfer(let a): return "transfer-\(a?.uuidString ?? "")"
        case .newHolding(let a): return "newHolding-\(a.uuidString)"
        case .editHolding(let h): return "holding-\(h.id.uuidString)"
        case .balance(let a): return "balance-\(a.id.uuidString)"
        case .budget(let c): return "budget-\(c)"
        case .importFile(let a): return "import-\(a?.uuidString ?? "")"
        case .settings: return "settings"
        case .newIncome: return "newIncome"
        case .editIncome(let x): return "income-\(x.id.uuidString)"
        }
    }
}

/// Finance: net worth (FrogShop inventory included) and its history, accounts, investments, liabilities,
/// subscriptions' recurring cost; every transaction; monthly spending against budgets.
struct FinanceView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var page: FinancePage = .overview
    @State private var sheet: FinanceSheet?
    @State private var query = ""
    @State private var accountFilter: UUID?

    var body: some View {
        @Bindable var model = env.finance
        List {
            PageSearchSection(grouped: true)
            SectionPagePicker(title: "Page", selection: $page)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            switch page {
            case .overview: FinanceOverview(sheet: $sheet)
            case .transactions: FinanceTransactionsList(query: query, accountFilter: $accountFilter, sheet: $sheet)
            case .budget: FinanceBudgetPage(sheet: $sheet)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Finance")
        .pagedSearchable($query, prompt: "Payee, category, notes")
        .onChange(of: query) { _, q in if !q.isEmpty { page = .transactions } }
        .toolbar { toolbar }
        .refreshable { await env.finance.refreshNow() }
        .sheet(item: $sheet) { FinanceSheetView(sheet: $0) }
        .alert("Finance", isPresented: $model.hasError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .task {
            env.finance.start()
            await env.finance.ingestInbox()
        }
        .navigationDestination(for: FinanceRoute.self) { route in
            switch route {
            case .account(let id): FinanceAccountView(accountId: id)
            case .inventory: FinanceInventoryView()
            case .subscriptions: SubscriptionsView()
            case .shopSales: FinanceShopSalesView()
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { sheet = .newAccount } label: { Label("New Account", systemImage: "building.columns") }
                Button { sheet = .transfer(nil) } label: { Label("Transfer", systemImage: "arrow.left.arrow.right") }
                    .disabled(env.finance.openAccounts.count < 2)
                Button { sheet = .importFile(nil) } label: { Label("Import CSV or OFX", systemImage: "square.and.arrow.down") }
                    .disabled(env.finance.openAccounts.isEmpty)
                Button { sheet = .newIncome } label: { Label("Expected Income", systemImage: "calendar.badge.plus") }
                    .disabled(env.finance.openAccounts.isEmpty)
                Divider()
                Button { sheet = .settings } label: { Label("Finance Settings", systemImage: "gearshape") }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("More")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                sheet = env.finance.openAccounts.isEmpty ? .newAccount : .newTransaction(accountFilter)
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel(env.finance.openAccounts.isEmpty ? "New Account" : "New Transaction")
        }
    }
}

enum FinanceRoute: Hashable {
    case account(UUID)
    case inventory
    case subscriptions
    case shopSales
}

// MARK: Overview

private struct FinanceOverview: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var sheet: FinanceSheet?

    var body: some View {
        let model = env.finance
        let nw = model.netWorth
        let eur = Dictionary(uniqueKeysWithValues: nw.lines.map { ($0.id, $0.eur) })
        Section {
            NetWorthHeader(netWorth: nw, history: model.snapshot.history, calendar: model.calendar)
        } footer: {
            NetWorthFooter(netWorth: nw, rates: model.snapshot.rates)
        }

        if model.accounts.isEmpty {
            Section {
                Button { sheet = .newAccount } label: { Label("Add Your First Account", systemImage: "plus.circle.fill") }
            } footer: {
                Text("Bank, Revolut, cash, Satispay, savings… each in its own currency. Net worth is shown in euros with the ECB's daily rates.")
            }
        }

        if !model.accounts.isEmpty {
            FinanceIncomeSection(sheet: $sheet)
        }

        let assets = model.openAccounts.filter { !$0.kind.isLiability && $0.kind != .investment }
        let brokers = model.openAccounts.filter { $0.kind == .investment }
        if !assets.isEmpty {
            Section("Accounts") {
                ForEach(assets) { a in
                    NavigationLink(value: FinanceRoute.account(a.id)) {
                        AccountRow(account: a, balance: model.balance(a), eur: eur["account:\(a.id.uuidString)"] ?? nil)
                    }
                }
            }
        }

        if !model.snapshot.file.holdings.isEmpty || !brokers.isEmpty {
            Section {
                // Each broker account (its cash, usually 0 until money waits there), then the ETFs and shares it holds.
                ForEach(brokers) { a in
                    NavigationLink(value: FinanceRoute.account(a.id)) {
                        AccountRow(account: a, balance: model.balance(a), eur: eur["account:\(a.id.uuidString)"] ?? nil, cashOnly: true)
                    }
                    ForEach(model.snapshot.file.holdings.filter { $0.accountId == a.id }) { h in
                        Button { sheet = .editHolding(h) } label: {
                            HoldingRow(holding: h, eur: eur["holding:\(h.id.uuidString)"] ?? nil)
                        }
                        .foregroundStyle(.primary)
                        .padding(.leading, 20)
                    }
                }
                let brokerIds = Set(brokers.map(\.id))
                ForEach(model.snapshot.file.holdings.filter { !brokerIds.contains($0.accountId) }) { h in
                    Button { sheet = .editHolding(h) } label: {
                        HoldingRow(holding: h, eur: eur["holding:\(h.id.uuidString)"] ?? nil)
                    }
                    .foregroundStyle(.primary)
                }
            } header: {
                Text("Investments")
            } footer: {
                if let problem = model.quoteProblem { Text(problem) }
            }
        }

        Section {
            NavigationLink(value: FinanceRoute.inventory) {
                InventoryRow(state: model.inventory, eur: nw.inventory)
            }
            // Worked out live by Life › Inventory: read-only here, each with its own net-worth switch.
            ForEach(model.derivedAssets) { d in
                let counted = model.snapshot.file.settings.counts(d.id)
                NavigationLink(value: ShellRoute.section(d.id == FinanceDerivedAsset.wardrobeID ? .wardrobe : .inventory)) {
                    DerivedAssetRow(asset: d, eur: d.eur(model.snapshot.rates), counted: counted)
                }
                Toggle("Count \(d.name) in Net Worth", isOn: Binding(get: { counted }, set: { model.setDerivedCounted(d.id, $0) }))
                    .font(.subheadline)
            }
        } header: {
            Text("Other Assets")
        } footer: {
            if !model.derivedAssets.isEmpty {
                Text("Wardrobe and Physical items come from Wardrobe and Inventory (physical books included), at the prices entered there or an accepted eBay value.")
            }
        }

        if let sales = model.shopSales {
            FinanceShopSalesSection(summary: sales,
                                    accountName: model.snapshot.file.settings.frogShopAccount.flatMap { model.snapshot.account($0)?.name })
        }

        let liabilities = model.openAccounts.filter(\.kind.isLiability)
        if !liabilities.isEmpty {
            Section("Liabilities") {
                ForEach(liabilities) { a in
                    NavigationLink(value: FinanceRoute.account(a.id)) {
                        AccountRow(account: a, balance: model.balance(a), eur: eur["account:\(a.id.uuidString)"] ?? nil)
                    }
                }
            }
        }

        RecurringSection(totals: model.recurring, count: model.subscriptions.filter(\.active).count)

        FinancePlansOverviewSection(sheet: $sheet)

        let archived = model.accounts.filter(\.archived)
        if !archived.isEmpty {
            Section("Archived") {
                ForEach(archived) { a in
                    NavigationLink(value: FinanceRoute.account(a.id)) {
                        AccountRow(account: a, balance: model.balance(a), eur: eur["account:\(a.id.uuidString)"] ?? nil)
                    }
                }
            }
        }
    }
}

private struct NetWorthHeader: View {
    let netWorth: NetWorth
    let history: [NetWorthPoint]
    let calendar: Calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Net Worth").font(.subheadline).foregroundStyle(.secondary)
            Text(netWorth.total.money("EUR"))
                .font(.largeTitle.bold())
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            HStack(spacing: 0) {
                FinanceTotal(title: "Assets", value: netWorth.assets.money("EUR"), color: .green)
                Divider().frame(height: 36)
                FinanceTotal(title: "Liabilities", value: netWorth.liabilities.money("EUR"), color: .red)
            }
            if history.count >= 2 {
                NetWorthChart(points: history, calendar: calendar)
                    .frame(height: 150)
                    .padding(.top, 4)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct NetWorthFooter: View {
    let netWorth: NetWorth
    let rates: FinanceRates?

    var body: some View {
        var parts: [String] = []
        if let rates { parts.append("ECB rates of \(rates.day).") }
        if !netWorth.missingRates.isEmpty {
            parts.append("Not counted: \(netWorth.missingRates.joined(separator: ", ")) (no exchange rate yet).")
        }
        return Text(parts.joined(separator: " "))
    }
}

struct NetWorthChart: View {
    let points: [NetWorthPoint]
    let calendar: Calendar

    private struct Plot: Identifiable {
        let date: Date
        let total: Double
        var id: Date { date }
    }

    var body: some View {
        let plots = points.compactMap { p -> Plot? in
            guard let d = FinanceDay.date(p.day, calendar) else { return nil }
            return Plot(date: d, total: NSDecimalNumber(decimal: p.total).doubleValue)
        }
        Chart(plots) { p in
            LineMark(x: .value("Day", p.date), y: .value("Net worth", p.total))
                .interpolationMethod(.monotone)
            AreaMark(x: .value("Day", p.date), y: .value("Net worth", p.total))
                .foregroundStyle(.linearGradient(colors: [Color.green.opacity(0.25), Color.green.opacity(0)], startPoint: .top, endPoint: .bottom))
                .interpolationMethod(.monotone)
        }
        .foregroundStyle(Color.green)
        .chartYScale(domain: .automatic(includesZero: false))
        .accessibilityLabel("Net worth over time")
    }
}

enum FinanceDay {
    static func date(_ day: String, _ calendar: Calendar) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
}

struct FinanceTotal: View {
    let title: String
    let value: String
    var color: Color = .primary

    var body: some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit().foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

struct AccountRow: View {
    let account: FinanceAccount
    let balance: Decimal
    let eur: Decimal?
    /// Broker accounts: the figure is only the cash waiting there, the holdings are listed below it.
    var cashOnly = false

    var body: some View {
        HStack(spacing: 12) {
            SymbolBadge(symbol: account.kind.symbol, colorHex: account.colorHex, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.name)
                Text(cashOnly ? "Cash" : account.kind.label).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(balance.money(account.currency))
                    .monospacedDigit()
                    .foregroundStyle(balance < 0 ? Color.red : Color.primary)
                if account.currency != "EUR" {
                    Text(eur.map { $0.money("EUR") } ?? "no rate").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct HoldingRow: View {
    let holding: FinanceHolding
    let eur: Decimal?

    var body: some View {
        HStack(spacing: 12) {
            SymbolBadge(symbol: "chart.line.uptrend.xyaxis", colorHex: "#30B0C7", size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(holding.name)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(holding.value.map { $0.money(holding.currency) } ?? "No price").monospacedDigit()
                if let gain {
                    Text(gain).font(.subheadline).monospacedDigit().foregroundStyle(gainColor)
                } else if holding.currency != "EUR", let eur {
                    Text(eur.money("EUR")).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts = ["\(holding.units.formatted()) × " + (holding.price.map { $0.money(holding.currency) } ?? "?")]
        if !holding.ticker.isEmpty { parts.append(holding.ticker) }
        if let at = holding.priceAt { parts.append(at.formatted(date: .abbreviated, time: .omitted)) }
        return parts.joined(separator: " · ")
    }

    private var gainValue: Decimal? {
        guard let value = holding.value, let cost = holding.costBasis, cost > 0 else { return nil }
        return value - cost
    }

    private var gain: String? {
        guard let g = gainValue, let cost = holding.costBasis else { return nil }
        let pct = NSDecimalNumber(decimal: g / cost).doubleValue
        return (g >= 0 ? "+" : "") + g.money(holding.currency) + " (" + pct.formatted(.percent.precision(.fractionLength(1))) + ")"
    }

    private var gainColor: Color { (gainValue ?? 0) >= 0 ? .green : .red }
}

/// An "Other assets" row from another section (Wardrobe, physical items).
struct DerivedAssetRow: View {
    let asset: FinanceDerivedAsset
    let eur: Decimal?
    let counted: Bool

    var body: some View {
        HStack(spacing: 12) {
            SymbolBadge(symbol: asset.id == FinanceDerivedAsset.wardrobeID ? "tshirt.fill" : "shippingbox.and.arrow.backward.fill",
                        colorHex: asset.id == FinanceDerivedAsset.wardrobeID ? "#FF6FAE" : "#A2845E", size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(asset.name)
                Text(counted ? asset.detail : "Not in net worth · \(asset.detail)")
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Text(eur.map { $0.money("EUR") } ?? "—")
                .monospacedDigit()
                .foregroundStyle(counted ? .primary : .secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct InventoryRow: View {
    let state: FinanceInventoryState
    let eur: Decimal?

    var body: some View {
        HStack(spacing: 12) {
            SymbolBadge(symbol: "shippingbox.fill", colorHex: "#8E5CF0", size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(FinanceMath.inventoryName)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Text(eur.map { $0.money("EUR") } ?? "—").monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        switch state {
        case .valued(let v): return "Asking prices · as of \(v.asOf.formatted(date: .abbreviated, time: .shortened))"
        case .notSynced: return "Sync the Shop section to value the stock"
        case .failed(let why): return why
        }
    }
}

private struct RecurringSection: View {
    let totals: CostTotals
    let count: Int

    var body: some View {
        Section {
            NavigationLink(value: FinanceRoute.subscriptions) {
                HStack(spacing: 12) {
                    SymbolBadge(symbol: "repeat", colorHex: "#FF9F0A", size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Subscriptions")
                        Text(count == 1 ? "1 active" : "\(count) active").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(totals.monthlyEUR.money("EUR") + "/mo").monospacedDigit()
                        Text(totals.yearlyEUR.money("EUR") + "/yr").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        } header: {
            Text("Recurring")
        } footer: {
            Text("Renewals are filed as payments on the account named in each subscription's “Paid from”.")
        }
    }
}

// MARK: Transactions

struct FinanceTransactionsList: View {
    @Environment(AppEnvironment.self) private var env
    let query: String
    @Binding var accountFilter: UUID?
    @Binding var sheet: FinanceSheet?
    @State private var filter = FinanceTransactionFilter()

    var body: some View {
        let model = env.finance
        Section {
            Picker("Account", selection: $accountFilter) {
                Text("All Accounts").tag(UUID?.none)
                ForEach(model.accounts) { Text($0.name).tag(UUID?.some($0.id)) }
            }
        }
        let scope = accountFilter.map { id in model.snapshot.transactions.filter { $0.accountId == id } } ?? model.snapshot.transactions
        FinanceFilterBar(filter: $filter, chips: FinanceTransactionFilter.chips(for: scope),
                         categories: FinanceTransactionFilter.categories(in: scope))
        let list = filtered(model)
        if list.isEmpty {
            Section {
                Text(query.isEmpty && !filter.isActive ? "No transactions yet." : "No transactions match these filters.")
                    .foregroundStyle(.secondary)
            }
        }
        let days = FinanceGrouping.byDay(Array(list.prefix(1500)), calendar: model.calendar)
        ForEach(days, id: \.day) { group in
            Section(group.day.formatted(date: .complete, time: .omitted)) {
                ForEach(group.items) { t in
                    TransactionRow(transaction: t, showAccount: accountFilter == nil)
                        .contentShape(.rect)
                        .onTapGesture { sheet = .editTransaction(t) }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                let id = t.id
                                model.run { try await $0.deleteTransaction(id) }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
            }
        }
    }

    private func filtered(_ model: FinanceModel) -> [FinanceTransaction] {
        var f = filter
        f.query = query
        f.accountId = accountFilter
        return f.apply(model.snapshot.transactions, income: model.snapshot.income)
    }
}

enum FinanceGrouping {
    struct Day {
        let day: Date
        let items: [FinanceTransaction]
    }

    /// Newest day first; the input is already newest first.
    static func byDay(_ list: [FinanceTransaction], calendar: Calendar) -> [Day] {
        var out: [Day] = []
        var current: Date?
        var items: [FinanceTransaction] = []
        for t in list {
            let d = calendar.startOfDay(for: t.date)
            if d != current {
                if let current { out.append(Day(day: current, items: items)) }
                current = d
                items = []
            }
            items.append(t)
        }
        if let current { out.append(Day(day: current, items: items)) }
        return out
    }
}

struct TransactionRow: View {
    @Environment(AppEnvironment.self) private var env
    let transaction: FinanceTransaction
    var showAccount = true

    var body: some View {
        let model = env.finance
        let account = model.snapshot.account(transaction.accountId)
        let category = model.category(transaction.category)
        HStack(spacing: 12) {
            SymbolBadge(symbol: symbol(category), colorHex: category?.colorHex ?? "#8E8E93", size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(transaction.payee.isEmpty ? "—" : transaction.payee).lineLimit(1)
                Text(subtitle(account)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(transaction.amount.money(account?.currency ?? "EUR"))
                .monospacedDigit()
                .foregroundStyle(transaction.amount > 0 ? Color.green : Color.primary)
        }
        .accessibilityElement(children: .combine)
    }

    private func symbol(_ category: FinanceCategory?) -> String {
        switch transaction.source {
        case .transfer: return "arrow.left.arrow.right"
        case .adjustment: return "slider.horizontal.3"
        default: return category?.symbol ?? "questionmark"
        }
    }

    private func subtitle(_ account: FinanceAccount?) -> String {
        var parts: [String] = []
        if showAccount, let account { parts.append(account.name) }
        if !transaction.category.isEmpty && !transaction.source.isMovement { parts.append(transaction.category) }
        if transaction.source == .applePay { parts.append("Apple Pay") }
        if transaction.source == .subscription { parts.append("Renewal") }
        if transaction.source == .frogshop && transaction.bankMatch != nil { parts.append("Confirmed by bank") }
        return parts.joined(separator: " · ")
    }
}

// MARK: Budget

private struct FinanceBudgetPage: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var sheet: FinanceSheet?
    @State private var monthOffset = 0

    var body: some View {
        let model = env.finance
        let anchor = model.calendar.date(byAdding: .month, value: monthOffset, to: Date()) ?? Date()
        let month = FinanceMath.month(containing: anchor, calendar: model.calendar)
        let summary = model.summary(month)
        let budgets = FinanceMath.budgets(model.snapshot.file.budgets, spending: summary.byCategory)
        Section {
            HStack {
                Button { monthOffset -= 1 } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Previous Month")
                Spacer()
                Text(month.start.formatted(.dateTime.month(.wide).year())).font(.headline)
                Spacer()
                Button { monthOffset += 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(monthOffset >= 0)
                    .accessibilityLabel("Next Month")
            }
            .buttonStyle(.borderless)
            HStack(spacing: 0) {
                FinanceTotal(title: "Spent", value: summary.spent.money("EUR"), color: .red)
                Divider().frame(height: 36)
                FinanceTotal(title: "Income", value: summary.income.money("EUR"), color: .green)
                Divider().frame(height: 36)
                FinanceTotal(title: "Saved", value: (summary.income - summary.spent).money("EUR"))
            }
        } footer: {
            BudgetFooter(summary: summary, expected: monthOffset == 0 ? model.incomeStillExpected(month) : nil)
        }

        Section {
            if budgets.isEmpty {
                Text("Tap a category below to give it a monthly budget.").foregroundStyle(.secondary)
            }
            ForEach(budgets) { b in
                Button { sheet = .budget(b.category) } label: { BudgetRow(status: b) }
                    .foregroundStyle(.primary)
            }
        } header: {
            Text("Budgets")
        }

        if !summary.byCategory.isEmpty {
            Section("Spending by Category") {
                ForEach(summary.byCategory) { c in
                    Button { sheet = .budget(c.category) } label: {
                        HStack {
                            let cat = model.category(c.category)
                            SymbolBadge(symbol: cat?.symbol ?? "questionmark", colorHex: cat?.colorHex ?? "#8E8E93", size: 28)
                            Text(c.category)
                            Spacer()
                            Text(c.spent.money("EUR")).monospacedDigit()
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
        }
    }
}

/// Missing rates, and this month's income still expected (salary not arrived yet) with the month it projects.
private struct BudgetFooter: View {
    let summary: FinanceMonthSummary
    let expected: IncomeProjection?

    var body: some View {
        var parts: [String] = []
        if let expected, expected.eur > 0 {
            let saved = summary.income + expected.eur - summary.spent
            parts.append("Still expected: \(expected.eur.money("EUR")) (\(expected.names.joined(separator: ", "))). Saved by month end at this pace of spending: \(saved.money("EUR")).")
        }
        let missing = Set(summary.missingRates + (expected?.missingRates ?? [])).sorted()
        if !missing.isEmpty {
            parts.append("Not counted: \(missing.joined(separator: ", ")) (no exchange rate yet).")
        }
        return Text(parts.joined(separator: " "))
    }
}

private struct BudgetRow: View {
    let status: FinanceBudgetStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(status.category)
                Spacer()
                Text("\(status.spent.money("EUR")) of \(status.budget.money("EUR"))")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(status.over ? Color.red : Color.secondary)
            }
            ProgressView(value: min(max(status.fraction, 0), 1))
                .tint(status.over ? .red : status.fraction > 0.85 ? .orange : .green)
            Text(status.over ? "\(abs(status.remaining).money("EUR")) over" : "\(status.remaining.money("EUR")) left")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
