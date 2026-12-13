import SwiftUI
import Charts
import NowfrogCore

// MARK: Laundry

/// To wash → In the wash → Clean. Wearing an item moves it to To Wash after its wears-before-wash.
struct WardrobeLaundryPage: View {
    @Binding var page: WardrobePage
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.wardrobe
        let active = model.activeItems
        let dirty = active.filter { $0.laundry == .dirty }
        let washing = active.filter { $0.laundry == .washing }
        let worn = active.filter { $0.laundry == .clean && $0.wearsSinceWash > 0 }
        List {
            PageSearchSection(grouped: true)
            Section {
                SectionPagePicker(title: "View", selection: $page)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            if dirty.isEmpty && washing.isEmpty {
                Section {
                    ContentUnavailableView("All Clean", systemImage: "sparkles",
                                           description: Text("Items you wear move here when they need a wash."))
                }
            }
            if !dirty.isEmpty {
                Section {
                    ForEach(dirty) { item in
                        row(item, action: ("Wash", "washer", .washing))
                    }
                } header: {
                    HStack {
                        Text("To Wash · \(dirty.count)")
                        Spacer()
                        Button("Start Wash") { model.setLaundry(dirty, .washing) }
                            .font(.subheadline.weight(.semibold))
                            .textCase(nil)
                    }
                }
            }
            if !washing.isEmpty {
                Section {
                    ForEach(washing) { item in
                        row(item, action: ("Clean", "checkmark", .clean))
                    }
                } header: {
                    HStack {
                        Text("In the Wash · \(washing.count)")
                        Spacer()
                        Button("All Clean") { model.setLaundry(washing, .clean) }
                            .font(.subheadline.weight(.semibold))
                            .textCase(nil)
                    }
                }
            }
            if !worn.isEmpty {
                Section("Worn, Still Clean") {
                    ForEach(worn) { item in
                        row(item, action: ("To Wash", "basket", .dirty))
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollBounceBehavior(.basedOnSize)
    }

    private func row(_ item: WardrobeItem, action: (title: String, symbol: String, state: LaundryState)) -> some View {
        let model = env.wardrobe
        return NavigationLink(value: WardrobeRoute.item(item.id)) {
            HStack(spacing: 12) {
                WardrobeItemImage(item: item, maxPixel: 200, inset: 3)
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                    Text(item.wearsBeforeWash > 1 ? "Worn \(item.wearsSinceWash) of \(item.wearsBeforeWash) times" : item.category.title)
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button { model.setLaundry([item], action.state) } label: { Label(action.title, systemImage: action.symbol) }
                .tint(action.state == .clean ? .green : .blue)
        }
        .swipeActions(edge: .leading) {
            if item.laundry != .clean {
                Button { model.setLaundry([item], .clean) } label: { Label("Clean", systemImage: "checkmark") }
                    .tint(.green)
            }
        }
    }
}

// MARK: Stats

struct WardrobeStatsPage: View {
    @Binding var page: WardrobePage
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.wardrobe
        let s = model.summary()
        List {
            PageSearchSection(grouped: true)
            Section {
                SectionPagePicker(title: "View", selection: $page)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            Section {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    tile("\(s.itemCount)", "Items", "tshirt")
                    tile(value(s.totalValue), "Closet value", "eurosign")
                    tile("\(s.outfitDaysThisMonth)", "Days logged this month", "calendar")
                    tile("\(s.currentStreak)", s.bestStreak > s.currentStreak ? "Day streak · best \(s.bestStreak)" : "Day streak", "flame")
                    tile("\(s.outfitsThisYear)", "Outfits this year", "rectangle.3.group")
                    tile("\(model.snapshot.looks.count)", "Looks", "square.on.square")
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            Section("Outfits per Month") {
                Chart(s.monthly, id: \.month) { m in
                    BarMark(x: .value("Month", monthStart(m), unit: .month), y: .value("Outfits", m.outfits))
                        .foregroundStyle(Color(hex: 0xff6fae).gradient)
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .month)) { _ in
                        AxisValueLabel(format: .dateTime.month(.narrow), centered: true)
                    }
                }
                .frame(height: 160)
                .padding(.vertical, 6)
            }
            if !s.byCategory.isEmpty {
                Section("By Category") {
                    ForEach(s.byCategory, id: \.category) { c in
                        bar(Label(c.category.title, systemImage: c.category.symbol), count: c.count, total: s.itemCount)
                    }
                }
            }
            if !s.byColor.isEmpty {
                Section("By Colour") {
                    ForEach(s.byColor.prefix(10), id: \.color) { c in
                        bar(HStack(spacing: 8) {
                            WardrobeColorDots(colors: [c.color])
                            Text(c.color.capitalized)
                        }, count: c.count, total: s.itemCount)
                    }
                }
            }
            if !s.mostWorn.isEmpty {
                Section("Most Worn") {
                    ForEach(s.mostWorn, id: \.item.id) { entry in
                        itemRow(entry.item, detail: entry.count == 1 ? "once" : "\(entry.count)×")
                    }
                }
            }
            if !s.bestValue.isEmpty {
                Section {
                    ForEach(s.bestValue, id: \.item.id) { entry in
                        itemRow(entry.item, detail: entry.costPerWear.money(entry.item.currency))
                    }
                } header: {
                    Text("Cost per Wear")
                } footer: {
                    Text("The price divided by the days worn: the lower, the better it paid off.")
                }
            }
            if !s.notWornLately.isEmpty {
                Section("Not Worn in 3 Months") {
                    ForEach(s.notWornLately) { item in
                        itemRow(item, detail: model.usage[item.id].map { WardrobeModel.dayText($0.lastWorn, model.calendar) } ?? "")
                    }
                }
            }
            if !s.neverWorn.isEmpty {
                Section("Never Worn") {
                    ForEach(s.neverWorn) { item in
                        itemRow(item, detail: item.createdAt.formatted(.dateTime.day().month(.abbreviated).year()))
                    }
                }
            }
            if s.laundry[.dirty, default: 0] + s.laundry[.washing, default: 0] > 0 {
                Section("Laundry") {
                    LabeledContent("To wash", value: "\(s.laundry[.dirty, default: 0])")
                    LabeledContent("In the wash", value: "\(s.laundry[.washing, default: 0])")
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func value(_ totals: [String: Decimal]) -> String {
        if totals.isEmpty { return "—" }
        return totals.sorted { $0.key < $1.key }.map { $0.value.money($0.key) }.joined(separator: " + ")
    }

    private func monthStart(_ m: WardrobeMonth) -> Date {
        EventDay(m.year, m.month, 1).start(in: env.wardrobe.calendar)
    }

    private func tile(_ value: String, _ label: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(Color(hex: 0xff6fae))
            Text(value).font(.title2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.footnote).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func bar<L: View>(_ label: L, count: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                label
                Spacer()
                Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
            }
            GeometryReader { geo in
                Capsule().fill(Color(hex: 0xff6fae).opacity(0.8))
                    .frame(width: geo.size.width * CGFloat(count) / CGFloat(max(total, 1)))
            }
            .frame(height: 5)
        }
    }

    private func itemRow(_ item: WardrobeItem, detail: String) -> some View {
        NavigationLink(value: WardrobeRoute.item(item.id)) {
            HStack(spacing: 12) {
                WardrobeItemImage(item: item, maxPixel: 200, inset: 3)
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(item.name).lineLimit(1)
                Spacer()
                Text(detail).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}
