import Foundation

/// Explicitly opted-in, encrypted local work-pair navigation. No provider
/// tokens, local tool outputs, memory sources, attachments, or partial
/// answers are represented. Cloud sessions carry only a profile-bound proof
/// of the key originally used, not authentication or consent.
package struct WorkPairArchive: Codable, Equatable, Sendable {
    struct Row: Codable, Equatable, Sendable {
        let prompt: String
        let answer: String
        var bytes: Int { prompt.utf8.count + answer.utf8.count + 128 }
        var valid: Bool {
            !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                prompt.count <= 4000 && bytes <= 32_000 &&
                !Attachment.suspect(prompt) && !Attachment.suspect(answer) &&
                !ReceiptGuard.unsupported(answer)
        }
    }

    struct Session: Codable, Equatable, Sendable {
        let model: DualChatModel
        let id: UUID
        let draft: String
        let rows: [Row]
        let routerModelID: String?
        let routerProof: Data?
        init(model: DualChatModel, id: UUID, draft: String, rows: [Row],
             routerModelID: String? = nil, routerProof: Data? = nil) {
            self.model = model; self.id = id; self.draft = draft; self.rows = rows
            self.routerModelID = routerModelID; self.routerProof = routerProof
        }
        var bytes: Int { 512 + draft.utf8.count + rows.reduce(0) { $0 + $1.bytes } }
        var valid: Bool {
            (model == .openRouter
                ? routerModelID.map(Self.validRouterID) == true && routerProof?.count == 32
                : routerModelID == nil && routerProof == nil) &&
                draft.count <= 4000 && !Attachment.suspect(draft) &&
                rows.count <= WorkPairArchive.turnLimit && rows.allSatisfy(\.valid) &&
                bytes <= WorkPairArchive.sessionBytes && (!draft.isEmpty || !rows.isEmpty)
        }
        static func validRouterID(_ id: String) -> Bool {
            (1...250).contains(id.utf8.count) && id.contains("/") &&
                (id == "openrouter/free" || id.hasSuffix(":free")) &&
                id.utf8.allSatisfy {
                    (65...90).contains($0) || (97...122).contains($0) ||
                    (48...57).contains($0) || [45, 46, 47, 58, 95].contains($0)
                }
        }
    }

    struct Lane: Codable, Equatable, Sendable {
        let selected: DualChatModel
        let sessions: [Session]
        var valid: Bool {
            sessions.count <= DualChatModel.allCases.count &&
                Set(sessions.map(\.model)).count == sessions.count &&
                sessions.allSatisfy(\.valid)
        }
    }

    static let turnLimit = 20
    static let sessionBytes = 96_000
    static let archiveBytes = 1_000_000
    static let lifetime: TimeInterval = 30 * 86400
    let format = 2
    let saved: Date
    let left: Lane
    let right: Lane
    let cloudBinding: Data?

    private enum CodingKeys: String, CodingKey { case format, saved, left, right, cloudBinding }

    init(saved: Date, left: Lane, right: Lane, cloudBinding: Data?) {
        self.saved = saved; self.left = left; self.right = right; self.cloudBinding = cloudBinding
    }

    package init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .format)
        guard version == 1 || version == 2 else { throw Failure.storage }
        saved = try c.decode(Date.self, forKey: .saved)
        left = try c.decode(Lane.self, forKey: .left)
        right = try c.decode(Lane.self, forKey: .right)
        cloudBinding = try c.decodeIfPresent(Data.self, forKey: .cloudBinding)
        guard valid, version == 2 || !(left.sessions + right.sessions).contains(where: { $0.model == .openRouter }) else { throw Failure.storage }
    }

    package var expires: Date { saved.addingTimeInterval(Self.lifetime) }
    var cloudCount: Int { (left.sessions + right.sessions).filter { $0.model.isCloud }.count }
    var geminiCount: Int { (left.sessions + right.sessions).filter { $0.model.isGemini }.count }
    var sessionCount: Int { left.sessions.count + right.sessions.count }
    var valid: Bool {
        let all = left.sessions + right.sessions
        return (0...7258118400).contains(saved.timeIntervalSince1970) &&
            left.valid && right.valid && Set(all.map(\.id)).count == all.count &&
            all.reduce(1024, { $0 + $1.bytes }) <= Self.archiveBytes &&
            (geminiCount == 0 ? cloudBinding == nil : cloudBinding?.count == 32)
    }

    func sameContent(as rhs: Self) -> Bool {
        left == rhs.left && right == rhs.right && cloudBinding == rhs.cloudBinding
    }
}

/// A proof returned by the owning encrypted Workspace for the very key it
/// validated. The UI can hand it to the pair, but cannot supply an unrelated
/// key/proof combination; fields and initializer are module-internal.
package struct WorkPairGeminiAuthorization: Sendable {
    let profile: UUID
    let key: String
    let proof: Data
}

/// Returned only by the owning encrypted Workspace. A lane-scoped proof
/// cannot be supplied by an unrelated UI as an arbitrary provider audience.
package struct WorkPairOpenRouterAuthorization: Sendable {
    let profile: UUID
    let lane: String
    let key: String
    let proof: Data
}

package struct WorkPairCheckpoint: Sendable {
    package let archive: WorkPairArchive
    /// Unsupported, partial, excessive, or sensitive turns/drafts deliberately
    /// remain in the active RAM dialogue instead of being persisted/replayed.
    package let omitted: Int
}

@MainActor extension Dialogue {
    /// Only a plain workbench session, not a general Workspace archive.
    /// No source/receipt/context capability can be serialized through this API.
    func workPairSession(model: DualChatModel, credential: String?, routerModelID: String? = nil,
                         routerProof: Data? = nil) -> (WorkPairArchive.Session?, Int) {
        func safe(_ value: String) -> Bool {
            !Attachment.suspect(value) && (credential.map { !$0.isEmpty && !value.contains($0) } ?? true)
        }
        var omitted = 0
        var restoredDraft = draft
        // A stopped/interrupted last question remains a draft; no partial
        // answer is ever treated as a completed pair or automatically replayed.
        if restoredDraft.isEmpty, let current = exchanges.last, current.state != .complete,
           !current.localOperation, current.contextCount == 0, current.attachments.isEmpty,
           current.sources.isEmpty, current.receipt == nil, !current.withheld,
           current.registration == registration, current.session == session {
            restoredDraft = current.prompt
        }
        if restoredDraft.count > 4000 || restoredDraft.utf8.count + 512 > WorkPairArchive.sessionBytes ||
           !attachments.isEmpty || !safe(restoredDraft) {
            if !restoredDraft.isEmpty || !attachments.isEmpty { omitted += 1 }
            restoredDraft = ""
        }
        var used = 512 + restoredDraft.utf8.count
        var rows: [WorkPairArchive.Row] = []
        for item in exchanges.reversed() {
            let row = WorkPairArchive.Row(prompt: item.prompt, answer: item.answer)
            guard item.state == .complete, !item.localOperation, !item.archivedLocalOnly,
                  item.contextCount == 0, item.sources.isEmpty, item.searchCoverage == nil, !item.withheld,
                  item.receipt == nil, item.attachments.isEmpty,
                  item.registration == registration, item.session == session,
                  (model != .openRouter || item.modelLabel == routerModelID),
                  row.valid, safe(row.prompt), safe(row.answer),
                  rows.count < WorkPairArchive.turnLimit, row.bytes <= WorkPairArchive.sessionBytes - used else {
                omitted += 1
                continue
            }
            rows.append(row); used += row.bytes
        }
        rows.reverse()
        let result = WorkPairArchive.Session(model: model, id: conversationID, draft: restoredDraft, rows: rows,
                                             routerModelID: routerModelID, routerProof: routerProof)
        return (result.valid ? result : nil, omitted)
    }

}
