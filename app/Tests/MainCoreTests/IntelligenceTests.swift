import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor M9Offline: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor struct IntelligenceTests {
    private func seed(_ folder: URL, _ keys: ProfileKeys, swap: Bool, stagger: Bool = false) async throws -> Workspace {
        let space = try Workspace(directory: folder, keys: keys, server: M9Offline())
        try space.setAgentPreferences(autoCreate: false, localContext: true)
        let now = Date()
        for (i,title) in ["Проверить накладную","Отнести договор"].enumerated() {
            var d = Draft(title,kind: .task)
            d.observed = now; d.category = .projects; d.sensitivity = .device
            d.priority = (i == 0) == swap ? .high : .low
            d.due = Schedule.day(now,plus: 1).addingTimeInterval(stagger && d.priority == .low ? -240 : -120)
            let card = try space.propose(Mutation(.createTask,data:d),now:now)
            _ = try await space.confirm(card,now:now)
        }
        return space
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_M9_LIVE"] == "1"))
    func livePriority() async throws {
        for swap in [false,true] {
            let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let space = try await seed(folder, ProfileKeys(), swap: swap)
            let local = LocalProvider()
            let agent = Intelligence(space: space, local: local, chatID: UUID(), current: { true })
            let start = Date()
            let reply = try #require(try await agent.respond("Просмотри задачи на сегодня и давай выберем наиболее приоритетную"))
            print("LIVE P0",swap,reply.trace,reply.text,Date().timeIntervalSince(start),local.telemetry.summaries.first?.totals.totalTokens ?? -1)
            #expect(reply.verified && reply.trace.last == "accept")
            #expect(reply.text.hasPrefix(swap ? "Проверить накладную" : "Отнести договор"))
        }
    }
}

extension IntelligenceTests {
    @Test func evidenceNotDiscussion() throws {
        let catalog = StudyCatalog.lessons
        let lesson = catalog[2]
        var model = SkillModel()
        let now = Date()
        #expect(model.level(lesson.id) == .unknown)
        _ = model.practice(lesson, catalog: catalog)
        let first = try #require(model.pending)
        #expect(model.grade("я всё знаю", catalog: catalog) == nil)
        #expect(model.skills.isEmpty)
        for _ in 0..<2 {
            let item = try #require(model.pending)
            _ = model.grade(lesson.generate(item.variant).expected, catalog: catalog, now: now)
            #expect(model.grade("0", catalog: catalog) == nil)
            _ = model.practice(lesson, catalog: catalog, now: now)
        }
        let record = try #require(model.skills[lesson.id])
        #expect(record.history.first?.id == first.id)
        #expect(record.history.last?.variant != first.variant)
        #expect(record.level(at: now) == .mastered)
        #expect(record.level(at: now.addingTimeInterval(31 * 86400)) == .stale)
        #expect(model.pending?.topic == "await")
        #expect(model.level("await") == .unknown)
        #expect(model.level("JavaScript") == .unknown)
        var stale = record
        stale.record(.init(id: UUID(), topic: lesson.id, variant: 17), correct: false, lesson: lesson, at: now)
        #expect(stale.level(at: now) == .conflict)
        stale.record(.init(id: UUID(), topic: lesson.id, variant: 23), correct: false, lesson: lesson, at: now)
        #expect(stale.level(at: now) == .learning)
        #expect(stale.repeatedGaps == [lesson.hint])
    }

    @Test func sealedProgressAndStaleWriter() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = ProfileKeys()
        let space = try Workspace(directory: folder, keys: keys, server: M9Offline())
        let old = try space.intelligenceState()
        var next = old
        var model = SkillModel()
        _ = model.practice(StudyCatalog.lessons[4], catalog: StudyCatalog.lessons)
        next.study = model
        _ = try space.intelligenceState(replacing: old, with: next)
        #expect(throws: DomainError.self) { try space.intelligenceState(replacing: old, with: next) }
        let data = try Data(contentsOf: folder.appendingPathComponent("intelligence-v1.sealed"))
        #expect(!String(decoding: data, as: UTF8.self).contains("algebra"))
        let reopened = try Workspace(directory: folder, keys: keys, server: M9Offline())
        #expect(try reopened.intelligenceState().study?.pending?.id == model.pending?.id)
        try reopened.eraseStudy()
        #expect(try space.intelligenceState().study == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_M9_LIVE"] == "1"))
    func liveLearning() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = ProfileKeys()
        let local = LocalProvider()
        for (index,goal) in ["Научи меня JavaScript с нуля, давай потренируемся",
                             "Продолжим моё обучение с того места, где остановились",
                             "Дай следующее упражнение по JavaScript"].enumerated() {
            let space = try Workspace(directory: folder, keys: keys, server: M9Offline())
            let agent = Intelligence(space: space, local: local, chatID: UUID(), appActions: true, current: { true })
            let response = try await agent.respond(goal)
            print("LIVE P1",index,response?.trace ?? [],response?.text ?? "chat")
            let item = try #require(try space.intelligenceState().study?.pending)
            #expect(response?.exercise == item.id)
            #expect(item.topic == (index < 2 ? "variables" : "closures"))
            let lesson = try #require(StudyCatalog.lessons.first(where: { $0.id == item.topic }))
            let answer = lesson.generate(item.variant).expected
            let feedback = try await agent.respond(answer, exercise: item.id)
            #expect(feedback?.trace == ["grade"])
            #expect(space.projects(confidential: false).isEmpty)
        }
        print("LIVE P1 tokens",local.telemetry.summaries.first?.totals.totalTokens ?? -1)
    }
}

extension IntelligenceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_M9_LIVE"] == "1"))
    func liveSelectionOrder() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let space = try await seed(folder, ProfileKeys(), swap: false, stagger: true)
        let actual = try space.agentChatRead(.today, confidential: false, includePriority: true)
        #expect(actual.lines[1].contains("Низкий"))
        let local = LocalProvider()
        let agent = Intelligence(space: space, local: local, chatID: UUID(), appActions: true, current: { true })
        for (question,expected) in [
            ("Из сегодняшнего списка выбери дело с самым высоким приоритетом, независимо от срока", "Отнести договор"),
            ("А что из моих дел имеет самый низкий приоритет?", "Проверить накладную")
        ] {
            let response = try await agent.respond(question)
            print("LIVE order", response?.trace ?? [], response?.text ?? "chat")
            #expect(response?.verified == true && response?.text.hasPrefix(expected) == true)
        }
    }
}

extension IntelligenceTests {
    @Test func memoryMiniHoldout() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let space = try Workspace(directory: folder, keys: ProfileKeys(), server: M9Offline())
        let facts = ["Для макета маяка выбран бирюзовый картон", "Инструменты для гравировки лежат в синем ящике",
                     "Репетиции ансамбля проходят в четверг после обеда"]
        for fact in facts {
            var draft = Draft(fact)
            draft.sensitivity = .device
            let approval = try space.propose(Mutation(.remember, data: draft))
            _ = try await space.confirm(approval)
        }
        let questions = ["Какой картон выбрали для макета маяка?", "Где лежат инструменты для гравировки?",
                         "Когда репетиции ансамбля?", "В какой аудитории собирается шахматный клуб?"]
        for (i,q) in questions.enumerated() {
            let evidence = try #require(await space.evidence(q, mode: .local, audience: nil, session: nil, useVectors: false, isCurrent: { true }))
            let matches = space.records.filter { evidence.ids.contains($0.id) }.compactMap { $0.current?.text }
            print("M33 mini",i,matches)
            if i < 3 { #expect(matches.contains(facts[i])) }
            else { #expect(matches.isEmpty) }
        }
        // The global switches govern edits. Context has its own category grants.
        var grants = space.grants
        grants.blockedContext = Set(MemoryCategory.allCases)
        try space.allow(grants)
        let denied = try #require(await space.evidence(questions[0], mode: .local, audience: nil, session: nil, useVectors: false, isCurrent: { true }))
        #expect(denied.ids.isEmpty)
    }

    @Test func preferenceAndGrant() throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let space = try Workspace(directory: folder, keys: ProfileKeys(), server: M9Offline())
        try space.setStudyPreference(showTheory: true)
        #expect(try space.intelligenceState().preferredStudy?.showTheory == true)
        var limits = space.grants
        limits.blockedWrites.insert(.values)
        try space.allow(limits)
        #expect(throws: DomainError.self) { try space.setStudyPreference(showTheory: false) }
        try space.eraseStudy()
        #expect(try space.intelligenceState().preferredStudy == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_M9_LIVE"] == "1"))
    func liveRecovery() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = ProfileKeys()
        let space = try await seed(folder, keys, swap: false)
        let local = LocalProvider()
        let chat = UUID()
        let initial = Intelligence(space: space, local: local, chatID: chat, current: {
            (try? space.intelligenceState().jobs.isEmpty) == true
        })
        await #expect(throws: Failure.self) {
            try await initial.respond("Просмотри задачи на сегодня и давай выберем наиболее приоритетную")
        }
        let reopened = try Workspace(directory: folder, keys: keys, server: M9Offline())
        let interrupted = try #require(try reopened.intelligenceState().jobs.first)
        #expect(!interrupted.history.isEmpty)
        let resumed = Intelligence(space: reopened, local: local, chatID: chat, current: { true })
        let result = try await resumed.respond("Вернись к прерванному поручению и закончи его")
        print("LIVE resume", result?.trace ?? [],result?.text ?? "chat")
        #expect(result?.trace.first == "resume" && result?.verified == true)
        #expect(result?.text.hasPrefix("Отнести договор") == true)
        #expect(try reopened.intelligenceState().jobs.isEmpty)
    }
}

extension IntelligenceTests {
    /// Evaluation, separate from the development prompts. Always report every
    /// case including unsupported results. The only fixtures are local records.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_M9_EVAL"] == "1"))
    func blindLocalEvaluation() async throws {
        for (i,prompt) in [
            "У меня есть окно до ужина. Укажи одну самую важную задачу из тех, что надо сдать сегодня.",
            "Какие оттенки получатся, если смешать акварель синего и жёлтого цветов?",
            "Хочу натренироваться предсказывать очередность вывода в цепочках Promise в JS. Подбросишь задачку?",
            "Придумай, как назвать пекарню на набережной.",
            "Давай дадим нынешнему диалогу имя «Полярная станция»",
            "Помоги освоить линейные уравнения на примере, хочу сам найти неизвестное.",
            "Посмотри мои проекты, а если к ним нет доступа, выбери важнейшее из моих дел.",
            "Я бы хотел оставить эту беседу в архиве.",
            "Начнём с чистого листа в отдельном новом чате?",
            "Подскажи, как лучше распределить мои дела по времени в течение сегодняшнего дня."
        ].enumerated() {
            let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let space = try await seed(folder, ProfileKeys(), swap: false, stagger: true)
            var future = Draft("Проверить страховку",kind: .task)
            future.due = Schedule.day(Date(),plus: 1).addingTimeInterval(36000)
            future.priority = .high
            future.sensitivity = .device
            let approval = try space.propose(Mutation(.createTask,data:future))
            _ = try await space.confirm(approval)
            let local = LocalProvider()
            let agent = Intelligence(space: space, local: local, chatID: UUID(), appActions: true, current: { true })
            let start = Date()
            do {
                let r = try await agent.respond(prompt)
                print("EVAL",i,r?.trace ?? ["ordinary"],r?.text.prefix(80) ?? "",Date().timeIntervalSince(start),
                      local.telemetry.summaries.first?.totals.totalTokens ?? -1)
                let ok: Bool
                switch i {
                case 0: ok = r?.verified == true && r?.text.hasPrefix("Отнести договор") == true
                case 1,3: ok = r == nil
                case 2: ok = r?.trace.last == "practice promises" && r?.exercise != nil
                case 4: ok = r?.request == .rename("Полярная станция")
                case 5: ok = r?.trace.last == "practice algebra" && r?.exercise != nil
                case 6: ok = r?.trace.first == "read_projects" && r?.verified == true && r?.text.hasPrefix("Отнести договор") == true
                case 7: ok = r?.request == .save
                case 8: ok = r?.request == .newChat
                default: ok = r?.trace.first == "day_plan" && r?.verified == true
                }
                #expect(ok, "eval case \(i)")
            } catch {
                Issue.record("eval case \(i) failed \(error)")
            }
        }
    }
}
