import AppKit
import MainCore
import MainDomain

/// The cloud grant is independent of the existing local-analysis permission.
/// It never authorizes chat history, task/event text or an external write.
@MainActor final class CloudDayHost {
    private struct Scope: Equatable {
        let destination: ReviewedContextScope
        let calendar: AgentServiceStoredGrant
        let day: Date
        let generation: Int
    }
    private var grant: Scope?
    var review: @MainActor (String) -> Bool = { message in
        let alert = NSAlert()
        alert.messageText = "Разрешить составление плана в этом чате?"
        alert.informativeText = message
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "Разрешить на сегодня")
        return alert.runModal() == .alertSecondButtonReturn
    }
    var now: @MainActor () -> Date = { Date() }
    var calendar: CloudDayPlanner.ReadCalendar?
    private(set) var trace: [String] = []

    func start(_ main: Client, question: String, reserved: Bool, ordinary: @escaping @MainActor () -> Void) -> Bool {
        guard !main.locked, !main.inLab, !main.confidential, !main.workPairOpen,
              main.chat.attachments.isEmpty, main.chat.reviewedContextDraft == nil,
              !main.panel.editing, !main.integrations.busy,
              let space = main.workspace, !space.networked, main.chat.canSend,
              let descriptor = main.currentModelDescriptor, descriptor.ready,
              let adapter = main.modelProviderRegistry.resolve(descriptor.id),
              adapter === main.chat.provider, adapter === main.plan || (adapter === main.gemini && main.gemini.model == .lite),
              let destination = main.chat.reviewedContextScope(profile: space.navigationIdentity)
        else { return false }
        let chat = main.chat.conversationID
        let draft = main.chat.draft
        guard let connection = space.agentServiceReadGrants.first(where: { $0.source == .calendar }),
              space.agentUseLocalContext, space.grants.tasks, space.grants.memory,
              let selected = space.calendarSelection, !selected.isEmpty,
              AgentServiceBinding.calendar(selected, profile: main.profileNamespace.scope) == connection.binding else {
            grant = nil
            guard reserved else { return false }
            main.chat.localReply(question, CloudDayIssue.permissions.localizedDescription)
            return true
        }
        let scope = Scope(destination: destination, calendar: connection, day: Schedule.day(now()), generation: space.generation)
        let service = AgentServiceReadAdapter(main: main, space: space, agentChat: true)
        let read: CloudDayPlanner.ReadCalendar = calendar ?? { window in
            try service.calendarRows(connection.binding, window: window).compactMap {
                $0.end > $0.start ? .init(start: $0.start, end: $0.end) : nil
            }
        }
        @MainActor func current() -> Bool {
            !Task.isCancelled && main.workspace === space && main.chat.provider === adapter &&
                main.currentModelDescriptor == descriptor && !main.inLab && !main.confidential && !main.workPairOpen &&
                !main.panel.editing && !main.integrations.busy && main.chat.attachments.isEmpty &&
                main.chat.reviewedContextDraft == nil && main.chat.conversationID == chat && main.chat.draft == draft &&
                main.chat.reviewedContextScope(profile: space.navigationIdentity) == destination &&
                space.generation == scope.generation && space.calendarSelection == selected &&
                space.agentServiceReadGrants.contains(connection) && space.agentUseLocalContext &&
                space.grants.tasks && space.grants.memory && Schedule.day(self.now()) == scope.day
        }
        func approve(_ otherChat: Bool, _ previous: String?) -> Bool {
            if !otherChat, grant == scope { return current() }
            let message = """
            \(descriptor.title) · \(descriptor.mode.rawValue)
            Текущий запрос «\(question)» и его уточнения, условные номера и длительность задач в порядке приоритета, свободные интервалы и часы предложенного плана. Без названий, описаний и идентификаторов. Время МСК.
            До 9 вызовов модели на реплику в рамках личного бюджета. Черновик хранится на Mac. В календарь и задачи ничего не записывается.
            """ + (otherChat ? "\nВозобновить план из другого чата. " + (previous ?? "") : "")
            guard current(), review(message), current() else { return false }
            grant = scope
            return true
        }
        // A previously local-only command needs consent before even the goal
        // is sent. Ordinary cloud messages only need it before reading data.
        if reserved && !approve(false, nil) { return true }
        main.agentChatStatus = "Проверяю цель и доступные инструменты"
        main.agentChatTask = Task {
            defer { main.agentChatStatus = nil; main.agentChatTask = nil }
            do {
                guard current() else { return }
                let loop = try CloudDayPlanner(space: space, adapter: adapter, registry: main.modelProviderRegistry,
                    chat: chat, calendar: read, consent: approve, clock: now, current: current)
                defer { trace = loop.trace }
                if let result = try await loop.run(question) {
                    guard current() else { return }
                    main.chat.localReply(question, result.text)
                } else if current() {
                    if reserved { main.chat.localReply(question, "Не удалось подтвердить цель планирования. Изменения не внесены.") }
                    else {
                        main.agentChatTask = nil
                        ordinary()
                    }
                }
            } catch {
                guard !Task.isCancelled, main.workspace === space, main.chat.conversationID == chat,
                      main.chat.draft == draft, main.chat.provider === adapter, !main.confidential else { return }
                let message = (error as? CloudDayIssue)?.errorDescription ??
                    (error as? AgentServiceReadIssue)?.errorDescription ?? Failure.safe(error).message
                let pending = CloudDayPlanner.pendingCheck(in: space, chat: chat)
                let status = pending ? "Черновик сохранён, проверка не завершена. " : "План не подтверждён. "
                main.chat.localReply(question, status + message)
            }
        }
        return true
    }
}
