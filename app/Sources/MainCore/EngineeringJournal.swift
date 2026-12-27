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

    func export(_ patch: Data) throws -> URL {
        let name = "review.patch"
        var pinned = stat(), path = stat()
        guard try load().status == .accepted, fstat(fd,&pinned) == 0,
              lstat(directory.path,&path) == 0, path.st_dev == pinned.st_dev,
              path.st_ino == pinned.st_ino, path.st_mode & 0o7777 == 0o700
        else { throw EngineeringIssue.denied }
        let file = openat(fd, name, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard file >= 0 else { throw EngineeringIssue.denied }
        let stream = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? stream.close() }
        try stream.write(contentsOf: patch)
        try stream.synchronize()
        try stream.seek(toOffset: 0)
        var linked = stat(), st = stat()
        guard fstat(file,&st) == 0, st.st_mode & 0o7777 == 0o600, st.st_nlink == 1,
              fstatat(fd,name,&linked,AT_SYMLINK_NOFOLLOW) == 0, linked.st_ino == st.st_ino,
              try stream.read(upToCount: patch.count+1) == patch, fsync(fd) == 0
        else { throw EngineeringIssue.invalidReceipt }
        return directory.appendingPathComponent(name)
    }
}
