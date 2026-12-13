import SwiftUI

/// Currency row for forms: shows the full name, opens a searchable list (no need to know ISO codes).
/// Currencies with ECB reference rates come first, so totals in euros can always be computed.
struct CurrencyPickerRow: View {
    var title: LocalizedStringKey = "Currency"
    @Binding var code: String

    var body: some View {
        NavigationLink {
            CurrencyList(code: $code)
        } label: {
            LabeledContent(title) {
                Text("\(CurrencyInfo.flag(code)) \(CurrencyInfo.name(code)) · \(code)")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

enum CurrencyInfo {
    /// Euro plus the currencies the European Central Bank publishes daily reference rates for.
    static let ecb = ["EUR", "USD", "GBP", "CHF", "JPY", "CNY", "AUD", "CAD", "NZD", "SEK", "NOK", "DKK", "PLN", "CZK", "HUF",
                      "RON", "BGN", "ISK", "TRY", "BRL", "MXN", "INR", "IDR", "ILS", "KRW", "MYR", "PHP", "SGD", "THB", "HKD", "ZAR"]

    static func name(_ code: String) -> String {
        Locale.current.localizedString(forCurrencyCode: code) ?? code
    }

    /// Flag of the country most associated with the currency (EUR → 🇪🇺).
    static func flag(_ code: String) -> String {
        let region: String
        switch code {
        case "EUR": region = "EU"
        case "XAF", "XOF", "XPF", "XCD": return "🏳️"
        default: region = String(code.prefix(2))
        }
        return region.unicodeScalars.reduce(into: "") { s, u in
            if let f = UnicodeScalar(127397 + u.value) { s.unicodeScalars.append(f) }
        }
    }

    static var others: [String] {
        Locale.commonISOCurrencyCodes.filter { !ecb.contains($0) }.sorted { name($0) < name($1) }
    }
}

private struct CurrencyList: View {
    @Binding var code: String
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            PageSearchSection(grouped: true)
            if !query.isEmpty, matches(CurrencyInfo.ecb + CurrencyInfo.others).isEmpty {
                Text("No currency found").foregroundStyle(.secondary)
            }
            let main = matches(CurrencyInfo.ecb)
            if !main.isEmpty {
                Section {
                    ForEach(main, id: \.self, content: row)
                } footer: {
                    Text("Converted to euros with the daily ECB rates.")
                }
            }
            let rest = matches(CurrencyInfo.others)
            if !rest.isEmpty {
                Section {
                    ForEach(rest, id: \.self, content: row)
                } header: {
                    Text("Other currencies")
                } footer: {
                    Text("No ECB rate: these accounts are not counted in euro totals.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Currency")
        .navigationBarTitleDisplayMode(.inline)
        .contentSearchable(text: $query, prompt: "Name or code (dollar, USD…)")
    }

    private func matches(_ list: [String]) -> [String] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return list }
        return list.filter { $0.localizedCaseInsensitiveContains(q) || CurrencyInfo.name($0).localizedCaseInsensitiveContains(q) }
    }

    private func row(_ c: String) -> some View {
        Button {
            code = c
            dismiss()
        } label: {
            HStack {
                Text(CurrencyInfo.flag(c))
                VStack(alignment: .leading, spacing: 1) {
                    Text(CurrencyInfo.name(c)).foregroundStyle(.primary)
                    Text(c).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if c == code { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
        }
    }
}
