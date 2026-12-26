import Foundation
import MainDomain

/// A one-operation, literal command. No model selection, scheduling,
/// inferred deadlines or external actions. Explicit owner text is authority
/// for a new low-risk local task, not for updates or deletes.
package enum SimpleTaskCommand {
    package static func draft(_ source: String, now: Date = Date()) -> Draft? {
        let q = Conversation.clean(source)
        guard !source.contains("?"), !source.contains(where: \.isNewline), (8...240).contains(q.count), !q.contains(where: { "\n?;\"«»“”`".contains($0) }),
              Intent.capture(#"\b(?:если|может быть|возможно|наверное|попросил\w*|сказал\w*|не (?:надо|нужно|записывай|добавляй|создавай)|и (?:добавь|создай|запиши|удали|отправь|поставь)|сегодня|завтра|послезавтра)\b|\d{1,2}:\d{2}"#, q.normalized) == nil,
              let parts = Intent.capture(#"^(?:(?:так|ну|вот|давай|окей|слушай|мэйн|пожалуйста)[,!. ]+)*(?:/задача|(?:добавь|создай|запиши|поставь) (?:новую )?задачу)[: ,]+(.+)$"#, q),
              let title = parts.first, !title.isEmpty
        else { return nil }
        guard case .propose(let op) = Intent.parse("создай задачу " + title, in: [], now: now, deviceOnly: true),
              op.verb == .createTask, let d = op.data, d.booking == nil, d.due == nil, d.sensitivity == .device,
              (try? d.validate()) != nil else { return nil }
        return d
    }
}
