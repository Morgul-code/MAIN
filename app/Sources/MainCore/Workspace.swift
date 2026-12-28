import Foundation
import MainDomain
import Observation

package enum Delivery: String, Sendable {
    case saved = "Сохранено в локальной базе"
    case device = "Сохранено только на этом Mac"
    case queued = "В очереди на этом Mac. Исполнение не подтверждено"
}

// Only Workspace can mint a result, after local persistence or a bound receipt and pull.
package struct ActionReceipt: Equatable, Sendable {
    package let operation, target: UUID
    package let revision: Int
    package let verb: Verb
    package let delivery: Delivery
    fileprivate init(_ op: Mutation, _ whereSaved: Delivery) {
        operation = op.id
        target = op.target
        revision = op.expected + 1
        verb = op.verb
        delivery = whereSaved
    }
    package var label: String {
        delivery.rawValue + " · " + verb.rawValue + " · №" + operation.uuidString.prefix(8)
    }
}

package struct PendingWrite: Identifiable, Codable, Sendable {
    let proof: Approved
    package var issue: DomainError?
    package var id: UUID { proof.operation.id }
    package var operation: Mutation { proof.operation }
}

private struct Replica: Codable {
    var format = 1
    var canonical: Snapshot
    var personal: Snapshot
    var epoch: UUID?
    // Keep confirmed state separate while an optimistic write changes the visible copy.
    var baseline: Snapshot?
    var pending: [PendingWrite] = []
    var localEvents: [Audit] = []
    var grants = Grants()
    var lastSync: Date?
    var preferred = Mode.cloud.rawValue
    var autoConnect = false
    var history: [SavedDialogue]?
    // Explicit, device-encrypted work-pair navigation, independent of the
    // main dialogue archive. Old profiles default to volatile pair sessions.
    var workPairPersistence: Bool?
    var workPairArchive: WorkPairArchive?
    var localModel: String?
    var geminiModel: String?
    var openRouterModelPreference: OpenRouterModelPreference?
    var geminiLoadSavedKey: Bool?
    // Legacy 0.x preference retained for decoding older profiles, not used by the composer.
    var geminiPreviewEverySend: Bool?
    var autoArchiveChat: Bool?
    var autoCreateSimpleTasks: Bool?
    var autoRememberOrdinary: Bool?
    // nil = disconnected; [] = connected but no calendar selected. Encrypted per profile.
    var calendarSelection: [String]?
    // Device-specific encrypted automation configuration and committed slots.
    // Older replicas have no schedule; every preset defaults to disabled.
    var automationSchedule: LocalAutomationSchedule?
    var agentAutoLocalCreation: Bool?
    var agentUseLocalContext: Bool?
    // Project metadata and explicit text copies are device-local, sealed with this replica.
    var projectBoard: ProjectBoard?
    // Separate locally encrypted read cursors: a device-only/limited view
    // must not mark the ordinary connected profile's records as reviewed.
    var morningBriefingFull: MorningBriefing.Checkpoint?
    var morningBriefingDevice: MorningBriefing.Checkpoint?
    // Separate opt-in: ordinary agent task/goal context is NOT permission
    // to read personal fact cards. Older profiles default to disabled.
    var agentMemoryStanding: Bool?
    var agentServiceGrants: [AgentServiceStoredGrant]?
    var agentLoopProjectRead: Bool?
    var agentServiceAnalysisGrants: [AgentServiceStoredGrant]?
    var modelBudgetState: ModelBudgetState?
    var publicWebSearchLedger: PublicWebSearchLedger?
    // Opaque manual deadline subject -> locally created task. Persist with the task
    // in the same encrypted replica; retained for dedup even after journal clearing.
    var manualDeadlineTaskLinks: [UUID: UUID]?

    mutating func log(_ operation: Mutation, _ status: Outcome) {
        localEvents = [Audit(operation, status)] + localEvents.prefix(199)
    }
}

@Observable @MainActor package final class Workspace: ModelBudgetAuthority {
    private let keys: ProfileKeys
    private let cache: URL
    private let cipher: Cipher
    private let server: any ServerConnection
    @ObservationIgnored private var localObservationHost: LocalObservationHost?
    @ObservationIgnored private var localEngineeringHost: EngineeringDryRunHost?
    private var replica: Replica
    @ObservationIgnored private var persistedReplicaData: Data?
    // Invalidate dialogue review on any encrypted replica write without comparing transcript text.
    package private(set) var dialogueObservationEpoch = UUID()
    package var networked: Bool { server.networked }
    package var cursor: Int { replica.canonical.cursor }
    package private(set) var receivedRows = 0
    package private(set) var connected = false
    package private(set) var busy = false
    package private(set) var issue: DomainError?
    package private(set) var approval: Approval?
    private var agentReview: AgentBatchReview?
    private var agentExistingReview: AgentExistingReview?
    @ObservationIgnored private var publicWebSearchApproval: PublicWebSearchApproval?
    @ObservationIgnored private var publicWebSearchRunning = false
    package private(set) var receipt: ActionReceipt?
    private var replacing: UUID?
    package let search = MemorySearch()
    // Never persist a source navigation capability across workspace instances.
    private let sourceScope = UUID()
    // Volatile read permits; no query, card text or model context is stored
    // in the encrypted replica, server, journal, archives or backups.
    private var activeAgentMemoryRead: UUID?
    private var agentMemoryDispatched = false
    private var deniedAgentServices = Set<AgentServiceSource>()
    private var usedAgentMemoryPreviews: [UUID: Date] = [:]
    package var navigationIdentity: UUID { sourceScope }
    package private(set) var automationIssue: DomainError?
    package var usedSemanticSearch: Bool { search.usedVectors }
    package private(set) var generation = 0 {
        didSet { search.invalidate(usableRecords) }
    }

    package func hasIndexableEvidence(_ question: String, mode: Mode, audience: String?) -> Bool {
        guard !busy, approval == nil else { return false }
        return PersonalContext.allowed(question, records: usableRecords, mode: mode, audience: audience, now: Date())
            .contains { $0.1.localContext }
    }

    package func evidence(_ question: String, mode: Mode, audience: String?, session: UUID?,
                          useVectors: Bool, isCurrent: () -> Bool) async -> PersonalContext? {
        guard !busy, approval == nil else { return nil }
        let version = generation
        let rows = usableRecords
        guard rows.allSatisfy({ $0.owner == keys.owner }) else { search.clear(); return nil }
        let context = await search.context(question, records: rows, mode: mode, audience: audience,
                                           session: session, useVectors: useVectors) {
            self.generation == version && !self.busy && self.approval == nil && isCurrent()
        }
        // Derived evidence may have expired while encoding even without a write.
        guard let context, version == generation, !busy, approval == nil, isCurrent(), !Task.isCancelled,
              rows == usableRecords else { search.clear(); return nil }
        let fresh = PersonalContext.allowed(question, records: rows, mode: mode, audience: audience, now: Date())
        guard Set(context.ids + context.sources.map(\.id)).isSubset(of: Set(fresh.map { $0.0.id })) else { search.clear(); return nil }
        return context.bindingSources(scope: sourceScope, generation: version, session: session)
    }

    package func exactMemory(_ name: String, mode: Mode, audience: String?, session: UUID?,
                             now: Date = Date()) -> PersonalContext.ExactReply {
        guard !busy, approval == nil, mode != .demo, mode != .cloud || (audience != nil && session != nil),
              records.allSatisfy({ $0.owner == keys.owner }) else {
            return .init(answer: "Сверка сейчас недоступна. Закончите текущую операцию или выберите локальный режим.", sources: [])
        }
        return PersonalContext.exactReply(name, records: records, usable: usableRecords, mode: mode,
                                          audience: audience, now: now)
            .binding(scope: sourceScope, generation: generation, session: session)
    }

    package var agentServiceReadGrants: [AgentServiceStoredGrant] {
        let grants = replica.agentServiceGrants ?? []
        guard !networked, AgentServiceStoredGrant.valid(grants) else { return [] }
        return grants.filter { !deniedAgentServices.contains($0.source) }
    }

    package func setAgentServiceReadGrant(_ source: AgentServiceSource, grant: AgentServiceStoredGrant?) throws {
        if grant == nil { deniedAgentServices.insert(source) }
        guard !busy, approval == nil, !networked,
              grant == nil || grant?.source == source else { throw AgentServiceReadIssue.disabled }
        var values = (replica.agentServiceGrants ?? []).filter { $0.source != source }
        if let grant { values.append(grant) }
        guard AgentServiceStoredGrant.valid(values) else { throw AgentServiceReadIssue.invalid }
        var copy = replica; copy.agentServiceGrants = values
        copy.agentServiceAnalysisGrants = (replica.agentServiceAnalysisGrants ?? []).filter { $0.source != source }
        try persist(copy)
        deniedAgentServices.remove(source)
        generation += 1
    }

    /// Distinct permission: read from a connected service is not authority
    /// to put its content into even a local model. Exact connection binding
    /// is shared with the existing stored read grant; revoke/replace clears it.
    package var agentChatServiceAnalysisGrants: [AgentServiceStoredGrant] {
        let grants = replica.agentServiceAnalysisGrants ?? []
        guard AgentServiceStoredGrant.valid(grants) else { return [] }
        return grants.filter { agentServiceReadGrants.contains($0) }
    }

    package func setAgentChatServiceAnalysis(_ source: AgentServiceSource, enabled: Bool) throws {
        guard !networked, !busy, approval == nil else { throw AgentServiceReadIssue.disabled }
        var values = (replica.agentServiceAnalysisGrants ?? []).filter { $0.source != source }
        if enabled {
            guard let read = agentServiceReadGrants.first(where: { $0.source == source }) else { throw AgentServiceReadIssue.permission }
            values.append(read)
        }
        guard AgentServiceStoredGrant.valid(values) else { throw AgentServiceReadIssue.invalid }
        var copy = replica; copy.agentServiceAnalysisGrants = values
        try persist(copy)
        generation += 1
    }

    package var agentMemoryStanding: Bool { replica.agentMemoryStanding ?? false }

    package func setAgentMemoryStanding(_ enabled: Bool) throws {
        guard !busy, approval == nil, !networked else { throw AgentMemoryTool.Issue.unavailable }
        guard agentMemoryStanding != enabled else { return }
        var copy = replica; copy.agentMemoryStanding = enabled
        try persist(copy)
        activeAgentMemoryRead = nil
        agentMemoryDispatched = false
        generation += 1
    }

    package struct AgentMemoryPreview: Sendable {
        package let id: UUID
        package let query: AgentMemoryTool.Query
        package let results: AgentMemoryTool.Results
        package let expires: Date
        fileprivate let scope: UUID
        fileprivate let generation: Int
        fileprivate let grants: Grants
        fileprivate let created: Date
    }

    package struct AgentMemoryRead: Sendable {
        package let id: UUID
        package let lines: [String]
        fileprivate let preview: AgentMemoryPreview
        fileprivate let selected: [AgentMemoryTool.Selection]
        fileprivate let consent: AgentMemoryTool.Consent
        fileprivate let created: Date
        fileprivate let expires: Date
    }

    /// Owner-controlled search. A model-proposed Query is only a typed
    /// suggestion; the app must explicitly choose to run it. No provider
    /// receives its candidates merely because it supplied search terms.
    package func agentMemorySearch(_ query: AgentMemoryTool.Query, confidential: Bool,
                                   now: Date = Date()) throws -> AgentMemoryPreview {
        guard !busy, approval == nil, !networked, !confidential, grants.memory,
              records.allSatisfy({ $0.owner == keys.owner }),
              Set(records.map(\.id)).count == records.count else { throw AgentMemoryTool.Issue.unavailable }
        let rows = operationalRecords(confidential: false, now: now)
        let available = connected || rows.contains { $0.current?.isTask == false }
        let results = AgentMemoryTool.search(query, records: rows, available: available, now: now)
        return .init(id: UUID(), query: query, results: results,
                     expires: now.addingTimeInterval(AgentMemoryTool.previewLifetime),
                     scope: sourceScope, generation: generation, grants: grants, created: now)
    }

    package func isAgentMemoryPreviewCurrent(_ preview: AgentMemoryPreview,
                                             requestID: UUID, goal: String,
                                             confidential: Bool, now: Date = Date()) -> Bool {
        guard !busy, approval == nil, !networked, !confidential, grants.memory,
              preview.scope == sourceScope, preview.generation == generation, preview.grants == grants,
              preview.query.requestID == requestID, preview.query.goal == goal,
              preview.created <= now, now < preview.expires,
              records.allSatisfy({ $0.owner == keys.owner }),
              Set(records.map(\.id)).count == records.count else { return false }
        let rows = operationalRecords(confidential: false, now: now)
        let available = connected || rows.contains { $0.current?.isTask == false }
        return preview.results == AgentMemoryTool.search(preview.query, records: rows, available: available, now: now)
    }

    /// Issue/consume one read permit immediately before the pinned local
    /// Qwen request. Call only from an owner click or a checked standing
    /// permission. The same candidate preview cannot issue a second permit.
    package func prepareAgentMemoryRead(_ preview: AgentMemoryPreview,
                                        selected: [AgentMemoryTool.Selection],
                                        consent: AgentMemoryTool.Consent,
                                        requestID: UUID, goal: String, confidential: Bool,
                                        now: Date = Date()) throws -> AgentMemoryRead {
        guard isAgentMemoryPreviewCurrent(preview, requestID: requestID, goal: goal,
                                         confidential: confidential, now: now) else { throw AgentMemoryTool.Issue.stale }
        guard consent == .oneTimeConfirmed || agentMemoryStanding else { throw AgentMemoryTool.Issue.consent }
        usedAgentMemoryPreviews = usedAgentMemoryPreviews.filter { $0.value > now }
        guard usedAgentMemoryPreviews[preview.id] == nil else { throw AgentMemoryTool.Issue.alreadyUsed }
        guard usedAgentMemoryPreviews.count < 64 else { throw AgentMemoryTool.Issue.limit }
        let lines = try AgentMemoryTool.lines(for: selected, in: preview.results)
        let id = UUID()
        usedAgentMemoryPreviews[preview.id] = preview.expires
        activeAgentMemoryRead = id
        agentMemoryDispatched = false
        return .init(id: id, lines: lines, preview: preview, selected: selected, consent: consent,
                     created: now, expires: min(preview.expires, now.addingTimeInterval(AgentMemoryTool.readLifetime)))
    }

    /// Use inside LocalProvider's validity closure (after pinned model
    /// verification and immediately before dispatch), and after completion.
    /// This is deliberately not a Codable/tool-call object.
    package func isAgentMemoryReadCurrent(_ read: AgentMemoryRead, requestID: UUID,
                                          goal: String, confidential: Bool,
                                          now: Date = Date()) -> Bool {
        guard activeAgentMemoryRead == read.id, read.created <= now, now < read.expires,
              read.consent == .oneTimeConfirmed || agentMemoryStanding,
              isAgentMemoryPreviewCurrent(read.preview, requestID: requestID, goal: goal,
                                          confidential: confidential, now: now) else { return false }
        return (try? AgentMemoryTool.lines(for: read.selected, in: read.preview.results)) == read.lines
    }

    /// One actual network dispatch per permit. Call AFTER the local model
    /// catalog verification, immediately before sending the prepared request.
    /// The separate validity check remains repeatable for postflight.
    package func consumeAgentMemoryDispatch(_ read: AgentMemoryRead, requestID: UUID,
                                            goal: String, confidential: Bool,
                                            now: Date = Date()) -> Bool {
        guard !agentMemoryDispatched,
              isAgentMemoryReadCurrent(read, requestID: requestID, goal: goal,
                                       confidential: confidential, now: now) else { return false }
        agentMemoryDispatched = true
        return true
    }

    /// Call in defer after the local model call, also on cancellation/close.
    package func finishAgentMemoryRead(_ read: AgentMemoryRead) {
        if activeAgentMemoryRead == read.id {
            activeAgentMemoryRead = nil
            agentMemoryDispatched = false
        }
    }

    package func candidateMemory(_ query: String, mode: Mode, now: Date = Date()) -> PersonalContext.ExactReply {
        guard !busy, approval == nil, mode == .local,
              records.allSatisfy({ $0.owner == keys.owner }) else {
            return .init(answer: "Поиск карточек сейчас недоступен. Закончите текущую операцию или выберите локальный режим. Запрос модели не отправлен.", sources: [])
        }
        return PersonalContext.candidateReply(query, records: usableRecords, mode: .local, now: now)
            .binding(scope: sourceScope, generation: generation, session: nil)
    }

    package func localDisplayMemory(_ query: PersonalContext.LocalQuery, mode: Mode,
                                    confidential: Bool, now: Date = Date()) -> PersonalContext.ExactReply {
        guard mode != .demo, !busy, approval == nil,
              records.allSatisfy({ $0.owner == keys.owner }) else {
            return .init(answer: "Локальная память сейчас недоступна.", sources: [])
        }
        let visible = operationalRecords(confidential: confidential, now: now)
        let result = PersonalContext.localDisplay(query, records: visible, usable: visible, now: now)
            .binding(scope: sourceScope, generation: generation, session: nil, localDisplay: true)
        return .init(answer: result.answer == PersonalContext.unconfirmedRecall ? result.answer : "Локальная память · запрос модели не отправлен.\n" + result.answer, sources: result.sources)
    }

    package func recordForSource(_ source: PersonalContext.Source, mode: Mode,
                                 audience: String?, session: UUID? = nil, confidential: Bool = false, now: Date = Date()) -> Record? {
        guard !busy, approval == nil, mode != .demo else { return nil }
        if source.localDisplayOnly {
            return source.resolve(records: operationalRecords(confidential: confidential, now: now),
                owner: keys.owner, scope: sourceScope, generation: generation,
                mode: .local, audience: nil, session: nil, now: now)
        }
        return source.resolve(records: usableRecords, owner: keys.owner, scope: sourceScope,
                              generation: generation, mode: mode, audience: audience, session: session, now: now)
    }

    package init(directory: URL, keys: ProfileKeys, server: any ServerConnection) throws {
        self.keys = keys
        self.server = server
        cache = directory.appendingPathComponent("replica.sealed")
        cipher = Cipher(keys.scoped("replica"), label: "v1")
        try ProtectedFiles.prepare(directory)
        let snapshot = try WorkspaceReplicaGate.locked(directory: directory) {
            try WorkspaceReplicaGate.read(directory.appendingPathComponent("replica.sealed"))
        }
        persistedReplicaData = snapshot
        if let snapshot {
            let copy = try cipher.open(Replica.self, snapshot, context: keys.owner.uuidString)
            guard copy.format == 1, copy.canonical.owner == keys.owner, copy.personal.owner == keys.owner
            else { throw DomainError.damaged }
            try copy.projectBoard?.validate()
            replica = copy
            let now = Date()
            if copy.history?.contains(where: { $0.expires <= now }) == true ||
                (copy.workPairArchive.map { $0.expires <= now || copy.workPairPersistence != true } ?? false) {
                var trimmed = copy
                trimmed.history?.removeAll { $0.expires <= now }
                if trimmed.workPairArchive.map({ $0.expires <= now || trimmed.workPairPersistence != true }) == true {
                    trimmed.workPairArchive = nil
                }
                try persist(trimmed)
            }
        } else {
            replica = Replica(canonical: Snapshot(owner: keys.owner), personal: Snapshot(owner: keys.owner))
        }
    }

    /// Projects are UI-only local state. Not Snapshot records, model
    /// context, synchronized rows, queue entries, profile exports or actions.
    package func projects(confidential: Bool) -> [ProjectItem] {
        guard !confidential else { return [] }
        return (replica.projectBoard?.projects ?? []).sorted {
            if $0.updated != $1.updated { return $0.updated > $1.updated }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    package func createProject(title: String, goal: String, confidential: Bool, now: Date = Date()) throws -> UUID {
        guard !confidential, !busy, approval == nil else { throw DomainError.forbidden }
        var copy = replica
        var board = copy.projectBoard ?? ProjectBoard()
        let id = try board.create(title: title, goal: goal, now: now)
        copy.projectBoard = board
        try persist(copy)
        return id
    }

    package func editProject(_ id: UUID, revision: Int, edit: ProjectEdit, chat: Dialogue,
                             confidential: Bool, now: Date = Date()) throws {
        guard !confidential, !busy, approval == nil else { throw DomainError.forbidden }
        guard var board = replica.projectBoard else { throw DomainError.missing }
        // Authorize link targets from the same existing local-view policy;
        // never copy their data or fabricate a permission from a project.
        let recordIDs: Set<UUID>
        if case .linkRecord = edit { recordIDs = Set(operationalRecords(confidential: false, now: now).map(\.id)) }
        else { recordIDs = [] }
        var chatIDs: Set<UUID> = []
        if case .linkChat = edit {
            guard chat.provider.capabilities.mode != .demo, !chat.streaming else { throw DomainError.forbidden }
            chatIDs = Set(history(for: chat, confidential: false, now: now).map(\.id))
            // A newly created current chat can be linked before the first
            // completed reply. Standard archive rules still decide persistence.
            chatIDs.insert(chat.conversationID)
        }
        try board.change(id, revision: revision, edit: edit, allowedRecords: recordIDs, allowedChats: chatIDs, now: now)
        var copy = replica
        copy.projectBoard = board
        try persist(copy)
    }

    package func removeProject(_ id: UUID, revision: Int, confidential: Bool) throws {
        guard !confidential, !busy, approval == nil else { throw DomainError.forbidden }
        guard var board = replica.projectBoard else { throw DomainError.missing }
        try board.remove(id, revision: revision)
        var copy = replica
        copy.projectBoard = board
        try persist(copy)
    }

    package var preferred: Mode { Mode(rawValue: replica.preferred) ?? .cloud }
    package var autoConnect: Bool { replica.autoConnect }
    package var preferredLocalModel: LocalProvider.Model { replica.localModel.flatMap(LocalProvider.Model.init(rawValue:)) ?? .compact }
    package var preferredGeminiModel: GeminiProbe.Model { replica.geminiModel.flatMap(GeminiProbe.Model.init(rawValue:)) ?? .lite }
    package var geminiLoadSavedKey: Bool { replica.geminiLoadSavedKey ?? false }
    package var geminiPreviewEverySend: Bool { replica.geminiPreviewEverySend ?? false }
    package var autoCreateSimpleTasks: Bool { replica.autoCreateSimpleTasks ?? true }
    package var autoArchiveChat: Bool { replica.autoArchiveChat ?? true }
    package var autoRememberOrdinary: Bool { replica.autoRememberOrdinary ?? true }
    package var lastSync: Date? { replica.lastSync }
    package var queue: [PendingWrite] { replica.pending }
    package var grants: Grants { replica.grants }
    package var journal: [Audit] {
        Array((replica.canonical.events + replica.personal.events + replica.localEvents)
            .sorted { $0.timestamp > $1.timestamp }.prefix(200))
    }
    package var records: [Record] {
        (replica.canonical.records + replica.personal.records).filter { !$0.deleted }
            .sorted { $0.updated == $1.updated ? $0.id.uuidString < $1.id.uuidString : $0.updated > $1.updated }
    }

    /// One explicitly reviewed, local-only new document. Serialize against
    /// profile writes (including project deletion/revision and permission
    /// changes) and refuse stale replicas before opening any output file.
    package func commitEngineeringCreate(session: EngineeringReadSession,
                                         preview: EngineeringCreatePreview,
                                         expectedEpoch: UUID, expectedProjectRevision: Int,
                                         name: String, text: String,
                                         confidential: Bool, ownerConfirmed: Bool) throws -> EngineeringCreateReceipt {
        guard ownerConfirmed, !confidential, !networked, !busy, approval == nil,
              preview.profileID == navigationIdentity, preview.generation == generation,
              expectedEpoch == dialogueObservationEpoch,
              projects(confidential: false).contains(where: {
                  $0.id == preview.projectID && $0.revision == expectedProjectRevision
              }) else { session.invalidateCreate(); throw EngineeringCreateIssue.stale }
        do {
            return try WorkspaceReplicaGate.locked(directory: cache.deletingLastPathComponent()) {
                guard try WorkspaceReplicaGate.read(cache) == persistedReplicaData else {
                    throw EngineeringCreateIssue.stale
                }
                return try session.commitCreate(previewID: preview.id, scopeID: preview.scopeID,
                    projectID: preview.projectID, profileID: navigationIdentity, generation: generation,
                    name: name, text: text, ownerConfirmed: true)
            }
        } catch {
            session.invalidateCreate()
            throw error
        }
    }

    private func persist(_ candidate: Replica, committingModelBudget: Bool = false,
                         committingPublicSearch: Bool = false) throws {
        var copy = candidate
        // Some sync paths carry a replica copy across awaits. Never let
        // them revert a model reservation/settlement that committed during
        // that wait. Only the synchronous budget methods write this field.
        if !committingModelBudget { copy.modelBudgetState = replica.modelBudgetState }
        if !committingPublicSearch { copy.publicWebSearchLedger = replica.publicWebSearchLedger }
        // Only createManualDeadlineTask updates this linkage under the shared lock.
        copy.manualDeadlineTaskLinks = replica.manualDeadlineTaskLinks
        try WorkspaceReplicaGate.locked(directory: cache.deletingLastPathComponent()) {
            guard try WorkspaceReplicaGate.read(cache) == persistedReplicaData else {
                // Refuse to overwrite another instance's changes (including
                // reservations, budget policy, grants and unexpected-cost latch).
                throw DomainError.conflict
            }
            try writeReplicaLocked(copy)
        }
    }

    /// Only call while holding the profile's directory lock.
    private func writeReplicaLocked(_ copy: Replica) throws {
        let data = try cipher.seal(copy, context: keys.owner.uuidString)
        try ProtectedFiles.write(data, to: cache)
        persistedReplicaData = data
        replica = copy
        dialogueObservationEpoch = UUID()
    }

    /// Local encrypted sidecar, not part of synchronized records or replica
    /// snapshots. The same directory lock serializes read/merge/write.
    package private(set) var passiveUsageRevision = UUID()

    private var passiveUsageURL: URL { cache.deletingLastPathComponent().appendingPathComponent("provider-usage.sealed") }
    private var passiveUsageCipher: Cipher { Cipher(keys.scoped("provider-usage"), label: "v1") }

    private func readPassiveUsageLocked() throws -> DurableProviderUsage {
        guard let data = try WorkspaceReplicaGate.read(passiveUsageURL) else { return .init() }
        guard data.count <= 4_000_000 else { throw DomainError.damaged }
        let ledger = try passiveUsageCipher.open(DurableProviderUsage.self, data, context: keys.owner.uuidString)
        try ledger.validate()
        return ledger
    }

    package func passiveUsageSnapshot(confidential: Bool) throws -> DurableProviderUsage {
        guard !confidential, !networked else { throw DomainError.forbidden }
        return try WorkspaceReplicaGate.locked(directory: cache.deletingLastPathComponent()) {
            guard try WorkspaceReplicaGate.read(cache) == persistedReplicaData else { throw DomainError.conflict }
            return try readPassiveUsageLocked()
        }
    }

    /// The caller must bind a volatile scope at request start and check the
    /// active profile/permission again at settlement. Never merge from a
    /// stale profile. No authorization or pricing behavior depends on this.
    package func recordPassiveUsage(scope: UUID, confidential: Bool,
        provider: ModelUsageProvider, contour: IntelligenceContour, module: ModelUsageModule,
        completion: ModelUsageCompletion, sample: ModelUsageSample, started: Date,
        settled: Date = Date()) throws {
        guard scope == navigationIdentity, !confidential, !networked else { throw DomainError.forbidden }
        try WorkspaceReplicaGate.locked(directory: cache.deletingLastPathComponent()) {
            guard try WorkspaceReplicaGate.read(cache) == persistedReplicaData else { throw DomainError.conflict }
            var ledger = try readPassiveUsageLocked()
            try ledger.record(provider: provider, contour: contour, module: module, completion: completion,
                              sample: sample, started: started, settled: settled)
            let data = try passiveUsageCipher.seal(ledger, context: keys.owner.uuidString)
            guard data.count <= 4_000_000 else { throw DomainError.damaged }
            try ProtectedFiles.write(data, to: passiveUsageURL)
        }
        passiveUsageRevision = UUID()
    }

    /// One exact public query, one destination and one profile. No query,
    /// evidence text, credential, or provider request ID is persisted.
    package struct PublicWebSearchApproval: Equatable, Sendable {
        package let id: UUID
        package let query: PublicWebSearchQuery
        package let mode: PublicWebSearchMode
        package let destination: UUID
        package let expires: Date
        fileprivate let scope: UUID
        fileprivate let issued: Date
        fileprivate let credentialBinding: Data?
    }

    package func publicWebSearchUsage(confidential: Bool, now: Date = Date()) throws -> PublicWebSearchUsage {
        guard !confidential, !networked else { throw PublicWebSearchIssue.unavailable }
        return try WorkspaceReplicaGate.locked(directory: cache.deletingLastPathComponent()) {
            guard try WorkspaceReplicaGate.read(cache) == persistedReplicaData else { throw PublicWebSearchIssue.stale }
            return try (replica.publicWebSearchLedger ?? .init()).snapshot(now: now)
        }
    }

    package func preparePublicWebSearch(_ query: PublicWebSearchQuery, mode: PublicWebSearchMode,
                                        destination: UUID, credential: PublicWebSearchCredential? = nil,
                                        confidential: Bool, now: Date = Date()) throws -> PublicWebSearchApproval {
        publicWebSearchApproval = nil
        guard !confidential, !networked, !busy, approval == nil, !publicWebSearchRunning
        else { throw PublicWebSearchIssue.unavailable }
        try PublicWebSearchProvider.validate(mode: mode, credential: credential)
        let usage = try publicWebSearchUsage(confidential: confidential, now: now)
        guard !usage.billingBlocked else { throw PublicWebSearchIssue.billingBlocked }
        guard usage.nextAllowed == nil else { throw PublicWebSearchIssue.quota }
        let preview = PublicWebSearchApproval(id: UUID(), query: query, mode: mode,
            destination: destination, expires: now.addingTimeInterval(120), scope: navigationIdentity, issued: now,
            credentialBinding: credential?.binding)
        publicWebSearchApproval = preview
        return preview
    }

    package func cancelPublicWebSearch(_ preview: PublicWebSearchApproval) {
        if publicWebSearchApproval == preview { publicWebSearchApproval = nil }
    }

    /// The actual typed M9 tool boundary. Host approvals and credentials are
    /// not model arguments. Every authorized dispatch consumes one persisted
    /// attempt before entering transport, even on timeout, cancellation or crash.
    package func executePublicWebSearch(_ preview: PublicWebSearchApproval, destination: UUID,
            ownerConfirmedExactQuery: Bool, credential: PublicWebSearchCredential? = nil,
            confidential: Bool, transport: any PublicWebSearchTransport,
            isCurrent: @MainActor () -> Bool, now: Date = Date()) async throws -> PublicWebSearchResult {
        guard publicWebSearchApproval == preview else { throw PublicWebSearchIssue.stale }
        publicWebSearchApproval = nil
        guard ownerConfirmedExactQuery, !confidential, !networked, !busy, approval == nil,
              !publicWebSearchRunning, preview.scope == navigationIdentity,
              preview.destination == destination, preview.credentialBinding == credential?.binding,
              preview.issued <= now, now < preview.expires, isCurrent(), !Task.isCancelled else { throw PublicWebSearchIssue.stale }
        let request = try PublicWebSearchProvider.request(query: preview.query, mode: preview.mode, credential: credential)
        var ledger = replica.publicWebSearchLedger ?? .init()
        try ledger.reserve(id: preview.id, mode: preview.mode, now: now)
        var copy = replica; copy.publicWebSearchLedger = ledger
        try persist(copy, committingPublicSearch: true)
        publicWebSearchRunning = true
        defer { publicWebSearchRunning = false }

        let result: PublicWebSearchResult
        do {
            try Task.checkCancellation()
            guard isCurrent() else { throw PublicWebSearchIssue.stale }
            let reply = try await transport.fetch(request)
            result = try PublicWebSearchProvider.parse(reply, query: preview.query, requestID: preview.id,
                                                        fetchedAt: Date(), credential: credential, mode: preview.mode)
        } catch {
            let issue = (error as? PublicWebSearchIssue) ?? (Task.isCancelled ? .cancelled : .offline)
            try finishPublicWebSearch(id: preview.id, credits: nil, issue: issue)
            throw issue
        }
        try finishPublicWebSearch(id: preview.id, credits: result.reportedCredits, microDollars: result.reportedMicroDollars, issue: nil)
        if Task.isCancelled { throw PublicWebSearchIssue.cancelled }
        guard isCurrent(), !busy, approval == nil else { throw PublicWebSearchIssue.stale }
        return result
    }

    private func finishPublicWebSearch(id: UUID, credits: Int?, microDollars: Int? = nil, issue: PublicWebSearchIssue?) throws {
        // Settlement must survive a different instance's permitted profile
        // change. Merge ONLY this already-reserved ticket into latest disk;
        // never adopt a stale replica, or let its writes undo the billing latch.
        try WorkspaceReplicaGate.locked(directory: cache.deletingLastPathComponent()) {
            guard let disk = try WorkspaceReplicaGate.read(cache) else { throw PublicWebSearchIssue.stale }
            let wasCurrent = disk == persistedReplicaData
            var latest = try cipher.open(Replica.self, disk, context: keys.owner.uuidString)
            guard latest.format == 1, latest.canonical.owner == keys.owner, latest.personal.owner == keys.owner,
                  var ledger = latest.publicWebSearchLedger else { throw PublicWebSearchIssue.stale }
            try ledger.settle(id: id, credits: credits, microDollars: microDollars, issue: issue, now: Date())
            latest.publicWebSearchLedger = ledger
            if wasCurrent {
                try writeReplicaLocked(latest)
            } else {
                try ProtectedFiles.write(try cipher.seal(latest, context: keys.owner.uuidString), to: cache)
                // No stamp adoption: stale instance must reopen before future use.
                replica.publicWebSearchLedger = ledger
                throw PublicWebSearchIssue.stale
            }
        }
    }

    package var modelBudgetState: ModelBudgetState { replica.modelBudgetState ?? .init() }

    package func setModelBudgetPolicy(_ policy: ModelBudgetPolicy, contour: IntelligenceContour) throws {
        guard !busy, approval == nil else { throw DomainError.pending }
        var copy = replica
        var state = modelBudgetState
        try state.setPolicy(policy, contour: contour)
        copy.modelBudgetState = state
        try persist(copy, committingModelBudget: true)
    }

    package func setModelModuleBudgetLimits(_ limits: ModelModuleBudgetLimits?,
                                            contour: IntelligenceContour, module: ModelUsageModule,
                                            expected: ModelModuleBudgetLimits?) throws {
        guard !busy, approval == nil else { throw DomainError.pending }
        var copy = replica
        var state = modelBudgetState
        try state.setModuleLimits(limits, contour: contour, module: module, expected: expected)
        copy.modelBudgetState = state
        try persist(copy, committingModelBudget: true)
    }

    package func reserveModelCall(estimate: ModelUsageEstimate, module: ModelUsageModule,
                                  contour: IntelligenceContour) throws -> ModelBudgetTicket {
        guard !busy, approval == nil else { throw DomainError.pending }
        var copy = replica
        var state = modelBudgetState
        let ticket = try state.reserve(estimate: estimate, module: module, contour: contour)
        copy.modelBudgetState = state
        try persist(copy, committingModelBudget: true)
        return ticket
    }

    package func finishModelCall(ticket: ModelBudgetTicket, usage: ModelUsageActual,
                                 unexpectedBilling: Bool) throws {
        // A reservation was durably committed before dispatch. Settlement
        // is the sole merge allowed for an already stale Workspace: update
        // ONLY the ticket in the freshly authenticated on-disk ledger.
        // Do not re-publish stale grants, settings, history or policy.
        try WorkspaceReplicaGate.locked(directory: cache.deletingLastPathComponent()) {
            guard let disk = try WorkspaceReplicaGate.read(cache) else { throw DomainError.damaged }
            let wasCurrent = disk == persistedReplicaData
            var latest = try cipher.open(Replica.self, disk, context: keys.owner.uuidString)
            guard latest.format == 1, latest.canonical.owner == keys.owner,
                  latest.personal.owner == keys.owner, var state = latest.modelBudgetState else {
                throw DomainError.damaged
            }
            try state.finish(ticket: ticket, usage: usage, unexpectedBilling: unexpectedBilling)
            latest.modelBudgetState = state
            if wasCurrent {
                try writeReplicaLocked(latest)
            } else {
                try ProtectedFiles.write(try cipher.seal(latest, context: keys.owner.uuidString), to: cache)
                // No adoption of stale non-budget state, or of its new file
                // stamp: this instance must reopen before future dispatch/writes.
                replica.modelBudgetState = state
            }
        }
    }

    package func setPreferred(_ mode: Mode) throws {
        guard !busy else { throw DomainError.pending }
        var copy = replica
        copy.preferred = mode.rawValue
        try persist(copy)
    }

    /// Must be called after explicit Keychain save/load and provider.configure.
    /// Only the proof is attached; no key or model query is persisted here.
    package func attachOpenRouterSavedPreference(key: String, to provider: OpenRouterProvider,
                                                 confidential: Bool) throws {
        guard !confidential, !networked, !busy, approval == nil,
              OpenRouterProvider.isValidKey(key) else { throw DomainError.forbidden }
        let proof = WorkPairCredentialProof.makeOpenRouterPreference(key,
            scopedKey: keys.scoped("openrouter.main-model-selection.v1"))
        try provider.attachSavedPreference(key: key, proof: proof, scope: navigationIdentity,
                                          stored: replica.openRouterModelPreference)
    }

    /// Session-only keys do not alter the previous saved-key preference.
    /// A fresh verified model is required before any persistent selection.
    @discardableResult package func rememberOpenRouterModel(from provider: OpenRouterProvider,
                                                            confidential: Bool) throws -> Bool {
        guard !confidential, !networked, !busy, approval == nil else { throw DomainError.forbidden }
        guard let proof = provider.savedPreferenceProof, let scope = provider.savedPreferenceScope else { return false }
        let model = OpenRouterModelPreference(modelID: provider.selectedModelID, proof: proof)
        guard scope == navigationIdentity, provider.capabilities.ready, model.valid else { throw DomainError.forbidden }
        if replica.openRouterModelPreference == model { return true }
        var copy = replica
        copy.openRouterModelPreference = model
        try persist(copy)
        return true
    }

    package func clearOpenRouterModelPreference(confidential: Bool) throws {
        guard !confidential, !networked, !busy, approval == nil else { throw DomainError.forbidden }
        guard replica.openRouterModelPreference != nil else { return }
        var copy = replica
        copy.openRouterModelPreference = nil
        try persist(copy)
    }

    package func setLocalModel(_ model: LocalProvider.Model) throws {
        guard !busy, approval == nil else { throw DomainError.pending }
        var copy = replica
        copy.localModel = model.rawValue
        try persist(copy)
    }

    package func setGeminiPreferences(model: GeminiProbe.Model, loadKey: Bool) throws {
        guard !busy, approval == nil else { throw DomainError.pending }
        var copy = replica
        copy.geminiModel = model.rawValue
        copy.geminiLoadSavedKey = loadKey
        try persist(copy)
    }

    package func setGeminiPreviewEverySend(_ enabled: Bool) throws {
        guard !busy, approval == nil else { throw DomainError.pending }
        var copy = replica
        copy.geminiPreviewEverySend = enabled
        try persist(copy)
    }

    package func setAutoCreateSimpleTasks(_ enabled: Bool) throws {
        guard !busy, approval == nil, !networked else { throw DomainError.pending }
        var copy = replica
        copy.autoCreateSimpleTasks = enabled
        try persist(copy)
    }

    /// The local deterministic command is the only authority for auto-create.
    /// Only the owner's exact title and stated deadline; no inferred booking,
    /// model-provided mutation, edits, deletes or external operation.
    package func autoCreateSimpleTask(_ source: String, confidential: Bool, now: Date = Date()) throws -> ActionReceipt? {
        guard autoCreateSimpleTasks, !confidential, !networked, !busy, approval == nil,
              let d = SimpleTaskCommand.draft(source, now: now) else { return nil }
        guard grants.tasks, !grants.blockedWrites.contains(d.category) else { throw DomainError.forbidden }
        guard !records.contains(where: { $0.current?.isTask == true && $0.current?.active == true && $0.current?.text.normalized == d.text.normalized }) else {
            throw DomainError.duplicate
        }
        let op = Mutation(.createTask, data: d, origin: .dialogue)
        var projected = state(for: op)
        let proof = try PolicyEngine.review(op, snapshot: projected, grants: grants, now: now)
        try PolicyEngine.apply(Approved(proof, key: keys.service), to: &projected, grants: grants, key: keys.service, now: now)
        projected.records.removeAll { $0.current?.rules != nil }
        var copy = replica
        copy.personal = projected
        try persist(copy)
        generation += 1
        return ActionReceipt(op, .device)
    }

    package var agentAutoLocalCreation: Bool { replica.agentAutoLocalCreation ?? false }
    package var agentUseLocalContext: Bool { replica.agentUseLocalContext ?? false }

    package func setAgentPreferences(autoCreate: Bool, localContext: Bool) throws {
        guard !networked, !busy, approval == nil else { throw DomainError.forbidden }
        var copy = replica
        copy.agentAutoLocalCreation = autoCreate
        copy.agentUseLocalContext = localContext
        try persist(copy)
        agentReview = nil
    }

    /// A preview of the small, explicitly authorized local context. No model
    /// may request arbitrary records; never include sensitive records or IDs in
    /// the provider payload. Revalidate profile, rights and current revisions.
    package struct AgentLocalContext: Equatable, Sendable {
        package struct Item: Equatable, Sendable, Identifiable {
            package let id: UUID
            package let revision: Int
            package let text: String
        }
        package let items: [Item]
        fileprivate let scope: UUID
        fileprivate let generation: Int
        fileprivate let grants: Grants
        package var lines: [String] { items.map(\.text) }
    }

    package func agentLocalContext(confidential: Bool, now: Date = Date()) -> AgentLocalContext {
        let rows = confidential || networked ? [] : operationalRecords(confidential: false, now: now)
        let candidates = PersonalContext.authorizedRows(rows, mode: .local, audience: nil, now: now)
            .filter { _, d in
                (d.isTask || d.kind == .goal) && !d.done &&
                ![.finance, .feelings, .relationships, .sport].contains(d.category) &&
                !AgentMissionModelContract.suspect(d.text)
            }
        let items = candidates.prefix(6).map { record, d in
            let detail = d.kind.rawValue + ": " + String(d.text.prefix(180)) +
                (d.due.map { " · срок " + Intent.dateText($0) } ?? "")
            return AgentLocalContext.Item(id: record.id, revision: record.revision, text: detail)
        }
        return .init(items: Array(items), scope: navigationIdentity, generation: generation, grants: grants)
    }

    package func isAgentLocalContextCurrent(_ context: AgentLocalContext, confidential: Bool,
                                            now: Date = Date()) -> Bool {
        !confidential && !networked && context == agentLocalContext(confidential: false, now: now)
    }

    package var agentLoopProjectRead: Bool { replica.agentLoopProjectRead ?? false }

    package func setAgentLoopProjectRead(_ enabled: Bool) throws {
        guard !networked, !busy, approval == nil else { throw DomainError.forbidden }
        guard enabled != agentLoopProjectRead else { return }
        var copy = replica; copy.agentLoopProjectRead = enabled
        try persist(copy)
        generation += 1
    }

    package enum AgentChatReadScope: Equatable, Sendable { case today, tasks, projects, project(String), projectFile(AgentProjectReadIntent.FileSelection) }

    /// The agent sees a limited, version-bound local projection, instead of
    /// unrestricted dayBrief or project files. A separate opt-in covers titles
    /// and counters of local projects, never project text copies.
    package struct AgentChatReadSnapshot: Equatable, Sendable {
        package let kind: AgentChatReadScope
        package let lines: [String]
        package let eligibleCount: Int
        fileprivate let scope: UUID
        fileprivate let generation: Int
        fileprivate let grants: Grants
    }

    package func agentChatRead(_ kind: AgentChatReadScope, confidential: Bool,
                               now: Date = Date(), includePriority: Bool = false) throws -> AgentChatReadSnapshot {
        guard !confidential, !networked, !busy, approval == nil else { throw DomainError.forbidden }
        var lines: [String] = []
        let eligibleCount: Int
        switch kind {
        case .today, .tasks:
            guard agentUseLocalContext, grants.tasks else { throw DomainError.forbidden }
            let rows = operationalRecords(confidential: false, now: now)
            let permitted = Set(PersonalContext.authorizedRows(rows, mode: .local, audience: nil, now: now)
                .filter { _, d in d.isTask && !d.done && ![.finance, .feelings, .relationships, .sport].contains(d.category) &&
                    !AgentMissionModelContract.suspect(d.text) }.map { $0.0.id })
            let review = taskTriage(confidential: false, now: now)
            guard review.available else { throw DomainError.unavailable }
            let eligible = review.items.filter { permitted.contains($0.id) && (kind == .tasks || $0.today || $0.overdue) }
            eligibleCount = eligible.count
            lines = eligible.prefix(6).compactMap { item in
                guard let draft = item.record.current else { return nil }
                let description = String(draft.text.prefix(140))
                let detail = item.due.map { " · срок " + Intent.dateText($0) } ?? ""
                let state = item.labels.prefix(2).joined(separator: ", ")
                let priority = includePriority ? " · приоритет " + item.priority.rawValue + (item.blocked ? " · заблокировано" : "") : ""
                return description + priority + detail + (state.isEmpty ? "" : " · " + state)
            }
            lines.insert("Подтверждённые доступные задачи: " + String(eligible.count) + "; показано " + String(lines.count) + ". Не полный список всех задач.", at: 0)
        case .projectFile(let selection):
            guard agentLoopProjectRead else { throw DomainError.forbidden }
            if let scoped = AgentProjectReadIntent.fileProjection(selection, projects: projects(confidential: false)) {
                lines = scoped
                eligibleCount = 1
            } else {
                lines = ["Точная импортированная копия или указанная страница недоступна."]
                eligibleCount = 0
            }
        case .project(let title):
            guard agentLoopProjectRead else { throw DomainError.forbidden }
            let available = projects(confidential: false)
            if let scoped = AgentProjectReadIntent.projection(title: title, projects: available) {
                lines = scoped
                eligibleCount = 1
            } else {
                lines = ["Проект с таким точным доступным названием не найден."]
                eligibleCount = 0
            }
        case .projects:
            guard agentLoopProjectRead else { throw DomainError.forbidden }
            let available = projects(confidential: false).filter { !AgentMissionModelContract.suspect($0.title) }
            eligibleCount = available.count
            lines = available.prefix(6).map { project in
                project.title + " · " + project.status.rawValue + " · шаги " + String(project.steps.filter(\.done).count) + "/" + String(project.steps.count)
            }
            lines.insert("Доступных проектов: " + String(available.count) + "; показано " + String(lines.count) + ". Только названия и счётчики.", at: 0)
        }
        guard lines.allSatisfy({ !$0.isEmpty && $0.count <= 260 && !AgentMissionModelContract.suspect($0) })
        else { throw DomainError.invalid }
        return .init(kind: kind, lines: lines, eligibleCount: eligibleCount, scope: navigationIdentity, generation: generation, grants: grants)
    }

    package func isAgentChatReadCurrent(_ snapshot: AgentChatReadSnapshot,
                                        confidential: Bool, now: Date = Date()) -> Bool {
        guard !confidential, snapshot.scope == navigationIdentity,
              snapshot.generation == generation, snapshot.grants == grants else { return false }
        return (try? agentChatRead(snapshot.kind, confidential: confidential, now: now)) == snapshot
    }

    /// One exact-title local mutation proposed by an agent. The model
    /// supplies a title, never any of the scope/selection/receipt IDs.
    package struct AgentExistingSnapshot: Equatable, Sendable {
        package let resolution: AgentExistingAction.Resolution
        package let requestID: UUID
        package let ordinal: Int
        package let expires: Date
        fileprivate let scope: UUID
        fileprivate let generation: Int
        fileprivate let grants: Grants
        fileprivate let issued: Date
    }

    package struct AgentExistingReview: Equatable, Sendable {
        package let id: UUID
        package let action: AgentExistingAction
        package let candidate: AgentExistingAction.Candidate
        package let requestID: UUID
        package let ordinal: Int
        package let expires: Date
        fileprivate let scope: UUID
        fileprivate let generation: Int
        fileprivate let grants: Grants
        fileprivate let issued: Date
        fileprivate let task: Record?
        fileprivate let project: ProjectItem?
        fileprivate let taskApproval: Approval?
    }

    package enum AgentExistingOutcome: Sendable {
        case task(ActionReceipt)
        case projectStep(projectID: UUID, revision: Int, stepID: UUID, title: String)
        case projectStepCompleted(projectID: UUID, revision: Int, stepID: UUID, title: String)
    }

    private func existingActionResolution(_ action: AgentExistingAction, confidential: Bool,
                                          now: Date) -> AgentExistingAction.Resolution {
        guard !confidential, !networked, !busy, approval == nil,
              grants.tasks, records.allSatisfy({ $0.owner == keys.owner }),
              Set(records.map(\.id)).count == records.count else { return action.unavailable() }
        let visible = operationalRecords(confidential: false, now: now)
        // Do not choose a visible match if an exact-title homonym is hidden.
        // Return a generic refusal without disclosing inaccessible records.
        if action.target == .task {
            let all = Set(records.filter { row in
                row.current.map { $0.isTask && action.matches($0.text) } == true
            }.map(\.id))
            let permitted = Set(visible.filter { row in
                row.current.map { $0.isTask && action.matches($0.text) } == true
            }.map(\.id))
            guard all == permitted else { return action.unavailable() }
        }
        let blocked = Set(visible.compactMap { row -> UUID? in
            guard let draft = row.current, draft.isTask, draft.sensitivity == .device,
                  action.target == .task, action.matches(draft.text) else { return nil }
            let dependent = records.contains { $0.id != row.id && $0.current?.derivedFrom.contains(row.id) == true }
            let queuedLink = queue.contains { pending in
                let value = pending.operation.data
                return pending.operation.target == row.id || value?.derivedFrom.contains(row.id) == true ||
                    value?.booking?.related == row.id || value?.booking?.after == row.id
            }
            return dependent || queuedLink || replica.personal.record(row.id) != row ? row.id : nil
        })
        let outcome = action.resolve(tasks: visible, projects: projects(confidential: false), owner: keys.owner,
                                     grants: grants, blockedIDs: blocked, now: now)
        if action.target == .task {
            let all = Set(records.filter { row in
                row.current.map { $0.isTask && action.matches($0.text) } == true
            }.map(\.id))
            guard all == Set(outcome.candidates.map(\.id)) else { return action.unavailable() }
        }
        return outcome
    }

    package func resolveAgentExistingAction(_ action: AgentExistingAction, requestID: UUID,
                                            ordinal: Int = 1, confidential: Bool,
                                            now: Date = Date()) throws -> AgentExistingSnapshot {
        guard action.valid, (1...6).contains(ordinal) else { throw AgentExistingAction.Issue.invalid }
        let resolution = existingActionResolution(action, confidential: confidential, now: now)
        return .init(resolution: resolution, requestID: requestID, ordinal: ordinal,
                     expires: now.addingTimeInterval(120), scope: navigationIdentity,
                     generation: generation, grants: grants, issued: now)
    }

    package func isAgentExistingSnapshotCurrent(_ snapshot: AgentExistingSnapshot, requestID: UUID,
                                                ordinal: Int = 1, confidential: Bool,
                                                now: Date = Date()) -> Bool {
        guard !confidential, !networked, !busy, approval == nil,
              snapshot.requestID == requestID, snapshot.ordinal == ordinal,
              snapshot.scope == navigationIdentity, snapshot.generation == generation, snapshot.grants == grants,
              snapshot.issued <= now, now < snapshot.expires else { return false }
        return snapshot.resolution == existingActionResolution(snapshot.resolution.action,
                                                              confidential: confidential, now: now)
    }

    /// Does not mutate records or the board. The exact owner-selected item
    /// and PolicyEngine approval are bound to a new one-use review.
    package func prepareAgentExistingAction(_ snapshot: AgentExistingSnapshot,
                                            selected: AgentExistingAction.Selection,
                                            requestID: UUID, ordinal: Int = 1,
                                            confidential: Bool, now: Date = Date()) throws -> AgentExistingReview {
        agentExistingReview = nil
        guard isAgentExistingSnapshotCurrent(snapshot, requestID: requestID, ordinal: ordinal,
                                             confidential: confidential, now: now) else { throw AgentExistingAction.Issue.stale }
        let candidate = try snapshot.resolution.selected(selected)
        let action = snapshot.resolution.action
        var task: Record?, project: ProjectItem?, taskApproval: Approval?
        switch selected.target {
        case .task:
            guard let prior = replica.personal.record(selected.id) else { throw AgentExistingAction.Issue.stale }
            let mutation = try action.taskMutation(prior, selected: selected, now: now)
            try validateAgentExistingTask(mutation, prior: prior, now: now)
            var state = state(for: mutation)
            let proof = try PolicyEngine.review(mutation, snapshot: state, grants: grants, now: now)
            guard proof.dependents.isEmpty else { throw AgentExistingAction.Issue.blocked }
            try PolicyEngine.apply(Approved(proof, key: keys.service), to: &state, grants: grants,
                                   key: keys.service, now: now)
            guard state.record(prior.id)?.revision == prior.revision + 1,
                  state.records.count == self.state(for: mutation).records.count else { throw AgentExistingAction.Issue.blocked }
            task = prior; taskApproval = proof
        case .project:
            guard var board = replica.projectBoard,
                  let prior = board.projects.first(where: { $0.id == selected.id }) else { throw AgentExistingAction.Issue.stale }
            let edit = try action.projectEdit(prior, selected: selected)
            try board.change(prior.id, revision: prior.revision, edit: edit, now: now)
            project = prior
        }
        let review = AgentExistingReview(id: UUID(), action: action, candidate: candidate,
                                         requestID: requestID, ordinal: ordinal, expires: now.addingTimeInterval(60),
                                         scope: navigationIdentity, generation: generation, grants: grants, issued: now,
                                         task: task, project: project, taskApproval: taskApproval)
        agentExistingReview = review
        return review
    }

    private func validateAgentExistingTask(_ mutation: Mutation, prior: Record, now: Date) throws {
        guard mutation.verb == .editTask, mutation.target == prior.id, mutation.expected == prior.revision,
              mutation.origin == .editor, let draft = mutation.data, let previous = prior.current,
              previous.sensitivity == .device, draft.sensitivity == .device,
              replica.personal.record(prior.id) == prior, !isQueued(prior.id),
              !records.contains(where: { $0.id != prior.id && $0.current?.derivedFrom.contains(prior.id) == true }),
              !queue.contains(where: {
                  $0.operation.data?.derivedFrom.contains(prior.id) == true ||
                  $0.operation.data?.booking?.related == prior.id || $0.operation.data?.booking?.after == prior.id
              }),
              !draft.derivedFrom.contains(where: isQueued), draft.booking?.related.map(isQueued) != true,
              draft.booking?.after.map(isQueued) != true, grants.permits(mutation, prior: previous)
        else { throw AgentExistingAction.Issue.blocked }
        // Verify the exact field-only mutation at the authoritative boundary.
        var expected = previous
        if draft.done != previous.done {
            guard !previous.done, draft.done else { throw AgentExistingAction.Issue.invalid }
            expected.done = true
        } else if draft.priority != previous.priority {
            guard !previous.done else { throw AgentExistingAction.Issue.invalid }
            expected.priority = draft.priority
        } else if draft.due != previous.due {
            guard !previous.done, let due = draft.due, due > now,
                  previous.booking?.fixed != true, previous.booking?.end.map({ $0 <= due }) ?? true else { throw AgentExistingAction.Issue.blocked }
            expected.due = due
        } else {
            guard draft.text.normalized != previous.text.normalized else { throw AgentExistingAction.Issue.duplicate }
            expected.text = draft.text
            guard !records.contains(where: {
                $0.id != prior.id && $0.current.map { $0.isTask && $0.text.normalized == draft.text.normalized } == true
            }) else { throw AgentExistingAction.Issue.duplicate }
        }
        guard expected == draft else { throw AgentExistingAction.Issue.invalid }
        if draft.done && !previous.done, let before = draft.booking?.after {
            // A hidden or pending predecessor is not proof of completion.
            guard operationalRecords(confidential: false, now: now).contains(where: {
                $0.id == before && $0.current?.isTask == true && $0.current?.done == true
            }) else { throw AgentExistingAction.Issue.blocked }
        }
        try Schedule.validate(mutation, records: records, now: now)
    }

    package func cancelAgentExistingAction(_ review: AgentExistingReview? = nil) {
        if review == nil || agentExistingReview == review { agentExistingReview = nil }
    }

    /// Owner-review confirmation ONLY. No standing or automatic entry point.
    @discardableResult package func confirmAgentExistingAction(_ review: AgentExistingReview,
                                                                requestID: UUID, ordinal: Int = 1,
                                                                confidential: Bool,
                                                                now: Date = Date()) throws -> AgentExistingOutcome {
        guard agentExistingReview == review else { throw AgentExistingAction.Issue.stale }
        agentExistingReview = nil // consume on either success or failure
        guard !confidential, !networked, !busy, approval == nil, grants.tasks,
              review.requestID == requestID, review.ordinal == ordinal, review.scope == navigationIdentity,
              review.generation == generation, review.grants == grants else { throw AgentExistingAction.Issue.stale }
        guard review.issued <= now, now < review.expires else { throw AgentExistingAction.Issue.expired }
        let current = existingActionResolution(review.action, confidential: confidential, now: now)
        let candidate = try current.selected(review.candidate.selection)
        guard candidate == review.candidate else { throw AgentExistingAction.Issue.stale }
        var copy = replica
        let result: AgentExistingOutcome
        if let prior = review.task, let proof = review.taskApproval, review.project == nil {
            let mutation = proof.operation
            let expected = try review.action.taskMutation(prior, selected: candidate.selection, now: now)
            guard proof.dependents.isEmpty, expected.data == mutation.data else { throw AgentExistingAction.Issue.blocked }
            try validateAgentExistingTask(mutation, prior: prior, now: now)
            var projected = state(for: mutation)
            let untouched = projected.records.filter { $0.id != prior.id }
            let count = projected.records.count
            try PolicyEngine.apply(Approved(proof, key: keys.service), to: &projected, grants: grants,
                                   key: keys.service, now: now)
            guard projected.records.count == count,
                  projected.record(prior.id)?.revision == prior.revision + 1,
                  projected.record(prior.id)?.current == mutation.data,
                  projected.records.filter({ $0.id != prior.id }) == untouched
                  else { throw AgentExistingAction.Issue.blocked }
            projected.records.removeAll { $0.current?.rules != nil }
            copy.personal = projected
            result = .task(ActionReceipt(mutation, .device))
        } else if let prior = review.project, review.task == nil, review.taskApproval == nil {
            guard !grants.blockedContext.contains(.projects), !grants.blockedWrites.contains(.projects),
                  var board = copy.projectBoard,
                  board.projects.first(where: { $0.id == prior.id }) == prior else { throw AgentExistingAction.Issue.stale }
            let edit = try review.action.projectEdit(prior, selected: candidate.selection)
            let otherProjects = board.projects.filter { $0.id != prior.id }
            try board.change(prior.id, revision: prior.revision, edit: edit, now: now)
            guard let changed = board.projects.first(where: { $0.id == prior.id }),
                  changed.revision == prior.revision + 1,
                  changed.title == prior.title, changed.goal == prior.goal, changed.status == prior.status,
                  changed.created == prior.created, changed.decisions == prior.decisions, changed.files == prior.files,
                  changed.recordIDs == prior.recordIDs, changed.chatIDs == prior.chatIDs,
                  board.projects.filter({ $0.id != prior.id }) == otherProjects
                  else { throw AgentExistingAction.Issue.stale }
            switch review.action {
            case .addProjectStep:
                guard changed.steps.count == prior.steps.count + 1, Array(changed.steps.dropLast()) == prior.steps,
                      let added = changed.steps.last, added.title == review.action.newValue, !added.done
                else { throw AgentExistingAction.Issue.stale }
                result = .projectStep(projectID: prior.id, revision: changed.revision, stepID: added.id, title: added.title)
            case .completeProjectStep(_, let stepTitle):
                var expected = prior.steps
                let matches = expected.indices.filter { expected[$0].title.normalized == stepTitle.normalized }
                guard matches.count == 1, let index = matches.first, !expected[index].done else { throw AgentExistingAction.Issue.stale }
                expected[index].done = true
                guard changed.steps == expected else { throw AgentExistingAction.Issue.stale }
                let completed = expected[index]
                result = .projectStepCompleted(projectID: prior.id, revision: changed.revision, stepID: completed.id, title: completed.title)
            default: throw AgentExistingAction.Issue.invalid
            }
            copy.projectBoard = board
        } else { throw AgentExistingAction.Issue.invalid }
        try persist(copy) // the only actual write, no queue or server call
        generation += 1
        return result
    }

    /// One-use, short-lived review for a bounded device-local creation batch.
    /// No provider gets this capability or any operation/record ID.
    package struct AgentBatchReview: Equatable, Sendable {
        package let id: UUID
        package let operations: [Mutation]
        package let project: AgentProjectTarget?
        package let newProjectTitle: String?
        package let expires: Date
        fileprivate let scope: UUID
        fileprivate let generation: Int
        fileprivate let grants: Grants
    }

    package func prepareAgentBatch(_ steps: [AgentMissionStep], project: AgentProjectTarget?,
                                   newProjectTitle: String? = nil,
                                   confidential: Bool, now: Date = Date()) throws -> AgentBatchReview {
        agentReview = nil
        guard !confidential, !networked, !busy, approval == nil,
              steps.count <= AgentMissionDraft.maximum, !steps.isEmpty || newProjectTitle != nil,
              project == nil || newProjectTitle == nil,
              newProjectTitle.map(AgentMissionDraft.validProjectTitle) ?? true,
              Set(steps.map(\.id)).count == steps.count else { throw DomainError.forbidden }
        let operations = try steps.map { step -> Mutation in
            let draft = try step.draft(grants: grants, now: now)
            return .init(draft.isTask ? .createTask : .remember,
                         data: draft, origin: step.fromModel && step.destination == .task ? .model : .editor)
        }
        let result = AgentBatchReview(id: UUID(), operations: operations, project: project, newProjectTitle: newProjectTitle,
            expires: now.addingTimeInterval(120), scope: navigationIdentity, generation: generation, grants: grants)
        // Dry-run the whole batch against current permissions, schedule and
        // project revision, without touching the actual encrypted replica.
        _ = try projectedAgentBatch(result, now: now)
        agentReview = result
        return result
    }

    package func cancelAgentBatch(_ review: AgentBatchReview? = nil) {
        if review == nil || agentReview == review { agentReview = nil }
    }

    package struct AgentBatchOutcome: Sendable {
        package let receipts: [ActionReceipt]
        package let projectID: UUID?
        package let projectCreated: Bool
    }

    @discardableResult package func confirmAgentBatch(_ review: AgentBatchReview, confidential: Bool,
                                                       now: Date = Date()) throws -> [ActionReceipt] {
        try confirmAgentMission(review, confidential: confidential, now: now).receipts
    }

    /// Distinct entry point for the owner's standing opt-in. Even a model
    /// proposal cannot broaden it to notes, fixed appointments or arbitrary edits.
    @discardableResult package func confirmAutomaticAgentMission(_ review: AgentBatchReview, request: AgentMissionRequest,
                                                                  confidential: Bool, now: Date = Date()) throws -> AgentBatchOutcome {
        guard agentAutoLocalCreation, request.executeRequested,
              review.operations.allSatisfy({ op in
                  guard op.verb == .createTask, let data = op.data, data.isTask,
                        data.booking?.start == nil else { return false }
                  return op.origin != .model || (data.due == nil && data.booking == nil)
              }),
              review.newProjectTitle == nil || AgentMissionDraft.explicitlyRequestsProject(request.goal) else {
            throw DomainError.forbidden
        }
        return try confirmAgentMission(review, confidential: confidential, now: now)
    }

    @discardableResult package func confirmAgentMission(_ review: AgentBatchReview, confidential: Bool,
                                                         now: Date = Date()) throws -> AgentBatchOutcome {
        guard agentReview == review else { throw DomainError.conflict }
        // Consume even on failure. The UI must prepare and review a new batch.
        agentReview = nil
        guard !confidential, !networked, !busy, approval == nil, review.scope == navigationIdentity,
              review.generation == generation, review.grants == grants else { throw DomainError.conflict }
        guard now <= review.expires, now >= review.expires.addingTimeInterval(-120) else { throw DomainError.expired }
        let (copy, projectID) = try projectedAgentBatch(review, now: now)
        // All approved local operations and project links become visible in
        // one sealed atomic file replacement, or none do.
        try persist(copy)
        generation += 1
        return .init(receipts: review.operations.map { ActionReceipt($0, .device) }, projectID: projectID,
                     projectCreated: review.newProjectTitle != nil)
    }

    private func projectedAgentBatch(_ review: AgentBatchReview, now: Date) throws -> (Replica, UUID?) {
        guard review.scope == navigationIdentity, review.grants == grants,
              review.operations.count <= AgentMissionDraft.maximum,
              !review.operations.isEmpty || review.newProjectTitle != nil,
              review.project == nil || review.newProjectTitle == nil else { throw DomainError.forbidden }
        var copy = replica
        var state = copy.personal
        state.records += copy.canonical.records.filter { $0.current?.rules != nil }
        var visible = records
        var targets = Set<UUID>()
        for op in review.operations {
            guard op.verb == .createTask || op.verb == .remember, op.expected == 0,
                  let draft = op.data, draft.sensitivity == .device, draft.audience == nil,
                  !draft.localContext, !draft.done, draft.derivedFrom.isEmpty,
                  draft.booking?.related == nil, draft.booking?.after == nil,
                  draft.kind == .task || draft.kind == .summary,
                  targets.insert(op.target).inserted, !visible.contains(where: { $0.id == op.target }),
                  !isQueued(op.target), grants.permits(op, prior: nil) else { throw DomainError.forbidden }
            guard !visible.contains(where: {
                guard let old = $0.current, old.active else { return false }
                return old.kind == draft.kind && old.text.normalized == draft.text.normalized
            }) else { throw DomainError.duplicate }
            if let due = draft.due, due <= now { throw DomainError.expired }
            if let start = draft.booking?.start, start <= now { throw DomainError.expired }
            try Schedule.validate(op, records: visible, now: now)
            let proof = try PolicyEngine.review(op, snapshot: state, grants: grants, now: now)
            try PolicyEngine.apply(Approved(proof, key: keys.service), to: &state, grants: grants, key: keys.service, now: now)
            guard let created = state.record(op.target) else { throw DomainError.damaged }
            visible.append(created)
        }
        var resolved = review.project
        if let title = review.newProjectTitle {
            guard AgentMissionDraft.validProjectTitle(title) else { throw DomainError.invalid }
            var board = copy.projectBoard ?? ProjectBoard()
            let id = try board.create(title: title, goal: "", now: now)
            resolved = .init(id: id, revision: 1)
            copy.projectBoard = board
        }
        if let target = resolved {
            guard var board = copy.projectBoard,
                  let project = board.projects.first(where: { $0.id == target.id }),
                  project.revision == target.revision,
                  project.recordIDs.count + targets.count <= 100 else { throw DomainError.conflict }
            var rev = target.revision
            for op in review.operations {
                try board.change(target.id, revision: rev, edit: .linkRecord(op.target),
                                 allowedRecords: targets, allowedChats: [], now: now)
                rev += 1
            }
            copy.projectBoard = board
        }
        state.records.removeAll { $0.current?.rules != nil }
        copy.personal = state
        return (copy, resolved?.id)
    }

    package func setAutoArchiveChat(_ enabled: Bool) throws {
        guard !busy, approval == nil else { throw DomainError.pending }
        var copy = replica
        copy.autoArchiveChat = enabled
        try persist(copy)
    }

    package func setAutoRememberOrdinary(_ enabled: Bool) throws {
        guard !busy, approval == nil, !networked else { throw DomainError.pending }
        var copy = replica
        copy.autoRememberOrdinary = enabled
        try persist(copy)
    }

    /// The owner's durable local opt-in authorizes only a new device-only
    /// memory from the exact latest user statement. No remote commit path
    /// or model-supplied mutation is involved. No revisions/deletions.
    @discardableResult package func autoRemember(_ source: String, confidential: Bool, now: Date = Date()) throws -> Bool {
        guard autoRememberOrdinary, !confidential, !networked, !busy, approval == nil,
              let draft = AutomaticMemory.candidate(source, now: now),
              grants.memory, !grants.blockedWrites.contains(draft.category) else { return false }
        return try saveAutomatic(draft, now: now) != nil
    }

    /// The owner's explicit fact wording plus their durable auto-memory
    /// opt-in authorizes a literal local report, including a future plan.
    /// No model invocation, scope expansion, revision or deletion.
    package func autoRememberExplicit(_ source: String, confidential: Bool, now: Date = Date()) throws -> ActionReceipt? {
        guard autoRememberOrdinary, !confidential, !networked, !busy, approval == nil,
              let text = NaturalFactRequest.extract(source), grants.memory else { return nil }
        var draft = Draft(text)
        draft.sensitivity = .device
        draft.localContext = true
        draft.confidence = .reported
        draft.source = "Автопамять · явная точная фраза владельца"
        draft.observed = now
        guard !grants.blockedWrites.contains(draft.category) else { return nil }
        return try saveAutomatic(draft, now: now)
    }

    private func saveAutomatic(_ draft: Draft, now: Date) throws -> ActionReceipt? {
        guard !records.contains(where: {
            $0.current?.kind == draft.kind && $0.current?.text.normalized == draft.text.normalized
        }) else { return nil }
        let op = Mutation(.remember, data: draft, origin: .automaticMemory)
        var projected = state(for: op)
        let proof = try PolicyEngine.review(op, snapshot: projected, grants: grants, now: now)
        try PolicyEngine.apply(Approved(proof, key: keys.service), to: &projected, grants: grants, key: keys.service, now: now)
        projected.records.removeAll { $0.current?.rules != nil }
        var copy = replica
        copy.personal = projected
        try persist(copy)
        generation += 1
        return ActionReceipt(op, .device)
    }

    /// One review/confirmation for the owner's checked import rows. All
    /// accepted rows are staged on a copy and encrypted in one local write.
    /// No server call or model approval; rejected/duplicate rows never replace data.
    package func importMemory(_ selected: [MemoryImportCandidate], confidential: Bool, now: Date = Date()) throws -> MemoryImportResult {
        guard !confidential, !networked, !busy, approval == nil, grants.memory else { throw DomainError.forbidden }
        guard !selected.isEmpty, selected.count <= MemoryImport.candidateLimit,
              Set(selected.map(\.id)).count == selected.count else { throw DomainError.invalid }
        var known = Set(records.compactMap { $0.current?.text.normalized })
        var projected = replica.personal
        projected.records += replica.canonical.records.filter { $0.current?.rules != nil }
        var saved = 0, duplicates = 0
        for candidate in selected {
            let draft = candidate.draft
            guard draft.observed <= now, !grants.blockedWrites.contains(draft.category) else { throw DomainError.forbidden }
            guard known.insert(draft.text.normalized).inserted else { duplicates += 1; continue }
            let op = Mutation(.remember, data: draft, origin: .dialogue)
            let proof = try PolicyEngine.review(op, snapshot: projected, grants: grants, now: now)
            try PolicyEngine.apply(Approved(proof, key: keys.service), to: &projected, grants: grants, key: keys.service, now: now)
            saved += 1
        }
        if saved > 0 {
            projected.records.removeAll { $0.current?.rules != nil }
            var copy = replica
            copy.personal = projected
            try persist(copy)
            generation += 1
        }
        return .init(saved: saved, duplicates: duplicates)
    }

    /// One-time local copies of explicitly selected Todoist tasks.
    /// No account mutation or synchronization, and recurring tasks stay read-only.
    package func copyTodoistTasks(_ selected: [TodoistTask], now: Date = Date()) throws -> MemoryImportResult {
        guard !networked, !busy, approval == nil, grants.tasks else { throw DomainError.forbidden }
        guard !selected.isEmpty, selected.count <= 1000, Set(selected.map(\.id)).count == selected.count else { throw DomainError.invalid }
        var ids = Set(records.compactMap { $0.current?.source })
        var names = Set(records.compactMap { $0.current?.isTask == true ? $0.current?.text.normalized : nil })
        var projected = replica.personal
        projected.records += replica.canonical.records.filter { $0.current?.rules != nil }
        var saved = 0, duplicates = 0
        for task in selected {
            let d = try task.draft(now: now)
            if ids.contains(d.source) || names.contains(d.text.normalized) { duplicates += 1; continue }
            let op = Mutation(.createTask, data: d, origin: .dialogue)
            let proof = try PolicyEngine.review(op, snapshot: projected, grants: grants, now: now)
            try PolicyEngine.apply(Approved(proof, key: keys.service), to: &projected, grants: grants, key: keys.service, now: now)
            ids.insert(d.source); names.insert(d.text.normalized); saved += 1
        }
        if saved > 0 {
            projected.records.removeAll { $0.current?.rules != nil }
            var copy = replica
            copy.personal = projected
            try persist(copy)
            generation += 1
        }
        return .init(saved: saved, duplicates: duplicates)
    }

    package var calendarSelection: [String]? { replica.calendarSelection }

    package func setCalendarSelection(_ ids: [String]?) throws {
        guard !busy, approval == nil else { throw DomainError.pending }
        if let ids {
            guard ids.count <= 256, Set(ids).count == ids.count,
                  ids.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 4096 }) else { throw DomainError.invalid }
        }
        var copy = replica
        copy.calendarSelection = ids?.sorted()
        try persist(copy)
    }

    /// Explicit local one-time copies of selected calendar events. No online
    /// mutation, background sync or memory activation. Scheduling policy is
    /// checked for every item on a staged local snapshot, persisted once.
    package func copyCalendarEvents(_ selected: [CalendarReadRow], now: Date = Date()) throws -> CalendarCopyReport {
        guard !networked, !busy, approval == nil, grants.tasks,
              replica.calendarSelection?.isEmpty == false else { throw DomainError.forbidden }
        guard !selected.isEmpty, selected.count <= 200,
              Set(selected.map(\.id)).count == selected.count else { throw DomainError.invalid }
        var sources = Set(records.compactMap { $0.current?.source })
        var seen = Set<String>()
        var projected = replica.personal
        projected.records += replica.canonical.records.filter { $0.current?.rules != nil }
        var result = CalendarCopyReport()
        for row in selected {
            guard let draft = try? row.localDraft(now: now) else { result.unsupported += 1; continue }
            guard seen.insert(draft.source).inserted, !sources.contains(draft.source) else {
                result.duplicates += 1; continue
            }
            let op = Mutation(.createTask, data: draft, origin: .editor)
            do {
                // Calendar copies must also respect any already visible online
                // bookings; never silently overlap a canonical task.
                let allBookings = projected.records + replica.canonical.records.filter { $0.current?.rules == nil }
                try Schedule.validate(op, records: allBookings, now: now)
                let proof = try PolicyEngine.review(op, snapshot: projected, grants: grants, now: now)
                try PolicyEngine.apply(Approved(proof, key: keys.service), to: &projected, grants: grants, key: keys.service, now: now)
                sources.insert(draft.source)
                result.saved += 1
            } catch DomainError.duplicate { result.duplicates += 1 }
              catch DomainError.collision { result.conflicts += 1 }
              catch DomainError.outside { result.conflicts += 1 }
        }
        if result.saved > 0 {
            projected.records.removeAll { $0.current?.rules != nil }
            var copy = replica
            copy.personal = projected
            try persist(copy)
            generation += 1
        }
        return result
    }

    package func useCloudOnLaunch(_ enabled: Bool) throws {
        guard !busy else { throw DomainError.pending }
        var copy = replica
        copy.autoConnect = enabled
        if enabled { copy.preferred = Mode.cloud.rawValue }
        try persist(copy)
    }

    package func allow(_ grants: Grants) throws {
        guard !busy else { throw DomainError.pending }
        var copy = replica
        copy.grants = grants
        try persist(copy)
        generation += 1
    }

    package func isQueued(_ id: UUID) -> Bool { queue.contains { $0.operation.target == id } }

    package func record(_ id: UUID) -> Record? { records.first { $0.id == id } }

    // Only confirmed, fresh server data or device records can personalize an inference.
    package var usableRecords: [Record] {
        UsableEvidence.rows(records, owner: keys.owner, queued: Set(queue.map { $0.operation.target }),
                            grants: grants, connected: connected, now: Date())
    }

    /// Read-only, exact-text handoff candidates. No account API or model
    /// request; ordinary data must already have the exact destination grant.
    package func reviewedContextCandidates(scope: ReviewedContextScope, query: String,
                                            confidential: Bool, now: Date = Date()) -> [ReviewedContextCandidate] {
        guard !confidential, !networked, !busy, approval == nil,
              scope.profile == navigationIdentity else { return [] }
        return ReviewedContextHandoff.candidates(records: records, owner: keys.owner,
            queued: Set(queue.map { $0.operation.target }), grants: grants, connected: connected,
            scope: scope, query: query, now: now)
    }

    package func prepareReviewedContext(scope: ReviewedContextScope, query: String,
            selected: [ReviewedContextCandidate], summary: String, question: String,
            confidential: Bool, now: Date = Date()) throws -> ReviewedContextPreview {
        guard !confidential, !networked, !busy, approval == nil, scope.profile == navigationIdentity else {
            throw ReviewedContextError.unavailable
        }
        return try ReviewedContextHandoff.prepare(scope: scope, query: query, selected: selected,
            visible: reviewedContextCandidates(scope: scope, query: query, confidential: confidential, now: now),
            summary: summary, question: question, generation: generation, now: now)
    }

    package func validatesReviewedContext(_ preview: ReviewedContextPreview, scope: ReviewedContextScope,
            confidential: Bool, now: Date = Date()) -> Bool {
        guard !confidential, !networked, !busy, approval == nil, scope.profile == navigationIdentity else { return false }
        return ReviewedContextHandoff.stillValid(preview, scope: scope,
            visible: reviewedContextCandidates(scope: scope, query: preview.query, confidential: confidential, now: now),
            generation: generation, now: now)
    }

    /// Confirmed local records for conversational tools. No cloud audience
    /// is needed to show the owner's data on their own Mac. Completed tasks
    /// may be reopened, but never include an unconfirmed pending version.
    package func operationalRecords(confidential: Bool, now: Date = Date()) -> [Record] {
        let all = records
        guard all.allSatisfy({ $0.owner == keys.owner }),
              Set(all.map(\.id)).count == all.count else { return [] }
        let queued = Set(queue.map { $0.operation.target })
        func permitted(_ row: Record) -> Bool {
            guard let d = row.current, (d.isTask ? grants.tasks : grants.memory),
                  !grants.blockedContext.contains(d.category), !queued.contains(row.id),
                  !confidential || d.sensitivity == .device else { return false }
            return true
        }
        let permittedRows = all.filter(permitted)
        let active = UsableEvidence.rows(permittedRows, owner: keys.owner, queued: queued, grants: grants,
                                         connected: connected, now: now)
        let done = all.filter { row in
            guard permitted(row), let d = row.current, d.isTask, d.done,
                  d.confidence != .outdated, d.confidence != .disputed,
                  d.review.map({ $0 > now }) ?? true, d.derivedFrom.isEmpty,
                  d.booking?.related == nil, connected || d.sensitivity == .device,
                  (try? d.validate()) != nil else { return false }
            return true
        }
        return active + done
    }

    /// Dry-run only: profile-scoped, encrypted, no live file or model access.
    package func engineeringHost(confidential: Bool) throws -> EngineeringDryRunHost {
        guard !confidential, !networked, !busy, approval == nil else { throw DomainError.forbidden }
        if let localEngineeringHost { return localEngineeringHost }
        let storage = EncryptedEngineeringStorage(directory: cache.deletingLastPathComponent().appendingPathComponent("engineering-v1", isDirectory: true), keys: keys)
        let host = EngineeringDryRunHost(repository: storage)
        localEngineeringHost = host
        return host
    }

    /// Local observation dashboard; no connector, model or scheduler dependency.
    package var localObservationAvailable: Bool { !networked && !busy && approval == nil && grants.tasks }

    /// Observation-specific defense against another running copy changing
    /// the profile's grants/records. A stale regular Workspace cannot use its
    /// cached authorization for observation, even if its own journal is current.
    private func requireCurrentObservationProfile() throws {
        do {
            try WorkspaceReplicaGate.locked(directory: cache.deletingLastPathComponent()) {
                guard try WorkspaceReplicaGate.read(cache) == persistedReplicaData else {
                    throw ObservationIssue.staleGrant
                }
            }
        } catch let issue as ObservationIssue { throw issue }
        catch { throw ObservationIssue.storage }
    }

    private var observationRevision: ObservationProfileRevision { .init(sealed: persistedReplicaData) }

    private var observationProfileCurrent: Bool {
        do { try requireCurrentObservationProfile(); return true }
        catch { return false }
    }

    private func observationHost() throws -> LocalObservationHost {
        guard !networked else { throw ObservationIssue.denied }
        try requireCurrentObservationProfile()
        if let localObservationHost { return localObservationHost }
        let host = try LocalObservationHost(directory: cache.deletingLastPathComponent(), keys: keys)
        localObservationHost = host
        return host
    }

    package func localObservationPage(confidential: Bool, now: Date = Date()) async throws -> LocalObservationPage {
        guard !confidential, !networked else { throw ObservationIssue.denied }
        let version = generation
        let host = try observationHost()
        let journal = try await host.service.checkedSnapshot()
        try requireCurrentObservationProfile()
        let status = journal.statuses.first { $0.scope == host.scope } ??
            .init(scope: host.scope, health: .disabled, lastAttempt: nil, failures: 0)
        guard generation == version, !Task.isCancelled else { throw ObservationIssue.staleGrant }
        // Display retained events only when their exact current permitted
        // metadata still matches. Viewing cannot ingest or update the journal.
        var entries: [ObservationJournalEntry] = []
        if status.health != .disabled && localObservationAvailable {
            let permitted = Set(try host.project(operationalRecords(confidential: false, now: now), now: now).map(\.id))
            entries = journal.entries.filter { $0.event.scope == host.scope && permitted.contains($0.event.id) }
        }
        let full = AttentionEngine().evaluate(entries.map(\.event), now: now)
        let pending = Set(entries.filter { !$0.acknowledged }.map { $0.event.id })
        let attention = AttentionAssessment(groups: full.groups.filter { !pending.isDisjoint(with: $0.eventIDs) },
            processedIDs: pending)
        return .init(grant: journal.grants.first { $0.scope == host.scope }, status: status, entries: entries, attention: attention,
            profile: navigationIdentity, generation: version)
    }

    package func localObservationCurrent(_ page: LocalObservationPage, confidential: Bool) -> Bool {
        !confidential && !networked && page.profile == navigationIdentity && page.generation == generation &&
            observationProfileCurrent
    }

    package func enableLocalObservation(confidential: Bool) async throws {
        let revision = observationRevision
        guard !confidential, localObservationAvailable else { throw ObservationIssue.denied }
        let host = try observationHost()
        let journal = try await host.service.checkedSnapshot()
        try requireCurrentObservationProfile()
        if !journal.grants.contains(where: { $0.scope == host.scope }) {
            _ = try await host.service.enable(scope: host.scope, kinds: LocalObservationHost.kinds, profileRevision: revision)
            try requireCurrentObservationProfile()
        }
    }

    package func disableLocalObservation(confidential: Bool) async throws {
        let revision = observationRevision
        guard !confidential, !networked else { throw ObservationIssue.denied }
        let host = try observationHost()
        try await host.service.disable(scope: host.scope, profileRevision: revision)
        try requireCurrentObservationProfile()
    }

    package func refreshLocalObservation(confidential: Bool, now: Date = Date()) async throws -> ObservationReceipt {
        let revision = observationRevision
        guard !confidential, localObservationAvailable else { throw ObservationIssue.denied }
        let version = generation
        let host = try observationHost()
        let journal = try await host.service.checkedSnapshot()
        try requireCurrentObservationProfile()
        guard let grant = journal.grants.first(where: { $0.scope == host.scope }),
              localObservationAvailable, generation == version, !Task.isCancelled else { throw ObservationIssue.denied }
        // Called by explicit manual refresh or the owner-authorized
        // foreground-only scheduler. No model or connector is accessed.
        let events = try host.project(operationalRecords(confidential: false, now: now), now: now)
        try Task.checkCancellation()
        let result = try await host.service.replaceLocalTasks(events, grant: grant, now: now, profileRevision: revision)
        try requireCurrentObservationProfile()
        try Task.checkCancellation()
        guard generation == version, localObservationAvailable else { throw ObservationIssue.staleGrant }
        return result
    }

    package func acknowledgeLocalObservation(_ ids: Set<UUID>, page: LocalObservationPage,
                                               confidential: Bool) async throws {
        let revision = observationRevision
        guard localObservationAvailable, localObservationCurrent(page, confidential: confidential),
              ids.isSubset(of: Set(page.pending.map { $0.event.id })) else { throw ObservationIssue.denied }
        let host = try observationHost()
        guard let grant = page.grant, grant.scope == page.status.scope else { throw ObservationIssue.denied }
        try await host.service.acknowledge(ids, grant: grant, profileRevision: revision)
        try requireCurrentObservationProfile()
    }

    /// Connection-bound cache observation requires both the existing exact
    /// read grant and a separate explicit observation grant. Only trusted UI
    /// passes a digest of its live credential/selected calendars; no network.
    package func canObserveCache(_ source: ObservationCacheSource, binding: String,
                                 confidential: Bool) -> Bool {
        !confidential && !networked && !busy && approval == nil && observationProfileCurrent &&
            agentServiceReadGrants.contains { $0.matches(source.readSource, binding: binding) }
    }

    package func observationCacheOverview(confidential: Bool) async throws -> [ObservationCacheOverview] {
        guard !confidential, !networked else { throw ObservationIssue.denied }
        let host = try observationHost()
        let journal = try await host.service.checkedSnapshot()
        try requireCurrentObservationProfile()
        return ObservationCacheSource.allCases.map { source in
            let grant = agentServiceReadGrants.first { $0.source == source.readSource }
            let exact = grant.map { host.cacheScope(source, binding: $0.binding) }
            let active = journal.grants.first { $0.scope.source == source.source }
            let status = journal.statuses.first { $0.scope == exact }
            return .init(source: source, enabled: active != nil, readPermissionExists: exact != nil && active?.scope == exact,
                         lastReviewedSnapshot: status?.lastAttempt)
        }
    }

    package func enableObservationCache(_ source: ObservationCacheSource, binding: String,
                                        confidential: Bool) async throws {
        let revision = observationRevision
        guard canObserveCache(source, binding: binding, confidential: confidential) else { throw ObservationIssue.denied }
        let host = try observationHost()
        _ = try await host.service.enableCache(scope: host.cacheScope(source, binding: binding), kinds: source.kinds, profileRevision: revision)
        try requireCurrentObservationProfile()
    }

    package func disableObservationCache(_ source: ObservationCacheSource, confidential: Bool) async throws {
        let revision = observationRevision
        guard !confidential, !networked else { throw ObservationIssue.denied }
        let host = try observationHost()
        try await host.service.disableCache(source: source.source, profileRevision: revision)
        try requireCurrentObservationProfile()
    }

    package func observationCachePage(_ source: ObservationCacheSource, binding: String,
           cache: ObservationCache?, confidential: Bool, now: Date = Date()) async throws -> ObservationCachePage {
        guard canObserveCache(source, binding: binding, confidential: confidential) else { throw ObservationIssue.denied }
        let version = generation, host = try observationHost()
        let scope = host.cacheScope(source, binding: binding)
        let journal = try await host.service.checkedSnapshot()
        try requireCurrentObservationProfile()
        let status = journal.statuses.first { $0.scope == scope } ??
            .init(scope: scope, health: .disabled, lastAttempt: nil, failures: 0)
        guard generation == version, canObserveCache(source, binding: binding, confidential: confidential),
              !Task.isCancelled else { throw ObservationIssue.staleGrant }
        // Only currently present, freshly verified, unchanged cache rows are
        // visible. Stale or revoked snapshots restore no source details.
        var entries: [ObservationJournalEntry] = []
        let fresh = cache?.source == source && cache?.fresh(now: now) == true
        if let cache, fresh, status.health != .disabled {
            let ids = Set(try host.projectCache(cache, binding: binding, now: now).map(\.id))
            entries = journal.entries.filter { $0.event.scope == scope && ids.contains($0.event.id) }
        }
        let full = AttentionEngine().evaluate(entries.map(\.event), now: now)
        let pending = Set(entries.filter { !$0.acknowledged }.map { $0.event.id })
        let attention = AttentionAssessment(groups: full.groups.filter { !pending.isDisjoint(with: $0.eventIDs) }, processedIDs: pending)
        return .init(grant: journal.grants.first { $0.scope == scope }, source: source, status: status, entries: entries, attention: attention,
            partial: cache?.partial ?? false, cacheFresh: fresh, profile: navigationIdentity, generation: version)
    }

    package func refreshObservationCache(_ cache: ObservationCache, binding: String,
                      confidential: Bool, now: Date = Date(), expectedGrantGeneration: UUID? = nil) async throws -> ObservationReceipt {
        let revision = observationRevision
        let source = cache.source
        guard canObserveCache(source, binding: binding, confidential: confidential) else { throw ObservationIssue.denied }
        let version = generation, host = try observationHost()
        let scope = host.cacheScope(source, binding: binding)
        let journal = try await host.service.checkedSnapshot()
        try requireCurrentObservationProfile()
        guard let grant = journal.grants.first(where: { $0.scope == scope }),
              (expectedGrantGeneration == nil || expectedGrantGeneration == grant.generation),
              generation == version, canObserveCache(source, binding: binding, confidential: confidential),
              !Task.isCancelled else { throw ObservationIssue.denied }
        let events = try host.projectCache(cache, binding: binding, now: now)
        try Task.checkCancellation()
        let receipt = try await host.service.replaceCacheSnapshot(events, grant: grant, now: now, profileRevision: revision)
        try requireCurrentObservationProfile()
        guard generation == version, !Task.isCancelled, canObserveCache(source, binding: binding, confidential: confidential) else { throw ObservationIssue.staleGrant }
        return receipt
    }

    package func acknowledgeObservationCache(_ ids: Set<UUID>, page: ObservationCachePage, binding: String,
                         cache: ObservationCache, confidential: Bool, now: Date = Date()) async throws {
        let revision = observationRevision
        guard page.profile == navigationIdentity, page.generation == generation, page.source == cache.source,
              canObserveCache(cache.source, binding: binding, confidential: confidential),
              cache.fresh(now: now), ids.isSubset(of: Set(page.pending.map { $0.event.id })) else { throw ObservationIssue.denied }
        let host = try observationHost()
        let permitted = Set(try host.projectCache(cache, binding: binding, now: now).map(\.id))
        guard page.status.scope == host.cacheScope(cache.source, binding: binding), ids.isSubset(of: permitted) else { throw ObservationIssue.denied }
        guard let grant = page.grant, grant.scope == page.status.scope else { throw ObservationIssue.denied }
        try await host.service.acknowledge(ids, grant: grant, profileRevision: revision)
        try requireCurrentObservationProfile()
    }

    /// GitHub is a distinct, owner-entered public cache, not an authenticated
    /// account connector. Only an explicit UI fetch can create its transient
    /// cache. These methods do not perform network work or expose it to models.
    package func githubObservationAvailable(confidential: Bool) -> Bool {
        !confidential && !networked && !busy && approval == nil && observationProfileCurrent
    }

    package func githubObservationPage(_ snapshot: GitHubPublicSnapshot, confidential: Bool,
                                       now: Date = Date()) async throws -> GitHubObservationPage {
        guard githubObservationAvailable(confidential: confidential) else { throw ObservationIssue.denied }
        let version = generation, host = try observationHost()
        let scope = host.githubScope(snapshot)
        let journal = try await host.service.checkedSnapshot()
        try requireCurrentObservationProfile()
        let status = journal.statuses.first { $0.scope == scope } ??
            .init(scope: scope, health: .disabled, lastAttempt: nil, failures: 0)
        guard generation == version, !Task.isCancelled,
              githubObservationAvailable(confidential: confidential) else { throw ObservationIssue.staleGrant }
        var entries: [ObservationJournalEntry] = []
        if status.health != .disabled, snapshot.fresh(now: now) {
            let permitted = Set(try host.projectGitHub(snapshot, now: now).map(\.id))
            entries = journal.entries.filter { $0.event.scope == scope && permitted.contains($0.event.id) }
        }
        let full = AttentionEngine().evaluate(entries.map(\.event), now: now)
        let pending = Set(entries.filter { !$0.acknowledged }.map { $0.event.id })
        let attention = AttentionAssessment(groups: full.groups.filter { !pending.isDisjoint(with: $0.eventIDs) }, processedIDs: pending)
        return .init(grant: journal.grants.first { $0.scope == scope }, status: status, entries: entries, attention: attention, profile: navigationIdentity, generation: version)
    }

    package func enableGitHubObservation(_ snapshot: GitHubPublicSnapshot, confidential: Bool, now: Date = Date()) async throws {
        let revision = observationRevision
        guard githubObservationAvailable(confidential: confidential), snapshot.fresh(now: now) else { throw ObservationIssue.denied }
        let host = try observationHost()
        _ = try await host.service.enableCache(scope: host.githubScope(snapshot), kinds: LocalObservationHost.githubKinds, profileRevision: revision)
        try requireCurrentObservationProfile()
    }

    package func disableGitHubObservation(confidential: Bool) async throws {
        let revision = observationRevision
        guard !confidential, !networked else { throw ObservationIssue.denied }
        let host = try observationHost()
        try await host.service.disableCache(source: .github, profileRevision: revision)
        try requireCurrentObservationProfile()
    }

    package func refreshGitHubObservation(_ snapshot: GitHubPublicSnapshot, confidential: Bool,
                                          now: Date = Date()) async throws -> ObservationReceipt {
        let revision = observationRevision
        guard githubObservationAvailable(confidential: confidential), snapshot.fresh(now: now) else { throw ObservationIssue.denied }
        let version = generation, host = try observationHost()
        let scope = host.githubScope(snapshot)
        let journal = try await host.service.checkedSnapshot()
        try requireCurrentObservationProfile()
        guard let grant = journal.grants.first(where: { $0.scope == scope }), generation == version,
              !Task.isCancelled, githubObservationAvailable(confidential: confidential) else { throw ObservationIssue.denied }
        let events = try host.projectGitHub(snapshot, now: now)
        try Task.checkCancellation()
        let result = try await host.service.replaceCacheSnapshot(events, grant: grant, now: now, profileRevision: revision)
        try requireCurrentObservationProfile()
        guard generation == version, githubObservationAvailable(confidential: confidential), !Task.isCancelled else { throw ObservationIssue.staleGrant }
        return result
    }

    package func acknowledgeGitHubObservation(_ ids: Set<UUID>, page: GitHubObservationPage, snapshot: GitHubPublicSnapshot,
          confidential: Bool, now: Date = Date()) async throws {
        let revision = observationRevision
        guard githubObservationAvailable(confidential: confidential), page.profile == navigationIdentity,
              page.generation == generation, snapshot.fresh(now: now),
              ids.isSubset(of: Set(page.pending.map { $0.event.id })) else { throw ObservationIssue.denied }
        let host = try observationHost()
        guard page.status.scope == host.githubScope(snapshot),
              ids.isSubset(of: Set(try host.projectGitHub(snapshot, now: now).map(\.id))) else { throw ObservationIssue.denied }
        guard let grant = page.grant, grant.scope == page.status.scope else { throw ObservationIssue.denied }
        try await host.service.acknowledge(ids, grant: grant, profileRevision: revision)
        try requireCurrentObservationProfile()
    }

    /// Local study, diary and goals observation shares existing confirmed
    /// record/category authorization. It is not LMS access, a wearable, a
    /// health inference, an external account connector or an LLM tool.
    package func domainObservationAllowed(_ source: DomainObservationSource, confidential: Bool) -> Bool {
        !confidential && !networked && !busy && approval == nil && grants.memory && observationProfileCurrent &&
            !source.categories.subtracting(grants.blockedContext).isEmpty
    }

    private func domainObservationInput(_ source: DomainObservationSource, now: Date) -> (rows: [Record], goals: [GoalReview.Goal], available: Bool) {
        guard records.allSatisfy({ $0.owner == keys.owner }),
              Set(records.map(\.id)).count == records.count else { return ([], [], false) }

        if source == .goals {
            // Use existing goal review policy, with stricter categories for
            // this specific source. No access to personal/financial goals.
            var scoped = grants
            scoped.blockedContext.formUnion(Set(MemoryCategory.allCases).subtracting(source.categories))
            let review = GoalReview.make(records, owner: keys.owner, grants: scoped,
                queued: Set(queue.map { $0.operation.target }), connected: connected, confidential: false, now: now)
            let goals = review.goals.filter { $0.record.updated <= now && ($0.record.current.map { source.categories.contains($0.category) } ?? false) }
            return ([], goals, connected || !goals.isEmpty)
        }
        let rows = operationalRecords(confidential: false, now: now).filter {
            guard let d = $0.current, source.categories.contains(d.category), d.observed <= now, $0.updated <= now else { return false }
            return source == .university ? d.kind == .course && d.course != nil : d.kind == .workout && d.training != nil
        }
        return (rows, [], connected || !rows.isEmpty)
    }

    package func domainObservationPage(_ source: DomainObservationSource, confidential: Bool,
                                       now: Date = Date()) async throws -> DomainObservationPage {
        guard !confidential, !networked else { throw ObservationIssue.denied }
        let version = generation, host = try observationHost()
        let scope = host.domainScope(source)
        let journal = try await host.service.checkedSnapshot()
        try requireCurrentObservationProfile()
        let status = journal.statuses.first { $0.scope == scope } ??
            .init(scope: scope, health: .disabled, lastAttempt: nil, failures: 0)
        guard generation == version, !Task.isCancelled else { throw ObservationIssue.staleGrant }
        let allowed = domainObservationAllowed(source, confidential: confidential)
        var entries: [ObservationJournalEntry] = []
        var available: Bool?
        if status.health != .disabled && allowed {
            let input = domainObservationInput(source, now: now)
            available = input.available
            if input.available {
                let current = Set(try host.projectDomain(source, records: input.rows, goals: input.goals, now: now).map(\.id))
                entries = journal.entries.filter { $0.event.scope == scope && current.contains($0.event.id) }
            }
        }
        let full = AttentionEngine().evaluate(entries.map(\.event), now: now)
        let pending = Set(entries.filter { !$0.acknowledged }.map { $0.event.id })
        let attention = AttentionAssessment(groups: full.groups.filter { !pending.isDisjoint(with: $0.eventIDs) }, processedIDs: pending)
        return .init(grant: journal.grants.first { $0.scope == scope }, source: source, status: status, allowed: allowed, dataAvailable: available,
                     entries: entries, attention: attention, profile: navigationIdentity, generation: version)
    }

    package func domainObservationCurrent(_ page: DomainObservationPage, confidential: Bool) -> Bool {
        !confidential && !networked && page.profile == navigationIdentity && page.generation == generation &&
            observationProfileCurrent
    }

    package func enableDomainObservation(_ source: DomainObservationSource, confidential: Bool) async throws {
        let revision = observationRevision
        guard domainObservationAllowed(source, confidential: confidential) else { throw ObservationIssue.denied }
        let host = try observationHost()
        _ = try await host.service.enableCache(scope: host.domainScope(source), kinds: source.kinds, profileRevision: revision)
        try requireCurrentObservationProfile()
    }

    package func disableDomainObservation(_ source: DomainObservationSource, confidential: Bool) async throws {
        let revision = observationRevision
        guard !confidential, !networked else { throw ObservationIssue.denied }
        let host = try observationHost()
        try await host.service.disableCache(source: source.source, profileRevision: revision)
        try requireCurrentObservationProfile()
    }

    package func refreshDomainObservation(_ source: DomainObservationSource, confidential: Bool,
                                          now: Date = Date()) async throws -> ObservationReceipt {
        let revision = observationRevision
        guard domainObservationAllowed(source, confidential: confidential) else { throw ObservationIssue.denied }
        let version = generation, host = try observationHost()
        let journal = try await host.service.checkedSnapshot()
        try requireCurrentObservationProfile()
        guard let grant = journal.grants.first(where: { $0.scope == host.domainScope(source) }),
              generation == version, !Task.isCancelled,
              domainObservationAllowed(source, confidential: confidential) else { throw ObservationIssue.denied }
        let input = domainObservationInput(source, now: now)
        guard input.available else { throw ObservationIssue.denied }
        let events = try host.projectDomain(source, records: input.rows, goals: input.goals, now: now)
        try Task.checkCancellation()
        let result = try await host.service.replaceCacheSnapshot(events, grant: grant, now: now, profileRevision: revision)
        try requireCurrentObservationProfile()
        guard generation == version, domainObservationAllowed(source, confidential: confidential), !Task.isCancelled
        else { throw ObservationIssue.staleGrant }
        return result
    }

    package func acknowledgeDomainObservation(_ ids: Set<UUID>, page: DomainObservationPage, confidential: Bool,
                                              now: Date = Date()) async throws {
        let revision = observationRevision
        let source = page.source
        guard page.profile == navigationIdentity, page.generation == generation,
              domainObservationAllowed(source, confidential: confidential),
              ids.isSubset(of: Set(page.pending.map { $0.event.id })) else { throw ObservationIssue.denied }
        let host = try observationHost(), input = domainObservationInput(source, now: now)
        guard input.available, page.status.scope == host.domainScope(source),
              ids.isSubset(of: Set(try host.projectDomain(source, records: input.rows, goals: input.goals, now: now).map(\.id)))
        else { throw ObservationIssue.denied }
        guard let grant = page.grant, grant.scope == page.status.scope else { throw ObservationIssue.denied }
        try await host.service.acknowledge(ids, grant: grant, profileRevision: revision)
        try requireCurrentObservationProfile()
    }

    /// Manual work-category timer only. No OS observer, app activation
    /// metadata or content. The explicit Save button is the only persistence
    /// authority; the last saved aggregate replaces the previous aggregate.
    package func manualActivityAllowed(confidential: Bool) -> Bool {
        !confidential && !networked && !busy && approval == nil && grants.memory && observationProfileCurrent &&
            !grants.blockedContext.contains(.routine)
    }

    package func savedManualActivity(confidential: Bool) async throws -> SavedManualActivityDigest? {
        guard manualActivityAllowed(confidential: confidential) else { throw ObservationIssue.denied }
        let version = generation, host = try observationHost()
        let journal = try await host.service.checkedSnapshot()
        try requireCurrentObservationProfile()
        guard generation == version, !Task.isCancelled,
              manualActivityAllowed(confidential: confidential) else { throw ObservationIssue.staleGrant }
        guard let entry = journal.entries.first(where: { $0.event.scope == host.manualActivityScope }),
              let digest = entry.event.activityDigest, digest.valid else { return nil }
        return .init(digest: digest, capturedAt: entry.event.observedAt)
    }

    package func saveManualActivity(_ digest: WorkActivityDigest, session: UUID, capturedAt: Date,
                                    confidential: Bool, now: Date = Date()) async throws {
        let revision = observationRevision
        guard manualActivityAllowed(confidential: confidential), capturedAt <= now, digest.valid,
              ObservationEvent.validDate(now) else { throw ObservationIssue.denied }
        let version = generation, host = try observationHost()
        let grant = try await host.service.enableCache(scope: host.manualActivityScope, kinds: [.activity], profileRevision: revision)
        try requireCurrentObservationProfile()
        guard generation == version, !Task.isCancelled,
              manualActivityAllowed(confidential: confidential) else { throw ObservationIssue.staleGrant }
        let event = try host.manualActivityEvent(digest, session: session, capturedAt: capturedAt)
        _ = try await host.service.replaceCacheSnapshot([event], grant: grant, now: now, profileRevision: revision)
        try requireCurrentObservationProfile()
        guard generation == version, !Task.isCancelled,
              manualActivityAllowed(confidential: confidential) else { throw ObservationIssue.staleGrant }
    }

    package func clearManualActivity(confidential: Bool) async throws {
        let revision = observationRevision
        guard !confidential, !networked else { throw ObservationIssue.denied }
        let host = try observationHost()
        try await host.service.disableCache(source: .macActivity, profileRevision: revision)
        try requireCurrentObservationProfile()
    }

    /// Metadata-only access to the already saved ordinary local archive.
    /// No reliable archive topic classification: any category restriction
    /// closes this source rather than reading or guessing conversation text.
    package func dialogueObservationAllowed(confidential: Bool) -> Bool {
        !confidential && !networked && !busy && approval == nil && grants.memory && grants.blockedContext.isEmpty && observationProfileCurrent
    }

    package func dialogueObservationPage(confidential: Bool, now: Date = Date()) async throws -> DialogueObservationPage {
        guard !confidential, !networked else { throw ObservationIssue.denied }
        let version = generation, epoch = dialogueObservationEpoch, host = try observationHost()
        try requireCurrentObservationProfile()
        let journal = try await host.service.checkedSnapshot()
        guard generation == version, dialogueObservationEpoch == epoch, !Task.isCancelled else { throw ObservationIssue.staleGrant }
        try requireCurrentObservationProfile()
        let scope = host.dialogueScope
        let grant = journal.grants.first { $0.scope == scope }
        let status = journal.statuses.first { $0.scope == scope } ??
            .init(scope: scope, health: .disabled, lastAttempt: nil, failures: 0)
        let allowed = dialogueObservationAllowed(confidential: confidential)
        var entries: [ObservationJournalEntry] = []
        if grant != nil, allowed {
            let metadata = (replica.history ?? []).map(\.dialogueObservationMetadata)
            let permitted = Set(try host.projectDialogue(metadata, now: now).map(\.id))
            entries = journal.entries.filter { $0.event.scope == scope && permitted.contains($0.event.id) }
        }
        return .init(grant: grant, status: status, allowed: allowed, entries: entries,
            profile: navigationIdentity, generation: version, archiveEpoch: epoch)
    }
    package func dialogueObservationCurrent(_ page: DialogueObservationPage, confidential: Bool) -> Bool {
        !confidential && !networked && page.profile == navigationIdentity && page.generation == generation &&
            page.archiveEpoch == dialogueObservationEpoch && observationProfileCurrent
    }
    package func enableDialogueObservation(confidential: Bool) async throws {
        let revision = observationRevision
        guard dialogueObservationAllowed(confidential: confidential) else { throw ObservationIssue.denied }
        let version = generation, epoch = dialogueObservationEpoch, host = try observationHost()
        try requireCurrentObservationProfile()
        let journal = try await host.service.checkedSnapshot()
        guard generation == version, dialogueObservationEpoch == epoch, !Task.isCancelled,
              dialogueObservationAllowed(confidential: confidential) else { throw ObservationIssue.staleGrant }
        try requireCurrentObservationProfile()
        if !journal.grants.contains(where: { $0.scope == host.dialogueScope }) {
            _ = try await host.service.enable(scope: host.dialogueScope, kinds: [.dialogue], profileRevision: revision)
        }
        guard generation == version, dialogueObservationEpoch == epoch, !Task.isCancelled,
              dialogueObservationAllowed(confidential: confidential) else { throw ObservationIssue.staleGrant }
        try requireCurrentObservationProfile()
    }
    package func disableDialogueObservation(confidential: Bool) async throws {
        let revision = observationRevision
        guard !confidential, !networked else { throw ObservationIssue.denied }
        let host = try observationHost()
        try await host.service.disable(scope: host.dialogueScope, profileRevision: revision)
        try requireCurrentObservationProfile()
    }
    package func refreshDialogueObservation(confidential: Bool, now: Date = Date()) async throws -> ObservationReceipt {
        let revision = observationRevision
        guard dialogueObservationAllowed(confidential: confidential) else { throw ObservationIssue.denied }
        let version = generation, epoch = dialogueObservationEpoch, host = try observationHost()
        try requireCurrentObservationProfile()
        let journal = try await host.service.checkedSnapshot()
        guard let grant = journal.grants.first(where: { $0.scope == host.dialogueScope }),
              generation == version, dialogueObservationEpoch == epoch, !Task.isCancelled,
              dialogueObservationAllowed(confidential: confidential) else { throw ObservationIssue.denied }
        try requireCurrentObservationProfile()
        let metadata = (replica.history ?? []).map(\.dialogueObservationMetadata)
        let events = try host.projectDialogue(metadata, now: now)
        try Task.checkCancellation()
        let result = try await host.service.replaceCacheSnapshot(events, grant: grant, now: now, profileRevision: revision)
        guard generation == version, dialogueObservationEpoch == epoch, !Task.isCancelled,
              dialogueObservationAllowed(confidential: confidential) else { throw ObservationIssue.staleGrant }
        try requireCurrentObservationProfile()
        return result
    }
    package func acknowledgeDialogueObservation(_ ids: Set<UUID>, page: DialogueObservationPage, confidential: Bool,
                                                now: Date = Date()) async throws {
        let revision = observationRevision
        guard dialogueObservationAllowed(confidential: confidential), dialogueObservationCurrent(page, confidential: confidential),
              ids.isSubset(of: Set(page.pending.map { $0.event.id })), let grant = page.grant else { throw ObservationIssue.denied }
        let host = try observationHost()
        try requireCurrentObservationProfile()
        let metadata = (replica.history ?? []).map(\.dialogueObservationMetadata)
        let allowed = Set(try host.projectDialogue(metadata, now: now).map(\.id))
        guard grant.scope == host.dialogueScope, ids.isSubset(of: allowed) else { throw ObservationIssue.denied }
        try Task.checkCancellation()
        try await host.service.acknowledge(ids, grant: grant, profileRevision: revision)
        guard dialogueObservationCurrent(page, confidential: confidential), !Task.isCancelled else { throw ObservationIssue.staleGrant }
        try requireCurrentObservationProfile()
    }

    // Explicit, local metadata import: no reads of phone or bank accounts.
    package func manualObservationAllowed(confidential: Bool) -> Bool {
        !confidential && !networked && !busy && approval == nil && grants.memory &&
            grants.blockedContext.isEmpty && observationProfileCurrent
    }

    package func manualObservationPage(_ source: ManualObservationSource, confidential: Bool) async throws -> ManualObservationPage {
        guard manualObservationAllowed(confidential: confidential) else { throw ObservationIssue.denied }
        let version = generation, profile = navigationIdentity, host = try observationHost()
        let journal = try await host.service.checkedSnapshot()
        guard generation == version, navigationIdentity == profile, !Task.isCancelled,
              manualObservationAllowed(confidential: confidential) else { throw ObservationIssue.staleGrant }
        let scope = host.manualImportScope(source)
        return .init(source: source, grant: journal.grants.first { $0.scope == scope },
            entries: journal.entries.filter { $0.event.scope == scope }, profile: profile, generation: version)
    }

    package func manualObservationCurrent(_ page: ManualObservationPage, confidential: Bool) -> Bool {
        page.generation == generation && page.profile == navigationIdentity &&
            manualObservationAllowed(confidential: confidential)
    }

    package func enableManualObservation(_ source: ManualObservationSource, confidential: Bool) async throws {
        let revision = observationRevision
        guard manualObservationAllowed(confidential: confidential) else { throw ObservationIssue.denied }
        let version = generation, host = try observationHost(), scope = host.manualImportScope(source)
        let journal = try await host.service.checkedSnapshot()
        guard generation == version, !Task.isCancelled,
              manualObservationAllowed(confidential: confidential) else { throw ObservationIssue.staleGrant }
        if !journal.grants.contains(where: { $0.scope == scope }) {
            _ = try await host.service.enable(scope: scope, kinds: source.kinds, profileRevision: revision)
        }
    }

    package func disableManualObservation(_ source: ManualObservationSource, confidential: Bool) async throws {
        let revision = observationRevision
        guard !confidential, !networked else { throw ObservationIssue.denied }
        let host = try observationHost()
        try Task.checkCancellation()
        try await host.service.disable(scope: host.manualImportScope(source), profileRevision: revision)
    }

    package func importManualObservation(_ preview: ManualObservationImport, page: ManualObservationPage,
        confidential: Bool, now: Date = Date()) async throws -> ObservationReceipt {
        let revision = observationRevision
        guard page.source == preview.source, manualObservationCurrent(page, confidential: confidential),
              let grant = page.grant else { throw ObservationIssue.denied }
        let host = try observationHost()
        guard grant.scope == host.manualImportScope(preview.source), grant.allowedKinds == preview.source.kinds,
              ObservationEvent.validDate(now) else { throw ObservationIssue.denied }
        try Task.checkCancellation()
        let events = try host.projectManualImport(preview, now: now)
        let receipt = try await host.service.ingest(events, grant: grant, now: now, profileRevision: revision)
        guard !Task.isCancelled, manualObservationCurrent(page, confidential: confidential) else { throw ObservationIssue.staleGrant }
        return receipt
    }

    package func acknowledgeManualObservation(_ ids: Set<UUID>, page: ManualObservationPage, confidential: Bool) async throws {
        let revision = observationRevision
        guard manualObservationCurrent(page, confidential: confidential), let grant = page.grant,
              ids.isSubset(of: Set(page.pending.map { $0.event.id })) else { throw ObservationIssue.denied }
        let host = try observationHost()
        guard grant.scope == host.manualImportScope(page.source) else { throw ObservationIssue.denied }
        try Task.checkCancellation()
        try await host.service.acknowledge(ids, grant: grant, profileRevision: revision)
    }

    /// Only pending manually imported dates, never deadlines of already-existing tasks.
    package func manualDeadlineTaskPreview(_ row: ObservationJournalEntry, page: ManualObservationPage,
        confidential: Bool) -> ManualDeadlineTaskPreview? {
        guard manualObservationCurrent(page, confidential: confidential), grants.tasks, grants.blockedWrites.isEmpty,
              let grant = page.grant, page.pending.contains(row), !row.acknowledged,
              row.event.scope.source == page.source.source,
              (replica.manualDeadlineTaskLinks ?? [:]).count < 4096,
              replica.manualDeadlineTaskLinks?[row.event.subject] == nil else { return nil }
        guard let preview = try? ManualDeadlineTaskPreview(event: row.event, grant: grant,
            profile: navigationIdentity, generation: generation),
              let draft = try? preview.draft(now: Date()), !grants.blockedWrites.contains(draft.category) else { return nil }
        return preview
    }

    /// The caller's exact displayed preview is separately confirmed. Journal
    /// and replica writers share one inode lock; validate current journal
    /// without releasing it, then persist task + opaque dedup linkage together.
    /// No journal ACK, connector, model or external effect.
    package func createManualDeadlineTask(_ preview: ManualDeadlineTaskPreview, ownerConfirmed: Bool,
        confidential: Bool, now: Date = Date()) throws -> ActionReceipt {
        guard ownerConfirmed, manualObservationAllowed(confidential: confidential), grants.tasks, grants.blockedWrites.isEmpty,
              preview.profile == navigationIdentity, preview.generation == generation,
              !Task.isCancelled else { throw ObservationIssue.denied }
        let source: ManualObservationSource = preview.event.scope.source == .finance ? .finance : .mobile
        let host = try observationHost()
        guard host.manualImportScope(source) == preview.grant.scope,
              preview.grant.allowedKinds == source.kinds else { throw ObservationIssue.denied }
        let expected = try ManualDeadlineTaskPreview(event: preview.event, grant: preview.grant,
            profile: navigationIdentity, generation: generation)
        guard expected == preview else { throw ObservationIssue.denied }
        let draft = try preview.draft(now: now)
        guard !grants.blockedWrites.contains(draft.category) else { throw ObservationIssue.denied }
        let directory = cache.deletingLastPathComponent()
        let storage = EncryptedObservationStorage(directory: directory, keys: keys, requiresProfileRevision: true)
        return try WorkspaceReplicaGate.locked(directory: directory) {
            guard try WorkspaceReplicaGate.read(cache) == persistedReplicaData,
                  !Task.isCancelled else { throw ObservationIssue.staleGrant }
            try storage.validatePendingDeadlineWhileLocked(preview.event, grant: preview.grant)
            var links = replica.manualDeadlineTaskLinks ?? [:]
            guard links[preview.event.subject] == nil else { throw ObservationIssue.duplicateConflict }
            guard links.count < 4096 else { throw ObservationIssue.capacity }
            let op = Mutation(.createTask, data: draft, origin: .editor)
            var projected = state(for: op)
            let proof = try PolicyEngine.review(op, snapshot: projected, grants: grants, now: now)
            try PolicyEngine.apply(Approved(proof, key: keys.service), to: &projected, grants: grants, key: keys.service, now: now)
            projected.records.removeAll { $0.current?.rules != nil }
            links[preview.event.subject] = op.target
            var copy = replica
            copy.personal = projected
            copy.manualDeadlineTaskLinks = links
            try writeReplicaLocked(copy)
            generation += 1
            return ActionReceipt(op, .device)
        }
    }

    /// Snapshot bound to this live Workspace, permission state and generation.
    /// No source-navigation capability or external mail is persisted.
    package struct MorningBriefingPage: Sendable {
        package let brief: MorningBriefing
        package let profile: UUID
        package let confidential: Bool
        fileprivate let deviceOnly: Bool
        fileprivate let generation: Int
        fileprivate let grants: Grants
    }

    package func morningBriefing(confidential: Bool, now: Date = Date()) -> MorningBriefingPage {
        let deviceOnly = confidential || !connected
        let selectable = !busy && approval == nil
        let visible = selectable ? operationalRecords(confidential: confidential, now: now) : []
        let checkpoint = deviceOnly ? replica.morningBriefingDevice : replica.morningBriefingFull
        let hasTasks = selectable && grants.tasks &&
            (connected || visible.contains { $0.current?.isTask == true })
        let hasMemory = selectable && grants.memory &&
            (connected || visible.contains { $0.current?.isTask == false })
        return .init(brief: MorningBriefing.make(visible, taskDataAvailable: hasTasks,
            memoryDataAvailable: hasMemory, deviceOnly: deviceOnly,
            previous: checkpoint?.date(for: grants, now: now), now: now),
            profile: navigationIdentity, confidential: confidential, deviceOnly: deviceOnly,
            generation: generation, grants: grants)
    }

    package func isMorningBriefingCurrent(_ page: MorningBriefingPage, confidential: Bool) -> Bool {
        !busy && approval == nil && page.profile == navigationIdentity &&
            page.confidential == confidential && page.deviceOnly == (confidential || !connected) &&
            page.generation == generation && page.grants == grants
    }

    /// Mark only the version of the page the owner actually opened. A stale
    /// profile, revoked scope or overlapping clock cannot advance the cursor.
    package func markMorningBriefingViewed(_ page: MorningBriefingPage, confidential: Bool,
                                          now: Date = Date()) throws {
        guard isMorningBriefingCurrent(page, confidential: confidential), page.brief.available,
              page.brief.date <= now, page.brief.date.timeIntervalSince1970.isFinite else {
            throw DomainError.unavailable
        }
        let current = page.deviceOnly ? replica.morningBriefingDevice : replica.morningBriefingFull
        if let prior = current, prior.grants == grants,
           prior.viewedAt >= page.brief.date { return }
        let checkpoint = MorningBriefing.Checkpoint(viewedAt: page.brief.date, grants: grants)
        var copy = replica
        if page.deviceOnly { copy.morningBriefingDevice = checkpoint }
        else { copy.morningBriefingFull = checkpoint }
        try persist(copy)
    }

    package func dayBrief(confidential: Bool, now: Date = Date()) -> DayBrief {
        let visible = operationalRecords(confidential: confidential, now: now)
        return DayBrief.make(visible, available: connected || !visible.isEmpty, now: now)
    }

    package func taskTriage(confidential: Bool = false, now: Date = Date()) -> TaskTriage {
        TaskTriage.make(records, owner: keys.owner, grants: grants,
                        queued: Set(queue.map { $0.operation.target }), connected: connected,
                        confidential: confidential, now: now)
    }

    package func goalReview(confidential: Bool = false, now: Date = Date()) -> GoalReview {
        GoalReview.make(records, owner: keys.owner, grants: grants,
                        queued: Set(queue.map { $0.operation.target }), connected: connected,
                        confidential: confidential, now: now)
    }

    package func moduleReview(confidential: Bool = false, now: Date = Date()) -> ModuleReviewScope {
        ModuleReviewScope.make(records, owner: keys.owner, grants: grants,
                               queued: Set(queue.map { $0.operation.target }), connected: connected,
                               confidential: confidential, now: now)
    }

    package func weekReview(confidential: Bool = false, now: Date = Date()) -> WeekReview {
        WeekReview.make(records, owner: keys.owner, grants: grants,
                        queued: Set(queue.map { $0.operation.target }), connected: connected,
                        confidential: confidential, now: now)
    }

    package var automationRules: [LocalAutomationRule] {
        (replica.automationSchedule ?? LocalAutomationSchedule()).rules
    }

    package func configureAutomation(_ kind: LocalAutomationKind, settings: LocalAutomationSettings,
                                     now: Date = Date()) throws {
        guard !networked, !busy, approval == nil else { throw DomainError.forbidden }
        var state = replica.automationSchedule ?? LocalAutomationSchedule()
        let previous = state
        try state.configure(kind, settings, now: now)
        guard previous != state else { return }
        var copy = replica
        copy.automationSchedule = state
        do { try persist(copy); automationIssue = nil }
        catch { automationIssue = .storage; throw error }
    }

    /// The heartbeat performs synchronous, deterministic local reads only.
    /// No server refresh, mutation, model, notification, or external connector.
    /// The slot record and result become visible together after persistence.
    @discardableResult package func runDueAutomations(confidential: Bool, now: Date = Date()) throws -> Int {
        guard !confidential, !networked, !busy, approval == nil else { return 0 }
        guard var state = replica.automationSchedule else { return 0 }
        let due = state.due(now: now)
        guard !due.isEmpty else { return 0 }
        let rows = records, visible = operationalRecords(confidential: false, now: now)
        let queued = Set(queue.map(\.operation.target)), permissions = grants
        for (kind, slot) in due {
            let result = LocalAutomationReports.calculate(kind, visible: visible, allRows: rows, owner: keys.owner,
                grants: permissions, queued: queued, connected: connected, now: now)
            try state.record(kind, result: result, slot: slot, now: now)
        }
        var copy = replica
        copy.automationSchedule = state
        do { try persist(copy); automationIssue = nil }
        catch { automationIssue = .storage; throw error }
        return due.count
    }

    private func state(for op: Mutation) -> Snapshot {
        if replica.personal.record(op.target) != nil || op.data?.sensitivity == .device {
            // Day limits apply on this Mac as well. The server never receives a device-only block.
            var state = replica.personal
            state.records += replica.canonical.records.filter { $0.current?.rules != nil }
            return state
        }
        return replica.canonical
    }

    private func reviewMutation(_ op: Mutation, now: Date) throws -> Approval {
        guard !isQueued(op.target), !queue.contains(where: {
            $0.operation.data?.derivedFrom.contains(op.target) == true || $0.operation.data?.booking?.related == op.target ||
                $0.operation.data?.booking?.after == op.target
        }) else { throw DomainError.pending }
        if let data = op.data {
            guard !data.derivedFrom.contains(where: isQueued), data.booking?.related.map(isQueued) != true,
                  data.booking?.after.map(isQueued) != true
            else { throw DomainError.pending }
            if op.verb.creating, records.contains(where: { $0.id == op.target }) { throw DomainError.conflict }
        }
        try Schedule.validate(op, records: records, now: now)
        return try PolicyEngine.review(op, snapshot: state(for: op), grants: grants, now: now)
    }

    @discardableResult package func propose(_ op: Mutation, now: Date = Date()) throws -> Approval {
        guard !busy, approval == nil else { throw DomainError.pending }
        do {
            let proposal = try reviewMutation(op, now: now)
            approval = proposal
            return proposal
        } catch {
            try note(op, .denied)
            throw error
        }
    }

    /// The exact checkbox on the owner's local task list is its own consent.
    /// No generic mutation, model plan, remote workspace or implicit dependent
    /// invalidation can use this entry point. The normal signed commit and
    /// receipt pipeline is still authoritative; never publish a review sheet.
    package enum DirectTaskCompletion: Equatable, Sendable {
        case confirmed(ActionReceipt)
        case queued
    }

    package func changeTaskCompletionFromOwnerClick(_ displayed: Record, scope: UUID,
                                                     confidential: Bool, now: Date = Date()) async throws -> DirectTaskCompletion {
        guard !networked, scope == navigationIdentity, grants.tasks,
              !busy, approval == nil else { throw DomainError.forbidden }
        guard let live = record(displayed.id), live == displayed, live.owner == keys.owner,
              var data = live.current, data.isTask, !isQueued(live.id),
              !grants.blockedContext.contains(data.category),
              !confidential || data.sensitivity == .device else { throw DomainError.conflict }
        guard connected || data.sensitivity == .device else { throw DomainError.unavailable }
        guard !records.contains(where: { $0.id != live.id && $0.current?.derivedFrom.contains(live.id) == true })
        else { throw DomainError.dependency }
        if !data.done {
            guard let item = taskTriage(confidential: confidential, now: now).items.first(where: { $0.record == live }),
                  !item.blocked else { throw DomainError.dependency }
        }
        data.done.toggle()
        data.audience = nil // preserve the normal manual edit's cloud-revocation behavior
        let op = Mutation(.editTask, data: data, existing: live, origin: .editor)
        let proof: Approval
        do {
            proof = try reviewMutation(op, now: now)
            guard proof.dependentCount == 0 else { throw DomainError.dependency }
        } catch {
            try note(op, .denied)
            throw error
        }
        receipt = nil
        let delivery = try await commitReviewed(proof, replacement: nil, now: now)
        if delivery == .queued { return .queued }
        guard let receipt, receipt.operation == op.id, receipt.target == live.id,
              receipt.revision == live.revision + 1, receipt.verb == .editTask, receipt.delivery == delivery,
              let saved = record(live.id), saved.revision == receipt.revision, saved.current == data
        else { throw DomainError.conflict }
        return .confirmed(receipt)
    }

    // A replacement is only offered after receipt lookup and a revision check. Cancelling leaves the queue intact.
    package func reconsider(_ id: UUID, now: Date = Date()) throws {
        guard connected, !busy, approval == nil,
              let item = queue.first(where: { $0.id == id }),
              item.issue == .expired || item.issue == .forbidden else { throw DomainError.pending }
        let op = item.operation
        guard (record(op.target)?.revision ?? 0) == op.expected else { throw DomainError.conflict }
        try Schedule.validate(op, records: records, now: now)
        let proposal = try PolicyEngine.review(op, snapshot: replica.canonical, grants: grants, now: now)
        replacing = id
        approval = proposal
    }

    private func note(_ op: Mutation, _ outcome: Outcome) throws {
        var copy = replica
        copy.log(op, outcome)
        try persist(copy)
    }

    package func cancel() throws {
        guard let approval else { return }
        self.approval = nil
        replacing = nil
        try note(approval.operation, .cancelled)
    }

    @discardableResult package func confirm(_ input: Approval, now: Date = Date()) async throws -> Delivery {
        receipt = nil
        guard let expected = approval, !busy else { throw DomainError.forbidden }
        approval = nil
        let replacement = replacing
        replacing = nil
        let op = expected.operation
        guard expected == input else { try note(op, .denied); throw DomainError.forbidden }
        return try await commitReviewed(expected, replacement: replacement, now: now)
    }

    private func commitReviewed(_ expected: Approval, replacement: UUID?, now: Date) async throws -> Delivery {
        guard !busy, approval == nil else { throw DomainError.pending }
        let op = expected.operation
        let signed = try Approved(expected, key: keys.service)
        var projected = state(for: op)
        do {
            try Schedule.validate(op, records: records, now: now)
            try PolicyEngine.apply(signed, to: &projected, grants: grants, key: keys.service, now: now)
        } catch {
            try note(op, error as? DomainError == .expired ? .expired : .denied)
            throw error
        }
        generation += 1
        defer { search.invalidate(usableRecords) }
        var copy = replica
        if replica.personal.record(op.target) != nil || op.data?.sensitivity == .device {
            projected.records.removeAll { $0.current?.rules != nil }
            copy.personal = projected
            try persist(copy)
            receipt = ActionReceipt(op, .device)
            return .device
        }

        // Persist intent before IPC. A lost response is resolved by receipt, never by inventing success.
        if copy.pending.isEmpty { copy.baseline = copy.canonical }
        if let replacement { copy.pending.removeAll { $0.id == replacement } }
        guard copy.pending.count < 100 else { throw DomainError.limit }
        copy.pending.append(PendingWrite(proof: signed))
        copy.log(op, .pending)
        let oldCursor = copy.canonical.cursor
        copy.canonical = projected
        copy.canonical.cursor = oldCursor
        copy.canonical.events = replica.canonical.events
        try persist(copy)
        guard connected else { return .queued }
        await sync(submit: true, only: op.id)
        if let queued = queue.first(where: { $0.id == op.id }) {
            if let issue = queued.issue { throw issue }
            return .queued
        }
        receipt = ActionReceipt(op, .saved)
        return .saved
    }

    package func offline() async {
        guard !busy else { return }
        connected = false
        await server.disconnect()
        generation += 1
    }

    private func send(_ route: Request.Route) async throws -> Response {
        await server.expect(epoch: replica.epoch)
        await server.configure(grants)
        let response = try await server.call(route)
        if let error = response.issue { throw error }
        return response
    }

    private func expectedProof(_ item: PendingWrite) throws -> CommitProof {
        let tag = try networked ? RemoteOperation.digest(item.operation) : keys.service.fingerprint(item.operation)
        return CommitProof(item.id, tag)
    }

    private func confirmed(_ reply: Response, expected: CommitProof) throws -> Bool {
        if reply.committed == false && reply.proof == nil { return false }
        guard reply.committed == true, reply.proof == expected, reply.epoch != nil,
              replica.epoch == nil || reply.epoch == replica.epoch else { throw DomainError.damaged }
        return true
    }

    private func wasCommitted(_ item: PendingWrite) async throws -> Bool {
        let proof = try expectedProof(item)
        return try confirmed(await send(.receipt(item.id, tag: proof.digest)), expected: proof)
    }

    private func pull(full: Bool = false) async throws -> (Snapshot, UUID?, Int) {
        let baseline = replica.pending.isEmpty ? replica.canonical : replica.baseline
        let since = (full || replica.epoch == nil) ? 0 : (baseline?.cursor ?? 0)
        let reply = try await send(.changes(since: since))
        guard (replica.epoch == nil || replica.epoch == reply.epoch),
              !networked || reply.epoch != nil else { throw DomainError.epoch }
        guard var fresh = reply.snapshot, fresh.owner == keys.owner, fresh.cursor >= cursor,
              fresh.records.count <= 2000, Set(fresh.records.map(\.id)).count == fresh.records.count,
              fresh.records.allSatisfy({ row in
                  row.owner == keys.owner && row.cursor > since && row.cursor <= fresh.cursor &&
                  row.revision > 0 && row.revision <= row.cursor &&
                  row.history.allSatisfy { $0.data.sensitivity != .device }
              }), fresh.cursor == since || fresh.records.contains(where: { $0.cursor == fresh.cursor })
        else { throw DomainError.damaged }
        let count = fresh.records.count
        if let baseline, since > 0 {
            let changes = Dictionary(uniqueKeysWithValues: fresh.records.map { ($0.id, $0) })
            for prior in baseline.records {
                if let update = changes[prior.id] {
                    guard !prior.deleted, update.revision > prior.revision else { throw DomainError.damaged }
                } else { fresh.records.append(prior) }
            }
        }
        guard fresh.records.count <= 2000,
              Set(replica.personal.records.map(\.id)).isDisjoint(with: fresh.records.map(\.id))
        else { throw DomainError.conflict }
        return (fresh, reply.epoch, count)
    }

    // An ordinary refresh checks receipts only. Sending queued writes requires an explicit sync.
    package func sync(submit: Bool = false, only: UUID? = nil, now: Date = Date()) async {
        guard !busy, approval == nil else { return }
        busy = true
        defer { busy = false }
        do {
            // Bind an empty network replica before its first receipt lookup. Never rebind an old queue.
            if replica.epoch == nil && !queue.isEmpty {
                let (base, epoch, _) = try await pull(full: true)
                var bound = replica
                bound.epoch = epoch
                bound.baseline = base
                try persist(bound)
            }
            var copy = replica
            var acknowledged = [Mutation]()
            var remaining: [PendingWrite] = []
            for var item in copy.pending {
                do {
                    if try await wasCommitted(item) { acknowledged.append(item.operation); continue }
                    // Never replay an operation already refused, even if rights were later restored.
                    if item.issue == nil {
                        guard copy.grants.permits(item.operation, prior: nil) else { throw DomainError.forbidden }
                        try item.proof.approval.checkTime(now)
                        if submit && (only == nil || only == item.id) {
                            if !copy.personal.records.isEmpty {
                                try Schedule.validate(item.operation, records: records, now: now)
                            }
                            let reply = try await send(.commit(item.proof))
                            guard try confirmed(reply, expected: expectedProof(item)) else { throw DomainError.unavailable }
                            acknowledged.append(item.operation)
                            continue
                        }
                    }
                } catch let reason as DomainError where [.conflict, .expired, .forbidden, .duplicate, .invalid, .limit, .fixed, .collision, .outside, .dependency].contains(reason) {
                    if item.issue != reason {
                        copy.log(item.operation, reason == .conflict ? .conflict : reason == .expired ? .expired : .denied)
                    }
                    item.issue = reason
                }
                remaining.append(item)
            }
            let (base, epoch, count) = try await pull()
            // The receipt binds the full mutation even if a later edit already superseded it.
            // Never compare against the optimistic overlay or silently accept stale projections.
            for op in acknowledged {
                guard let row = base.record(op.target), row.revision > op.expected,
                      op.verb.deleting ? row.deleted : (row.deleted && row.revision > op.expected + 1) || row.history.contains(where: {
                          $0.number == op.expected + 1 && $0.data == op.data && $0.origin == op.origin
                      }) else { throw DomainError.damaged }
            }
            copy.epoch = epoch
            copy.baseline = remaining.isEmpty ? nil : base
            var fresh = base
            let changed = fresh.cursor != copy.canonical.cursor || copy.pending.count != remaining.count
            overlay(&remaining, on: &fresh, now: now, copy: &copy)
            copy.pending = remaining
            copy.canonical = fresh
            copy.lastSync = Date()
            try persist(copy)
            receivedRows = count
            if changed || !connected || !remaining.isEmpty { generation += 1 }
            issue = nil
            connected = true
        } catch {
            issue = error as? DomainError ?? .unavailable
            let wasConnected = connected
            connected = false
            if wasConnected { generation += 1 }
        }
    }

    private func overlay(_ remaining: inout [PendingWrite], on fresh: inout Snapshot, now: Date, copy: inout Replica) {
        for i in remaining.indices {
            let op = remaining[i].operation
            let before = remaining[i].issue
            let base = fresh.record(op.target)?.revision ?? 0
            if base != op.expected { remaining[i].issue = .conflict }
            if remaining[i].issue == nil {
                do {
                    let head = fresh.cursor, log = fresh.events
                    try Schedule.validate(op, records: fresh.records + copy.personal.records, now: now)
                    try PolicyEngine.apply(remaining[i].proof, to: &fresh, grants: grants,
                                           key: keys.service, now: now)
                    fresh.cursor = head
                    fresh.events = log
                } catch let reason as DomainError {
                    remaining[i].issue = reason
                } catch { remaining[i].issue = .invalid }
            }
            if before != remaining[i].issue {
                let result: Outcome = remaining[i].issue == .conflict ? .conflict :
                    remaining[i].issue == .expired ? .expired : .denied
                copy.log(op, result)
            }
        }
    }

    package func discard(_ id: UUID) async throws {
        guard !busy, approval == nil, connected, let item = queue.first(where: { $0.id == id }) else { throw DomainError.unavailable }
        busy = true
        defer { busy = false }
        let applied: Bool
        do { applied = try await wasCommitted(item) }
        catch DomainError.conflict { applied = false }
        let (snapshot, epoch, count) = try await pull(full: true)
        var base = snapshot
        var copy = replica
        var remaining = queue.filter { $0.id != id }
        copy.baseline = remaining.isEmpty ? nil : base
        copy.epoch = epoch
        receivedRows = count
        overlay(&remaining, on: &base, now: Date(), copy: &copy)
        copy.pending = remaining
        copy.canonical = base
        if !applied { copy.log(item.operation, .discarded) }
        try persist(copy)
        generation += 1
    }

    package func backup() async throws {
        guard connected, queue.isEmpty, !busy else { throw DomainError.pending }
        busy = true
        defer { busy = false }
        guard try await send(.backup).committed == true else { throw DomainError.storage }
    }

    package func verifiedBackupCount() async throws -> Int {
        let snapshot = try await checkedBackup()
        return snapshot.records.filter { !$0.deleted }.count
    }

    private func checkedBackup() async throws -> Snapshot {
        guard connected, queue.isEmpty, !busy, approval == nil else { throw DomainError.pending }
        busy = true
        defer { busy = false }
        guard let snapshot = try await send(.previewBackup).snapshot, snapshot.owner == keys.owner else {
            throw DomainError.damaged
        }
        return snapshot
    }

    package func recoveryCandidates() async throws -> [Draft] {
        let snapshot = try await checkedBackup()
        // Never overwrite active records, re-use tombstoned IDs or re-create a stale dependency.
        return try snapshot.records.compactMap { row in
            guard row.owner == keys.owner, record(row.id) == nil, var draft = row.current,
                  draft.derivedFrom.isEmpty, draft.booking?.related == nil, draft.booking?.after == nil else { return nil }
            draft.audience = nil
            draft.localContext = false
            try draft.validate()
            return draft
        }
    }

    package var workPairPersistenceEnabled: Bool { replica.workPairPersistence == true }

    package func savedWorkPair(confidential: Bool, now: Date = Date()) -> WorkPairArchive? {
        guard !confidential, !networked, workPairPersistenceEnabled,
              let archive = replica.workPairArchive, archive.valid, archive.saved <= now, archive.expires > now
        else { return nil }
        return archive
    }

    /// The binding is keyed by this profile and never reusable as a credential.
    /// No API call, authentication or Free-tier confirmation is performed.
    package func workPairGeminiAuthorization(_ apiKey: String, confidential: Bool) throws -> WorkPairGeminiAuthorization {
        guard !confidential, !networked, !busy, approval == nil,
              GeminiProbe.isValidKey(apiKey) else { throw DomainError.forbidden }
        return WorkPairGeminiAuthorization(profile: navigationIdentity, key: apiKey, proof: WorkPairCredentialProof.make(apiKey,
            scopedKey: keys.scoped("work-pair.gemini-proof.v1")))
    }

    /// Separate OpenRouter archive audience proof. No provider request, raw
    /// key persistence or authority to call a model is implied.
    package func workPairOpenRouterAuthorization(_ apiKey: String, lane: String,
                                                 confidential: Bool) throws -> WorkPairOpenRouterAuthorization {
        guard !confidential, !networked, !busy, approval == nil,
              ["A", "B"].contains(lane), OpenRouterProvider.isValidKey(apiKey) else { throw DomainError.forbidden }
        return WorkPairOpenRouterAuthorization(profile: navigationIdentity, lane: lane, key: apiKey,
            proof: WorkPairCredentialProof.makeOpenRouter(apiKey, lane: lane,
                scopedKey: keys.scoped("work-pair.openrouter-proof.v2")))
    }

    package func setWorkPairPersistence(_ enabled: Bool, confidential: Bool) throws {
        guard !confidential, !networked, !busy, approval == nil else { throw DomainError.forbidden }
        var copy = replica
        copy.workPairPersistence = enabled
        if !enabled { copy.workPairArchive = nil }
        try persist(copy)
    }

    package func saveWorkPair(_ archive: WorkPairArchive, profile: UUID, confidential: Bool, now: Date = Date()) throws {
        guard profile == navigationIdentity, !confidential, !networked, workPairPersistenceEnabled,
              !busy, approval == nil else { throw DomainError.forbidden }
        guard archive.valid, archive.saved <= now, archive.expires > now,
              try Codec.encode(archive).count <= 1_500_000 else { throw DomainError.limit }
        if let existing = replica.workPairArchive {
            guard existing.saved <= now else { throw DomainError.conflict }
            if existing.expires > now && existing.sameContent(as: archive) { return }
        }
        var copy = replica
        copy.workPairArchive = archive
        try persist(copy)
    }

    package func history(for chat: Dialogue, confidential: Bool, now: Date = Date()) -> [SavedDialogue] {
        guard !confidential else { return [] }
        let audience = chat.registration
        guard chat.provider.capabilities.mode != .openrouter || audience != nil else { return [] }
        return (replica.history ?? []).filter {
            $0.mode == chat.provider.capabilities.mode.rawValue && $0.audience == audience && $0.expires > now
        }
    }

    package func archive(_ chat: Dialogue, confidential: Bool, now: Date = Date()) throws {
        guard !busy, approval == nil else { throw DomainError.pending }
        try updateArchive(chat, confidential: confidential, now: now, duplicateIsError: true)
    }

    // Explicit opt-in; archive updated in place for one in-memory conversation.
    // No implicit replay, external sync or attachment to provider requests.
    package func autoArchive(_ chat: Dialogue, confidential: Bool, now: Date = Date()) throws {
        guard autoArchiveChat, !confidential, !busy, approval == nil,
              !SavedDialogue.stored(chat, confidential: confidential).isEmpty else { return }
        try updateArchive(chat, confidential: confidential, now: now, duplicateIsError: false)
    }

    private func updateArchive(_ chat: Dialogue, confidential: Bool, now: Date, duplicateIsError: Bool) throws {
        var copy = replica
        let all = (copy.history ?? []).filter { $0.expires > now }
        let existing = all.first { $0.id == chat.conversationID }
        if let existing, !history(for: chat, confidential: confidential, now: now).contains(where: { $0.id == existing.id && $0.canResume(with: chat) }) {
            throw DomainError.forbidden
        }
        var entry = try SavedDialogue(dialogue: chat, confidential: confidential, now: now, id: chat.conversationID,
                                      title: existing?.displayTitle)
        if chat.restoredTemporary, let existing { entry = entry.preservingArchivedLocalOnly(from: existing) }
        if let existing, entry.sameText(as: existing) {
            if duplicateIsError { throw DomainError.duplicate }
            return
        }
        // Never overwrite another conversation. Existing expired ids are not reused.
        let kept = all.filter { $0.id != entry.id }
        let updated = [entry] + kept
        guard updated.count <= 20, try Codec.encode(updated).count <= 4_000_000 else { throw DomainError.limit }
        copy.history = updated
        try persist(copy)
    }

    package func renameDialogue(_ id: UUID, name: String, chat: Dialogue, confidential: Bool, now: Date = Date()) throws {
        guard !busy, approval == nil,
              let entry = history(for: chat, confidential: confidential, now: now).first(where: { $0.id == id })
        else { throw DomainError.forbidden }
        var copy = replica
        guard let index = copy.history?.firstIndex(where: { $0.id == id }) else { throw DomainError.missing }
        copy.history?[index] = try entry.renamed(name)
        try persist(copy)
    }

    package func resumeDialogue(_ id: UUID, chat: Dialogue, confidential: Bool, now: Date = Date()) throws {
        guard !busy, approval == nil, !confidential,
              let entry = history(for: chat, confidential: confidential, now: now).first(where: { $0.id == id })
        else { throw DomainError.forbidden }
        try chat.resume(entry, now: now)
    }

    package func removeDialogue(_ id: UUID, chat: Dialogue, confidential: Bool) throws {
        guard !busy, approval == nil, history(for: chat, confidential: confidential).contains(where: { $0.id == id })
        else { throw DomainError.forbidden }
        var copy = replica
        copy.history?.removeAll { $0.id == id }
        try persist(copy)
    }

    // Encrypted single-device export. Import yields candidates for individual review, never writes directly.
    package struct ExportItem: Codable, Identifiable {
        package let id: UUID
        package let revision: Int
        package let draft: Draft
    }
    private struct Profile: Codable { let owner: UUID; let format: Int; let items: [ExportItem] }
    private var file: URL { cache.deletingLastPathComponent().appendingPathComponent("profile.mainprofile") }
    package func exportProfile() throws {
        guard connected, queue.isEmpty, !busy else { throw DomainError.pending }
        let items = records.compactMap { row -> ExportItem? in
            guard var draft = row.current, !draft.isTask, draft.derivedFrom.isEmpty else { return nil }
            draft.audience = nil
            return ExportItem(id: row.id, revision: row.revision, draft: draft)
        }
        let profile = Profile(owner: keys.owner, format: 2, items: items)
        try ProtectedFiles.write(try cipher.seal(profile, context: "profile.v2"), to: file)
    }
    package func readProfile() async throws -> [ExportItem] {
        guard !busy, approval == nil, connected, queue.isEmpty else { throw DomainError.pending }
        await sync()
        guard connected, queue.isEmpty else { throw DomainError.unavailable }
        let bytes = try Data(contentsOf: file)
        guard bytes.count <= 16_777_216 else { throw DomainError.limit }
        // v1 lacked stable IDs. Unverifiable archives cannot be used to mint fresh records.
        let profile = try cipher.open(Profile.self, bytes, context: "profile.v2")
        guard profile.owner == keys.owner, profile.format == 2, profile.items.count <= 2000 else { throw DomainError.invalid }
        let live = Dictionary(grouping: records, by: \.id)
        return try profile.items.compactMap { item in
            guard let row = live[item.id]?.first, row.revision == item.revision, var d = row.current,
                  !d.isTask, d.derivedFrom.isEmpty else { return nil }
            d.audience = nil
            guard d == item.draft else { return nil }
            try d.validate()
            return item
        }
    }
}

extension Workspace {
    /// Profile-bound local state. Share the replica directory lock and check
    /// both snapshots to reject stale grants and competing writers.
    func intelligenceState(replacing previous: M9State? = nil, with next: M9State? = nil) throws -> M9State {
        guard !networked, !busy, approval == nil else { throw DomainError.forbidden }
        let root = cache.deletingLastPathComponent()
        let url = root.appendingPathComponent("intelligence-v1.sealed")
        let seal = Cipher(keys.scoped("intelligence.v1"), label: "m9")
        return try WorkspaceReplicaGate.locked(directory: root) {
            guard try WorkspaceReplicaGate.read(cache) == persistedReplicaData else { throw DomainError.conflict }
            let bytes = try WorkspaceReplicaGate.read(url, maxBytes: 512_000)
            let current = try bytes.map { try seal.open(M9State.self, $0, context: keys.owner.uuidString) } ?? M9State()
            guard current.version == 1 else { throw DomainError.damaged }
            guard var next else { return current }
            guard previous?.revision == current.revision else { throw DomainError.conflict }
            next.revision = UUID()
            let data = try seal.seal(next, context: keys.owner.uuidString)
            guard data.count <= 512_000 else { throw DomainError.limit }
            try ProtectedFiles.write(data, to: url)
            return next
        }
    }
}
