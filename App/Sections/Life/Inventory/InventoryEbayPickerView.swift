import SwiftUI
import VisionKit
import NowfrogCore

/// "Check eBay": the current listings for the text (or barcode) Andrea typed; Andrea ticks the ones that ARE the
/// product, the median and range follow the ticked set live, and "Use This Value" saves it with the match learnt from
/// the selection (product id, category, words to leave out, condition, a sanity range) for the weekly re-pricing.
/// Thumbnails come straight from eBay's image links and are never stored.
struct InventoryEbayPickerView: View {
    let item: PossessionItem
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
                    TextField("What to search for", text: $query)
                        .autocorrectionDisabled()
                        .onSubmit { Task { await search() } }
                    if let gtin {
                        LabeledContent("Barcode") {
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
                    Text("Only this text (or the barcode) is sent to eBay through your nowfrog server. These are asking prices of current listings, not sold prices: eBay keeps sold prices for approved partners.")
                }

                if searching {
                    Section { HStack { Spacer(); ProgressView(); Spacer() } }
                } else if let problem {
                    Section { Text(problem).foregroundStyle(.secondary) }
                } else if searched && listings.isEmpty {
                    Section { Text("No listing found. Try fewer or different words.").foregroundStyle(.secondary) }
                }

                if !listings.isEmpty {
                    Section {
                        summary
                    }
                    if !learned.exclude.isEmpty || !addedExcludes.isEmpty || learned.epid != nil {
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
                    }
                }
            }
            .navigationTitle("Check eBay")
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
                if let t = item.ebayTracking {
                    query = t.match.query
                    gtin = t.match.gtin
                    condition = t.match.condition
                    removedExcludes = []
                    addedExcludes = t.match.exclude
                } else {
                    query = item.ebayQuery
                    condition = item.condition == .new ? .new : .used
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
            } else {
                Text("Tick at least one listing.").foregroundStyle(.secondary)
            }
            Toggle("Track eBay Price Weekly", isOn: $track).padding(.top, 6)
        }
        .padding(.vertical, 4)
    }

    private var currentMatch: PossessionEbayMatch {
        PossessionEbayMatch(query: PossessionEbayClient.clean(query) ?? "", gtin: gtin, condition: condition)
    }

    private var learned: PossessionEbayMatch {
        PossessionEbayMatcher.learn(listings, selected: selected, query: currentMatch.query, condition: condition, gtin: gtin)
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
        defer { searching = false; searched = true }
        do {
            guard let found = try await env.inventory.searchEbay(currentMatch) else {
                problem = "eBay not set up yet."
                listings = []
                return
            }
            listings = found
            let excluded = Set(finalExcludes)
            selected = PossessionEbayMatcher.defaultSelection(found, query: currentMatch.query)
                .filter { id in
                    guard let l = found.first(where: { $0.id == id }) else { return false }
                    let words = Set(PossessionEbayMatcher.tokens(l.title))
                    return excluded.allSatisfy { !words.contains($0) }
                }
        } catch {
            problem = error.localizedDescription
        }
    }

    private func accept() {
        guard let e = estimate else { return }
        let id = item.id, match = finalMatch, tracked = track
        env.inventory.run { try await $0.acceptEbay(id, e, match: match, track: tracked) }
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
