import Foundation

// One process, one authenticated development session. Credentials never appear in argv or on disk.
package struct Bootstrap: Codable, Sendable {
    package let key: ServiceKey
    package let session: UUID
    package let grants: Grants

    package init(key: ServiceKey, grants: Grants = Grants()) {
        self.key = key
        self.session = UUID()
        self.grants = grants
    }
}

package struct Request: Codable, Sendable {
    package enum Route: Codable, Sendable {
        case changes(since: Int)
        case commit(Approved)
        case receipt(UUID, tag: Data)
        case backup
        case previewBackup
        case restore
    }
    package let version: Int
    package let session: UUID
    package let owner: UUID
    package let route: Route
    package let epoch: UUID?
    package init(_ route: Route, access: Bootstrap, owner: UUID? = nil, session: UUID? = nil, epoch: UUID? = nil) {
        self.epoch = epoch
        version = 1
        self.session = session ?? access.session
        self.owner = owner ?? access.key.owner
        self.route = route
    }
}

package struct CommitProof: Codable, Equatable, Sendable {
    package let operation: UUID
    package let digest: Data
    package init(_ operation: UUID, _ digest: Data) {
        self.operation = operation
        self.digest = digest
    }
}

package struct Response: Codable, Sendable {
    package let proof: CommitProof?
    package let snapshot: Snapshot?
    package let issue: DomainError?
    package let committed: Bool?
    package let epoch: UUID?
    package init(snapshot: Snapshot? = nil, issue: DomainError? = nil, committed: Bool? = nil, epoch: UUID? = nil, proof: CommitProof? = nil) {
        self.proof = proof
        self.epoch = epoch
        self.snapshot = snapshot
        self.issue = issue
        self.committed = committed
    }
}

package enum ProtectedFiles {
    package static func prepare(_ directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attrs = try fm.attributesOfItem(atPath: directory.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory, attrs[.posixPermissions] as? Int == 0o700,
              attrs[.ownerAccountID] as? UInt32 == getuid() else { throw DomainError.storage }
    }
    package static func write(_ data: Data, to file: URL) throws {
        try prepare(file.deletingLastPathComponent())
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

package enum Packet {
    static let maxBytes = 16 * 1024 * 1024

    package static func send<T: Encodable>(_ value: T, to file: FileHandle) throws {
        let payload = try Codec.encode(value)
        guard payload.count <= maxBytes else { throw DomainError.limit }
        var length = UInt32(payload.count).bigEndian
        try file.write(contentsOf: withUnsafeBytes(of: &length) { Data($0) } + payload)
    }

    package static func receive<T: Decodable>(_ type: T.Type, from file: FileHandle,
                                              timeout: Int32 = -1) throws -> T {
        func read(_ count: Int) throws -> Data {
            var bytes = Data()
            while bytes.count < count {
                var descriptor = pollfd(fd: file.fileDescriptor, events: Int16(POLLIN), revents: 0)
                guard poll(&descriptor, 1, timeout) > 0,
                      let more = try file.read(upToCount: count - bytes.count), !more.isEmpty
                else { throw DomainError.unavailable }
                bytes.append(more)
            }
            return bytes
        }
        let length = try read(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (1...maxBytes).contains(length) else { throw DomainError.invalid }
        return try Codec.decode(type, read(length))
    }
}
