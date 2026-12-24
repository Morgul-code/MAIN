import CryptoKit
import Darwin
import Foundation
import MainDomain

// The archive is never its own authority on deletions. The live journal is outside
// both the server DB and backup folders. Keep the witness stream at its original
// location even for a recovery drill on a second host directory.
struct DeletionFence {
    struct Stamp: Codable, Equatable {
        let family: UUID
        let sequence: Int
        let digest: Data
    }

    struct Journal: Codable {
        let family: UUID
        let sequence: Int
        let removed: Set<UUID>
    }

    private let key: ServiceKey
    private let file: URL
    private let witnesses: URL
    private let context: String

    init(root: URL, key: ServiceKey) {
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let owner = key.owner.uuidString
        file = base.appendingPathComponent("deletions/" + owner + ".sealed")
        witnesses = base.appendingPathComponent("witness/" + owner)
        context = owner + "/deletions.v1/" + base.path
        self.key = key
    }

    // One writer across the original and restored SQLite stores. Hold until
    // SQLite COMMIT so a restore never races a deletion in the other store.
    func locked<T>(_ work: () throws -> T) throws -> T {
        try ProtectedFiles.prepare(witnesses)
        let fd = Darwin.open(witnesses.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw DomainError.storage }
        defer { Darwin.close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw DomainError.storage }
        return try work()
    }

    private func read(_ url: URL) throws -> Data {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular, let size = attrs[.size] as? Int,
              size <= 2_000_000, attrs[.ownerAccountID] as? UInt32 == getuid(),
              attrs[.posixPermissions] as? Int == 0o600 else { throw DomainError.damaged }
        return try Data(contentsOf: url)
    }

    // The highest consecutive witness is authoritative. A missing/torn file or
    // replayed journal must never silently become an empty set of tombstones.
    func checked(_ expected: Stamp? = nil) throws -> (Stamp, Journal)? {
        do {
            let entries = try FileManager.default.contentsOfDirectory(atPath: witnesses.path)
            let n = entries.count
            if n == 0 && expected == nil && !FileManager.default.fileExists(atPath: file.path) { return nil }
            guard n > 0, Set(entries) == Set((1...n).map { "\($0).sealed" }) else { throw DomainError.damaged }
            let stamp = try key.cipher.open(Stamp.self, read(witnesses.appendingPathComponent("\(n).sealed")),
                                            context: context + "/witness")
            let bytes = try read(file)
            guard stamp.sequence == n, expected == nil || expected == stamp,
                  stamp.digest == Data(SHA256.hash(data: bytes)) else { throw DomainError.damaged }
            let journal = try key.cipher.open(Journal.self, bytes, context: context)
            guard journal.family == stamp.family, journal.sequence == n else { throw DomainError.damaged }
            return (stamp, journal)
        } catch { throw DomainError.damaged }
    }

    // Write ahead of SQLite. A crash between files or before SQLite COMMIT
    // causes refusal, never automatic rollback of an acknowledged deletion.
    func advance(from prior: Journal?, adding ids: Set<UUID>) throws -> Stamp {
        let next = Journal(family: prior?.family ?? UUID(), sequence: (prior?.sequence ?? 0) + 1,
                           removed: (prior?.removed ?? []).union(ids))
        let bytes = try key.cipher.seal(next, context: context)
        guard bytes.count <= 2_000_000 else { throw DomainError.limit }
        let stamp = Stamp(family: next.family, sequence: next.sequence, digest: Data(SHA256.hash(data: bytes)))
        let marker = witnesses.appendingPathComponent("\(next.sequence).sealed")
        guard !FileManager.default.fileExists(atPath: marker.path) else { throw DomainError.damaged }
        try durableWrite(bytes, to: file)
        try durableWrite(key.cipher.seal(stamp, context: context + "/witness"), to: marker)
        _ = try checked(stamp)
        return stamp
    }

    private func durableWrite(_ data: Data, to url: URL) throws {
        try ProtectedFiles.write(data, to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
        let dir = Darwin.open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw DomainError.storage }
        defer { Darwin.close(dir) }
        guard fsync(dir) == 0 else { throw DomainError.storage }
    }
}
