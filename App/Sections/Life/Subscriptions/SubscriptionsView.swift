import SwiftUI
import NowfrogCore

enum SubscriptionEditorTarget: Identifiable {
    case new
    case edit(SubscriptionItem)

    var id: String {
        switch self {
        case .new: return "new"
        case .edit(let s): return s.id.uuidString
        }
    }
}

/// Totals at the top, renewals coming up, then every subscription.
struct SubscriptionsView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var editing: SubscriptionEditorTarget?
    @State private var deleting: SubscriptionItem?
    @State private var showDelete = false

    var body: some View {
        @Bindable var model = env.subscriptions
        let totals = model.totals
        let upcoming = model.upcoming(days: 30)
        List {
            Section {
                HStack(spacing: 0) {
                    TotalColumn(title: "Monthly", value: totals.monthlyEUR.money("EUR"))
                    Divider().frame(height: 44)
                    TotalColumn(title: "Yearly", value: totals.yearlyEUR.money("EUR"))
                }
                .padding(.vertical, 6)
            } footer: {
                if !totals.missingRates.isEmpty {
                    Text("Not counted: \(totals.missingRates.joined(separator: ", ")) (no exchange rate). Add euros per unit in Subscriptions/rates.json, e.g. {\"USD\": 0.92}.")
                }
            }

            if !upcoming.isEmpty {
                Section("Next 30 Days") {
                    ForEach(upcoming, id: \.subscription.id) { item in
                        Button {
                            editing = .edit(item.subscription)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.subscription.name).foregroundStyle(.primary)
                                    Text(when(item.daysAway, item.date))
                                        .font(.subheadline)
                                        .foregroundStyle(item.daysAway <= 2 ? Color.orange : Color.secondary)
                                }
                                Spacer()
                                Text(item.subscription.amount.money(item.subscription.currency))
                                    .monospacedDigit()
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                }
            }

            Section("Active") {
                if model.active.isEmpty {
                    Button {
                        editing = .new
                    } label: {
                        Label("Add a Subscription", systemImage: "plus.circle.fill")
                    }
                }
                ForEach(model.active) { s in row(s) }
            }

            if !model.paused.isEmpty {
                Section("Paused") {
                    ForEach(model.paused) { s in row(s) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Subscriptions")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editing = .new
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New Subscription")
            }
        }
        .refreshable { await env.subscriptions.refresh() }
        .sheet(item: $editing) { target in
            SubscriptionEditor(target: target)
        }
        .confirmationDialog("Delete \(deleting?.name ?? "subscription")?", isPresented: $showDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let s = deleting { model.delete(s) }
                deleting = nil
            }
        } message: {
            Text("Past payments stay in your activity history.")
        }
        .alert("Couldn't Save", isPresented: $model.hasError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private func row(_ s: SubscriptionItem) -> some View {
        let model = env.subscriptions
        return Button {
            editing = .edit(s)
        } label: {
            HStack(spacing: 12) {
                Text(String(s.name.prefix(1)).uppercased())
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(s.active ? Color.orange.gradient : Color.gray.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.name).foregroundStyle(.primary)
                    Text([s.category, s.cycle.label.capitalized].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(s.amount.money(s.currency))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    if s.active {
                        Text(s.nextRenewal.lifeLabel(withTime: false, calendar: model.calendar))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                deleting = s
                showDelete = true
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading) {
            Button {
                model.setActive(s, !s.active)
            } label: {
                Label(s.active ? "Pause" : "Resume", systemImage: s.active ? "pause" : "play")
            }
            .tint(s.active ? .gray : .green)
        }
    }

    private func when(_ daysAway: Int, _ date: Date) -> String {
        switch daysAway {
        case 0: return "Renews today"
        case 1: return "Renews tomorrow"
        default: return "Renews in \(daysAway) days · \(date.formatted(date: .abbreviated, time: .omitted))"
        }
    }
}

private struct TotalColumn: View {
    let title: String
    let value: String

    var body: some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.bold())
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

enum CycleChoice: String, CaseIterable, Identifiable {
    case weekly, monthly, quarterly, yearly, custom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .weekly: return "Weekly"
        case .monthly: return "Monthly"
        case .quarterly: return "Quarterly"
        case .yearly: return "Yearly"
        case .custom: return "Every N Months"
        }
    }
}

struct SubscriptionEditor: View {
    let target: SubscriptionEditorTarget
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SubscriptionItem
    @State private var amountText: String
    @State private var cycleChoice: CycleChoice
    @State private var everyMonths: Int
    @State private var account: String
    @State private var renewalTouched = false
    @State private var suggested: Date?

    static let currencies = ["EUR", "USD", "GBP", "CHF", "JPY", "SEK", "NOK", "DKK", "PLN", "CAD", "AUD"]
    static let reminderOptions: [(Int, String)] = [
        (-1, "Never"), (0, "On the day"), (1, "1 day before"), (2, "2 days before"),
        (3, "3 days before"), (7, "1 week before"), (14, "2 weeks before"),
    ]

    init(target: SubscriptionEditorTarget) {
        self.target = target
        let s: SubscriptionItem
        switch target {
        case .new:
            let today = Calendar.autoupdatingCurrent.startOfDay(for: Date())
            s = SubscriptionItem(name: "", amount: 0, currency: "EUR", cycle: .monthly, startDate: today, nextRenewal: today)
        case .edit(let existing):
            s = existing
        }
        _draft = State(initialValue: s)
        _amountText = State(initialValue: s.amount == 0 ? "" : SubscriptionMath.format(s.amount))
        _account = State(initialValue: s.paymentAccount ?? "")
        switch s.cycle {
        case .weekly:
            _cycleChoice = State(initialValue: .weekly)
            _everyMonths = State(initialValue: 2)
        case .monthly:
            _cycleChoice = State(initialValue: .monthly)
            _everyMonths = State(initialValue: 2)
        case .quarterly:
            _cycleChoice = State(initialValue: .quarterly)
            _everyMonths = State(initialValue: 2)
        case .yearly:
            _cycleChoice = State(initialValue: .yearly)
            _everyMonths = State(initialValue: 2)
        case .everyNMonths(let n):
            _cycleChoice = State(initialValue: .custom)
            _everyMonths = State(initialValue: max(n, 1))
        }
    }

    var body: some View {
        let calendar = env.subscriptions.calendar
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $draft.name)
                        .font(.headline)
                    HStack {
                        TextField("Amount", text: $amountText)
                            .keyboardType(.decimalPad)
                        Picker("Currency", selection: $draft.currency) {
                            ForEach(currencyOptions, id: \.self) { code in
                                Text(code).tag(code)
                            }
                        }
                        .labelsHidden()
                    }
                    Picker("Billing", selection: $cycleChoice) {
                        ForEach(CycleChoice.allCases) { c in
                            Text(c.title).tag(c)
                        }
                    }
                    if cycleChoice == .custom {
                        Stepper("Every \(everyMonths) months", value: $everyMonths, in: 1...120)
                    }
                    if let amount = parsedAmount, amount > 0 {
                        let preview = previewSubscription(amount)
                        LabeledContent("Per month", value: SubscriptionMath.monthlyCost(preview).money(draft.currency))
                        LabeledContent("Per year", value: SubscriptionMath.yearlyCost(preview).money(draft.currency))
                    }
                }

                Section {
                    DatePicker("Started", selection: $draft.startDate, displayedComponents: .date)
                    DatePicker("Next renewal", selection: $draft.nextRenewal, displayedComponents: .date)
                    Picker("Remind me", selection: $draft.remindDaysBefore) {
                        ForEach(Self.reminderOptions, id: \.0) { option in
                            Text(option.1).tag(option.0)
                        }
                    }
                    Toggle("Active", isOn: $draft.active)
                } footer: {
                    Text("Each renewal is recorded as money spent when its day comes.")
                }

                Section {
                    TextField("Category, e.g. Video", text: $draft.category)
                    TextField("Paid from (account)", text: $account)
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(1...5)
                }

                if case .edit(let s) = target {
                    Section {
                        Button("Delete Subscription", role: .destructive) {
                            env.subscriptions.delete(s)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "New Subscription" : "Edit Subscription")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: draft.startDate) { _, _ in suggestRenewal(calendar) }
            .onChange(of: cycleChoice) { _, _ in suggestRenewal(calendar) }
            .onChange(of: everyMonths) { _, _ in suggestRenewal(calendar) }
            .onChange(of: draft.nextRenewal) { _, value in
                // Typing a renewal date by hand stops the automatic suggestion.
                if value != suggested { renewalTouched = true }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Done") { save() }
                        .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || parsedAmount == nil)
                }
            }
        }
    }

    private var isNew: Bool {
        if case .new = target { return true }
        return false
    }

    private var currencyOptions: [String] {
        Self.currencies.contains(draft.currency) ? Self.currencies : Self.currencies + [draft.currency]
    }

    /// Accepts "9.99" and "9,99".
    private var parsedAmount: Decimal? {
        let text = amountText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard !text.isEmpty, let value = Decimal(string: text), value >= 0 else { return nil }
        return value
    }

    private var cycle: BillingCycle {
        switch cycleChoice {
        case .weekly: return .weekly
        case .monthly: return .monthly
        case .quarterly: return .quarterly
        case .yearly: return .yearly
        case .custom: return .everyNMonths(everyMonths)
        }
    }

    private func previewSubscription(_ amount: Decimal) -> SubscriptionItem {
        var s = draft
        s.amount = amount
        s.cycle = cycle
        return s
    }

    /// While the renewal date has not been set by hand, it follows the start date and the cycle.
    private func suggestRenewal(_ calendar: Calendar) {
        guard !renewalTouched else { return }
        if let next = SubscriptionMath.firstRenewal(start: draft.startDate, cycle: cycle, onOrAfter: Date(), calendar: calendar) {
            suggested = next
            draft.nextRenewal = next
        }
    }

    private func save() {
        guard let amount = parsedAmount else { return }
        var s = draft
        s.amount = amount
        s.cycle = cycle
        let trimmed = account.trimmingCharacters(in: .whitespacesAndNewlines)
        s.paymentAccount = trimmed.isEmpty ? nil : trimmed
        s.startDate = env.subscriptions.calendar.startOfDay(for: s.startDate)
        s.nextRenewal = env.subscriptions.calendar.startOfDay(for: s.nextRenewal)
        env.subscriptions.save(s, isNew: isNew)
        dismiss()
    }
}
