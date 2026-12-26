import Foundation
import Darwin
import MainDomain

package extension ProjectTextCopy {
    /// Explicit local file picker selection only. Open final node without
    /// following links, read a bounded regular UTF-8 file; no path is stored.
    static func readSelected(_ url: URL, now: Date = Date()) throws -> Self {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              acceptsName(url.lastPathComponent) else { throw DomainError.invalid }
        let grant = url.startAccessingSecurityScopedResource()
        defer { if grant { url.stopAccessingSecurityScopedResource() } }
        let fd: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        }
        guard fd >= 0 else { throw DomainError.storage }
        defer { Darwin.close(fd) }
        var statBuffer = stat()
        guard fstat(fd, &statBuffer) == 0, (statBuffer.st_mode & S_IFMT) == S_IFREG,
              statBuffer.st_size > 0 else { throw DomainError.invalid }
        guard statBuffer.st_size <= maxBytes else { throw DomainError.limit }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var data = Data()
        while data.count <= maxBytes {
            let block = try handle.read(upToCount: min(4096, maxBytes + 1 - data.count)) ?? Data()
            if block.isEmpty { break }
            data.append(block)
            if data.count > maxBytes { throw DomainError.limit }
        }
        guard data.count <= maxBytes, let text = String(data: data, encoding: .utf8) else { throw DomainError.invalid }
        return try Self(name: url.lastPathComponent, text: text, now: now)
    }
}
