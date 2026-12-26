import Foundation
import Security
import CryptoKit
import Darwin
import MainDomain

package protocol ServerConnection: Sendable {
    var networked: Bool { get }
    func expect(epoch: UUID?) async
    func call(_ route: Request.Route) async throws -> Response
    func configure(_ grants: Grants) async
    func disconnect() async
}

extension ServerConnection {
    package var networked: Bool { false }
    package func expect(epoch: UUID?) async {}
}

package actor DevServer: ServerConnection {
    let binary: URL
    let directory: URL
    let key: ServiceKey
    private var epoch: UUID?
    package func expect(epoch: UUID?) async { self.epoch = epoch }
    private var grants = Grants()
    private var running: (Process, FileHandle, FileHandle, Bootstrap)?

    package init(binary: URL, directory: URL, key: ServiceKey) {
        self.binary = binary
        self.directory = directory
        self.key = key
    }

    package func configure(_ next: Grants) {
        guard next != grants else { return }
        disconnect()
        grants = next
    }

    private func start() throws {
        try ProtectedFiles.prepare(directory)
        let child = Process(), input = Pipe(), output = Pipe()
        child.currentDirectoryURL = directory
        child.executableURL = binary
        child.arguments = ["--stdio"]
        child.environment = ["PATH": "/usr/bin:/bin"]
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        signal(SIGPIPE, SIG_IGN)
        try child.run()
        let access = Bootstrap(key: key, grants: grants)
        running = (child, input.fileHandleForWriting, output.fileHandleForReading, access)
        try Packet.send(access, to: input.fileHandleForWriting)
    }

    package func call(_ route: Request.Route) async throws -> Response {
        do {
            if running == nil { try start() }
            guard let (server, input, output, access) = running, server.isRunning else { throw DomainError.unavailable }
            try Packet.send(Request(route, access: access, epoch: epoch), to: input)
            return try Packet.receive(Response.self, from: output, timeout: 5000)
        } catch {
            disconnect()
            throw (error as? DomainError) ?? .unavailable
        }
    }

    package func disconnect() {
        guard let (process, input, output, _) = running else { return }
        try? input.close()
        try? output.close()
        if process.isRunning { process.terminate() }
        running = nil
    }
}

/// Directory-specific namespace. A copied marker at another path must never
/// silently reopen the original installation's key. Moving data requires an
/// explicit encrypted export/restore, not copying a live profile directory.
package struct ProfileNamespace: Sendable {
    package let directory: URL
    package let scope: String
    package init(directory: URL) {
        self.directory = directory.standardizedFileURL.resolvingSymlinksInPath()
        scope = SHA256.hash(data: Data(self.directory.path.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    package var accountService: String { "local.main.daily.accounts.v2." + scope }
    package var geminiService: String { "local.main.daily.gemini.v2." + scope }
    var marker: URL { directory.appendingPathComponent("profile-identity.v2.json") }
    private struct Marker: Codable { let id: UUID; let scope: String }
    package func openKeys() throws -> ProfileKeys {
        try ProtectedFiles.prepare(directory)
        let fm = FileManager.default
        let identity: Marker
        let create: Bool
        if fm.fileExists(atPath: marker.path) {
            let attrs = try fm.attributesOfItem(atPath: marker.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  attrs[.posixPermissions] as? Int == 0o600,
                  attrs[.ownerAccountID] as? UInt32 == getuid(),
                  let size = attrs[.size] as? NSNumber, size.intValue <= 4096 else { throw DomainError.storage }
            identity = try Codec.decode(Marker.self, Data(contentsOf: marker))
            guard identity.scope == scope else { throw DomainError.storage }
            create = false
        } else {
            // Missing marker in a nonempty directory is a recovery issue,
            // not permission to generate a replacement encryption key.
            guard try fm.contentsOfDirectory(atPath: directory.path).isEmpty else { throw DomainError.storage }
            identity = Marker(id: UUID(), scope: scope)
            try Codec.encode(identity).write(to: marker, options: .withoutOverwriting)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path)
            create = true
        }
        let service = "local.main.daily.profile.v2." + scope + "." + identity.id.uuidString.lowercased()
        return try ProfileVault.open(service: service, create: create)
    }
}

package enum ProfileVault {
    package static func open(service: String = "local.main.m1.synthetic.v1", create: Bool) throws -> ProfileKeys {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "development",
            kSecAttrSynchronizable: false
        ]
        var search = query
        search[kSecReturnData] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        if status == errSecSuccess, let bytes = item as? Data {
            return try Codec.decode(ProfileKeys.self, bytes)
        }
        guard status == errSecItemNotFound && create else { throw DomainError.storage }
        let keys = ProfileKeys()
        var insert = query
        insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        insert[kSecValueData] = try Codec.encode(keys)
        guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { throw DomainError.storage }
        return keys
    }
}
