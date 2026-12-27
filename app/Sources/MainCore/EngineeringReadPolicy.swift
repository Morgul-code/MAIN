import Foundation

package enum EngineeringReadIssue: Error, Equatable, Sendable {
    case denied, unsafeRoot, unsafePath, inaccessible, staleSelection, changed, tooLarge, unsupportedText, sensitiveText
}

/// Narrow inspection policy, separate from the fictional engineering job
/// schema. These are names only, never persisted or interpreted as commands.
package enum EngineeringReadPolicy {
    package static let fileLimit = 64 * 1024
    package static let entryLimit = 2_000
    package static let resultLimit = 128
    package static let depthLimit = 6

    private static let forbidden = [
        "credential", "secret", "password", "passwd", "private_key", "private-key", "apikey", "api_key", "api-key",
        "access_token", "access-token", "refresh_token", "refresh-token", "auth_token", "auth-token", "id_token",
        "client_secret", "client-secret", "service-account", "service_account", "keychain", "id_rsa", "id_ed25519",
        "cookie", "wallet", "netrc", "privatekeys", "private-keys", "session-token"
    ]
    private static let directories: Set<String> = [
        "node_modules", "vendor", "pods", "carthage", "build", "dist", "target", "coverage", "cache", "caches",
        "venv", "virtualenv", "__pycache__", "deriveddata", "bin", "obj", "packages", "bower_components",
        "library", "keychains", "application support", "containers", "group containers", "mail", "messages",
        "passwords", "secrets", "credentials"
    ]
    private static let filenames: Set<String> = [
        "config.json", "config.yaml", "config.yml", "config.toml", "settings.json", "settings.yml", "settings.yaml",
        "auth.json", "token.json", "google-services.json", "local.properties", "database.yml", "database.yaml",
        "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "composer.lock", "gradle.lockfile", "known_hosts",
        "authorized_keys", "hosts", "session.json", "sessions.json", "tokens.json", "keys.json"
    ]
    private static let textExtensions: Set<String> = [
        "swift", "m", "mm", "h", "js", "mjs", "cjs", "jsx", "ts", "tsx", "py", "go", "java", "kt", "kts", "rs", "c",
        "cpp", "hpp", "cs", "css", "scss", "html", "svelte", "vue", "md", "markdown", "txt", "json", "yaml", "yml",
        "toml", "xml", "sql", "graphql", "gql", "gradle", "sh", "rb", "php", "lua", "dart", "proto"
    ]
    private static let extensionless: Set<String> = ["readme", "license", "copying", "makefile", "dockerfile", "rakefile"]
    private static let denyBroadRoot: Set<String> = [
        "desktop", "documents", "downloads", "library", "users", "home", "volumes", "private", "var", "tmp",
        "root", "public", "pictures", "music", "movies", "applications", "system", "t", "temporaryitems"
    ]
    private static let denySystemRoot: Set<String> = [
        "system", "library", "applications", "etc", "usr", "bin", "sbin", "dev", "proc", "sys", "boot", "root"
    ]
    private static func cleanName(_ value: String, asciiOnly: Bool) -> Bool {
        guard (1...240).contains(value.utf8.count), value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.hasPrefix("."), !value.contains("/"), !value.contains("\\"),
              value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) &&
                   ![0x202A,0x202B,0x202C,0x202D,0x202E,0x2066,0x2067,0x2068,0x2069].contains($0.value) })
        else { return false }
        if asciiOnly {
            guard value.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                (48...57).contains($0) || [45, 46, 95].contains($0) }) else { return false }
        }
        let lower = value.lowercased()
        return !forbidden.contains(where: lower.contains) && !filenames.contains(lower) &&
            lower.range(of: #"(?i)(?:sk-[a-z0-9_-]{12,}|gh[pousr]_[a-z0-9_]{12,}|github_pat_[a-z0-9_]{12,}|aiza[a-z0-9_-]{20,}|xox[baprs]-[a-z0-9-]{12,})"#, options: .regularExpression) == nil
    }
    package static func directoryName(_ value: String) -> Bool {
        guard cleanName(value, asciiOnly: true) else { return false }
        let lower = value.lowercased()
        return !directories.contains(lower) &&
            ![".app",".bundle",".framework",".xcassets",".xcodeproj",".xcworkspace"].contains(where: lower.hasSuffix)
    }
    package static func fileName(_ value: String) -> Bool {
        guard cleanName(value, asciiOnly: true) else { return false }
        let lower = value.lowercased()
        let stem = lower.split(separator: ".", maxSplits: 1).first.map(String.init) ?? lower
        guard !["token","tokens","key","keys","session","sessions","auth","env","ssh"].contains(stem) else { return false }
        if extensionless.contains(lower) { return true }
        guard let dot = lower.lastIndex(of: "."), lower.distance(from: lower.startIndex, to: dot) > 0 else { return false }
        let ext = String(lower[lower.index(after: dot)...])
        // Configuration/data files frequently carry local credentials. No
        // arbitrary configuration import; inspect ordinary source only.
        if ["json","yaml","yml","toml","xml"].contains(ext),
           ["config","settings","database","local","provider","account","profile","env"].contains(stem) { return false }
        return textExtensions.contains(ext)
    }

    /// Absolute picker path lexical validation. Permit ordinary Unicode root
    /// directory components (not relative preview components). Never resolve
    /// symlinks or normalize dot segments; the native host opens every
    /// component from the root descriptor without following links.
    package static func rootComponents(_ path: String) -> [String]? {
        guard path.hasPrefix("/"), !path.hasSuffix("/"), path.utf8.count <= 4_096 else { return nil }
        let components = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard (3...32).contains(components.count), let first = components.first, let last = components.last,
              !denySystemRoot.contains(first.lowercased()), !denyBroadRoot.contains(last.lowercased()),
              components.allSatisfy({ cleanName($0, asciiOnly: false) && !directories.contains($0.lowercased()) })
        else { return nil }
        if first.lowercased() == "private", components.count >= 2,
           ["etc","dev","system"].contains(components[1].lowercased()) { return nil }
        return components
    }

    /// Only the URL boundary may remove one explicit directory-hint slash.
    /// No resolving, standardizing, collapsing separators or dot handling.
    /// Raw path validation remains unchanged (including trailing slash denial).
    package static func pickerRootComponents(_ path: String, directoryHint: Bool) -> [String]? {
        if path.hasSuffix("/") {
            guard directoryHint else { return nil }
            return rootComponents(String(path.dropLast()))
        }
        return rootComponents(path)
    }

    package static func relativeComponents(_ path: String) -> [String]? {
        guard (1...240).contains(path.utf8.count) else { return nil }
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard (1...(depthLimit + 1)).contains(components.count), let last = components.last,
              fileName(last), components.dropLast().allSatisfy(directoryName) else { return nil }
        return components
    }

    /// Screening is conservative, not a proof of secret absence. Only local
    /// UTF-8 previews; never send the bytes to a model or persist them.
    package static func validateText(_ data: Data) throws -> String {
        guard data.count <= fileLimit else { throw EngineeringReadIssue.tooLarge }
        guard let text = String(data: data, encoding: .utf8),
              text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) ||
                  [9,10,13].contains($0.value) }),
              !text.unicodeScalars.contains(where: { [0x202A,0x202B,0x202C,0x202D,0x202E,0x2066,0x2067,0x2068,0x2069].contains($0.value) })
        else { throw EngineeringReadIssue.unsupportedText }
        let patterns = [
            #"(?i)-----BEGIN [A-Z0-9 ]*(?:PRIVATE KEY|CERTIFICATE|ENCRYPTED DATA)-----"#,
            #"(?i)(?:api[_-]?key|password|passwd|secret|credential[s]?|token|authorization|access[_-]?token|refresh[_-]?token|client[_-]?secret|private[_-]?key|secret[_-]?key|database[_-]?url|aws[_-]?(?:secret|access))\s*["']?\s*[:=]\s*["']?[^\s,;}]+"#,
            #"(?i)\bbearer\s+[A-Za-z0-9._~+/-]{8,}"#,
            #"(?i)(?:AIza[0-9A-Za-z_-]{20,}|sk-[0-9A-Za-z_-]{12,}|gh[pousr]_[0-9A-Za-z_]{12,}|github_pat_[0-9A-Za-z_]{12,}|xox[baprs]-[0-9A-Za-z-]{12,}|AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16})"#,
            #"eyJ[0-9A-Za-z_-]{8,}\.[0-9A-Za-z_-]{8,}\.[0-9A-Za-z_-]{8,}"#,
            #"(?i)(?:https?|postgres(?:ql)?|mysql|mongodb(?:\+srv)?|redis|amqp)://[^/\s:@]+:[^/\s@]+@"#,
            #"(?i)(?:file://|(?:^|[\s"'=])(?:~/|/(?:Users|home|private|var|tmp|Volumes|etc|opt|Library|root|usr|Applications|System|data|mnt|srv)/|[a-z]:\\))"#,
            #"(?i)\b(?:ssh-rsa|ssh-ed25519)\s+[A-Za-z0-9+/=]{24,}"#
        ]
        guard !patterns.contains(where: { text.range(of: $0, options: .regularExpression) != nil }) else {
            throw EngineeringReadIssue.sensitiveText
        }
        return text
    }
}

package struct EngineeringReadEntry: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let relativePath: String
    package let byteCount: Int
    init(id: UUID = UUID(), relativePath: String, byteCount: Int) throws {
        guard EngineeringReadPolicy.relativeComponents(relativePath) != nil,
              (0...EngineeringReadPolicy.fileLimit).contains(byteCount) else { throw EngineeringReadIssue.unsafePath }
        self.id = id; self.relativePath = relativePath; self.byteCount = byteCount
    }
}

/// Volatile, project-bound list. A stale selection or arbitrary relative
/// path cannot open anything; the owner must select an actual row ID.
package struct EngineeringReadIndex: Equatable, Sendable {
    package let scopeID: UUID
    package let projectID: UUID
    package let entries: [EngineeringReadEntry]
    package let truncated: Bool
    package let omitted: Int
    init(scopeID: UUID, projectID: UUID, entries: [EngineeringReadEntry], truncated: Bool, omitted: Int) throws {
        guard entries.count <= EngineeringReadPolicy.resultLimit, omitted >= 0,
              omitted <= EngineeringReadPolicy.entryLimit,
              Set(entries.map(\.id)).count == entries.count,
              Set(entries.map(\.relativePath)).count == entries.count else { throw EngineeringReadIssue.unsafePath }
        self.scopeID = scopeID; self.projectID = projectID; self.entries = entries
        self.truncated = truncated; self.omitted = omitted
    }
    package func selected(scopeID: UUID, projectID: UUID, entryID: UUID,
                          ownerConfirmed: Bool) throws -> EngineeringReadEntry {
        guard ownerConfirmed else { throw EngineeringReadIssue.denied }
        guard self.scopeID == scopeID, self.projectID == projectID,
              let entry = entries.first(where: { $0.id == entryID }) else { throw EngineeringReadIssue.staleSelection }
        return entry
    }
}
package struct EngineeringReadPreview: Equatable, Sendable {
    package let scopeID: UUID
    package let revision: UUID
    package let entry: EngineeringReadEntry
    package let text: String
}
