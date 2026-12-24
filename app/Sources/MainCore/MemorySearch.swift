import Accelerate
import Foundation
import MainDomain

// A workspace owns a single volatile index. It is not part of Replica, backup,
// export, server storage, logs, or the provider's conversation history.
@MainActor package final class MemorySearch {
    static let tag = "embeddinggemma:300m"
    static let digest = "85462619ee721b466c5927d109d4cb765861907d5417b9109caebc4e614679f1"
    static let dimension = 768
    // Bound a single request on CPU-only machines without prolonging the
    // existing 15-second deadline or postponing the authorization recheck.
    static let documentBatchSize = 4
    static let documentPrefix = "title: none | text: "
    static let queryPrefix = "task: search result | query: "
    private let http: any Transport
    private var epoch = UUID()
    private var scope: Scope?
    private var expiration: Task<Void, Never>?
    private var tokens = [UUID: SearchTerms]()
    private var vectors = [UUID: [Float]]()
    private(set) var usedVectors = false
    var indexed: Int { vectors.count }

    private struct Scope: Equatable {
        let owner: UUID
        let mode: Mode
        let audience: String?
        let session: UUID?
    }

    // Revision plus value protects against reusing an ID after a database rollback.
    private struct Stamp: Equatable {
        let version: Int
        let draft: Draft
    }
    private var stamps = [UUID: Stamp]()

    private func prune(_ rows: [(Record, Draft)]) {
        let live = Dictionary(uniqueKeysWithValues: rows.map { ($0.0.id, Stamp(version: $0.0.revision, draft: $0.1)) })
        let removed = stamps.keys.filter { stamps[$0] != live[$0] }
        for id in removed {
            tokens[id] = nil
            vectors[id] = nil
        }
        stamps = live
    }

    func invalidate(_ records: @autoclosure () -> [Record]) {
        guard let scope else { return }
        epoch = UUID()
        usedVectors = false
        let rows = PersonalContext.authorizedRows(records(), mode: scope.mode,
                                           audience: scope.audience, now: Date())
        guard rows.first?.0.owner == scope.owner else { clear(); return }
        prune(rows)
    }

    private struct Tags: Decodable {
        struct Item: Decodable { let name, digest: String }
        let models: [Item]
    }

    private struct Output: Decodable {
        let model: String
        let embeddings: [[Float]]
    }

    convenience init() { self.init(http: HTTP(local: true)) }
    init(http: any Transport) { self.http = http }

    package func clear() {
        epoch = UUID()
        expiration?.cancel()
        expiration = nil
        scope = nil
        stamps = [:]
        tokens = [:]
        vectors = [:]
        usedVectors = false
    }

    private func checkModel() async throws {
        var request = URLRequest(url: URL(string: LocalProvider.origin + "/api/tags")!)
        request.timeoutInterval = 2
        let data = try await http.fetch(request).checked()
        let tags = try JSONDecoder().decode(Tags.self, from: data).models.filter { $0.name == Self.tag }
        guard tags.count == 1, tags.first?.digest == Self.digest else { throw Failure.localMissing }
    }

    private func embed(_ input: [String]) async throws -> [[Float]] {
        var req = URLRequest(url: URL(string: LocalProvider.origin + "/api/embed")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": Self.tag, "input": input, "truncate": false, "options": ["num_ctx": 2048]
        ])
        let data = try await http.fetch(req).checked()
        let result = try JSONDecoder().decode(Output.self, from: data)
        guard result.model == Self.tag, result.embeddings.count == input.count,
              result.embeddings.allSatisfy({ vector in
                  vector.count == Self.dimension && abs(vDSP.dot(vector, vector) - 1) < 0.005
              }) else { throw Failure.provider }
        return result.embeddings
    }

    // isCurrent also binds the app session, provider, draft, permissions, and
    // running local process. Nil aborts a pending send, unlike .empty.
    func context(_ question: String, records: [Record], mode: Mode, audience: String? = nil,
                 session: UUID? = nil, useVectors: Bool = true, now: Date = Date(),
                 isCurrent: () -> Bool = { true }) async -> PersonalContext? {
        let allowed = PersonalContext.allowed(question, records: records, mode: mode, audience: audience, now: now)
        guard let owner = allowed.first?.0.owner else { clear(); return .empty }
        let identity = Scope(owner: owner, mode: mode, audience: audience, session: session)
        if scope != identity || !useVectors { clear() }
        scope = identity
        prune(allowed)
        usedVectors = false
        epoch = UUID()
        let current = epoch
        let expiry = allowed.compactMap { $0.1.review }.min()
        expiration?.cancel()
        if let expiry {
            expiration = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) }
                catch { return }
                self?.clear()
            }
        }
        func valid() -> Bool {
            !Task.isCancelled && epoch == current && isCurrent() && (expiry.map { $0 > Date() } ?? true)
        }
        guard valid() else { return nil }
        let missing = allowed.filter { tokens[$0.0.id] == nil }
        if !missing.isEmpty {
            let built = await Task.detached(priority: .userInitiated) {
                Dictionary(uniqueKeysWithValues: missing.map { ($0.0.id, SearchTerms($0.1)) })
            }.value
            guard valid() else { return nil }
            tokens.merge(built) { _, latest in latest }
        }
        var similarities: [String: [UUID: Double]] = [:]
        // A cloud-only grant is insufficient for sending a row to the local encoder.
        let local = allowed.filter { $0.1.localContext }
        let parts = MemoryRanker.clauses(question)
        if useVectors && !local.isEmpty && !parts.isEmpty {
            do {
                try await checkModel()
                guard valid() else { return nil }
                let pending = local.filter { vectors[$0.0.id] == nil }
                for offset in stride(from: 0, to: pending.count, by: Self.documentBatchSize) {
                    let batch = pending[offset..<min(offset + Self.documentBatchSize, pending.count)]
                    let values = try await embed(batch.map { Self.documentPrefix + SearchTerms.content($0.1) })
                    guard valid() else { return nil }
                    for (item, value) in zip(batch, values) { vectors[item.0.id] = value }
                }
                let queries = try await embed(parts.map { Self.queryPrefix + $0 })
                guard valid() else { return nil }
                for (part, query) in zip(parts, queries) {
                    similarities[part] = vectors.mapValues { Double(vDSP.dot(query, $0)) }
                }
                usedVectors = true
            } catch {
                // Incomplete or invalid embedding results never influence ranking.
                if current == epoch { vectors = [:] }
            }
        }
        guard valid() else { return nil }
        let features = tokens
        let result = await Task.detached(priority: .userInitiated) {
            PersonalContext.select(question, allowed, mode, audience, now, cached: features, similarities: similarities)
        }.value
        guard valid() else { return nil }
        return result
    }
}
