import Foundation
import Observation
import CryptoKit

package struct PlanModel: Decodable, Equatable, Sendable {
    package let slug, display_name, visibility: String
}

@MainActor @Observable package final class PlanProvider: AIProvider {
    private let http: any Transport
    private let vault: any Vault
    private let audit: AuditGate?
    private var accounts = Accounts()
    private var pendingClient: String?
    package private(set) var sessionID = UUID()
    private(set) var agentProposalSession = UUID()
    package private(set) var restored = false
    package private(set) var busy = false
    package private(set) var models: [PlanModel] = []
    package private(set) var paused = false
    package private(set) var confirmed = false
    package private(set) var selectedModel: PlanModel?
    package private(set) var reasoningEffort: ModelReasoningEffort = .providerDefault
    package private(set) var showWelcome = false
    package private(set) var usage: Int?
    package let telemetry = ModelUsageTelemetry(provider: .chatGPTPlan)
    package var registrations: [Int] { Array(accounts.registrations.indices) }
    package var selected: Int? { accounts.selected }
    package var loggedIn: Bool { accounts.current?.login != nil }
    package var permitted: Bool { accounts.current?.login?.permitsPlan == true }
    package var remembered: Bool { accounts.current?.rememberConsent == true && permitted }
    package var audience: String? {
        guard let current = accounts.current, loggedIn else { return nil }
        let binding = current.client + "\u{0}" + current.subject
        return SHA256.hash(data: Data(binding.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    package var reviewedModelIdentity: String { selectedModel?.slug ?? "" }
    package var configurationRevision: UUID? { agentProposalSession }
    package var modelDescriptor: ModelProviderDescriptor? {
        guard let model = selectedModel else { return nil }
        return .init(id: .init(provider: "chatgpt-plan", model: model.slug), title: model.display_name,
                     mode: .cloud, ready: capabilities.ready, capabilities: [.text, .streaming, .structuredOutput],
                     toolInteraction: .reviewedProposal,
                     reasoningEfforts: ChatGPTPlanReasoning.supported(model.slug), reasoningEffort: reasoningEffort)
    }

    /// The selection belongs to this account/catalog/model only. No
    /// request, permission change, token refresh or persistence.
    package func setReasoningEffort(_ effort: ModelReasoningEffort) throws {
        guard !busy else { throw Failure.busy }
        guard let descriptor = modelDescriptor, descriptor.ready,
              descriptor.reasoningEfforts.contains(effort) else { throw Failure.unsupported }
        guard reasoningEffort != effort else { return }
        reasoningEffort = effort
        agentProposalSession = UUID()
    }
    package var capabilities: Capabilities {
        let problem: Failure?
        if !loggedIn { problem = .expired }
        else if !permitted { problem = .scope }
        else if !confirmed { problem = .budget }
        else if paused { problem = .quota }
        else if selectedModel == nil { problem = .unsupported }
        else { problem = nil }
        return .init(mode: .cloud, model: selectedModel?.display_name ?? "План ChatGPT", problem: problem)
    }

    package convenience init() { self.init(vault: Keychain(), http: HTTP()) }
    package convenience init(scopedService: String) { self.init(vault: Keychain(service: scopedService), http: HTTP()) }
    init(vault: any Vault, http: any Transport, audit: AuditGate? = nil) {
        self.vault = vault
        self.http = http
        self.audit = audit
    }

    package func restore() throws {
        guard !busy else { throw Failure.busy }
        if restored { return }
        if let saved = try vault.load() { accounts = saved }
        restored = true
    }

    private func persist(_ value: Accounts) throws {
        try vault.save(value)
        accounts = value
    }

    private func resetCatalog() {
        sessionID = UUID()
        agentProposalSession = UUID()
        models = []
        selectedModel = nil
        reasoningEffort = .providerDefault
        confirmed = false
        paused = false
        usage = nil
    }

    package func select(_ index: Int?) throws {
        guard !busy, restored else { throw Failure.busy }
        if let index, !registrations.contains(index) { throw Failure.identity }
        var copy = accounts
        copy.selected = index
        try persist(copy)
        pendingClient = nil
        resetCatalog()
    }

    package func choose(_ model: PlanModel) {
        if !busy, models.contains(model) {
            if selectedModel != model {
                agentProposalSession = UUID()
                reasoningEffort = .providerDefault
            }
            selectedModel = model
        }
    }

    package func remember(_ enabled: Bool) throws {
        guard !busy, let index = selected, !enabled || (confirmed && permitted) else { throw Failure.budget }
        var copy = accounts
        copy.registrations[index].rememberConsent = enabled
        copy.registrations[index].preferredModel = enabled ? selectedModel?.slug : nil
        try persist(copy)
    }

    package func resumeIfAllowed() async throws {
        try restore()
        guard remembered else { return }
        confirmed = true
        try await loadModels()
    }

    package func allowIncludedUsage(_ value: Bool) {
        guard !busy else { return }
        if !value { resetCatalog() }
        confirmed = value && permitted
    }

    package func dismissWelcome() { showWelcome = false }

    package func signIn(open: @escaping @MainActor (URL) -> Bool) async throws {
        try restore()
        busy = true
        defer { busy = false }
        try persist(accounts) // Persist the host before exposing it to the browser.
        let (attempt, grant) = try await Loopback().signIn(
            hostID: accounts.hostID, client: accounts.current?.client ?? pendingClient,
            consent: loggedIn && !permitted, open: open)
        try Task.checkCancellation()
        try await exchange(attempt, grant)
    }

    private struct TokenReply: Decodable {
        let id_token, access_token, refresh_token, scope, token_type: String?
        let expires_in: Double?
    }

    private func discovery() async throws -> SIWC.Discovery {
        let data = try await http.fetch(URLRequest(url: SIWC.discovery, timeoutInterval: 8)).checked()
        let info = try JSONDecoder().decode(SIWC.Discovery.self, from: data)
        try info.validate()
        return info
    }

    private func identity(_ token: String, client: String, nonce: String, refreshing: Bool = false) async throws -> String {
        let info = try await discovery()
        let keys = try await http.fetch(URLRequest(url: info.jwks_uri)).checked()
        let subject = try Identity.verify(token, keys: keys, client: client, nonce: nonce, refreshing: refreshing).sub
        if audit != nil {
            return SHA256.hash(data: Data((client + "\u{0}" + subject).utf8)).map { String(format: "%02x", $0) }.joined()
        }
        return subject
    }

    func exchange(_ attempt: SIWC.Attempt, _ grant: SIWC.Grant) async throws {
        let response = try await http.fetch(attempt.exchange(grant))
        if response.code == "invalid_grant" {
            pendingClient = grant.client
            throw Failure.expired
        }
        let raw = try JSONDecoder().decode(TokenReply.self, from: response.checked())
        guard let id = raw.id_token, let scope = raw.scope else { throw Failure.identity }
        let subject = try await identity(id, client: grant.client, nonce: attempt.nonce)
        let scopes = Set(scope.components(separatedBy: " "))
        guard scopes.contains("openid") else { throw Failure.identity }
        let login = Login(access: raw.access_token ?? "", refresh: raw.refresh_token ?? "",
                          idToken: id, nonce: attempt.nonce,
                          expires: Date().addingTimeInterval(raw.expires_in ?? 0), scopes: scopes)
        if login.permitsPlan {
            guard raw.token_type?.lowercased() == "bearer", !login.access.isEmpty, !login.refresh.isEmpty,
                  login.expires > Date(), scopes.contains("offline_access") else { throw Failure.scope }
        }
        try Task.checkCancellation()
        var copy = accounts
        let record = Registration(client: grant.client, subject: subject, login: login)
        if let i = copy.registrations.firstIndex(where: { $0.client == grant.client }) {
            guard copy.registrations[i].subject == subject, copy.selected == nil || copy.selected == i
            else { throw Failure.identity }
            copy.registrations[i] = record
            copy.selected = i
        } else {
            guard copy.current == nil else { throw Failure.identity }
            copy.selected = copy.registrations.count
            copy.registrations.append(record)
        }
        let first = login.permitsPlan && !copy.welcomed
        if first { copy.welcomed = true }
        try persist(copy)
        showWelcome = first
        pendingClient = nil
        resetCatalog()
    }

    private func clearLogin() throws {
        guard let index = accounts.selected, registrations.contains(index) else { throw Failure.expired }
        accounts.registrations[index].login = nil
        accounts.registrations[index].rememberConsent = nil
        accounts.registrations[index].preferredModel = nil
        resetCatalog()
        try vault.save(accounts)
    }

    // One operation per active session. Never replay a paid or interrupted inference request.
    private func access() async throws -> String {
        guard let entry = accounts.current, let old = entry.login, let index = accounts.selected
        else { throw Failure.expired }
        guard old.permitsPlan else { throw Failure.scope }
        guard confirmed else { throw Failure.budget }
        if old.expires.timeIntervalSinceNow > 60 { return old.access }
        let response = try await http.fetch(SIWC.post(SIWC.token, [
            "client_id": entry.client, "grant_type": "refresh_token",
            "refresh_token": old.refresh, "resource": SIWC.resource
        ]))
        if let code = response.code, ["invalid_grant", "invalid_refresh_token", "token_expired",
           "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"].contains(code) {
            try clearLogin()
            throw Failure.expired
        }
        let raw = try JSONDecoder().decode(TokenReply.self, from: response.checked())
        guard let access = raw.access_token, !access.isEmpty, let refresh = raw.refresh_token, !refresh.isEmpty,
              let seconds = raw.expires_in, seconds > 0, raw.token_type?.lowercased() == "bearer"
        else { throw Failure.expired }
        if let id = raw.id_token {
            guard try await identity(id, client: entry.client, nonce: old.nonce, refreshing: true) == entry.subject
            else { throw Failure.identity }
        }
        let scopes = raw.scope.map { Set($0.components(separatedBy: " ")) } ?? old.scopes
        let new = Login(access: access, refresh: refresh, idToken: raw.id_token ?? old.idToken,
                        nonce: old.nonce, expires: Date().addingTimeInterval(seconds), scopes: scopes)
        var copy = accounts
        copy.registrations[index].login = new
        if !new.permitsPlan { copy.registrations[index].rememberConsent = nil }
        try persist(copy)
        guard new.permitsPlan else { resetCatalog(); throw Failure.scope }
        return new.access
    }

    package func signOut() async throws -> Bool {
        guard !busy else { throw Failure.busy }
        guard let account = accounts.current, let login = account.login else { throw Failure.expired }
        busy = true
        defer { busy = false }
        var revoked = false
        for retry in 0...1 where !login.refresh.isEmpty && !Task.isCancelled {
            do {
                if retry > 0 { try await Task.sleep(for: .milliseconds(500)) }
                let url = try await discovery().revocation_endpoint
                let result = try await http.fetch(SIWC.post(url, [
                    "token": login.refresh, "token_type_hint": "refresh_token", "client_id": account.client
                ]))
                revoked = result.status == 200
                if result.status < 500 { break }
            } catch { if !(error is URLError) { break } }
        }
        try clearLogin()
        return revoked
    }

    private func request(_ path: String) async throws -> URLRequest {
        let token = try await access()
        try Task.checkCancellation()
        var req = URLRequest(url: URL(string: SIWC.resource + path)!)
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return req
    }

    package func loadModels() async throws {
        guard !busy else { throw Failure.busy }
        busy = true
        defer { busy = false }
        // A failed refresh must not leave the previous catalog eligible for inference.
        agentProposalSession = UUID()
        models = []
        selectedModel = nil
        reasoningEffort = .providerDefault
        struct Catalog: Decodable { let models: [PlanModel] }
        let raw: Data
        do {
            let req = try await request("/models")
            raw = try await http.fetch(req).checked()
        } catch {
            if Failure.safe(error) == .quota { paused = true }
            throw error
        }
        let visible = try JSONDecoder().decode(Catalog.self, from: raw).models.filter {
            $0.visibility == "list" && !$0.slug.isEmpty && !$0.display_name.isEmpty
        }
        models = visible
        selectedModel = visible.first(where: { $0.slug == accounts.current?.preferredModel }) ?? visible.first
        guard selectedModel != nil else { throw Failure.unsupported }
        paused = false
    }

    package func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
        try await generate(messages, instructions: Persona.instructions, effort: reasoningEffort, emit: emit)
    }

    func extract(_ source: String, emit: @escaping Emit) async throws {
        let prompt = CandidateReader.instructions
        try await generate([.init(role: .user, content: prompt), .init(role: .user, content: source)],
                           instructions: prompt, module: .memory, emit: emit)
    }

    package func proposeAction(_ request: ActionRequest) async throws -> String {
        guard request.kind != .clarify, ActionRequest.classify(request.source) == request else { throw Failure.denied }
        var result = ""
        var oversized = false
        try await generate([.init(role: .user, content: request.source)], instructions: request.instructions, module: .planning) { text in
            if result.utf8.count + text.utf8.count > 8192 { oversized = true }
            else if !oversized { result += text }
        }
        guard !oversized else { throw Failure.input }
        return result
    }

    /// Deliberate nonpersonal planning request through the already
    /// authorized ChatGPT registration. A plan is never an execution receipt.
    package func proposeAgentMission(_ goal: String, confirmedNonPersonal: Bool) async throws -> String {
        guard confirmedNonPersonal, let source = AgentMissionModelContract.remoteInput(goal) else { throw Failure.denied }
        let session = sessionID, model = selectedModel
        var output = ""
        var oversized = false
        try await generate([.init(role: .user, content: source)], instructions: AgentMissionModelContract.instructions, module: .planning) { text in
            if output.utf8.count + text.utf8.count > 8192 { oversized = true }
            else if !oversized { output += text }
        }
        try Task.checkCancellation()
        guard session == sessionID, model == selectedModel, confirmed else { throw Failure.cancelled }
        guard !oversized else { throw Failure.input }
        return output
    }

    // Internal transport hook for a single typed proposal; no conversation.
    func sendAgentProposal(payload: String, instructions: String, schema: [String: any Sendable],
                           valid: @escaping @MainActor () -> Bool,
                           authorizeDispatch: @escaping @MainActor () -> Bool) async throws -> String {
        var output = ""
        var oversized = false
        try await generate([.init(role: .user, content: payload)],
                           instructions: instructions, responseSchema: schema, module: .planning,
                           valid: valid, authorizeDispatch: authorizeDispatch) { text in
            if output.utf8.count + text.utf8.count > 2048 { oversized = true }
            else if !oversized { output += text }
        }
        try Task.checkCancellation()
        guard valid(), !oversized else { throw Failure.denied }
        return output
    }

    private func generate(_ messages: [Turn], instructions: String,
                          responseSchema: [String: any Sendable]? = nil,
                          module: ModelUsageModule = .chat,
                          effort: ModelReasoningEffort = .providerDefault,
                          valid: @escaping @MainActor () -> Bool = { true },
                          authorizeDispatch: @escaping @MainActor () -> Bool = { true },
                          emit: @escaping Emit) async throws {
        guard !busy else { throw Failure.busy }
        if let problem = capabilities.problem { throw problem }
        guard let model = selectedModel, ChatGPTPlanReasoning.supported(model.slug).contains(effort),
              effort == .providerDefault || (responseSchema == nil && module == .chat && effort == reasoningEffort)
        else { throw Failure.unsupported }
        busy = true
        usage = nil
        var ticket: UUID?, sample = ModelUsageSample(), status: ModelUsageCompletion = .failed
        defer { telemetry.finish(ticket, completion: status, sample: sample); busy = false }
        do {
            guard valid() else { throw Failure.denied }
            var req = try await request("/responses")
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            var fields: [String: Any] = [
                "model": model.slug, "store": false, "stream": true, "instructions": instructions,
                "input": messages.map { ["role": $0.role.rawValue, "content": $0.content] }
            ]
            if effort != .providerDefault {
                fields["reasoning"] = ["effort": effort.rawValue]
                fields["max_output_tokens"] = ChatGPTPlanReasoning.maxOutput
            }
            if let responseSchema {
                fields["text"] = ["format": ["type":"json_schema", "name":"main_proposal",
                                             "strict":true, "schema":responseSchema]]
                fields["max_output_tokens"] = 512
            }
            let body = try JSONSerialization.data(withJSONObject: fields)
            if responseSchema != nil, let authorization = req.value(forHTTPHeaderField: "Authorization") {
                let token = String(authorization.dropFirst("Bearer ".count))
                guard !token.isEmpty, !String(decoding: body, as: UTF8.self).contains(token) else { throw Failure.denied }
            }
            req.httpBody = body
            try Task.checkCancellation()
            guard valid(), authorizeDispatch() else { throw Failure.denied }
            try audit?.consume(body: body, audience: audience)
            ticket = telemetry.begin(module)
            try await http.lines(req) { line in
                guard line.hasPrefix("data:") else { return false }
                let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                let bytes = Data(data.utf8)
                guard let event = try? JSONDecoder().decode(Event.self, from: bytes) else {
                    throw Failure.interrupted
                }
                if ["response.completed", "response.incomplete", "response.failed", "error"].contains(event.type) {
                    sample = .chatGPTPlan(bytes)
                }
                switch event.type {
                case "response.refusal.delta" where responseSchema != nil:
                    throw Failure.denied
                case "response.output_text.delta", "response.refusal.delta":
                    if let text = event.delta { emit(text) }
                case "response.completed":
                    self.usage = event.response?.usage?.total_tokens
                    return true
                case "response.incomplete": throw Failure.interrupted
                case "response.failed", "error":
                    throw Failure.remote(0, event.response?.error?.code ?? event.error?.code ?? event.code)
                default: break
                }
                return false
            }
            status = .completed
        } catch {
            if Task.isCancelled || Failure.safe(error) == .cancelled { status = .cancelled }
            if Failure.safe(error) == .quota { paused = true }
            throw Failure.safe(error)
        }
    }

    private struct Event: Decodable {
        struct Problem: Decodable { let code: String? }
        struct Response: Decodable {
            struct Usage: Decodable { let total_tokens: Int? }
            let error: Problem?
            let usage: Usage?
        }
        let type: String
        let code, delta: String?
        let response: Response?
        let error: Problem?
    }
}
