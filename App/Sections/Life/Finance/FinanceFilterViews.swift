import SwiftUI
import NowfrogCore

/// Source chips (All · FrogShop · Imported · Manual · Salary …) and a category picker, above a transaction list.
struct FinanceFilterBar: View {
    @Binding var filter: FinanceTransactionFilter
    let chips: [FinanceSourceFilter]
    let categories: [String]

    var body: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(chips) { chip in
                        FinanceFilterChip(label: chip.label, selected: filter.source == chip) { filter.source = chip }
                    }
                }
                .padding(.vertical, 2)
            }
            Picker("Category", selection: $filter.category) {
                Text("All Categories").tag(String?.none)
                ForEach(categories, id: \.self) { Text($0).tag(String?.some($0)) }
                if let c = filter.category, !categories.contains(c) { Text(c).tag(String?.some(c)) }
            }
            .pickerStyle(.menu)
        }
    }
}

private struct FinanceFilterChip: View {
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Color.accentColor : Color(.tertiarySystemFill), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// FrogShop sales recorded as income: this month and since the link was switched on (Finance only).
struct FinanceShopSalesSection: View {
    let summary: FrogShopSalesSummary
    let accountName: String?

    var body: some View {
        Section {
            NavigationLink(value: FinanceRoute.shopSales) {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("This month", value: Self.line(summary.monthCount, summary.monthTotal))
                    LabeledContent(summary.since.map { "Since \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "In total",
                                   value: Self.line(summary.totalCount, summary.total))
                }
                .monospacedDigit()
            }
        } header: {
            Text("FrogShop Sales")
        } footer: {
            if let accountName { Text("Recorded as income on \(accountName).") }
        }
    }

    static func line(_ count: Int, _ total: Decimal) -> String {
        "\(count == 1 ? "1 sale" : "\(count) sales") · \(total.money("EUR"))"
    }
}

/// Every FrogShop sale recorded in Finance, newest first, with the same filters as the other lists.
struct FinanceShopSalesView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var sheet: FinanceSheet?
    @State private var query = ""

    var body: some View {
        let model = env.finance
        let all = model.snapshot.transactions.filter { $0.source == .frogshop }
        let list = FinanceTransactionFilter(query: query).apply(all, income: model.snapshot.income)
        List {
            PageSearchSection(grouped: true)
            if let s = model.shopSales {
                Section {
                    LabeledContent("This month", value: FinanceShopSalesSection.line(s.monthCount, s.monthTotal))
                    LabeledContent(s.since.map { "Since \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "In total",
                                   value: FinanceShopSalesSection.line(s.totalCount, s.total))
                }
                .monospacedDigit()
            }
            if list.isEmpty {
                Section {
                    Text(query.isEmpty ? "No FrogShop sales recorded yet." : "No sales match “\(query)”.").foregroundStyle(.secondary)
                }
            }
            ForEach(FinanceGrouping.byDay(Array(list.prefix(1000)), calendar: model.calendar), id: \.day) { group in
                Section(group.day.formatted(date: .abbreviated, time: .omitted)) {
                    ForEach(group.items) { t in
                        TransactionRow(transaction: t, showAccount: true)
                            .contentShape(.rect)
                            .onTapGesture { sheet = .editTransaction(t) }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .contentSearchable(text: $query, prompt: "Item name or notes")
        .navigationTitle("FrogShop Sales")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $sheet) { FinanceSheetView(sheet: $0) }
    }
}
