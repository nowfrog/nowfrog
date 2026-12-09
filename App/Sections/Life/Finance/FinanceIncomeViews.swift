import SwiftUI
import NowfrogCore

/// Which occurrence the "Did it arrive?" sheet is about.
struct IncomePromptRequest: Identifiable, Hashable {
    let incomeId: UUID
    let period: String
    var id: String { "\(incomeId.uuidString):\(period)" }
}

// MARK: Model

extension FinanceModel {
    var incomeToday: IncomeDay { IncomeDay.of(Date(), calendar) }

    /// Recent, current and next occurrences of every active income.
    var incomeOccurrences: [IncomeOccurrence] {
        IncomePlanner.occurrences(snapshot.income, today: incomeToday, calendar: calendar)
    }

    /// Due today (not put off with "Not yet") or overdue: what Today and the overview ask about.
    var incomeToAnswer: [IncomeOccurrence] {
        incomeOccurrences.filter { $0.askToday || $0.state == .overdue }
    }

    func occurrence(_ request: IncomePromptRequest) -> IncomeOccurrence? {
        IncomePlanner.occurrences(snapshot.income, today: incomeToday, calendar: calendar, upcomingPerIncome: 3)
            .first { $0.income.id == request.incomeId && $0.period == request.period }
    }

    func ask(_ o: IncomeOccurrence) {
        incomePrompt = IncomePromptRequest(incomeId: o.income.id, period: o.period)
    }

    /// A notification's answer. Yes and Not yet may run with the app in the background: the notifications are
    /// rescheduled before returning.
    func handle(_ answer: IncomeNotificationAnswer) async {
        let request = IncomePromptRequest(incomeId: answer.incomeId, period: answer.period)
        switch answer.kind {
        case .yes:
            do {
                try await store.confirmIncome(answer.incomeId, period: answer.period)
            } catch {
                incomePrompt = request          // e.g. no exchange rate yet: asked again in the app
            }
        case .notYet:
            try? await store.snoozeIncome(answer.incomeId, period: answer.period)
        case .edit:
            incomePrompt = request
        }
        await applyIncomeNotifications()
    }

    func scheduleIncomeNotifications(delay: Int = 800) {
        incomeTask?.cancel()
        incomeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled, let self else { return }
            await self.applyIncomeNotifications()
        }
    }

    /// Reads the files again (this may run before the screens loaded them) and replaces the income notifications.
    /// Nothing changes while the files can't be read (phone locked).
    func applyIncomeNotifications() async {
        let snap = await store.snapshot()
        guard await store.lastReport.skipped.isEmpty else { return }
        let now = Date()
        let calendar = self.calendar
        let plan = IncomePlanner.notifications(snap.income, accounts: snap.file.accounts, now: now, calendar: calendar,
                                               showAmounts: snap.file.settings.incomeAmountsInNotifications)
        let current = IncomePlanner.occurrences(snap.income, today: IncomeDay.of(now, calendar), calendar: calendar)
        let open = Set(current.filter { $0.state == .due || $0.state == .upcoming }.map { "\($0.income.id.uuidString):\($0.period)" })
        await FinanceIncomeNotifications.apply(plan, open: open)
    }

    /// Income still expected this month, in euros (for the month's projection).
    func incomeStillExpected(_ month: DateInterval) -> IncomeProjection {
        IncomePlanner.stillExpected(snapshot.income, in: month, today: incomeToday, calendar: calendar, rates: snapshot.rates)
    }
}

enum IncomeFormat {
    static func day(_ d: IncomeDay, _ calendar: Calendar) -> String {
        d.date(hour: 12, calendar).formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    static func status(_ o: IncomeOccurrence, _ calendar: Calendar) -> String {
        switch o.state {
        case .upcoming: return "Expected " + day(o.expected, calendar)
        case .due:
            return o.expected == IncomeDay.of(Date(), calendar) ? "Expected today" : "Expected since " + day(o.expected, calendar)
        case .overdue: return "Overdue · expected " + day(o.expected, calendar)
        case .received: return "Arrived · " + day(o.expected, calendar)
        case .skipped: return "Didn't come · " + day(o.expected, calendar)
        }
    }
}

// MARK: Overview section

/// Finance › Overview: incomes to confirm (with Arrived / Edit / Not yet), the next expected ones, those received.
struct FinanceIncomeSection: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var sheet: FinanceSheet?

    var body: some View {
        let model = env.finance
        let list = model.incomeOccurrences
        let ask = list.filter { $0.state == .due || $0.state == .overdue }
        let rest = list.filter { $0.state == .upcoming || $0.state == .received }
        let shown = Set(list.map(\.income.id))
        let paused = model.snapshot.income.incomes.filter { !shown.contains($0.id) }
        Section {
            ForEach(ask) { o in
                IncomeAskRow(occurrence: o, sheet: $sheet)
            }
            ForEach(rest) { o in
                Button { sheet = .editIncome(o.income) } label: { IncomeRow(occurrence: o) }
                    .foregroundStyle(.primary)
                    .swipeActions(edge: .trailing) {
                        if o.state == .received && o.record?.recordedByPrompt == true {
                            Button("Undo") {
                                let id = o.income.id, period = o.period
                                model.run { try await $0.reopenIncome(id, period: period) }
                            }
                        } else if o.state == .upcoming {
                            Button("Arrived") { model.ask(o) }.tint(.green)
                        }
                    }
            }
            ForEach(paused) { income in
                Button { sheet = .editIncome(income) } label: {
                    HStack(spacing: 12) {
                        SymbolBadge(symbol: "pause.fill", colorHex: "#8E8E93", size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(income.name)
                            Text(income.active ? income.scheduleText : "Paused").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .foregroundStyle(.primary)
            }
            Button { sheet = .newIncome } label: { Label("Add Expected Income", systemImage: "plus.circle") }
                .disabled(model.openAccounts.isEmpty)
        } header: {
            Text("Expected Income")
        } footer: {
            Text("Salary, 13th month, rent received… On the day, nowfrog asks whether it arrived. A bank import or an entry that matches settles it by itself, and an imported line replaces the one recorded by “Yes”.")
        }
    }
}

private struct IncomeRow: View {
    @Environment(AppEnvironment.self) private var env
    let occurrence: IncomeOccurrence

    var body: some View {
        let model = env.finance
        let o = occurrence
        let account = model.snapshot.account(o.income.accountId)
        HStack(spacing: 12) {
            SymbolBadge(symbol: o.state == .received ? "checkmark" : "calendar.badge.clock",
                        colorHex: o.state == .received ? "#34C759" : "#5E5CE6", size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(o.income.name)
                Text([IncomeFormat.status(o, model.calendar), account?.name ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Text(o.income.amount.money(o.income.currency))
                .monospacedDigit()
                .foregroundStyle(o.state == .received ? Color.green : Color.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct IncomeAskRow: View {
    @Environment(AppEnvironment.self) private var env
    let occurrence: IncomeOccurrence
    @Binding var sheet: FinanceSheet?

    var body: some View {
        let model = env.finance
        let o = occurrence
        let id = o.income.id
        let period = o.period
        VStack(alignment: .leading, spacing: 10) {
            Button { sheet = .editIncome(o.income) } label: { IncomeRow(occurrence: o) }
                .buttonStyle(.plain)
            Text(o.state == .overdue ? "It hasn't been confirmed. Did it arrive?" : IncomePlanner.title(o.income.name))
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 8) {
                Button("Arrived") { model.run { try await $0.confirmIncome(id, period: period) } }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                Button("Edit Amount") { model.ask(o) }
                    .buttonStyle(.bordered)
                if o.state == .overdue {
                    Button("Didn't Come") { model.run { try await $0.skipIncome(id, period: period) } }
                        .buttonStyle(.bordered)
                } else if o.askToday {
                    Button("Not Yet") { model.run { try await $0.snoozeIncome(id, period: period) } }
                        .buttonStyle(.bordered)
                }
            }
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}

// MARK: Today

/// Today's row for incomes waiting for an answer: names only, never amounts (Finance stays private outside Finance).
struct FinanceIncomeTodayRow: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.finance
        let list = model.incomeToAnswer
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(list) { o in
                    Button {
                        model.ask(o)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: o.state == .overdue ? "exclamationmark.circle.fill" : "banknote")
                                .foregroundStyle(o.state == .overdue ? Color.orange : Color.green)
                            Text("\(o.income.name): \(o.state == .overdue ? "overdue, confirm arrival" : "confirm arrival")")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .card()
        }
    }
}

// MARK: Prompt sheet

extension View {
    /// The "Did it arrive?" sheet, wherever the app is (notification's Edit amount, Today, Finance).
    func financeIncomePrompt() -> some View { modifier(FinanceIncomePromptModifier()) }
}

private struct FinanceIncomePromptModifier: ViewModifier {
    @Environment(AppEnvironment.self) private var env

    func body(content: Content) -> some View {
        @Bindable var model = env.finance
        content.sheet(item: $model.incomePrompt) { request in
            IncomeConfirmSheet(request: request)
                .environment(env)
        }
    }
}

struct IncomeConfirmSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let request: IncomePromptRequest

    @State private var amount = ""
    @State private var date = Date()
    @State private var prepared = false
    @State private var problem: String?

    var body: some View {
        let model = env.finance
        let o = model.occurrence(request)
        let income = o?.income ?? model.snapshot.income.income(request.incomeId)
        NavigationStack {
            Form {
                if let income {
                    Section {
                        HStack {
                            TextField("Amount", text: $amount)
                                .keyboardType(.decimalPad)
                                .font(.title2.monospacedDigit())
                            Text(income.currency).foregroundStyle(.secondary)
                        }
                        DatePicker("Arrived", selection: $date)
                    } header: {
                        Text(IncomePlanner.title(income.name))
                    } footer: {
                        Text(footer(o, income, model))
                    }
                    Section {
                        if o?.state != .received {
                            Button("Not Yet") { snooze() }
                            Button("Didn't Come This Time") { skip() }
                        }
                    }
                    if let problem {
                        Section { Text(problem).foregroundStyle(.red) }
                    }
                } else {
                    Text("This income no longer exists.").foregroundStyle(.secondary)
                }
            }
            .navigationTitle(income?.name ?? "Income")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Arrived") { record() }
                        .disabled(income == nil || o?.state == .received || FinanceParse.amount(amount) == nil)
                }
            }
            .onAppear { prepare(o, income) }
        }
    }

    private func footer(_ o: IncomeOccurrence?, _ income: ExpectedIncome, _ model: FinanceModel) -> String {
        var parts: [String] = []
        if let o { parts.append(IncomeFormat.status(o, model.calendar)) }
        if let a = model.snapshot.account(income.accountId) { parts.append("Recorded on \(a.name)") }
        if o?.state == .received { parts.append("Already recorded.") }
        return parts.joined(separator: " · ")
    }

    private func prepare(_ o: IncomeOccurrence?, _ income: ExpectedIncome?) {
        guard !prepared, let income else { return }
        prepared = true
        amount = income.amount.formatted(.number.precision(.fractionLength(2)).grouping(.never))
        if let o, o.windowEnd < env.finance.incomeToday {
            date = o.expected.date(hour: 12, env.finance.calendar)
        }
    }

    private func snooze() {
        let id = request.incomeId, period = request.period
        answer { try await $0.snoozeIncome(id, period: period) }
    }

    private func skip() {
        let id = request.incomeId, period = request.period
        answer { try await $0.skipIncome(id, period: period) }
    }

    private func record() {
        guard let value = FinanceParse.amount(amount)?.value else { return }
        let id = request.incomeId, period = request.period, when = date
        answer { try await $0.confirmIncome(id, period: period, amount: abs(value), date: when) }
    }

    private func answer(_ work: @escaping @Sendable (FinanceStore) async throws -> Void) {
        let store = env.finance.store
        Task {
            do {
                try await work(store)
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

// MARK: Editor

struct IncomeEditor: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let existing: ExpectedIncome?

    @State private var name = "Salary"
    @State private var amount = ""
    @State private var currency = "EUR"
    @State private var accountId: UUID?
    @State private var frequency: IncomeFrequency = .monthly
    @State private var month = 12
    @State private var rule: IncomeDayRule = .dayOfMonth
    @State private var day = 27
    @State private var shift: IncomeWeekendShift = .before
    @State private var windowDays = 3
    @State private var tolerance = 5
    @State private var payer = ""
    @State private var category = "Salary"
    @State private var active = true
    @State private var confirmDelete = false

    init(existing: ExpectedIncome?) {
        self.existing = existing
        if let x = existing {
            _name = State(initialValue: x.name)
            _amount = State(initialValue: x.amount.formatted(.number.precision(.fractionLength(2)).grouping(.never)))
            _currency = State(initialValue: x.currency)
            _accountId = State(initialValue: x.accountId)
            _frequency = State(initialValue: x.schedule.frequency)
            _month = State(initialValue: x.schedule.month)
            _rule = State(initialValue: x.schedule.rule)
            _day = State(initialValue: x.schedule.day)
            _shift = State(initialValue: x.schedule.shift)
            _windowDays = State(initialValue: x.windowDays)
            _tolerance = State(initialValue: NSDecimalNumber(decimal: x.tolerancePercent).intValue)
            _payer = State(initialValue: x.payer)
            _category = State(initialValue: x.category)
            _active = State(initialValue: x.active)
        }
    }

    private var schedule: IncomeSchedule {
        IncomeSchedule(frequency: frequency, month: month, rule: rule, day: day, shift: shift)
    }

    var body: some View {
        let model = env.finance
        NavigationStack {
            Form {
                Section {
                    TextField("Name (Salary, 13th month…)", text: $name)
                    HStack {
                        TextField("Amount", text: $amount)
                            .keyboardType(.decimalPad)
                            .font(.title3.monospacedDigit())
                        TextField("EUR", text: $currency)
                            .textInputAutocapitalization(.characters)
                            .frame(width: 56)
                            .foregroundStyle(.secondary)
                    }
                    Picker("Account", selection: $accountId) {
                        ForEach(model.openAccounts) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    .onAppear {
                        guard accountId == nil, let first = model.openAccounts.first else { return }
                        accountId = first.id
                        currency = first.currency
                    }
                    .onChange(of: accountId) { _, id in
                        if existing == nil, let a = id.flatMap({ model.snapshot.account($0) }) { currency = a.currency }
                    }
                    Picker("Category", selection: $category) {
                        ForEach(model.snapshot.file.categories.filter(\.income)) { c in
                            Label(c.name, systemImage: c.symbol).tag(c.name)
                        }
                        if model.category(category) == nil { Text(category).tag(category) }
                    }
                }
                scheduleSection
                Section {
                    Stepper("Ask for \(windowDays) day\(windowDays == 1 ? "" : "s") after", value: $windowDays, in: 0...15)
                    Stepper("Amount within ±\(tolerance) %", value: $tolerance, in: 0...20)
                    TextField("Payer or memo text (optional)", text: $payer)
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("Matching")
                } footer: {
                    Text("A bank import or an entry on this account within the window and the tolerance settles it by itself. With a payer text, only lines whose payee or memo contain it.")
                }
                Section {
                    Toggle("Active", isOn: $active)
                    if existing != nil {
                        Button("Delete Expected Income", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(existing == nil ? "Expected Income" : name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(model) }.disabled(FinanceParse.amount(amount) == nil || accountId == nil)
                }
            }
            .confirmationDialog("Delete this expected income? Money already received stays.", isPresented: $confirmDelete,
                                titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    if let id = existing?.id { model.run { try await $0.deleteIncome(id) } }
                    dismiss()
                }
            }
        }
    }

    @ViewBuilder private var scheduleSection: some View {
        let calendar = env.finance.calendar
        Section {
            Picker("Repeats", selection: $frequency) {
                Text("Monthly").tag(IncomeFrequency.monthly)
                Text("Yearly").tag(IncomeFrequency.yearly)
            }
            .pickerStyle(.segmented)
            if frequency == .yearly {
                Picker("Month", selection: $month) {
                    ForEach(1...12, id: \.self) { m in Text(calendar.monthSymbols[m - 1]).tag(m) }
                }
            }
            Picker("Paid on", selection: $rule) {
                Text("A day of the month").tag(IncomeDayRule.dayOfMonth)
                Text("Last business day").tag(IncomeDayRule.lastBusinessDay)
            }
            if rule == .dayOfMonth {
                Stepper("Day \(day)", value: $day, in: 1...31)
                Picker("On a weekend", selection: $shift) {
                    ForEach(IncomeWeekendShift.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
        } header: {
            Text("When")
        } footer: {
            Text(nextText(calendar))
        }
    }

    private func nextText(_ calendar: Calendar) -> String {
        let today = IncomeDay.of(Date(), calendar)
        let next = schedule.occurrences(from: today, through: today.adding(days: 400, calendar), calendar).prefix(2)
        guard !next.isEmpty else { return "" }
        return "Next: " + next.map { IncomeFormat.day($0.day, calendar) }.joined(separator: ", then ")
            + ". Days past the month's end use its last day; public holidays aren't known."
    }

    private func save(_ model: FinanceModel) {
        guard let value = FinanceParse.amount(amount)?.value, let accountId else { return }
        var x = existing ?? ExpectedIncome(name: name, amount: abs(value), accountId: accountId, schedule: schedule)
        x.name = name
        x.amount = abs(value)
        x.currency = currency
        x.accountId = accountId
        x.schedule = schedule
        x.windowDays = windowDays
        x.tolerancePercent = Decimal(tolerance)
        x.payer = payer
        x.category = category
        x.active = active
        let draft = x
        model.run { _ = try await $0.saveIncome(draft) }
        dismiss()
    }
}
