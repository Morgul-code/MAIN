import Foundation
import CryptoKit
import ImageIO
import CoreGraphics
import Darwin

/// Local-only installation layout; never searches PATH or activates a venv.
/// The trusted user may prepare it outside MAIN using documented pinned sources.
package enum LocalImageRuntime {
    package static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MAIN/ImagePreview-v1", isDirectory: true)
    }
    package static let wheelSHA = "7a24a0abcb9b89021f2698d4f67e9592a2a2615ede82647e9a0e11880228abf6"
    private struct Entry: Codable, Equatable, Sendable {
        let path: String
        let bytes: UInt64
        let digest: String
    }
    private struct Seal: Decodable, Sendable {
        let format: Int
        let version: String
        let wheelSHA256: String
        let files: [Entry]
    }
    private struct ModelFile: Sendable {
        let path: String
        let bytes: UInt64
        let digest: String
        var gitBlob: Bool { digest.count == 40 }
    }
    // Primary Hub metadata for the exact revision (Git blobs for small files,
    // LFS SHA-256 for weights). No mutable mirror or latest-revision trust.
    private static let modelFiles: [ModelFile] = [
        .init(path: "text_encoder/0.safetensors", bytes: 2135435237, digest: "e59ed2b6825cb8ae3d0ba1e8a43575a565d465ce4518b7d79d28020b19b639cd"),
        .init(path: "text_encoder/1.safetensors", bytes: 127582075, digest: "edbdea3187bc4a0ad0e1ecb7152da8e6b344669413d9e45be5e7a2244f398ee3"),
        .init(path: "text_encoder/model.safetensors.index.json", bytes: 51332, digest: "c5243cc3083c6cae3516aceac108510ebc088fb8"),
        .init(path: "tokenizer/chat_template.jinja", bytes: 4168, digest: "01be9b307daa2d425f7c168c9fb145a286e0afb4"),
        .init(path: "tokenizer/tokenizer.json", bytes: 11422650, digest: "be75606093db2094d7cd20f3c2f385c212750648bd6ea4fb2bf507a6a4c55506"),
        .init(path: "tokenizer/tokenizer_config.json", bytes: 376, digest: "f05f2181d527a9b7a4c451a6d6be94bb4db5e329"),
        .init(path: "transformer/0.safetensors", bytes: 2145323769, digest: "36796395e3946496f3e118f26fe22594b1d7d871342a59dd7824349d91c08266"),
        .init(path: "transformer/1.safetensors", bytes: 34727728, digest: "9730ae148ca4f5ffc62860748b849a70987f0b7301588248bd98a2af9bc15070"),
        .init(path: "transformer/model.safetensors.index.json", bytes: 26908, digest: "ea6683bb06706031bd4b948d6602444a09d8b5a8"),
        .init(path: "vae/0.safetensors", bytes: 165107888, digest: "688ae0c3d2e93573ce8a6d3561d793cf6de5a4207b2e128cad6cd0d71e43b10f"),
        .init(path: "vae/model.safetensors.index.json", bytes: 17547, digest: "5ae83dc6e107cf23caa90d73b5191339a0af9dd9")
    ]
    private static let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]

    package static var visiblyPrepared: Bool {
        #if arch(arm64)
        FileManager.default.isExecutableFile(atPath: LocalImageCommand.sandbox.path) &&
        FileManager.default.isExecutableFile(atPath: root.appendingPathComponent("runtime/bin/python3.13").path) &&
        FileManager.default.fileExists(atPath: root.appendingPathComponent("runtime-seal.json").path) &&
        modelFiles.allSatisfy { FileManager.default.fileExists(atPath: root.appendingPathComponent("model").appendingPathComponent($0.path).path) }
        #else
        false
        #endif
    }
    package static func verify(_ directory: URL) async throws {
        let worker = Task.detached(priority: .userInitiated) { try verifySync(directory) }
        try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
    private static func verifySync(_ directory: URL) throws {
        #if !arch(arm64)
        throw LocalImageIssue.unavailable
        #else
        guard FileManager.default.isExecutableFile(atPath: LocalImageCommand.sandbox.path) else { throw LocalImageIssue.unavailable }
        guard directory.standardizedFileURL.path == root.standardizedFileURL.path,
              directory.resolvingSymlinksInPath().path == directory.standardizedFileURL.path else { throw LocalImageIssue.unsafePath }
        guard visiblyPrepared else { throw LocalImageIssue.unprepared }
        let manifest = directory.appendingPathComponent("runtime-seal.json")
        _ = try regularSize(manifest, maximum: 12 * 1024 * 1024)
        guard let seal = try? JSONDecoder().decode(Seal.self, from: Data(contentsOf: manifest)),
              seal.format == 1, seal.version == LocalImageCommand.version, seal.wheelSHA256 == wheelSHA,
              !seal.files.isEmpty, seal.files.count <= 40_000,
              seal.files.allSatisfy({ safeRelative($0.path) && $0.bytes <= 10_000_000_000 && hex($0.digest, length: 64) }) else { throw LocalImageIssue.integrity }
        let names = Set(seal.files.map(\.path))
        guard names.count == seal.files.count, names.contains("bin/python3.13"), names.contains("pyvenv.cfg"),
              names.contains("lib/python3.13/site-packages/mflux-0.25.0.dist-info/METADATA"),
              names.contains("lib/python3.13/site-packages/mflux/models/flux2/cli/flux2_generate.py") else { throw LocalImageIssue.integrity }
        let runtime = directory.appendingPathComponent("runtime", isDirectory: true)
        let model = directory.appendingPathComponent("model", isDirectory: true)
        guard try inventory(runtime, limit: 40_000) == names,
              try inventory(model, limit: 100) == Set(modelFiles.map(\.path)) else { throw LocalImageIssue.integrity }
        var total: UInt64 = 0
        for file in seal.files {
            try Task.checkCancellation()
            total += file.bytes
            guard total <= 20_000_000_000 else { throw LocalImageIssue.integrity }
            try compare(runtime.appendingPathComponent(file.path), bytes: file.bytes, expected: file.digest)
        }
        let config = runtime.appendingPathComponent("pyvenv.cfg")
        _ = try regularSize(config, maximum: 8192)
        let text = try String(contentsOf: config, encoding: .utf8)
        let kv = text.split(whereSeparator: \.isNewline).map { $0.replacingOccurrences(of: " ", with: "") }
        guard kv.contains("include-system-site-packages=false"),
              kv.contains("home=/Library/Frameworks/Python.framework/Versions/3.13/bin") else { throw LocalImageIssue.integrity }
        for file in modelFiles { try compare(model.appendingPathComponent(file.path), bytes: file.bytes, expected: file.digest, gitBlob: file.gitBlob) }
        #endif
    }
    private static func safeRelative(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && path.utf8.count <= 1024 && !path.contains("\\") &&
        !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
        path.components(separatedBy: "/").allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
    private static func hex(_ value: String, length: Int) -> Bool {
        value.utf8.count == length && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func inventory(_ path: URL, limit: Int) throws -> Set<String> {
        let info = try path.resourceValues(forKeys: keys)
        guard info.isDirectory == true, info.isSymbolicLink != true,
              path.resolvingSymlinksInPath().path == path.standardizedFileURL.path,
              let enumerator = FileManager.default.enumerator(at: path, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in false }) else { throw LocalImageIssue.unsafePath }
        let prefix = path.path + "/"
        var files = Set<String>(), entries = 0
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            entries += 1
            guard entries <= limit * 2, url.path.hasPrefix(prefix) else { throw LocalImageIssue.integrity }
            let item = try url.resourceValues(forKeys: keys)
            guard item.isSymbolicLink != true else { throw LocalImageIssue.unsafePath }
            if item.isDirectory == true { continue }
            let relative = String(url.path.dropFirst(prefix.count))
            guard item.isRegularFile == true, safeRelative(relative), files.insert(relative).inserted, files.count <= limit else { throw LocalImageIssue.integrity }
        }
        return files
    }
    private static func regularSize(_ url: URL, maximum: UInt64) throws -> UInt64 {
        let item = try url.resourceValues(forKeys: keys)
        guard item.isRegularFile == true, item.isSymbolicLink != true, let count = item.fileSize, count >= 0,
              UInt64(count) <= maximum else { throw LocalImageIssue.integrity }
        return UInt64(count)
    }
    private static func compare(_ url: URL, bytes: UInt64, expected: String, gitBlob: Bool = false) throws {
        try Task.checkCancellation()
        guard try regularSize(url, maximum: bytes) == bytes else { throw LocalImageIssue.integrity }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sha = SHA256(), git = Insecure.SHA1(), seen: UInt64 = 0
        if gitBlob { git.update(data: Data("blob \(bytes)\u{0}".utf8)) }
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            seen += UInt64(chunk.count)
            guard seen <= bytes else { throw LocalImageIssue.integrity }
            if gitBlob { git.update(data: chunk) } else { sha.update(data: chunk) }
        }
        let actual = gitBlob ? git.finalize().map { String(format: "%02x", $0) }.joined() : sha.finalize().map { String(format: "%02x", $0) }.joined()
        guard seen == bytes, actual == expected else { throw LocalImageIssue.integrity }
    }
}

@MainActor package final class LocalImageProcessRunner: LocalImageRunning {
    package init() {}
    package func run(_ command: LocalImageCommand) async throws -> Int32 {
        try Task.checkCancellation()
        guard FileManager.default.isExecutableFile(atPath: LocalImageCommand.sandbox.path) else { throw LocalImageIssue.unavailable }
        let process = Process(), input = Pipe()
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw LocalImageIssue.unavailable }
        process.executableURL = LocalImageCommand.sandbox
        process.arguments = command.arguments
        process.environment = command.environment
        process.currentDirectoryURL = command.directory
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw LocalImageIssue.isolation }
        defer { try? input.fileHandleForWriting.close() }
        do {
            try input.fileHandleForWriting.write(contentsOf: command.stdin)
            try input.fileHandleForWriting.close()
        } catch { await stop(process); throw LocalImageIssue.failed }
        let deadline = ContinuousClock.now + .seconds(command.deadlineSeconds)
        while process.isRunning {
            if Task.isCancelled { await stop(process); throw CancellationError() }
            if ContinuousClock.now >= deadline { await stop(process); throw LocalImageIssue.timeout }
            do { try await Task.sleep(for: .milliseconds(150)) }
            catch { await stop(process); throw CancellationError() }
        }
        try Task.checkCancellation()
        return process.terminationReason == .exit ? process.terminationStatus : -1
    }
    private func stop(_ process: Process) async {
        guard process.isRunning else { return }
        process.terminate()
        // Detached sleep is not cancelled by the parent operation. No further
        // model runs or file removal until the sole child has actually stopped.
        for _ in 0..<20 {
            if !process.isRunning { return }
            await Task.detached { try? await Task.sleep(for: .milliseconds(100)) }.value
        }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
    }
}

package enum LocalImagePNG {
    /// Rejects links, arbitrary file types, animations, dimension bombs and
    /// truncated data; re-encodes decoded pixels without prompt/EXIF metadata.
    @MainActor package static func sanitize(_ url: URL) throws -> Data {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true, let count = values?.fileSize,
              (1...LocalImageCommand.maxPNG).contains(count),
              let data = try? Data(contentsOf: url), data.count == count,
              data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.png", CGImageSourceGetCount(source) == 1,
              CGImageSourceGetStatus(source) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == LocalImageCommand.side,
              (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == LocalImageCommand.side,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width == LocalImageCommand.side, image.height == LocalImageCommand.side,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw LocalImageIssue.invalidPNG }
        let clean = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(clean, "public.png" as CFString, 1, nil) else { throw LocalImageIssue.invalidPNG }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), clean.length > 0, clean.length <= LocalImageCommand.maxPNG else { throw LocalImageIssue.invalidPNG }
        return clean as Data
    }
}
