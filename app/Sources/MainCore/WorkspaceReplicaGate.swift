import Foundation
import MainDomain
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Every cooperating Workspace writer of one encrypted profile takes the
/// same stable directory-inode lock before comparing its replica snapshot and
/// writing. An atomic file replacement alone does not serialize read/modify/write.
enum WorkspaceReplicaGate {
    static func locked<T>(directory: URL, _ body: () throws -> T) throws -> T {
        try ProtectedFiles.prepare(directory)
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw DomainError.storage }
        defer { _ = close(fd) }
        var attrs = stat()
        guard fstat(fd, &attrs) == 0, attrs.st_mode & S_IFMT == S_IFDIR,
              attrs.st_uid == getuid(), attrs.st_mode & 0o7777 == 0o700 else { throw DomainError.storage }
        // Never block the UI indefinitely if another process holds the lock.
        // A short bounded wait lets a concurrently finishing disk write settle.
        var acquired = false
        for attempt in 0..<20 {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { acquired = true; break }
            guard errno == EWOULDBLOCK || errno == EAGAIN || errno == EINTR else { throw DomainError.storage }
            if attempt < 19 { usleep(10_000) }
        }
        guard acquired else { throw DomainError.conflict }
        defer { _ = flock(fd, LOCK_UN) }
        return try body()
    }

    /// Missing is distinct from unreadable, malformed or replaced by a symlink.
    static func read(_ file: URL, maxBytes: Int? = nil) throws -> Data? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw DomainError.storage }
        let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? stream.close() }
        var attrs = stat()
        guard fstat(fd, &attrs) == 0, attrs.st_mode & S_IFMT == S_IFREG,
              attrs.st_uid == getuid(), attrs.st_mode & 0o7777 == 0o600,
              attrs.st_nlink == 1, attrs.st_size > 0,
              maxBytes.map({ $0 > 0 && $0 < Int.max && attrs.st_size <= $0 }) ?? true
        else { throw DomainError.storage }
        let bytes: Data?
        if let maxBytes { bytes = try stream.read(upToCount: maxBytes + 1) }
        else { bytes = try stream.readToEnd() }
        guard let data = bytes, data.count == attrs.st_size else { throw DomainError.damaged }
        return data
    }
}
