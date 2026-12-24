import Foundation
import CryptoKit

// The device root is unrelated to the server's data key. Only the public key is provisioned.
package struct DeviceIdentity: Codable, Sendable {
    package let id: UUID
    package let keys: ProfileKeys
    package init(owner: UUID, id: UUID = UUID()) {
        self.id = id
        self.keys = ProfileKeys(owner: owner)
    }
    private func signingKey() throws -> Curve25519.Signing.PrivateKey {
        try .init(rawRepresentation: keys.scoped("MAIN/device/signing/v1"))
    }
    package func registration(grants: Grants, maintenance: Bool = false, expires: Date) throws -> DeviceGrant {
        .init(owner: keys.owner, id: id, publicKey: try signingKey().publicKey.rawRepresentation,
              grants: grants, maintenance: maintenance, expires: expires)
    }
    package func sign(_ operation: RemoteOperation, epoch: UUID?, restrictions: Grants = Grants(),
                      nonce: UUID = UUID(), issued: Date = Date()) throws -> DeviceRequest {
        let body = DeviceCommand(version: 1, owner: keys.owner, device: id, epoch: epoch, nonce: nonce,
                                 issued: issued, restrictions: restrictions, operation: operation)
        let bytes = try Codec.encode(body)
        guard bytes.count <= DeviceRequest.bodyLimit else { throw DomainError.limit }
        return DeviceRequest(payload: bytes, signature: try signingKey().signature(for: DeviceRequest.prefix + bytes))
    }
}

package struct DeviceGrant: Codable, Sendable {
    package let owner: UUID
    package let id: UUID
    package let publicKey: Data
    package var grants: Grants
    package var maintenance: Bool
    package var expires: Date
    package var revoked: Bool = false

    package func effective(_ restrictions: Grants) -> Grants {
        grants.restricted(by: restrictions)
    }
}

// There is deliberately no restore, grant, enrollment, generic SQL or external execution route.
package enum RemoteOperation: Codable, Sendable {
    case changes(since: Int)
    case commit(Approval)
    case receipt(UUID, digest: Data)
    case backup
    case previewBackup

    package static func digest(_ operation: Mutation) throws -> Data {
        Data(SHA256.hash(data: try Codec.encode(operation)))
    }
}

package struct DeviceCommand: Codable, Sendable {
    package let version: Int
    package let owner, device: UUID
    package let epoch: UUID?
    package let nonce: UUID
    package let issued: Date
    package let restrictions: Grants
    package let operation: RemoteOperation
}

package struct DeviceRequest: Codable, Sendable {
    package static let bodyLimit = 256 * 1024
    static let prefix = Data("MAIN/device/v1\0".utf8)
    package let payload, signature: Data
    package init(payload: Data, signature: Data) {
        self.payload = payload
        self.signature = signature
    }
    package func verify(_ grant: DeviceGrant) throws {
        guard signature.count == 64, payload.count <= Self.bodyLimit, !grant.revoked,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: grant.publicKey),
              key.isValidSignature(signature, for: Self.prefix + payload) else { throw DomainError.forbidden }
    }
}

package enum LabFiles {
    package static func read<T: Decodable>(_ type: T.Type, at file: URL) throws -> T {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw DomainError.storage }
        let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? stream.close() }
        var attrs = stat()
        guard fstat(fd, &attrs) == 0, attrs.st_mode & S_IFMT == S_IFREG,
              attrs.st_uid == getuid(), attrs.st_mode & 0o777 == 0o600, attrs.st_nlink == 1,
              attrs.st_size > 0, attrs.st_size <= 65536,
              let data = try stream.read(upToCount: 65537), data.count == attrs.st_size
        else { throw DomainError.storage }
        return try Codec.decode(type, data)
    }
    package static func create<T: Encodable>(_ value: T, at file: URL) throws {
        try ProtectedFiles.prepare(file.deletingLastPathComponent())
        let bytes = try Codec.encode(value)
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw DomainError.storage }
        let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try stream.write(contentsOf: bytes)
        try stream.synchronize()
        try stream.close()
    }
}
