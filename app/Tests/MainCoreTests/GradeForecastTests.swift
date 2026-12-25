import Foundation
import MainDomain
import Testing

struct GradeForecastTests {
    private func sample(_ rule: GradeRounding = .whole) -> Course {
        var c = Course()
        c.parts = [GradePart("Тест", "7", "40"), GradePart("Экзамен", "", "60")]
        c.rounding = rule
        c.threshold = "8"
        return c
    }

    @Test func boundsAndExactRoundedRequirement() {
        var c = sample()
        let forecast = c.forecast()
        #expect(forecast.state == .reachable && forecast.lower == 3 && forecast.upper == 9)
        #expect(forecast.requiredCommonScore == Decimal(string: "7.84"))
        c.parts[1].score = "7.84"
        #expect(c.result.grade == 8)
        c.parts[1].score = "7.83"
        #expect(c.result.grade == 7)
        c = sample(.down)
        #expect(c.forecast().requiredCommonScore == Decimal(string: "8.67"))
        c = sample(.tenths)
        #expect(c.forecast().requiredCommonScore == Decimal(string: "8.59"))
    }

    @Test func hypotheticalScoresAndTargetsDoNotChangeCourse() {
        var c = sample()
        c.parts = [GradePart("Тест", "7", "40"), GradePart("Первый экзамен", "", "30"), GradePart("Второй экзамен", "", "30")]
        let original = c
        let id = c.parts[1].id
        let scenario = c.forecast(target: "9", assumptions: [id:"10"])
        #expect(scenario.state == .reachable && scenario.unresolvedCount == 1 && scenario.assumedCount == 1)
        #expect(scenario.requiredCommonScore == 9)
        let complete = c.forecast(target: "9", assumptions: [id:"10", c.parts[2].id:"9"])
        #expect(complete.state == .completed && complete.meetsTarget == true && complete.lower == 9)
        #expect(c == original && c.result.grade == nil)
        #expect(c.forecast(assumptions: [c.parts[0].id:"10"]).state == .incomplete)
        #expect(c.forecast(assumptions: [UUID():"8"]).state == .incomplete)
        #expect(c.forecast(assumptions: [id:"11"]).state == .incomplete)
    }

    @Test func incompleteFormulaNeverGuessesAndImpossibleIsExplicit() {
        var c = sample()
        #expect(c.forecast(target: "10").state == .impossible)
        #expect(c.forecast(target: "2").state == .guaranteed)
        #expect(c.forecast(target: "-1").state == .incomplete)
        c.threshold = ""
        #expect(c.forecast().state == .needsTarget && c.forecast().lower == 3)
        c.rounding = nil
        #expect(c.forecast().lower == nil)
        c.rounding = .whole
        c.parts[1].percent = "50"
        #expect(c.forecast().state == .incomplete)
        c.parts[1].percent = ""
        #expect(c.forecast().state == .incomplete)
    }

    @Test func fractionalTargetsAndHundredPointScale() {
        var c = Course()
        c.scale = 100
        c.rounding = .hundredths
        c.parts = [GradePart("Работа", "65.25", "12.5"), GradePart("Экзамен", "", "87.5")]
        let f = c.forecast(target: "80.05")
        #expect(f.state == .reachable && f.requiredCommonScore != nil)
        guard let required = f.requiredCommonScore else { return }
        c.parts[1].score = String(describing: required)
        c.threshold = "80.05"
        #expect(c.result.risk == false)
        c.parts[1].score = String(describing: required - Decimal(1)/100)
        #expect(c.result.risk == true)
        c.scale = 5
        #expect(c.forecast().state == .incomplete)
    }

    @Test func twoMissingComponentsCommonScoreMatchesIndependentIntegerOracle() {
        // Scores and weights are in hundredths. Weighted score has six
        // decimal places. Compute half-up/floor in integer arithmetic.
        for rule in GradeRounding.allCases {
            for weight in [1, 21, 40, 67, 99] {
                for known in [0, 3, 7, 10] {
                    var c = sample(rule)
                    c.parts = [GradePart("Известный", String(known), String(weight)),
                               GradePart("Неизвестный A", "", String(describing: Decimal(100-weight)/2)),
                               GradePart("Неизвестный B", "", String(describing: Decimal(100-weight)/2))]
                    for goal in [1, 5, 8, 10] {
                        let found = c.forecast(target: String(goal))
                        let factor = rule == .tenths ? 100_000 : rule == .hundredths ? 10_000 : 1_000_000
                        func passes(_ cents: Int) -> Bool {
                            let raw = known * 100 * weight * 100 + cents * (100-weight) * 100
                            let rounded = (raw + (rule == .down ? 0 : factor/2)) / factor
                            return rounded >= goal * (1_000_000/factor)
                        }
                        let expected = (0...1000).first(where: passes)
                        #expect(found.requiredCommonScore == expected.map { Decimal($0)/100 })
                        #expect(found.state == (expected == nil ? .impossible : expected == 0 ? .guaranteed : .reachable))
                    }
                }
            }
        }
    }
}
