import SwiftUI
import NowfrogCore

/// "Set Price…" for a physical book: what it cost (BookFrog's own Purchase Price, the field the Books editor edits)
/// and what it is worth now (typed here or found on eBay by its ISBN; kept in the Inventory, never in Books).
struct InventoryBookPriceView: View {
    let bookId: String
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var priceText = ""
    @State private var currency = "EUR"
    @State private var valueText = ""
    @State private var loaded = false
    @State private var searching = false

    var body: some View {
        let model = env.inventory
        NavigationStack {
            Form {
                if let book = model.physicalBook(bookId) {
                    Section {
                        HStack(spacing: 12) {
                            BookCoverView(book: book, maxPixel: 120, cornerRadius: 4)
                                .frame(width: 40, height: 60)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(book.title.isEmpty ? "Untitled" : book.title).lineLimit(2)
                                if !book.firstAuthor.isEmpty {
                                    Text(book.firstAuthor).font(.subheadline).foregroundStyle(.secondary)
                                }
                                if !book.isbn.isEmpty {
                                    Text("ISBN \(book.isbn)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                        }
                    }

                    Section {
                        HStack {
                            TextField("Price", text: $priceText).keyboardType(.decimalPad)
                            TextField("EUR", text: $currency)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .frame(width: 60)
                                .multilineTextAlignment(.trailing)
                        }
                    } header: {
                        Text("Purchase Price")
                    } footer: {
                        Text("Saved in Books as the book's Purchase Price.")
                    }

                    Section {
                        TextField("Current value (optional)", text: $valueText).keyboardType(.decimalPad)
                        Button { searching = true } label: { Label("Search eBay…", systemImage: "magnifyingglass") }
                            .disabled(!model.snapshot.available)
                    } header: {
                        Text("Current Value")
                    } footer: {
                        Text(valueFooter(book))
                    }
                } else {
                    ContentUnavailableView("Book Not Found", systemImage: "book.closed")
                }
            }
            .navigationTitle("Set Price")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(model.physicalBook(bookId) == nil || !model.snapshot.available)
                }
            }
            .sheet(isPresented: $searching, onDismiss: reloadValue) { InventoryEbayPickerView(target: .book(bookId)) }
            .onAppear(perform: load)
        }
    }

    private var record: PossessionBookRecord { env.inventory.file.bookRecord(bookId) }

    private func valueFooter(_ book: Book) -> String {
        if let v = record.currentValue, v.source == .ebay, PhysicalBooks.parsePrice(valueText) == v.amount {
            return "From eBay asking prices (\(v.at.formatted(date: .abbreviated, time: .omitted))). Typing another value replaces it."
        }
        let isbn = PhysicalBooks.gtin(book) != nil ? " eBay is searched by the ISBN." : ""
        return "Leave it empty to count the purchase price. Kept in the Inventory only." + isbn
    }

    private func load() {
        guard !loaded, let book = env.inventory.physicalBook(bookId) else { return }
        loaded = true
        priceText = PhysicalBooks.price(book).map(PhysicalBooks.format) ?? ""
        currency = PhysicalBooks.currency(book)
        reloadValue()
    }

    /// After the eBay picker: the value it accepted.
    private func reloadValue() {
        valueText = record.currentValue.map { PhysicalBooks.format($0.amount) } ?? ""
    }

    private func save() {
        guard let book = env.inventory.physicalBook(bookId) else { return }
        let id = bookId
        let price = PhysicalBooks.parsePrice(priceText)
        let cur = currency.trimmingCharacters(in: .whitespaces).isEmpty ? "EUR" : currency.uppercased()
        if price != PhysicalBooks.price(book) || (price != nil && cur != PhysicalBooks.currency(book)) {
            env.inventory.setBookPurchasePrice(id, price, currency: cur)
        }
        let value = PhysicalBooks.parsePrice(valueText)
        let current = record.currentValue
        // Untouched: an accepted eBay value keeps its source and date.
        if value != current?.amount {
            let valueCurrency = current?.currency ?? cur
            env.inventory.run { try await $0.setBookValue(id, value, currency: valueCurrency) }
        }
        dismiss()
    }
}
