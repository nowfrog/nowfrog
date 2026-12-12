import SwiftUI
import UniformTypeIdentifiers
import NowfrogCore

/// Routes a FinanceSheet to its editor.
struct FinanceSheetView: View {
    let sheet: FinanceSheet

    var body: some View {
        switch sheet {
        case .newTransaction(let account): TransactionEditor(existing: nil, accountId: account)
        case .editTransaction(let t): TransactionEditor(existing: t, accountId: t.accountId)
        case .newAccount: AccountEditor(existing: nil)
        case .editAccount(let a): AccountEditor(existing: a)
        case .transfer(let from): TransferEditor(from: from)
        case .newHolding(let account): HoldingEditor(existing: nil, accountId: account)
        case .editHolding(let h): HoldingEditor(existing: h, accountId: h.accountId)
        case .balance(let a): BalanceEditor(account: a)
        case .budget(let c): BudgetEditor(category: c)
        case .importFile(let account): ImportSheet(accountId: account)
        case .settings: FinanceSettingsSheet()
        case .newIncome: IncomeEditor(existing: nil)
        case .editIncome(let x): IncomeEditor(existing: x)
        }
    }
}

/// An amount typed by hand: "12,50", "1.234,56", "-3"… nil when unreadable.
private func parsedAmount(_ text: String) -> Decimal? {
    FinanceParse.amount(text)?.value
}

private func amountText(_ value: Decimal) -> String {
    value.formatted(.number.precision(.fractionLength(2)).grouping(.never))
}

// MARK: Transaction

private struct TransactionEditor: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let existing: FinanceTransaction?

    @State private var accountId: UUID?
    @State private var income = false
    @State private var amount = ""
    @State private var payee = ""
    @State private var category = ""
    @State private var date = Date()
    @State private var notes = ""
    @State private var confirmDelete = false

    init(existing: FinanceTransaction?, accountId: UUID?) {
        self.existing = existing
        _accountId = State(initialValue: accountId)
        if let t = existing {
            _income = State(initialValue: t.amount > 0)
            _amount = State(initialValue: amountText(abs(t.amount)))
            _payee = State(initialValue: t.payee)
            _category = State(initialValue: t.category)
            _date = State(initialValue: t.date)
            _notes = State(initialValue: t.notes)
        }
    }

    var body: some View {
        let model = env.finance
        let movement = existing?.source.isMovement ?? false
        NavigationStack {
            Form {
                Section {
                    if !movement {
                        Picker("Type", selection: $income) {
                            Text("Expense").tag(false)
                            Text("Income").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                    HStack {
                        TextField("Amount", text: $amount)
                            .keyboardType(.decimalPad)
                            .font(.title2.monospacedDigit())
                        Text(currency(model)).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Picker("Account", selection: $accountId) {
                        ForEach(model.accounts) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    .onAppear {
                        if accountId == nil { accountId = model.snapshot.file.settings.applePayAccount ?? model.openAccounts.first?.id }
                    }
                    TextField("Payee", text: $payee)
                        .onChange(of: payee) { _, p in
                            guard existing == nil, category.isEmpty,
                                  let c = FinanceMath.category(forPayee: p, in: model.snapshot.transactions) else { return }
                            category = c
                        }
                    if !movement {
                        Picker("Category", selection: $category) {
                            Text("None").tag("")
                            ForEach(model.snapshot.file.categories.filter { $0.income == income }) { c in
                                Label(c.name, systemImage: c.symbol).tag(c.name)
                            }
                            if !category.isEmpty && model.category(category) == nil { Text(category).tag(category) }
                        }
                    }
                    DatePicker("Date", selection: $date)
                }
                Section("Notes") {
                    TextField("Notes", text: $notes, axis: .vertical)
                }
                if let existing {
                    Section {
                        LabeledContent("Source", value: existing.source.label)
                        if existing.source == .frogshop {
                            Text(Self.shopNote(existing)).font(.footnote).foregroundStyle(.secondary)
                        }
                        Button(existing.transferId == nil ? "Delete Transaction" : "Delete Both Sides of the Transfer", role: .destructive) {
                            confirmDelete = true
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "New Transaction" : "Transaction")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(model) }.disabled(parsedAmount(amount) == nil || accountId == nil)
                }
            }
            .confirmationDialog("Delete?", isPresented: $confirmDelete) {
                Button("Delete", role: .destructive) {
                    if let id = existing?.id { model.run { try await $0.deleteTransaction(id) } }
                    dismiss()
                }
            }
        }
    }

    private static func shopNote(_ t: FinanceTransaction) -> String {
        if let bank = t.bankMatch {
            return "Linked to the Shop sale and confirmed by the bank line “\(bank.payee)”: the amount is what the bank received. If the sale is undone, the bank line stays."
        }
        return "Linked to the Shop sale: the name, date and amount follow the Shop, and it goes away if the sale is undone. Deleting it here stops recording this sale."
    }

    private func currency(_ model: FinanceModel) -> String {
        accountId.flatMap { model.snapshot.account($0)?.currency } ?? "EUR"
    }

    private func save(_ model: FinanceModel) {
        guard let value = parsedAmount(amount), let accountId else { return }
        let movement = existing?.source.isMovement ?? false
        let signed: Decimal = movement ? (existing!.amount < 0 ? -abs(value) : abs(value)) : (income ? abs(value) : -abs(value))
        if var t = existing {
            t.accountId = accountId
            t.amount = signed
            t.payee = payee
            t.category = category
            t.date = date
            t.notes = notes
            let copy = t
            model.run { try await $0.updateTransaction(copy) }
        } else {
            let t = FinanceTransaction(accountId: accountId, date: date, amount: signed, payee: payee, category: category, notes: notes)
            model.run { _ = try await $0.addTransaction(t) }
        }
        dismiss()
    }
}

// MARK: Account

private struct AccountEditor: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let existing: FinanceAccount?

    @State private var name = ""
    @State private var kind: FinanceAccountKind = .bank
    @State private var currency = "EUR"
    @State private var opening = "0"
    @State private var openingDate = Date()
    @State private var cards = ""
    @State private var colorHex = "#34C759"
    @State private var archived = false
    @State private var notes = ""

    init(existing: FinanceAccount?) {
        self.existing = existing
        if let a = existing {
            _name = State(initialValue: a.name)
            _kind = State(initialValue: a.kind)
            _currency = State(initialValue: a.currency)
            _opening = State(initialValue: amountText(a.openingBalance))
            _openingDate = State(initialValue: a.openingDate)
            _cards = State(initialValue: a.cards.joined(separator: ", "))
            _colorHex = State(initialValue: a.colorHex)
            _archived = State(initialValue: a.archived)
            _notes = State(initialValue: a.notes)
        }
    }

    var body: some View {
        let model = env.finance
        NavigationStack {
            Form {
                Section {
                    TextField("Name (Bank, Revolut, Cash…)", text: $name)
                    Picker("Kind", selection: $kind) {
                        ForEach(FinanceAccountKind.allCases, id: \.self) { Label($0.label, systemImage: $0.symbol).tag($0) }
                    }
                    CurrencyPickerRow(code: $currency)
                }
                Section {
                    TextField("Opening balance", text: $opening).keyboardType(.numbersAndPunctuation)
                    DatePicker("On", selection: $openingDate, displayedComponents: .date)
                } header: {
                    Text("Opening Balance")
                } footer: {
                    Text(kind.isLiability ? "What you owe, as a negative number (−3000)." : "The balance on that day; transactions after it add up from there.")
                }
                Section {
                    TextField("Card names, comma separated", text: $cards)
                } header: {
                    Text("Apple Pay Cards")
                } footer: {
                    Text("Payments made with these cards (as Shortcuts names them, e.g. “Revolut Visa”) are filed here.")
                }
                Section("Colour") {
                    ColorSwatchPicker(selection: $colorHex)
                }
                Section {
                    TextField("Notes", text: $notes, axis: .vertical)
                    if existing != nil { Toggle("Archived", isOn: $archived) }
                }
            }
            .navigationTitle(existing == nil ? "New Account" : "Edit Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(model) }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || parsedAmount(opening.isEmpty ? "0" : opening) == nil)
                }
            }
        }
    }

    private func save(_ model: FinanceModel) {
        var a = existing ?? FinanceAccount(name: name, kind: kind, openingDate: openingDate)
        a.name = name
        a.kind = kind
        a.currency = currency
        a.openingBalance = parsedAmount(opening.isEmpty ? "0" : opening) ?? 0
        a.openingDate = openingDate
        a.cards = cards.split(separator: ",").map { String($0) }
        a.colorHex = colorHex
        a.archived = archived
        a.notes = notes
        let copy = a
        let isNew = existing == nil
        model.run { store in
            if isNew { _ = try await store.addAccount(copy) } else { try await store.updateAccount(copy) }
        }
        dismiss()
    }
}

// MARK: Transfer, balance, budget

private struct TransferEditor: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var from: UUID?
    @State private var to: UUID?
    @State private var amount = ""
    @State private var received = ""
    @State private var date = Date()
    @State private var notes = ""

    init(from: UUID?) {
        _from = State(initialValue: from)
    }

    var body: some View {
        let model = env.finance
        let a = from.flatMap { model.snapshot.account($0) }
        let b = to.flatMap { model.snapshot.account($0) }
        NavigationStack {
            Form {
                Section {
                    Picker("From", selection: $from) {
                        ForEach(model.openAccounts) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    Picker("To", selection: $to) {
                        Text("Choose").tag(UUID?.none)
                        ForEach(model.openAccounts.filter { $0.id != from }) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                }
                Section {
                    HStack {
                        TextField("Amount", text: $amount).keyboardType(.decimalPad)
                        Text(a?.currency ?? "").foregroundStyle(.secondary)
                    }
                    if let a, let b, a.currency != b.currency {
                        HStack {
                            TextField("Received (optional)", text: $received).keyboardType(.decimalPad)
                            Text(b.currency).foregroundStyle(.secondary)
                        }
                    }
                    DatePicker("Date", selection: $date)
                    TextField("Notes", text: $notes)
                } footer: {
                    if let a, let b, a.currency != b.currency {
                        Text("Leave “Received” empty to convert with today's ECB rate.")
                    }
                }
            }
            .navigationTitle("Transfer")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { if from == nil { from = model.openAccounts.first?.id } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let from, let to, let value = parsedAmount(amount) else { return }
                        let got: Decimal? = received.isEmpty ? nil : parsedAmount(received).map { abs($0) }
                        let (when, text) = (date, notes)
                        model.run { store in
                            try await store.addTransfer(from: from, to: to, amount: abs(value), receivedAmount: got, date: when, notes: text)
                        }
                        dismiss()
                    }
                    .disabled(from == nil || to == nil || parsedAmount(amount) == nil)
                }
            }
        }
    }
}

private struct BalanceEditor: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let account: FinanceAccount
    @State private var value = ""
    @State private var date = Date()

    var body: some View {
        let model = env.finance
        NavigationStack {
            Form {
                Section {
                    LabeledContent("On file", value: model.balance(account).money(account.currency))
                    HStack {
                        TextField("Real balance", text: $value).keyboardType(.numbersAndPunctuation)
                        Text(account.currency).foregroundStyle(.secondary)
                    }
                    DatePicker("Date", selection: $date)
                } footer: {
                    Text("The difference is recorded as a balance correction; it doesn't count as spending or income.")
                }
            }
            .navigationTitle("Correct Balance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let target = parsedAmount(value) else { return }
                        let (id, when) = (account.id, date)
                        model.run { try await $0.setBalance(of: id, to: target, on: when) }
                        dismiss()
                    }
                    .disabled(parsedAmount(value) == nil)
                }
            }
        }
    }
}

private struct BudgetEditor: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let category: String
    @State private var value = ""

    var body: some View {
        let model = env.finance
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("Monthly budget", text: $value).keyboardType(.decimalPad)
                        Text("EUR").foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Leave empty to remove the budget.")
                }
            }
            .navigationTitle(category)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if let b = model.snapshot.file.budgets.first(where: { $0.category == category }) { value = amountText(b.monthly) }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let monthly = value.isEmpty ? nil : parsedAmount(value).map { abs($0) }
                        let name = category
                        model.run { try await $0.setBudget(name, monthly: monthly) }
                        dismiss()
                    }
                    .disabled(!value.isEmpty && parsedAmount(value) == nil)
                }
            }
        }
    }
}

// MARK: Holding

private struct HoldingEditor: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let existing: FinanceHolding?
    let accountId: UUID
    @State private var name = ""
    @State private var ticker = ""
    @State private var isin = ""
    @State private var units = ""
    @State private var price = ""
    @State private var currency = "EUR"
    @State private var cost = ""

    init(existing: FinanceHolding?, accountId: UUID) {
        self.existing = existing
        self.accountId = accountId
        if let h = existing {
            _name = State(initialValue: h.name)
            _ticker = State(initialValue: h.ticker)
            _isin = State(initialValue: h.isin)
            _units = State(initialValue: "\(h.units)")
            _price = State(initialValue: h.price.map { "\($0)" } ?? "")
            _currency = State(initialValue: h.currency)
            _cost = State(initialValue: h.costBasis.map(amountText) ?? "")
        }
    }

    var body: some View {
        let model = env.finance
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    TextField("Ticker (e.g. VWCE.DE)", text: $ticker)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    TextField("ISIN", text: $isin)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    TextField("Units", text: $units).keyboardType(.decimalPad)
                } footer: {
                    Text("Prices come from Yahoo Finance by ticker (found from the ISIN when the ticker is empty), refreshed a few times a day. Use the exchange suffix: .DE Xetra, .MI Milan, .AS Amsterdam, .L London.")
                }
                Section {
                    TextField("Price per unit", text: $price).keyboardType(.decimalPad)
                    CurrencyPickerRow(code: $currency)
                    TextField("Total paid (optional)", text: $cost).keyboardType(.decimalPad)
                } header: {
                    Text("Price")
                } footer: {
                    if let at = existing?.priceAt { Text("Last price: \(at.formatted(date: .abbreviated, time: .shortened)).") }
                }
                if let existing {
                    HoldingPlanSection(holding: model.holding(existing.id) ?? existing)
                } else {
                    Section {
                        EmptyView()
                    } footer: {
                        Text("Save the holding, then open it again to add a monthly investment plan.")
                    }
                }
                if let existing {
                    Section {
                        Button("Delete Holding", role: .destructive) {
                            let id = existing.id
                            model.run { try await $0.deleteHolding(id) }
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "New Holding" : "Holding")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(model) }.disabled(parsedAmount(units) == nil)
                }
            }
        }
    }

    private func save(_ model: FinanceModel) {
        guard let u = parsedAmount(units) else { return }
        let p = price.isEmpty ? nil : parsedAmount(price)
        // An investment plan may have moved the units and the total paid while this sheet was open: what wasn't
        // retyped keeps the value on file now.
        let current = existing.flatMap { model.holding($0.id) }
        var h = current ?? existing ?? FinanceHolding(accountId: accountId, name: name, ticker: ticker, isin: isin, units: u, price: p,
                                                      currency: currency, priceAt: nil)
        let priceChanged = existing?.price != p
        h.name = name
        h.ticker = ticker
        h.isin = isin
        if existing.map({ "\($0.units)" }) != units { h.units = u }
        if existing.map({ $0.costBasis.map(amountText) ?? "" }) != cost { h.costBasis = cost.isEmpty ? nil : parsedAmount(cost) }
        if priceChanged || existing == nil { h.price = p }
        h.currency = currency
        if priceChanged { h.priceAt = p == nil ? nil : Date() }
        let copy = h
        let isNew = existing == nil
        model.run { store in
            if isNew { _ = try await store.addHolding(copy) } else { try await store.updateHolding(copy) }
        }
        dismiss()
        Task { await model.refreshNow() }
    }
}

// MARK: Import

private struct ImportSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var accountId: UUID?
    @State private var picking = false
    @State private var working = false
    @State private var result: String?

    init(accountId: UUID?) {
        _accountId = State(initialValue: accountId)
    }

    var body: some View {
        let model = env.finance
        NavigationStack {
            Form {
                Section {
                    Picker("Into", selection: $accountId) {
                        ForEach(model.openAccounts) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    Button {
                        picking = true
                    } label: {
                        Label(working ? "Importing…" : "Choose a File", systemImage: "doc")
                    }
                    .disabled(accountId == nil || working)
                } footer: {
                    Text("CSV exports from banks and Revolut (columns found by their names: date, description, amount or debit/credit, category, fee, currency) and OFX/QFX statements. Rows already imported are skipped. Dates are read day first (05/03/2026 is 5 March).")
                }
                if let result {
                    Section("Result") { Text(result) }
                }
            }
            .navigationTitle("Import")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { if accountId == nil { accountId = model.openAccounts.first?.id } }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: Self.types) { outcome in
                guard case .success(let url) = outcome, let accountId else { return }
                working = true
                Task {
                    result = await model.importFile(url, into: accountId)
                    working = false
                }
            }
        }
    }

    static var types: [UTType] {
        var t: [UTType] = [.commaSeparatedText, .plainText, .text]
        for ext in ["ofx", "qfx", "tsv"] { if let u = UTType(filenameExtension: ext) { t.append(u) } }
        return t
    }
}

// MARK: Settings

private struct FinanceSettingsSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var newCategory = ""
    @State private var newIsIncome = false

    var body: some View {
        let model = env.finance
        let settings = model.snapshot.file.settings
        NavigationStack {
            Form {
                Section {
                    Picker("Unknown cards go to", selection: Binding(get: { settings.applePayAccount }, set: { id in
                        model.run { store in try await store.updateSettings { s in s.applePayAccount = id } }
                    })) {
                        Text("First account").tag(UUID?.none)
                        ForEach(model.openAccounts) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                } header: {
                    Text("Apple Pay")
                } footer: {
                    Text("In Shortcuts › Automation › New › Transaction (“When I tap with Apple Pay”), run immediately, add the action “Log Apple Pay Payment” (nowfrog) and pass the Shortcut Input's Amount, Merchant and Card or Pass. Payments wait in Finance/Inbox until nowfrog opens, then go to the account listing that card.")
                }
                Section {
                    Picker("FrogShop sales go to", selection: Binding(get: { settings.frogShopAccount }, set: { id in
                        model.setShopSalesAccount(id)
                    })) {
                        Text("Off").tag(UUID?.none)
                        ForEach(model.openAccounts) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    if settings.frogShopAccount != nil, let since = settings.frogShopSince {
                        LabeledContent("Recording sales since", value: since.formatted(date: .abbreviated, time: .omitted))
                    }
                } header: {
                    Text("FrogShop")
                } footer: {
                    Text("Each sale marked in the Shop from the day you switch this on becomes income on that account (category FrogShop, the item's name as payee, the sale date). A new price updates it; “Put back on sale” removes it. Deleting a sold item from the trash keeps the income (it means you were paid). A bank statement line for the same money (same account, ±3 days, within 5 %) is matched to the sale, never added twice. Earlier sales are not added.")
                }
                Section {
                    Toggle("Show Amounts", isOn: Binding(get: { settings.incomeAmountsInNotifications }, set: { on in
                        model.run { store in try await store.updateSettings { s in s.incomeAmountsInNotifications = on } }
                    }))
                } header: {
                    Text("Income Notifications")
                } footer: {
                    Text("“Did your salary arrive?” never shows the amount on the lock screen unless this is on.")
                }
                Section {
                    Toggle("Show Amounts in Today", isOn: Binding(get: { settings.amountsInToday }, set: { on in
                        model.run { store in try await store.updateSettings { s in s.amountsInToday = on } }
                    }))
                } header: {
                    Text("Today")
                } footer: {
                    Text("Off: when an investment plan executes, Today shows only “Investment plan executed: VWCE”, never units or amounts.")
                }
                Section {
                    Toggle("Allow Siri & Claude to read amounts", isOn: Binding(get: { settings.assistantAmounts }, set: { on in
                        model.run { store in try await store.updateSettings { s in s.assistantAmounts = on } }
                    }))
                } header: {
                    Text("Siri & Shortcuts")
                } footer: {
                    Text("Off: Siri, Shortcuts and Claude only get counts (how many expenses and incomes), never amounts. On: they can read amounts too, and only on an unlocked iPhone. Finance never goes to Spotlight.")
                }
                Section {
                    LabeledContent("ECB rates", value: model.snapshot.rates?.day ?? "Not yet")
                    Button(model.isRefreshing ? "Refreshing…" : "Refresh Rates and Prices") {
                        Task { await model.refreshNow() }
                    }
                    .disabled(model.isRefreshing)
                } header: {
                    Text("Exchange Rates")
                } footer: {
                    Text("Euro reference rates from the European Central Bank, once a day. Net worth and budgets are in euros at the latest rates.")
                }
                Section("Categories") {
                    ForEach(model.snapshot.file.categories) { c in
                        HStack {
                            SymbolBadge(symbol: c.symbol, colorHex: c.colorHex, size: 26)
                            Text(c.name)
                            Spacer()
                            if c.income { Text("Income").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    .onDelete { offsets in
                        var list = model.snapshot.file.categories
                        list.remove(atOffsets: offsets)
                        let copy = list
                        model.run { try await $0.saveCategories(copy) }
                    }
                    HStack {
                        TextField("New category", text: $newCategory)
                        Toggle("Income", isOn: $newIsIncome).labelsHidden()
                        Button("Add") {
                            var list = model.snapshot.file.categories
                            list.append(FinanceCategory(name: newCategory, symbol: newIsIncome ? "plus.circle.fill" : "tag.fill",
                                                        colorHex: newIsIncome ? "#34C759" : "#8E8E93", income: newIsIncome))
                            let copy = list
                            model.run { try await $0.saveCategories(copy) }
                            newCategory = ""
                        }
                        .disabled(newCategory.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Section {
                    Text("Finance lives in Files › nowfrog › Finance as JSON (accounts, one file per year of transactions, rates, net-worth history, investment plans), protected while the phone is locked and included in the nowfrog backup. It never appears in Spotlight, widgets or Siri.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Finance Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
