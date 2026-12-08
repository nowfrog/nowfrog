import Foundation

/// Answers to the optional life-expectancy questionnaire. Every question may be skipped (nil).
public struct LongevityAnswers: Codable, Equatable, Sendable {
    public enum Smoking: String, Codable, CaseIterable, Sendable { case never, former, light, heavy }
    /// `active`: at least 150 minutes a week of moderate activity.
    public enum Activity: String, Codable, CaseIterable, Sendable { case active, some, sedentary }
    public enum Alcohol: String, Codable, CaseIterable, Sendable { case noneOrLight, moderate, heavy }
    public enum Sleep: String, Codable, CaseIterable, Sendable { case underSix, six, sevenToNine, overNine }
    public enum Diet: String, Codable, CaseIterable, Sendable { case mediterranean, average, poor }
    /// `longLived`: a parent or grandparent reached 90. `shortLived`: both parents died before 70.
    public enum Family: String, Codable, CaseIterable, Sendable { case longLived, unknown, shortLived }
    /// A diagnosed chronic condition (heart disease, diabetes, COPD, cancer…). `no` rather than `none`, which would clash with `Optional.none`.
    public enum Chronic: String, Codable, CaseIterable, Sendable { case no, yes }

    public var smoking: Smoking?
    public var activity: Activity?
    public var heightCm: Double?
    public var weightKg: Double?
    public var alcohol: Alcohol?
    public var sleep: Sleep?
    public var diet: Diet?
    public var family: Family?
    public var chronic: Chronic?

    public init(smoking: Smoking? = nil, activity: Activity? = nil, heightCm: Double? = nil, weightKg: Double? = nil,
                alcohol: Alcohol? = nil, sleep: Sleep? = nil, diet: Diet? = nil, family: Family? = nil, chronic: Chronic? = nil) {
        self.smoking = smoking
        self.activity = activity
        self.heightCm = heightCm
        self.weightKg = weightKg
        self.alcohol = alcohol
        self.sleep = sleep
        self.diet = diet
        self.family = family
        self.chronic = chronic
    }

    /// Questions answered (height and weight together count as the one BMI question, and only when plausible).
    public var answeredCount: Int {
        LongevityEstimate.contributions(self).count
    }
}

/// The eight questions, in the order they are asked.
public enum LongevityQuestion: String, CaseIterable, Sendable {
    case smoking, activity, bmi, alcohol, sleep, diet, family, chronic
}

public struct LongevityContribution: Equatable, Sendable {
    public let question: LongevityQuestion
    public let years: Double

    public init(question: LongevityQuestion, years: Double) {
        self.question = question
        self.years = years
    }
}

/// An **indicative** life-expectancy estimate: a national average nudged by a few well-known lifestyle factors.
/// It is not a medical or actuarial assessment; the adjustments are rounded, population-level effect sizes from
/// the public-health literature, applied additively (they are not independent in reality).
public struct LongevityEstimate: Equatable, Sendable {
    /// Life expectancy at birth before adjustments.
    public let base: Double
    /// One entry per answered question, in question order (including answers worth 0 years).
    public let contributions: [LongevityContribution]
    /// base + contributions, rounded to 0.1, before clamping.
    public let unclampedYears: Double
    /// The estimate: clamped to [max(current age + 1, 40), 110] and rounded to 0.1 year.
    public let years: Double
    public let clamped: Bool

    public static let minimumYears = 40.0
    public static let maximumYears = 110.0

    /// Life expectancy at birth in Italy, ISTAT "Indicatori demografici", 2024 (provisional estimates):
    /// men 81.4, women 85.5; the unspecified value is the average of the two (83.4, matching the overall figure).
    /// Used as an approximation of a person's remaining lifetime, which it is not exactly (period vs cohort tables).
    public static func baseExpectancy(_ sex: Sex?) -> Double {
        switch sex {
        case .male: return 81.4
        case .female: return 85.5
        case .unspecified, nil: return 83.4
        }
    }

    public static func estimate(sex: Sex?, answers: LongevityAnswers?, currentAge: Double, base: Double? = nil) -> LongevityEstimate {
        let start = base ?? baseExpectancy(sex)
        let parts = answers.map(contributions) ?? []
        let raw = round1(parts.reduce(start) { $0 + $1.years })
        let low = max(currentAge + 1, minimumYears)
        let value = round1(min(max(raw, low), maximumYears))
        return LongevityEstimate(base: start, contributions: parts, unclampedYears: raw, years: value, clamped: value != raw)
    }

    static func contributions(_ a: LongevityAnswers) -> [LongevityContribution] {
        var out: [LongevityContribution] = []
        func add(_ q: LongevityQuestion, _ y: Double?) {
            if let y { out.append(LongevityContribution(question: q, years: y)) }
        }
        add(.smoking, a.smoking.map(years(for:)))
        add(.activity, a.activity.map(years(for:)))
        add(.bmi, bmi(heightCm: a.heightCm, weightKg: a.weightKg).map(years(forBMI:)))
        add(.alcohol, a.alcohol.map(years(for:)))
        add(.sleep, a.sleep.map(years(for:)))
        add(.diet, a.diet.map(years(for:)))
        add(.family, a.family.map(years(for:)))
        add(.chronic, a.chronic.map(years(for:)))
        return out
    }

    static func round1(_ x: Double) -> Double { (x * 10).rounded() / 10 }

    // MARK: Rules (years added to the base)

    public static func years(for s: LongevityAnswers.Smoking) -> Double {
        switch s {
        case .never: return 0
        case .former: return -1.5
        case .light: return -5
        case .heavy: return -9
        }
    }

    public static func years(for a: LongevityAnswers.Activity) -> Double {
        switch a {
        case .active: return 2.5
        case .some: return 0
        case .sedentary: return -2.5
        }
    }

    /// kg / m², nil unless both values are given and plausible (height 100–250 cm, weight 25–350 kg).
    public static func bmi(heightCm: Double?, weightKg: Double?) -> Double? {
        guard let h = heightCm, let w = weightKg, (100...250).contains(h), (25...350).contains(w) else { return nil }
        let m = h / 100
        return w / (m * m)
    }

    public static func years(forBMI bmi: Double) -> Double {
        switch bmi {
        case ..<18.5: return -1.5
        case ..<25: return 0
        case ..<30: return -1
        case ..<35: return -3
        default: return -6
        }
    }

    public static func years(for a: LongevityAnswers.Alcohol) -> Double {
        switch a {
        case .noneOrLight: return 0
        case .moderate: return -1
        case .heavy: return -4.5
        }
    }

    public static func years(for s: LongevityAnswers.Sleep) -> Double {
        switch s {
        case .sevenToNine: return 0
        case .six: return -1
        case .underSix: return -2
        case .overNine: return -1
        }
    }

    public static func years(for d: LongevityAnswers.Diet) -> Double {
        switch d {
        case .mediterranean: return 1.5
        case .average: return 0
        case .poor: return -2
        }
    }

    public static func years(for f: LongevityAnswers.Family) -> Double {
        switch f {
        case .longLived: return 2
        case .unknown: return 0
        case .shortLived: return -2
        }
    }

    public static func years(for c: LongevityAnswers.Chronic) -> Double {
        switch c {
        case .no: return 0
        case .yes: return -3
        }
    }
}
