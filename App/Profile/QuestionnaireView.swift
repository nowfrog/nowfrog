import SwiftUI
import NowfrogCore

/// The eight life-expectancy questions, one per screen, then the result. Every question can be skipped.
/// Used by the first-launch flow and by Settings › Profile › Redo the questionnaire.
struct QuestionnaireView: View {
    let sex: Sex?
    let birth: Date
    let onBack: () -> Void
    let onFinish: (LongevityAnswers?) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var answers: LongevityAnswers
    @State private var index = 0
    @State private var forward = true
    @State private var heightCm: Int
    @State private var weightKg: Int

    private let questions = LongevityQuestion.allCases

    init(sex: Sex?, birth: Date, initial: LongevityAnswers?,
         onBack: @escaping () -> Void, onFinish: @escaping (LongevityAnswers?) -> Void) {
        self.sex = sex
        self.birth = birth
        self.onBack = onBack
        self.onFinish = onFinish
        _answers = State(initialValue: initial ?? LongevityAnswers())
        _heightCm = State(initialValue: Int((initial?.heightCm ?? 175).rounded()))
        _weightKg = State(initialValue: Int((initial?.weightKg ?? 70).rounded()))
    }

    private var onResult: Bool { index >= questions.count }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                if onResult {
                    result
                        .transition(transition)
                } else {
                    card(questions[index])
                        .id(index)
                        .transition(transition)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var transition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                           removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity))
    }

    private func go(_ target: Int) {
        forward = target > index
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.4)) {
            index = target
        }
    }

    private func back() {
        if index == 0 { onBack() } else { go(index - 1) }
    }

    // MARK: Header

    private var header: some View {
        HStack {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .font(.headline)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .accessibilityLabel("Back")

            Spacer()
            if !onResult {
                ProgressDots(count: questions.count, current: index)
            }
            Spacer()

            Button {
                LongevityCopy.apply(questions[index], id: nil, to: &answers)
                go(index + 1)
            } label: {
                Text("Skip").font(.headline).padding(.horizontal, 6)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .opacity(onResult ? 0 : 1)
            .disabled(onResult)
            .accessibilityHidden(onResult)
        }
        .frame(height: 52)
        .padding(.horizontal, 20)
    }

    // MARK: Question card

    private func card(_ q: LongevityQuestion) -> some View {
        StepScaffold(title: LongevityCopy.prompt(q)) {
            Label(LongevityCopy.title(q), systemImage: LongevityCopy.symbol(q))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            if q == .bmi {
                bmiPickers
            } else {
                VStack(spacing: 12) {
                    ForEach(LongevityCopy.options(q)) { option in
                        ChoiceRow(title: option.title, detail: option.detail,
                                  selected: LongevityCopy.selectedID(q, in: answers) == option.id) {
                            choose(q, option.id)
                        }
                    }
                }
            }
        } footer: {
            if q == .bmi {
                Button {
                    answers.heightCm = Double(heightCm)
                    answers.weightKg = Double(weightKg)
                    go(index + 1)
                } label: {
                    WideLabel(title: "Continue")
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
            }
        }
    }

    private func choose(_ q: LongevityQuestion, _ id: String) {
        LongevityCopy.apply(q, id: id, to: &answers)
        let next = index + 1
        Task {
            // Let the tick show before moving on.
            try? await Task.sleep(for: .milliseconds(220))
            if index == next - 1 { go(next) }
        }
    }

    private var bmiPickers: some View {
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                Picker("Height", selection: $heightCm) {
                    ForEach(120...220, id: \.self) { Text("\($0) cm").tag($0) }
                }
                .pickerStyle(.wheel)
                .frame(maxWidth: .infinity)
                .clipped()
                Picker("Weight", selection: $weightKg) {
                    ForEach(35...200, id: \.self) { Text("\($0) kg").tag($0) }
                }
                .pickerStyle(.wheel)
                .frame(maxWidth: .infinity)
                .clipped()
            }
            .frame(height: 200)
            let bmi = LongevityEstimate.bmi(heightCm: Double(heightCm), weightKg: Double(weightKg)) ?? 0
            Text("BMI \(bmi.formatted(.number.precision(.fractionLength(1))))")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
        }
    }

    // MARK: Result

    private var estimate: LongevityEstimate {
        let age = max(0, Date().timeIntervalSince(birth)) / LifeClock.secondsPerYear
        return LongevityEstimate.estimate(sex: sex, answers: answers, currentAge: age)
    }

    private var result: some View {
        let e = estimate
        return StepScaffold(title: "Your estimate") {
            VStack(spacing: 4) {
                Text("about")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Text(ProfileFormat.years(e.years))
                    .font(.system(size: 80, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(LifeClockPalette.gradient)
                Text("years")
                    .font(.title2.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("About \(ProfileFormat.years(e.years)) years")

            Text(LongevityCopy.base(sex))
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if e.contributions.isEmpty {
                Text("No answers, so this is the national average.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ChipFlowLayout(spacing: 8) {
                    ForEach(e.contributions, id: \.question) { c in
                        ContributionChip(contribution: c, answers: answers)
                    }
                }
            }
            if e.clamped {
                Text("Kept between your current age plus one year and 110.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text(LongevityCopy.disclaimer)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(14)
                .background(Color.secondary.opacity(0.1), in: .rect(cornerRadius: 16, style: .continuous))
        } footer: {
            Button {
                onFinish(answers.answeredCount > 0 ? answers : nil)
            } label: {
                WideLabel(title: "Continue")
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
        }
    }
}
