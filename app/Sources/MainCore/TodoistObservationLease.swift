import Foundation

/// Volatile connection proof for one explicitly fetched Todoist page.
/// It contains only the existing opaque account/profile binding and actual
/// UI selection mode; never the token, title, raw service IDs or account data.
/// A saved-token lease proves which token was used for this fetch, not the
/// current contents of Keychain; no background lookup is permitted.
package struct TodoistObservationLease: Equatable, Sendable {
    package let binding: String
    package let profile: UUID
    package let namespace: String
    package let usesSavedKey: Bool
    package let saveChoice: Bool
    package let fetched: Date

    package init?(binding: String, profile: UUID, namespace: String,
                  usesSavedKey: Bool, saveChoice: Bool, fetched: Date) {
        guard Self.validDigest(binding), Self.validDigest(namespace),
              ObservationEvent.validDate(fetched) else { return nil }
        self.binding = binding; self.profile = profile; self.namespace = namespace
        self.usesSavedKey = usesSavedKey; self.saveChoice = saveChoice; self.fetched = fetched
    }
    private static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    /// The caller rechecks its actual selected profile and mode on every
    /// presentation/action. An unsaved token must still have the exact digest
    /// of the current text field; saved mode requires that field be empty.
    package func matches(profile: UUID, namespace: String, usesSavedKey: Bool,
                         saveChoice: Bool, fetched: Date, fieldBinding: String?,
                         fieldEmpty: Bool) -> Bool {
        guard self.profile == profile, self.namespace == namespace, self.usesSavedKey == usesSavedKey,
              self.saveChoice == saveChoice, self.fetched == fetched else { return false }
        return usesSavedKey ? fieldEmpty && fieldBinding == nil : fieldBinding == binding && !fieldEmpty
    }
}
