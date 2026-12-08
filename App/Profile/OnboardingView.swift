import SwiftUI
import NowfrogCore

/// First launch: welcome (or restore) → birth date and time → sex → optional questionnaire → done.
/// Shown full screen by `ProfileOnboardingModifier` while `Documents/Profile/profile.json` does not exist.
struct OnboardingView: View {
    private enum Step: Hashable { case welcome, birth, sex, ask, questions, done }

    @Environment(AppEnvironment.self) private var env
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step: Step = .welcome
    @State private var forward = true

    @State private var day: Date = Calendar.current.date(byAdding: .year, value: -30, to: .now) ?? .now
    @State private var timeKnown = false
    @State private var time: Date = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: .now) ?? .now
    @State private var sex: Sex?
    @State private var answers: LongevityAnswers?

    @State private var loggedIn = false
    @State private var restoring = false
    @State private var restoreMessage: String?
    @State private var showLogin = false
    @State private var saveError: String?

    private var calendar: Calendar { Calendar.current }
    private var birth: Date { ProfileFormat.birth(day: day, time: time, timeKnown: timeKnown, calendar: calendar) }

    var body: some View {
        ZStack {
            LinearGradient(colors: [LifeClockPalette.colors[0].opacity(0.16), Color(.systemBackground), LifeClockPalette.colors[2].opacity(0.14)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            Group {
                switch step {
                case .welcome: welcome
                case .birth: birthStep
                case .sex: sexStep
                case .ask: askStep
                case .questions:
                    QuestionnaireView(sex: sex, birth: birth, initial: answers,
                                      onBack: { go(.ask) },
                                      onFinish: { a in answers = a; go(.done) })
                case .done: doneStep
                }
            }
            .id(step)
            .transition(transition)
        }
        .sheet(isPresented: $showLogin, onDismiss: { Task { await checkLogin() } }) {
            LoginSheet(service: .nowfrog)
        }
        .task { await checkLogin() }
    }

    private var transition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                           removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity))
    }

    private func go(_ target: Step) {
        forward = order(target) > order(step)
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.45)) {
            step = target
        }
    }

    private func order(_ s: Step) -> Int {
        switch s {
        case .welcome: return 0
        case .birth: return 1
        case .sex: return 2
        case .ask: return 3
        case .questions: return 4
        case .done: return 5
        }
    }

    // MARK: Welcome / restore

    private var welcome: some View {
        StepScaffold(title: "Welcome to nowfrog",
                     subtitle: "Let's start with you. Your birth date drives the Life Clock: the time you've lived, one square per week.") {
            Image(systemName: "hourglass")
                .font(.system(size: 88, weight: .light))
                .foregroundStyle(LifeClockPalette.gradient)
                .symbolEffect(.breathe, isActive: !reduceMotion)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .accessibilityHidden(true)
            if let restoreMessage {
                Text(restoreMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } footer: {
            Button { go(.birth) } label: { WideLabel(title: "Get started") }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
            if loggedIn {
                Button(action: restore) {
                    if restoring {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 6)
                    } else {
                        WideLabel(title: "Restore from nowfrog backup", systemImage: "arrow.down.doc")
                    }
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .disabled(restoring)
            } else if env.endpoints.url(.nowfrog) != nil {
                Button("Sign in to restore from a backup") { showLogin = true }
                    .font(.subheadline)
            }
            Button("Later") { env.profile.onboardingPostponed = true }
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func checkLogin() async {
        loggedIn = await env.isLoggedIn(.nowfrog)
    }

    private func restore() {
        restoring = true
        restoreMessage = nil
        Task {
            do {
                // On success the profile model reloads and this screen closes by itself.
                if try await env.restoreProfileFromBackup() == false {
                    restoreMessage = "Your backup has no profile yet. Set it up now: it will be backed up from here on."
                }
            } catch {
                restoreMessage = AppEnvironment.describe(error)
            }
            restoring = false
        }
    }

    // MARK: Birth

    private var birthStep: some View {
        StepScaffold(title: "When were you born?", subtitle: "As precisely as you know it.", back: { go(.welcome) }) {
            DatePicker("Birth date", selection: $day, in: ...Date.now, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .padding(10)
                .background(Color(.secondarySystemBackground).opacity(0.7), in: .rect(cornerRadius: 26, style: .continuous))
            Toggle("I know the exact time", isOn: $timeKnown.animation(reduceMotion ? nil : .smooth))
                .font(.headline)
                .padding(.horizontal, 4)
            if timeKnown {
                DatePicker("Birth time", selection: $time, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
            } else {
                Text("Without a time, 12:00 is used.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        } footer: {
            Button { go(.sex) } label: { WideLabel(title: "Continue") }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
        }
    }

    // MARK: Sex

    private var sexStep: some View {
        StepScaffold(title: "Your sex",
                     subtitle: "Only used to pick the average life expectancy the estimate starts from.",
                     back: { go(.birth) }) {
            VStack(spacing: 12) {
                ForEach([Sex.female, Sex.male, Sex.unspecified], id: \.self) { option in
                    ChoiceRow(title: ProfileFormat.sex(option), detail: nil, selected: sex == option) {
                        sex = option
                        Task {
                            try? await Task.sleep(for: .milliseconds(220))
                            if step == .sex { go(.ask) }
                        }
                    }
                }
            }
        } footer: {
            Button { sex = nil; go(.ask) } label: { WideLabel(title: "Skip") }
                .buttonStyle(.glass)
                .controlSize(.large)
        }
    }

    // MARK: Ask

    private var askStep: some View {
        StepScaffold(title: "Estimate your life expectancy?",
                     subtitle: "Eight quick questions, about a minute. Each one can be skipped. Without them the Life Clock uses the Italian average.",
                     back: { go(.sex) }) {
            Image(systemName: "chart.bar.doc.horizontal")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(LifeClockPalette.gradient)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .accessibilityHidden(true)
        } footer: {
            Button { go(.questions) } label: { WideLabel(title: "Start the questions") }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
            Button { answers = nil; go(.done) } label: { WideLabel(title: "Skip") }
                .buttonStyle(.glass)
                .controlSize(.large)
        }
    }

    // MARK: Done

    private var doneStep: some View {
        let age = max(0, Date().timeIntervalSince(birth)) / LifeClock.secondsPerYear
        let estimate = LongevityEstimate.estimate(sex: sex, answers: answers, currentAge: age)
        let clock = LifeClock(birth: birth, calendar: calendar, expectedYears: estimate.years)
        return StepScaffold(title: "You're all set", back: { go(answers == nil ? .ask : .questions) }) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let a = clock.yearsAndDays(at: context.date)
                VStack(alignment: .leading, spacing: 6) {
                    Text("You have lived")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text("\(a.years) years · \(a.days) days")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                    Text(ProfileFormat.clock(a))
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .foregroundStyle(LifeClockPalette.gradient)
                }
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            }
            Text("That is \(clock.weeksLived(at: .now).formatted()) of about \(clock.expectedTotalWeeks.formatted()) weeks. Your Life Clock is on the Today tab.")
                .foregroundStyle(.secondary)
            if let saveError {
                Text(saveError).foregroundStyle(.red)
            }
        } footer: {
            Button(action: save) { WideLabel(title: "Start using nowfrog") }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
        }
    }

    private func save() {
        let now = Date()
        let profile = Profile(birth: birth, birthTimeKnown: timeKnown, timeZoneId: calendar.timeZone.identifier,
                              sex: sex, answers: answers, createdAt: now)
        do {
            // Saving makes `needsOnboarding` false, which closes this screen.
            try env.profile.save(profile)
        } catch {
            saveError = "Couldn't save your profile: \(error.localizedDescription)"
        }
    }
}
