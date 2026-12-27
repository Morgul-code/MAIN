import Darwin
import Foundation
import MainDomain

package struct EngineeringLimits: Codable, Equatable, Sendable {
    package let iterations: Int
    package let commands: Int
    package let timeoutMS: Int
    package let modelTokens: Int
    package init(iterations: Int = 3, commands: Int = 10, timeoutMS: Int = 4000,
                 modelTokens: Int = 24576) throws {
        self.iterations = iterations
        self.commands = commands
        self.timeoutMS = timeoutMS
        self.modelTokens = modelTokens
        guard valid else { throw EngineeringIssue.budgetDenied }
    }
    var valid: Bool {
        (1...5).contains(iterations) && (1...16).contains(commands)
        && (1...10000).contains(timeoutMS) && (0...40960).contains(modelTokens)
    }
}

package struct EngineeringTaskState: Codable, Sendable {
    package enum Status: String, Codable, Sendable {
        case paused, running, question, verified, exhausted, failed, cancelled, accepted, rejected, uncertain
    }
    package enum Step: String, Codable, Sendable { case build, test, propose }
    package enum Intent: String, Codable, Sendable { case repair, change }
    package let id: UUID
    package let project: UUID
    package let base: String
    package let model: String
    package let goal: String
    package let intent: Intent
    package let limits: EngineeringLimits
    package internal(set) var status = Status.paused
    package internal(set) var next = Step.build
    package internal(set) var commands = 0
    package internal(set) var attempts = 0
    package internal(set) var reservedTokens = 0
    package internal(set) var dialogue: [String] = []
    package internal(set) var events: [String] = []
    package internal(set) var runs: [EngineeringRun] = []
    package internal(set) var edits: [EngineeringEdit] = []
    var pending = false

    /// A reap timeout is an unknown child settlement, even if the owner
    /// pressed pause/cancel. No receipt or retry authority can be inferred.
    mutating func markUnsettledChild(_ error: Error) -> Bool {
        guard pending, next != .propose, (error as? EngineeringIssue) == .settlementPending else { return false }
        status = .uncertain
        return true
    }
}

/// One locked, encrypted checkpoint per job. No bookmarks, root paths, raw
/// source snapshots, model requests, authority or executable commands saved.
/// The caller supplies an independent key. No Keychain / user profile access.
package final class EngineeringJournal {
    package let id: UUID
    private let fd: Int32
    private let cipher: Cipher
    private let context: String
    private static let maxBytes = 2_000_000
    private static let filename = "state.sealed"
    package var directory: URL { Self.location(id) }
    private static func location(_ id: UUID) -> URL {
        URL(fileURLWithPath: "/private/tmp/MAIN-M8-" + id.uuidString, isDirectory: true)
    }

    package init(id: UUID, key: Data, create: Bool) throws {
        guard key.count == 32 else { throw EngineeringIssue.denied }
        self.id = id
        context = "MAIN/engineering/m8/v1/" + id.uuidString
        cipher = Cipher(key, label: "engineering.m8.v1")
        let path = Self.location(id).path
        if create, mkdir(path, 0o700) != 0 { throw EngineeringIssue.staleCheckpoint }
        let file = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        var st = stat()
        guard file >= 0, fstat(file,&st) == 0, st.st_uid == getuid(),
              st.st_mode & 0o7777 == 0o700, flock(file, LOCK_EX | LOCK_NB) == 0 else {
            if file >= 0 { _ = close(file) }
            throw EngineeringIssue.staleCheckpoint
        }
        fd = file
    }
    deinit { _ = close(fd) }

    private func read() throws -> Data? {
        let file = openat(fd, Self.filename, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if file < 0 && errno == ENOENT { return nil }
        guard file >= 0 else { throw EngineeringIssue.corruptCheckpoint }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(file,&st) == 0, st.st_uid == getuid(), st.st_nlink == 1,
              st.st_mode & S_IFMT == S_IFREG, st.st_mode & 0o7777 == 0o600,
              st.st_size > 0, st.st_size <= Self.maxBytes,
              let bytes = try handle.read(upToCount: Self.maxBytes + 1), bytes.count == st.st_size
        else { throw EngineeringIssue.corruptCheckpoint }
        return bytes
    }

    package func load() throws -> EngineeringTaskState {
        guard let data = try read(),
              let state = try? cipher.open(EngineeringTaskState.self, data, context: context),
              state.id == id, state.limits.valid, (0...state.limits.commands).contains(state.commands),
              (0...state.limits.iterations).contains(state.attempts), state.edits.count <= state.attempts,
              state.runs.count <= state.commands, (0...state.limits.modelTokens).contains(state.reservedTokens)
        else { throw EngineeringIssue.corruptCheckpoint }
        return state
    }

    func save(_ state: EngineeringTaskState, prior: EngineeringTaskState?) throws {
        guard state.id == id else { throw EngineeringIssue.denied }
        if let prior {
            guard try Codec.encode(load()) == Codec.encode(prior) else { throw EngineeringIssue.staleCheckpoint }
        } else if try read() != nil { throw EngineeringIssue.staleCheckpoint }
        let data = try cipher.seal(state, context: context)
        guard data.count <= Self.maxBytes else { throw EngineeringIssue.budgetDenied }
        let temp = UUID().uuidString
        let file = openat(fd, temp, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard file >= 0 else { throw EngineeringIssue.corruptCheckpoint }
        let stream = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? stream.close(); _ = unlinkat(fd, temp, 0) }
        try stream.write(contentsOf: data)
        try stream.synchronize()
        try stream.close()
        guard renameat(fd, temp, fd, Self.filename) == 0, fsync(fd) == 0
        else { throw EngineeringIssue.corruptCheckpoint }
    }

    // Stage exact bytes privately. Publish under the known output name only
    // after write, sync and readback; exclusive atomic rename cannot replace
    // an existing output. A failed stage leaves no misleading review.patch.
    func export(_ patch: Data, write: (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }) throws -> URL {
        let name = "review.patch", temp = ".review-" + UUID().uuidString + ".tmp"
        var pinned = stat(), path = stat()
        guard !patch.isEmpty, patch.count <= 64 * 1024,
              try load().status == .accepted, fstat(fd,&pinned) == 0,
              lstat(directory.path,&path) == 0, path.st_dev == pinned.st_dev,
              path.st_ino == pinned.st_ino, path.st_mode & 0o7777 == 0o700
        else { throw EngineeringIssue.denied }
        var destination = stat()
        guard fstatat(fd,name,&destination,AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else { throw EngineeringIssue.denied }
        let file = openat(fd, temp, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard file >= 0 else { throw EngineeringIssue.denied }
        let stream = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var initial = stat()
        guard fstat(file,&initial) == 0 else { try? stream.close(); throw EngineeringIssue.invalidReceipt }
        defer {
            try? stream.close()
            var linked = stat()
            if fstatat(fd,temp,&linked,AT_SYMLINK_NOFOLLOW) == 0,
               linked.st_dev == initial.st_dev, linked.st_ino == initial.st_ino { _ = unlinkat(fd,temp,0) }
        }
        guard initial.st_uid == getuid(), initial.st_mode & S_IFMT == S_IFREG,
              initial.st_mode & 0o7777 == 0o600, initial.st_nlink == 1, initial.st_size == 0
        else { throw EngineeringIssue.invalidReceipt }
        try write(stream,patch)
        try stream.synchronize()
        try stream.seek(toOffset: 0)
        var linked = stat(), st = stat()
        guard fstat(file,&st) == 0, st.st_mode & 0o7777 == 0o600, st.st_nlink == 1, st.st_size == patch.count,
              fstatat(fd,temp,&linked,AT_SYMLINK_NOFOLLOW) == 0, linked.st_ino == st.st_ino, linked.st_dev == st.st_dev,
              try stream.read(upToCount: patch.count+1) == patch
        else { throw EngineeringIssue.invalidReceipt }
        // Reconfirm the pinned parent before publishing. The same UID threat
        // is not in scope, but a moved/replaced directory must fail closed.
        guard lstat(directory.path,&path) == 0, path.st_dev == pinned.st_dev, path.st_ino == pinned.st_ino,
              path.st_mode & 0o7777 == 0o700 else { throw EngineeringIssue.denied }
        guard renameatx_np(fd,temp,fd,name,UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw EngineeringIssue.denied }
            throw EngineeringIssue.invalidReceipt
        }
        guard fstatat(fd,name,&linked,AT_SYMLINK_NOFOLLOW) == 0, linked.st_ino == st.st_ino,
              linked.st_dev == st.st_dev, linked.st_size == patch.count, linked.st_nlink == 1,
              fsync(fd) == 0 else { throw EngineeringIssue.invalidReceipt }
        return directory.appendingPathComponent(name)
    }
}
