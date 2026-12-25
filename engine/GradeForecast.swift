import Foundation

package struct GradeForecast: Equatable, Sendable {
    package enum State: Equatable, Sendable {
        case incomplete, needsTarget, guaranteed, reachable, impossible, completed
    }
    package var state: State
    package var lower: Decimal? = nil
    package var upper: Decimal? = nil
    package var target: Decimal? = nil
    package var requiredCommonScore: Decimal? = nil
    package var remainingWeight: Decimal? = nil
    package var unresolvedCount: Int = 0
    package var assumedCount: Int = 0
    package var meetsTarget: Bool? = nil
    package var message: String
}

package extension Course {
    /// Hypothetical values are temporary inputs only. They never fill the
    /// actual grade record. Common minimum assumes the same mark for all
    /// still unscored components, on the supported 0.01 score grid.
    func forecast(target override: String = "", assumptions: [UUID: String] = [:]) -> GradeForecast {
        guard (try? validate()) != nil else {
            return .init(state: .incomplete, message: "Проверьте шкалу, баллы, веса и названия компонентов.")
        }
        guard !parts.isEmpty else {
            return .init(state: .incomplete, message: "Добавьте компоненты формулы.")
        }
        let missingWeights = parts.filter { $0.percent.isEmpty }
        guard missingWeights.isEmpty else {
            return .init(state: .incomplete, message: "Уточните вес: " + missingWeights.map(\.title).joined(separator: ", ") + ".")
        }
        let sumWeights = parts.compactMap { Self.number($0.percent) }.reduce(Decimal(0), +)
        guard sumWeights == 100 else {
            return .init(state: .incomplete, message: "Сумма весов должна быть 100 %, сейчас \(sumWeights) %.")
        }
        guard let rounding else {
            return .init(state: .incomplete, message: "Уточните правило округления.")
        }
        let proposed = assumptions.filter { !$0.value.isEmpty }
        let unknownIDs = Set(parts.filter { $0.score.isEmpty }.map(\.id))
        guard proposed.keys.allSatisfy({ unknownIDs.contains($0) }),
              proposed.values.allSatisfy({ Self.number($0).map { $0 <= Decimal(scale) } == true }) else {
            return .init(state: .incomplete, message: "Варианты допустимы только для неизвестных баллов в пределах шкалы.")
        }
        let targetText = override.isEmpty ? threshold : override
        let target = Self.number(targetText)
        if !targetText.isEmpty {
            guard let target, target <= Decimal(scale) else {
                return .init(state: .incomplete, message: "Укажите цель в пределах шкалы 0–\(scale).")
            }
        }
        var subtotal = Decimal(0), remaining = Decimal(0), count = 0
        for part in parts {
            guard let weight = Self.number(part.percent) else { return .init(state: .incomplete, message: "Уточните вес.") }
            let value = part.score.isEmpty ? proposed[part.id] : part.score
            if let value, let score = Self.number(value) {
                subtotal += score * weight / 100
            } else {
                remaining += weight
                count += 1
            }
        }
        func grade(_ common: Decimal) -> Decimal {
            Self.rounded(subtotal + common * remaining / 100, using: rounding)
        }
        let lower = grade(0), upper = grade(Decimal(scale))
        var result = GradeForecast(state: .needsTarget, lower: lower, upper: upper, target: target,
                                   remainingWeight: remaining, unresolvedCount: count, assumedCount: proposed.count,
                                   message: "")
        let prefix = count == 0 ? (proposed.isEmpty ? "Итог по введённым баллам · \(lower)." : "Итог сценария · \(lower).") :
            "Возможный итог · \(lower)–\(upper). Неизвестный вес: \(remaining) %."
        guard let target else {
            result.message = prefix + " Для расчёта необходимого балла укажите цель."
            return result
        }
        if count == 0 {
            result.state = .completed
            result.meetsTarget = lower >= target
            result.message = prefix + (lower >= target ? " Цель достигнута в расчёте." : " Цель не достигнута в расчёте.")
        } else if lower >= target {
            result.state = .guaranteed
            result.requiredCommonScore = 0
            result.message = prefix + " Цель \(target) достигается при любом оставшемся балле в этой формуле."
        } else if upper < target {
            result.state = .impossible
            result.message = prefix + " Цель \(target) недостижима без изменения уже заданных баллов или формулы."
        } else {
            // Search the hundredths grid instead of rearranging rounded
            // inequalities; this handles half-up and floor boundaries alike.
            var lo = 0, hi = scale * 100
            while lo < hi {
                let mid = (lo + hi) / 2
                if grade(Decimal(mid) / 100) >= target { hi = mid }
                else { lo = mid + 1 }
            }
            let needed = Decimal(lo) / 100
            result.state = .reachable
            result.requiredCommonScore = needed
            result.message = prefix + " Для цели \(target) достаточно " +
                (count == 1 ? "\(needed) за оставшийся компонент." : "\(needed) за каждый из \(count) оставшихся компонентов, если получить одинаковые баллы.")
        }
        return result
    }
}
