import Darwin
import Foundation

struct EngineeringTree: Codable, Sendable {
    let files: [String:String]
    let tests: [String]

    init(files: [String:String]) throws {
        self.files = files
        tests = files.keys.filter { path in
            let parts = path.lowercased().split(separator: "/")
            let name = String(parts.last ?? "")
            return name.hasPrefix("test") || name.hasSuffix("_test.py") || parts.contains("tests")
        }.sorted()
        guard !tests.isEmpty, tests.count < files.count,
              Set(files.keys.map { $0.lowercased() }).count == files.count else { throw EngineeringIssue.invalidPlan }
        for (path,text) in files {
            _ = try EngineeringRelativePath(path)
            guard path.hasSuffix(".py"), EngineeringReadPolicy.relativeComponents(path) != nil,
                  text.utf8.count <= 12 * 1024, !text.hasPrefix("#!"),
                  !text.contains("\r") || !text.replacingOccurrences(of: "\r\n", with: "").contains("\r")
            else { throw EngineeringIssue.unsafePath }
            let binding = try EngineeringPatchBinding(scopeID: UUID(), projectID: UUID(), entryID: UUID(),
                                                      readRevision: UUID(), relativePath: path)
            let checks = try EngineeringFileChecks.check(Data(text.utf8), binding: binding)
            guard !checks.findings.contains(where: { $0.kind == .conflictMarker }), checks.omittedFindings == 0
            else { throw EngineeringIssue.invalidPlan }
        }
    }

    var data: Data {
        get throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(self)
        }
    }
    var digest: String { get throws { EngineeringPatchHash.sha256(try data) } }

    func editing(_ edit: EngineeringEdit) throws -> Self {
        guard let source = files[edit.path], !tests.contains(edit.path),
              edit.digest == EngineeringPatchHash.sha256(Data(source.utf8)),
              (1...2048).contains(edit.before.utf8.count), (1...2048).contains(edit.after.utf8.count),
              !edit.before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !edit.after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !edit.after.contains("#"), !edit.after.contains(";"),
              edit.before != edit.after else { throw EngineeringIssue.denied }
        let bytes = Data(source.utf8), old = Data(edit.before.utf8)
        guard let found = bytes.range(of: old),
              bytes.range(of: old, in: (found.lowerBound + 1)..<bytes.endIndex) == nil
        else { throw EngineeringIssue.invalidReceipt }
        var replacement = bytes
        replacement.replaceSubrange(found, with: edit.after.utf8)
        var next = files
        next[edit.path] = try EngineeringReadPolicy.validateText(replacement)
        return try Self(files: next)
    }

    func diff(from base: Self, project: UUID) throws -> (files: [String], patch: String) {
        guard files.keys == base.files.keys, tests == base.tests else { throw EngineeringIssue.denied }
        var paths = [String](), patch = ""
        for path in files.keys.sorted() {
            let prior = Data(base.files[path]!.utf8), next = Data(files[path]!.utf8)
            guard prior != next else { continue }
            guard !tests.contains(path) else { throw EngineeringIssue.denied }
            let binding = try EngineeringPatchBinding(scopeID: UUID(), projectID: project, entryID: UUID(),
                                                      readRevision: UUID(), relativePath: path)
            let preview = try EngineeringPatchPolicy.prepare(binding: binding, base: prior, replacement: next)
            patch += try EngineeringPatchPolicy.unifiedHandoff(preview)
            paths.append(path)
        }
        guard patch.utf8.count <= 64 * 1024 else { throw EngineeringIssue.budgetDenied }
        return (paths,patch)
    }
}

/// Fresh immutable tree per revision. Exclusive creation only. Children
/// cannot read or write this directory, even when it is their working directory.
final class EngineeringCopy {
    let url: URL
    private let fd: Int32
    private var created = [(Int32,String,ino_t,Bool)]()
    private var directories = [String:Int32]()

    init() throws {
        url = URL(fileURLWithPath: "/private/tmp/MAIN-engineering-" + UUID().uuidString, isDirectory: true)
        guard mkdir(url.path, 0o700) == 0 else { throw EngineeringIssue.denied }
        fd = open(url.path, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw EngineeringIssue.denied }
        try checkRoot()
    }
    private func checkRoot() throws {
        var info = stat(), current = stat()
        guard fstat(fd, &info) == 0, lstat(url.path, &current) == 0,
              info.st_uid == getuid(), info.st_mode & 0o7777 == 0o700,
              info.st_ino == current.st_ino, info.st_dev == current.st_dev else { throw EngineeringIssue.denied }
    }

    func populate(_ tree: EngineeringTree) throws {
        try checkRoot()
        guard created.isEmpty else { throw EngineeringIssue.wrongState }
        for path in tree.files.keys.sorted() {
            guard let parts = EngineeringReadPolicy.relativeComponents(path), let name = parts.last,
                  let text = tree.files[path] else { throw EngineeringIssue.unsafePath }
            var parent = fd, prefix = ""
            for part in parts.dropLast() {
                prefix += "/" + part
                if let existing = directories[prefix] { parent = existing; continue }
                guard mkdirat(parent, part, 0o700) == 0 else { throw EngineeringIssue.denied }
                let child = openat(parent, part, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                guard child >= 0 else { throw EngineeringIssue.denied }
                directories[prefix] = child
                var info = stat()
                guard fstat(child, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o7777 == 0o700
                else { throw EngineeringIssue.denied }
                created.append((parent,part,info.st_ino,true))
                parent = child
            }
            let file = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard file >= 0 else { throw EngineeringIssue.denied }
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(file, &info) == 0, info.st_nlink == 1, info.st_uid == getuid()
            else { throw EngineeringIssue.denied }
            created.append((parent,name,info.st_ino,false))
            try handle.write(contentsOf: Data(text.utf8))
        }
    }

    @MainActor func checked(_ tree: EngineeringTree, project: UUID) throws -> Data {
        try checkRoot()
        let reader = EngineeringReadSession()
        try reader.openSelected(url, projectID: project, ownerConfirmed: true)
        defer { reader.revoke() }
        guard let index = reader.index else { throw EngineeringIssue.denied }
        _ = try reader.engineeringSnapshot(projectID: project, scopeID: index.scopeID,
            ownerConfirmed: true, exactCopy: true, matching: tree.files)
        return try tree.data
    }

    private var removed = false
    func removeOwnedFiles() {
        guard !removed else { return }
        removed = true
        for (parent,name,node,dir) in created.reversed() {
            var info = stat()
            if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_ino == node {
                _ = unlinkat(parent, name, dir ? AT_REMOVEDIR : 0)
            }
        }
        for child in directories.values { _ = close(child) }
        if (try? checkRoot()) != nil { _ = rmdir(url.path) }
        _ = close(fd)
    }
    deinit { removeOwnedFiles() }
}
