import SwiftUI
import MapKit
import NowfrogCore

/// Adjust Date & Time, like Photos: the original date for reference, a calendar and a time; saved as local wall-clock
/// time (the PC script writes it into the original on its next run; Revert brings the original back).
struct PhotoAdjustDateSheet: View {
    @Environment(\.dismiss) private var dismiss
    let entry: PhotoEntry
    let onSave: (Date) -> Void
    @State private var date: Date

    init(entry: PhotoEntry, onSave: @escaping (Date) -> Void) {
        self.entry = entry
        self.onSave = onSave
        _date = State(initialValue: entry.takenDate() ?? Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Original") {
                        Text(entry.takenDate()?.formatted(date: .abbreviated, time: .shortened) ?? "No Date")
                    }
                    LabeledContent("Adjusted") {
                        Text(date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(Color.accentColor)
                    }
                }
                Section {
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                    DatePicker("Time", selection: $date, displayedComponents: .hourAndMinute)
                }
            }
            .navigationTitle("Adjust Date & Time")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Adjust", systemImage: "checkmark") {
                        onSave(date)
                        dismiss()
                    }
                    .buttonStyle(.glassProminent)
                }
            }
        }
        .presentationDetents([.large])
    }
}

/// Adjust Location, like Photos: search a place or tap the map to drop the pin.
struct PhotoAdjustLocationSheet: View {
    @Environment(\.dismiss) private var dismiss
    let entry: PhotoEntry
    let onSave: (PhotoEditLocation) -> Void
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var pin: CLLocationCoordinate2D?
    @State private var pinName: String?
    @State private var position: MapCameraPosition
    @State private var searching: Task<Void, Never>?

    init(entry: PhotoEntry, onSave: @escaping (PhotoEditLocation) -> Void) {
        self.entry = entry
        self.onSave = onSave
        let start = entry.gps.flatMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil }
        _pin = State(initialValue: start)
        _pinName = State(initialValue: entry.place.map(PhotoFacetPicker.cityTitle))
        _position = State(initialValue: start.map {
            .region(MKCoordinateRegion(center: $0, latitudinalMeters: 6000, longitudinalMeters: 6000))
        } ?? .automatic)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !results.isEmpty {
                    List(results, id: \.self) { item in
                        Button {
                            choose(item)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name ?? "Place").foregroundStyle(.primary)
                                if let sub = subtitle(item) {
                                    Text(sub).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .frame(maxHeight: 260)
                }
                MapReader { proxy in
                    Map(position: $position) {
                        if let pin {
                            Marker(pinName ?? "Location", coordinate: pin)
                        }
                    }
                    .onTapGesture { point in
                        guard let c = proxy.convert(point, from: .local) else { return }
                        pin = c
                        pinName = nil
                        results = []
                    }
                }
                if let pin {
                    Text(pinName ?? String(format: "%.5f, %.5f", pin.latitude, pin.longitude))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(10)
                } else {
                    Text("Search for a place or tap the map.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(10)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Places")
            .onChange(of: query) { _, q in search(q) }
            .navigationTitle("Adjust Location")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") {
                        if let pin { onSave(PhotoEditLocation(lat: pin.latitude, lon: pin.longitude)) }
                        dismiss()
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(pin == nil)
                }
            }
        }
    }

    private func subtitle(_ item: MKMapItem) -> String? {
        let p = item.placemark
        let parts = [p.locality, p.administrativeArea, p.country].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func choose(_ item: MKMapItem) {
        let c = item.placemark.coordinate
        pin = c
        pinName = item.name
        results = []
        position = .region(MKCoordinateRegion(center: c, latitudinalMeters: 6000, longitudinalMeters: 6000))
    }

    /// Searches as Andrea types (a short pause first).
    private func search(_ q: String) {
        searching?.cancel()
        let text = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else {
            results = []
            return
        }
        searching = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = text
            request.resultTypes = [.address, .pointOfInterest]
            let found = (try? await MKLocalSearch(request: request).start())?.mapItems ?? []
            guard !Task.isCancelled else { return }
            results = Array(found.prefix(12))
        }
    }
}
