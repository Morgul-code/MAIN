import Foundation
import MainDomain
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Profile-bound encrypted journal. Instantiate once per profile, using a
/// dedicated local directory; never share with a remote Workspace.
package struct EncryptedObservationStorage: ObservationStorage {
    private let file: URL
    private let cipher: Cipher
    private let context: String
    private let requiresProfileRevision: Bool
    package init(directory: URL, keys: ProfileKeys, requiresProfileRevision: Bool = false) {
        self.requiresProfileRevision = requiresProfileRevision
        file = directory.appendingPathComponent("observation-v1.bin", isDirectory: false)
        cipher = Cipher(keys.scoped("observation.v1"), label: "observation.journal.v1")
        context = "MAIN/observation/v1/" + keys.owner.uuidString
    }
    private func readLocked() throws -> Data? {
        guard let raw = try WorkspaceReplicaGate.read(file, maxBytes: 12_000_000) else { return nil }
        return try cipher.open(Data.self, raw, context: context)
    }

    /// Called only by the Workspace transaction while holding the same
    /// directory lock; do not re-enter flock or mutate the journal here.
    func validatePendingDeadlineWhileLocked(_ event: ObservationEvent, grant: ObservationGrant) throws {
        guard event.kind == .deadline, event.valid, grant.scope == event.scope,
              let bytes = try readLocked(), bytes.count <= 8_000_000,
              let journal = try? JSONDecoder().decode(ObservationJournal.self, from: bytes),
              journal.valid, journal.limit == 1024,
              journal.grants.contains(grant),
              journal.entries.contains(where: { $0.event == event && !$0.acknowledged })
        else { throw ObservationIssue.staleGrant }
    }

    package func load() throws -> Data? {
        try WorkspaceReplicaGate.locked(directory: file.deletingLastPathComponent()) {
            try readLocked()
        }
    }

    package func save(_ bytes: Data, replacing expected: Data?, profileRevision: ObservationProfileRevision? = nil) throws {
        guard !requiresProfileRevision || profileRevision != nil else { throw ObservationIssue.staleGrant }
        guard bytes.count <= 8_000_000 else { throw ObservationIssue.capacity }
        let directory = file.deletingLastPathComponent()
        try WorkspaceReplicaGate.locked(directory: directory) {
            // The profile writer and this observer take the same directory
            // inode lock. Revocation/change between the caller's check and
            // this commit cannot persist a stale authorized snapshot.
            if let profileRevision {
                let replica = directory.appendingPathComponent("replica.sealed")
                let limit = max(1, profileRevision.sealed?.count ?? 1)
                guard try WorkspaceReplicaGate.read(replica, maxBytes: limit) == profileRevision.sealed
                    else { throw ObservationIssue.staleGrant }
            }
            // Compare authenticated previous plaintext byte-for-byte, not a
            // model/provider judgment or caller-supplied grant identifier.
            guard try readLocked() == expected else { throw ObservationIssue.staleGrant }
            let temporary = directory.appendingPathComponent(".observation-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let sealed = try cipher.seal(bytes, context: context)
            guard sealed.count <= 12_000_000 else { throw ObservationIssue.capacity }
            // Set permissions before atomic replacement; never truncate old
            // state or replace an unreadable/damaged/symlink destination.
            try ProtectedFiles.write(sealed, to: temporary)
            guard rename(temporary.path, file.path) == 0 else { throw ObservationIssue.storage }
        }
    }
}
