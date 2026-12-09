import Foundation

/// Expected income: definitions, answers to "Did it arrive?", and automatic matching with imported or typed lines.
public extension FinanceStore {
    /// Adds or updates an expected income. A new one is asked about from today on (an occurrence still in its
    /// window counts); existing transactions that match are linked at once.
    @discardableResult
    func saveIncome(_ draft: ExpectedIncome) throws -> ExpectedIncome {
        try ensureWritable()
        var x = draft
        x.name = x.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !x.name.isEmpty else { throw LifeStoreError.invalid("Give the income a name, like Salary.") }
        guard x.amount > 0 else { throw LifeStoreError.invalid("Enter the amount you expect, above zero.") }
        guard file.accounts.contains(where: { $0.id == x.accountId }) else {
            throw LifeStoreError.invalid("Choose the account the money arrives on.")
        }
        x.currency = try Self.currencyCode(x.currency)
        guard (1...31).contains(x.schedule.day) else { throw LifeStoreError.invalid("The day must be between 1 and 31.") }
        guard (1...12).contains(x.schedule.month) else { throw LifeStoreError.invalid("Choose a month.") }
        guard (0...15).contains(x.windowDays) else { throw LifeStoreError.invalid("The window can be 0 to 15 days.") }
        guard x.tolerancePercent >= 0, x.tolerancePercent <= 50 else {
            throw LifeStoreError.invalid("The amount tolerance can be 0 to 50 %.")
        }
        x.payer = x.payer.trimmingCharacters(in: .whitespacesAndNewlines)
        x.category = x.category.trimmingCharacters(in: .whitespacesAndNewlines)
        if x.category.isEmpty { x.category = "Salary" }
        let today = IncomeDay.of(now(), calendar)
        if let i = income.incomes.firstIndex(where: { $0.id == x.id }) {
            x.startDay = income.incomes[i].startDay ?? x.startDay ?? today
            income.incomes[i] = x
        } else {
            x.startDay = x.startDay ?? today
            income.incomes.append(x)
        }
        try saveIncomeFile(notify: false)
        try reconcileIncome()
        listeners.send(current)
        return x
    }

    /// Removes the income and its answers; the money already received stays.
    func deleteIncome(_ id: UUID) throws {
        try ensureWritable()
        income.incomes.removeAll { $0.id == id }
        income.records.removeAll { $0.incomeId == id }
        try saveIncomeFile()
    }

    /// "Yes, it arrived": records the money on the income's account (the expected amount, or `amount` when edited),
    /// once. A matching bank line already on file is linked instead. Dated now, or on the expected day when the
    /// answer comes after the window.
    func confirmIncome(_ id: UUID, period: String, amount: Decimal? = nil, date: Date? = nil) throws {
        try ensureWritable()
        try reconcileIncome()
        guard let inc = income.income(id) else { throw LifeStoreError.notFound }
        if income.record(id, period)?.status == .received { return }
        guard let expected = inc.schedule.expectedDay(period: period, calendar) else { throw LifeStoreError.notFound }
        guard let account = file.accounts.first(where: { $0.id == inc.accountId }) else { throw LifeStoreError.notFound }
        let externalId = "\(IncomeMatcher.promptPrefix)\(inc.id.uuidString):\(period)"
        if let existing = transactions.first(where: { $0.externalId == externalId }) {
            income.set(IncomeRecord(incomeId: id, period: period, status: .received, transactionId: existing.id, recordedByPrompt: true))
            try saveIncomeFile()
            return
        }
        let value = abs(amount ?? inc.amount)
        guard value > 0 else { throw LifeStoreError.invalid("Enter the amount that arrived.") }
        var native = value
        var notes = ""
        if inc.currency != account.currency {
            guard let converted = rates?.convert(value, from: inc.currency, to: account.currency) else {
                throw LifeStoreError.invalid("No exchange rate for \(inc.currency) yet. Open Finance while online, or enter the amount in \(account.currency).")
            }
            native = converted
            notes = "\(SubscriptionMath.format(value)) \(inc.currency)"
        }
        let today = IncomeDay.of(now(), calendar)
        let when = date ?? (today <= inc.windowEnd(of: expected, calendar) ? now() : expected.date(hour: 12, calendar))
        let t = try insert(FinanceTransaction(accountId: account.id, date: when, amount: native,
                                              payee: inc.payer.isEmpty ? inc.name : inc.payer, category: inc.category,
                                              notes: notes, source: .manual, externalId: externalId))
        income.set(IncomeRecord(incomeId: id, period: period, status: .received, transactionId: t.id, recordedByPrompt: true))
        try saveIncomeFile(notify: false)
        try saveYears([year(t)])
        log([t])
    }

    /// "Not yet": asked again tomorrow (after the window it becomes overdue).
    func snoozeIncome(_ id: UUID, period: String) throws {
        try ensureWritable()
        guard income.income(id) != nil else { throw LifeStoreError.notFound }
        if income.record(id, period)?.status == .received { return }
        let tomorrow = IncomeDay.of(now(), calendar).adding(days: 1, calendar)
        income.set(IncomeRecord(incomeId: id, period: period, status: .snoozed, askAgainOn: tomorrow))
        try saveIncomeFile()
    }

    /// "Didn't come this time": no more questions for this occurrence (a matching line found later still settles it).
    func skipIncome(_ id: UUID, period: String) throws {
        try ensureWritable()
        guard income.income(id) != nil else { throw LifeStoreError.notFound }
        let removed = try dropPromptPayment(id, period)
        income.set(IncomeRecord(incomeId: id, period: period, status: .skipped))
        try saveIncomeFile(notify: removed.isEmpty)
        if !removed.isEmpty { try saveYears(removed) }
    }

    /// Undoes an answer: the occurrence is open again and a payment recorded by "Yes" is deleted.
    func reopenIncome(_ id: UUID, period: String) throws {
        try ensureWritable()
        let removed = try dropPromptPayment(id, period)
        income.clear(id, period)
        try saveIncomeFile(notify: removed.isEmpty)
        if !removed.isEmpty { try saveYears(removed) }
    }

    /// The years whose files must be rewritten.
    private func dropPromptPayment(_ id: UUID, _ period: String) throws -> Set<Int> {
        guard let r = income.record(id, period), r.status == .received, r.recordedByPrompt, let tid = r.transactionId,
              let t = transactions.first(where: { $0.id == tid }) else { return [] }
        transactions.removeAll { $0.id == tid }
        return [year(t)]
    }

    /// Links new lines to open occurrences, drops links to deleted lines, and lets an imported bank line replace a
    /// "Yes" payment. Returns the bank lines that replaced one.
    @discardableResult
    internal func reconcileIncome() throws -> [UUID] {
        guard !income.incomes.isEmpty || !income.records.isEmpty else { return [] }
        let r = IncomeReconciler.run(income, transactions: transactions, accounts: file.accounts, rates: rates,
                                     today: IncomeDay.of(now(), calendar), calendar: calendar)
        if !r.removeTransactions.isEmpty {
            let gone = Set(r.removeTransactions)
            let years = Set(transactions.filter { gone.contains($0.id) }.map(year))
            transactions.removeAll { gone.contains($0.id) }
            income = r.file
            try saveIncomeFile(notify: false)
            try saveYears(years)
        } else if r.file != income {
            income = r.file
            try saveIncomeFile()
        }
        return r.replacements
    }

    internal func saveIncomeFile(notify: Bool = true) throws {
        try Self.write(income, to: directory.appendingPathComponent("income.json"))
        if notify { listeners.send(current) }
    }
}
