import SwiftUI
import NowfrogCore

/// What the "log what you wore" sheet opens with.
struct WardrobeWearTarget: Identifiable {
    let id = UUID()
    var day: EventDay
    var lookId: UUID?
}

/// A month of worn outfits: each day shows what was worn; tap a day for the details or to log one.
struct WardrobeCalendarPage: View {
    @Binding var page: WardrobePage
    let log: (EventDay) -> Void
    @Environment(AppEnvironment.self) private var env
    @State private var month = Date()
    @State private var selected: EventDay?

    var body: some View {
        let model = env.wardrobe
        let cal = model.calendar
        let byDay = WardrobeStats.byDay(model.snapshot.wears)
        let day = selected ?? model.today
        List {
            PageSearchSection(grouped: true)
            Section {
                SectionPagePicker(title: "View", selection: $page)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            Section {
                VStack(spacing: 10) {
                    HStack {
                        Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                            .accessibilityLabel("Previous month")
                        Spacer()
                        Text(month.formatted(.dateTime.month(.wide).year())).font(.headline)
                        Spacer()
                        Button { shift(1) } label: { Image(systemName: "chevron.right") }
                            .accessibilityLabel("Next month")
                    }
                    .buttonStyle(.borderless)
                    grid(byDay: byDay, cal: cal)
                    Button("Today") {
                        month = Date()
                        selected = model.today
                    }
                    .buttonStyle(.borderless)
                    .font(.subheadline)
                }
                .padding(.vertical, 6)
            }
            Section(WardrobeModel.dayText(day, cal)) {
                let wears = byDay[day] ?? []
                if wears.isEmpty {
                    Text("Nothing logged on this day.").foregroundStyle(.secondary)
                }
                ForEach(wears) { w in
                    WearRow(wear: w)
                        .swipeActions {
                            Button(role: .destructive) { model.removeWear(w) } label: { Label("Remove", systemImage: "trash") }
                        }
                }
                Button {
                    log(day)
                } label: {
                    Label("Log an Outfit", systemImage: "plus.circle")
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func shift(_ months: Int) {
        month = env.wardrobe.calendar.date(byAdding: .month, value: months, to: month) ?? month
    }

    private func grid(byDay: [EventDay: [WardrobeWear]], cal: Calendar) -> some View {
        let start = cal.date(from: cal.dateComponents([.year, .month], from: month)) ?? month
        let count = cal.range(of: .day, in: .month, for: start)?.count ?? 30
        // Monday first, as nowfrog's other calendars.
        let lead = (cal.component(.weekday, from: start) + 5) % 7
        let first = EventDay(start, in: cal)
        let cells: [EventDay?] = Array(repeating: nil, count: lead) + (0..<count).map { Optional(first.adding(days: $0)) }
        let symbols = ["M", "T", "W", "T", "F", "S", "S"]
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)
        let today = env.wardrobe.today
        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(0..<7, id: \.self) { i in
                Text(symbols[i]).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                if let day {
                    DayCell(day: day, wears: byDay[day] ?? [], isToday: day == today, isSelected: day == (selected ?? today))
                        .onTapGesture { selected = day }
                        .accessibilityAddTraits(.isButton)
                } else {
                    Color.clear.frame(height: 46)
                }
            }
        }
    }
}

private struct DayCell: View {
    let day: EventDay
    let wears: [WardrobeWear]
    let isToday: Bool
    let isSelected: Bool
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.wardrobe
        let firstItem = wears.first.flatMap { w in w.itemIds.lazy.compactMap { model.item($0) }.first }
        VStack(spacing: 2) {
            Text("\(day.day)")
                .font(.caption.weight(isToday ? .bold : .regular))
                .foregroundStyle(isToday ? Color.accentColor : Color.primary)
            ZStack {
                if let firstItem {
                    WardrobeItemImage(item: firstItem, maxPixel: 120, inset: 2)
                        .clipShape(Circle())
                } else {
                    Circle().fill(Color.clear)
                }
            }
            .frame(width: 26, height: 26)
        }
        .frame(maxWidth: .infinity, minHeight: 46)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(day.start(in: env.wardrobe.calendar).formatted(date: .long, time: .omitted)), \(wears.isEmpty ? "nothing logged" : "\(wears.count) outfits")")
    }
}

/// A logged outfit: its look (or items) as small pictures and its name.
struct WearRow: View {
    let wear: WardrobeWear
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.wardrobe
        let items = wear.itemIds.compactMap { model.item($0) }
        let destination = route(items)
        let row = HStack(spacing: 10) {
            HStack(spacing: -10) {
                ForEach(items.prefix(4)) { item in
                    WardrobeItemImage(item: item, maxPixel: 160, inset: 2)
                        .frame(width: 38, height: 38)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(Color(.systemBackground), lineWidth: 2))
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title(of: wear)).lineLimit(2)
                if !wear.note.isEmpty {
                    Text(wear.note).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        if let destination {
            NavigationLink(value: destination) { row }
        } else {
            row
        }
    }

    /// The look when it still exists, else the item when there is only one.
    private func route(_ items: [WardrobeItem]) -> WardrobeRoute? {
        if let id = wear.lookId, env.wardrobe.look(id) != nil { return .look(id) }
        if items.count == 1 { return .item(items[0].id) }
        return nil
    }
}

/// Log what was worn on a day: a saved look or items picked one by one.
struct WardrobeLogWearSheet: View {
    let target: WardrobeWearTarget
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    private enum Mode: String, CaseIterable, Identifiable {
        case look = "Look"
        case items = "Items"
        var id: String { rawValue }
    }

    @State private var mode: Mode = .look
    @State private var date = Date()
    @State private var lookId: UUID?
    @State private var itemIds: [UUID] = []
    @State private var note = ""
    @State private var category: WardrobeCategory?
    @State private var loaded = false

    var body: some View {
        let model = env.wardrobe
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    DatePicker("Day", selection: $date, displayedComponents: .date)
                    Picker("What", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if mode == .look {
                        looks
                    } else {
                        items
                    }
                    TextField("Note (optional)", text: $note, axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.roundedBorder)
                }
                .padding(.horizontal, MediaLayout.margin)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("What Did You Wear?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Log") { save() }
                        .disabled(mode == .look ? lookId == nil : itemIds.isEmpty)
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                date = target.day.start(in: model.calendar).addingTimeInterval(12 * 3600)
                lookId = target.lookId
                if model.snapshot.looks.isEmpty { mode = .items }
            }
        }
    }

    @ViewBuilder private var looks: some View {
        let model = env.wardrobe
        if model.snapshot.looks.isEmpty {
            Text("No looks yet: pick items instead, or compose a look in Looks.")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            MediaGrid(.count(3), rowSpacing: 12) {
                ForEach(WardrobeLooksPage.ordered(model.snapshot.looks)) { look in
                    Button { lookId = look.id } label: {
                        WardrobeLookCard(look: look)
                            .overlay(alignment: .topLeading) {
                                if lookId == look.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(.white, Color.accentColor)
                                        .padding(6)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(lookId == look.id ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder private var items: some View {
        let model = env.wardrobe
        let all = model.activeItems
        let shown = category.map { c in all.filter { $0.category == c } } ?? all
        WardrobeCategoryChips(selection: $category, available: WardrobeItemsPage.categories(in: all))
        if all.isEmpty {
            Text("Add items to your wardrobe first.").font(.footnote).foregroundStyle(.secondary)
        }
        MediaGrid(.count(4), rowSpacing: 10) {
            ForEach(shown) { item in
                let on = itemIds.contains(item.id)
                Button {
                    if on { itemIds.removeAll { $0 == item.id } } else { itemIds.append(item.id) }
                } label: {
                    MediaFrame(aspect: MediaAspect.square, cornerRadius: 10) {
                        WardrobeItemImage(item: item, maxPixel: 240, inset: 4)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(on ? Color.accentColor : .clear, lineWidth: 3)
                    }
                    .overlay(alignment: .topTrailing) {
                        if on {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.white, Color.accentColor)
                                .padding(4)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.name)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    private func save() {
        let model = env.wardrobe
        let day = EventDay(date, in: model.calendar)
        if mode == .look, let id = lookId, let look = model.look(id) {
            model.wear(look, day: day, note: note)
        } else {
            let picked = itemIds.compactMap { model.item($0) }
            guard !picked.isEmpty else { return }
            model.wear(picked, day: day, note: note)
        }
        dismiss()
    }
}
