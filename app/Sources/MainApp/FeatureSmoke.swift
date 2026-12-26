import Foundation
import MainCore
import MainDomain

/// A no-network interpreter for the signed-app lifecycle probe. The real
/// application still runs the normal validation, review and IPC commit path.
@MainActor private final class SmokeToolProvider: AIProvider {
    let capabilities = Capabilities(mode: .local, model: "synthetic action resolver", problem: nil)
    private(set) var actions = 0
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws { throw Failure.denied }
    func proposeAction(_ request: ActionRequest) async throws -> String {
        guard request.kind == .createTask, request.source.contains("проверить тестовый чертёж") else { throw Failure.denied }
        actions += 1
        return #"{"action":"create_task","title":"проверить тестовый чертёж","date":"завтра","replacement":"","duration":""}"#
    }
}

/// Executed only by the existing signed app --check-restart probe using
/// its isolated synthetic workspace. Does not launch any real model/provider
/// or access any real profile. No UI click or pixel validation claimed.
@MainActor enum FeatureSmoke {
    private static func check(_ condition: Bool) throws {
        if !condition { throw DomainError.damaged }
    }

    private static func local(_ client: Client, _ ws: Workspace, command: String,
                              contains expected: [String], excludes forbidden: [String] = []) throws {
        let before = ws.records, cursor = ws.cursor, journal = ws.journal.map(\.id)
        let connected = ws.connected, grants = ws.grants
        client.chat.draft = command
        try check(client.canSubmit)
        client.submit()
        guard let reply = client.chat.exchanges.last else { throw DomainError.missing }
        let safe = reply.localOperation && reply.state == .complete && reply.receipt == nil &&
                  reply.sources.isEmpty && reply.contextCount == 0 &&
                  expected.allSatisfy { reply.answer.contains($0) } &&
                  forbidden.allSatisfy { !reply.answer.contains($0) } &&
                  !client.chat.streaming && !client.busy &&
                  ws.records == before && ws.cursor == cursor && ws.journal.map(\.id) == journal &&
                  ws.grants == grants && ws.connected == connected &&
                  ws.queue.isEmpty && ws.approval == nil
        if !safe {
            // Fixed diagnostic command only; never dump stored records.
            print("FAIL FEATURE_LOCAL_COMMAND · " + command)
            throw DomainError.damaged
        }
    }

    static func startProcessTimer(_ client: Client, _ ws: Workspace) throws {
        guard let row = ws.records.first(where: { $0.current?.isTask == true }) else { throw DomainError.missing }
        let before = ws.records
        try check(client.focus.start(minutes: 25, taskID: row.id, revision: row.revision))
        try check(client.focus.snapshot().taskID == row.id && ws.records == before)
    }

    static func connected(_ client: Client, _ ws: Workspace) throws {
        try check(ws.connected && client.focus.snapshot().state == .idle)
        let before = ws.records, cursor = ws.cursor, saved = ws.journal.map(\.id)
        // Explicit local commands still work if the local generator is not
        // running; the fixture restart intentionally never starts Ollama.
        try local(client, ws, command: "/день", contains: ["Сводка дня", "45 мин"])
        try local(client, ws, command: "/неделя", contains: ["Недельная сводка", "открыто · 2", "45 мин"])
        try local(client, ws, command: "/карьера", contains: ["Активных: 1", "Север", "Swift"])
        try local(client, ws, command: "/тренировки", contains: ["7 дней: 1", "45 мин", "Нагрузка: 5"])
        try local(client, ws, command: "/цели", contains: ["Цели · локальные записи · 0"])
        try local(client, ws, command: "/приоритеты", contains: ["Все открытые: 2", "Проверить макет"])
        print("PASS FEATURE_COMMANDS · real Client.submit, local read-only, no provider")

        guard let course = ws.records.compactMap({ $0.current?.course }).first,
              let fixed = ws.records.first(where: { $0.current?.booking?.type == .fixed }),
              let at = fixed.current?.booking?.start else { throw DomainError.missing }
        var scenario = course
        scenario.parts = [GradePart("Синтетический тест", "7", "40"), GradePart("Синтетический экзамен", "", "60")]
        scenario.rounding = .whole
        let forecast = scenario.forecast(target: "8")
        try check(forecast.requiredCommonScore == Decimal(string: "7.84") && course.result.grade == 8)

        let agenda = Planner.plan(ws.records, date: at, days: 1)
        let load = PlanLoad.preview(agenda.items.map { .init($0.booking, proposed: $0.suggestion) },
                                    date: agenda.date, days: agenda.days, rules: agenda.rules)
        try check(load.count == 1 && (load.first?.savedMinutes ?? 0) >= 60)
        let instant = ContinuousClock().now
        try check(client.focus.start(minutes: 25, taskID: fixed.id, revision: fixed.revision, at: instant))
        let after = instant.advanced(by: .seconds(60))
        try check(client.focus.pause(at: after))
        try check(client.focus.snapshot(at: after.advanced(by: .seconds(300))).seconds == 1440)
        try check(client.focus.resume(at: after.advanced(by: .seconds(300))))
        client.focus.reset()
        try check(client.focus.snapshot().state == .idle && ws.records == before &&
                  ws.cursor == cursor && ws.journal.map(\.id) == saved && ws.approval == nil)
        print("PASS FEATURE_CALCULATIONS · grades, agenda coverage, timer, process reset, no writes")

        let original = ws.grants
        var limited = original
        limited.blockedContext.formUnion([.career, .sport])
        try ws.allow(limited)
        try local(client, ws, command: "/день", contains: ["Сводка дня"], excludes: ["Север", "45 мин"])
        try local(client, ws, command: "/карьера", contains: ["недоступна"], excludes: ["Север", "Swift"])
        try local(client, ws, command: "/тренировки", contains: ["недоступна"], excludes: ["45 мин"])
        try local(client, ws, command: "/неделя", contains: ["активных вакансий · 0", "записано тренировок · 0"],
                  excludes: ["45 мин", "Север"])
        try ws.allow(original)
        client.confidential = true
        try local(client, ws, command: "/карьера", contains: ["Активных: 0"], excludes: ["Север","Swift"])
        try local(client, ws, command: "/тренировки", contains: ["7 дней: 0"], excludes: ["45 мин"])
        try local(client, ws, command: "/неделя", contains: ["открыто · 0"], excludes: ["Проверить макет","Север","45 мин"])
        client.confidential = false
        try check(ws.grants == original && ws.records == before && ws.cursor == cursor &&
                  ws.journal.map(\.id) == saved && ws.approval == nil)
        print("PASS FEATURE_SCOPE · category denial, shield, restored synthetic grants")
        client.chat.reset()
        client.apply(.gemini, remember: false)
        try check(client.mode == .gemini && !client.gemini.capabilities.ready && ws.preferred == .local)
        client.chat.draft = "Explain a fictional moon."
        try check(!client.canSubmit)
        client.submit()
        try check(client.chat.exchanges.isEmpty && !client.chat.streaming)
        client.chat.draft = "Что ты помнишь о проекте?"
        try check(client.canSubmit)
        client.submit()
        try check(client.chat.exchanges.last?.localOperation == true &&
                  client.chat.exchanges.last?.answer.contains("Локальная память · запрос модели не отправлен") == true &&
                  ws.records == before && ws.cursor == cursor && ws.journal.map(\.id) == saved)
        client.chat.reset()
        try client.gemini.configure(key: "fixture-preview-credential")
        client.gemini.allowFree(true)
        client.chat.draft = "Explain a fictional moon."
        try check(client.canSubmit)
        // No real request in the synthetic restart probe. Explicit preview
        // remains available, independently of any archived preference.
        client.previewGeminiDraft()
        try check(client.geminiApproval?.prompt.contains("Explain a fictional moon.") == true &&
                  client.geminiApproval?.prompt.contains("fixture-preview-credential") == false &&
                  client.chat.exchanges.isEmpty && !client.chat.streaming)
        client.cancelGeminiApproval()
        try check(client.geminiApproval == nil && client.chat.draft == "Explain a fictional moon." &&
                  client.chat.exchanges.isEmpty)
        client.gemini.clear()
        client.chat.reset(to: client.local)
        client.confidential = true
        client.apply(.gemini, remember: false)
        try check(client.mode == .local && client.confidential)
        client.confidential = false
        client.notice = nil
        print("PASS GEMINI_MAIN_ROUTE · selectable, explicit preview cancellation, no network, shield local")

    }

    static func actionLifecycle(_ client: Client, _ ws: Workspace) async throws {
        let provider = SmokeToolProvider()
        client.chat.reset(to: provider)
        client.conversation = Conversation()
        let count = ws.records.count, cursor = ws.cursor
        client.chat.draft = "Сможешь добавить в список дел проверить тестовый чертёж завтра?"
        try check(client.canSubmit)
        client.submit()
        let deadline = ContinuousClock.now + .seconds(3)
        while client.busy && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try check(!client.busy && provider.actions == 1 && ws.records.count == count && ws.cursor == cursor)
        guard let approval = ws.approval, approval.operation.origin == .model,
              approval.operation.data?.text == "проверить тестовый чертёж" else {
            print("FAIL ACTION_LIFECYCLE · proposal")
            throw DomainError.missing
        }
        await client.commit(approval)
        let id = approval.operation.target
        try check(ws.records.count == count + 1 && ws.queue.isEmpty &&
                  ws.record(id)?.current?.done == false &&
                  client.chat.exchanges.last?.receipt?.target == id &&
                  client.chat.exchanges.last?.receipt?.delivery == .saved)
        client.chat.draft = "Заверши задачу проверить тестовый чертёж"
        client.submit()
        guard let complete = ws.approval, complete.operation.target == id else {
            print("FAIL ACTION_LIFECYCLE · follow-up")
            throw DomainError.missing
        }
        await client.commit(complete)
        try check(ws.record(id)?.current?.done == true && ws.record(id)?.revision == 2 &&
                  ws.queue.isEmpty && provider.actions == 1 &&
                  client.chat.exchanges.last?.receipt?.delivery == .saved &&
                  ws.journal.contains(where: { $0.operation == complete.operation.id && $0.result == .committed }))
        client.chat.reset(to: client.local)
        client.conversation = Conversation()
        print("PASS ACTION_LIFECYCLE · single synthetic model interpretation, local review, signed commit, follow-up, real receipt")
    }

    static func appointmentLifecycle(_ client: Client, _ ws: Workspace) async throws {
        client.chat.reset(to: client.gemini)
        client.conversation = Conversation()
        let count = ws.records.count, cursor = ws.cursor
        client.chat.draft = "Завтра я хочу сходить на занятие в 18:00 по физике"
        try check(client.canSubmit && !client.gemini.capabilities.ready)
        client.submit()
        try check(client.chat.exchanges.last?.localOperation == true &&
                  client.chat.exchanges.last?.answer.contains("Черновик") == true &&
                  ws.approval == nil && ws.cursor == cursor)
        client.chat.draft = "До места 12 минут, занятие 90 минут, обратно 20 минут"
        client.submit()
        guard let approval = ws.approval, let b = approval.operation.data?.booking else {
            print("FAIL APPOINTMENT_LIFECYCLE · proposal")
            throw DomainError.missing
        }
        try check(b.fixed && b.minutes == 90 && b.travel == 12 && b.travelBack == 20 &&
                  ws.records.count == count && ws.cursor == cursor)
        await client.commit(approval)
        let id = approval.operation.target
        try check(ws.records.count == count + 1 && ws.queue.isEmpty &&
                  ws.record(id)?.current?.booking == b &&
                  client.chat.exchanges.last?.receipt?.target == id &&
                  client.chat.exchanges.last?.receipt?.delivery == .saved)
        client.chat.reset(to: client.local)
        client.conversation = Conversation()
        print("PASS APPOINTMENT_LIFECYCLE · conversation, asymmetric travel, no model, actual signed commit")
    }

    static func offline(_ client: Client, _ ws: Workspace) throws {
        try check(!ws.connected)
        let commands = [
            ("/день", "Сводка дня недоступна: нет подтверждённых локальных данных."),
            ("/неделя", "Недельная сводка недоступна: нет подтверждённого снимка."),
            ("/карьера", "Сводка карьеры недоступна: нет подтверждённого доступного снимка."),
            ("/тренировки", "Сводка тренировок недоступна: нет подтверждённого доступного снимка."),
            ("/цели", "Сводка целей недоступна: нет подтверждённого доступного снимка."),
            ("/приоритеты", "Разбор задач недоступен: нет подтверждённого доступного снимка.")
        ]
        for (command, refusal) in commands {
            try local(client, ws, command: command, contains: [refusal], excludes: ["Проверить макет","Север","45 мин"])
        }
        print("PASS FEATURE_OFFLINE · no cached personal rows in local summaries")
    }
}
