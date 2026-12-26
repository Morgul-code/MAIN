import Foundation
import Observation
import MainCore

/// One foreground application's Gmail session. Only the explicitly checked
/// Keychain option persists credentials on disk. Headers remain in RAM and
/// message text/drafts belong to the presented view only.
@Observable @MainActor final class GmailSession {
    var reader = GmailReader()
    var credential: GmailCredential?
    var saved = false
    var needsReauth = false
    var inbox: GmailInbox?

    func clearInbox() {
        reader.reset()
        reader = GmailReader()
        inbox = nil
    }

    func clear() {
        clearInbox()
        credential = nil
        saved = false
        needsReauth = false
    }

    func hasFreshInbox(now: Date = .now) -> Bool {
        guard let inbox, credential != nil else { return false }
        let age = now.timeIntervalSince(inbox.fetched)
        return age >= 0 && age < 300
    }
}
