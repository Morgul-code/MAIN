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
    let isolatedSession: UUID?
    let tools: Set<AgentLoopTool>
}

extension Client {
    /// The provider receives only the explicitly reviewed literal command.
    /// The local adapter owns target selection and revision-bound approval.
    private func remoteExistingAction(_ goal: String) -> (loop: AgentLoopAction, existing: AgentExistingAction)? {
        guard let intent = AgentRemoteChatCommand.existingIntent(goal) else { return nil }
        switch intent.tool {
        case "complete_task":
            return (.completeTask(title: intent.title), .completeTask(title: intent.title))
        case "set_task_deadline":
            guard let value = intent.value, let deadline = AgentTaskDeadline(literal: value) else { return nil }
            return (.setTaskDeadline(title: intent.title, deadline: deadline), .setTaskDeadline(title: intent.title, deadline: deadline))
        case "set_task_priority":
            guard let value = intent.value, let priority = AgentTaskPriority(literal: value) else { return nil }
            return (.setTaskPriority(title: intent.title, priority: priority), .setTaskPriority(title: intent.title, priority: priority))
        case "rename_task":
            guard let value = intent.value else { return nil }
            return (.renameTask(title: intent.title, newTitle: value), .renameTask(title: intent.title, newTitle: value))
        case "add_project_step":
            guard let value = intent.value else { return nil }
            return (.addProjectStep(projectTitle: intent.title, stepTitle: value), .addProjectStep(projectTitle: intent.title, stepTitle: value))
        case "complete_project_step":
            guard let value = intent.value else { return nil }
            return (.completeProjectStep(projectTitle: intent.title, stepTitle: value), .completeProjectStep(projectTitle: intent.title, stepTitle: value))
        default: return nil
        }
    }

    /// A separately requested remote proposal, never the default route for
    /// personal tool data. The owner sees the exact goal before dispatch.
    func prepareRemoteAgentChat(_ raw: String) {
        guard !locked, let space = workspace, !space.networked, !confidential, !inLab,
              mode.isCloud,
              let goal = AgentRemoteChatCommand.goal(raw), chat.provider.capabilities.ready else {
            chat.localReply("Облачный агент", "Нужна подключённая облачная модель и одна обезличенная цель. Запрос не отправлен."); return
        }
        var tools: Set<AgentLoopTool> = [.finish]
        if AgentRemoteChatCommand.matchesExisting(goal) {
            guard let action = remoteExistingAction(goal), space.grants.tasks, action.existing.valid else {
                chat.localReply("Облачный агент", "Нужны разрешение на задачи и точные названия в кавычках для изменения. Запрос не отправлен."); return
            }
            tools = [action.loop.tool, .finish]
        } else {
            if space.grants.tasks && goal.range(of: #"(?i)\b(?:создай|добавь|запиши|предложи)\b[^\n]{0,80}\bзадач\w*\b"#, options: .regularExpression) != nil { tools.insert(.createTask) }
            if AgentMissionDraft.explicitlyRequestsProject(goal) { tools.insert(.createProject) }
        }
        guard tools != [.finish] else {
            chat.localReply("Облачный агент", "Укажи одно создание/изменение локальной задачи или шаг проекта с точными названиями."); return
        }
        voice.stop(); voice.clearPreview()
        remoteAgentPreview = .init(goal: goal, original: raw, mode: mode, model: chat.provider.capabilities.model,
                                  scope: space.navigationIdentity, dialogue: chat.conversationID,
                                  provider: ObjectIdentifier(chat.provider),
                                  isolatedSession: chat.provider.isolatedSessionID, tools: tools)
    }

    func cancelRemoteAgentGoal() { remoteAgentPreview = nil }

    func approveRemoteAgentGoal(_ preview: RemoteAgentGoalPreview) {
        guard remoteAgentPreview == preview, let space = workspace, space.navigationIdentity == preview.scope,
              chat.conversationID == preview.dialogue, ObjectIdentifier(chat.provider) == preview.provider,
              mode == preview.mode, chat.provider.capabilities.model == preview.model,
              chat.provider.isolatedSessionID == preview.isolatedSession,
              !confidential, !inLab, !space.networked,
              (preview.tools.isSubset(of: [.createProject, .finish]) || space.grants.tasks),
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
            else if preview.mode == .openrouter { proposal = try openRouter.prepareAgentLoop(request) }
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
                    chat.provider.isolatedSessionID == preview.isolatedSession &&
                    !confidential && !inLab && !space.networked && space.grants == grants
            }
            let env = AgentLoopEnvironment(propose: { [self] _ in
                guard current() else { throw Failure.denied }
                let once: @MainActor @Sendable () -> Bool = { current() }
                if preview.mode == .gemini {
                    return try await gemini.proposeAgentLoop(proposal, valid: current, authorizeDispatch: once)
                }
                if preview.mode == .openrouter {
                    return try await openRouter.proposeAgentLoop(proposal, valid: current, authorizeDispatch: once)
                }
                return try await plan.proposeAgentLoop(proposal, valid: current, authorizeDispatch: once)
            }, authorize: { [self] step in
                guard current() else { return .cancelled }
                if !step.action.tool.creates {
                    guard let expected = remoteExistingAction(preview.goal), expected.loop == step.action else { return .denied }
                    let snapshot = try space.resolveAgentExistingAction(expected.existing, requestID: request.id, ordinal: step.key.ordinal, confidential: false)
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
                if !step.action.tool.creates {
                    guard let prepared = existing, prepared.0 == step.key else { return .notExecuted }
                    defer { space.cancelAgentExistingAction(prepared.1); existing = nil }
                    let result = try space.confirmAgentExistingAction(prepared.1, requestID: request.id,
                                                                       ordinal: step.key.ordinal, confidential: false)
                    switch result {
                    case .task(let receipt):
                        guard receipt.delivery == .device, receipt.verb == .editTask, receipt.target == prepared.1.candidate.id,
                              let row = space.record(receipt.target), row.revision == receipt.revision, let draft = row.current
                        else { return .uncertain }
                        switch step.action {
                        case .completeTask: guard draft.done else { return .uncertain }
                        case .renameTask(_, let value): guard draft.text == value else { return .uncertain }
                        case .setTaskPriority(_, let priority): guard draft.priority == AgentExistingAction.domainPriority(priority) else { return .uncertain }
                        case .setTaskDeadline(_, let deadline): guard draft.due == deadline.date else { return .uncertain }
                        default: return .uncertain
                        }
                        return .committed(.init(key: step.key, tool: step.action.tool, target: receipt.target, operation: receipt.operation, title: title))
                    case .projectStep(let projectID, let revision, let stepID, let actual):
                        guard case .addProjectStep(_, let intended) = step.action, intended == actual,
                              projectID == prepared.1.candidate.id,
                              space.projects(confidential: false).contains(where: { $0.id == projectID && $0.revision == revision && $0.steps.contains(where: { $0.id == stepID && $0.title == actual && !$0.done }) })
                        else { return .uncertain }
                        return .committed(.init(key: step.key, tool: .addProjectStep, target: stepID, operation: stepID, title: title))
                    case .projectStepCompleted(let projectID, let revision, let stepID, let actual):
                        guard case .completeProjectStep(_, let intended) = step.action, intended.normalized == actual.normalized,
                              projectID == prepared.1.candidate.id,
                              space.projects(confidential: false).contains(where: { $0.id == projectID && $0.revision == revision && $0.steps.contains(where: { $0.id == stepID && $0.title == actual && $0.done }) })
                        else { return .uncertain }
                        return .committed(.init(key: step.key, tool: .completeProjectStep, target: stepID, operation: stepID, title: title))
                    }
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
