import Foundation
import MainDomain

package final class Repository {
    let db: Database
    let recovery: ServiceKey
    let access: Bootstrap
    private let fence: DeletionFence
    private let archive: URL
    private let previousArchive: URL?
    var key: ServiceKey { access.key }
    var owner: String { key.owner.uuidString }

    package init(directory: URL, access: Bootstrap, recoveryKey: ServiceKey? = nil, backupDirectory: URL? = nil,
                 authorityRoot: URL? = nil) throws {
        self.recovery = recoveryKey ?? access.key
        guard recovery.owner == access.key.owner else { throw DomainError.forbidden }
        if let backupDirectory { try ProtectedFiles.prepare(backupDirectory) }
        try ProtectedFiles.prepare(directory)
        self.fence = DeletionFence(root: authorityRoot ?? directory.deletingLastPathComponent(), key: recovery)
        self.access = access
        self.db = try Database(directory.appendingPathComponent("main.sqlite"))
        self.previousArchive = backupDirectory?.appendingPathComponent(access.key.owner.uuidString + ".previous.mainbackup")
        self.archive = (backupDirectory ?? directory).appendingPathComponent(access.key.owner.uuidString + ".mainbackup")
    }

    private struct Header: Codable {
        let cursor: Int
        let events: [Audit]
        let revisions: [String: Int]
        let cursors: [String: Int]?
        let stamp: DeletionFence.Stamp?
    }

    private struct Backup: Codable {
        let snapshot: Snapshot
        let receipts: [[String]]
        let format: Int?
        let created: Date?
        let stamp: DeletionFence.Stamp?
    }

    func unseal<T: Decodable>(_ type: T.Type, _ encoded: String, _ field: String) throws -> T {
        guard let data = Data(base64Encoded: encoded) else { throw DomainError.damaged }
        return try key.cipher.open(type, data, context: owner + "/" + field)
    }

    func protectedTransaction<T>(_ block: () throws -> T) throws -> T {
        try fence.locked { try db.transaction(block) }
    }

    private func liveFence() throws -> (DeletionFence.Stamp, DeletionFence.Journal)? {
        let encrypted = try db.rows("SELECT payload FROM state WHERE owner=?", [owner]).first?.first
        let stamp = try encrypted.flatMap { try unseal(Header.self, $0, "state").stamp }
        let current = try fence.checked(stamp)
        // Do not silently adopt a journal from a different DB or a rolled-back header.
        guard current?.0 == stamp else { throw DomainError.damaged }
        return current
    }

    func snapshot(since: Int = 0) throws -> Snapshot {
        guard let encrypted = try db.rows("SELECT payload FROM state WHERE owner=?", [owner]).first?.first else {
            guard since == 0, try db.rows("SELECT id FROM records WHERE owner=? LIMIT 1", [owner]).isEmpty,
                  try db.rows("SELECT operation FROM receipts WHERE owner=? LIMIT 1", [owner]).isEmpty
            else { throw DomainError.damaged }
            return Snapshot(owner: key.owner)
        }
        let header = try unseal(Header.self, encrypted, "state")
        guard try fence.checked(header.stamp)?.0 == header.stamp else { throw DomainError.damaged }
        guard since >= 0, since <= header.cursor else { throw DomainError.conflict }
        let rows = try db.rows("SELECT id,payload,cursor FROM records WHERE owner=? AND cursor>? ORDER BY cursor,id",
                               [owner, String(since)])
        let records = try rows.map { row in
            let item = try unseal(Record.self, row[1], row[0])
            guard item.owner == key.owner, item.id.uuidString == row[0],
                  item.cursor == Int(row[2]), header.cursors == nil || header.cursors?[row[0]] == item.cursor,
                  item.cursor > since, item.cursor <= header.cursor, item.revision == header.revisions[row[0]]
            else { throw DomainError.damaged }
            return item
        }
        if let cursors = header.cursors {
            guard cursors.count == header.revisions.count,
                  records.count == cursors.values.filter({ $0 > since }).count else { throw DomainError.damaged }
        } else if since == 0 {
            guard records.count == header.revisions.count else { throw DomainError.damaged }
        } else {
            // Validate old headers with a complete read until the first v2 write.
            var full = try snapshot()
            full.records.removeAll { $0.cursor <= since }
            return full
        }
        return Snapshot(owner: key.owner, cursor: header.cursor, records: records, events: header.events)
    }

    private func store(_ state: Snapshot, stamp: DeletionFence.Stamp?, all: Bool = false) throws {
        // A successful write must leave the entire profile readable over the bounded IPC channel.
        guard try Codec.encode(Response(snapshot: state)).count <= 15 * 1024 * 1024 else { throw DomainError.limit }
        let header = Header(cursor: state.cursor, events: state.events,
                            revisions: Dictionary(uniqueKeysWithValues: state.records.map { ($0.id.uuidString, $0.revision) }),
                            cursors: Dictionary(uniqueKeysWithValues: state.records.map { ($0.id.uuidString, $0.cursor) }),
                            stamp: stamp)
        let sealed = try key.cipher.seal(header, context: owner + "/state")
        try db.rows("INSERT OR REPLACE INTO state VALUES(?,?)", [owner, sealed.base64EncodedString()])
        for item in state.records where all || item.cursor == state.cursor {
            let id = item.id.uuidString
            let data = try key.cipher.seal(item, context: owner + "/" + id)
            try db.rows("INSERT OR REPLACE INTO records VALUES(?,?,?,?)", [owner, id, String(item.cursor), data.base64EncodedString()])
        }
    }

    func receipt(_ id: UUID) throws -> String? {
        try db.rows("SELECT tag FROM receipts WHERE owner=? AND operation=?", [owner, id.uuidString]).first?.first
    }

    func commit(_ value: Approved, device: UUID? = nil, policy: Grants? = nil, now: Date = Date()) throws -> Response {
        let grants = policy ?? access.grants
        try key.verify(value)
        let op = value.operation
        guard op.data?.sensitivity != .device, grants.permits(op.verb) else { throw DomainError.forbidden }
        let digest = try device == nil ? key.fingerprint(op) : RemoteOperation.digest(op)
        let tag = (device.map { recovery.networkReceipt(device: $0, digest: digest) } ?? digest).base64EncodedString()
        let proof = CommitProof(op.id, digest)
        if let prior = try receipt(op.id) {
            guard prior == tag else { throw DomainError.conflict }
            return Response(committed: true, epoch: try epoch(), proof: proof)
        }
        var state = try snapshot()
        try PolicyEngine.apply(value, to: &state, grants: grants, key: key, now: now)
        let current = try liveFence()
        guard current?.1.removed.contains(op.target) != true else { throw DomainError.forbidden }
        var stamp = current?.0
        if let (_, journal) = current {
            // Revising a source can also erase summaries and other descendants.
            let removed = Set(state.records.filter { $0.deleted && $0.cursor == state.cursor }.map(\.id))
            if !removed.isEmpty { stamp = try fence.advance(from: journal, adding: removed) }
        }
        try store(state, stamp: stamp)
        try db.rows("INSERT INTO receipts VALUES(?,?,?)", [owner, op.id.uuidString, tag])
        // The enclosing transaction must commit successfully before this response is delivered.
        guard try receipt(op.id) == tag else { throw DomainError.storage }
        return Response(committed: true, epoch: try epoch(), proof: proof)
    }

    func backup() throws -> Response {
        let state = try snapshot()
        let current = try liveFence()
        let stamp: DeletionFence.Stamp
        if let current { stamp = current.0 }
        else {
            // A missing database plus a missing witness is a recovery incident.
            // Never replace the only v3 archive with an invented blank history.
            if FileManager.default.fileExists(atPath: archive.path) {
                try verifyLegacy(readBackup(), against: state)
            }
            // Enrol only a live store, never a set of IDs supplied by an archive.
            stamp = try fence.advance(from: nil, adding: Set(state.records.filter(\.deleted).map(\.id)))
            try store(state, stamp: stamp)
        }
        let pack = try Backup(snapshot: state, receipts: db.rows(
            "SELECT operation,tag FROM receipts WHERE owner=?", [owner]), format: 3, created: Date(), stamp: stamp)
        try validate(pack)
        let sealed = try recovery.cipher.seal(pack, context: owner + "/backup.v3")
        guard sealed.count <= Self.backupLimit else { throw DomainError.limit }
        _ = try recovery.cipher.open(Backup.self, sealed, context: owner + "/backup.v3")
        if let previousArchive, FileManager.default.fileExists(atPath: archive.path) {
            // A damaged newest copy must never replace a known-good previous generation.
            // An oversized regular archive is damaged, just like undecodable ciphertext.
            // Only a verified live store can reach this rotation path. Unsafe file types
            // and unexpected filesystem failures still abort rather than being ignored.
            if try backupFileSize() <= Self.backupLimit {
                let prior = try readBackupBytes()
                if let checked = try? decodeBackup(prior), checked.stamp?.family == stamp.family,
                   checked.snapshot.cursor != pack.snapshot.cursor {
                    try ProtectedFiles.write(prior, to: previousArchive)
                }
            }
        }
        try ProtectedFiles.write(sealed, to: archive)
        return Response(committed: true)
    }

    private static let backupLimit = 64 * 1024 * 1024

    private func validate(_ pack: Backup) throws {
        let state = pack.snapshot
        guard state.owner == key.owner, state.cursor == pack.receipts.count,
              Set(pack.receipts.compactMap { $0.first }).count == pack.receipts.count,
              pack.receipts.allSatisfy({ $0.count == 2 && UUID(uuidString: $0[0]) != nil &&
                  Data(base64Encoded: $0[1])?.count == 32 }),
              state.records.count <= 2000, Set(state.records.map(\.id)).count == state.records.count,
              state.records.allSatisfy({ row in
                  row.owner == key.owner && row.cursor > 0 && row.cursor <= state.cursor &&
                  row.revision > 0 && row.revision <= row.cursor &&
                  (row.deleted || row.history.count == row.revision) &&
                  row.history.enumerated().allSatisfy { i, version in
                      version.number == i + 1 && version.data.sensitivity != .device
                  }
              }) else { throw DomainError.damaged }
    }

    private func verifyLegacy(_ pack: Backup, against current: Snapshot) throws {
        guard pack.stamp == nil, current.cursor >= pack.snapshot.cursor,
              try pack.receipts.allSatisfy({
                  guard let id = UUID(uuidString: $0[0]) else { return false }
                  return try receipt(id) == $0[1]
              }) else { throw DomainError.damaged }
    }

    func preview() throws -> Response {
        let pack = try readBackup()
        let current = try snapshot()
        let witness = try liveFence()
        if let archived = pack.stamp {
            guard let actual = witness?.0, archived.family == actual.family, archived.sequence <= actual.sequence
            else { throw DomainError.damaged }
        } else {
            // A legacy archive proves no deletion history. Never expose a row unless
            // the live DB independently has the exact same version and contents.
            try verifyLegacy(pack, against: current)
        }
        var result = pack.snapshot
        let byID = Dictionary(uniqueKeysWithValues: current.records.map { ($0.id, $0) })
        for i in result.records.indices {
            let item = result.records[i]
            if item != byID[item.id] || witness?.1.removed.contains(item.id) == true {
                result.records[i].history.removeAll()
            } else if pack.stamp != nil {
                result.records[i].clearRestoredPermissions()
            }
        }
        return Response(snapshot: result)
    }

    private func recover(_ pack: Backup) throws -> Snapshot {
        guard let archived = pack.stamp, let (stamp, journal) = try fence.checked(),
              archived.family == stamp.family, archived.sequence <= stamp.sequence
        else { throw DomainError.damaged }
        var restored = pack.snapshot
        var suppressed = journal.removed.union(restored.records.filter(\.deleted).map(\.id))
        // Older versions may have dependencies even when the live record was
        // detached before deletion. Never surface any of their old payloads.
        var before: Int
        repeat {
            before = suppressed.count
            for row in restored.records where !suppressed.contains(row.id) {
                if row.history.contains(where: {
                    let d = $0.data
                    return !suppressed.isDisjoint(with: d.derivedFrom)
                        || d.booking?.related.map(suppressed.contains) == true
                        || d.booking?.after.map(suppressed.contains) == true
                }) { suppressed.insert(row.id) }
            }
        } while before != suppressed.count
        for i in restored.records.indices {
            if suppressed.contains(restored.records[i].id) { restored.records[i].history.removeAll() }
            else { restored.records[i].clearRestoredPermissions() }
        }
        try store(restored, stamp: stamp, all: true)
        return restored
    }

    private func backupFileSize() throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: archive.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? Int, size >= 0 else { throw DomainError.damaged }
        return size
    }

    private func readBackupBytes() throws -> Data {
        guard try backupFileSize() <= Self.backupLimit else { throw DomainError.damaged }
        let file = try FileHandle(forReadingFrom: archive)
        defer { try? file.close() }
        // Keep the bound even if the file grows between the metadata check and read.
        var data = Data()
        while let chunk = try file.read(upToCount: min(1024 * 1024, Self.backupLimit + 1 - data.count)),
              !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= Self.backupLimit else { throw DomainError.damaged }
        }
        return data
    }

    private func readBackup() throws -> Backup { try decodeBackup(readBackupBytes()) }

    private func decodeBackup(_ raw: Data) throws -> Backup {
        let pack: Backup
        if let current = try? recovery.cipher.open(Backup.self, raw, context: owner + "/backup.v3") {
            guard current.format == 3, current.created != nil, current.stamp != nil else { throw DomainError.damaged }
            pack = current
        } else if let current = try? recovery.cipher.open(Backup.self, raw, context: owner + "/backup.v2") {
            guard current.format == 2, current.created != nil, current.stamp == nil else { throw DomainError.damaged }
            pack = current
        } else {
            pack = try key.cipher.open(Backup.self, raw, context: owner + "/backup.v1")
            guard pack.format == nil, pack.stamp == nil else { throw DomainError.damaged }
        }
        try validate(pack)
        return pack
    }

    package func handle(_ request: Request) -> Response {
        guard request.version == 1, request.owner == key.owner, request.session == access.session
        else { return Response(issue: .forbidden) }
        do {
            return try protectedTransaction {
                if let expected = request.epoch, expected != (try epoch()) { throw DomainError.epoch }
                switch request.route {
                case let .changes(since): return Response(snapshot: try snapshot(since: since), epoch: try epoch())
                case let .commit(value): return try commit(value)
                case let .receipt(id, tag):
                    guard let prior = try receipt(id) else { return Response(committed: false) }
                    guard prior == tag.base64EncodedString() else { throw DomainError.conflict }
                    return Response(committed: true, epoch: try epoch(), proof: CommitProof(id, tag))
                case .backup: return try backup()
                case .previewBackup: return try preview()
                case .restore:
                    guard access.grants.memory, access.grants.tasks,
                          access.grants.blockedWrites.isEmpty,
                          try db.rows("SELECT owner FROM state WHERE owner=?", [owner]).isEmpty,
                          try db.rows("SELECT id FROM records WHERE owner=? LIMIT 1", [owner]).isEmpty,
                          try db.rows("SELECT operation FROM receipts WHERE owner=? LIMIT 1", [owner]).isEmpty
                    else { throw DomainError.forbidden }
                    let pack = try readBackup()
                    let restored = try recover(pack)
                    for receipt in pack.receipts {
                        try db.rows("INSERT INTO receipts VALUES(?,?,?)", [owner] + receipt)
                    }
                    try db.rows("DELETE FROM devices WHERE owner=?", [owner])
                    try db.rows("DELETE FROM epochs WHERE owner=?", [owner])
                    return Response(snapshot: restored, epoch: try epoch())
                }
            }
        } catch let error as DomainError { return Response(issue: error) }
        catch { return Response(issue: .storage) }
    }
}
