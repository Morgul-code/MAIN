import Foundation
import MainDomain
import Testing
@testable import MainCore
@testable import MainApp

private actor DayOffline: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor private final class DayTransport: Transport {
    var actions = [String]()
    var packets = [String]()
    var hook: ((Int) throws -> Void)?
    func fetch(_ request: URLRequest) async throws -> Reply {
        packets.append(String(decoding: request.httpBody ?? Data(), as: UTF8.self))
        try hook?(packets.count)
        guard !actions.isEmpty else { throw URLError(.cancelled) }
        let parts = actions.removeFirst().components(separatedBy: " ")
        let object = ["action":parts[0], "order":parts.count > 1 ? parts[1] : "", "start":parts.count > 2 ? parts[2] : ""]
        let reply = String(decoding: try Codec.encode(object), as: UTF8.self)
        let content: [String:Any] = ["role":"model","parts":[["text":reply]]]
        let candidate: [String:Any] = ["finishReason":"STOP","content":content]
        return .init(status: 200, body: try JSONSerialization.data(withJSONObject:
            ["modelVersion":"gemini-3.5-flash-lite","candidates":[candidate]]))
    }

    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        throw URLError(.unsupportedURL)
    }
}

@MainActor struct CloudDayTests {
    private let env = ProcessInfo.processInfo.environment
    private let day = Schedule.day(Date())
    private let goal = "Составь план на сегодня"
    private let edit = "А теперь сдвинь начало на 14:00, сохрани тот же порядок."
    private let resume = "Вернись к прерванному плану дня и заверши его проверку."

    private func fixture(_ transport: DayTransport) throws -> Client {
        let adapter = GeminiChatProvider(probe: GeminiProbe(http: transport))
        let main = Client(gemini: adapter)
        try adapter.configure(key: "fixture-" + UUID().uuidString)
        adapter.choose(.lite)
        adapter.allowFree(true)
        main.chat.reset(to: adapter)
        return main
    }

    private func prepare(_ main: Client, root: URL, keys: ProfileKeys = ProfileKeys(), seed: Bool = true) async throws -> Workspace {
        let space = try Workspace(directory: root, keys: keys, server: DayOffline())
        main.workspace = space
        main.cloudDay.now = { day.addingTimeInterval(8*3600) }
        main.cloudDay.calendar = { _ in
            [.init(start: day.addingTimeInterval(9*3600), end: day.addingTimeInterval(10*3600))]
        }
        main.cloudDay.review = { _ in true }
        guard seed else { return space }
        try space.setAgentPreferences(autoCreate: false, localContext: true)
        try space.setCalendarSelection(["fixture-calendar"])
        let binding = try #require(AgentServiceBinding.calendar(["fixture-calendar"], profile: main.profileNamespace.scope))
        try space.setAgentServiceReadGrant(.calendar, grant: .init(source: .calendar, binding: binding))
        for (i,title) in ["Макет выставки", "Эскиз моста"].enumerated() {
            var task = Draft(title, kind: .task)
            task.sensitivity = .device
            task.localContext = true
            task.booking = Booking(i == 0 ? 40 : 30)
            task.priority = i == 0 ? .high : .normal
            task.due = Schedule.day(day,plus: 1).addingTimeInterval(-120)
            let approval = try space.propose(Mutation(.createTask,data:task))
            _ = try await space.confirm(approval)
        }
        return space
    }

    private func send(_ prompt: String, _ main: Client) async throws {
        main.chat.draft = prompt
        main.submit()
        guard let task = main.agentChatTask else {
            print("Day route missed",main.chat.exchanges.last?.answer.prefix(160) ?? "",main.mode)
            throw Failure.denied
        }
        await task.value
        print("Day",main.cloudDay.trace,main.chat.exchanges.last?.answer ?? "no reply")
    }

    private func check(_ main: Client, _ space: Workspace, alternate: Bool = false) async throws {
        var reviews = 0
        main.cloudDay.review = { _ in reviews += 1; return true }
        let before = space.records
        let request = alternate
            ? "Как бы мне разумно разложить оба дела по свободным окнам до вечера? Оставь этот расклад на сегодня в виде черновика."
            : goal
        try await send(request, main)
        let first = try #require(try space.intelligenceState().cloudDays?.last)
        let initial = try #require(first.plan)
        try #require(first.revision == 1 && first.request == nil && first.savedPendingCheck == nil)
        #expect(initial.items.count == 2)
        #expect(initial.items.values.allSatisfy { ($0.end ?? .distantFuture) <= day.addingTimeInterval(9*3600) ||
            ($0.start ?? .distantPast) >= day.addingTimeInterval(10*3600) })
        #expect(main.cloudDay.trace.contains("read_tasks") && main.cloudDay.trace.contains("read_calendar"))
        #expect(main.cloudDay.trace.last == "verify_goal")
        try await send(alternate ? "Пусть первое начнётся ровно в 14:00, второе за ним, очередность не меняй." : edit, main)
        let second = try #require(try space.intelligenceState().cloudDays?.last)
        let corrected = try #require(second.plan)
        #expect(first.id == second.id && second.revision == 2 && second.request == nil)
        #expect(corrected.items.values.compactMap(\.start).min() == day.addingTimeInterval(14*3600))
        func order(_ plan: M9State.DayPlan) -> [UUID] {
            plan.items.sorted { ($0.value.start ?? .distantPast) < ($1.value.start ?? .distantPast) }.map(\.key)
        }
        #expect(order(initial) == order(corrected))
        #expect(main.cloudDay.trace.last == "verify_goal")
        #expect(reviews == 1)
        #expect(space.records == before)
    }

    @Test func mockComposer() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = DayTransport(), main = try fixture(transport)
        let space = try await prepare(main, root: root)
        transport.actions = ["read_calendar","read_tasks","propose_plan T9","propose_plan T2,T1","save_plan","verify_goal",
                             "read_saved_plan","read_calendar","propose_plan T2,T1 14:00","save_plan","verify_goal"]
        try await check(main, space)
        #expect(transport.packets.count == 11)
        let ledger = space.modelBudgetState.ledger
        #expect(ledger.totals(contour: .personal,module: .planning,at: Date()).requests == 11)
        #expect(ledger.totals(contour: .engineering,at: Date()).requests == 0)
        let sent = transport.packets.joined()
        #expect(sent.contains("readBack") && sent.contains("preview") && sent.contains("error"))
        #expect(!sent.contains("Макет") && !sent.contains("Эскиз") && !sent.contains("fixture-calendar"))
        for row in space.records { #expect(!sent.contains(row.id.uuidString)) }
    }

    @Test func mockCrossChatDenial() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = DayTransport(), main = try fixture(transport)
        let space = try await prepare(main, root: root)
        transport.actions = ["read_tasks"]
        try await send(goal, main)
        let old = try #require(try space.intelligenceState().cloudDays?.last)
        try #require(old.request == goal)
        main.chat.startNextChat()
        main.cloudDay.review = { _ in false }
        let count = transport.packets.count
        transport.actions = ["resume_plan"]
        try await send(resume, main)
        #expect(transport.packets.count == count + 1)
        #expect(transport.packets.last?.contains(goal) == false)
        #expect(try space.intelligenceState().cloudDays?.last?.chat == old.chat)
    }

    @Test(arguments: ["decline","budget","revoked","changed","cancel","newChat","denied"])
    func mockBoundaries(_ kind: String) async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = DayTransport(), main = try fixture(transport)
        let space = try await prepare(main, root: root)
        transport.actions = ["read_tasks","read_calendar","propose_plan T1","save_plan","verify_goal"]
        switch kind {
        case "decline": main.cloudDay.review = { _ in false }
        case "budget": try space.setModelModuleBudgetLimits(.init(daily: .init(requests: 0)),
                              contour: .personal,module: .planning,expected: nil)
        case "cancel":
            transport.hook = { [weak main] in if $0 == 2 { main?.cancelAgentChat() } }
        case "newChat":
            transport.hook = { [weak main] in if $0 == 2 { main?.chat.startNextChat() } }
        case "revoked":
            transport.hook = { if $0 == 2 { try space.setAgentServiceReadGrant(.calendar, grant: nil) } }
        case "changed":
            main.cloudDay.calendar = { _ in
                transport.packets.count < 4 ? [] : [.init(start: day, end: Schedule.day(day,plus: 1))]
            }
        default: try space.setAgentServiceReadGrant(.calendar, grant: nil)
        }
        main.chat.draft = goal
        main.submit()
        await main.agentChatTask?.value
        #expect(transport.packets.count == (["revoked","newChat","cancel"].contains(kind) ? 2 : kind == "changed" ? 4 : 0))
        #expect(try space.intelligenceState().cloudDays?.last?.plan == nil)
    }

    private func liveClient() async throws -> Client {
        guard let directory = env["MAIN_M9_ACCOUNT_DIRECTORY"] else { throw Failure.denied }
        let namespace = ProfileNamespace(directory: URL(fileURLWithPath: directory, isDirectory: true))
        let main: Client
        switch env["MAIN_M9_DAY_PROVIDER"] {
        case "included-plan":
            let plan = PlanProvider(scopedService: namespace.accountService)
            try plan.restore()
            guard plan.permitted else { throw Failure.scope }
            plan.allowIncludedUsage(true)
            try await plan.loadModels()
            main = Client(plan: plan)
            main.chat.reset(to: plan)
        case "confirmed-free-no-billing":
            guard let key = try GeminiKeychain(namespace: namespace).load() else { throw Failure.denied }
            let gemini = GeminiChatProvider()
            try gemini.configure(key: key)
            gemini.choose(.lite)
            gemini.allowFree(true)
            main = Client(gemini: gemini)
            main.chat.reset(to: gemini)
        default: throw Failure.denied
        }
        print("Cloud day model",main.currentModelDescriptor?.id.model ?? "unavailable")
        return main
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_M9_DAY_PROVIDER"] != nil))
    func liveChat() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let main = try await liveClient()
        let space = try await prepare(main, root: root)
        try await check(main, space, alternate: env["MAIN_M9_DAY_TRANSFER"] == "1")
        let totals = space.modelBudgetState.ledger.totals(contour: .personal,module: .planning,at: Date())
        print("Day requests", totals.requests, "charged tokens", totals.chargedTokens, "unknown", totals.unknownTokenRequests)
    }
}

extension CloudDayTests {
    /// Run twice in different test processes. Only a disposable profile may
    /// be used. No account data, provider credential or grant is exported.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_M9_RESTART_ID"] != nil))
    func restart() async throws {
        guard let id = UUID(uuidString: env["MAIN_M9_RESTART_ID"] ?? ""),
              let phase = env["MAIN_M9_RESTART_PHASE"], ["interrupt","resume"].contains(phase) else {
            throw Failure.denied
        }
        let first = phase == "interrupt"
        let root = URL.temporaryDirectory.appendingPathComponent("m9-day-" + id.uuidString)
        let key = root.appendingPathComponent("synthetic-key")
        if first {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try Codec.encode(ProfileKeys()).write(to: key, options: .withoutOverwriting)
        }
        let keys = try Codec.decode(ProfileKeys.self, Data(contentsOf: key))
        let transport = DayTransport()
        let main: Client
        if env["MAIN_M9_DAY_PROVIDER"] != nil {
            main = try await liveClient()
        } else {
            main = try fixture(transport)
            transport.actions = first ? ["read_tasks","read_calendar","propose_plan T1,T2","save_plan"] :
                ["resume_plan","read_calendar","read_saved_plan","verify_goal"]
        }
        let space = try await prepare(main, root: root.appendingPathComponent("profile"), keys: keys, seed: first)
        print("Day process",ProcessInfo.processInfo.processIdentifier,phase)
        if first {
            let source = try #require(main.cloudDay.calendar)
            main.cloudDay.calendar = { window in
                if try space.intelligenceState().cloudDays?.last?.savedPendingCheck == true {
                    throw CancellationError()
                }
                return try source(window)
            }
            try await send(goal, main)
            let saved = try #require(try space.intelligenceState().cloudDays?.last)
            #expect(saved.request == goal && saved.savedPendingCheck == true && saved.revision == 1)
            #expect(main.cloudDay.trace.last == "save_plan")
        } else {
            let saved = try #require(try space.intelligenceState().cloudDays?.last)
            try #require(saved.request == goal && saved.savedPendingCheck == true && saved.chat != main.chat.conversationID)
            var previews = [String]()
            main.cloudDay.review = { message in previews.append(message); return true }
            try #require(space.agentUseLocalContext && space.grants.tasks && space.grants.memory)
            try #require(space.agentServiceReadGrants.first?.binding == AgentServiceBinding.calendar(["fixture-calendar"], profile: main.profileNamespace.scope))
            try await send(resume, main)
            let done = try #require(try space.intelligenceState().cloudDays?.last)
            #expect(main.cloudDay.trace.first == "resume_plan" && main.cloudDay.trace.last == "verify_goal")
            #expect(!main.cloudDay.trace.contains("save_plan") && previews.contains { $0.contains(goal) })
            #expect(done.id == saved.id && done.request == nil && done.revision == 1 && done.savedPendingCheck == nil)
            #expect(done.plan?.items == saved.plan?.items && done.chat == main.chat.conversationID)
            if done.request == nil { try FileManager.default.removeItem(at: root) }
        }
    }
}
