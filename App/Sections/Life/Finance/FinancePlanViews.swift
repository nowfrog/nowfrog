import SwiftUI
import NowfrogCore

// Investment plans (monthly ETF purchases): the plan on a holding, its executions and broker corrections, the
// plans of an account, the overview's monthly total and Today's line.

private func planNumber(_ text: String) -> Decimal? { FinanceParse.amount(text)?.value }

private func planUnits(_ value: Decimal) -> String { value.formatted(.number.precision(.fractionLength(0...6))) }

private func planMoneyText(_ value: Decimal) -> String { value.formatted(.number.precision(.fractionLength(2)).grouping(.never)) }

extension FinanceModel {
    var planToday: IncomeDay { IncomeDay.of(Date(), calendar) }

    func plan(forHolding id: UUID) -> InvestmentPlan? { snapshot.plans.plan(forHolding: id) }

    func holding(_ id: UUID) -> FinanceHolding? { snapshot.file.holdings.first { $0.id == id } }

    func nextExecution(_ p: InvestmentPlan) -> IncomeDay? { InvestmentPlanEngine.next(p, today: planToday, calendar: calendar) }

    func dayText(_ d: IncomeDay) -> String { d.date(hour: 12, calendar).formatted(date: .abbreviated, time: .omitted) }

    func planCurrency(_ p: InvestmentPlan) -> String { snapshot.account(p.fromAccountId)?.currency ?? "EUR" }

    /// The account of the last plan made, else the first bank account, else the first open account.
    var defaultPlanAccount: UUID? {
        let open = openAccounts
        if let last = snapshot.plans.plans.last?.fromAccountId, open.contains(where: { $0.id == last }) { return last }
        return (open.first { $0.kind == .bank } ?? open.first)?.id
    }

    /// Plans paying from or investing into the account.
    func plans(touching accountId: UUID) -> [InvestmentPlan] {
        snapshot.plans.plans.filter { p in
            p.fromAccountId == accountId || holding(p.holdingId)?.accountId == accountId
        }
    }

    func totalText(_ totals: [String: Decimal]) -> String {
        let parts = totals.sorted { $0.key < $1.key }.map { $0.value.money($0.key) }
        return parts.isEmpty ? Decimal(0).money("EUR") : parts.joined(separator: " + ")
    }

    /// Today's lines: executions dated today, and how many past ones a catch-up recorded today. Amounts only with
    /// the Finance setting "Show Amounts in Today".
    var planTodayLines: [String] {
        let today = planToday
        let showAmounts = snapshot.file.settings.amountsInToday
        var lines: [String] = []
        var caughtUp = 0
        for p in snapshot.plans.plans {
            guard let h = holding(p.holdingId) else { continue }
            for e in p.executions {
                if e.day == today {
                    lines.append(InvestmentPlanEngine.todayLine(e, holding: h, from: snapshot.account(p.fromAccountId), showAmounts: showAmounts))
                } else if e.day < today, IncomeDay.of(e.recordedAt, calendar) == today {
                    caughtUp += 1
                }
            }
        }
        if caughtUp > 0 {
            lines.append(caughtUp == 1 ? "Investment plans: 1 earlier execution recorded" : "Investment plans: \(caughtUp) earlier executions recorded")
        }
        return lines
    }
}

// MARK: Holding

/// The "Investment Plan" section of a holding: the plan, its next execution, what it bought this year, and the
/// executions and broker corrections.
struct HoldingPlanSection: View {
    @Environment(AppEnvironment.self) private var env
    let holding: FinanceHolding

    var body: some View {
        let model = env.finance
        let plan = model.plan(forHolding: holding.id)
        Section {
            if let plan {
                let currency = model.planCurrency(plan)
                let bought = InvestmentPlanEngine.bought(plan, year: model.planToday.year)
                let pending = plan.executions.filter(\.pending).count
                LabeledContent("Amount", value: plan.amount.money(currency))
                LabeledContent("Day", value: "\(plan.day) of each month")
                LabeledContent("From", value: model.snapshot.account(plan.fromAccountId)?.name ?? "—")
                if plan.fee > 0 { LabeledContent("Fee", value: plan.fee.money(currency)) }
                LabeledContent("Next execution", value: plan.active ? (model.nextExecution(plan).map { model.dayText($0) } ?? "—") : "Paused")
                LabeledContent("Bought this year", value: "\(bought.amount.money(currency)) · \(planUnits(bought.units)) units")
                if pending > 0 {
                    Label(pending == 1 ? "1 execution waiting for a price" : "\(pending) executions waiting for a price",
                          systemImage: "clock")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                NavigationLink("Edit Plan") { InvestmentPlanEditor(holding: holding, existing: plan) }
                NavigationLink("Executions (\(plan.executions.count))") { PlanExecutionsView(planId: plan.id) }
            } else {
                NavigationLink("Add Investment Plan") { InvestmentPlanEditor(holding: holding, existing: nil) }
            }
            NavigationLink("Set Units to Match Broker") { BrokerUnitsEditor(holdingId: holding.id) }
        } header: {
            Text("Investment Plan")
        } footer: {
            Text("Each execution moves the amount from the paying account to this holding's account (a transfer, never spending), adds units at that day's closing price (estimated until you enter the broker's figures) and adds the amount to the total paid.")
        }
    }
}

// MARK: Plan editor

struct InvestmentPlanEditor: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let holding: FinanceHolding
    let existing: InvestmentPlan?
    @State private var amount = ""
    @State private var day = 1
    @State private var fromAccountId: UUID?
    @State private var fee = ""
    @State private var start = Date()
    @State private var confirmDelete = false

    init(holding: FinanceHolding, existing: InvestmentPlan?) {
        self.holding = holding
        self.existing = existing
        if let p = existing {
            _amount = State(initialValue: planMoneyText(p.amount))
            _day = State(initialValue: p.day)
            _fromAccountId = State(initialValue: p.fromAccountId)
            _fee = State(initialValue: p.fee > 0 ? planMoneyText(p.fee) : "")
        }
    }

    var body: some View {
        let model = env.finance
        Form {
            Section {
                HStack {
                    TextField("Amount each month", text: $amount)
                        .keyboardType(.decimalPad)
                        .font(.title2.monospacedDigit())
                    Text(currency(model)).foregroundStyle(.secondary)
                }
                Picker("Day of the month", selection: $day) {
                    ForEach(1...28, id: \.self) { Text("\($0)").tag($0) }
                }
                Picker("From account", selection: $fromAccountId) {
                    ForEach(model.openAccounts) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                TextField("Fee per execution (optional)", text: $fee).keyboardType(.decimalPad)
            } header: {
                Text(holding.name)
            } footer: {
                Text("The broker takes the amount by direct debit on that day; a Saturday or Sunday moves it to the Monday after. The fee is part of the amount.")
            }
            Section {
                DatePicker("Record executions from", selection: $start, displayedComponents: .date)
            } footer: {
                Text(existing == nil
                     ? "From today by default. An earlier day records the past months now, with each day's closing price: lower the holding's units first if you already counted them."
                     : "Executions already recorded stay. Months before the last execution are never added.")
            }
            if let existing {
                Section {
                    if existing.active, let next = model.nextExecution(existing) {
                        LabeledContent("Next execution", value: model.dayText(next))
                    }
                    Button(existing.active ? "Pause Plan" : "Resume Plan") {
                        let id = existing.id
                        let active = !existing.active
                        model.run { try await $0.setPlanActive(id, active) }
                        dismiss()
                    }
                    Button("Delete Plan", role: .destructive) { confirmDelete = true }
                } footer: {
                    Text("A resumed plan starts again from today; the paused months are not bought. Deleting the plan keeps what it bought and the money it moved.")
                }
            }
        }
        .navigationTitle(existing == nil ? "New Investment Plan" : "Investment Plan")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save(model) }.disabled(planNumber(amount) == nil || fromAccountId == nil)
            }
        }
        .onAppear {
            if fromAccountId == nil { fromAccountId = model.defaultPlanAccount }
            if let existing { start = existing.startDay.date(hour: 12, model.calendar) }
        }
        .confirmationDialog("Delete this investment plan?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Plan", role: .destructive) {
                if let id = existing?.id { model.run { try await $0.deletePlan(id) } }
                dismiss()
            }
        }
    }

    private func currency(_ model: FinanceModel) -> String {
        fromAccountId.flatMap { model.snapshot.account($0)?.currency } ?? "EUR"
    }

    private func save(_ model: FinanceModel) {
        guard let value = planNumber(amount), let fromAccountId else { return }
        let feeValue = fee.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : (planNumber(fee) ?? 0)
        var p = existing ?? InvestmentPlan(holdingId: holding.id, amount: value, day: day, fromAccountId: fromAccountId,
                                           startDay: IncomeDay.of(start, model.calendar))
        p.amount = value
        p.day = day
        p.fromAccountId = fromAccountId
        p.fee = feeValue
        p.startDay = IncomeDay.of(start, model.calendar)
        let copy = p
        Task {
            do {
                _ = try await model.store.savePlan(copy)
                await model.runPlans()
            } catch {
                model.errorMessage = error.localizedDescription
            }
        }
        dismiss()
    }
}

// MARK: Executions

struct PlanExecutionsView: View {
    @Environment(AppEnvironment.self) private var env
    let planId: UUID

    var body: some View {
        let model = env.finance
        Group {
            if let plan = model.snapshot.plans.plan(planId), let h = model.holding(plan.holdingId) {
                let currency = model.planCurrency(plan)
                List {
                    if plan.executions.isEmpty {
                        Section { Text("Nothing bought yet.").foregroundStyle(.secondary) }
                    } else {
                        Section {
                            ForEach(Array(plan.executions.reversed())) { e in
                                NavigationLink {
                                    ExecutionEditor(planId: plan.id, execution: e, holding: h, currency: currency)
                                } label: {
                                    ExecutionRow(execution: e, holding: h, currency: currency, dayText: model.dayText(e.day))
                                }
                            }
                        } footer: {
                            Text("Units are estimated from the day's closing price (or the latest price until the close is known). Tap an execution to enter the exact units, price and amount from the broker's confirmation, or to delete one that didn't happen.")
                        }
                    }
                    if !plan.skipped.isEmpty {
                        Section("Deleted Months") {
                            Text(plan.skipped.sorted().joined(separator: ", ")).foregroundStyle(.secondary)
                        }
                    }
                    let adjustments = model.snapshot.plans.adjustments.filter { $0.holdingId == h.id }
                    if !adjustments.isEmpty {
                        Section("Broker Corrections") {
                            ForEach(Array(adjustments.reversed())) { a in
                                LabeledContent(model.dayText(a.day),
                                               value: (a.delta > 0 ? "+" : "") + planUnits(a.delta) + " → " + planUnits(a.units))
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            } else {
                ContentUnavailableView("No Plan", systemImage: "calendar.badge.exclamationmark")
            }
        }
        .navigationTitle("Executions")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ExecutionRow: View {
    let execution: PlanExecution
    let holding: FinanceHolding
    let currency: String
    let dayText: String

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(dayText)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(execution.amount.money(currency)).monospacedDigit()
                Text(status).font(.caption).foregroundStyle(execution.pending ? Color.orange : (execution.estimated ? Color.secondary : Color.green))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        guard let units = execution.units else { return "Price pending" }
        let price = execution.price.map { " × " + $0.money(holding.currency) } ?? ""
        return planUnits(units) + " units" + price
    }

    private var status: String {
        if execution.pending { return "Pending" }
        return execution.estimated ? "Estimated" : "Confirmed"
    }
}

private struct ExecutionEditor: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let planId: UUID
    let execution: PlanExecution
    let holding: FinanceHolding
    let currency: String
    @State private var units = ""
    @State private var price = ""
    @State private var amount = ""
    @State private var confirmDelete = false

    init(planId: UUID, execution: PlanExecution, holding: FinanceHolding, currency: String) {
        self.planId = planId
        self.execution = execution
        self.holding = holding
        self.currency = currency
        _units = State(initialValue: execution.units.map { NSDecimalNumber(decimal: $0).stringValue } ?? "")
        _price = State(initialValue: execution.price.map { NSDecimalNumber(decimal: $0).stringValue } ?? "")
        _amount = State(initialValue: planMoneyText(execution.amount))
    }

    var body: some View {
        let model = env.finance
        Form {
            Section {
                TextField("Units", text: $units).keyboardType(.decimalPad).font(.title2.monospacedDigit())
                HStack {
                    TextField("Price per unit", text: $price).keyboardType(.decimalPad)
                    Text(holding.currency).foregroundStyle(.secondary)
                }
                HStack {
                    TextField("Amount debited", text: $amount).keyboardType(.decimalPad)
                    Text(currency).foregroundStyle(.secondary)
                }
            } header: {
                Text(model.dayText(execution.day))
            } footer: {
                Text("From the broker's confirmation. The holding's units, its total paid and the debit on the paying account change by the difference; the execution is marked confirmed. Without a price, it is worked out from the amount invested.")
            }
            Section {
                LabeledContent("Status", value: execution.pending ? "Price pending" : (execution.estimated ? "Estimated" : "Confirmed"))
                if execution.fee > 0 { LabeledContent("Fee", value: execution.fee.money(currency)) }
                Button("Delete Execution", role: .destructive) { confirmDelete = true }
            } footer: {
                Text("Deleting removes its units, its cost and its transactions; that month is not bought again.")
            }
        }
        .navigationTitle("Execution")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save(model) }.disabled(parsedUnits == nil)
            }
        }
        .confirmationDialog("Delete this execution?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Execution", role: .destructive) {
                let plan = planId, id = execution.id
                model.run { try await $0.deleteExecution(plan: plan, execution: id) }
                dismiss()
            }
        }
    }

    /// Typed units, else worked out from a typed price.
    private var parsedUnits: Decimal? {
        if let u = planNumber(units), u > 0 { return u }
        if let p = planNumber(price), p > 0 { return execution.invested / p }
        return nil
    }

    private func save(_ model: FinanceModel) {
        guard let u = parsedUnits else { return }
        let p = planNumber(price)
        let a = planNumber(amount)
        let plan = planId, id = execution.id
        model.run { try await $0.editExecution(plan: plan, execution: id, units: u, price: p, amount: a) }
        dismiss()
    }
}

// MARK: Broker match

struct BrokerUnitsEditor: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let holdingId: UUID
    @State private var units = ""

    var body: some View {
        let model = env.finance
        let current = model.holding(holdingId)?.units ?? 0
        Form {
            Section {
                LabeledContent("Units on file", value: planUnits(current))
                TextField("Units at the broker", text: $units).keyboardType(.decimalPad).font(.title2.monospacedDigit())
            } footer: {
                Text("Sets the holding's total to the broker's figure, recorded as a correction. The total paid is not changed, and executions up to today keep their estimates without moving the total again.")
            }
        }
        .navigationTitle("Match Broker")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    guard let u = planNumber(units) else { return }
                    let id = holdingId
                    model.run { try await $0.setUnits(ofHolding: id, to: u, on: Date()) }
                    dismiss()
                }
                .disabled(planNumber(units) == nil)
            }
        }
    }
}

// MARK: Lists

struct PlanRow: View {
    @Environment(AppEnvironment.self) private var env
    let plan: InvestmentPlan

    var body: some View {
        let model = env.finance
        let name = model.holding(plan.holdingId)?.name ?? "Holding"
        let from = model.snapshot.account(plan.fromAccountId)?.name ?? "—"
        HStack(spacing: 12) {
            SymbolBadge(symbol: "calendar.badge.plus", colorHex: "#30B0C7", size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text("Day \(plan.day) · from \(from)").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(plan.amount.money(model.planCurrency(plan)) + "/mo").monospacedDigit()
                Text(plan.active ? (model.nextExecution(plan).map { "Next " + model.dayText($0) } ?? "") : "Paused")
                    .font(.subheadline)
                    .foregroundStyle(plan.active ? Color.secondary : Color.orange)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The overview's investment plans: every plan and the monthly total of the active ones.
struct FinancePlansOverviewSection: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var sheet: FinanceSheet?

    var body: some View {
        let model = env.finance
        let plans = model.snapshot.plans.plans
        if !plans.isEmpty {
            Section {
                ForEach(plans) { p in
                    Button {
                        if let h = model.holding(p.holdingId) { sheet = .editHolding(h) }
                    } label: {
                        PlanRow(plan: p)
                    }
                    .foregroundStyle(.primary)
                }
                LabeledContent("Monthly total", value: model.totalText(InvestmentPlanEngine.monthlyTotal(model.snapshot.plans,
                                                                                                        accounts: model.accounts)))
                    .monospacedDigit()
            } header: {
                Text("Investment Plans")
            } footer: {
                Text("Recorded automatically on each execution day as a transfer to the broker account and units of the holding.")
            }
        }
    }
}

/// An account's plans (paying from it or buying into it) and their monthly total.
struct AccountPlansSection: View {
    @Environment(AppEnvironment.self) private var env
    let accountId: UUID
    @Binding var sheet: FinanceSheet?

    var body: some View {
        let model = env.finance
        let plans = model.plans(touching: accountId)
        if !plans.isEmpty {
            Section("Investment Plans") {
                ForEach(plans) { p in
                    Button {
                        if let h = model.holding(p.holdingId) { sheet = .editHolding(h) }
                    } label: {
                        PlanRow(plan: p)
                    }
                    .foregroundStyle(.primary)
                }
                LabeledContent("Monthly total",
                               value: model.totalText(InvestmentPlanEngine.monthlyTotal(model.snapshot.plans, holdings: model.snapshot.file.holdings,
                                                                                        accounts: model.accounts, account: accountId)))
                    .monospacedDigit()
            }
        }
    }
}

// MARK: Today

/// Today's line when an investment plan executes: names only unless "Show Amounts in Today" is on in Finance.
struct FinancePlanTodayRow: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let lines = env.finance.planTodayLines
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(lines, id: \.self) { line in
                    HStack(spacing: 10) {
                        Image(systemName: "chart.line.uptrend.xyaxis").foregroundStyle(Color.green)
                        Text(line).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Spacer(minLength: 0)
                    }
                }
            }
            .card()
        }
    }
}
