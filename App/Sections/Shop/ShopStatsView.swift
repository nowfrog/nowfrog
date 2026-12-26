import SwiftUI
import Charts
import NowfrogCore

/// The shop's numbers, ported from the Surface's Statistics page onto the offline copy and the activity log:
/// what the stock is worth, how sales go, how old the listings are, what to reduce.
struct ShopStatsView: View {
    var top: ShopPageTop?
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openURL) private var openURL
    @State private var period: Period = .days30
    @State private var events: [ActivityEvent] = []

    enum Period: String, CaseIterable, Identifiable {
        case days30 = "30 days", month = "This month", year = "12 months", all = "All"
        var id: String { rawValue }
    }

    private let calendar = Calendar.autoupdatingCurrent

    var body: some View {
        let catalog = env.shop.catalog
        let stock = ShopStats.stockValue(catalog)
        let now = Date()
        let sales = ShopStats.sales(events, in: interval(now), stock: stock, now: now, calendar: calendar)
        let months = ShopStats.months(events, months: 12, now: now, calendar: calendar)
        let ageing = ShopStats.ageing(catalog, now: now)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                top
                stockCard(stock, catalog: catalog)
                salesCard(sales)
                monthsCard(months)
                compositionCard(catalog)
                ageingCard(ageing)
                platformsCard(catalog)
                statusCard(catalog)
                reduceCard(catalog)
                activityCard()
                if !catalog.snapshot.complete {
                    Text("Prices, dates and listings come with the FrogShop server update; until then these figures are partial.")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            .padding(16)
        }
        .refreshable {
            await env.shop.sync(showingProgress: true)
            events = await env.shop.activity()
        }
        .task(id: catalog.snapshot.cursor) {
            events = await env.shop.activity()
        }
    }

    private func interval(_ now: Date) -> DateInterval {
        switch period {
        case .days30: return DateInterval(start: now.addingTimeInterval(-30 * 86_400), end: now)
        case .month: return DateInterval(start: calendar.dateInterval(of: .month, for: now)?.start ?? now, end: now)
        case .year: return DateInterval(start: calendar.date(byAdding: .month, value: -12, to: now) ?? now, end: now)
        case .all: return DateInterval(start: .distantPast, end: now)
        }
    }

    // MARK: Cards

    private func stockCard(_ stock: ShopStats.StockValue, catalog: ShopCatalog) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Stock value").font(.headline)
            Text(stock.all.money("EUR")).font(.system(.largeTitle, design: .rounded, weight: .bold))
            LabeledContent("For sale now", value: stock.forSale.money("EUR"))
            LabeledContent("Priced items", value: "\(stock.pricedItems)")
            if stock.unpricedItems > 0 {
                LabeledContent("Without a price (left out)", value: "\(stock.unpricedItems)")
            }
            if let ratio = ShopStats.realization(catalog) {
                LabeledContent("Obtained vs asked", value: ratio.formatted(.percent.precision(.fractionLength(0))))
                LabeledContent("Realistic value", value: ShopMoney.cents(stock.forSale * ratio).money("EUR"))
            }
            Text("Highest price among each item's open listings × lots; trash, items with no container and “OD” left out.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .card()
    }

    private func salesCard(_ s: ShopStats.SalesSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Sales").font(.headline)
                Spacer()
                Picker("Period", selection: $period) {
                    ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(s.revenue.money("EUR")).font(.system(.title, design: .rounded, weight: .bold))
                Text("from \(s.sales) sales").foregroundStyle(.secondary)
            }
            if let avg = s.averagePrice { LabeledContent("Average price", value: avg.money("EUR")) }
            if s.pricedSales < s.sales { LabeledContent("Sales without an amount", value: "\(s.sales - s.pricedSales)") }
            if s.coveredDays > 0 {
                LabeledContent("Pace", value: String(format: "%.1f items/day · %@/day", s.piecesPerDay, s.revenuePerDay.money("EUR")))
                LabeledContent("Measured over", value: "\(s.coveredDays) days")
            }
            if let p = s.depletionDaysByPieces { LabeledContent("Stock runs out (items)", value: "\(p) days") }
            if let v = s.depletionDaysByValue { LabeledContent("Stock runs out (value)", value: "\(v) days") }
        }
        .card()
    }

    private func monthsCard(_ months: [ShopStats.Month]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Month by month").font(.headline)
            Chart(months) { m in
                BarMark(x: .value("Month", m.start, unit: .month),
                        y: .value("Received", NSDecimalNumber(decimal: m.revenue).doubleValue))
                    .foregroundStyle(Color.green.gradient)
            }
            .chartYAxisLabel("€")
            .frame(height: 160)
            Chart {
                ForEach(months) { m in
                    BarMark(x: .value("Month", m.start, unit: .month), y: .value("Items", m.sold))
                        .foregroundStyle(by: .value("What", "Sold"))
                        .position(by: .value("What", "Sold"))
                    BarMark(x: .value("Month", m.start, unit: .month), y: .value("Items", m.added))
                        .foregroundStyle(by: .value("What", "Added"))
                        .position(by: .value("What", "Added"))
                }
            }
            .frame(height: 140)
        }
        .card()
    }

    private func compositionCard(_ catalog: ShopCatalog) -> some View {
        let rows = ShopStats.composition(catalog)
        return VStack(alignment: .leading, spacing: 8) {
            Text("What the stock is").font(.headline)
            ForEach(rows, id: \.category) { row in
                LabeledContent("\(row.category) (\(row.items))", value: row.value.money("EUR"))
            }
            if rows.isEmpty { Text("No priced stock.").foregroundStyle(.secondary) }
        }
        .card()
    }

    private func ageingCard(_ a: (bands: [ShopStats.AgeBand], undated: Int, undatedValue: Decimal)) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How long listings have been up").font(.headline)
            Chart(a.bands, id: \.label) { band in
                BarMark(x: .value("Value", NSDecimalNumber(decimal: band.value).doubleValue), y: .value("Age", band.label))
                    .annotation(position: .trailing) {
                        Text("\(band.listings)").font(.caption2).foregroundStyle(.secondary)
                    }
            }
            .frame(height: 170)
            if a.undated > 0 {
                Text("\(a.undated) active listings (\(a.undatedValue.money("EUR"))) have no date and are left out.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .card()
    }

    private func platformsCard(_ catalog: ShopCatalog) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Active listings by platform").font(.headline)
            ForEach(ShopStats.platforms(catalog), id: \.platform) { row in
                LabeledContent("\(row.platform.label) (\(row.listings))", value: row.value.money("EUR"))
            }
        }
        .card()
    }

    private func statusCard(_ catalog: ShopCatalog) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Items").font(.headline)
            ForEach(ShopStats.statusCounts(catalog), id: \.label) { row in
                LabeledContent(row.label, value: "\(row.count)")
            }
        }
        .card()
    }

    private func reduceCard(_ catalog: ShopCatalog) -> some View {
        let rows = ShopStats.toReduce(catalog, limit: 15)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Waiting longest").font(.headline)
            Text("Reduce, withdraw, or leave them: some things take six months.").font(.caption).foregroundStyle(.secondary)
            ForEach(rows) { l in
                Button {
                    if let url = l.openURL { openURL(url) }
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(l.title ?? "Listing \(l.id)").lineLimit(1)
                            Text("\(l.platformKind.label) · since \(ShopFormat.day(l.seenAt))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(ShopFormat.money(l.price, l.currency)).monospacedDigit()
                    }
                }
                .buttonStyle(.plain)
                .disabled(l.openURL == nil)
            }
        }
        .card()
    }

    private func activityCard() -> some View {
        let recent = events.sorted { $0.at > $1.at }.prefix(20)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Activity").font(.headline)
            if recent.isEmpty { Text("Nothing recorded yet.").foregroundStyle(.secondary) }
            ForEach(Array(recent)) { e in
                HStack {
                    Image(systemName: symbol(e.kind)).frame(width: 22).foregroundStyle(.secondary)
                    VStack(alignment: .leading) {
                        Text(e.title).lineLimit(1)
                        Text(e.at.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let v = e.value { Text(v.money("EUR")).monospacedDigit().foregroundStyle(.secondary) }
                }
            }
        }
        .card()
    }

    private func symbol(_ kind: ActivityKind) -> String {
        switch kind {
        case .sold: return "checkmark.seal"
        case .created: return "plus.circle"
        case .discarded: return "trash"
        case .priceChanged: return "tag"
        default: return "circle"
        }
    }
}
