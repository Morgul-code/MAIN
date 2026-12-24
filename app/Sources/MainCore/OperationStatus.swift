import Foundation
import MainDomain

/// Local, read-only journal lookup. A journal entry is not a new receipt and
/// does not prove that a later external action occurred. No provider, network
/// refresh, write or automatic retry is involved.
package enum OperationStatus {
    private static let referencePattern = #"(?<![a-f0-9])(?:[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}|[a-f0-9]{8})(?![a-f0-9-])"#

    package static func isQuery(_ input: String) -> Bool {
        let q = input.normalized
        if q.range(of: #"^(?:переведи|перефразируй|объясни фразу|напиши пример)\b"#, options: .regularExpression) != nil { return false }
        let explicit = q.range(of: #"\b(?:статус|результат|история)\s+(?:операц\w*|квитанц\w*|отправк\w*|сохранен\w*|запис\w*|письм\w*|действи\w*)\b|\b(?:что с|где|проверь|проверить|найди|покажи)\s+(?:операци\w*|квитанци\w*)\b|\b(?:выполнен\w*|сохранен\w*|отправлен\w*)\s+ли\s+(?:операци\w*|задач\w*|письм\w*)\b|\b(?:операци\w*|квитанци\w*)\s*(?:№|#)\s*[a-f0-9]{8}\b"#,
                       options: .regularExpression) != nil
        if explicit { return true }
        return q.contains("?") && q.range(of: #"\b(?:письм\w*|сообщени\w*|отклик\w*|задач\w*|запис\w*|событи\w*)\s+(?:уже\s+)?(?:отправлен\w*|сохранен\w*|создан\w*|удален\w*|перенесен\w*|выполнен\w*)\b"#, options: .regularExpression) != nil
    }

    private static func references(_ input: String) -> Set<String> {
        let q = input.normalized
        let regex = try! NSRegularExpression(pattern: referencePattern)
        return Set(regex.matches(in: q, range: NSRange(q.startIndex..., in: q)).compactMap {
            Range($0.range, in: q).map { String(q[$0]) }
        })
    }

    package static func reply(_ input: String, journal: [Audit], pending: Set<UUID>) -> String {
        let references = references(input)
        let guidance = "Укажи первые 8 знаков или полный номер операции из раздела «Журнал». Без номера конкретное действие не подтверждено."
        guard references.count == 1, let reference = references.first else { return guidance }
        let operations = Set(journal.map(\.operation)).union(pending)
        let matches = operations.filter { id in
            let full = id.uuidString.lowercased()
            return reference.count == 8 ? full.hasPrefix(reference) : full == reference
        }
        guard !matches.isEmpty else {
            return "В доступном локальном журнале номер не найден. Журнал ограничен 200 событиями; отсутствие записи не доказывает, что действие не выполнялось."
        }
        guard matches.count == 1, let operation = matches.first else {
            return "У нескольких операций совпадают первые знаки номера. Введи полный UUID, чтобы не перепутать действия."
        }
        let header = "Операция №\(operation.uuidString)\n"
        let events = journal.filter { $0.operation == operation }
        if pending.contains(operation) {
            let issue = events.sorted { $0.timestamp > $1.timestamp }.first
            if let issue, [.denied, .expired, .conflict].contains(issue.result) {
                return header + "Остаётся в очереди; последняя отметка: \(issue.result.rawValue). Исполнение не подтверждено."
            }
            return header + "Остаётся в очереди. Исполнение не подтверждено."
        }
        guard let latest = events.max(by: { $0.timestamp < $1.timestamp }) else {
            return header + "Подтверждения в доступном журнале нет."
        }
        // A pending marker is historical after a bound commit. Do not equate
        // recency with truth if restored/merged journal outcomes disagree.
        let terminal = events.filter { $0.result != .pending }
        let committed = terminal.contains { $0.result == .committed }
        if committed && terminal.contains(where: { $0.result != .committed }) {
            return header + "Записи журнала противоречат друг другу. Исполнение не подтверждено; нужна сверка."
        }
        if let confirmed = terminal.max(by: { $0.timestamp < $1.timestamp }) {
            let tied = terminal.filter { $0.timestamp == confirmed.timestamp }
            if tied.contains(where: { $0.result != confirmed.result }) {
                return header + "Записи журнала противоречат друг другу. Исполнение не подтверждено; нужна сверка."
            }
            return header + "По локальному журналу: \(confirmed.result.rawValue) · \(confirmed.verb.rawValue). Это историческая отметка, не новая проверка внешнего сервиса."
        }
        return header + "Последняя отметка: \(latest.result.rawValue). Подтверждения исполнения нет."
    }
}
