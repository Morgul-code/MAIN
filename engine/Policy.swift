import Foundation
import CryptoKit

package enum Codec {
    package static func encode<T: Encodable>(_ value: T) throws -> Data {
        let writer = JSONEncoder()
        writer.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try writer.encode(value)
    }

    package static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw DomainError.damaged }
    }
}

package struct ProfileKeys: Codable, Sendable {
    package let owner: UUID
    private let master: Data
    package init(owner: UUID = UUID()) {
        self.owner = owner
        master = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
    package func scoped(_ name: String) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: master),
                              salt: Data(owner.uuidString.utf8), info: Data(name.utf8),
                              outputByteCount: 32).withUnsafeBytes { Data($0) }
    }
    package var service: ServiceKey { .init(owner: owner, material: scoped("service.v1")) }
}

package struct ServiceKey: Codable, Sendable {
    package let owner: UUID
    package let material: Data
    package var cipher: Cipher { Cipher(material, label: "store.v1") }
    private var signing: SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: material),
                              info: Data("approval.v1".utf8), outputByteCount: 32)
    }
    func sign(_ value: Approval) throws -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: try Codec.encode(value), using: signing))
    }
    package func verify(_ value: Approved) throws {
        guard value.approval.owner == owner,
              try HMAC<SHA256>.isValidAuthenticationCode(value.mac,
                    authenticating: Codec.encode(value.approval), using: signing)
        else { throw DomainError.forbidden }
    }
    package func networkReceipt(device: UUID, digest: Data) -> Data {
        let message = Data(("MAIN/receipt/v1/" + device.uuidString + "/").utf8) + digest
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: signing))
    }
    package func fingerprint(_ operation: Mutation) throws -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: try Codec.encode(operation), using: signing))
    }
}

package struct Cipher: Sendable {
    private let key: SymmetricKey
    package init(_ data: Data, label: String) {
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: data),
                                   info: Data(label.utf8), outputByteCount: 32)
    }
    package func seal<T: Encodable>(_ value: T, context: String) throws -> Data {
        guard let data = try AES.GCM.seal(Codec.encode(value), using: key,
                                          authenticating: Data(context.utf8)).combined else { throw DomainError.storage }
        return data
    }
    package func open<T: Decodable>(_ type: T.Type, _ data: Data, context: String) throws -> T {
        do {
            let plain = try AES.GCM.open(.init(combined: data), using: key, authenticating: Data(context.utf8))
            return try Codec.decode(type, plain)
        } catch { throw DomainError.damaged }
    }
}

package struct Approval: Identifiable, Codable, Equatable, Sendable {
    package let id: UUID
    package let owner: UUID
    package let operation: Mutation
    package let issued: Date
    package let dependents: [String: Int]
    package var dependentCount: Int { dependents.count }
    package var expires: Date { issued.addingTimeInterval(60) }

    package func checkTime(_ now: Date) throws {
        guard issued <= now, now < expires else { throw DomainError.expired }
    }
}

package struct Approved: Codable, Sendable {
    package let approval: Approval
    package let mac: Data
    package var operation: Mutation { approval.operation }
    package init(_ approval: Approval, key: ServiceKey) throws {
        self.approval = approval
        mac = try key.sign(approval)
    }
}

package enum PolicyEngine {
    package static func review(_ op: Mutation, snapshot: Snapshot, grants: Grants, now: Date = Date()) throws -> Approval {
        try validate(op, in: snapshot, grants: grants, now: now)
        let impacted = try dependents(of: op, in: snapshot, grants: grants)
        return Approval(id: UUID(), owner: snapshot.owner, operation: op, issued: now, dependents: impacted)
    }

    static func validate(_ op: Mutation, in state: Snapshot, grants: Grants, now: Date) throws {
        guard grants.permits(op.verb) else { throw DomainError.forbidden }
        guard op.verb.deleting == (op.data == nil), op.verb.creating == (op.expected == 0),
              op.expected >= 0 else { throw DomainError.invalid }
        // An archive is never authority to create a fresh ID. Revisions must still be live
        // at commit time, including after a concurrent delete on another device.
        if op.origin == .profile {
            guard op.verb == .revise, let d = op.data, d.audience == nil, !d.localContext,
                  d.derivedFrom.isEmpty, d.sensitivity == state.record(op.target)?.current?.sensitivity
            else { throw DomainError.forbidden }
        }
        if op.origin == .integration {
            guard op.verb == .createTask, let d = op.data, d.audience == nil, !d.localContext,
                  d.booking?.type == .fixed, d.booking?.related == nil, d.booking?.after == nil,
                  !d.done, d.sensitivity == .ordinary else { throw DomainError.forbidden }
        }
        if op.origin == .automaticMemory {
            guard op.verb == .remember, let d = op.data, [.fact, .goal, .preference].contains(d.kind),
                  d.sensitivity == .device, d.audience == nil, d.localContext,
                  d.confidence == .reported, d.derivedFrom.isEmpty, d.booking == nil,
                  d.due == nil, !d.done, d.course == nil, d.vacancy == nil, d.training == nil, d.rules == nil,
                  ![.finance, .feelings, .relationships, .sport].contains(d.category)
            else { throw DomainError.forbidden }
        }
        if op.origin == .model {
            guard op.verb.creating, let d = op.data, [.task, .fact, .goal, .preference].contains(d.kind),
                  d.audience == nil, !d.localContext, d.confidence == .reported, d.derivedFrom.isEmpty,
                  d.booking?.start == nil, d.booking?.related == nil, d.booking?.after == nil, !d.done else { throw DomainError.forbidden }
        }
        let existing = state.record(op.target)
        guard grants.permits(op, prior: existing?.current) else { throw DomainError.forbidden }
        if (existing?.current?.rules != nil || op.data?.rules != nil) && !grants.tasks { throw DomainError.forbidden }
        if let existing {
            guard existing.owner == state.owner else { throw DomainError.forbidden }
            guard !existing.deleted, existing.revision == op.expected else { throw DomainError.conflict }
            guard existing.current?.isTask == op.verb.task else { throw DomainError.invalid }
        } else if op.expected != 0 { throw DomainError.conflict }
        if op.verb.creating && state.records.count >= 2000 { throw DomainError.limit }
        guard let draft = op.data else {
            try Schedule.validate(op, records: state.records, now: now)
            return
        }
        guard draft.isTask == op.verb.task else { throw DomainError.invalid }
        try draft.validate()
        if let date = draft.vacancy?.checked, date > now { throw DomainError.invalid }
        if draft.training != nil && draft.observed > now { throw DomainError.invalid }
        try Schedule.validate(op, records: state.records, now: now)
        if let old = existing?.current {
            if (old.kind.structured || draft.kind.structured) && old.kind != draft.kind { throw DomainError.forbidden }
            guard (old.sensitivity == .device) == (draft.sensitivity == .device),
                  old.derivedFrom == draft.derivedFrom else { throw DomainError.forbidden }
            if old == draft { throw DomainError.duplicate }
        }
        for source in draft.derivedFrom {
            guard source != op.target, let parent = state.record(source), parent.owner == state.owner,
                  let data = parent.current, data.sensitivity == draft.sensitivity, data.active,
                  data.kind != .hypothesis, draft.audience == nil else { throw DomainError.forbidden }
        }
        let name = draft.text.normalized
        if state.records.contains(where: {
            guard $0.id != op.target, let other = $0.current else { return false }
            if let url = draft.vacancy?.url, !url.isEmpty && other.vacancy?.url == url { return true }
            if draft.training != nil && other.training != nil && draft.observed != other.observed { return false }
            if let a = draft.booking?.start, let b = other.booking?.start, a != b { return false }
            return other.kind == draft.kind && other.active && draft.active && other.text.normalized == name
        }) { throw DomainError.duplicate }
    }

    static func dependents(of op: Mutation, in state: Snapshot, grants: Grants) throws -> [String: Int] {
        let id = op.target
        var affected: Set<UUID> = [id]
        var previous = 0
        while previous != affected.count {
            previous = affected.count
            for item in state.records {
                guard let draft = item.current else { continue }
                let linked = op.verb.deleting && draft.booking?.related.map(affected.contains) == true
                guard linked || !affected.isDisjoint(with: draft.derivedFrom) else { continue }
                guard draft.isTask ? grants.tasks : grants.memory else { throw DomainError.forbidden }
                affected.insert(item.id)
            }
        }
        if op.verb.deleting && state.records.contains(where: {
            !affected.contains($0.id) && $0.current?.booking?.after.map(affected.contains) == true
        }) { throw DomainError.dependency }
        affected.remove(id)
        return Dictionary(uniqueKeysWithValues: state.records.compactMap {
            affected.contains($0.id) ? ($0.id.uuidString, $0.revision) : nil
        })
    }

    // Receipts are checked by the repository before applying. Deletion strips every version.
    package static func apply(_ value: Approved, to state: inout Snapshot, grants: Grants,
                              key: ServiceKey, now: Date = Date()) throws {
        try key.verify(value)
        let proof = value.approval
        try proof.checkTime(now)
        guard state.owner == proof.owner else { throw DomainError.forbidden }
        let op = proof.operation
        try validate(op, in: state, grants: grants, now: now)
        let derived = try dependents(of: op, in: state, grants: grants)
        guard derived == proof.dependents
        else { throw DomainError.conflict }
        state.cursor += 1
        var item = state.record(op.target) ?? Record(id: op.target, owner: state.owner, created: now,
                                                   updated: now, revision: 0, cursor: state.cursor, history: [])
        item.revision += 1
        item.cursor = state.cursor
        item.updated = now
        if let draft = op.data {
            item.history.append(.init(number: item.revision, saved: now, origin: op.origin, data: draft))
        } else { item.history = [] }
        state.records.removeAll { $0.id == item.id }
        state.records.append(item)
        for i in state.records.indices where derived[state.records[i].id.uuidString] != nil {
            state.records[i].history = []
            state.records[i].updated = now
            state.records[i].revision += 1
            state.records[i].cursor = state.cursor
        }
        state.log(Audit(op, .committed, at: now))
    }
}

extension String {
    package var normalized: String {
        lowercased().replacingOccurrences(of: "ё", with: "е")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
