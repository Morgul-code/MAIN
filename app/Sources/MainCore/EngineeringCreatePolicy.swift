import Foundation

package enum EngineeringCreateIssue: Error, Equatable, Sendable {
    case denied, stale, invalidName, invalidText, exists, changed, uncertain
}

/// Only a new root-level Markdown/plain text document, never source code,
/// configuration, scripts, dotfiles or an existing file.
package enum EngineeringCreatePolicy {
    package static let limit = 16 * 1024
    package static func bytes(name: String, text: String) throws -> Data {
        guard name.utf8.count <= 100, EngineeringReadPolicy.fileName(name),
              EngineeringReadPolicy.relativeComponents(name) == [name],
              name.lowercased().hasSuffix(".md") || name.lowercased().hasSuffix(".txt") else {
            throw EngineeringCreateIssue.invalidName
        }
        // Prevent disguised executable/config suffix chains (e.g. .sh.txt).
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { throw EngineeringCreateIssue.invalidName }
        let data = Data(text.utf8)
        guard (1...limit).contains(data.count),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#!"),
              (try? EngineeringReadPolicy.validateText(data)) != nil else {
            throw EngineeringCreateIssue.invalidText
        }
        return data
    }
}

package struct EngineeringCreatePreview: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let scopeID: UUID
    package let projectID: UUID
    package let profileID: UUID
    package let generation: Int
    package let rootPath: String
    package let name: String
    package let text: String
    package let byteCount: Int
    package let sha256: String
}
package struct EngineeringCreateReceipt: Equatable, Sendable {
    package let name: String
    package let byteCount: Int
    package let sha256: String
}
