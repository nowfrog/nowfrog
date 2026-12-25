import SwiftUI
import NowfrogCore

/// The Life Clock: a live counter of the time lived, the share of an (estimated) life, and the squares grid.
struct LifeClockView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var unit: LifeGrid.Unit = .weeks
    @State private var selectedRow: Int?
    @State private var showProfile = false
    /// The squares tinted by time spent instead of lived/ahead.
    @State private var heatOn = false
    @State private var heatFilter: TimeSpentFilter = .all
    @State private var heat: LifeGridHeat?

    var body: some View {
        Group {
            if let profile = env.profile.profile {
                content(profile)
            } else {
                ContentUnavailableView {
                    Label("No birth date yet", systemImage: "hourglass")
                } description: {
                    Text("Add your birth date to see your Life Clock.")
                } actions: {
                    Button("Set up") { env.profile.showOnboarding() }
                        .buttonStyle(.glassProminent)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Life Clock")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showProfile = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .accessibilityLabel("Edit profile")
                .disabled(env.profile.profile == nil)
            }
        }
        .sheet(isPresented: $showProfile) {
            NavigationStack {
                ProfileSettingsView(showsClockLink: false)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showProfile = false }
                        }
                    }
            }
        }
    }

    private func content(_ profile: Profile) -> some View {
        let now = Date()
        let estimate = profile.estimate(now: now)
        let clock = profile.lifeClock(now: now)
        let grid = LifeGrid(clock: clock, now: now, unit: unit)
        return ScrollView {
            VStack(spacing: 16) {
                header(profile)

                WrappedLifeClockEntry()

                TimelineView(.periodic(from: .now, by: 1)) { context in
                    LiveCounter(clock: clock, now: context.date)
                }
                .card()

                LifeShare(clock: clock, now: now)
                    .card()

                if let ledger = env.timeSpent.ledger, !ledger.isEmpty {
                    TimeSpentSection(ledger: ledger, clock: clock, now: now, youtube: env.timeSpent.youtube)
                        .card()
                    TimeSpentWeekSection(ledger: ledger, now: now)
                        .card()
                }

                VStack(alignment: .leading, spacing: 14) {
                    Picker("Squares", selection: $unit) {
                        Text("Weeks").tag(LifeGrid.Unit.weeks)
                        Text("Months").tag(LifeGrid.Unit.months)
                    }
                    .pickerStyle(.segmented)

                    if env.timeSpent.ledger.map({ !$0.isEmpty }) ?? false {
                        heatControls
                    }

                    rowCaption(grid)

                    LifeGridView(grid: grid, selectedRow: $selectedRow, animate: !reduceMotion, heat: heatOn ? heat : nil)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(unit == .weeks ? "Your life in weeks" : "Your life in months")
                        .accessibilityValue(summary(clock: clock, now: now))
                }
                .card()
                .task(id: HeatKey(on: heatOn, unit: unit, filter: heatFilter, revision: env.timeSpent.revision)) {
                    await loadHeat(grid)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Based on an estimate of \(ProfileFormat.years(estimate.years)) years\(profile.answers == nil ? " (the Italian average)" : ""). Change it from the button at the top.")
                    Text(LongevityCopy.disclaimer)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
            }
            .padding(.horizontal, 16)
            // room for the floating bottom buttons (tab bar, mini player): they never cover a card
            .padding(.bottom, 140)
        }
        .onChange(of: unit) { _, _ in selectedRow = nil }
        // the YouTube & Shorts totals (Google Takeout, on the Worker) are read again whenever the Life Clock opens
        .task { env.timeSpent.refreshYouTube(force: true) }
    }

    private struct HeatKey: Equatable {
        let on: Bool
        let unit: LifeGrid.Unit
        let filter: TimeSpentFilter
        let revision: Int
    }

    /// "Time spent" switch and the category it shows.
    private var heatControls: some View {
        HStack {
            Toggle(isOn: $heatOn.animation()) {
                Label("Time spent", systemImage: "flame.fill")
                    .font(.subheadline.weight(.semibold))
            }
            .toggleStyle(.button)
            .buttonStyle(.bordered)
            .tint(heatOn ? heatFilter.color : .secondary)
            Spacer()
            if heatOn {
                Picker("Category", selection: $heatFilter) {
                    ForEach(TimeSpentFilter.choices, id: \.self) { f in
                        Text(f.title).tag(f)
                    }
                }
                .pickerStyle(.menu)
            }
        }
    }

    /// The grid's heat, worked out off the main actor when the switch, the squares, the category or the data change.
    private func loadHeat(_ grid: LifeGrid) async {
        guard heatOn, let ledger = env.timeSpent.ledger else { return }
        let filter = heatFilter
        let color = filter.color
        let built = await Task.detached(priority: .userInitiated) { ledger.heat(grid: grid, filter: filter) }.value
        guard !Task.isCancelled else { return }
        heat = LifeGridHeat(heat: built, color: color)
    }

    /// Photo (or initials) and name; tapping it opens the profile.
    private func header(_ profile: Profile) -> some View {
        Button {
            showProfile = true
        } label: {
            HStack(spacing: 14) {
                ProfileAvatarView(size: 60)
                VStack(alignment: .leading, spacing: 2) {
                    Text(profile.name ?? "Your profile")
                        .font(.title3.bold())
                        .foregroundStyle(.primary)
                    Text("Born \(profile.birth.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: profile.timeZone)))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Edit profile")
    }

    private func summary(clock: LifeClock, now: Date) -> String {
        switch unit {
        case .weeks:
            return "You have lived \(clock.weeksLived(at: now).formatted()) of about \(clock.expectedTotalWeeks.formatted()) weeks"
        case .months:
            return "You have lived \(clock.monthsLived(at: now).formatted()) of about \(clock.expectedTotalMonths.formatted()) months"
        }
    }

    @ViewBuilder private func rowCaption(_ grid: LifeGrid) -> some View {
        if let row = selectedRow, row < grid.rows {
            let info = grid.rowInfo(row)
            let years = info.calendarYears.lowerBound == info.calendarYears.upperBound
                ? "\(info.calendarYears.lowerBound)"
                : "\(info.calendarYears.lowerBound)–\(info.calendarYears.upperBound)"
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Age \(info.age)").font(.headline)
                    Text(years).font(.headline).foregroundStyle(.secondary)
                    Spacer()
                    Text(row < grid.currentRow ? "Lived" : row == grid.currentRow ? "Now" : "Ahead")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(row == grid.currentRow ? LifeClockPalette.current : Color.secondary)
                }
                .monospacedDigit()
                if row <= grid.currentRow, let ledger = env.timeSpent.ledger, !ledger.isEmpty {
                    TimeSpentRowSummary(numbers: ledger.row(row, grid: grid))
                }
            }
        } else {
            Text(heatOn && heat != nil
                 ? "Brighter squares: more time spent on \(heatFilter == .all ? "TV, movies, games, books, YouTube and RSS" : heatFilter.title). Tap a row for that year's numbers."
                 : "One row per year of life, one square per \(unit == .weeks ? "week" : "month"). Tap a row to see which year it was.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// "36 years · 212 days" and the time of day lived, ticking.
struct LiveCounter: View {
    let clock: LifeClock
    let now: Date

    var body: some View {
        let a = clock.yearsAndDays(at: now)
        VStack(alignment: .leading, spacing: 6) {
            Text("TIME LIVED")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(a.years)").font(.system(size: 50, weight: .bold, design: .rounded))
                Text(a.years == 1 ? "year" : "years").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                Text("\(a.days)").font(.system(size: 50, weight: .bold, design: .rounded))
                Text(a.days == 1 ? "day" : "days").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            Text(ProfileFormat.clock(a))
                .font(.system(size: 36, weight: .semibold, design: .rounded))
                .foregroundStyle(LifeClockPalette.gradient)
                .contentTransition(.numericText())
            Text("\(clock.totalDays(at: now).formatted()) days · \(clock.totalHours(at: now).formatted()) hours · \(clock.totalSeconds(at: now).formatted()) seconds")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Time lived")
        .accessibilityValue("\(a.years) years, \(a.days) days, \(a.hours) hours and \(a.minutes) minutes")
    }
}

/// Share of the estimated life already lived, as a ring, with weeks left and the next birthday.
struct LifeShare: View {
    let clock: LifeClock
    let now: Date

    var body: some View {
        let fraction = clock.fractionLived(at: now)
        let birthday = clock.nextBirthday(at: now)
        HStack(spacing: 18) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 10)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(AngularGradient(colors: LifeClockPalette.colors + [LifeClockPalette.colors[0]], center: .center),
                            style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(fraction.formatted(.percent.precision(.fractionLength(1))))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
            }
            .frame(width: 88, height: 88)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text("≈ \(clock.weeksLeft(at: now).formatted()) weeks left")
                    .font(.title3.bold())
                Text("\(clock.weeksLived(at: now).formatted()) of about \(clock.expectedTotalWeeks.formatted()) weeks lived")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(birthday.daysUntil == 0 ? "Happy birthday! You're \(birthday.age) today."
                     : "Turning \(birthday.age) in \(birthday.daysUntil) day\(birthday.daysUntil == 1 ? "" : "s")")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(fraction.formatted(.percent.precision(.fractionLength(0)))) of your estimated life lived")
    }
}

/// Today tab card: compact live counter and this year's week squares. Opens the Life Clock.
struct LifeClockCard: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        if let profile = env.profile.profile {
            NavigationLink {
                LifeClockView()
            } label: {
                filled(profile)
            }
            .buttonStyle(.plain)
        } else {
            Button {
                env.profile.showOnboarding()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "hourglass")
                        .font(.title2)
                        .foregroundStyle(LifeClockPalette.gradient)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Set up your Life Clock").font(.headline)
                        Text("Add your birth date to see the time you've lived.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                .card()
            }
            .buttonStyle(.plain)
        }
    }

    private func filled(_ profile: Profile) -> some View {
        let now = Date()
        let clock = profile.lifeClock(now: now)
        let grid = LifeGrid(clock: clock, now: now, unit: .weeks)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Life Clock", systemImage: "hourglass").font(.headline)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let a = clock.yearsAndDays(at: context.date)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(a.years)y \(a.days)d")
                        .font(.system(.title, design: .rounded).weight(.bold))
                    Text(ProfileFormat.clock(a))
                        .font(.system(.title2, design: .rounded).weight(.semibold))
                        .foregroundStyle(LifeClockPalette.gradient)
                }
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("You have lived \(a.years) years and \(a.days) days")
            }
            LifeYearStrip(grid: grid)
            Text("Week \(grid.currentColumn + 1) of your \(grid.currentRow + 1)\(ordinalSuffix(grid.currentRow + 1)) year · ≈ \(clock.weeksLeft(at: now).formatted()) weeks left")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .card()
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the Life Clock")
    }

    private func ordinalSuffix(_ n: Int) -> String {
        if (11...13).contains(n % 100) { return "th" }
        switch n % 10 {
        case 1: return "st"
        case 2: return "nd"
        case 3: return "rd"
        default: return "th"
        }
    }
}
