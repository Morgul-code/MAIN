import Foundation
import Observation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Pinned descriptor for one explicitly picked local folder. Never creates
/// a bookmark or opens a fallback path; access ends when the session is
/// revoked. MAIN is currently not App Sandbox, so a picker URL can be
/// OS-readable without a security scope. If granted we retain that scope
/// until deinit, then balance stopAccessingSecurityScopedResource.
private final class EngineeringReadRoot {
    let descriptor: Int32
    let device: dev_t
    let selectedURL: URL
    private let scopedURL: URL?

    init(selected url: URL) throws {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.query == nil, url.fragment == nil, url.user == nil, url.password == nil,
              let components = EngineeringReadPolicy.pickerRootComponents(url.path, directoryHint: url.hasDirectoryPath) else {
            throw EngineeringReadIssue.unsafeRoot
        }
        #if os(macOS)
        let scoped = url.startAccessingSecurityScopedResource()
        #endif
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        do {
            guard fd >= 0 else { throw EngineeringReadIssue.inaccessible }
            // Every component, including all ancestors of the selected root,
            // must be a real directory. Never use resolvingSymlinksInPath.
            for component in components {
                let next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard next >= 0 else { throw EngineeringReadIssue.unsafeRoot }
                _ = close(fd); fd = next
            }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_uid == getuid() else { throw EngineeringReadIssue.unsafeRoot }
            descriptor = fd; device = info.st_dev; selectedURL = url
            #if os(macOS)
            scopedURL = scoped ? url : nil
            #else
            scopedURL = nil
            #endif
        } catch {
            if fd >= 0 { _ = close(fd) }
            #if os(macOS)
            if scoped { url.stopAccessingSecurityScopedResource() }
            #endif
            throw error
        }
    }
    deinit {
        _ = close(descriptor)
        #if os(macOS)
        scopedURL?.stopAccessingSecurityScopedResource()
        #endif
    }
}

private struct EngineeringReadIdentity: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let mode: mode_t
    let modifiedSeconds: Int
    let modifiedNano: Int
    let changedSeconds: Int
    let changedNano: Int
    init(_ info: stat) {
        device = info.st_dev; inode = info.st_ino; size = info.st_size; mode = info.st_mode
        #if canImport(Darwin)
        modifiedSeconds = info.st_mtimespec.tv_sec; modifiedNano = info.st_mtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec; changedNano = info.st_ctimespec.tv_nsec
        #else
        modifiedSeconds = info.st_mtim.tv_sec; modifiedNano = info.st_mtim.tv_nsec
        changedSeconds = info.st_ctim.tv_sec; changedNano = info.st_ctim.tv_nsec
        #endif
    }
    static func allowed(_ info: stat, rootDevice: dev_t) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_dev == rootDevice &&
            info.st_uid == getuid() && info.st_nlink == 1 &&
            info.st_size >= 0 && info.st_size <= EngineeringReadPolicy.fileLimit
    }
    static func directory(_ info: stat, rootDevice: dev_t) -> Bool {
        info.st_mode & S_IFMT == S_IFDIR && info.st_dev == rootDevice && info.st_uid == getuid()
    }
}

/// A bounded metadata traversal using openat/fstatat. No file contents are
/// opened here. Counts inaccessible/forbidden items without storing names.
private struct EngineeringReadWalker {
    let device: dev_t
    var entries: [EngineeringReadEntry] = []
    var identities: [UUID: EngineeringReadIdentity] = [:]
    var visited = 0
    var omitted = 0
    var truncated = false

    mutating func scan(_ descriptor: Int32, components: [String] = []) throws {
        let listing = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard listing >= 0 else { throw EngineeringReadIssue.inaccessible }
        guard let directory = fdopendir(listing) else {
            _ = close(listing); throw EngineeringReadIssue.inaccessible
        }
        defer { _ = closedir(directory) }
        while visited < EngineeringReadPolicy.entryLimit && entries.count < EngineeringReadPolicy.resultLimit {
            errno = 0
            guard let pointer = readdir(directory) else {
                if errno != 0 { truncated = true }
                return
            }
            var buffer = pointer.pointee.d_name
            let capacity = MemoryLayout.size(ofValue: buffer)
            let name = withUnsafePointer(to: &buffer) {
                $0.withMemoryRebound(to: CChar.self, capacity: capacity) {
                    String(validatingCString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            visited += 1
            guard let name, EngineeringReadPolicy.directoryName(name) || EngineeringReadPolicy.fileName(name) else {
                omitted += 1; continue
            }
            let path = components + [name]
            let relative = path.joined(separator: "/")
            guard relative.utf8.count <= 240 else { omitted += 1; truncated = true; continue }
            var info = stat()
            guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { omitted += 1; continue }
            if EngineeringReadIdentity.directory(info, rootDevice: device) && EngineeringReadPolicy.directoryName(name) {
                guard components.count < EngineeringReadPolicy.depthLimit else { omitted += 1; truncated = true; continue }
                let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard child >= 0 else { omitted += 1; continue }
                defer { _ = close(child) }
                var opened = stat()
                guard fstat(child, &opened) == 0, EngineeringReadIdentity.directory(opened, rootDevice: device),
                      info.st_ino == opened.st_ino else { omitted += 1; continue }
                do { try scan(child, components: path) }
                catch { omitted += 1; truncated = true }
            } else if EngineeringReadIdentity.allowed(info, rootDevice: device), EngineeringReadPolicy.fileName(name) {
                let entry = try EngineeringReadEntry(relativePath: relative, byteCount: Int(info.st_size))
                entries.append(entry); identities[entry.id] = EngineeringReadIdentity(info)
            } else { omitted += 1 }
        }
        // Caps are conservative even if directory happened to end exactly here.
        truncated = true
    }
}

@Observable @MainActor package final class EngineeringReadSession {
    @ObservationIgnored private var root: EngineeringReadRoot?
    @ObservationIgnored private var createHandoffPatchID: UUID?
    package var isPatchHandoffPrepared: Bool { createPreview != nil && createHandoffPatchID != nil }
    @ObservationIgnored private var createStamp: EngineeringReadIdentity?
    @ObservationIgnored private var createBytes: Data?
    package private(set) var createPreview: EngineeringCreatePreview?
    @ObservationIgnored private var identities: [UUID: EngineeringReadIdentity] = [:]
    @ObservationIgnored private var previewBytes: Data?
    @ObservationIgnored private var patchBytes: Data?
    @ObservationIgnored private var analysisRunID: UUID?
    @ObservationIgnored private var analysisClaimed = false
    package private(set) var fileCheckReport: EngineeringFileCheckReport?
    package private(set) var analysisDraft: EngineeringAnalysisDraft?
    package private(set) var analysisResult: EngineeringAnalysisResult?
    package private(set) var analysisRunning = false
    package var analysisLineCount: Int { previewBytes.map(EngineeringAnalysisPolicy.lineCount) ?? 0 }
    package private(set) var patch: EngineeringPatchPreview?
    package private(set) var verification: EngineeringPatchVerification?
    package private(set) var index: EngineeringReadIndex?
    package private(set) var preview: EngineeringReadPreview?
    package var isOpen: Bool { index != nil }

    package init() {}

    /// Must be called only from a trusted owner file-picker completion.
    /// No arbitrary string/URL command, bookmark restoration, or model
    /// invocation is connected to this entry point.
    package func openSelected(_ url: URL, projectID: UUID, ownerConfirmed: Bool) throws {
        guard ownerConfirmed else { throw EngineeringReadIssue.denied }
        revoke()
        do {
            root = try EngineeringReadRoot(selected: url)
            try scan(projectID: projectID)
        } catch {
            revoke()
            throw error
        }
    }
    package func refresh(projectID: UUID, ownerConfirmed: Bool) throws {
        guard ownerConfirmed else { throw EngineeringReadIssue.denied }
        guard index?.projectID == projectID, root != nil else { throw EngineeringReadIssue.staleSelection }
        clearPreview()
        invalidateCreate()
        do { try scan(projectID: projectID) }
        catch { revoke(); throw error }
    }
    private func scan(projectID: UUID) throws {
        guard let root else { throw EngineeringReadIssue.inaccessible }
        var walker = EngineeringReadWalker(device: root.device)
        try walker.scan(root.descriptor)
        let next = try EngineeringReadIndex(scopeID: UUID(), projectID: projectID,
            entries: walker.entries.sorted { $0.relativePath < $1.relativePath },
            truncated: walker.truncated, omitted: min(walker.omitted, EngineeringReadPolicy.entryLimit))
        identities = walker.identities
        index = next
    }

    /// User selected exactly this listed row. A new snapshot, project change,
    /// revoked session, unsupported file, metadata change, or secret-text
    /// screen prevents returning content. Only one preview lives in RAM.
    package func readSelected(scopeID: UUID, projectID: UUID, entryID: UUID, ownerConfirmed: Bool) throws {
        clearPreview()
        guard let index, let root else { throw EngineeringReadIssue.staleSelection }
        let entry = try index.selected(scopeID: scopeID, projectID: projectID, entryID: entryID, ownerConfirmed: ownerConfirmed)
        guard let expected = identities[entry.id],
              let components = EngineeringReadPolicy.relativeComponents(entry.relativePath) else { throw EngineeringReadIssue.unsafePath }
        let bytes = try read(root: root, components: components, expected: expected)
        let text = try EngineeringReadPolicy.validateText(bytes)
        guard self.index?.scopeID == scopeID, self.index?.projectID == projectID else {
            throw EngineeringReadIssue.staleSelection
        }
        previewBytes = bytes
        preview = EngineeringReadPreview(scopeID: scopeID, revision: UUID(), entry: entry, text: text)
    }

    /// Traverse again from the pinned root for each explicit read, with no
    /// symlink following. Verify the enumerated regular file identity before
    /// and after reading, and re-check the full path after the read.
    private func openedParent(root: EngineeringReadRoot, components: [String]) throws -> Int32 {
        var current = openat(root.descriptor, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard current >= 0 else { throw EngineeringReadIssue.inaccessible }
        do {
            for part in components.dropLast() {
                let next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard next >= 0 else { throw EngineeringReadIssue.changed }
                var attrs = stat()
                guard fstat(next, &attrs) == 0, EngineeringReadIdentity.directory(attrs, rootDevice: root.device) else {
                    _ = close(next); throw EngineeringReadIssue.changed
                }
                _ = close(current); current = next
            }
            return current
        } catch { _ = close(current); throw error }
    }
    private func currentEntry(parent: Int32, name: String, device: dev_t, expected: EngineeringReadIdentity) -> Bool {
        var attrs = stat()
        return fstatat(parent, name, &attrs, AT_SYMLINK_NOFOLLOW) == 0 &&
            EngineeringReadIdentity.allowed(attrs, rootDevice: device) && EngineeringReadIdentity(attrs) == expected
    }
    private func read(root: EngineeringReadRoot, components: [String], expected: EngineeringReadIdentity) throws -> Data {
        guard let name = components.last else { throw EngineeringReadIssue.unsafePath }
        let parent = try openedParent(root: root, components: components)
        defer { _ = close(parent) }
        guard currentEntry(parent: parent, name: name, device: root.device, expected: expected) else { throw EngineeringReadIssue.changed }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw EngineeringReadIssue.changed }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat()
        guard fstat(fd, &before) == 0, EngineeringReadIdentity.allowed(before, rootDevice: root.device),
              EngineeringReadIdentity(before) == expected else { throw EngineeringReadIssue.changed }
        var data = Data()
        while data.count <= EngineeringReadPolicy.fileLimit {
            let count = min(4096, EngineeringReadPolicy.fileLimit + 1 - data.count)
            guard let block = try handle.read(upToCount: count), !block.isEmpty else { break }
            data.append(block)
            guard data.count <= EngineeringReadPolicy.fileLimit else { throw EngineeringReadIssue.tooLarge }
        }
        var after = stat()
        guard fstat(fd, &after) == 0, EngineeringReadIdentity.allowed(after, rootDevice: root.device),
              EngineeringReadIdentity(after) == expected, data.count == expected.size else { throw EngineeringReadIssue.changed }
        // The entire relative path must still identify the listed inode,
        // not merely the descriptor that may have been renamed meanwhile.
        let verifiedParent = try openedParent(root: root, components: components)
        defer { _ = close(verifiedParent) }
        guard currentEntry(parent: verifiedParent, name: name, device: root.device, expected: expected) else {
            throw EngineeringReadIssue.changed
        }
        return data
    }

    /// Reopen the exact picker path without resolving symlinks. The reopened
    /// directory must be the same owner-owned inode as our pinned descriptor.
    private func freshCreateRoot(_ root: EngineeringReadRoot) throws -> EngineeringReadIdentity {
        let reopened: EngineeringReadRoot
        do { reopened = try EngineeringReadRoot(selected: root.selectedURL) }
        catch { throw EngineeringCreateIssue.changed }
        var original = stat(), current = stat()
        guard fstat(root.descriptor, &original) == 0, fstat(reopened.descriptor, &current) == 0,
              EngineeringReadIdentity.directory(original, rootDevice: root.device),
              EngineeringReadIdentity.directory(current, rootDevice: root.device),
              original.st_ino == current.st_ino,
              original.st_mode & 0o7022 == 0,
              EngineeringReadIdentity(original) == EngineeringReadIdentity(current) else {
            throw EngineeringCreateIssue.changed
        }
        return EngineeringReadIdentity(original)
    }

    private func assertAbsent(_ root: EngineeringReadRoot, name: String) throws {
        var existing = stat()
        if fstatat(root.descriptor, name, &existing, AT_SYMLINK_NOFOLLOW) == 0 {
            throw EngineeringCreateIssue.exists
        }
        guard errno == ENOENT else { throw EngineeringCreateIssue.changed }
    }

    package func invalidateCreate() {
        createPreview = nil; createStamp = nil; createBytes = nil; createHandoffPatchID = nil
    }

    package func prepareCreate(scopeID: UUID, projectID: UUID, profileID: UUID,
                               generation: Int, name: String, text: String,
                               ownerConfirmed: Bool) throws -> EngineeringCreatePreview {
        invalidateCreate()
        guard ownerConfirmed else { throw EngineeringCreateIssue.denied }
        guard let index, index.scopeID == scopeID, index.projectID == projectID,
              let root, !analysisRunning else { throw EngineeringCreateIssue.stale }
        let bytes = try EngineeringCreatePolicy.bytes(name: name, text: text)
        let stamp = try freshCreateRoot(root)
        try assertAbsent(root, name: name)
        guard try freshCreateRoot(root) == stamp else { throw EngineeringCreateIssue.changed }
        let draft = EngineeringCreatePreview(id: UUID(), scopeID: scopeID, projectID: projectID,
            profileID: profileID, generation: generation, rootPath: root.selectedURL.path, name: name, text: text,
            byteCount: bytes.count, sha256: EngineeringPatchHash.sha256(bytes))
        createPreview = draft; createStamp = stamp; createBytes = bytes
        return draft
    }

    /// No arbitrary .patch creation. The owner can export solely an exact
    /// checked diff derived from the current bound source and draft.
    package func preparePatchHandoff(previewID: UUID, scopeID: UUID, projectID: UUID,
                                     entryID: UUID, readRevision: UUID, replacement: String,
                                     profileID: UUID, generation: Int,
                                     ownerConfirmed: Bool) throws -> EngineeringCreatePreview {
        invalidateCreate()
        guard ownerConfirmed, !analysisRunning, verification?.previewID == previewID,
              let root else { throw EngineeringCreateIssue.denied }
        _ = try verifyPatch(previewID: previewID, scopeID: scopeID, projectID: projectID,
                            entryID: entryID, readRevision: readRevision,
                            replacement: replacement, ownerConfirmed: true)
        guard let patch, patch.id == previewID else { throw EngineeringPatchIssue.stalePreview }
        let output = try EngineeringPatchPolicy.unifiedHandoff(patch)
        let bytes = Data(output.utf8)
        let name = "MAIN-review-" + previewID.uuidString.lowercased() + ".patch"
        let stamp = try freshCreateRoot(root)
        try assertAbsent(root, name: name)
        guard try freshCreateRoot(root) == stamp else { throw EngineeringCreateIssue.changed }
        let draft = EngineeringCreatePreview(id: UUID(), scopeID: scopeID, projectID: projectID,
            profileID: profileID, generation: generation, rootPath: root.selectedURL.path, name: name, text: output,
            byteCount: bytes.count, sha256: EngineeringPatchHash.sha256(bytes))
        createPreview = draft; createStamp = stamp; createBytes = bytes; createHandoffPatchID = previewID
        return draft
    }

    package func patchHandoffMatchesReplacement(_ replacement: String) -> Bool {
        isPatchHandoffPrepared && Data(replacement.utf8) == patchBytes
    }

    private func recheckHandoff(_ patchID: UUID) throws -> Data {
        guard let patch, patch.id == patchID, let patchBytes,
              let replacement = String(data: patchBytes, encoding: .utf8) else {
            throw EngineeringPatchIssue.stalePreview
        }
        _ = try verifyPatch(previewID: patchID, scopeID: patch.binding.scopeID,
            projectID: patch.binding.projectID, entryID: patch.binding.entryID,
            readRevision: patch.binding.readRevision, replacement: replacement, ownerConfirmed: true)
        return Data(try EngineeringPatchPolicy.unifiedHandoff(patch).utf8)
    }

    /// The ONLY write entry point: exclusive creation in the selected root.
    /// No replacement, chmod, execution or deletion. A noncooperating process
    /// can still rename this directory after the last check or change its own
    /// files. The held descriptor ensures we never follow a substituted path.
    /// On any uncertain I/O after O_EXCL, never retry or unlink: POSIX does not
    /// provide an atomic compare-inode-and-unlink operation.
    package func commitCreate(previewID: UUID, scopeID: UUID, projectID: UUID,
                              profileID: UUID, generation: Int, name: String, text: String,
                              ownerConfirmed: Bool) throws -> EngineeringCreateReceipt {
        defer { invalidateCreate() }
        guard ownerConfirmed else { throw EngineeringCreateIssue.denied }
        guard let draft = createPreview, draft.id == previewID, draft.scopeID == scopeID,
              draft.projectID == projectID, draft.profileID == profileID, draft.generation == generation,
              draft.name == name, let bytes = createBytes, let stamp = createStamp,
              index?.scopeID == scopeID, index?.projectID == projectID,
              let root, !analysisRunning else { throw EngineeringCreateIssue.stale }
        let handoff = createHandoffPatchID
        let reviewed: Data
        if let handoff {
            guard name == "MAIN-review-" + handoff.uuidString.lowercased() + ".patch",
                  Data(text.utf8) == bytes else { throw EngineeringCreateIssue.stale }
            reviewed = try recheckHandoff(handoff)
        } else {
            reviewed = try EngineeringCreatePolicy.bytes(name: name, text: text)
        }
        guard reviewed == bytes, EngineeringPatchHash.sha256(bytes) == draft.sha256 else {
            throw EngineeringCreateIssue.stale
        }
        try assertAbsent(root, name: name)
        guard try freshCreateRoot(root) == stamp else { throw EngineeringCreateIssue.changed }
        let fd = openat(root.descriptor, name,
            O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else {
            if errno == EEXIST { throw EngineeringCreateIssue.exists }
            throw EngineeringCreateIssue.changed
        }
        // At this point creation may have happened. Never leave a stale
        // reusable preview, delete the path or claim nothing was changed.
        defer { _ = close(fd); revoke() }
        var initial = stat()
        guard fstat(fd, &initial) == 0, EngineeringReadIdentity.allowed(initial, rootDevice: root.device),
              initial.st_mode & 0o7177 == 0, initial.st_size == 0 else {
            throw EngineeringCreateIssue.uncertain
        }
        let count = bytes.withUnsafeBytes { pointer -> Int in
            guard let start = pointer.baseAddress else { return 0 }
            return write(fd, start, pointer.count)
        }
        // One bounded write, no automatic retry after uncertain results.
        guard count == bytes.count, fsync(fd) == 0 else { throw EngineeringCreateIssue.uncertain }
        var readback = Data(count: bytes.count)
        let received = readback.withUnsafeMutableBytes { pointer -> Int in
            guard let start = pointer.baseAddress else { return 0 }
            return pread(fd, start, pointer.count, 0)
        }
        guard received == bytes.count, readback == bytes else { throw EngineeringCreateIssue.uncertain }
        var finished = stat(), linked = stat()
        guard fstat(fd, &finished) == 0,
              EngineeringReadIdentity.allowed(finished, rootDevice: root.device),
              finished.st_mode & 0o7177 == 0, finished.st_size == bytes.count,
              fstatat(root.descriptor, name, &linked, AT_SYMLINK_NOFOLLOW) == 0,
              EngineeringReadIdentity(finished) == EngineeringReadIdentity(linked),
              (try? freshCreateRoot(root)) != nil else { throw EngineeringCreateIssue.uncertain }
        if let handoff {
            // The new artifact may already exist; do not retry/unlink when
            // another process changed the source during export.
            guard (try? recheckHandoff(handoff)) == bytes else { throw EngineeringCreateIssue.uncertain }
        }
        return EngineeringCreateReceipt(name: name, byteCount: bytes.count, sha256: draft.sha256)
    }

    /// Construct a complete single-file replacement diff only after the
    /// owner selects a current read preview and explicitly asks for it.
    /// No filesystem write, shell, editor invocation, or model exists here.
    package func preparePatch(scopeID: UUID, projectID: UUID, entryID: UUID, readRevision: UUID,
                              replacement: String, ownerConfirmed: Bool) throws -> EngineeringPatchPreview {
        invalidatePatch()
        guard ownerConfirmed else { throw EngineeringPatchIssue.denied }
        let base = try currentPatchBase(scopeID: scopeID, projectID: projectID, entryID: entryID, readRevision: readRevision)
        guard replacement.utf8.count <= EngineeringReadPolicy.fileLimit else { throw EngineeringReadIssue.tooLarge }
        let candidate = Data(replacement.utf8)
        let binding = try EngineeringPatchBinding(scopeID: scopeID, projectID: projectID, entryID: entryID,
            readRevision: readRevision, relativePath: base.entry.relativePath)
        let proposal = try EngineeringPatchPolicy.prepare(binding: binding, base: base.data, replacement: candidate)
        patchBytes = candidate
        patch = proposal
        return proposal
    }

    /// Explicit second check of the exact displayed preview. This is only
    /// an observation that the base still matched at that instant; it does
    /// not grant a replacement permission, nor perform an atomic rename.
    package func verifyPatch(previewID: UUID, scopeID: UUID, projectID: UUID, entryID: UUID,
                             readRevision: UUID, replacement: String, ownerConfirmed: Bool,
                             now: Date = .now) throws -> EngineeringPatchVerification {
        verification = nil
        guard ownerConfirmed else { throw EngineeringPatchIssue.denied }
        guard let patch, patch.id == previewID, patch.binding.scopeID == scopeID,
              patch.binding.projectID == projectID, patch.binding.entryID == entryID,
              patch.binding.readRevision == readRevision, let patchBytes else {
            invalidatePatch(); throw EngineeringPatchIssue.stalePreview
        }
        guard replacement.utf8.count <= EngineeringReadPolicy.fileLimit,
              Data(replacement.utf8) == patchBytes,
              EngineeringPatchHash.sha256(patchBytes) == patch.replacementSHA256 else {
            invalidatePatch(); throw EngineeringPatchIssue.changedReplacement
        }
        let base = try currentPatchBase(scopeID: scopeID, projectID: projectID, entryID: entryID, readRevision: readRevision)
        guard EngineeringPatchHash.sha256(base.data) == patch.baseSHA256 else {
            clearPreview(); throw EngineeringPatchIssue.changedBase
        }
        let checked = EngineeringPatchVerification(previewID: previewID, checkedAt: now,
            baseSHA256: patch.baseSHA256, replacementSHA256: patch.replacementSHA256)
        verification = checked
        return checked
    }

    private func currentPatchBase(scopeID: UUID, projectID: UUID, entryID: UUID,
                                  readRevision: UUID, requiresNonExecutable: Bool = true) throws -> (data: Data, entry: EngineeringReadEntry) {
        guard let index, let root, let preview, let previewBytes,
              preview.scopeID == scopeID, preview.revision == readRevision, preview.entry.id == entryID,
              let expected = identities[entryID] else {
            invalidatePatch(); throw EngineeringPatchIssue.stalePreview
        }
        let entry: EngineeringReadEntry
        do {
            entry = try index.selected(scopeID: scopeID, projectID: projectID, entryID: entryID, ownerConfirmed: true)
        } catch { invalidatePatch(); throw EngineeringPatchIssue.stalePreview }
        guard let components = EngineeringReadPolicy.relativeComponents(entry.relativePath),
              entry == preview.entry else { invalidatePatch(); throw EngineeringPatchIssue.stalePreview }
        // Never prepare a replacement for existing executable/special-mode
        // files, even though read-only source inspection can display them.
        guard !requiresNonExecutable || expected.mode & 0o7111 == 0 else { invalidatePatch(); throw EngineeringPatchIssue.executable }
        let bytes: Data
        do { bytes = try read(root: root, components: components, expected: expected) }
        catch {
            clearPreview()
            throw EngineeringPatchIssue.changedBase
        }
        guard bytes == previewBytes else { clearPreview(); throw EngineeringPatchIssue.changedBase }
        return (bytes, entry)
    }

    /// One explicitly requested local check against the exact currently displayed bytes.
    package func checkSelectedFile(scopeID: UUID, projectID: UUID, entryID: UUID,
                                   readRevision: UUID, ownerConfirmed: Bool) throws {
        fileCheckReport = nil
        guard ownerConfirmed, !analysisRunning else { throw EngineeringReadIssue.denied }
        let base = try currentPatchBase(scopeID: scopeID, projectID: projectID, entryID: entryID,
                                        readRevision: readRevision, requiresNonExecutable: false)
        let binding = try EngineeringPatchBinding(scopeID: scopeID, projectID: projectID, entryID: entryID,
                                                    readRevision: readRevision, relativePath: base.entry.relativePath)
        fileCheckReport = try EngineeringFileChecks.check(base.data, binding: binding)
    }
    package func clearFileCheck() { fileCheckReport = nil }

    /// Owner selects a line range and reviews the exact JSON user payload
    /// before any inference. No provider or other file is accessed here.
    package func prepareAnalysis(scopeID: UUID, projectID: UUID, entryID: UUID, readRevision: UUID,
                                 firstLine: Int, lastLine: Int, kind: EngineeringAnalysisKind,
                                 modelID: String, ownerConfirmed: Bool) throws -> EngineeringAnalysisDraft {
        guard ownerConfirmed else { throw EngineeringAnalysisIssue.denied }
        guard !analysisRunning else { throw EngineeringAnalysisIssue.busy }
        clearAnalysis()
        let base = try currentAnalysisBase(scopeID: scopeID, projectID: projectID, entryID: entryID, readRevision: readRevision)
        let binding = try EngineeringPatchBinding(scopeID: scopeID, projectID: projectID, entryID: entryID,
            readRevision: readRevision, relativePath: base.entry.relativePath)
        let draft = try EngineeringAnalysisPolicy.prepare(binding: binding, base: base.data,
            firstLine: firstLine, lastLine: lastLine, kind: kind, modelID: modelID)
        analysisDraft = draft
        return draft
    }

    /// The second explicit click creates one volatile run, bound to the
    /// displayed payload, current model ID, project, scope and read revision.
    package func beginAnalysis(draftID: UUID, modelID: String, ownerConfirmed: Bool) throws -> EngineeringAnalysisRun {
        guard ownerConfirmed else { throw EngineeringAnalysisIssue.denied }
        guard !analysisRunning else { throw EngineeringAnalysisIssue.busy }
        guard let draft = analysisDraft, draft.id == draftID, draft.modelID == modelID, analysisResult == nil else {
            clearAnalysis(); throw EngineeringAnalysisIssue.stale
        }
        try recheckAnalysis(draft)
        let run = EngineeringAnalysisRun(id: UUID(), draft: draft)
        analysisRunID = run.id
        analysisClaimed = false
        analysisRunning = true
        return run
    }

    package func analysisCurrent(_ run: EngineeringAnalysisRun, modelID: String) -> Bool {
        guard analysisRunning, analysisRunID == run.id, let stored = analysisDraft, stored == run.draft,
              Data(stored.payload.utf8) == Data(run.draft.payload.utf8),
              Data(stored.excerpt.utf8) == Data(run.draft.excerpt.utf8),
              run.draft.modelID == modelID, index?.scopeID == run.draft.binding.scopeID,
              index?.projectID == run.draft.binding.projectID,
              preview?.revision == run.draft.binding.readRevision,
              preview?.entry.id == run.draft.binding.entryID else { return false }
        return true
    }

    /// Recheck exact bytes immediately before the single local generation.
    /// No duplicate claim, no stale source, no capability to perform tools.
    package func claimAnalysis(_ run: EngineeringAnalysisRun, modelID: String) -> Bool {
        guard analysisCurrent(run, modelID: modelID), !analysisClaimed else { return false }
        do { try recheckAnalysis(run.draft) }
        catch { clearAnalysis(); return false }
        analysisClaimed = true
        return true
    }

    /// Retain the plain advisory result only if the owner-approved source
    /// still matches after inference; otherwise discard it completely.
    package func completeAnalysis(_ run: EngineeringAnalysisRun, modelID: String,
                                  result: EngineeringAnalysisResult) throws {
        guard analysisCurrent(run, modelID: modelID), analysisClaimed else {
            if analysisRunID == run.id { clearAnalysis() }
            throw EngineeringAnalysisIssue.stale
        }
        do {
            try recheckAnalysis(run.draft)
            try EngineeringAnalysisPolicy.validate(result)
        } catch { clearAnalysis(); throw error }
        analysisResult = result
        analysisRunID = nil
        analysisClaimed = false
        analysisRunning = false
    }

    package func failAnalysis(_ run: EngineeringAnalysisRun) {
        if analysisRunID == run.id { clearAnalysis() }
    }

    package func clearAnalysis() {
        analysisRunID = nil
        analysisClaimed = false
        analysisRunning = false
        analysisDraft = nil
        analysisResult = nil
    }

    private func currentAnalysisBase(scopeID: UUID, projectID: UUID, entryID: UUID,
                                     readRevision: UUID) throws -> (data: Data, entry: EngineeringReadEntry) {
        do {
            return try currentPatchBase(scopeID: scopeID, projectID: projectID, entryID: entryID,
                readRevision: readRevision, requiresNonExecutable: false)
        } catch EngineeringPatchIssue.changedBase {
            clearAnalysis(); throw EngineeringAnalysisIssue.changedSource
        } catch {
            clearAnalysis(); throw EngineeringAnalysisIssue.stale
        }
    }

    private func recheckAnalysis(_ draft: EngineeringAnalysisDraft) throws {
        let binding = draft.binding
        let base = try currentAnalysisBase(scopeID: binding.scopeID, projectID: binding.projectID, entryID: binding.entryID,
            readRevision: binding.readRevision)
        guard try EngineeringAnalysisPolicy.matches(draft, base: base.data) else {
            clearAnalysis(); throw EngineeringAnalysisIssue.changedSource
        }
        try EngineeringAnalysisPolicy.validate(draft)
    }

    package func invalidatePatch() {
        if createHandoffPatchID != nil { invalidateCreate() }
        verification = nil
        patch = nil
        patchBytes = nil
    }
    package func clearPreview() {
        clearFileCheck()
        clearAnalysis()
        invalidatePatch()
        previewBytes = nil
        preview = nil
    }
    package func revoke() {
        invalidateCreate()
        clearPreview()
        index = nil
        identities = [:]
        root = nil
    }
}

extension EngineeringReadSession {
    /// M8 has a separate, explicit grant for the entire displayed Python
    /// selection. Do not silently expand that selection during a run.
    func engineeringSnapshot(projectID: UUID, scopeID: UUID, ownerConfirmed: Bool,
                             exactCopy: Bool = false, matching screened: [String:String]? = nil) throws -> [String: String] {
        guard ownerConfirmed, let root, let index, index.projectID == projectID,
              index.scopeID == scopeID, !index.truncated else { throw EngineeringReadIssue.denied }
        let stamp = try freshCreateRoot(root)
        var current = EngineeringReadWalker(device: root.device)
        try current.scan(root.descriptor)
        let entries = index.entries.filter { $0.relativePath.hasSuffix(".py") }
        guard !current.truncated, current.omitted == index.omitted,
              !exactCopy || (current.omitted == 0 && current.entries.count == entries.count),
              current.entries.map(\.relativePath).sorted() == index.entries.map(\.relativePath),
              (1...32).contains(entries.count), entries.reduce(0, { $0 + $1.byteCount }) <= 96 * 1024
        else { throw EngineeringReadIssue.changed }
        var result = [String:String]()
        for entry in entries {
            guard let identity = identities[entry.id], identity.mode & 0o7111 == 0,
                  let parts = EngineeringReadPolicy.relativeComponents(entry.relativePath),
                  entry.byteCount <= 12 * 1024 else { throw EngineeringReadIssue.unsafePath }
            let bytes = try read(root: root, components: parts, expected: identity)
            if let screened {
                // A fresh byte-for-byte match allows reuse of the screened
                // string. Unmatched bytes never enter the index or model.
                guard let text = screened[entry.relativePath], Data(text.utf8) == bytes
                else { throw EngineeringReadIssue.changed }
                result[entry.relativePath] = text
            } else {
                result[entry.relativePath] = try EngineeringReadPolicy.validateText(bytes)
            }
        }
        guard screened == nil || result.count == screened?.count,
              try freshCreateRoot(root) == stamp else { throw EngineeringReadIssue.changed }
        return result
    }
}
