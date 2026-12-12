import Foundation

// Investment plans (savings plans, "Sparplan"): a fixed amount pulled each month from a bank account to buy one
// holding. Kept in `Finance/plans.json` (complete file protection, like every Finance file):
//   plans         what is bought, how much, when, from which account, and every execution so far
//   adjustments   "Set units to match broker" corrections of a holding's total units
// An execution is identified by its period ("2026-12"), like an expected income's occurrence: catching up after
// months never records a month twice, and moving the day keeps what was already recorded.

/// Where an execution's price came from.
public enum PlanPriceSource: String, Codable, Sendable {
    /// The holding's closing price on the execution day (or the next trading day).
    case close
    /// The latest known price (no final close yet): refined with the close when it arrives.
    case latest
    /// Typed from the broker's confirmation.
    case manual

    public init(from decoder: Decoder) throws {
        self = PlanPriceSource(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .latest
    }
}

/// One month's purchase.
public struct PlanExecution: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// "2026-12": one execution per period.
    public var period: String
    /// The business day it was executed (the money leaves the account on this day).
    public var day: IncomeDay
    /// Debited from the account, in the account's currency (fee included).
    public var amount: Decimal
    /// Taken from `amount` by the broker, in the account's currency.
    public var fee: Decimal
    /// `amount − fee` in the holding's currency: what buys units.
    public var invested: Decimal
    /// `amount` in the holding's currency: what the cost basis grew by.
    public var cost: Decimal
    /// Nil while the price is pending.
    public var units: Decimal?
    /// Per unit, in the holding's currency.
    public var price: Decimal?
    public var priceSource: PlanPriceSource?
    /// True until the units are confirmed from the broker's statement.
    public var estimated: Bool
    /// When the app recorded it (a catch-up records past months on one day).
    public var recordedAt: Date
    /// The transactions written for it share this transfer id.
    public var transferId: UUID?

    public init(id: UUID = UUID(), period: String, day: IncomeDay, amount: Decimal, fee: Decimal, invested: Decimal, cost: Decimal,
                units: Decimal? = nil, price: Decimal? = nil, priceSource: PlanPriceSource? = nil, estimated: Bool = true,
                recordedAt: Date, transferId: UUID? = nil) {
        self.id = id
        self.period = period
        self.day = day
        self.amount = amount
        self.fee = fee
        self.invested = invested
        self.cost = cost
        self.units = units
        self.price = price
        self.priceSource = priceSource
        self.estimated = estimated
        self.recordedAt = recordedAt
        self.transferId = transferId
    }

    /// No price yet: the units are not counted.
    public var pending: Bool { units == nil }

    private enum CodingKeys: String, CodingKey {
        case id, period, day, amount, fee, invested, cost, units, price, priceSource, estimated, recordedAt, transferId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        day = try c.decode(IncomeDay.self, forKey: .day)
        period = try c.decodeIfPresent(String.self, forKey: .period) ?? String(format: "%04d-%02d", day.year, day.month)
        amount = try c.decodeIfPresent(Decimal.self, forKey: .amount) ?? 0
        fee = try c.decodeIfPresent(Decimal.self, forKey: .fee) ?? 0
        invested = try c.decodeIfPresent(Decimal.self, forKey: .invested) ?? (amount - fee)
        cost = try c.decodeIfPresent(Decimal.self, forKey: .cost) ?? amount
        units = try c.decodeIfPresent(Decimal.self, forKey: .units)
        price = try c.decodeIfPresent(Decimal.self, forKey: .price)
        priceSource = try c.decodeIfPresent(PlanPriceSource.self, forKey: .priceSource)
        estimated = try c.decodeIfPresent(Bool.self, forKey: .estimated) ?? true
        recordedAt = try c.decodeIfPresent(Date.self, forKey: .recordedAt) ?? Date(timeIntervalSince1970: 0)
        transferId = try c.decodeIfPresent(UUID.self, forKey: .transferId)
    }
}

/// A monthly purchase of one holding.
public struct InvestmentPlan: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var holdingId: UUID
    /// Debited each time, in the from-account's currency (normally EUR), fee included.
    public var amount: Decimal
    /// Monthly on a day 1…28, moved to the Monday after a weekend (the broker executes on business days).
    public var schedule: IncomeSchedule
    /// The account the direct debit takes the money from.
    public var fromAccountId: UUID
    /// Per execution, in the from-account's currency (0: free).
    public var fee: Decimal
    /// No execution before this day.
    public var startDay: IncomeDay
    public var active: Bool
    /// Oldest first.
    public var executions: [PlanExecution]
    /// Periods whose execution was deleted by hand: never recorded again.
    public var skipped: [String]

    public init(id: UUID = UUID(), holdingId: UUID, amount: Decimal, day: Int, fromAccountId: UUID, fee: Decimal = 0,
                startDay: IncomeDay, active: Bool = true, executions: [PlanExecution] = [], skipped: [String] = []) {
        self.id = id
        self.holdingId = holdingId
        self.amount = amount
        self.schedule = Self.schedule(day: day)
        self.fromAccountId = fromAccountId
        self.fee = fee
        self.startDay = startDay
        self.active = active
        self.executions = executions
        self.skipped = skipped
    }

    /// Periods already done: recorded, or deleted by hand.
    public var handledPeriods: Set<String> { Set(executions.map(\.period)).union(skipped) }

    /// Monthly on `day`, Monday after a weekend.
    public static func schedule(day: Int) -> IncomeSchedule { .monthly(day: day, shift: .after) }

    public var day: Int {
        get { schedule.day }
        set { schedule = Self.schedule(day: newValue) }
    }

    private enum CodingKeys: String, CodingKey {
        case id, holdingId, amount, schedule, fromAccountId, fee, startDay, active, executions, skipped
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        holdingId = try c.decode(UUID.self, forKey: .holdingId)
        amount = try c.decodeIfPresent(Decimal.self, forKey: .amount) ?? 0
        schedule = try c.decodeIfPresent(IncomeSchedule.self, forKey: .schedule) ?? Self.schedule(day: 1)
        fromAccountId = try c.decode(UUID.self, forKey: .fromAccountId)
        fee = try c.decodeIfPresent(Decimal.self, forKey: .fee) ?? 0
        startDay = try c.decodeIfPresent(IncomeDay.self, forKey: .startDay) ?? IncomeDay(1970, 1, 1)
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? true
        executions = (try? c.decodeIfPresent([PlanExecution].self, forKey: .executions)) ?? []
        skipped = (try? c.decodeIfPresent([String].self, forKey: .skipped)) ?? []
    }

    public func execution(_ id: UUID) -> PlanExecution? { executions.first { $0.id == id } }
}

/// "Set units to match broker": the total units were corrected by `delta` on `day` (the cost basis is not touched).
public struct HoldingAdjustment: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var holdingId: UUID
    public var day: IncomeDay
    public var delta: Decimal
    /// The total after the correction.
    public var units: Decimal
    public var at: Date

    public init(id: UUID = UUID(), holdingId: UUID, day: IncomeDay, delta: Decimal, units: Decimal, at: Date) {
        self.id = id
        self.holdingId = holdingId
        self.day = day
        self.delta = delta
        self.units = units
        self.at = at
    }
}

/// `Finance/plans.json`
public struct FinancePlansFile: Codable, Equatable, Sendable {
    public var plans: [InvestmentPlan]
    public var adjustments: [HoldingAdjustment]

    public init(plans: [InvestmentPlan] = [], adjustments: [HoldingAdjustment] = []) {
        self.plans = plans
        self.adjustments = adjustments
    }

    private enum CodingKeys: String, CodingKey { case plans, adjustments }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plans = try c.decodeIfPresent([InvestmentPlan].self, forKey: .plans) ?? []
        adjustments = (try? c.decodeIfPresent([HoldingAdjustment].self, forKey: .adjustments)) ?? []
    }

    public func plan(_ id: UUID) -> InvestmentPlan? { plans.first { $0.id == id } }
    public func plan(forHolding id: UUID) -> InvestmentPlan? { plans.first { $0.holdingId == id } }

    /// The last broker match of a holding: executions on or before it are already inside its total.
    public func lastAdjustment(_ holdingId: UUID) -> HoldingAdjustment? {
        adjustments.filter { $0.holdingId == holdingId }.max { ($0.day, $0.at) < ($1.day, $1.at) }
    }
}

/// Daily closing prices of a holding, by trading day in the exchange's time zone.
public struct FinancePriceHistory: Equatable, Sendable {
    public var symbol: String
    public var currency: String
    public var closes: [IncomeDay: Decimal]

    public init(symbol: String, currency: String, closes: [IncomeDay: Decimal]) {
        self.symbol = symbol
        self.currency = currency.uppercased()
        self.closes = closes
    }
}

/// What a run of the plans did.
public struct PlanRunResult: Equatable, Sendable {
    public var plans: FinancePlansFile
    public var holdings: [FinanceHolding]
    /// To add to the transactions (every execution recorded in this run).
    public var transactions: [FinanceTransaction]
    /// Executions recorded in this run.
    public var recorded: [PlanExecution]
    /// Executions that got (or improved) their price in this run.
    public var priced: [PlanExecution]
    /// Executions still without a price.
    public var pending: Int

    public var changed: Bool { !recorded.isEmpty || !priced.isEmpty }
}

/// The plans' pure logic: due dates, catch-up, prices, units and the transactions each execution writes.
public enum InvestmentPlanEngine {
    /// A close on a day after the execution day still counts (a market holiday moves the execution) up to this many days.
    static let holidayDays = 5
    public static let category = "Investment"
    /// Transactions written for an execution carry `plan:<execution id>:<leg>` as external id.
    public static let externalPrefix = "plan:"

    /// Every execution day from the start (or the day after the last execution) through today whose period is not
    /// recorded yet, oldest first.
    public static func due(_ plan: InvestmentPlan, today: IncomeDay, calendar: Calendar) -> [IncomeSlot] {
        guard plan.active, plan.startDay <= today else { return [] }
        let done = plan.handledPeriods
        var from = plan.startDay
        if let last = plan.executions.map(\.day).max(), last >= from { from = last.adding(days: 1, calendar) }
        return plan.schedule.occurrences(from: from, through: today, calendar).filter { !done.contains($0.period) }
    }

    /// The next day money will be taken (today when today's is not recorded yet); nil when paused.
    public static func next(_ plan: InvestmentPlan, today: IncomeDay, calendar: Calendar) -> IncomeDay? {
        guard plan.active else { return nil }
        let done = plan.handledPeriods
        let from = max(today, plan.startDay)
        return plan.schedule.occurrences(from: from, through: from.adding(days: 70, calendar), calendar)
            .first { !done.contains($0.period) }?.day
    }

    /// Debits and units of a calendar year.
    public static func bought(_ plan: InvestmentPlan, year: Int) -> (amount: Decimal, units: Decimal, count: Int) {
        let list = plan.executions.filter { $0.day.year == year }
        return (list.reduce(0) { $0 + $1.amount }, list.reduce(0) { $0 + ($1.units ?? 0) }, list.count)
    }

    /// The monthly debit of the active plans paid from or investing into an account, per currency.
    public static func monthlyTotal(_ file: FinancePlansFile, holdings: [FinanceHolding], accounts: [FinanceAccount],
                                    account: UUID) -> [String: Decimal] {
        let holdingAccount = Dictionary(holdings.map { ($0.id, $0.accountId) }, uniquingKeysWith: { a, _ in a })
        let currency = Dictionary(accounts.map { ($0.id, $0.currency) }, uniquingKeysWith: { a, _ in a })
        var out: [String: Decimal] = [:]
        for p in file.plans where p.active && (p.fromAccountId == account || holdingAccount[p.holdingId] == account) {
            out[currency[p.fromAccountId] ?? "EUR", default: 0] += p.amount
        }
        return out
    }

    /// The price for an execution day: the close that day (or the first trading day within a few days after it),
    /// else the latest known price, else nil (pending). A close dated today or later is provisional (`.latest`).
    public static func price(on day: IncomeDay, today: IncomeDay, history: FinancePriceHistory?, holding: FinanceHolding,
                             calendar: Calendar) -> (price: Decimal, source: PlanPriceSource)? {
        if let history, history.currency == holding.currency.uppercased() {
            for offset in 0...holidayDays {
                let d = day.adding(days: offset, calendar)
                if d > today { break }
                if let close = history.closes[d], close > 0 { return (close, d < today ? .close : .latest) }
            }
        }
        if let latest = holding.price, latest > 0 { return (latest, .latest) }
        return nil
    }

    static func units(_ invested: Decimal, at price: Decimal) -> Decimal {
        guard price > 0, invested > 0 else { return 0 }
        return FinanceMath.round(invested / price, scale: 6)
    }

    /// Records every due execution (with its transactions), prices the pending ones and refines provisional prices.
    /// Never records a period twice; an execution whose currencies can't be converted yet waits for the next run.
    public static func run(_ file: FinancePlansFile, holdings: [FinanceHolding], accounts: [FinanceAccount], rates: FinanceRates?,
                           histories: [UUID: FinancePriceHistory], today: IncomeDay, now: Date, calendar: Calendar) -> PlanRunResult {
        var out = file
        var hs = holdings
        var transactions: [FinanceTransaction] = []
        var recorded: [PlanExecution] = []
        var priced: [PlanExecution] = []
        let accountsById = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        func convert(_ amount: Decimal, _ from: String, _ to: String) -> Decimal? {
            from.uppercased() == to.uppercased() ? amount : rates?.convert(amount, from: from, to: to)
        }

        for pi in out.plans.indices {
            let plan = out.plans[pi]
            guard let hi = hs.firstIndex(where: { $0.id == plan.holdingId }),
                  let from = accountsById[plan.fromAccountId], let broker = accountsById[hs[hi].accountId] else { continue }

            // 1. Record what is due.
            for slot in due(plan, today: today, calendar: calendar) {
                let h = hs[hi]
                let fee = min(max(plan.fee, 0), plan.amount)
                guard let invested = convert(plan.amount - fee, from.currency, h.currency),
                      let cost = convert(plan.amount, from.currency, h.currency) else { continue }
                let received: Decimal
                if from.id == broker.id {
                    received = plan.amount
                } else if let r = convert(plan.amount, from.currency, broker.currency) {
                    received = r
                } else {
                    continue
                }
                let execution = PlanExecution(period: slot.period, day: slot.day, amount: plan.amount, fee: fee, invested: invested,
                                              cost: cost, recordedAt: now, transferId: UUID())
                transactions += legs(execution, plan: plan, holding: h, from: from, broker: broker, received: received, calendar: calendar)
                // The cost basis grows by what was paid; an unknown basis on units held before stays unknown.
                if let basis = h.costBasis {
                    hs[hi].costBasis = basis + cost
                } else if h.units == 0 {
                    hs[hi].costBasis = cost
                }
                out.plans[pi].executions.append(execution)
                recorded.append(execution)
            }
            out.plans[pi].executions.sort { $0.day < $1.day }

            // 2. Prices: pending ones, and provisional ones once the day's close is known.
            let frozenThrough = out.lastAdjustment(plan.holdingId)?.day
            for ei in out.plans[pi].executions.indices {
                let e = out.plans[pi].executions[ei]
                let refine = e.estimated && e.priceSource == .latest && e.units != nil
                guard e.pending || refine else { continue }
                guard let found = price(on: e.day, today: today, history: histories[plan.holdingId], holding: hs[hi],
                                        calendar: calendar) else { continue }
                if refine && found.source != .close { continue }
                let newUnits = units(e.invested, at: found.price)
                // Executions already inside a broker match keep the total as it is.
                let counts = frozenThrough.map { e.day > $0 } ?? true
                if counts { hs[hi].units += newUnits - (e.units ?? 0) }
                out.plans[pi].executions[ei].units = newUnits
                out.plans[pi].executions[ei].price = found.price
                out.plans[pi].executions[ei].priceSource = found.source
                priced.append(out.plans[pi].executions[ei])
            }
        }
        let pending = out.plans.reduce(0) { $0 + $1.executions.filter(\.pending).count }
        return PlanRunResult(plans: out, holdings: hs, transactions: transactions, recorded: recorded, priced: priced, pending: pending)
    }

    /// The money of one execution: out of the paying account, into the broker account, and spent there on units.
    /// All are movements (never spending or income) sharing one transfer id, so deleting one deletes them all.
    static func legs(_ e: PlanExecution, plan: InvestmentPlan, holding: FinanceHolding, from: FinanceAccount,
                     broker: FinanceAccount, received: Decimal, calendar: Calendar) -> [FinanceTransaction] {
        let date = e.day.date(hour: 12, calendar)
        let notes = "Investment plan, \(e.period)"
        let buy = FinanceTransaction(accountId: broker.id, date: date, amount: -received, payee: "Bought \(holding.name)",
                                     category: category, notes: notes, source: .transfer,
                                     externalId: "\(externalPrefix)\(e.id.uuidString):buy", transferId: e.transferId)
        guard from.id != broker.id else { return [buy] }
        let out = FinanceTransaction(accountId: from.id, date: date, amount: -e.amount, payee: "Investment plan: \(holding.name)",
                                     category: category, notes: notes + " · to \(broker.name)", source: .transfer,
                                     externalId: "\(externalPrefix)\(e.id.uuidString):out", transferId: e.transferId)
        let inn = FinanceTransaction(accountId: broker.id, date: date, amount: received, payee: "Transfer from \(from.name)",
                                     category: category, notes: notes, source: .transfer,
                                     externalId: "\(externalPrefix)\(e.id.uuidString):in", transferId: e.transferId)
        return [out, inn, buy]
    }

    /// The monthly debit of every active plan, per currency of the paying account (the Finance overview's total).
    public static func monthlyTotal(_ file: FinancePlansFile, accounts: [FinanceAccount]) -> [String: Decimal] {
        let currency = Dictionary(accounts.map { ($0.id, $0.currency) }, uniquingKeysWith: { a, _ in a })
        var out: [String: Decimal] = [:]
        for p in file.plans where p.active { out[currency[p.fromAccountId] ?? "EUR", default: 0] += p.amount }
        return out
    }

    /// The leg a bank statement line of the paying account stands for (the debit), when it is a plan's.
    static func isDebitLeg(_ t: FinanceTransaction) -> Bool {
        guard let x = t.externalId, x.hasPrefix(externalPrefix) else { return false }
        return x.hasSuffix(":out") || x.hasSuffix(":buy")
    }

    /// The symbol shown for a holding in short lines ("VWCE" for "VWCE.DE"; the name without a ticker).
    public static func shortName(_ h: FinanceHolding) -> String {
        let t = h.ticker.split(separator: ".").first.map(String.init) ?? ""
        return t.isEmpty ? h.name : t
    }

    /// Today's line for an execution. Amounts only when the Finance setting allows them in Today.
    public static func todayLine(_ e: PlanExecution, holding: FinanceHolding, from: FinanceAccount?, showAmounts: Bool) -> String {
        let name = shortName(holding)
        guard showAmounts else { return "Investment plan executed: \(name)" }
        let units = e.units.map { "+" + format($0, maxDigits: 4) + " " + name } ?? "\(name) (price pending)"
        var line = "Investment plan: \(units), \(money(e.amount, from?.currency ?? "EUR"))"
        if let from { line += " from \(from.name)" }
        return line
    }

    static func format(_ value: Decimal, maxDigits: Int) -> String {
        let rounded = FinanceMath.round(value, scale: maxDigits)
        return NSDecimalNumber(decimal: rounded).stringValue
    }

    static func money(_ value: Decimal, _ currency: String) -> String {
        let symbols = ["EUR": "€", "USD": "$", "GBP": "£"]
        let text = NSDecimalNumber(decimal: FinanceMath.round(value)).stringValue
        let plain = text.contains(".") && text.split(separator: ".").last?.count == 1 ? text + "0" : text
        if let s = symbols[currency.uppercased()] { return s + plain }
        return plain + " " + currency.uppercased()
    }
}
