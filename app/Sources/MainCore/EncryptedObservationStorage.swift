import Foundation
import MainDomain
import Darwin

/// Profile-bound encrypted journal. Instantiate once per profile, using a
/// dedicated local directory; never share with a remote Workspace.
package struct EncryptedObservationStorage: ObservationStorage {
    private let file: URL
    private let cipher: Cipher
    private let context: String
    package init(directory: URL, keys: ProfileKeys) {
        file = directory.appendingPathComponent("observation-v1.bin", isDirectory: false)
        cipher = Cipher(keys.scoped("observation.v1"), label: "observation.journal.v1")
        context = "MAIN/observation/v1/" + keys.owner.uuidString
    }
    package func load() throws -> Data? {
        let fm = FileManager.default
        do {
            let attrs = try fm.attributesOfItem(atPath: file.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  attrs[.posixPermissions] as? Int == 0o600,
                  attrs[.ownerAccountID] as? UInt32 == getuid(),
                  let size = attrs[.size] as? NSNumber, size.intValue <= 12_000_000
            else { throw ObservationIssue.storage }
            return try cipher.open(Data.self, Data(contentsOf: file), context: context)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code) {
            return nil
        }
    }
    package func save(_ bytes: Data) throws {
        guard bytes.count <= 8_000_000 else { throw ObservationIssue.capacity }
        let directory = file.deletingLastPathComponent()
        try ProtectedFiles.prepare(directory)
        let temporary = directory.appendingPathComponent(".observation-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        // Validate/seal and set permissions before atomically replacing the
        // old journal. A failing chmod never damages the previous snapshot.
        try ProtectedFiles.write(try cipher.seal(bytes, context: context), to: temporary)
        guard Darwin.rename(temporary.path, file.path) == 0 else { throw ObservationIssue.storage }
    }
}
