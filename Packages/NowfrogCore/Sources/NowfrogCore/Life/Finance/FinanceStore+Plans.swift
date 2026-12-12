import Foundation

/// A holding whose plan executions need daily closes from `from` on.
public struct PlanPriceNeed: Equatable, Sendable {
    public var holdingId: UUID
    public var ticker: String
    public var isin: String
    public var from: IncomeDay
}

/// Investment plans: definitions, the run that records executions (on launch, on coming back and on refresh),
/// and the corrections from the broker's confirmations.
public extension FinanceStore {
    /// Adds or updates the plan of a holding (one per holding). Executions already recorded are kept as they are.
    @discardableResult
    func savePlan(_ draft: InvestmentPlan) throws -> InvestmentPlan {
        try ensureWritable()
        var p = draft
        guard file.holdings.contains(where: { $0.id == p.holdingId }) else { throw LifeStoreError.notFound }
        guard p.amount > 0 else { throw LifeStoreError.invalid("Enter the amount invested each month, above zero.") }
        guard p.fee >= 0, p.fee < p.amount else { throw LifeStoreError.invalid("The fee must be at least zero and below the amount.") }
        guard (1...28).contains(p.schedule.day) else { throw LifeStoreError.invalid("The day must be between 1 and 28.") }
        guard file.accounts.contains(where: { $0.id == p.fromAccountId }) else {
            throw LifeStoreError.invalid("Choose the account the money is taken from.")
        }
        p.amount = FinanceMath.round(p.amount)
        p.fee = FinanceMath.round(p.fee)
        p.schedule = InvestmentPlan.schedule(day: p.schedule.day)
        if let i = plans.plans.firstIndex(where: { $0.id == p.id }) {
            p.holdingId = plans.plans[i].holdingId
            p.executions = plans.plans[i].executions
            p.skipped = plans.plans[i].skipped
            // Resuming doesn't buy the paused months: it starts again from today (unless a start day is given now).
            let today = IncomeDay.of(now(), calendar)
            if !plans.plans[i].active, p.active, p.startDay == plans.plans[i].startDay, p.startDay < today { p.startDay = today }
            plans.plans[i] = p
        } else {
            guard plans.plan(forHolding: p.holdingId) == nil else {
                throw LifeStoreError.invalid("This holding already has an investment plan.")
            }
            p.executions = []
            p.skipped = []
            plans.plans.append(p)
        }
        try savePlansFile()
        return p
    }

    /// Removes the plan; what it bought and the money it moved stay.
    func deletePlan(_ id: UUID) throws {
        try ensureWritable()
        guard plans.plan(id) != nil else { throw LifeStoreError.notFound }
        plans.plans.removeAll { $0.id == id }
        try savePlansFile()
    }

    /// The holdings whose executions want a daily close, and from which day.
    func planPriceNeeds() -> [PlanPriceNeed] {
        guard (try? ensureWritable()) != nil else { return [] }
        let today = IncomeDay.of(now(), calendar)
        var out: [PlanPriceNeed] = []
        for p in plans.plans {
            guard let h = file.holdings.first(where: { $0.id == p.holdingId }) else { continue }
            var days = InvestmentPlanEngine.due(p, today: today, calendar: calendar).map(\.day)
            days += p.executions.filter { $0.pending || ($0.estimated && $0.priceSource == .latest) }.map(\.day)
            guard let first = days.min() else { continue }
            out.append(PlanPriceNeed(holdingId: h.id, ticker: h.ticker, isin: h.isin, from: first))
        }
        return out
    }

    /// Records every due execution (catching up on months the app wasn't opened), prices pending ones with the
    /// closes given (else the latest known price), and refines provisional prices. Safe to call any number of times.
    @discardableResult
    func runInvestmentPlans(histories: [UUID: FinancePriceHistory] = [:]) throws -> PlanRunResult {
        try ensureWritable()
        let r = InvestmentPlanEngine.run(plans, holdings: file.holdings, accounts: file.accounts, rates: rates,
                                         histories: histories, today: IncomeDay.of(now(), calendar), now: now(), calendar: calendar)
        guard r.plans != plans || r.holdings != file.holdings || !r.transactions.isEmpty else { return r }
        var years = Set<Int>()
        for t in r.transactions { years.insert(year(try insert(t))) }
        file.holdings = r.holdings
        plans = r.plans
        try savePlansFile(notify: false)
        try saveFile(notify: years.isEmpty)
        if !years.isEmpty { try saveYears(years) }
        return r
    }

    /// Pauses or resumes a plan (a resumed plan does not buy the months it was paused: it starts again from today).
    func setPlanActive(_ id: UUID, _ active: Bool) throws {
        try ensureWritable()
        guard let i = plans.plans.firstIndex(where: { $0.id == id }) else { throw LifeStoreError.notFound }
        var p = plans.plans[i]
        guard p.active != active else { return }
        p.active = active
        _ = try savePlan(p)
    }

    /// The real figures from the broker's confirmation: units (and price; else worked out from what was invested),
    /// and the amount debited when it differs. The execution is no longer an estimate; the holding's units, its cost
    /// basis and the execution's transactions follow (the units only when no later broker match already set the total).
    func editExecution(plan planId: UUID, execution executionId: UUID, units: Decimal, price: Decimal? = nil,
                       amount: Decimal? = nil) throws {
        try ensureWritable()
        guard units > 0 else { throw LifeStoreError.invalid("Enter the units bought, above zero.") }
        if let price, price <= 0 { throw LifeStoreError.invalid("The price must be above zero.") }
        guard let pi = plans.plans.firstIndex(where: { $0.id == planId }),
              let ei = plans.plans[pi].executions.firstIndex(where: { $0.id == executionId }) else { throw LifeStoreError.notFound }
        let plan = plans.plans[pi]
        var e = plan.executions[ei]
        var years = Set<Int>()
        if let amount, FinanceMath.round(amount) != e.amount {
            let newAmount = FinanceMath.round(amount)
            guard newAmount > e.fee, e.amount > 0 else {
                throw LifeStoreError.invalid("The amount must be above the fee.")
            }
            let ratio = newAmount / e.amount
            let newCost = FinanceMath.round(e.cost * ratio)
            let newInvested = e.amount > e.fee ? FinanceMath.round(e.invested * (newAmount - e.fee) / (e.amount - e.fee)) : newAmount - e.fee
            if let hi = file.holdings.firstIndex(where: { $0.id == plan.holdingId }), let basis = file.holdings[hi].costBasis {
                file.holdings[hi].costBasis = max(0, basis + newCost - e.cost)
            }
            if let link = e.transferId {
                for i in transactions.indices where transactions[i].transferId == link {
                    let leg = transactions[i].externalId ?? ""
                    years.insert(year(transactions[i]))
                    transactions[i].amount = leg.hasSuffix(":out") ? -newAmount : FinanceMath.round(transactions[i].amount * ratio)
                }
            }
            e.amount = newAmount
            e.cost = newCost
            e.invested = newInvested
        }
        let newUnits = FinanceMath.round(units, scale: 6)
        if let hi = file.holdings.firstIndex(where: { $0.id == plan.holdingId }), counts(e, plan.holdingId) {
            file.holdings[hi].units = max(0, file.holdings[hi].units + newUnits - (e.units ?? 0))
        }
        e.units = newUnits
        e.price = FinanceMath.round(price ?? (e.invested / newUnits), scale: 4)
        e.priceSource = .manual
        e.estimated = false
        plans.plans[pi].executions[ei] = e
        try savePlansFile(notify: false)
        try saveFile(notify: years.isEmpty)
        if !years.isEmpty { try saveYears(years) }
    }

    /// Kept for callers that only confirm units and price.
    func confirmExecution(plan planId: UUID, execution executionId: UUID, units: Decimal, price: Decimal?) throws {
        try editExecution(plan: planId, execution: executionId, units: units, price: price)
    }

    /// Removes an execution that did not happen (or that was recorded twice): its units, its cost and its
    /// transactions go, and its month is never recorded again.
    func deleteExecution(plan planId: UUID, execution executionId: UUID) throws {
        try ensureWritable()
        guard let pi = plans.plans.firstIndex(where: { $0.id == planId }),
              let ei = plans.plans[pi].executions.firstIndex(where: { $0.id == executionId }) else { throw LifeStoreError.notFound }
        let plan = plans.plans[pi]
        let e = plan.executions[ei]
        if let hi = file.holdings.firstIndex(where: { $0.id == plan.holdingId }) {
            if counts(e, plan.holdingId) { file.holdings[hi].units = max(0, file.holdings[hi].units - (e.units ?? 0)) }
            if let basis = file.holdings[hi].costBasis { file.holdings[hi].costBasis = max(0, basis - e.cost) }
        }
        var years = Set<Int>()
        if let link = e.transferId {
            years = Set(transactions.filter { $0.transferId == link }.map(year))
            transactions.removeAll { $0.transferId == link }
        }
        plans.plans[pi].executions.remove(at: ei)
        if !plans.plans[pi].skipped.contains(e.period) { plans.plans[pi].skipped.append(e.period) }
        try savePlansFile(notify: false)
        try saveFile(notify: years.isEmpty)
        if !years.isEmpty { try saveYears(years) }
    }

    /// An execution after the holding's last broker match: its units are part of the total on file.
    internal func counts(_ e: PlanExecution, _ holdingId: UUID) -> Bool {
        plans.lastAdjustment(holdingId).map { e.day > $0.day } ?? true
    }

    /// "Set units to match broker": the holding's total becomes `units`, recorded as an adjustment. The cost basis
    /// stays as it is.
    func setUnits(ofHolding holdingId: UUID, to units: Decimal, on date: Date) throws {
        try ensureWritable()
        guard units >= 0 else { throw LifeStoreError.invalid("Units can't be negative.") }
        guard let hi = file.holdings.firstIndex(where: { $0.id == holdingId }) else { throw LifeStoreError.notFound }
        let target = FinanceMath.round(units, scale: 6)
        let delta = target - file.holdings[hi].units
        guard delta != 0 else { return }
        file.holdings[hi].units = target
        plans.adjustments.append(HoldingAdjustment(holdingId: holdingId, day: IncomeDay.of(date, calendar), delta: delta,
                                                   units: target, at: now()))
        try savePlansFile(notify: false)
        try saveFile()
    }

    internal func dropPlans(_ gone: (InvestmentPlan) -> Bool) throws {
        let before = plans
        plans.plans.removeAll(where: gone)
        let holdings = Set(file.holdings.map(\.id))
        plans.adjustments.removeAll { !holdings.contains($0.holdingId) }
        if plans != before { try savePlansFile(notify: false) }
    }

    /// A plan's debit on this account that a bank line of the same amount (±5 days) confirms.
    internal func planDebitIndex(forBankAmount amount: Decimal, date: Date, accountId: UUID) -> Int? {
        let day = IncomeDay.of(date, calendar)
        var best: (index: Int, days: Int)?
        for (i, t) in transactions.enumerated() where t.accountId == accountId && t.bankMatch == nil
            && InvestmentPlanEngine.isDebitLeg(t) && abs(t.amount - amount) <= Decimal(string: "0.01")! {
            let days = abs(IncomeDay.of(t.date, calendar).days(to: day, calendar))
            guard days <= 5 else { continue }
            if best == nil || days < best!.days { best = (i, days) }
        }
        return best?.index
    }

    internal func savePlansFile(notify: Bool = true) throws {
        try Self.write(plans, to: directory.appendingPathComponent("plans.json"))
        if notify { listeners.send(current) }
    }
}
