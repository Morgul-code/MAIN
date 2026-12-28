import Foundation
import Security

/// Passive UI/status and agent revalidation never summons SecurityAgent.
/// Explicit owner actions can still request normal macOS access. Neither
/// mode changes an item's ACL, storage, accessibility or trusted apps.
package enum KeychainReadMode: Sendable, Equatable {
    case interactive, silent

    func applying(to request: [CFString: Any]) -> [CFString: Any] {
        var result = request
        if self == .silent {
            // The file-based macOS Keychain is used by existing MAIN vaults.
            // A denied silent read remains an error, never "no saved key".
            result[kSecUseAuthenticationUI] = kSecUseAuthenticationUIFail
        }
        return result
    }
}
