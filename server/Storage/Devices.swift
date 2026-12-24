import Foundation
import MainDomain

extension Repository {
    func epoch() throws -> UUID {
        if let blob = try db.rows("SELECT value FROM epochs WHERE owner=?", [owner]).first?.first {
            return try unseal(UUID.self, blob, "epoch")
        }
        let epoch = UUID()
        let sealed = try key.cipher.seal(epoch, context: owner + "/epoch")
        try db.rows("INSERT INTO epochs VALUES(?,?)", [owner, sealed.base64EncodedString()])
        return epoch
    }

    private func grant(_ id: UUID, includeRevoked: Bool = false) throws -> DeviceGrant {
        guard let blob = try db.rows("SELECT payload FROM devices WHERE owner=? AND id=?",
                                     [owner, id.uuidString]).first?.first else { throw DomainError.forbidden }
        let value = try unseal(DeviceGrant.self, blob, "device/" + id.uuidString)
        guard value.owner == key.owner, value.id == id, (includeRevoked || !value.revoked) else { throw DomainError.forbidden }
        return value
    }

    private func save(_ value: DeviceGrant) throws {
        let id = value.id.uuidString
        let sealed = try key.cipher.seal(value, context: owner + "/device/" + id)
        try db.rows("INSERT OR REPLACE INTO devices VALUES(?,?,?)", [owner, id, sealed.base64EncodedString()])
    }

    // Only the local administrator has access to these methods.
    package func enroll(_ value: DeviceGrant) throws {
        try db.transaction {
            guard value.owner == key.owner, value.publicKey.count == 32, !value.revoked, value.expires > Date(),
                  try db.rows("SELECT id FROM devices WHERE owner=? AND id=?", [owner, value.id.uuidString]).isEmpty
            else { throw DomainError.forbidden }
            try save(value)
        }
    }

    package func replace(_ previous: UUID, with next: DeviceGrant) throws {
        try db.transaction {
            var old = try grant(previous, includeRevoked: true)
            guard old.publicKey != next.publicKey, old.grants == next.grants, old.maintenance == next.maintenance,
                  next.owner == key.owner, next.publicKey.count == 32, !next.revoked, next.expires > Date(),
                  try db.rows("SELECT id FROM devices WHERE owner=? AND id=?", [owner, next.id.uuidString]).isEmpty
            else { throw DomainError.forbidden }
            old.revoked = true
            try save(old)
            try save(next)
        }
    }

    package func revoke(_ id: UUID) throws {
        try db.transaction {
            var value = try grant(id)
            value.revoked = true
            try save(value)
        }
    }

    private func authenticate(_ request: DeviceRequest, now: Date) throws -> DeviceCommand {
        guard request.payload.count <= DeviceRequest.bodyLimit,
              let command = try? Codec.decode(DeviceCommand.self, request.payload),
              command.version == 1, command.owner == key.owner,
              abs(command.issued.timeIntervalSince(now)) <= 30 else { throw DomainError.forbidden }
        let device = try grant(command.device)
        try request.verify(device)
        guard device.expires > now else { throw DomainError.forbidden }
        let time = Int(now.timeIntervalSince1970)
        let args = [owner, device.id.uuidString]
        try db.rows("DELETE FROM seen WHERE owner=? AND device=? AND received<?", args + [String(time - 120)])
        guard try db.rows("SELECT nonce FROM seen WHERE owner=? AND device=? AND nonce=?",
                          args + [command.nonce.uuidString]).isEmpty else { throw DomainError.forbidden }
        // A valid 100-entry outbox needs up to 201 requests including receipt checks and pull.
        guard try db.rows("SELECT nonce FROM seen WHERE owner=? AND device=? AND received>=? LIMIT 240",
                          args + [String(time - 10)]).count < 240 else { throw DomainError.throttled }
        try db.rows("INSERT INTO seen VALUES(?,?,?,?)", args + [command.nonce.uuidString, String(time)])
        return command
    }

    package func handleDevice(_ request: DeviceRequest, now: Date = Date()) -> Response {
        do {
            // A signed but rejected command consumes its nonce too. Re-read grants inside the data transaction.
            let command = try db.transaction { try authenticate(request, now: now) }
            return try protectedTransaction {
                let device = try grant(command.device)
                guard device.expires > now else { throw DomainError.forbidden }
                let current = try epoch()
                if command.epoch != current {
                    guard command.epoch == nil, case .changes(since: 0) = command.operation else { throw DomainError.epoch }
                }
                switch command.operation {
                case let .changes(since):
                    return Response(snapshot: try snapshot(since: since), epoch: current)
                case let .commit(approval):
                    let grants = device.effective(command.restrictions).restricted(by: access.grants)
                    return try commit(Approved(approval, key: key), device: device.id, policy: grants, now: now)
                case let .receipt(id, digest):
                    guard digest.count == 32 else { throw DomainError.invalid }
                    guard let prior = try receipt(id) else { return Response(committed: false) }
                    let tag = recovery.networkReceipt(device: device.id, digest: digest)
                    guard prior == tag.base64EncodedString() else { throw DomainError.conflict }
                    return Response(committed: true, epoch: current, proof: CommitProof(id, digest))
                case .backup, .previewBackup:
                    guard device.maintenance else { throw DomainError.forbidden }
                    if case .backup = command.operation { return try backup() }
                    return try preview()
                }
            }
        } catch let error as DomainError { return Response(issue: error) }
        catch { return Response(issue: .storage) }
    }
}
