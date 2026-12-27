import Foundation

package enum EngineeringModelID: Equatable, Sendable {
    case synthetic
    case local(LocalProvider.Model)
    package var name: String {
        switch self {
        case .synthetic: "synthetic.numeric.v1"
        case .local(let model): model.rawValue
        }
    }
}

package struct EngineeringEdit: Codable, Equatable, Sendable {
    package let path: String
    package let digest: String
    package let before: String
    package let after: String
    package let reason: String

    package init(path: String, digest: String, before: String, after: String, reason: String) {
        self.path = path
        self.digest = digest
        self.before = before
        self.after = after
        self.reason = reason
    }
}

package struct EngineeringRequest: Encodable, Sendable {
    package let goal: String
    package let dialogue: [String]
    package let path: String
    package let digest: String
    package let source: String
    package let diagnostic: String
    package let line: Int
    package let examples: [EngineeringCase]
    package let previous: [String]

    package func edit(before: String, after: String, reason: String) -> EngineeringProposal {
        .edit(.init(path: path, digest: digest, before: before, after: after, reason: reason))
    }
}

package enum EngineeringProposal: Sendable {
    case edit(EngineeringEdit)
    case ask(String)
}

/// A model receives data and proposes one replacement or a question. It has
/// no command, checkpoint, project URL, permission or writer interface.
@MainActor package protocol EngineeringModelProvider {
    var id: EngineeringModelID { get }
    func propose(_ request: EngineeringRequest,
                 authorize: @escaping @MainActor () -> Bool) async throws -> EngineeringProposal
}

@MainActor package final class EngineeringLocalModel: EngineeringModelProvider {
    private let reviewer: EngineeringLocalReviewer
    private let model: LocalProvider.Model
    package var id: EngineeringModelID { .local(model) }

    package init(reviewer: EngineeringLocalReviewer, model: LocalProvider.Model) {
        self.reviewer = reviewer
        self.model = model
    }

    package func propose(_ request: EngineeringRequest,
                         authorize: @escaping @MainActor () -> Bool) async throws -> EngineeringProposal {
        let data = try JSONEncoder().encode(request)
        guard data.count <= 5600 else { throw EngineeringIssue.budgetDenied }
        let fields = try await reviewer.engineeringEdit(payload: data, model: model, authorize: authorize)
        if fields.before.isEmpty && fields.after.isEmpty { return .ask(fields.reason) }
        return request.edit(before: fields.before, after: fields.after, reason: fields.reason)
    }
}

/// Small enumerative program synthesizer. Derive a hypothesis from *all* the
/// observed cases for the failing symbol, including passing examples. There
/// is no repository identifier, hardcoded answer, predetermined edit or pass.
@MainActor package struct EngineeringSyntheticModel: EngineeringModelProvider {
    package init() {}
    package var id: EngineeringModelID { .synthetic }

    private struct Hypothesis {
        let expression: String
        let evaluate: (Int,Int) -> String?
    }

    package func propose(_ request: EngineeringRequest,
                         authorize: @escaping @MainActor () -> Bool) async throws -> EngineeringProposal {
        guard authorize() else { throw EngineeringIssue.denied }
        let lines = request.source.components(separatedBy: "\n")
        if request.diagnostic == "syntax", lines.indices.contains(request.line - 1) {
            let line = lines[request.line - 1]
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("def "), text.hasSuffix(")") {
                return request.edit(before: text, after: text + ":", reason: "В заголовке функции отсутствует двоеточие.")
            }
        }
        let hint = request.dialogue.last ?? request.goal
        let failure = request.examples.first(where: { !$0.passed })
        let requested = request.examples.first { (request.goal + " " + hint).contains($0.symbol) }
        guard let focus = failure ?? requested,
              let start = lines.firstIndex(where: { $0.hasPrefix("def \(focus.symbol)(") }),
              let close = lines[start].firstIndex(of: ")"), let open = lines[start].firstIndex(of: "("),
              open < close else { return .ask("Не удалось определить функцию. Уточните цель или выберите локальную модель.") }
        let parameters = lines[start][lines[start].index(after: open)..<close].split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let body = lines.dropFirst(start + 1).prefix { $0.first?.isWhitespace != false }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard (1...2).contains(parameters.count), body.count == 1, let original = body.first,
              original.trimmingCharacters(in: .whitespaces).hasPrefix("return ") else {
            return .ask("Синтетическая модель поддерживает одну формулу с одним или двумя аргументами.")
        }
        let samples = request.examples.filter { $0.symbol == focus.symbol && $0.target == request.path }
        let x = parameters[0], y = parameters.last!
        var candidates: [Hypothesis] = []
        func add(_ expression: String, _ evaluate: @escaping (Int, Int) -> String?) {
            candidates.append(.init(expression: expression, evaluate: evaluate))
        }
        func bool(_ result: Bool) -> String { result ? "True" : "False" }
        if parameters.count == 2 {
            add("\(x) + \(y)") { String($0 + $1) }
            add("\(x) - \(y)") { String($0 - $1) }
            add("\(y) - \(x)") { String($1 - $0) }
            add("\(x) * \(y)") { String($0 * $1) }
            add("\(x) // \(y)") { $1 == 0 ? nil : String(Int(floor(Double($0) / Double($1)))) }
            add("\(x) % \(y)") { $1 == 0 ? nil : String(($0 % $1 + $1) % $1) }
            add("max(\(x), \(y))") { String(max($0,$1)) }
            add("min(\(x), \(y))") { String(min($0,$1)) }
            add("\(x) < \(y)") { bool($0 < $1) }
            add("\(x) <= \(y)") { bool($0 <= $1) }
            add("\(x) > \(y)") { bool($0 > $1) }
            add("\(x) >= \(y)") { bool($0 >= $1) }
            add("\(x) == \(y)") { bool($0 == $1) }
        } else {
            add("abs(\(x))") { v,_ in String(abs(v)) }
            add("\(x) * \(x)") { v,_ in String(v*v) }
            add("-\(x)") { v,_ in String(-v) }
            add(x) { v,_ in String(v) }
            add("\(x) % 2 == 0") { v,_ in bool(v % 2 == 0) }
            add("\(x) % 2 != 0") { v,_ in bool(v % 2 != 0) }
            if let a = focus.inputs.first.flatMap(Int.init), let b = Int(focus.expected) {
                let delta = b - a
                add("\(x) \(delta >= 0 ? "+" : "-") \(abs(delta))") { v,_ in String(v + delta) }
                if a != 0, b % a == 0 {
                    let multiplier = b / a
                    add("\(x) * \(multiplier)") { v,_ in String(v * multiplier) }
                }
            }
        }
        let matching = candidates.filter { candidate in
            !request.previous.contains(candidate.expression) && samples.allSatisfy { sample in
                let values = sample.inputs.compactMap(Int.init)
                guard values.count == parameters.count, let first = values.first, let last = values.last,
                      values.allSatisfy({ (-1_000_000...1_000_000).contains($0) }) else { return false }
                return candidate.evaluate(first,last) == sample.expected
            }
        }
        let choices = matching.map(\.expression)
        let selected = matching.first { $0.expression == hint || hint.hasSuffix("return " + $0.expression) }
        guard let choice = selected ?? (failure != nil && matching.count == 1 ? matching.first : nil) else {
            if choices.isEmpty { return .ask("Подходящей формулы нет. Проверьте контракт функции \(focus.symbol).") }
            return .ask("Несколько формул проходят примеры. Укажите точную формулу для \(focus.symbol) из списка \(choices.joined(separator: " | ")).")
        }
        let before = String(lines[start]) + "\n" + original
        let after = String(lines[start]) + "\n" + original.prefix(while: \.isWhitespace) + "return " + choice.expression
        let reason = failure.map { "\(focus.symbol) вернула \($0.actual), ожидалось \(focus.expected)." }
            ?? "Для \(focus.symbol) выбрана формула из задания."
        return request.edit(before: before, after: String(after),
            reason: "\(reason) Формула \(choice.expression) согласуется с примерами (\(samples.count)).")
    }
}
