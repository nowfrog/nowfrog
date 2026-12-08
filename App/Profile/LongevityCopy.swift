import SwiftUI
import NowfrogCore

/// One answer of a question card.
struct LongevityOption: Identifiable {
    let id: String
    let title: String
    let detail: String?
    let years: Double
}

/// The questionnaire's wording. The rules (years per answer) live in `LongevityEstimate`.
enum LongevityCopy {
    typealias A = LongevityAnswers

    static func title(_ q: LongevityQuestion) -> String {
        switch q {
        case .smoking: return "Smoking"
        case .activity: return "Activity"
        case .bmi: return "Height and weight"
        case .alcohol: return "Alcohol"
        case .sleep: return "Sleep"
        case .diet: return "Diet"
        case .family: return "Family"
        case .chronic: return "Health"
        }
    }

    static func prompt(_ q: LongevityQuestion) -> String {
        switch q {
        case .smoking: return "Do you smoke?"
        case .activity: return "How active are you?"
        case .bmi: return "How tall are you, and how much do you weigh?"
        case .alcohol: return "How much alcohol do you drink?"
        case .sleep: return "How long do you usually sleep?"
        case .diet: return "How would you describe your diet?"
        case .family: return "How long did your family live?"
        case .chronic: return "Have you been diagnosed with a chronic condition?"
        }
    }

    static func symbol(_ q: LongevityQuestion) -> String {
        switch q {
        case .smoking: return "smoke"
        case .activity: return "figure.run"
        case .bmi: return "scalemass"
        case .alcohol: return "wineglass"
        case .sleep: return "bed.double"
        case .diet: return "leaf"
        case .family: return "figure.2.and.child.holdinghands"
        case .chronic: return "stethoscope"
        }
    }

    /// Choices for every question but `.bmi`, which uses two wheels.
    static func options(_ q: LongevityQuestion) -> [LongevityOption] {
        typealias E = LongevityEstimate
        switch q {
        case .smoking:
            return [
                LongevityOption(id: A.Smoking.never.rawValue, title: "Never", detail: nil, years: E.years(for: A.Smoking.never)),
                LongevityOption(id: A.Smoking.former.rawValue, title: "I used to", detail: "Quit for good", years: E.years(for: A.Smoking.former)),
                LongevityOption(id: A.Smoking.light.rawValue, title: "A little", detail: "Fewer than 10 a day", years: E.years(for: A.Smoking.light)),
                LongevityOption(id: A.Smoking.heavy.rawValue, title: "A lot", detail: "10 or more a day", years: E.years(for: A.Smoking.heavy)),
            ]
        case .activity:
            return [
                LongevityOption(id: A.Activity.active.rawValue, title: "Active", detail: "150+ minutes a week of brisk walking, cycling, sport", years: E.years(for: A.Activity.active)),
                LongevityOption(id: A.Activity.some.rawValue, title: "Somewhat", detail: "Some movement, less than that", years: E.years(for: A.Activity.some)),
                LongevityOption(id: A.Activity.sedentary.rawValue, title: "Sedentary", detail: "Mostly sitting", years: E.years(for: A.Activity.sedentary)),
            ]
        case .bmi:
            return []
        case .alcohol:
            return [
                LongevityOption(id: A.Alcohol.noneOrLight.rawValue, title: "None or rarely", detail: "Up to a few drinks a week", years: E.years(for: A.Alcohol.noneOrLight)),
                LongevityOption(id: A.Alcohol.moderate.rawValue, title: "Moderate", detail: "About one or two drinks a day", years: E.years(for: A.Alcohol.moderate)),
                LongevityOption(id: A.Alcohol.heavy.rawValue, title: "Heavy", detail: "Three or more drinks a day", years: E.years(for: A.Alcohol.heavy)),
            ]
        case .sleep:
            return [
                LongevityOption(id: A.Sleep.underSix.rawValue, title: "Under 6 hours", detail: nil, years: E.years(for: A.Sleep.underSix)),
                LongevityOption(id: A.Sleep.six.rawValue, title: "About 6 hours", detail: nil, years: E.years(for: A.Sleep.six)),
                LongevityOption(id: A.Sleep.sevenToNine.rawValue, title: "7 to 9 hours", detail: nil, years: E.years(for: A.Sleep.sevenToNine)),
                LongevityOption(id: A.Sleep.overNine.rawValue, title: "More than 9 hours", detail: nil, years: E.years(for: A.Sleep.overNine)),
            ]
        case .diet:
            return [
                LongevityOption(id: A.Diet.mediterranean.rawValue, title: "Mediterranean", detail: "Mostly vegetables, legumes, fish, olive oil", years: E.years(for: A.Diet.mediterranean)),
                LongevityOption(id: A.Diet.average.rawValue, title: "Average", detail: "A bit of everything", years: E.years(for: A.Diet.average)),
                LongevityOption(id: A.Diet.poor.rawValue, title: "Not great", detail: "Lots of processed food, sugar, red meat", years: E.years(for: A.Diet.poor)),
            ]
        case .family:
            return [
                LongevityOption(id: A.Family.longLived.rawValue, title: "Long-lived", detail: "A parent or grandparent reached 90", years: E.years(for: A.Family.longLived)),
                LongevityOption(id: A.Family.unknown.rawValue, title: "Average or not sure", detail: nil, years: E.years(for: A.Family.unknown)),
                LongevityOption(id: A.Family.shortLived.rawValue, title: "Short-lived", detail: "Both parents died before 70", years: E.years(for: A.Family.shortLived)),
            ]
        case .chronic:
            return [
                LongevityOption(id: A.Chronic.no.rawValue, title: "No", detail: nil, years: E.years(for: A.Chronic.no)),
                LongevityOption(id: A.Chronic.yes.rawValue, title: "Yes", detail: "Heart disease, diabetes, COPD, cancer…", years: E.years(for: A.Chronic.yes)),
            ]
        }
    }

    static func selectedID(_ q: LongevityQuestion, in a: A) -> String? {
        switch q {
        case .smoking: return a.smoking?.rawValue
        case .activity: return a.activity?.rawValue
        case .bmi: return nil
        case .alcohol: return a.alcohol?.rawValue
        case .sleep: return a.sleep?.rawValue
        case .diet: return a.diet?.rawValue
        case .family: return a.family?.rawValue
        case .chronic: return a.chronic?.rawValue
        }
    }

    /// Sets (or, with nil, clears) the answer to `q`.
    static func apply(_ q: LongevityQuestion, id: String?, to a: inout A) {
        switch q {
        case .smoking: a.smoking = id.flatMap(A.Smoking.init(rawValue:))
        case .activity: a.activity = id.flatMap(A.Activity.init(rawValue:))
        case .bmi: if id == nil { a.heightCm = nil; a.weightKg = nil }
        case .alcohol: a.alcohol = id.flatMap(A.Alcohol.init(rawValue:))
        case .sleep: a.sleep = id.flatMap(A.Sleep.init(rawValue:))
        case .diet: a.diet = id.flatMap(A.Diet.init(rawValue:))
        case .family: a.family = id.flatMap(A.Family.init(rawValue:))
        case .chronic: a.chronic = id.flatMap(A.Chronic.init(rawValue:))
        }
    }

    /// Short label of the given answer, for the result chips ("Never smoked", "BMI 24.1").
    static func answerLabel(_ q: LongevityQuestion, in a: A) -> String {
        if q == .bmi {
            let bmi = LongevityEstimate.bmi(heightCm: a.heightCm, weightKg: a.weightKg) ?? 0
            return "BMI \(bmi.formatted(.number.precision(.fractionLength(1))))"
        }
        let id = selectedID(q, in: a)
        let option = options(q).first { $0.id == id }
        return "\(title(q)): \(option?.title.lowercased() ?? "–")"
    }

    static func base(_ sex: Sex?) -> String {
        let years = LongevityEstimate.baseExpectancy(sex).formatted(.number.precision(.fractionLength(1)))
        switch sex {
        case .male: return "Average for men in Italy: \(years) years"
        case .female: return "Average for women in Italy: \(years) years"
        case .unspecified, nil: return "Average in Italy: \(years) years"
        }
    }

    static let disclaimer = "An indicative estimate: the Italian average life expectancy at birth (ISTAT, 2024) nudged by a few lifestyle factors. It is not medical advice and cannot predict anyone's life."

    /// "+2.5", "−1.5", "0"
    static func signed(_ years: Double) -> String {
        if years == 0 { return "0" }
        let value = abs(years).formatted(.number.precision(.fractionLength(0...1)))
        return years > 0 ? "+\(value)" : "\u{2212}\(value)"
    }
}
