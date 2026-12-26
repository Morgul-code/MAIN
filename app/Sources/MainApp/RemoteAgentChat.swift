import Foundation
import MainCore
import MainDomain

struct RemoteAgentGoalPreview: Equatable, Sendable {
    let id = UUID()
    let goal: String
    let original: String
    let mode: Mode
    let model: String
    let scope: UUID
    let dialogue: UUID
    let provider: ObjectIdentifier
    let tools: Set<AgentLoopTool>
}

extension Client {
    /// A separately requested remote proposal, never the default route for
    /// personal tool data. The owner sees the exact goal before dispatch.
    func prepareRemoteAgentChat(_ raw: String) {
        guard !locked, let space = workspace, !space.networked, !confidential, !inLab,
              mode == .gemini || mode == .cloud,
              let goal = AgentRemoteChatCommand.goal(raw), chat.provider.capabilities.ready else {
            chat.localReply("Облачный агент", "Нужна подключённая облачная модель и одна обезличенная цель. Запрос не отправлен."); return
        }
        var tools: Set<AgentLoopTool> = [.finish]
        if AgentRemoteChatCommand.matchesCompletion(goal) {
            guard let title = AgentRemoteChatCommand.completionTitle(goal), space.grants.tasks,
                  AgentExistingAction.completeTask(title: title).valid else {
                chat.localReply("Облачный агент", "Нужны разрешение на задачи и одно точное название локальной задачи. Запрос не отправлен."); return
            }
            tools = [.completeTask, .finish]
        } else {
            if space.grants.tasks && goal.range(of: #"(?i)\b(?:создай|добавь|запиши|предложи)\b[^\n]{0,80}\bзадач\w*\b"#, options: .regularExpression) != nil { tools.insert(.createTask) }
            if AgentMissionDraft.explicitlyRequestsProject(goal) { tools.insert(.createProject) }
        }
        guard tools != [.finish] else {
            chat.localReply("Облачный агент", "Укажи создание одной локальной задачи/проекта или завершение задачи с её точным полным названием."); return
        }
        voice.stop(); voice.clearPreview()
        remoteAgentPreview = .init(goal: goal, original: raw, mode: mode, model: chat.provider.capabilities.model,
                                  scope: space.navigationIdentity, dialogue: chat.conversationID,
                                  provider: ObjectIdentifier(chat.provider), tools: tools)
    }

    func cancelRemoteAgentGoal() { remoteAgentPreview = nil }

    func approveRemoteAgentGoal(_ preview: RemoteAgentGoalPreview) {
        guard remoteAgentPreview == preview, let space = workspace, space.navigationIdentity == preview.scope,
              chat.conversationID == preview.dialogue, ObjectIdentifier(chat.provider) == preview.provider,
              mode == preview.mode, chat.provider.capabilities.model == preview.model,
              !confidential, !inLab, !space.networked,
              (!preview.tools.contains(.completeTask) && !preview.tools.contains(.createTask) || space.grants.tasks),
              chat.draft.trimmingCharacters(in: .whitespacesAndNewlines) == preview.original
        else { cancelRemoteAgentGoal(); actionMessage = "Цель или подключение изменились."; return }
        remoteAgentPreview = nil
        let grants = space.grants
        let request: AgentLoopRequest
        let proposal: AgentRemoteProposal
        do {
            request = try .init(scope: preview.scope, goal: preview.goal, route: .remoteProposalOnly,
                                tools: preview.tools, remoteGoalReviewed: true)
            if preview.mode == .gemini { proposal = try gemini.prepareAgentLoop(request) }
            else { proposal = try plan.prepareAgentLoop(request) }
        } catch { chat.localReply(preview.goal, "Облачное предложение недоступно. Запрос не отправлен."); return }
        chat.draft = ""
        localTaskNavigation = nil; conversation = Conversation()
        agentChatStatus = "Облачное предложение · " + preview.model
        agentChatTask = Task { @MainActor in
            var existing: (AgentLoopKey, Workspace.AgentExistingReview)?
            var existingIssue: String?
            defer {
                if let existing { space.cancelAgentExistingAction(existing.1) }
                agentChatReview.resolve(false); agentExistingReview.resolve(nil)
                agentChatStatus = nil; agentChatTask = nil
            }
            let current: @MainActor @Sendable () -> Bool = { [self] in
                workspace === space && space.navigationIdentity == preview.scope &&
                    chat.conversationID == preview.dialogue && ObjectIdentifier(chat.provider) == preview.provider &&
                    mode == preview.mode && chat.provider.capabilities.model == preview.model &&
                    !confidential && !inLab && !space.networked && space.grants == grants
            }
            let env = AgentLoopEnvironment(propose: { [self] _ in
                guard current() else { throw Failure.denied }
                let once: @MainActor @Sendable () -> Bool = { current() }
                if preview.mode == .gemini {
                    return try await gemini.proposeAgentLoop(proposal, valid: current, authorizeDispatch: once)
                }
                return try await plan.proposeAgentLoop(proposal, valid: current, authorizeDispatch: once)
            }, authorize: { [self] step in
                guard current() else { return .cancelled }
                if case .completeTask(let title) = step.action {
                    guard title == AgentRemoteChatCommand.completionTitle(preview.goal) else { return .denied }
                    let action = AgentExistingAction.completeTask(title: title)
                    let snapshot = try space.resolveAgentExistingAction(action, requestID: request.id, ordinal: step.key.ordinal, confidential: false)
                    let choices = snapshot.resolution.candidates
                    guard choices.contains(where: { $0.status == .selectable }) else {
                        existingIssue = choices.compactMap { $0.status.explanation }.first ?? snapshot.resolution.explanation
                        return .unavailable
                    }
                    guard let selection = await agentExistingReview.ask(step, candidates: choices), current(),
                          space.isAgentExistingSnapshotCurrent(snapshot, requestID: request.id, ordinal: step.key.ordinal, confidential: false)
                    else { return .denied }
                    let review = try space.prepareAgentExistingAction(snapshot, selected: selection, requestID: request.id,
                                                                      ordinal: step.key.ordinal, confidential: false)
                    existing = (step.key, review)
                    return .permit(.init(step: step, basis: .ownerReview))
                }
                guard step.action.tool.creates, await agentChatReview.ask(step), current() else { return .denied }
                return .permit(.init(step: step, basis: .ownerReview))
            }, execute: { step, permit in
                guard current(), !Task.isCancelled, permit.basis == .ownerReview, let title = step.action.argument
                else { return .notExecuted }
                if case .completeTask = step.action {
                    guard let prepared = existing, prepared.0 == step.key else { return .notExecuted }
                    defer { space.cancelAgentExistingAction(prepared.1); existing = nil }
                    let result = try space.confirmAgentExistingAction(prepared.1, requestID: request.id,
                                                                       ordinal: step.key.ordinal, confidential: false)
                    guard case .task(let receipt) = result, receipt.delivery == .device, receipt.verb == .editTask,
                          receipt.target == prepared.1.candidate.id, let row = space.record(receipt.target),
                          row.revision == receipt.revision, row.current?.done == true else { return .uncertain }
                    return .committed(.init(key: step.key, tool: .completeTask, target: receipt.target, operation: receipt.operation, title: title))
                }
                guard step.action.tool.creates else { return .notExecuted }
                let project = step.action.tool == .createProject
                let review: Workspace.AgentBatchReview
                do { review = try space.prepareAgentBatch(project ? [] : [.init(title: title, fromModel: true)], project: nil,
                                                           newProjectTitle: project ? title : nil, confidential: false) }
                catch { return .notExecuted }
                defer { space.cancelAgentBatch(review) }
                guard current(), !Task.isCancelled else { return .notExecuted }
                let result = try space.confirmAgentMission(review, confidential: false)
                if project {
                    guard result.projectCreated, let id = result.projectID,
                          space.projects(confidential: false).contains(where: { $0.id == id && $0.title == title }) else { return .uncertain }
                    return .committed(.init(key: step.key, tool: .createProject, target: id, operation: nil, title: title))
                }
                guard let receipt = result.receipts.first, result.receipts.count == 1, receipt.verb == .createTask, receipt.delivery == .device,
                      space.record(receipt.target)?.current?.text == title else { return .uncertain }
                return .committed(.init(key: step.key, tool: .createTask, target: receipt.target, operation: receipt.operation, title: title))
            }, isCurrent: current)
            let result = await agentLoop.run(request, environment: env)
            guard workspace === space, chat.conversationID == preview.dialogue, !confidential else { return }
            let reply = current() ? result.text + (existingIssue.map { "\nПричина: " + $0 } ?? "") :
                "Поручение остановлено: разрешения изменились. Проверь журнал локальных операций. Подтверждённых записей: \(result.receipts.count)."
            chat.localReply(preview.goal, "Облачный агент · " + preview.model + "\n\n" + reply +
                             "\n\nИстория, память и результаты действий не передавались модели. Внешние сервисы не изменены.")
        }
    }
}
