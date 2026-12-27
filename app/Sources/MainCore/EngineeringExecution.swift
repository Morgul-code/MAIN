import Darwin
import Foundation

package enum EngineeringCommand: String, Codable, Sendable, CaseIterable {
    case build, test

    package func argv(in directory: URL) -> [String] {
        [EngineeringPython.sandbox] + EngineeringPython.arguments(self, cwd: directory.path)
    }
}

package struct EngineeringCase: Codable, Equatable, Sendable {
    package let test: String
    package let line: Int
    package let target: String
    package let symbol: String
    package let inputs: [String]
    package let expected: String
    package let actual: String
    package let passed: Bool
}

package struct EngineeringRun: Codable, Sendable {
    package enum Outcome: String, Codable, Sendable {
        case compiled, tested, syntax, unsupported, isolation, timeout, cancelled, overflow, interrupted
    }
    package let command: EngineeringCommand
    package let manifest: String
    package let outcome: Outcome
    package let exitCode: Int32?
    package let signal: Int32?
    package let milliseconds: Int
    package let stdout: String
    package let stderr: String
    package let path: String
    package let line: Int
    package let cases: [EngineeringCase]
    package var successful: Bool {
        guard exitCode == 0, signal == nil else { return false }
        switch command {
        case .build: return outcome == .compiled
        case .test: return outcome == .tested && !cases.isEmpty && cases.allSatisfy(\.passed)
        }
    }
}

enum EngineeringRunner {
    private struct Reply: Decodable {
        let kind: EngineeringRun.Outcome
        let path: String
        let line: Int
        let cases: [EngineeringCase]
    }

    /// One child, no shell. Drain both pipes concurrently with feeding stdin.
    /// No background reader or writer survives termination / cancellation.
    @concurrent static func run(_ command: EngineeringCommand, in directory: URL,
                                input: Data, manifest: String, timeoutMS: Int) async throws -> EngineeringRun {
        guard (1...10_000).contains(timeoutMS), input.count <= 512_000 else { throw EngineeringIssue.denied }
        try Task.checkCancellation()
        let child = Process(), data = Pipe(), out = Pipe(), err = Pipe()
        child.currentDirectoryURL = directory
        child.executableURL = URL(fileURLWithPath: EngineeringPython.sandbox)
        child.arguments = EngineeringPython.arguments(command, cwd: directory.path)
        child.environment = ["LC_CTYPE": "UTF-8", "HOME": "/nonexistent"]
        child.standardInput = data
        child.standardOutput = out
        child.standardError = err
        let writer = data.fileHandleForWriting
        let readers = [out.fileHandleForReading, err.fileHandleForReading]
        for handle in readers + [writer] {
            let fd = handle.fileDescriptor
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw EngineeringIssue.denied }
        }
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw EngineeringIssue.denied }
        defer {
            try? writer.close()
            for handle in readers { try? handle.close() }
        }
        let start = ContinuousClock.now
        let deadline = start.advanced(by: .milliseconds(timeoutMS))
        var bytes = [Data(), Data()], finished = [false,false], sent = 0
        var forced: EngineeringRun.Outcome?
        do { try child.run() } catch { throw EngineeringIssue.denied }
        defer {
            if child.isRunning { _ = kill(child.processIdentifier, SIGKILL) }
        }
        var buffer = [UInt8](repeating: 0, count: 8192)
        while child.isRunning || !finished.allSatisfy({ $0 }) {
            if Task.isCancelled { forced = .cancelled }
            else if ContinuousClock.now >= deadline { forced = .timeout }
            if forced != nil {
                if child.isRunning { _ = kill(child.processIdentifier, SIGKILL) }
                break
            }
            if sent < input.count {
                let n = input.withUnsafeBytes { p in
                    Darwin.write(writer.fileDescriptor, p.baseAddress!.advanced(by: sent), p.count - sent)
                }
                if n > 0 { sent += n }
                else if n < 0 && errno != EAGAIN && errno != EINTR { sent = input.count }
                if sent == input.count { try? writer.close() }
            }
            for i in readers.indices where !finished[i] {
                let n = Darwin.read(readers[i].fileDescriptor, &buffer, buffer.count)
                if n > 0 {
                    guard bytes[i].count + n <= (i == 0 ? 65536 : 4096) else {
                        forced = .overflow
                        break
                    }
                    bytes[i].append(contentsOf: buffer.prefix(n))
                } else if n == 0 { finished[i] = true }
                else if errno != EAGAIN && errno != EINTR { forced = .interrupted }
            }
            if forced == nil { try? await Task.sleep(for: .milliseconds(2)) }
        }
        // Foundation waitUntilExit pumps a thread-local run loop. After an
        // async suspension it may run on a different worker and never wake.
        let reapDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while child.isRunning {
            guard ContinuousClock.now < reapDeadline else { throw EngineeringIssue.settlementPending }
            if Task.isCancelled { await Task.yield() }
            else { try? await Task.sleep(for: .milliseconds(2)) }
        }
        let status = child.terminationStatus, normal = child.terminationReason == .exit
        let duration = start.duration(to: .now).components
        let response = try? JSONDecoder().decode(Reply.self, from: bytes[0])
        let valid: Bool
        switch (command, response?.kind, status) {
        case (.build, .compiled, 0), (_, .syntax, 2), (_, .unsupported, 3), (_, .isolation, 4):
            valid = response?.cases.isEmpty == true
        case (.test, .tested, 0), (.test, .tested, 1):
            let cases = response?.cases ?? []
            valid = (1...96).contains(cases.count) && (status == 0) == cases.allSatisfy(\.passed)
        default: valid = false
        }
        // Never expose arbitrary runtime errors or untrusted tracebacks.
        let trusted = valid && normal && forced == nil
        let outcome = forced ?? (trusted ? response!.kind : (normal ? .isolation : .interrupted))
        let error = String(decoding: bytes[1], as: UTF8.self)
        return .init(command: command, manifest: manifest, outcome: outcome,
            exitCode: normal ? status : nil, signal: normal ? nil : status,
            milliseconds: Int(duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000),
            stdout: trusted ? String(decoding: bytes[0], as: UTF8.self) : "",
            stderr: trusted && error == outcome.rawValue + "\n" ? error : (error.isEmpty ? "" : "[скрыто]"),
            path: trusted ? response!.path : "", line: trusted ? response!.line : 0,
            cases: trusted ? response!.cases : [])
    }
}
