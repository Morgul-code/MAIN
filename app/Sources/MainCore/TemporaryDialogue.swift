import Foundation

/// Volatile navigation buffer, never encoded or written to Workspace/Keychain.
/// Its identity binds a draft to exactly one active provider/model/account/session
/// and one in-process profile. Only plain exchanges are accepted.
package struct TemporaryDialogue: Identifiable, Sendable {
    struct Scope: Equatable, Sendable {
        let profile: UUID
        let provider: ObjectIdentifier
        let mode: Mode
        let model: String
        let registration: String?
        let session: UUID?
    }

    package let id: UUID
    package let expires: Date
    package let displayTitle: String
    package var hasDraft: Bool { !draft.isEmpty || !attachments.isEmpty }
    let scope: Scope
    let draft: String
    let attachments: [Attachment]
    let exchanges: [Exchange]
    let bytes: Int

    package func matches(_ raw: String) -> Bool {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Never expose draft contents in search or sidebar labels.
        return q.isEmpty || displayTitle.localizedCaseInsensitiveContains(q) ||
            exchanges.contains { $0.prompt.localizedCaseInsensitiveContains(q) || $0.answer.localizedCaseInsensitiveContains(q) }
    }

    static let lifetime: TimeInterval = 15 * 60
    static let countLimit = 8
    static let byteLimit = 24_000_000
    static let perChatBytes = 10_000_000
    static let exchangeLimit = 100

    static func size(_ files: [Attachment]) -> Int {
        files.reduce(0) { total, file in
            total + 256 + (file.image?.count ?? 0) + (file.preview?.count ?? 0) + (file.text?.utf8.count ?? 0)
        }
    }

    static func size(_ reply: Exchange) -> Int {
        256 + reply.prompt.utf8.count + reply.answer.utf8.count + size(reply.attachments)
            + (reply.modelLabel?.utf8.count ?? 0)
    }
}

package struct TemporaryParkResult: Sendable {
    /// A draft too large for the RAM buffer is not silently discarded.
    package let blocked: Bool
    package let omitted: Int
    package let evicted: Int
    package let retained: Bool
    package var notice: String? {
        if blocked { return "Чат не переключён: черновик нельзя безопасно перенести или он превышает лимит. Сохраните нужный текст перед переключением." }
        var notes: [String] = []
        if omitted > 0 { notes.append("Защищённые, неподтверждённые или превышающие лимит реплики (\(omitted)) не переносятся во временную историю.") }
        if evicted > 0 { notes.append("Удалено старых временных чатов по лимиту: \(evicted). Постоянный архив не изменён.") }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }
}
