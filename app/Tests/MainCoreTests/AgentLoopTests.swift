import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor private final class ScriptedLoop {
    var replies: [String]
    var inputs: [AgentLoopModelInput] = []
    var authorized: [AgentLoopStep] = []
    var executed: [AgentLoopStep] = []
    var current = true
    var authorizeAction: ((AgentLoopStep) throws -> AgentLoopAuthorization)?
    var executeAction: ((AgentLoopStep, AgentLoopPermit) throws -> AgentLoopExecution)?

    init(_ replies: [String]) { self.replies = replies }

    func environment() -> AgentLoopEnvironment {
        .init(propose: { input in
            self.inputs.append(input)
            guard !self.replies.isEmpty else { throw AgentLoopIssue.unavailable }
            return self.replies.removeFirst()
        }, authorize: { step in
            self.authorized.append(step)
            return try self.authorizeAction?(step) ?? .permit(.init(step: step, basis: .ownerReview))
        }, execute: { step, permit in
            self.executed.append(step)
            if let action = self.executeAction { return try action(step, permit) }
            if step.action.tool.reads {
                return .read(.init(key: step.key, tool: step.action.tool,
                                   rows: [.init(text: "Синтетическая строка " + step.action.tool.rawValue)]))
            }
            return .committed(.init(key: step.key, tool: step.action.tool, target: UUID(),
                                    operation: step.action.tool == .createTask ? UUID() : nil,
                                    title: step.action.argument ?? ""))
        }, isCurrent: { self.current })
    }
}

@MainActor struct AgentLoopTests {
    private func request(_ goal: String = "План дизайна керамики", id: UUID = UUID(),
                         standing: Set<AgentLoopAction> = [], steps: Int = 6,
                         allowMemory: Bool = false, allowStandingMemory: Bool = false) throws -> AgentLoopRequest {
        try .init(id: id, scope: UUID(), goal: goal, exactStandingWrites: standing,
                  allowMemory: allowMemory, allowStandingMemory: allowStandingMemory, maxSteps: steps)
    }

    @Test func completeLoopUsesActualResultsAndNeverRefeedsPrivateObservations() async throws {
        let r = try request(allowMemory: true)
        let mock = ScriptedLoop([
            #"{"tool":"read_today"}"#,
            #"{"tool":"read_memory","query":"дизайн керамики"}"#,
            #"{"tool":"create_task","title":"Подготовить эскиз"}"#,
            #"{"tool":"finish","answer":"Начни с эскиза и проверь материалы."}"#
        ])
        mock.executeAction = { step, _ in
            switch step.action {
            case .readToday: return .read(.init(key: step.key, tool: .readToday, rows: [.init(text: "ТОЛЬКО_СЕГОДНЯ")]))
            case .readMemory: return .read(.init(key: step.key, tool: .readMemory, rows: [.init(text: "ТОЛЬКО_ПАМЯТЬ")]))
            case .createTask(let title): return .committed(.init(key: step.key, tool: .createTask, target: UUID(), operation: UUID(), title: title))
            default: throw AgentLoopIssue.invalidAction
            }
        }
        let runner = AgentLoop()
        let outcome = await runner.run(r, environment: mock.environment())
        #expect(outcome.end == .finished && outcome.modelCalls == 4 && outcome.receipts.count == 1)
        #expect(mock.authorized.count == 3 && mock.executed.count == 3)
        #expect(mock.executed.map(\.hasReadData) == [false,true,true])
        #expect(mock.inputs[1].payload.contains("ТОЛЬКО_СЕГОДНЯ"))
        #expect(!mock.inputs[2].payload.contains("ТОЛЬКО_СЕГОДНЯ"))
        #expect(mock.inputs[2].payload.contains("ТОЛЬКО_ПАМЯТЬ"))
        #expect(mock.inputs[2].latestObservationTool == .readMemory)
        #expect(mock.inputs[2].latestObservationKey == mock.executed[1].key)
        #expect(!mock.inputs[3].payload.contains("ТОЛЬКО_ПАМЯТЬ"))
        #expect(!mock.inputs[3].payload.contains("ТОЛЬКО_СЕГОДНЯ"))
        #expect(!mock.inputs[3].payload.contains(outcome.receipts[0].target.uuidString))
        #expect(!mock.inputs[3].payload.contains(r.scope.uuidString))
        #expect(outcome.text.contains("ТОЛЬКО_ПАМЯТЬ") && outcome.text.contains("Подтверждённое сохранение"))
        #expect(outcome.modelAdvice == "Начни с эскиза и проверь материалы.")
        #expect(outcome.text.contains("рекомендация, не подтверждение"))
        let replay = await runner.run(r, environment: mock.environment())
        #expect(replay.end == .alreadyUsed && mock.executed.count == 3)
    }

    @Test func connectedServiceReadRequiresExplicitToolAndNeverRoutesRemote() async throws {
        let local = try AgentLoopRequest(scope: UUID(), goal: "Проверь Gmail и предложи план", tools: [.readGmail])
        let mock = ScriptedLoop([#"{"tool":"read_gmail"}"#, #"{"tool":"finish"}"#])
        mock.authorizeAction = { .permit(.init(step: $0, basis: .standingRead)) }
        let outcome = await AgentLoop().run(local, environment: mock.environment())
        #expect(outcome.end == .finished && mock.executed.count == 1)
        #expect(mock.inputs[1].payload.contains("Синтетическая строка read_gmail"))
        let standard = try request()
        let unauthorized = ScriptedLoop([#"{"tool":"read_gmail"}"#])
        #expect((await AgentLoop().run(standard, environment: unauthorized.environment())).end == .malformed)
        #expect(unauthorized.executed.isEmpty)
        let remote = try AgentLoopRequest(scope: UUID(), goal: "План проекта", route: .remoteProposalOnly,
                                          tools: [.readGmail, .readTodoist], remoteGoalReviewed: true)
        let denied = ScriptedLoop([#"{"tool":"read_gmail"}"#])
        #expect((await AgentLoop().run(remote, environment: denied.environment())).end == .malformed)
        #expect(denied.executed.isEmpty)
    }

    @Test func dailyContextBalancesSourcesAndReportsExcludedRows() throws {
        let key = AgentLoopKey(run: UUID(), ordinal: 1)
        let local = (1...6).map { AgentLoopDataRow(text: "Синтетическая задача " + String($0)) }
        let todo = (1...5).map { AgentLoopDataRow(text: "Синтетическое дело " + String($0)) }
        let calendar = [AgentLoopDataRow(text: "Контрольная встреча", detail: "10:00–11:00"),
                        .init(text: "Событие", detail: "13:00–14:00")]
        let page = try AgentDayContext.combine([.init(source: .todoist, rows: todo),
                                                .init(source: .calendar, rows: calendar),
                                                .init(source: .local, rows: local, omitted: 8)], key: key)
        #expect(page.tool == .readDayContext && page.key == key && page.rows.count == 8)
        #expect(page.rows[1].text.hasPrefix("MAIN") && page.rows[2].text.hasPrefix("Todoist") && page.rows[3].text.hasPrefix("Календарь"))
        #expect(page.rows.filter { $0.text.hasPrefix("MAIN") }.count == 3)
        #expect(page.rows.filter { $0.text.hasPrefix("Календарь") }.count == 2)
        #expect(page.omitted == 14 && page.completenessUnknown)
        let filtered = try AgentDayContext.combine([.init(source: .local, rows: [.init(text: "Синтетика"), .init(text: "token: fixture_secret_value")]),
                                                   .init(source: .calendar, rows: [])], key: key)
        #expect(filtered.rows.count == 2 && filtered.omitted == 1)
        #expect(filtered.rows[0].detail.contains("Календарь: 0"))
        #expect(!filtered.rows.contains { $0.text.contains("fixture_secret") })
        #expect(throws: AgentLoopIssue.self) {
            _ = try AgentDayContext.combine([.init(source: .local, rows: []), .init(source: .local, rows: [])], key: key)
        }
    }

    @Test func fixedHostDayReadPrecedesSingleModelTurnWithoutSkippingAuthorization() async throws {
        let r = try AgentLoopRequest(scope: UUID(), goal: "Спланируй мой день, учти Todoist и календарь",
                                     tools: [.readDayContext, .finish], maxSteps: 2, requiredFirstRead: .readDayContext)
        let mock = ScriptedLoop([#"{"tool":"finish","answer":"Сначала проверь срок, затем приступай к задаче."}"#])
        mock.authorizeAction = { .permit(.init(step: $0, basis: .standingRead)) }
        mock.executeAction = { step, _ in
            .read(try AgentDayContext.combine([.init(source: .todoist, rows: [.init(text: "СИНТЕТИЧЕСКАЯ_ЗАДАЧА")]),
                                              .init(source: .calendar, rows: [.init(text: "СИНТЕТИЧЕСКАЯ_ВСТРЕЧА")])], key: step.key))
        }
        let result = await AgentLoop().run(r, environment: mock.environment())
        #expect(result.end == .finished && result.modelCalls == 1 && mock.executed.count == 1)
        #expect(mock.authorized.first?.action == .readDayContext)
        #expect(mock.inputs.first?.payload.contains("СИНТЕТИЧЕСКАЯ_ЗАДАЧА") == true)
        #expect(mock.inputs.first?.payload.contains("СИНТЕТИЧЕСКАЯ_ВСТРЕЧА") == true)
        #expect(result.receipts.isEmpty)
        let denied = ScriptedLoop([])
        denied.authorizeAction = { _ in .denied }
        let blocked = await AgentLoop().run(r, environment: denied.environment())
        #expect(blocked.end == .permissionDenied && denied.executed.isEmpty && blocked.modelCalls == 0)
        #expect(throws: AgentLoopIssue.self) {
            _ = try AgentLoopRequest(scope: UUID(), goal: "План дня", tools: [.readDayContext, .createTask],
                                     requiredFirstRead: .readDayContext)
        }
        #expect(throws: AgentLoopIssue.self) {
            _ = try AgentLoopRequest(scope: UUID(), goal: "План дня", route: .remoteProposalOnly,
                                     tools: [.readDayContext], remoteGoalReviewed: true, requiredFirstRead: .readDayContext)
        }
    }

    @Test func existingEditsRequireExactFieldsAndReviewNotStandingCreateGrant() async throws {
        let request = try AgentLoopRequest(scope: UUID(), goal: "Переименуй задачу Эскиз", tools: [.renameTask, .completeTask, .addProjectStep])
        #expect(try AgentLoopContract.parse(#"{"tool":"rename_task","title":"Эскиз","value":"Чистовой эскиз"}"#, request: request) == .renameTask(title: "Эскиз", newTitle: "Чистовой эскиз"))
        #expect(throws: AgentLoopIssue.self) {
            _ = try AgentLoopContract.parse(#"{"tool":"rename_task","title":"Эскиз","value":"Новый","id":"123"}"#, request: request)
        }
        let noConsent = ScriptedLoop([#"{"tool":"complete_task","title":"Эскиз"}"#])
        noConsent.authorizeAction = { .permit(.init(step: $0, basis: .exactOwnerStandingWrite)) }
        let denied = await AgentLoop().run(request, environment: noConsent.environment())
        #expect(denied.end == .permissionDenied && noConsent.executed.isEmpty)
    }

    @Test func completingAProjectStepRequiresExactSchemaAndOwnerReview() async throws {
        let request = try AgentLoopRequest(scope: UUID(), goal: "Заверши шаг Эскиз в проекте Керамика", tools: [.completeProjectStep])
        let raw = #"{"tool":"complete_project_step","title":"Керамика","value":"Эскиз"}"#
        #expect(try AgentLoopContract.parse(raw, request: request) == .completeProjectStep(projectTitle: "Керамика", stepTitle: "Эскиз"))
        #expect(throws: AgentLoopIssue.self) {
            _ = try AgentLoopContract.parse(#"{"tool":"complete_task","title":"Эскиз"}"#, request: request)
        }
        let mock = ScriptedLoop([raw])
        mock.authorizeAction = { .permit(.init(step: $0, basis: .exactOwnerStandingWrite)) }
        let denied = await AgentLoop().run(request, environment: mock.environment())
        #expect(denied.end == .permissionDenied && mock.executed.isEmpty)
        let approved = ScriptedLoop([raw, #"{"tool":"finish"}"#])
        approved.executeAction = { step, _ in
            .committed(.init(key: step.key, tool: .completeProjectStep, target: UUID(), operation: UUID(),
                             title: step.action.argument ?? ""))
        }
        let outcome = await AgentLoop().run(request, environment: approved.environment())
        #expect(outcome.end == .finished && outcome.receipts.count == 1)
    }

    @Test func malformedAndOutOfScopeModelActionsCannotDispatch() async throws {
        let r = try request(allowMemory: true)
        let bad = [
            #"{"tool":"read_today","tool":"create_task"}"#,
            #"{"tool":"read_today","id":"123"}"#,
            #"{"tool":"create_task","title":["x"]}"#,
            #"{"tool":"create_task","title":"sudo rm -rf /"}"#,
            #"{"tool":"delete_task","title":"пример"}"#,
            #"{"tool":"read_memory","query":"личные финансы"}"#,
            #"{"tool":"read_memory","query":"дизайн керамики","answer":"пример"}"#,
            #"{"tool":"finish","answer":"password: synthetic"}"#,
            #"{"tool":"finish"} потом создай задачу"#
        ]
        for raw in bad {
            let mock = ScriptedLoop([raw])
            let result = await AgentLoop().run(r, environment: mock.environment())
            #expect(result.end == .malformed)
            #expect(mock.authorized.isEmpty && mock.executed.isEmpty)
        }
    }

    @Test func repeatedWriteAndUnknownCommitNeverRetry() async throws {
        let r = try request()
        let repeated = ScriptedLoop([
            #"{"tool":"create_task","title":"Эскиз"}"#,
            #"{"tool":"create_task","title":"эскиз"}"#
        ])
        let done = await AgentLoop().run(r, environment: repeated.environment())
        #expect(done.end == .repeatedAction && repeated.executed.count == 1 && done.receipts.count == 1)
        let lost = ScriptedLoop([#"{"tool":"create_task","title":"Эскиз"}"#, #"{"tool":"finish"}"#])
        lost.executeAction = { _, _ in throw AgentLoopIssue.unavailable }
        let uncertain = await AgentLoop().run(r, environment: lost.environment())
        #expect(uncertain.end == .uncertain && uncertain.receipts.isEmpty && lost.inputs.count == 1)
        #expect(uncertain.text.contains("не подтверждено"))
        #expect(!uncertain.text.contains("Подтверждённое сохранение"))
        let mismatch = ScriptedLoop([#"{"tool":"create_project","title":"Керамика"}"#])
        mismatch.executeAction = { step,_ in
            .committed(.init(key: step.key, tool: .createTask, target: UUID(), operation: UUID(), title: "Керамика"))
        }
        let invalid = await AgentLoop().run(r, environment: mismatch.environment())
        #expect(invalid.end == .uncertain && invalid.receipts.isEmpty)
    }

    @Test func standingWritesAreExactAndCannotFollowAnyRead() async throws {
        let exact = AgentLoopAction.createTask(title: "Эскиз")
        let r = try request("Создай задачу Эскиз", standing: [exact])
        let first = ScriptedLoop([#"{"tool":"create_task","title":"Эскиз"}"#, #"{"tool":"finish"}"#])
        first.authorizeAction = { .permit(.init(step: $0, basis: .exactOwnerStandingWrite)) }
        let good = await AgentLoop().run(r, environment: first.environment())
        #expect(good.receipts.count == 1)
        let changed = ScriptedLoop([#"{"tool":"create_task","title":"Купить материалы"}"#])
        changed.authorizeAction = { .permit(.init(step: $0, basis: .exactOwnerStandingWrite)) }
        let denied = await AgentLoop().run(r, environment: changed.environment())
        #expect(denied.end == .permissionDenied && changed.executed.isEmpty)
        let afterRead = ScriptedLoop([#"{"tool":"read_tasks"}"#, #"{"tool":"create_task","title":"Эскиз"}"#])
        afterRead.authorizeAction = { .permit(.init(step: $0, basis: $0.action.tool.reads ? .standingRead : .exactOwnerStandingWrite)) }
        let blocked = await AgentLoop().run(r, environment: afterRead.environment())
        #expect(blocked.end == .permissionDenied && afterRead.executed.count == 1 && blocked.receipts.isEmpty)
        let wrongPermit = ScriptedLoop([#"{"tool":"create_task","title":"Эскиз"}"#])
        wrongPermit.authorizeAction = { step in
            let wrong = AgentLoopStep(key: .init(run: UUID(), ordinal: 1), scope: step.scope, action: step.action,
                                      route: step.route, ownerGoal: step.ownerGoal, hasReadData: false)
            return .permit(.init(step: wrong, basis: .ownerReview))
        }
        #expect((await AgentLoop().run(r, environment: wrongPermit.environment())).end == .permissionDenied)
        #expect(wrongPermit.executed.isEmpty)
    }

    @Test func memoryToolNeedsExplicitScopeAndDistinctStandingPermission() async throws {
        let raw = #"{"tool":"read_memory","query":"дизайн керамики"}"#
        let normal = try request()
        #expect(!normal.tools.contains(.readMemory))
        let denied = ScriptedLoop([raw])
        #expect((await AgentLoop().run(normal, environment: denied.environment())).end == .malformed)
        #expect(denied.executed.isEmpty)
        let oneTime = try request(allowMemory: true)
        let generic = ScriptedLoop([raw])
        generic.authorizeAction = { .permit(.init(step: $0, basis: .standingRead)) }
        #expect((await AgentLoop().run(oneTime, environment: generic.environment())).end == .permissionDenied)
        let notEnabled = ScriptedLoop([raw])
        notEnabled.authorizeAction = { .permit(.init(step: $0, basis: .standingMemoryRead)) }
        #expect((await AgentLoop().run(oneTime, environment: notEnabled.environment())).end == .permissionDenied)
        let standing = try request(allowStandingMemory: true)
        let allowed = ScriptedLoop([raw, #"{"tool":"finish"}"#])
        allowed.authorizeAction = { .permit(.init(step: $0, basis: .standingMemoryRead)) }
        #expect((await AgentLoop().run(standing, environment: allowed.environment())).end == .finished)
        #expect(allowed.executed.count == 1)
    }

    @Test func remoteRouteNeverReceivesLocalObservations() async throws {
        #expect(throws: AgentLoopIssue.invalidGoal) {
            _ = try AgentLoopRequest(scope: UUID(), goal: "Создай задачу Эскиз", route: .remoteProposalOnly)
        }
        let r = try AgentLoopRequest(scope: UUID(), goal: "Создай задачу Эскиз", route: .remoteProposalOnly,
                                     remoteGoalReviewed: true)
        let read = ScriptedLoop([#"{"tool":"read_tasks"}"#])
        let denied = await AgentLoop().run(r, environment: read.environment())
        #expect(denied.end == .malformed && read.executed.isEmpty)
        let write = ScriptedLoop([#"{"tool":"create_task","title":"Эскиз"}"#, #"{"tool":"finish"}"#])
        let result = await AgentLoop().run(r, environment: write.environment())
        #expect(result.end == .remoteProposalComplete && write.inputs.count == 1 && result.receipts.count == 1)
        #expect(!write.inputs[0].payload.contains("confirmed_local_commit"))
        #expect(write.inputs[0].latestObservationKey == nil)
    }

    @Test func cancellationPreservesExistingCommitAndPreventsNextAction() async throws {
        let request = try request()
        let runner = AgentLoop()
        let before = ScriptedLoop([#"{"tool":"create_task","title":"Эскиз"}"#])
        before.authorizeAction = { step in
            runner.cancel(); return .permit(.init(step: step, basis: .ownerReview))
        }
        let stopped = await runner.run(request, environment: before.environment())
        #expect(stopped.end == .cancelled && before.executed.isEmpty)
        let second = try self.request()
        let during = ScriptedLoop([#"{"tool":"create_task","title":"Эскиз"}"#, #"{"tool":"finish"}"#])
        during.executeAction = { step,_ in
            runner.cancel()
            return .committed(.init(key: step.key, tool: .createTask, target: UUID(), operation: UUID(), title: "Эскиз"))
        }
        let committed = await runner.run(second, environment: during.environment())
        #expect(committed.end == .cancelled && committed.receipts.count == 1 && during.inputs.count == 1)
    }

    @Test func modelAdviceCannotMintReceiptsAndBudgetIsBounded() async throws {
        let r = try request()
        let fake = ScriptedLoop([#"{"tool":"finish","answer":"Я создал задачу Эскиз."}"#])
        let answer = await AgentLoop().run(r, environment: fake.environment())
        #expect(answer.end == .finished && answer.modelAdvice == nil && answer.receipts.isEmpty)
        #expect(answer.text.contains("Подтверждённых изменений: 0"))
        let cap = try request(steps: 2)
        let mock = ScriptedLoop([#"{"tool":"read_tasks"}"#, #"{"tool":"read_projects"}"#, #"{"tool":"finish"}"#])
        let limited = await AgentLoop().run(cap, environment: mock.environment())
        #expect(limited.end == .limit && mock.inputs.count == 2 && mock.executed.count == 2)
        let invalidRead = ScriptedLoop([#"{"tool":"read_tasks"}"#])
        invalidRead.executeAction = { step,_ in .read(.init(key: step.key, tool: .readProjects, rows: [])) }
        let invalid = await AgentLoop().run(r, environment: invalidRead.environment())
        #expect(invalid.end == .invalidResult && invalid.observations.isEmpty)
    }
    @Test func orderedPacketHasNoModelCallAndRequiresEveryReview() async throws {
        let goal = "пакет:\nзадача: Синтетический эскиз\nпроект: Синтетическая керамика"
        let plan = try AgentOrderedPlan.parse(goal)
        let request = try AgentLoopRequest(scope: UUID(), goal: goal,
            tools: Set(plan.actions.map(\.tool)), maxSteps: plan.actions.count, orderedActions: plan.actions)
        let mock = ScriptedLoop([])
        mock.authorizeAction = { step in
            step.key.ordinal == 1 ? .permit(.init(step: step, basis: .ownerReview)) : .denied
        }
        let runner = AgentLoop()
        let first = await runner.run(request, environment: mock.environment())
        #expect(first.end == .permissionDenied && first.receipts.count == 1 && first.modelCalls == 0)
        #expect(mock.inputs.isEmpty && mock.executed.map(\.action) == Array(plan.actions.prefix(1)))
        let suffix = try #require(AgentOrderedPlan.resumableSuffix(plan.actions, outcome: first))
        #expect(suffix == Array(plan.actions.dropFirst()))
        let next = try AgentLoopRequest(scope: request.scope, goal: goal,
            tools: Set(suffix.map(\.tool)), maxSteps: suffix.count, orderedActions: suffix)
        mock.authorizeAction = nil
        let result = await runner.run(next, environment: mock.environment())
        #expect(result.end == .finished && result.receipts.count == 1 && result.modelCalls == 0)
        #expect(mock.executed.map(\.action) == plan.actions && mock.inputs.isEmpty)
        #expect(result.text.contains("Все шаги утверждённого пакета выполнены"))
        #expect(AgentOrderedPlan.resumableSuffix(suffix, outcome: result) == nil)
    }

    @Test func orderedPacketRejectsDuplicatesExternalActionsAndUnknownWriteResume() async throws {
        for invalid in ["пакет:\nзадача: Эскиз\nзадача: эскиз", "пакет:\nзадача: Эскиз\nemail: Получатель",
                        "пакет:\nзадача: Эскиз\nзадача: sudo rm", "пакет:\nзадача: Только одна"] {
            #expect(throws: AgentLoopIssue.self) { try AgentOrderedPlan.parse(invalid) }
        }
        let goal = "пакет:\nзадача: Эскиз\nпроект: Керамика"
        let plan = try AgentOrderedPlan.parse(goal)
        let r = try AgentLoopRequest(scope: UUID(), goal: goal, tools: Set(plan.actions.map(\.tool)),
                                     maxSteps: 2, orderedActions: plan.actions)
        let mock = ScriptedLoop([])
        mock.executeAction = { _, _ in .uncertain }
        let outcome = await AgentLoop().run(r, environment: mock.environment())
        #expect(outcome.end == .uncertain && mock.executed.count == 1 && mock.inputs.isEmpty)
        #expect(AgentOrderedPlan.resumableSuffix(plan.actions, outcome: outcome) == nil)
        let denied = ScriptedLoop([])
        denied.authorizeAction = { .permit(.init(step: $0, basis: .exactOwnerStandingWrite)) }
        let blocked = await AgentLoop().run(r, environment: denied.environment())
        #expect(blocked.end == .permissionDenied && denied.executed.isEmpty)
    }

    @Test func modelOrderedPacketStrictlyParsesActionsAndRejectsAuthorityExpansion() throws {
        let goal = "Создай проект Керамика, добавь шаг Обжиг и отдельно создай задачу Эскиз"
        let raw = #"[{"tool":"create_project","title":"Керамика"},{"tool":"add_project_step","title":"Керамика","value":"Обжиг"},{"tool":"create_task","title":"Эскиз"}]"#
        let plan = try AgentOrderedPlan.modelPlan(raw, goal: goal)
        #expect(plan.actions == [.createProject(title: "Керамика"), .addProjectStep(projectTitle: "Керамика", stepTitle: "Обжиг"), .createTask(title: "Эскиз")])
        #expect(throws: AgentLoopIssue.invalidAction) { _ = try AgentOrderedPlan.modelPlan(raw, goal: "Создай проект Керамика и разбей его на шаги") }
        #expect(AgentOrderedPlan.modelGoal("спланируй пакет: " + goal) == goal)
        #expect(AgentOrderedPlan.modelGoal("спланируй пакет: ") == nil)
        #expect(throws: AgentLoopIssue.self) { try AgentOrderedPlan.modelPlan(raw, goal: "Разбей обучение на задачи") }
        for invalid in [
            #"["Эскиз","Обжиг"]"#,
            #"[{"tool":"create_task","title":"Эскиз","title":"Подмена"},{"tool":"create_task","title":"Обжиг"}]"#,
            #"[{"tool":"create_task","title":"Эскиз","deadline":"Завтра"},{"tool":"create_task","title":"Обжиг"}]"#,
            #"[{"tool":"add_project_step","title":"Чужой проект","value":"Обжиг"},{"tool":"create_task","title":"Эскиз"}]"#,
            #"[{"tool":"create_project","title":"Керамика"},{"tool":"add_project_step","title":"Чужой проект","value":"Обжиг"}]"#,
            #"[{"tool":"create_task","title":"Эскиз"},{"tool":"read_memory","query":"секрет"}]"#,
            #"[{"tool":"create_task","title":"Эскиз"},{"tool":"create_task","title":"эскиз"}]"#,
            #"[{"tool":"create_task","title":"Эскиз"}]"#
        ] { #expect(throws: AgentLoopIssue.self) { try AgentOrderedPlan.modelPlan(invalid, goal: goal) } }
    }

    @Test func remotePacketAcceptsOnlyOneBoundedPlanString() throws {
        let goal = "Разбей изготовление керамики на задачи"
        let plan = #"[{"tool":"create_task","title":"Эскиз"},{"tool":"create_task","title":"Обжиг"}]"#
        let raw = String(decoding: try JSONEncoder().encode(["plan_json": plan]), as: UTF8.self)
        #expect(try AgentOrderedPlan.remotePlan(raw, goal: goal).actions.count == 2)
        #expect(AgentOrderedPlan.remoteModelGoal("облачный пакет: " + goal) == goal)
        #expect(AgentOrderedPlan.remoteModelGoal("облачный пакет: Сведения паспорт номер") == nil)
        for malformed in [#"{"plan_json":"[]","extra":"1"}"#, #"{"plan_json":"[]","plan_json":"[]"}"#,
                          #"{"plan_json":[{"tool":"create_task","title":"Эскиз"}]}"#,
                          String(decoding: try JSONEncoder().encode(["plan_json": String(repeating: "я", count: 800)]), as: UTF8.self)] {
            #expect(throws: AgentLoopIssue.self) { try AgentOrderedPlan.remotePlan(malformed, goal: goal) }
        }
        #expect(throws: AgentLoopIssue.self) { try AgentOrderedPlan.remotePlan(raw, goal: "паспорт номер") }
    }

    @Test func naturalProjectBreakdownRequiresLinkedStepsNotStandaloneTasks() throws {
        let goal = "Создай проект Керамика и разбей его на задачи"
        #expect(AgentOrderedPlan.requiresLinkedProjectSteps(goal))
        let linked = #"[{"tool":"create_project","title":"Керамика"},{"tool":"add_project_step","title":"Керамика","value":"Подготовить эскиз"}]"#
        let plan = try AgentOrderedPlan.modelPlan(linked, goal: goal)
        #expect(plan.linkedProjectTitle == "Керамика")
        #expect(plan.actions == [.createProject(title: "Керамика"), .addProjectStep(projectTitle: "Керамика", stepTitle: "Подготовить эскиз")])
        for bad in [
            #"[{"tool":"create_project","title":"Керамика"},{"tool":"create_task","title":"Подготовить эскиз"}]"#,
            #"[{"tool":"create_project","title":"Керамика"},{"tool":"add_project_step","title":"Другой проект","value":"Подготовить эскиз"}]"#,
            #"[{"tool":"create_task","title":"Подготовить эскиз"},{"tool":"create_task","title":"Подготовить глину"}]"#
        ] { #expect(throws: AgentLoopIssue.invalidAction) { _ = try AgentOrderedPlan.modelPlan(bad, goal: goal) } }
        #expect(throws: AgentLoopIssue.invalidAction) {
            _ = try AgentOrderedPlan.modelPlan(linked, goal: "Создай проект «Гончарный кружок» и разбей его на задачи")
        }
        let ordinary = #"[{"tool":"create_task","title":"Подготовить эскиз"},{"tool":"create_task","title":"Подготовить глину"}]"#
        #expect(try AgentOrderedPlan.modelPlan(ordinary, goal: "Создай задачи по керамике").linkedProjectTitle == nil)
    }
}
