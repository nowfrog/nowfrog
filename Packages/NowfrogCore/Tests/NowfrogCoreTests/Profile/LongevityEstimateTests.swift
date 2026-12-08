import XCTest
@testable import NowfrogCore

final class LongevityEstimateTests: XCTestCase {
    typealias A = LongevityAnswers

    func testBaseBySex() {
        XCTAssertEqual(LongevityEstimate.baseExpectancy(.male), 81.4)
        XCTAssertEqual(LongevityEstimate.baseExpectancy(.female), 85.5)
        XCTAssertEqual(LongevityEstimate.baseExpectancy(.unspecified), 83.4)
        XCTAssertEqual(LongevityEstimate.baseExpectancy(nil), 83.4)
    }

    func testNoAnswersIsBase() {
        let e = LongevityEstimate.estimate(sex: .male, answers: nil, currentAge: 30)
        XCTAssertEqual(e.base, 81.4)
        XCTAssertEqual(e.years, 81.4)
        XCTAssertEqual(e.contributions, [])
        XCTAssertFalse(e.clamped)
        XCTAssertEqual(LongevityEstimate.estimate(sex: .female, answers: A(), currentAge: 30).years, 85.5)
    }

    func testSmoking() {
        XCTAssertEqual(LongevityEstimate.years(for: A.Smoking.never), 0)
        XCTAssertEqual(LongevityEstimate.years(for: A.Smoking.former), -1.5)
        XCTAssertEqual(LongevityEstimate.years(for: A.Smoking.light), -5)
        XCTAssertEqual(LongevityEstimate.years(for: A.Smoking.heavy), -9)
    }

    func testActivity() {
        XCTAssertEqual(LongevityEstimate.years(for: A.Activity.active), 2.5)
        XCTAssertEqual(LongevityEstimate.years(for: A.Activity.some), 0)
        XCTAssertEqual(LongevityEstimate.years(for: A.Activity.sedentary), -2.5)
    }

    func testBMIValue() throws {
        XCTAssertEqual(try XCTUnwrap(LongevityEstimate.bmi(heightCm: 180, weightKg: 81)), 25, accuracy: 0.0001)
        XCTAssertNil(LongevityEstimate.bmi(heightCm: nil, weightKg: 70))
        XCTAssertNil(LongevityEstimate.bmi(heightCm: 175, weightKg: nil))
        XCTAssertNil(LongevityEstimate.bmi(heightCm: 20, weightKg: 70), "implausible height")
        XCTAssertNil(LongevityEstimate.bmi(heightCm: 175, weightKg: 5), "implausible weight")
    }

    func testBMIBands() {
        XCTAssertEqual(LongevityEstimate.years(forBMI: 17.0), -1.5)
        XCTAssertEqual(LongevityEstimate.years(forBMI: 18.4999), -1.5)
        XCTAssertEqual(LongevityEstimate.years(forBMI: 18.5), 0)
        XCTAssertEqual(LongevityEstimate.years(forBMI: 24.99), 0)
        XCTAssertEqual(LongevityEstimate.years(forBMI: 25), -1)
        XCTAssertEqual(LongevityEstimate.years(forBMI: 29.99), -1)
        XCTAssertEqual(LongevityEstimate.years(forBMI: 30), -3)
        XCTAssertEqual(LongevityEstimate.years(forBMI: 34.99), -3)
        XCTAssertEqual(LongevityEstimate.years(forBMI: 35), -6)
        XCTAssertEqual(LongevityEstimate.years(forBMI: 48), -6)
    }

    func testAlcohol() {
        XCTAssertEqual(LongevityEstimate.years(for: A.Alcohol.noneOrLight), 0)
        XCTAssertEqual(LongevityEstimate.years(for: A.Alcohol.moderate), -1)
        XCTAssertEqual(LongevityEstimate.years(for: A.Alcohol.heavy), -4.5)
    }

    func testSleep() {
        XCTAssertEqual(LongevityEstimate.years(for: A.Sleep.sevenToNine), 0)
        XCTAssertEqual(LongevityEstimate.years(for: A.Sleep.six), -1)
        XCTAssertEqual(LongevityEstimate.years(for: A.Sleep.underSix), -2)
        XCTAssertEqual(LongevityEstimate.years(for: A.Sleep.overNine), -1)
    }

    func testDiet() {
        XCTAssertEqual(LongevityEstimate.years(for: A.Diet.mediterranean), 1.5)
        XCTAssertEqual(LongevityEstimate.years(for: A.Diet.average), 0)
        XCTAssertEqual(LongevityEstimate.years(for: A.Diet.poor), -2)
    }

    func testFamily() {
        XCTAssertEqual(LongevityEstimate.years(for: A.Family.longLived), 2)
        XCTAssertEqual(LongevityEstimate.years(for: A.Family.unknown), 0)
        XCTAssertEqual(LongevityEstimate.years(for: A.Family.shortLived), -2)
    }

    func testChronic() {
        XCTAssertEqual(LongevityEstimate.years(for: A.Chronic.no), 0)
        XCTAssertEqual(LongevityEstimate.years(for: A.Chronic.yes), -3)
    }

    func testSumAndContributionsInQuestionOrder() {
        let a = A(smoking: .former, activity: .active, heightCm: 180, weightKg: 81, alcohol: .moderate,
                  sleep: .six, diet: .mediterranean, family: .longLived, chronic: nil)
        let e = LongevityEstimate.estimate(sex: .male, answers: a, currentAge: 40)
        XCTAssertEqual(e.contributions.map(\.question), [.smoking, .activity, .bmi, .alcohol, .sleep, .diet, .family])
        XCTAssertEqual(e.contributions.map(\.years), [-1.5, 2.5, -1, -1, -1, 1.5, 2])
        // 81.4 - 1.5 + 2.5 - 1 - 1 - 1 + 1.5 + 2 = 82.9
        XCTAssertEqual(e.years, 82.9, accuracy: 1e-9)
        XCTAssertFalse(e.clamped)
    }

    func testZeroAnswersStillListedAsContributions() {
        let e = LongevityEstimate.estimate(sex: .female, answers: A(smoking: .never, chronic: .no), currentAge: 30)
        XCTAssertEqual(e.contributions, [LongevityContribution(question: .smoking, years: 0),
                                         LongevityContribution(question: .chronic, years: 0)])
        XCTAssertEqual(e.years, 85.5)
    }

    func testBMIQuestionNeedsBothValues() {
        let e = LongevityEstimate.estimate(sex: .male, answers: A(heightCm: 180), currentAge: 30)
        XCTAssertEqual(e.contributions, [])
    }

    func testRoundedToTenth() {
        // 83.4 - 9 - 2.5 - 6 (BMI 39) - 4.5 - 2 - 2 - 2 - 3 = 52.4, exactly, despite binary floating point
        let worst = A(smoking: .heavy, activity: .sedentary, heightCm: 160, weightKg: 100, alcohol: .heavy,
                      sleep: .underSix, diet: .poor, family: .shortLived, chronic: .yes)
        let e = LongevityEstimate.estimate(sex: .unspecified, answers: worst, currentAge: 20)
        XCTAssertEqual(e.years, 52.4)
        XCTAssertEqual(LongevityEstimate.estimate(sex: nil, answers: nil, currentAge: 20, base: 80.04).years, 80.0)
        XCTAssertEqual(LongevityEstimate.estimate(sex: nil, answers: nil, currentAge: 20, base: 80.06).years, 80.1)
    }

    func testClampToMinimumForty() {
        let worst = A(smoking: .heavy, activity: .sedentary, heightCm: 160, weightKg: 100, alcohol: .heavy,
                      sleep: .underSix, diet: .poor, family: .shortLived, chronic: .yes)
        // 81.4 - 9 - 2.5 - 6 - 4.5 - 2 - 2 - 2 - 3 = 50.4 → above 40, no clamp at age 20
        let e = LongevityEstimate.estimate(sex: .male, answers: worst, currentAge: 20)
        XCTAssertEqual(e.years, 50.4, accuracy: 1e-9)
        XCTAssertFalse(e.clamped)
        XCTAssertEqual(e.unclampedYears, 50.4, accuracy: 1e-9)
    }

    func testClampToCurrentAgePlusOne() {
        let worst = A(smoking: .heavy, activity: .sedentary, heightCm: 160, weightKg: 100, alcohol: .heavy,
                      sleep: .underSix, diet: .poor, family: .shortLived, chronic: .yes)
        let e = LongevityEstimate.estimate(sex: .male, answers: worst, currentAge: 62.25)
        XCTAssertEqual(e.years, 63.3, accuracy: 1e-9)
        XCTAssertTrue(e.clamped)
    }

    func testClampToFortyFloor() {
        let e = LongevityEstimate.estimate(sex: .male, answers: nil, currentAge: 20, base: 30)
        XCTAssertEqual(e.years, 40)
        XCTAssertTrue(e.clamped)
    }

    func testClampToMax110() {
        let e = LongevityEstimate.estimate(sex: .male, answers: nil, currentAge: 109.5)
        XCTAssertEqual(e.years, 110)
        XCTAssertTrue(e.clamped)
        let best = LongevityEstimate.estimate(sex: .female, answers: nil, currentAge: 30, base: 120)
        XCTAssertEqual(best.years, 110)
    }

    func testAnsweredCount() {
        XCTAssertEqual(A().answeredCount, 0)
        XCTAssertEqual(A(smoking: .never, heightCm: 170, weightKg: 60).answeredCount, 2)
        XCTAssertEqual(A(heightCm: 170).answeredCount, 0)
    }

    func testAnswersCodableRoundTrip() throws {
        let a = A(smoking: .light, activity: .some, heightCm: 172.5, weightKg: 70, alcohol: .noneOrLight,
                  sleep: .overNine, diet: .average, family: .unknown, chronic: .yes)
        let data = try JSONFileStore.makeEncoder().encode(a)
        XCTAssertEqual(try JSONFileStore.makeDecoder().decode(A.self, from: data), a)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains(#""smoking" : "light""#), text)
    }
}
