import Foundation
import CryptoKit

/// Only called on explicit grant or read. The opaque digest binds to one
/// profile and the actual credential/selection without exposing it.
package enum AgentServiceBinding {
    private static func digest(_ fields: [String]) -> String {
        // Length-prefixed fields avoid delimiter collisions. No raw fields
        // are returned, logged, saved in the project/archive or sent to a model.
        var data = Data("main.agent-service-read.binding.v1".utf8)
        for value in fields {
            let bytes = Data(value.utf8)
            data.append(Data(String(bytes.count).utf8)); data.append(58); data.append(bytes)
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    package static func gmail(_ credential: GmailCredential, profile: String) -> String? {
        guard credential.isValid, !profile.isEmpty else { return nil }
        return digest(["gmail.readonly.headers", profile, credential.config.clientID,
                       credential.config.clientSecret, credential.refreshToken])
    }

    package static func todoist(_ token: String, profile: String) -> String? {
        guard (20...256).contains(token.utf8.count), !profile.isEmpty,
              token.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                                     (97...122).contains($0) || [45, 95, 46].contains($0) }) else { return nil }
        return digest(["todoist.read.today.overdue", profile, token])
    }

    package static func calendar(_ selected: [String], profile: String) -> String? {
        guard !profile.isEmpty, !selected.isEmpty, selected.count <= 200,
              Set(selected).count == selected.count,
              selected.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 4096 }) else { return nil }
        return digest(["calendar.read.selected8days", profile] + selected.sorted())
    }
}
