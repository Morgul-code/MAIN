import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

package enum GmailDraftIssue: Error, Equatable, LocalizedError, Sendable {
    case scope, authentication, expired, denied, invalidContent, invalidReply, wrongMailbox, conflict, unavailable, uncertain, storage, busy
    package var errorDescription: String? {
        switch self {
        case .scope: "Google не подтвердил точное отдельное разрешение gmail.compose. Черновики не подключены."
        case .authentication: "Google не подтвердил авторизацию черновиков."
        case .expired: "Доступ к черновикам истёк. Подключите его заново."
        case .denied: "Google отклонил операцию. Черновик не подтверждён."
        case .invalidContent: "Проверьте адреса, тему и текст. Допустим обычный текст и простые адреса без имён, по одному через запятую."
        case .invalidReply: "Не удалось однозначно проверить исходное письмо и заголовки ответа. Создайте новый черновик вручную."
        case .wrongMailbox: "Аккаунт черновиков отличается от выбранного почтового ящика. Операция не выполнена."
        case .conflict: "Ранее сохранённый черновик изменился или больше недоступен. Проверьте его в Gmail; перезапись остановлена."
        case .unavailable: "Не удалось связаться с Google до записи. Ничего не подтверждено."
        case .uncertain: "Google мог сохранить черновик, но подтверждение не получено. Проверьте папку «Черновики» в Gmail. Повторять автоматически нельзя."
        case .storage: "Не удалось использовать отдельную Связку ключей для черновиков."
        case .busy: "Дождитесь завершения операции с черновиком."
        }
    }
    package static func safe(_ error: Error) -> String {
        if error is CancellationError { return "Операция отменена до записи." }
        if let issue = error as? Self { return issue.errorDescription! }
        if let issue = error as? GmailIssue { return issue.errorDescription! }
        return Self.unavailable.errorDescription!
    }
}

/// Separate credential and explicit exact gmail.compose grant. Read-only
/// credentials cannot be adapted to this type. Account comes from getProfile.
package struct GmailComposeCredential: Codable, Equatable, Sendable {
    let version: Int
    let scope: String
    package let config: GmailDesktopConfig
    let refreshToken: String
    package let mailbox: String
    init(config: GmailDesktopConfig, refreshToken: String, mailbox: String) {
        version = 1; scope = GmailOAuthScope.compose.rawValue
        self.config = config; self.refreshToken = refreshToken; self.mailbox = mailbox
    }
    var isValid: Bool {
        version == 1 && scope == GmailOAuthScope.compose.rawValue && config.isValid &&
        GmailReader.validToken(refreshToken) && GmailDraftWire.address(mailbox) == mailbox
    }
}

package struct GmailReplyTarget: Equatable, Sendable {
    package let mailbox, recipient, subject: String
    let threadID, messageID: String
    let references: [String]

    static func make(mailbox: String, threadID: String, from: String?, replyTo: String?, subject: String?,
                     messageID: String?, references: String?) throws -> Self {
        guard GmailDraftWire.address(mailbox) == mailbox, GmailDraftWire.validID(threadID),
              let recipient = (replyTo ?? from).flatMap(GmailDraftWire.singleHeaderAddress),
              let original = subject, GmailDraftWire.validSubject(original), !original.contains("=?"),
              let messageID, GmailDraftWire.validMessageID(messageID) else { throw GmailDraftIssue.invalidReply }
        let previous = (references ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        guard previous.count <= 15, previous.allSatisfy(GmailDraftWire.validMessageID) else { throw GmailDraftIssue.invalidReply }
        var refs = previous.filter { $0 != messageID }; refs.append(messageID)
        let replySubject = original.range(of: #"(?i)^re:\s*"#, options: .regularExpression) == nil ? "Re: " + original : original
        guard GmailDraftWire.validSubject(replySubject) else { throw GmailDraftIssue.invalidReply }
        return .init(mailbox: mailbox, recipient: recipient, subject: replySubject,
                     threadID: threadID, messageID: messageID, references: refs)
    }
}

package struct GmailDraftContent: Equatable, Sendable {
    package let to, cc, bcc: [String]
    package let subject, body: String
    package let reply: GmailReplyTarget?

    package init(to: String, cc: String = "", bcc: String = "", subject: String, body: String,
                 reply: GmailReplyTarget? = nil) throws {
        self.to = try GmailDraftWire.addresses(to)
        self.cc = try GmailDraftWire.addresses(cc)
        self.bcc = try GmailDraftWire.addresses(bcc)
        let all = self.to + self.cc + self.bcc
        guard all.count <= 20, Set(all.map { $0.lowercased() }).count == all.count,
              GmailDraftWire.validSubject(subject), body.utf8.count <= 64_000,
              !body.unicodeScalars.contains(where: { GmailDraftWire.unsafeControl($0, allowBodyWhitespace: true) }),
              !all.isEmpty || !subject.isEmpty || !body.isEmpty else { throw GmailDraftIssue.invalidContent }
        if let reply {
            guard subject == reply.subject, self.to == [reply.recipient], self.cc.isEmpty, self.bcc.isEmpty else {
                throw GmailDraftIssue.invalidReply
            }
        }
        self.subject = subject
        self.body = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        self.reply = reply
    }
}

/// Wire-format and endpoint policy used by real transport and mock tests.
/// No send/delete route exists even though Google gmail.compose grants it.
enum GmailDraftWire {
    static func unsafeControl(_ scalar: UnicodeScalar, allowBodyWhitespace: Bool = false) -> Bool {
        if allowBodyWhitespace && [9,10,13].contains(scalar.value) { return false }
        return CharacterSet.controlCharacters.contains(scalar) || (0x202A...0x202E).contains(scalar.value) ||
            (0x2066...0x2069).contains(scalar.value) || [0x2028,0x2029].contains(scalar.value)
    }
    static func address(_ raw: String) -> String? {
        guard raw.utf8.count <= 254, raw.utf8.allSatisfy({ (33...126).contains($0) }),
              raw.range(of: #"^[A-Za-z0-9!#$%&'*+/=?^_`{|}~.-]{1,64}@[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$"#, options: .regularExpression) != nil,
              let local = raw.split(separator: "@", maxSplits: 1).first, !local.hasPrefix("."), !local.hasSuffix("."), !local.contains("..") else { return nil }
        return raw
    }
    static func addresses(_ raw: String) throws -> [String] {
        guard raw.utf8.count <= 6_000, !raw.unicodeScalars.contains(where: { unsafeControl($0) }) else { throw GmailDraftIssue.invalidContent }
        if raw.trimmingCharacters(in: .whitespaces).isEmpty { return [] }
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count <= 20, parts.allSatisfy({ address($0) != nil }) else { throw GmailDraftIssue.invalidContent }
        return parts
    }
    static func singleHeaderAddress(_ raw: String) -> String? {
        guard raw.utf8.count <= 1_000, !raw.unicodeScalars.contains(where: { unsafeControl($0) }) else { return nil }
        let q = raw.trimmingCharacters(in: .whitespaces)
        if let plain = address(q) { return plain }
        guard q.hasSuffix(">"), q.filter({ $0 == "<" }).count == 1, q.filter({ $0 == ">" }).count == 1,
              let left = q.lastIndex(of: "<") else { return nil }
        let prefix = q[..<left]
        // Multiple mailbox syntax must not produce an automatic recipient.
        guard !prefix.contains("@"), !prefix.contains(";"), !prefix.contains(":"), !prefix.contains(",") || prefix.hasPrefix("\"") && prefix.trimmingCharacters(in: .whitespaces).hasSuffix("\"") else { return nil }
        return address(String(q[q.index(after: left)..<q.index(before: q.endIndex)]))
    }
    static func validSubject(_ text: String) -> Bool {
        text.utf8.count <= 500 && !text.unicodeScalars.contains(where: { unsafeControl($0) })
    }
    static func validID(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 } && value.lowercased() != "send"
    }
    static func validMessageID(_ value: String) -> Bool {
        value.utf8.count <= 254 && value.range(of: #"^<[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9.-]+>$"#, options: .regularExpression) != nil
    }
    static func profile(_ bytes: Data) throws -> String {
        struct Profile: Decodable { let emailAddress: String }
        guard let row = try? JSONDecoder().decode(Profile.self, from: bytes), address(row.emailAddress) == row.emailAddress else { throw GmailDraftIssue.authentication }
        return row.emailAddress
    }
    static func url64(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func encodedSubject(_ subject: String) -> String {
        var chunks: [String] = [], bytes = Data()
        for scalar in subject.unicodeScalars {
            let part = Data(String(scalar).utf8)
            if bytes.count + part.count > 30 {
                chunks.append("=?UTF-8?B?" + bytes.base64EncodedString() + "?="); bytes.removeAll(keepingCapacity: true)
            }
            bytes.append(part)
        }
        if !bytes.isEmpty { chunks.append("=?UTF-8?B?" + bytes.base64EncodedString() + "?=") }
        return chunks.joined(separator: "\r\n ")
    }
    static func mime(_ content: GmailDraftContent, mailbox: String) throws -> Data {
        guard address(mailbox) == mailbox else { throw GmailDraftIssue.authentication }
        if let reply = content.reply, reply.mailbox.caseInsensitiveCompare(mailbox) != .orderedSame { throw GmailDraftIssue.wrongMailbox }
        var lines = ["From: " + mailbox]
        for (header, list) in [("To", content.to), ("Cc", content.cc), ("Bcc", content.bcc)] where !list.isEmpty {
            lines.append(header + ": " + list.joined(separator: ",\r\n "))
        }
        lines.append("Subject: " + encodedSubject(content.subject))
        if let reply = content.reply {
            lines.append("In-Reply-To: " + reply.messageID)
            lines.append("References: " + reply.references.joined(separator: "\r\n "))
        }
        lines += ["MIME-Version: 1.0", "Content-Type: text/plain; charset=UTF-8", "Content-Transfer-Encoding: base64"]
        let body = Data(content.body.replacingOccurrences(of: "\n", with: "\r\n").utf8)
            .base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n" + body + "\r\n").utf8)
    }
    static func permits(_ request: URLRequest, permission: GmailOAuthScope, maxBytes: Int) -> Bool {
        guard let url = request.url, url.scheme == "https", url.port == nil, url.user == nil,
              url.password == nil, url.fragment == nil, (1...1_000_000).contains(maxBytes) else { return false }
        if url == GmailAttempt.token { return request.httpMethod == "POST" && (request.httpBody?.count ?? 0) <= 25_000 }
        guard url.host == "gmail.googleapis.com" else { return false }
        let method = request.httpMethod, path = url.path
        if path == "/gmail/v1/users/me/profile" {
            return method == "GET" && request.httpBody == nil && url.query == "fields=emailAddress"
        }
        if permission == .readOnly {
            return method == "GET" && request.httpBody == nil && (path == "/gmail/v1/users/me/messages" || path.range(of: #"^/gmail/v1/users/me/messages/[a-zA-Z0-9_-]{1,128}$"#, options: .regularExpression) != nil)
        }
        if path == "/gmail/v1/users/me/drafts" {
            return method == "POST" && url.query == nil && validWriteBody(request)
        }
        let prefix = "/gmail/v1/users/me/drafts/"
        guard path.hasPrefix(prefix), validID(String(path.dropFirst(prefix.count))) else { return false }
        if method == "PUT" { return url.query == nil && validWriteBody(request) }
        if method == "GET" { return request.httpBody == nil && URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [.init(name: "fields", value: "id,message(id,threadId)")] }
        return false
    }
    static func validWriteBody(_ request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "Content-Type") == "application/json" &&
        (1...200_000).contains(request.httpBody?.count ?? 0)
    }
    static func request(path: String, token: String, method: String = "GET", query: [URLQueryItem] = [], body: Data? = nil) -> URLRequest {
        var url = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/" + path)!
        if !query.isEmpty { url.queryItems = query }
        var req = URLRequest(url: url.url!, timeoutInterval: 25)
        req.httpMethod = method; req.httpBody = body
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return req
    }
}

package struct GmailDraftReceipt: Equatable, Sendable {
    package let id, messageID, mailbox: String
    let threadID: String?
    fileprivate let replyThreadID: String?
    fileprivate let replyMessageID: String?
    fileprivate let session: UUID
}

package struct GmailDraftPreview: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let mailbox: String
    package let content: GmailDraftContent
    package let updating: Bool
    fileprivate let receipt: GmailDraftReceipt?
    fileprivate let session: UUID
    fileprivate let mime: Data
}

/// Only an opaque random operation ID is retained across crashes. Begin must
/// atomically fail if another write is pending, including another process.
@MainActor package protocol GmailDraftPendingLock: AnyObject {
    func pending() throws -> UUID?
    func begin(_ id: UUID) throws
    func clear(_ id: UUID) throws
}

/// Transport-injected tests only. Native production requires the durable lock.
@MainActor final class GmailDraftMemoryLock: GmailDraftPendingLock {
    private var value: UUID?
    func pending() throws -> UUID? { value }
    func begin(_ id: UUID) throws { guard value == nil else { throw GmailDraftIssue.uncertain }; value = id }
    func clear(_ id: UUID) throws { guard value == id else { throw GmailDraftIssue.uncertain }; value = nil }
}

@MainActor package final class GmailDraftWriter {
    private let http: any GmailTransport
    private let lock: any GmailDraftPendingLock
    init(http: any GmailTransport, lock: any GmailDraftPendingLock = GmailDraftMemoryLock()) { self.http = http; self.lock = lock }
    private struct Access {
        let token: String
        let expires: Date
        let credential: GmailComposeCredential
    }
    private struct Token: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Int
        let scope: String?
        let token_type: String
    }
    private struct DraftResponse: Decodable {
        struct Message: Decodable { let id: String; let threadId: String? }
        let id: String
        let message: Message
    }
    private var access: Access?
    private var session = UUID()
    private var pending: GmailDraftPreview?
    private var pendingCredential: GmailComposeCredential?
    private var lastReceipt: GmailDraftReceipt?
    private var busy = false
    package var uncertainty: Bool {
        do { return try lock.pending() != nil }
        catch { return true } // failure to read durable state is not permission to write
    }

    package func reset() { session = UUID(); access = nil; pending = nil; pendingCredential = nil; lastReceipt = nil }
    package func acknowledgeManualCheck() throws {
        guard !busy else { throw GmailDraftIssue.busy }
        if let marker = try lock.pending() { try lock.clear(marker) }
        lastReceipt = nil; pending = nil; pendingCredential = nil
    }
    package func cancelPreview() { pending = nil; pendingCredential = nil }

    private func checked(_ request: URLRequest, maxBytes: Int) async throws -> Data {
        try Task.checkCancellation()
        guard GmailDraftWire.permits(request, permission: .compose, maxBytes: maxBytes) else { throw GmailDraftIssue.denied }
        let reply: GmailReply
        do { reply = try await http.fetch(request, maxBytes: maxBytes) }
        catch is CancellationError { throw CancellationError() }
        catch { throw GmailDraftIssue.unavailable }
        try Task.checkCancellation()
        guard reply.body.count <= maxBytes else { throw GmailDraftIssue.unavailable }
        switch reply.status {
        case 200: return reply.body
        case 401: access = nil; throw GmailDraftIssue.expired
        case 403: access = nil; throw GmailDraftIssue.denied
        case 404: throw GmailDraftIssue.conflict
        case 400 where request.url == GmailAttempt.token:
            let code = (try? JSONSerialization.jsonObject(with: reply.body) as? [String: Any])?["error"] as? String
            if code == "invalid_grant" { access = nil; throw GmailDraftIssue.expired }
            throw GmailDraftIssue.authentication
        default: throw GmailDraftIssue.unavailable
        }
    }
    private func token(_ request: URLRequest, fresh: Bool) async throws -> Token {
        let bytes = try await checked(request, maxBytes: 65_536)
        guard let token = try? JSONDecoder().decode(Token.self, from: bytes), token.token_type.lowercased() == "bearer",
              GmailReader.validToken(token.access_token), (1...86400).contains(token.expires_in) else { throw GmailDraftIssue.authentication }
        let scopes = Set(token.scope?.split(separator: " ").map(String.init) ?? [])
        guard (!fresh && token.scope == nil) || scopes == [GmailOAuthScope.compose.rawValue] else { throw GmailDraftIssue.scope }
        if let refresh = token.refresh_token, !GmailReader.validToken(refresh) { throw GmailDraftIssue.authentication }
        return token
    }
    private func mailbox(_ token: String) async throws -> String {
        try GmailDraftWire.profile(await checked(GmailDraftWire.request(path: "profile", token: token, query: [.init(name: "fields", value: "emailAddress")]), maxBytes: 16_384))
    }
    func authorize(_ attempt: GmailAttempt, code: String) async throws -> GmailComposeCredential {
        guard !busy else { throw GmailDraftIssue.busy }
        guard attempt.permission == .compose, attempt.config.isValid, GmailReader.validToken(code) else { throw GmailDraftIssue.scope }
        reset(); busy = true
        let generation = session
        defer { busy = false }
        let issued = try await token(attempt.exchange(code), fresh: true)
        guard let refresh = issued.refresh_token else { throw GmailDraftIssue.authentication }
        let identity = try await mailbox(issued.access_token)
        guard generation == session else { throw CancellationError() }
        let credential = GmailComposeCredential(config: attempt.config, refreshToken: refresh, mailbox: identity)
        access = .init(token: issued.access_token, expires: Date().addingTimeInterval(Double(issued.expires_in)), credential: credential)
        return credential
    }
    private func authenticated(_ credential: GmailComposeCredential, generation: UUID,
                               update: (GmailComposeCredential) throws -> Void) async throws -> String {
        guard credential.isValid, generation == session else { throw GmailDraftIssue.authentication }
        if let access, access.credential == credential, access.expires.timeIntervalSinceNow > 30 { return access.token }
        access = nil
        let issued = try await token(GmailAttempt.refresh(config: credential.config, refreshToken: credential.refreshToken), fresh: false)
        let identity = try await mailbox(issued.access_token)
        guard identity.caseInsensitiveCompare(credential.mailbox) == .orderedSame else { throw GmailDraftIssue.wrongMailbox }
        guard generation == session else { throw CancellationError() }
        let current = issued.refresh_token.map { GmailComposeCredential(config: credential.config, refreshToken: $0, mailbox: credential.mailbox) } ?? credential
        if current != credential { try update(current) }
        access = .init(token: issued.access_token, expires: Date().addingTimeInterval(Double(issued.expires_in)), credential: current)
        return issued.access_token
    }

    package func prepare(_ content: GmailDraftContent, credential: GmailComposeCredential,
                         updating receipt: GmailDraftReceipt? = nil) throws -> GmailDraftPreview {
        guard !busy else { throw GmailDraftIssue.busy }
        guard !uncertainty else { throw GmailDraftIssue.uncertain }
        guard credential.isValid else { throw GmailDraftIssue.authentication }
        if let receipt {
            guard lastReceipt == receipt, receipt.session == session, receipt.mailbox == credential.mailbox,
                  receipt.replyThreadID == content.reply?.threadID, receipt.replyMessageID == content.reply?.messageID else { throw GmailDraftIssue.conflict }
        }
        let prepared = GmailDraftPreview(id: UUID(), mailbox: credential.mailbox, content: content,
            updating: receipt != nil, receipt: receipt, session: session, mime: try GmailDraftWire.mime(content, mailbox: credential.mailbox))
        pending = prepared; pendingCredential = credential
        return prepared
    }

    /// One single-use, exact preview. No automatic retry and no send method.
    /// A failed/ambiguous network result after POST/PUT is treated as unknown,
    /// preventing another write until the user checks Gmail manually.
    package func save(_ prepared: GmailDraftPreview, credential: GmailComposeCredential,
                      update: (GmailComposeCredential) throws -> Void) async throws -> GmailDraftReceipt {
        guard !busy else { throw GmailDraftIssue.busy }
        guard !uncertainty else { throw GmailDraftIssue.uncertain }
        guard credential.isValid, prepared.mailbox == credential.mailbox, prepared.session == session,
              prepared == pending, credential == pendingCredential else { throw GmailDraftIssue.denied }
        pending = nil; pendingCredential = nil; busy = true
        let generation = session
        defer { busy = false }
        let token = try await authenticated(credential, generation: generation, update: update)
        guard generation == session else { throw CancellationError() }
        let receipt = prepared.receipt
        if let receipt {
            guard receipt == lastReceipt, receipt.session == generation, GmailDraftWire.validID(receipt.id) else { throw GmailDraftIssue.conflict }
            let query = [URLQueryItem(name: "fields", value: "id,message(id,threadId)")]
            let bytes = try await checked(GmailDraftWire.request(path: "drafts/" + receipt.id, token: token, query: query), maxBytes: 65_536)
            guard let prior = try? JSONDecoder().decode(DraftResponse.self, from: bytes), prior.id == receipt.id,
                  prior.message.id == receipt.messageID, prior.message.threadId == receipt.threadID else { throw GmailDraftIssue.conflict }
        }
        try Task.checkCancellation()
        guard generation == session else { throw CancellationError() }
        var message: [String: String] = ["raw": GmailDraftWire.url64(prepared.mime)]
        if let thread = prepared.content.reply?.threadID { message["threadId"] = thread }
        var payload: [String: Any] = ["message": message]
        if let receipt { payload["id"] = receipt.id }
        let request = GmailDraftWire.request(path: receipt.map { "drafts/" + $0.id } ?? "drafts", token: token,
            method: receipt == nil ? "POST" : "PUT", body: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
        guard GmailDraftWire.permits(request, permission: .compose, maxBytes: 65_536) else { throw GmailDraftIssue.denied }
        // Crossing this boundary means failure or cancellation might have
        // occurred after Google accepted the write; never silently retry.
        let marker = UUID()
        try lock.begin(marker)
        let response: GmailReply
        do { response = try await http.fetch(request, maxBytes: 65_536) }
        catch { throw GmailDraftIssue.uncertain }
        // Even a rejection after dispatch is deliberately retained. The
        // owner must inspect Gmail and clear the opaque pending operation.
        if response.status == 401 { access = nil }
        guard response.status == 200, response.body.count <= 65_536, !Task.isCancelled, generation == session,
              let draft = try? JSONDecoder().decode(DraftResponse.self, from: response.body),
              GmailDraftWire.validID(draft.id), GmailDraftWire.validID(draft.message.id),
              draft.message.threadId.map(GmailDraftWire.validID) ?? true,
              receipt.map({ $0.id == draft.id }) ?? true,
              prepared.content.reply.map({ $0.threadID == draft.message.threadId }) ?? true else {
            throw GmailDraftIssue.uncertain
        }
        // A standalone draft can have its own Gmail thread ID; keep it in
        // the receipt for the subsequent freshness check, not as a reply.
        let result = GmailDraftReceipt(id: draft.id, messageID: draft.message.id, mailbox: prepared.mailbox,
            threadID: draft.message.threadId, replyThreadID: prepared.content.reply?.threadID,
            replyMessageID: prepared.content.reply?.messageID, session: generation)
        // The successful response was verified before clearing its marker.
        // If durable clearing fails, treat the operation as uncertain and
        // never allow an automatic replay.
        do { try lock.clear(marker) }
        catch { throw GmailDraftIssue.uncertain }
        lastReceipt = result
        return result
    }
}
