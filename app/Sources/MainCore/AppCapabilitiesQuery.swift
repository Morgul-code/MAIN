import Foundation
import MainDomain

/// Owner questions about MAIN itself are local capability queries, not
/// requests for the selected LLM to guess its tools or network access.
package enum AppCapabilitiesQuery: Equatable, Sendable {
    case application, tasks, files, models

    package static func match(_ source: String) -> Self? {
        let q = source.normalized.trimmingCharacters(in: CharacterSet(charactersIn: "?!., "))
        if ["/возможности","/инструменты","/tools","какие инструменты тебе доступны",
            "какие у тебя возможности","какие модели есть в main","какие модели доступны в main","/модели"].contains(q) {
            return q.contains("модели") ? .models : .application
        }
        let question = q.range(of: #"\b(?:можешь|можно ли|умеешь|умеете|умеет|научился|научилась|есть ли|имеешь|есть доступ|доступен|что ты можешь|какие|какая|какой|какое)\b"#, options: .regularExpression) != nil
        guard question, !q.hasPrefix("как "), !q.hasPrefix("почему "), !q.hasPrefix("объясни ") else { return nil }
        if q.range(of: #"\b(?:добавь|создай|перенеси|закрой|удали|отправь)\s+(?:задачу|письмо|файл|событие)\b"#, options: .regularExpression) != nil { return nil }
        // A capability question is not a request to expose task content.
        // Reserve exact local read questions before provider inference.
        if q.range(of: #"^(?:так |ну )?(?:ты )?(?:не )?(?:можешь|умеешь) (?:сам )?(?:посмотреть|просмотреть|проверить|прочитать|увидеть|показать|читать|видеть) (?:мои )?задачи(?: (?:внутри |в )?(?:main|мэйн[ае]?|майн[ае]?|мейн[ае]?|приложении main))?$"#, options: .regularExpression) != nil { return .tasks }
        if q.range(of: #"\b(?:изменять|редактировать|управлять|добавлять|создавать|менять|завершать|переносить)\s+(?:мои\s+)?задач\w*\b"#, options: .regularExpression) != nil { return .tasks }
        if q.range(of: #"\b(?:доступ\w*\s+(?:к\s+)?файл\w*|читать\s+файл\w*|изменять\s+файл\w*|работать\s+с\s+файл\w*)\b"#, options: .regularExpression) != nil { return .files }
        if q.range(of: #"\b(?:обращаться|взаимодействовать|работать|управлять)\s+(?:с\s+|к\s+)?(?:самим\s+)?(?:приложени\w*|main|мэйн\w*|баз\w*)\b"#, options: .regularExpression) != nil { return .application }
        if q.range(of: #"\b(?:модели|модель)\b"#, options: .regularExpression) != nil &&
            q.range(of: #"\b(?:в\s+main|в\s+мэйн\w*|подключен\w*|установлен\w*)\b"#, options: .regularExpression) != nil { return .models }
        return nil
    }
}
