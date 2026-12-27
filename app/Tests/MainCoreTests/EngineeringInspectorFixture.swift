import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import MainCore

/// Test-only synthetic fixture. On Darwin NSURL.resolvingSymlinksInPath
/// may remove /private from an existing path, yielding a /var symlink
/// alias that the production inspector correctly refuses. Avoid Foundation
/// canonicalization of real selections entirely. Fixtures use an owner-only
/// unique directory under the current home on macOS, and system temp on Linux.
enum EngineeringInspectorFixture {
    enum Issue: Error { case noSafeSyntheticDirectory }

    static func make(prefix: String) throws -> (URL, URL) {
        #if os(macOS)
        let parent = FileManager.default.homeDirectoryForCurrentUser
        #else
        let parent = FileManager.default.temporaryDirectory
        #endif
        guard prefix.hasPrefix("main-"), prefix.hasSuffix("-"),
              prefix.utf8.allSatisfy({ (97...122).contains($0) || $0 == 45 }) else { throw Issue.noSafeSyntheticDirectory }
        let base = parent.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        let project = base.appendingPathComponent("project", isDirectory: true)
        let fm = FileManager.default
        // mkdir is exclusive: never remove a pre-existing colliding path.
        guard mkdir(base.path, mode_t(0o700)) == 0 else { throw Issue.noSafeSyntheticDirectory }
        do {
            guard mkdir(project.path, mode_t(0o700)) == 0 else { throw Issue.noSafeSyntheticDirectory }
        } catch {
            // The UUID-owned base is the only removable fixture; no real
            // project paths or broad home directory contents are touched.
            try? fm.removeItem(at: base)
            throw error
        }

        // realpath only on our just-created synthetic project. Unlike
        // Foundation's resolvingSymlinksInPath, libc does not intentionally
        // shorten /private aliases. Never use this on owner picker input.
        let canonical = project.withUnsafeFileSystemRepresentation { path -> URL? in
            guard let path, let value = realpath(path, nil) else { return nil }
            defer { free(value) }
            guard let text = String(validatingCString: value) else { return nil }
            return URL(fileURLWithPath: text, isDirectory: true)
        }
        if let canonical, isRealAllowedDirectory(canonical) {
            return (canonical.deletingLastPathComponent(), canonical)
        }
        // Some real home paths can traverse APFS firmlinks without symbolic
        // links. Use the original test path only if that exact representation
        // independently satisfies the unchanged no-link lexical/owner policy.
        if isRealAllowedDirectory(project) { return (base, project) }
        try? fm.removeItem(at: base)
        throw Issue.noSafeSyntheticDirectory
    }

    private static func isRealAllowedDirectory(_ url: URL) -> Bool {
        guard let components = EngineeringReadPolicy.pickerRootComponents(url.path, directoryHint: url.hasDirectoryPath) else { return false }
        var path = "", info = stat()
        for component in components {
            path += "/" + component
            // Test diagnostics use only ancestor metadata, not content.
            // No symlink in the actual path passed to the production API.
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
        }
        return info.st_uid == getuid() && info.st_mode & 0o777 == 0o700
    }
}
