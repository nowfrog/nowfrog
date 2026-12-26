import SwiftUI
import VisionKit
import NowfrogCore

/// "Search eBay": the current listings for the text (or barcode) Andrea typed; Andrea ticks the ones that ARE the
/// product, the median and range follow the ticked set live, and "Use This Value" saves it. For an object, with the
/// match learnt from the selection (product id, category, words to leave out, condition, a sanity range) for the
/// weekly re-pricing; for a physical book (searched by its ISBN), as the book's current value in the Inventory.
/// A failed search shows the real reason ("eBay didn't answer: …"). Thumbnails come straight from eBay's image links
/// and are never stored.
struct InventoryEbayPickerView: View {
    let target: InventoryEbayTarget
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var gtin: String?
    @State private var condition: PossessionEbayCondition = .used
    @State private var listings: [PossessionEbayListing] = []
    @State private var selected: Set<String> = []
    @State private var searching = false
    @State private var searched = false
    @State private var problem: String?
    @State private var note: String?
    @State private var removedExcludes: Set<String> = []
    @State private var addedExcludes: [String] = []
    @State private var newExclude = ""
    @State private var useEpid = true
    @State private var track = true
    @State private var scanning = false
    @State private var started = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let subject {
                        Text(subject).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    TextField("What to search for", text: $query)
                        .autocorrectionDisabled()
                        .onSubmit { Task { await search() } }
                    if let gtin {
                        LabeledContent(isBook ? "ISBN" : "Barcode") {
                            HStack {
                                Text(gtin).monospacedDigit()
                                Button { self.gtin = nil } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).foregroundStyle(.secondary)
                                    .accessibilityLabel("Remove Barcode")
                            }
                        }
                    }
                    Picker("Condition", selection: $condition) {
                        ForEach(PossessionEbayCondition.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    HStack {
                        Button { Task { await search() } } label: {
                            Label(searched ? "Search Again" : "Search eBay", systemImage: "magnifyingglass")
                        }
                        .disabled(searching || (PossessionEbayClient.clean(query) == nil && gtin == nil))
                        Spacer()
                        if DataScannerViewController.isSupported {
                            Button { scanning = true } label: { Label("Scan Barcode", systemImage: "barcode.viewfinder") }
                                .labelStyle(.iconOnly)
                        }
                    }
                } footer: {
                    Text(gtin != nil
                         ? "With a barcode, eBay is searched by the barcode alone; remove it to search by the words. Only the barcode (or the words) is sent to eBay through your nowfrog server. These are asking prices of current listings, not sold prices."
                         : "Only this text (or the barcode) is sent to eBay through your nowfrog server. These are asking prices of current listings, not sold prices: eBay keeps sold prices for approved partners.")
                }

                if searching {
                    Section { HStack { Spacer(); ProgressView(); Spacer() } }
                } else if let problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                        Button { Task { await search() } } label: { Label("Try Again", systemImage: "arrow.clockwise") }
                    }
                } else if searched && listings.isEmpty {
                    Section { Text("No listing found. Try fewer or different words.").foregroundStyle(.secondary) }
                }

                if let note, !searching {
                    Section { Text(note).font(.footnote).foregroundStyle(.secondary) }
                }

                if !listings.isEmpty {
                    Section {
                        summary
                    }
                    if !isBook, !learned.exclude.isEmpty || !addedExcludes.isEmpty || learned.epid != nil {
                        Section {
                            if learned.epid != nil {
                                Toggle("Match by eBay Product", isOn: $useEpid)
                            }
                            if !finalExcludes.isEmpty {
                                InventoryChips(words: finalExcludes) { w in
                                    if addedExcludes.contains(w) { addedExcludes.removeAll { $0 == w } } else { removedExcludes.insert(w) }
                                }
                            }
                            HStack {
                                TextField("Leave out another word", text: $newExclude)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                                    .onSubmit(addExclude)
                                Button("Add", action: addExclude).disabled(newExclude.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        } header: {
                            Text("Weekly Match")
                        } footer: {
                            Text("Listings with these words are left out of the weekly check. Tap a word to remove it.")
                        }
                    }
                    Section {
                        ForEach(listings) { l in
                            InventoryListingRow(listing: l, ticked: selected.contains(l.id),
                                                junk: PossessionEbayMatcher.junk(in: l.title, query: query)) {
                                if selected.contains(l.id) { selected.remove(l.id) } else { selected.insert(l.id) }
                            }
                        }
                    } header: {
                        Text("Tick the listings that are this product")
                    } footer: {
                        Text("Touch and hold a listing to open it on eBay.")
                    }
                }
            }
            .navigationTitle("Search eBay")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use This Value", action: accept).disabled(estimate == nil)
                }
            }
            .sheet(isPresented: $scanning) {
                InventoryBarcodeSheet { code in
                    scanning = false
                    gtin = code
                    Task { await search() }
                }
            }
            .task {
                guard !started else { return }
                started = true
                switch target {
                case .item:
                    guard let item else { break }
                    if let t = item.ebayTracking {
                        query = PossessionEbayClient.clean(t.match.query) ?? item.ebayQuery
                        gtin = t.match.gtin
                        condition = t.match.condition
                        removedExcludes = []
                        addedExcludes = t.match.exclude
                    } else {
                        query = item.ebayQuery
                        // A barcode typed in the editor (or sent by Claude) is the most precise search.
                        gtin = item.ebayGTIN
                        condition = item.condition == .new ? .new : .used
                    }
                case .book:
                    guard let book else { break }
                    // The ISBN is the best search for a book; the title and author are there to fall back on.
                    query = PhysicalBooks.ebayQuery(book)
                    gtin = PhysicalBooks.gtin(book)
                    condition = .any
                }
                if PossessionEbayClient.clean(query) != nil || gtin != nil { await search() }
            }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let e = estimate {
                Text("Median of \(e.count) ticked").font(.subheadline).foregroundStyle(.secondary)
                Text(e.median.money(e.currency)).font(.largeTitle.bold()).monospacedDigit()
                Text("Range \(e.p25.money(e.currency)) – \(e.p75.money(e.currency))")
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                if let q = item?.quantity, q > 1 {
                    // The listings are for one piece: the object counts that many.
                    Text("Per piece · ×\(q) = \((e.median * Decimal(q)).money(e.currency))")
                        .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
            } else {
                Text("Tick at least one listing.").foregroundStyle(.secondary)
            }
            if !isBook {
                Toggle("Track eBay Price Weekly", isOn: $track).padding(.top, 6)
            }
        }
        .padding(.vertical, 4)
    }

    private var item: PossessionItem? {
        if case .item(let id) = target { return env.inventory.item(id) }
        return nil
    }

    private var book: Book? {
        if case .book(let id) = target { return env.inventory.physicalBook(id) }
        return nil
    }

    private var isBook: Bool {
        if case .book = target { return true }
        return false
    }

    /// What is being priced, shown above the search (never sent).
    private var subject: String? {
        if let item { return item.name }
        if let book { return [book.title, book.firstAuthor].filter { !$0.isEmpty }.joined(separator: " · ") }
        return nil
    }

    /// With a barcode the search is by the barcode alone (words could only hide the right listings).
    private var currentMatch: PossessionEbayMatch {
        PossessionEbayMatch(query: gtin == nil ? PossessionEbayClient.clean(query) ?? "" : "", gtin: gtin, condition: condition)
    }

    /// The words typed, even when the barcode does the search: they keep their own words from counting as junk
    /// or as words to leave out ("Per chi suona la campana").
    private var words: String { PossessionEbayClient.clean(query) ?? "" }

    private var learned: PossessionEbayMatch {
        var m = PossessionEbayMatcher.learn(listings, selected: selected, query: words, condition: condition, gtin: gtin)
        m.query = currentMatch.query
        return m
    }

    private var finalExcludes: [String] {
        var out = learned.exclude.filter { !removedExcludes.contains($0) }
        for w in addedExcludes where !out.contains(w) { out.append(w) }
        return out
    }

    private var finalMatch: PossessionEbayMatch {
        var m = learned
        m.exclude = finalExcludes
        if !useEpid { m.epid = nil }
        return m
    }

    private var estimate: PossessionEbayEstimate? {
        PossessionEbayMatcher.estimate(listings, selected: selected, match: currentMatch, at: Date())
    }

    private func addExclude() {
        let w = newExclude.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        newExclude = ""
        guard !w.isEmpty else { return }
        removedExcludes.remove(w)
        if !addedExcludes.contains(w) { addedExcludes.append(w) }
    }

    private func search() async {
        searching = true
        problem = nil
        note = nil
        defer { searching = false; searched = true }
        do {
            var found = try await env.inventory.searchEbay(currentMatch)
            if found.isEmpty, let code = gtin, PossessionEbayClient.clean(query) != nil {
                // Nothing carries this barcode: the words instead.
                gtin = nil
                found = try await env.inventory.searchEbay(currentMatch)
                note = "No listing has the barcode \(code): searched by the words instead."
            }
            listings = found
            let excluded = Set(finalExcludes)
            selected = PossessionEbayMatcher.defaultSelection(found, query: words)
                .filter { id in
                    guard let l = found.first(where: { $0.id == id }) else { return false }
                    let titleWords = Set(PossessionEbayMatcher.tokens(l.title))
                    return excluded.allSatisfy { !titleWords.contains($0) }
                }
        } catch {
            listings = []
            selected = []
            problem = PossessionEbayFailure.from(error).localizedDescription
        }
    }

    private func accept() {
        guard let e = estimate else { return }
        switch target {
        case .item(let id):
            let match = finalMatch, tracked = track
            env.inventory.run { try await $0.acceptEbay(id, e, match: match, track: tracked) }
        case .book(let id):
            env.inventory.run { try await $0.acceptBookEbay(id, e) }
        }
        dismiss()
    }
}

private struct InventoryListingRow: View {
    let listing: PossessionEbayListing
    let ticked: Bool
    let junk: String?
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 12) {
                Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(ticked ? Color.accentColor : Color.secondary)
                AsyncImage(url: listing.image.flatMap { URL(string: $0) }) { phase in
                    if let img = phase.image { img.resizable().scaledToFill() } else { Color(.tertiarySystemFill) }
                }
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(listing.title).font(.subheadline).lineLimit(3).foregroundStyle(.primary)
                    HStack(spacing: 6) {
                        if let c = listing.condition { Text(c) }
                        if let junk { Text("“\(junk)”").foregroundStyle(.orange) }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Text(listing.price.money(listing.currency)).font(.subheadline).monospacedDigit().foregroundStyle(.primary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(ticked ? .isSelected : [])
        .contextMenu {
            if let url = listing.url.flatMap({ URL(string: $0) }) {
                Link(destination: url) { Label("Open on eBay", systemImage: "safari") }
            }
        }
    }
}

/// Removable word chips.
struct InventoryChips: View {
    let words: [String]
    let remove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(words, id: \.self) { w in
                    Button { remove(w) } label: {
                        HStack(spacing: 4) {
                            Text("−\(w)")
                            Image(systemName: "xmark").font(.caption2.weight(.bold))
                        }
                        .font(.subheadline)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(w)")
                }
            }
        }
    }
}

/// A product barcode (EAN/UPC), for searching eBay by GTIN.
struct InventoryBarcodeSheet: View {
    let found: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            InventoryBarcodeScanner(found: found)
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .bottom) {
                    Text("Point the camera at the product's barcode.")
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.bottom, 30)
                }
                .navigationTitle("Scan Barcode")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

struct InventoryBarcodeScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.ean13, .ean8, .upce])],
            qualityLevel: .balanced, recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        if !controller.isScanning { try? controller.startScanning() }
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        private var done = false

        init(found: @escaping (String) -> Void) {
            self.found = found
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems { check(item) }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            check(item)
        }

        private func check(_ item: RecognizedItem) {
            guard !done, case .barcode(let code) = item, let value = code.payloadStringValue else { return }
            let digits = value.filter(\.isNumber)
            guard [8, 12, 13, 14].contains(digits.count) else { return }
            done = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            found(digits)
        }
    }
}
