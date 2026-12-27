import Foundation

package struct EngineeringAnalysis: Sendable {
    package let relevant: [String]
    package let tests: [String]
    package let dependencies: [String:[String]]
    package let functions: [String:[String]]
    package let plan: [String]

    init(tree: EngineeringTree, goal: String, diagnostic: EngineeringRun? = nil) {
        tests = tree.tests
        var graph = [String:[String]](), symbols = [String:[String]](), rank = [String:Int]()
        let terms = Set(goal.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count >= 2 })
        let failures = diagnostic?.cases.filter { !$0.passed } ?? []
        for (path,text) in tree.files {
            graph[path] = []
            symbols[path] = []
            for line in text.split(whereSeparator: \.isNewline) {
                let words = line.split(whereSeparator: \.isWhitespace)
                guard words.count >= 2 else { continue }
                if words[0] == "from" {
                    graph[path]?.append(words[1].replacingOccurrences(of: ".", with: "/") + ".py")
                } else if words[0] == "def", let name = words[1].split(separator: "(").first {
                    symbols[path]?.append(String(name))
                }
            }
            let haystack = (path + " " + (symbols[path] ?? []).joined(separator: " ")).lowercased()
            rank[path] = terms.reduce(0) { $0 + (haystack.contains($1) ? 5 : 0) }
            if failures.contains(where: { $0.target == path }) || diagnostic?.path == path { rank[path,default:0] += 100 }
        }
        for test in tree.tests {
            for dep in graph[test] ?? [] { rank[dep,default:0] += 1 + (rank[test] ?? 0) }
        }
        dependencies = graph
        functions = symbols
        relevant = tree.files.keys.sorted { a,b in
            let x = rank[a] ?? 0, y = rank[b] ?? 0
            return x == y ? a < b : x > y
        }
        let targets = relevant.filter { !tree.tests.contains($0) }.prefix(3).joined(separator: ", ")
        plan = [
            "Проследить зависимости для \(targets).",
            "Скомпилировать модули в изоляции (\(tree.files.count)).",
            "Проверить все тестовые файлы (\(tree.tests.count)), сопоставить сбои с функциями.",
            "Показать правку и собрать новую копию без изменения тестов.",
            "Сверить полный прогон и исходные файлы перед передачей diff."
        ]
    }
}

/// MAIN's developer API. Trusted host chooses the repository, identity,
/// provider and limits. Neither the model nor a checkpoint grants access.
@MainActor package final class EngineeringAgent {
    package typealias Progress = @MainActor (String) -> Void
    package private(set) var state: EngineeringTaskState
    package private(set) var analysis: EngineeringAnalysis
    package private(set) var active = false
    package var workingDirectories: [URL] { copies.map(\.url) }
    package var currentDirectory: URL { copies[state.edits.count].url }
    package var result: (files: [String], patch: String) {
        get throws { try tree.diff(from: original, project: state.project) }
    }
    private let original: EngineeringTree
    private var tree: EngineeringTree
    private let session: EngineeringReadSession
    private let scope: UUID
    private let journal: EngineeringJournal
    private let provider: any EngineeringModelProvider
    private let copies: [EngineeringCopy]
    private var persisted: EngineeringTaskState?
    private var job: Task<Void,Error>?
    private var stopping: EngineeringTaskState.Status?
    private var revoked = false
    private var claimID: UUID?

    package init(session: EngineeringReadSession, scope: UUID, project: UUID,
                 goal: String, intent: EngineeringTaskState.Intent = .repair,
                 limits: EngineeringLimits, journal: EngineeringJournal,
                 provider: any EngineeringModelProvider, resume: Bool = false,
                 ownerConfirmed: Bool) throws {
        guard ownerConfirmed, Self.safe(goal) else { throw EngineeringIssue.denied }
        let original = try EngineeringTree(files: session.engineeringSnapshot(projectID: project,
            scopeID: scope, ownerConfirmed: true))
        self.session = session
        self.scope = scope
        self.original = original
        self.journal = journal
        self.provider = provider
        var current = original
        if resume {
            let saved = try journal.load()
            guard saved.project == project, saved.base == (try original.digest),
                  saved.goal == goal, saved.intent == intent, saved.limits == limits,
                  saved.model == provider.id.name else { throw EngineeringIssue.staleCheckpoint }
            persisted = saved
            state = saved
            if saved.pending { state.status = .uncertain }
            else if saved.status == .running { state.status = .paused }
            for edit in saved.edits { current = try current.editing(edit) }
        } else {
            state = .init(id: journal.id, project: project, base: try original.digest,
                          model: provider.id.name, goal: goal, intent: intent, limits: limits)
        }
        tree = current
        analysis = .init(tree: current, goal: goal, diagnostic: state.runs.last)
        copies = try (0...limits.iterations).map { _ in try EngineeringCopy() }
        try copies[state.edits.count].populate(current)
        try save()
    }

    private static func safe(_ text: String) -> Bool {
        (1...512).contains(text.utf8.count) && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
            (try? EngineeringReadPolicy.validateText(Data(text.utf8))) != nil
    }
    private func save() throws {
        do {
            try journal.save(state, prior: persisted)
            persisted = state
        } catch {
            revoked = true
            state.status = .uncertain
            throw error
        }
    }

    private func verifiedInput() throws -> Data {
        guard !revoked, provider.id.name == state.model else { throw EngineeringIssue.denied }
        _ = try session.engineeringSnapshot(projectID: state.project, scopeID: scope,
            ownerConfirmed: true, matching: original.files)
        return try copies[state.edits.count].checked(tree, project: state.project)
    }

    package func reply(_ text: String) throws {
        guard !active, !revoked, [.paused,.question].contains(state.status),
              state.dialogue.count < 8, Self.safe(text) else { throw EngineeringIssue.denied }
        state.dialogue.append(text)
        state.status = .paused
        analysis = .init(tree: tree, goal: state.goal + " " + text, diagnostic: state.runs.last)
        try save()
    }

    package func pause() {
        guard active, stopping == nil else { return }
        stopping = .paused
        job?.cancel()
    }
    package func cancel() throws {
        guard [.running,.paused,.question].contains(state.status) else { throw EngineeringIssue.wrongState }
        stopping = .cancelled
        job?.cancel()
        if !active { state.status = .cancelled; try save() }
        session.revoke()
    }

    /// The caller shows the exact approved argv in each preallocated working
    /// directory. A pause, restart or return consumes this run's consent.
    package func run(commands: Set<EngineeringCommand>, ownerConfirmed: Bool,
                     expires: Date, valid: @escaping @MainActor () -> Bool,
                     progress: @escaping Progress = { _ in }) async throws {
        guard !active, !revoked, state.status == .paused, !state.pending, ownerConfirmed,
              commands == [.build,.test], expires.timeIntervalSinceNow > 0,
              expires.timeIntervalSinceNow <= 900, valid() else { throw EngineeringIssue.denied }
        let access = { @MainActor [weak self] in
            guard let self else { return false }
            return self.session.index?.scopeID == self.scope && valid() && Date() < expires
        }
        _ = try verifiedInput()
        active = true
        stopping = nil
        state.status = .running
        defer { active = false; job = nil }
        let task = Task {
            try await self.drive(access: access, progress: progress)
        }
        job = task
        let monitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self else { return }
                if !access() {
                    if self.stopping == nil { self.stopping = .failed }
                    self.job?.cancel()
                    break
                }
            }
        }
        defer { monitor.cancel() }
        do {
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            // A settled host must not retain an authority-monitor task (and
            // any journal-owning reference captured by its validity closure).
            // Joining a cancelled monitor is not a new command or retry.
            monitor.cancel()
            await monitor.value
        } catch {
            monitor.cancel()
            await monitor.value
            if revoked { throw error }
            // No child completion receipt was available. A pause/cancel is
            // not proof of process termination and must not permit another RUN.
            if state.markUnsettledChild(error) {
                try save()
                throw error
            }
            if stopping != nil || error is CancellationError || Task.isCancelled {
                state.status = stopping ?? .paused
            } else {
                state.status = .failed
            }
            state.pending = false
            try save()
            if state.status == .failed { throw error }
        }
    }

    /// Close volatile authority explicitly, including on host dismissal.
    package func close() {
        session.revoke()
        revoked = true
        job?.cancel()
        for copy in copies { copy.removeOwnedFiles() }
    }

    private func drive(access: @escaping @MainActor () -> Bool, progress: @escaping Progress) async throws {
        while state.status == .running {
            try Task.checkCancellation()
            guard access() else { throw EngineeringIssue.expired }
            if state.next == .propose {
                try await propose(access: access, progress: progress)
            } else {
                try await execute(state.next == .build ? .build : .test, access: access, progress: progress)
            }
            try save()
            await Task.yield()
        }
    }

    private func emit(_ line: String, _ progress: Progress) {
        state.events.append(line)
        progress(line)
    }

    private func execute(_ command: EngineeringCommand, access: @escaping @MainActor () -> Bool,
                         progress: Progress) async throws {
        guard state.commands < state.limits.commands else { state.status = .exhausted; return }
        let manifest = try tree.digest
        emit("\(command.rawValue) · \(manifest.prefix(12)) · \(state.limits.timeoutMS) мс", progress)
        progress(currentDirectory.path)
        try Task.checkCancellation()
        guard access() else { throw EngineeringIssue.expired }
        let input = try verifiedInput()
        state.commands += 1
        state.pending = true
        try save()
        let run = try await EngineeringRunner.run(command, in: currentDirectory, input: input,
            manifest: manifest, timeoutMS: state.limits.timeoutMS)
        state.runs.append(run)
        state.pending = false
        let passed = run.cases.filter(\.passed).count
        let code = run.exitCode.map(String.init) ?? "signal \(run.signal ?? 0)"
        emit("\(run.outcome.rawValue) · \(code) · \(run.milliseconds) мс · тесты \(passed)/\(run.cases.count)", progress)
        for c in run.cases where !c.passed {
            progress("\(c.test):\(c.line) → \(c.target) · \(c.symbol) · \(c.actual) вместо \(c.expected)")
        }
        if run.outcome == .cancelled || Task.isCancelled { throw CancellationError() }
        guard access() else { throw EngineeringIssue.expired }
        _ = try verifiedInput()
        analysis = .init(tree: tree, goal: state.goal + " " + state.dialogue.joined(separator: " "), diagnostic: run)
        if run.successful {
            if command == .build { state.next = .test }
            else if state.intent == .change && state.edits.isEmpty { state.next = .propose }
            else {
                guard let build = state.runs.last(where: { $0.command == .build }),
                      build.successful, build.manifest == manifest else { throw EngineeringIssue.invalidReceipt }
                state.status = .verified
            }
        } else if run.outcome == .tested || (run.outcome == .syntax && !tree.tests.contains(run.path)) {
            state.next = .propose
        } else { state.status = .failed }
    }

    private func propose(access: @escaping @MainActor () -> Bool, progress: Progress) async throws {
        let reservation = provider.id == .synthetic ? 0 : 8192
        guard state.attempts < state.limits.iterations, state.commands + 2 <= state.limits.commands,
              state.reservedTokens + reservation <= state.limits.modelTokens else {
            state.status = .exhausted
            return
        }
        guard let last = state.runs.last, last.manifest == (try tree.digest),
              let path = analysis.relevant.first(where: { path in
                  if last.outcome == .syntax { return last.path == path && !tree.tests.contains(path) }
                  if last.cases.contains(where: { !$0.passed }) {
                      return last.cases.contains(where: { !$0.passed && $0.target == path })
                  }
                  return !tree.tests.contains(path)
              }),
              let source = tree.files[path] else { throw EngineeringIssue.invalidReceipt }
        let request = EngineeringRequest(goal: state.goal, dialogue: state.dialogue, path: path,
            digest: EngineeringPatchHash.sha256(Data(source.utf8)), source: source,
            diagnostic: last.outcome.rawValue, line: last.line, examples: last.cases.filter { $0.target == path },
            previous: state.edits.filter { $0.path == path }.map(\.after))
        emit("Анализ \(path) · попытка \(state.attempts + 1)/\(state.limits.iterations)", progress)
        try Task.checkCancellation()
        guard access() else { throw EngineeringIssue.expired }
        _ = try verifiedInput()
        state.attempts += 1
        state.reservedTokens += reservation
        state.pending = true
        try save()
        let claim = UUID()
        claimID = claim
        defer { claimID = nil }
        var claimed = false
        let response = try await provider.propose(request) { [weak self] in
            guard let self, self.claimID == claim, !claimed, self.active, self.state.pending, !Task.isCancelled,
                  access(), (try? self.verifiedInput()) != nil else { return false }
            claimed = true
            return true
        }
        state.pending = false
        try Task.checkCancellation()
        guard claimed, access() else { throw EngineeringIssue.denied }
        _ = try verifiedInput()
        switch response {
        case .ask(let question):
            guard Self.safe(question) else { throw EngineeringIssue.invalidReceipt }
            emit(question,progress)
            state.status = .question
        case .edit(let edit):
            guard edit.path == path, Self.safe(edit.reason) else { throw EngineeringIssue.denied }
            let next = try tree.editing(edit)
            let patch = try next.diff(from: tree, project: state.project)
            let digest = try next.digest
            guard digest != state.base, !state.runs.contains(where: { $0.manifest == digest }) else {
                throw EngineeringIssue.invalidReceipt
            }
            _ = try next.diff(from: original, project: state.project)
            emit(edit.reason,progress)
            progress(patch.patch)
            try Task.checkCancellation()
            guard access() else { throw EngineeringIssue.expired }
            _ = try verifiedInput()
            let copy = copies[state.edits.count + 1]
            try copy.populate(next)
            _ = try copy.checked(next, project: state.project)
            tree = next
            state.edits.append(edit)
            state.next = .build
        }
    }

    /// Accepting returns exact reviewed bytes for a manual handoff only.
    /// No selected-repository write API exists in this agent.
    package func decide(accept: Bool, reviewedSHA256: String, ownerConfirmed: Bool) throws -> Data? {
        guard ownerConfirmed, !active, state.status == .verified, !state.pending,
              let receipt = state.runs.last, receipt.command == .test, receipt.successful,
              receipt.manifest == (try tree.digest) else { throw EngineeringIssue.wrongState }
        let patch = Data(try result.patch.utf8)
        guard !patch.isEmpty, reviewedSHA256 == EngineeringPatchHash.sha256(patch)
        else { throw EngineeringIssue.denied }
        if accept { _ = try verifiedInput() }
        state.status = accept ? .accepted : .rejected
        try save()
        return accept ? patch : nil
    }

    /// Explicit second action for the CLI. This is the only persistent
    /// plaintext output and lives beside the job, outside the selected root.
    package func exportAcceptedPatch(reviewedSHA256: String, ownerConfirmed: Bool) throws -> URL {
        guard ownerConfirmed, state.status == .accepted, !active else { throw EngineeringIssue.denied }
        _ = try verifiedInput()
        let bytes = Data(try result.patch.utf8)
        guard !bytes.isEmpty, reviewedSHA256 == EngineeringPatchHash.sha256(bytes) else {
            throw EngineeringIssue.invalidReceipt
        }
        return try journal.export(bytes)
    }
}
