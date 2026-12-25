import Foundation

package enum GradeRounding: String, Codable, CaseIterable, Sendable {
    case whole = "До целого", tenths = "До десятых", hundredths = "До сотых", down = "Вниз до целого"
}
package struct GradePart: Codable, Equatable, Sendable, Identifiable {
    package let id: UUID
    package var title, score, percent: String
    package init(_ title: String, _ score: String = "", _ percent: String = "") {
        id = UUID()
        self.title = title
        self.score = score
        self.percent = percent
    }
}
package struct Course: Codable, Equatable, Sendable {
    package var parts: [GradePart] = []
    package var scale = 10
    package var threshold = ""
    package var rounding: GradeRounding?
    package var deadline: Date?
    package var preparation = ""
    package init() {}

    // Limit both decimal precision and magnitude before doing exact arithmetic.
    static func number(_ string: String) -> Decimal? {
        guard string.range(of: #"^\d{1,3}([.,]\d{1,2})?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: string.replacingOccurrences(of: ",", with: "."), locale: Locale(identifier: "en_US_POSIX"))
    }
    func validate() throws {
        guard [5, 10, 100].contains(scale), parts.count <= 30, preparation.count <= 300,
              Set(parts.map(\.id)).count == parts.count, Set(parts.map { $0.title.normalized }).count == parts.count,
              threshold.isEmpty || (Self.number(threshold).map { $0 <= Decimal(scale) } == true),
              deadline.map({ (0...7258118400).contains($0.timeIntervalSince1970) }) ?? true
        else { throw DomainError.invalid }
        var weights = Decimal(0)
        for part in parts {
            guard !part.title.normalized.isEmpty, part.title.count <= 80,
                  part.score.isEmpty || Self.number(part.score).map({ $0 <= Decimal(scale) }) == true,
                  part.percent.isEmpty || Self.number(part.percent).map({ $0 > 0 && $0 <= 100 }) == true
            else { throw DomainError.invalid }
            weights += Self.number(part.percent) ?? 0
        }
        guard weights <= 100 else { throw DomainError.invalid }
    }
    static func rounded(_ value: Decimal, using rule: GradeRounding) -> Decimal {
        var input = value, grade = Decimal(0)
        let digits = rule == .tenths ? 1 : rule == .hundredths ? 2 : 0
        NSDecimalRound(&grade, &input, digits, rule == .down ? .down : .plain)
        return grade
    }

    package struct Result: Sendable {
        package var grade: Decimal?
        package var risk: Bool?
        package var message: String
    }
    package var result: Result {
        guard (try? validate()) != nil else { return Result(message: "Проверьте баллы, шкалу, веса и названия компонентов.") }
        guard !parts.isEmpty else { return Result(message: "Какие компоненты, оценки и веса входят в формулу?") }
        var missing: [String] = []
        var sum = Decimal(0), total = Decimal(0)
        for part in parts {
            if part.percent.isEmpty { missing.append("вес «\(part.title)»") }
            if part.score.isEmpty { missing.append("балл «\(part.title)»") }
            if let weight = Self.number(part.percent) {
                total += weight
                if let score = Self.number(part.score) { sum += score * weight / 100 }
            }
        }
        if total != 100 && !parts.contains(where: { $0.percent.isEmpty }) { missing.append("сумму весов до 100 % (сейчас \(total) %)") }
        if rounding == nil { missing.append("правило округления") }
        if !missing.isEmpty {
            if threshold.isEmpty { missing.append("проходной порог") }
            return Result(message: "Для расчёта уточните " + missing.joined(separator: ", ") + ".")
        }
        guard let rounding else { return Result(message: "Уточните правило округления.") }
        let grade = Self.rounded(sum, using: rounding)
        let score = "Взвешенная сумма \(sum) → \(grade) из \(scale)."
        guard let minimum = Self.number(threshold) else {
            return Result(grade: grade, message: score + " Проходной порог неизвестен. Какой он?")
        }
        let risk = grade < minimum
        return Result(grade: grade, risk: risk, message: score + (risk ?
            " Риск · ниже порога \(minimum). Разберите слабый компонент до дедлайна." : " Порог \(minimum) достигнут."))
    }
    package var formula: String {
        parts.map { "\($0.title) · \($0.score.isEmpty ? "?" : $0.score) × \($0.percent.isEmpty ? "?" : $0.percent) %" }
            .joined(separator: "\n")
    }
    package var studyPlan: String {
        if !preparation.isEmpty { return preparation }
        let weak = parts.min { (Self.number($0.score) ?? -1) < (Self.number($1.score) ?? -1) }
        guard let weak else { return "Сверить программу и уточнить формулу оценки" }
        if weak.score.isEmpty { return "Узнать балл за «\(weak.title)» и запросить разбор" }
        return "Разобрать ошибки по «\(weak.title)», решить пробное задание и сверить результат"
    }
}
