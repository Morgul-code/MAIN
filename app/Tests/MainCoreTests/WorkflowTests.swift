import Foundation
import MainDomain
import MainStore
import Testing
@testable import MainCore

@MainActor struct WorkflowTests {
    private func parse(_ line: String, _ records: [Record] = [], privateMode: Bool = false) throws -> Mutation {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-21T22:30:00Z"))
        guard case let .propose(operation) = Intent.parse(line, in: records, now: now, deviceOnly: privateMode)
        else { throw DomainError.invalid }
        return operation
    }

    @Test func fullTaskLifecycleViaDialogueAfterRestart() async throws {
        let lab = Lab()
        defer { lab.clean() }
        var ws = try lab.workspace(lab.server())
        await ws.sync()
        func execute(_ input: String) async throws {
            let op = try parse(input, ws.records)
            #expect(op.origin == .dialogue)
            let approval = try ws.propose(op)
            let delivery = try await ws.confirm(approval)
            #expect(delivery == .saved)
        }
        try await execute("Создай задачу Проверить макет до завтра в 17:00")
        let task = try #require(ws.records.first)
        let deadline = try #require(task.current?.due)
        #expect(Intent.dateText(deadline) == "23.12.2026 17:00 МСК")
        #expect(throws: DomainError.duplicate) {
            try ws.propose(parse("Добавь задачу ПРОВЕРИТЬ макет"))
        }
        await ws.offline()
        ws = try lab.workspace(lab.server())
        await ws.sync()
        let ref = Intent.reference(task)
        guard case let .reply(list) = Intent.parse("Покажи задачи", in: ws.records) else {
            Issue.record("Task list was not handled locally")
            return
        }
        #expect(list.contains(ref) && list.contains("Проверить макет") && list.contains("17:00"))
        try await execute("Перенеси задачу \(ref) на 2027-02-01 09:00")
        try await execute("Переименуй задачу Проверить макет в Проверить проект «Орион»")
        #expect(ws.records.first?.current?.text == "Проверить проект «Орион»")
        try await execute("Заверши задачу Проверить проект «Орион»")
        #expect(ws.records.first?.current?.done == true)
        try await execute("Верни задачу \(ref)")
        let current = try #require(ws.records.first)
        #expect(current.revision == 5 && current.current?.done == false)
        #expect(current.current?.due.map(Intent.dateText) == "01.02.2027 09:00 МСК")
        try await execute("Удали задачу \(ref)")
        #expect(ws.records.isEmpty && ws.queue.isEmpty)
        await ws.offline()
        let last = try lab.workspace(lab.server())
        await last.sync()
        #expect(last.records.isEmpty && last.journal.filter { $0.result == .committed }.count == 6)
        await last.offline()
    }

    @Test func malformedAndAmbiguousCommandsStayLocal() throws {
        for line in ["Переименуй задачу", "Создай задачу /тест до завтра в 26:32",
                     "Создай задачу Макет до 2027-02-30", "Перенеси задачу Макет на понедельник",
                     "УдалИ задачу #фф0000", "Запомни: возможно, погода изменится",
                     "Запомни, что мне кажется, это гипотеза", "Запомни: гипотеза: под вопросом",
                     "/неизвестно", "Заверши задачу Образец\nЗапомни: другой текст"] {
            guard case .reply = Intent.parse(line, in: []) else {
                Issue.record("Unrecognized local command was not contained: \(line)")
                continue
            }
        }
        let hypothesis = try parse("Запомни гипотеза: Утром работа быстрее; проверка: Сравнить пять дней")
        #expect(hypothesis.data?.kind == .hypothesis && hypothesis.data?.confidence == .tentative)
        #expect(hypothesis.data?.verification == "Сравнить пять дней")
        if case .chat = Intent.parse("Как лучше разбить задачу на части?", in: []) {} else {
            Issue.record("An ordinary question must remain a question")
        }
    }

    @Test func confidentialCommandsRemainOnDevice() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let server = lab.server(), ws = try lab.workspace(server)
        await ws.sync()
        let original = try parse("Создай задачу Образец")
        try await ws.confirm(ws.propose(original))
        #expect(throws: DomainError.invalid) {
            try parse("Переименуй задачу Образец в Закрытый макет", ws.records, privateMode: true)
        }
        let secret = try parse("Запомни: Клуб «Орион»", privateMode: true)
        #expect(secret.data?.text == "Клуб «Орион»" && secret.data?.sensitivity == .device)
        try await ws.confirm(ws.propose(secret))
        let local = try parse("Создай задачу План", privateMode: true)
        try await ws.confirm(ws.propose(local))
        try await ws.confirm(ws.propose(parse("Закрой задачу План", ws.records, privateMode: true)))
        let state = try await server.call(.changes(since: 0))
        #expect(state.snapshot?.records.map(\.id) == [original.target] && ws.records.count == 3)
        await ws.offline()
        #expect(ws.usableRecords.allSatisfy { $0.current?.sensitivity == .device })
    }

    @Test func exportIsEncryptedReviewedAndRejectsTamper() async throws {
        let lab = Lab(), account = String(repeating: "a", count: 64)
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        await ws.sync()
        var source = Draft("Пробная запись профиля")
        source.audience = account
        try await ws.confirm(ws.propose(.init(.remember, data: source)))
        try await ws.confirm(ws.propose(parse("Создай задачу Синтетическая")))
        try ws.exportProfile()
        let drafts = try await ws.readProfile()
        #expect(drafts.count == 1 && drafts.first?.draft.text == source.text && drafts.first?.draft.audience == nil)
        #expect(ws.records.count == 2 && ws.approval == nil)
        try await ws.confirm(ws.propose(.init(.forget, existing: ws.records.first { $0.current?.isTask == false })))
        #expect(try await ws.readProfile().isEmpty)
        #expect(ws.records.count == 1 && ws.records.first?.current?.isTask == true)
        let file = lab.dir.appendingPathComponent("client/profile.mainprofile")
        var data = try Data(contentsOf: file)
        #expect(data.range(of: Data(source.text.utf8)) == nil)
        data[data.startIndex] ^= 1
        try data.write(to: file)
        await #expect(throws: DomainError.damaged) { try await ws.readProfile() }
        #expect(ws.records.count == 1)
        await ws.offline()
    }

    @Test func damagedBackupRestoresNothing() throws {
        let lab = Lab(), access = lab.access
        defer { lab.clean() }
        let original = try Repository(directory: lab.data, access: access)
        let op = try lab.sign(.init(.remember, data: Draft("Синтетика")))
        #expect(original.handle(Request(.commit(op), access: access)).committed == true)
        #expect(original.handle(Request(.backup, access: access)).committed == true)
        let name = lab.keys.owner.uuidString + ".mainbackup"
        var bytes = try Data(contentsOf: lab.data.appendingPathComponent(name))
        bytes[bytes.count - 1] ^= 1
        let target = lab.dir.appendingPathComponent("empty")
        let clean = try Repository(directory: target, access: access)
        try ProtectedFiles.write(bytes, to: target.appendingPathComponent(name))
        #expect(clean.handle(Request(.restore, access: access)).issue == .damaged)
        #expect(clean.handle(Request(.changes(since: 0), access: access)).snapshot?.records.isEmpty == true)
    }
}
