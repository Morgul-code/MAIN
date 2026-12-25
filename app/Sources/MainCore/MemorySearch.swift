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
    // At most two failed batches may be isolated in a single request.
    // Avoid unbounded extra calls on a profile with many oversized documents.
    static let isolationBudget = 8
    static let documentPrefix = "title: none | text: "
    static let queryPrefix = "task: search result | query: "
    private let http: any Transport
    private var epoch = UUID()
    private var scope: Scope?
    private var expiration: Task<Void, Never>?
    private var tokens = [UUID: SearchTerms]()
    private var vectors = [UUID: [Float]]()
    // Only confirmed input-length failures are memoized, never transport,
    // catalog or malformed-output errors. Scope and revision prune this set.
    private var oversized = Set<UUID>()
    private struct InputTooLong: Error {}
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
            oversized.remove(id)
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
        oversized = []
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
        let reply = try await http.fetch(req)
        // Pinned Ollama v0.40.25 returns this specific error when
        // truncate=false and one input exceeds the context length.
        if reply.status == 400 && reply.code == "the input length exceeds the context length" {
            throw InputTooLong()
        }
        let data = try reply.checked()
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
                let pending = local.filter { vectors[$0.0.id] == nil && !oversized.contains($0.0.id) }
                var isolationRequests = 0
                for offset in stride(from: 0, to: pending.count, by: Self.documentBatchSize) {
                    let batch = pending[offset..<min(offset + Self.documentBatchSize, pending.count)]
                    do {
                        let values = try await embed(batch.map { Self.documentPrefix + SearchTerms.content($0.1) })
                        guard valid() else { return nil }
                        for (item, value) in zip(batch, values) { vectors[item.0.id] = value }
                    } catch is InputTooLong {
                        guard valid() else { return nil }
                        if batch.count == 1, let item = batch.first {
                            oversized.insert(item.0.id)
                            continue
                        }
                        // Isolate only known length failures. Do not retry
                        // unknown errors, truncate records or drop lexical evidence.
                        guard isolationRequests + batch.count <= Self.isolationBudget else { break }
                        for item in batch {
                            guard valid() else { return nil }
                            isolationRequests += 1
                            do {
                                let values = try await embed([Self.documentPrefix + SearchTerms.content(item.1)])
                                guard valid() else { return nil }
                                vectors[item.0.id] = values[0]
                            } catch is InputTooLong {
                                guard valid() else { return nil }
                                oversized.insert(item.0.id)
                            }
                        }
                    }
                }
                if !vectors.isEmpty {
                    do {
                        let queries = try await embed(parts.map { Self.queryPrefix + $0 })
                        guard valid() else { return nil }
                        for (part, query) in zip(parts, queries) {
                            similarities[part] = vectors.mapValues { Double(vDSP.dot(query, $0)) }
                        }
                        usedVectors = true
                    } catch is InputTooLong {
                        // This query alone is too long. Keep validated document
                        // vectors for a later request; this answer uses lexical evidence.
                        guard valid() else { return nil }
                    }
                }
            } catch {
                // Incomplete or invalid embedding results never influence ranking.
                if current == epoch { vectors = [:]; oversized = [] }
            }
        }
        guard valid() else { return nil }
        let features = tokens
        let result = await Task.detached(priority: .userInitiated) {
            PersonalContext.select(question, allowed, mode, audience, now, cached: features, similarities: similarities)
        }.value
        guard valid() else { return nil }
        // Scope includes all permitted records, even cloud-only records
        // that are deliberately excluded from the local encoder. A cached
        // document vector alone does not mean this question used it.
        let coverage: PersonalContext.SearchCoverage = !usedVectors ? .lexical :
            (allowed.allSatisfy { vectors[$0.0.id] != nil } ? .hybrid : .partial)
        return result.markingSearchCoverage(coverage)
    }
}
