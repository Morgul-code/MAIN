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
        if space.grants.tasks && goal.range(of: #"(?i)\b(?:создай|добавь|запиши|предложи)\b[^\n]{0,80}\bзадач\w*\b"#, options: .regularExpression) != nil { tools.insert(.createTask) }
        if AgentMissionDraft.explicitlyRequestsProject(goal) { tools.insert(.createProject) }
        guard tools != [.finish] else {
            chat.localReply("Облачный агент", "Облачная модель пока может предложить одну локальную задачу или проект. Укажи это в цели."); return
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
              !confidential, !inLab, !space.networked, chat.draft.trimmingCharacters(in: .whitespacesAndNewlines) == preview.original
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
            defer { agentChatReview.resolve(false); agentChatStatus = nil; agentChatTask = nil }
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
                guard current(), step.action.tool.creates, await agentChatReview.ask(step), current() else { return .denied }
                return .permit(.init(step: step, basis: .ownerReview))
            }, execute: { step, permit in
                guard current(), !Task.isCancelled, permit.basis == .ownerReview, let title = step.action.argument,
                      step.action.tool.creates else { return .notExecuted }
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
            chat.localReply(preview.goal, "Облачный агент · " + preview.model + "\n\n" + result.text +
                             "\n\nИстория, память и результаты действий не передавались модели. Внешние сервисы не изменены.")
        }
    }
}
