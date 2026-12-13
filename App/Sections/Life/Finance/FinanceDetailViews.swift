import SwiftUI
import NowfrogCore

/// One account: balance, actions, holdings (investment accounts) and its transactions.
struct FinanceAccountView: View {
    @Environment(AppEnvironment.self) private var env
    let accountId: UUID
    @State private var sheet: FinanceSheet?
    @State private var confirmDelete = false
    @State private var filter = FinanceTransactionFilter()
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let model = env.finance
        Group {
            if let account = model.snapshot.account(accountId) {
                content(account, model)
            } else {
                ContentUnavailableView("Account Deleted", systemImage: "trash")
            }
        }
        .sheet(item: $sheet) { FinanceSheetView(sheet: $0) }
    }

    private func content(_ account: FinanceAccount, _ model: FinanceModel) -> some View {
        let balance = model.balance(account)
        let holdings = model.snapshot.file.holdings.filter { $0.accountId == account.id }
        let all = model.transactions(of: account.id)
        let list = filtered(all, model)
        let eur = model.netWorth.lines
        return List {
            PageSearchSection(grouped: true)
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(account.kind.label).font(.subheadline).foregroundStyle(.secondary)
                    Text(balance.money(account.currency))
                        .font(.largeTitle.bold())
                        .monospacedDigit()
                        .foregroundStyle(balance < 0 ? Color.red : Color.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    if account.currency != "EUR", let line = eur.first(where: { $0.id == "account:\(account.id.uuidString)" }) {
                        Text(line.eur.map { "≈ " + $0.money("EUR") } ?? "No exchange rate yet").foregroundStyle(.secondary)
                    }
                    if !account.cards.isEmpty {
                        Label(account.cards.joined(separator: ", "), systemImage: "wave.3.right")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                Button { sheet = .newTransaction(account.id) } label: { Label("Add Transaction", systemImage: "plus.circle") }
                Button { sheet = .balance(account) } label: { Label("Correct Balance", systemImage: "slider.horizontal.3") }
                if model.openAccounts.count > 1 {
                    Button { sheet = .transfer(account.id) } label: { Label("Transfer", systemImage: "arrow.left.arrow.right") }
                }
                Button { sheet = .importFile(account.id) } label: { Label("Import CSV or OFX", systemImage: "square.and.arrow.down") }
            }
            if account.kind == .investment || !holdings.isEmpty {
                Section("Holdings") {
                    ForEach(holdings) { h in
                        Button { sheet = .editHolding(h) } label: {
                            HoldingRow(holding: h, eur: eur.first { $0.id == "holding:\(h.id.uuidString)" }?.eur)
                        }
                        .foregroundStyle(.primary)
                    }
                    Button { sheet = .newHolding(account.id) } label: { Label("Add ETF or Share", systemImage: "plus") }
                }
            }
            AccountPlansSection(accountId: account.id, sheet: $sheet)
            if !all.isEmpty {
                FinanceFilterBar(filter: $filter, chips: FinanceTransactionFilter.chips(for: all),
                                 categories: FinanceTransactionFilter.categories(in: all))
                if list.isEmpty {
                    Section { Text("No transactions match these filters.").foregroundStyle(.secondary) }
                }
            }
            let days = FinanceGrouping.byDay(Array(list.prefix(1000)), calendar: model.calendar)
            ForEach(days, id: \.day) { group in
                Section(group.day.formatted(date: .abbreviated, time: .omitted)) {
                    ForEach(group.items) { t in
                        TransactionRow(transaction: t, showAccount: false)
                            .contentShape(.rect)
                            .onTapGesture { sheet = .editTransaction(t) }
                    }
                }
            }
            Section {
                Button("Delete Account", role: .destructive) { confirmDelete = true }
            }
        }
        .listStyle(.insetGrouped)
        .contentSearchable(text: $query, prompt: "Payee or notes")
        .navigationTitle(account.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { sheet = .editAccount(account) }
            }
        }
        .confirmationDialog("Delete \(account.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Account and Its Transactions", role: .destructive) {
                let id = account.id
                model.run { try await $0.deleteAccount(id) }
                dismiss()
            }
        } message: {
            Text("Its \(all.count) transactions and holdings go too. To keep them, archive the account instead.")
        }
    }

    private func filtered(_ all: [FinanceTransaction], _ model: FinanceModel) -> [FinanceTransaction] {
        var f = filter
        f.query = query
        return f.apply(all, income: model.snapshot.income)
    }
}

/// The FrogShop inventory as an asset: total and per category, with how it was valued.
struct FinanceInventoryView: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.finance
        List {
            switch model.inventory {
            case .valued(let v):
                let rows = FinanceMath.inventoryRows(v, rates: model.snapshot.rates)
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(v.total.money(v.currency)).font(.largeTitle.bold()).monospacedDigit()
                        Text("As of \(v.asOf.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } footer: {
                    Text("Valuation basis: \(FinanceMath.inventoryBasis(unpriced: v.unpriced).lowercased()), from the Shop section's offline copy (the highest open listing price × lots; “on demand” stock excluded; there is no purchase price in FrogShop). It updates when the Shop syncs and is included in net worth and its history.")
                }
                Section("By Category") {
                    ForEach(rows) { r in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.category)
                                Text(r.items == 1 ? "1 item" : "\(r.items) items").font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text((r.eur ?? r.native).money(r.eur == nil ? v.currency : "EUR")).monospacedDigit()
                        }
                    }
                }
            case .notSynced:
                ContentUnavailableView("Shop Not Synced", systemImage: "shippingbox",
                                       description: Text("Open the Shop section and sync it once; the inventory then counts in your net worth, offline too."))
            case .failed(let why):
                ContentUnavailableView("Couldn't Value the Stock", systemImage: "exclamationmark.triangle", description: Text(why))
            }
        }
        .listStyle(.insetGrouped)
        .scrollBounceBehavior(.basedOnSize)
        .navigationTitle(FinanceMath.inventoryName)
        .navigationBarTitleDisplayMode(.inline)
    }
}
