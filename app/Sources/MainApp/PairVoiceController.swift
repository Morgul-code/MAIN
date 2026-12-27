import Foundation
import Observation
import MainCore

/// Voice has a single owner within the workbench, even though its dialogues
/// and providers are independent. This controller never sees Workspace or
/// the primary chat. The reference supplies user audio preferences only.
@MainActor @Observable final class PairVoiceController {
    let referenceVoice: VoiceSession
    let voice: VoiceSession
    private(set) var activeLane: DualChatLane?
    @ObservationIgnored private var activeChat: Dialogue?
    @ObservationIgnored private var activeConversationID: UUID?
    @ObservationIgnored private var originalReply: (@MainActor (Exchange) -> Void)?
    @ObservationIgnored private var voiceRequested = false
    @ObservationIgnored private let foreground: @MainActor () -> Bool
    var notice: String?

    init(referenceVoice: VoiceSession, voice: VoiceSession = VoiceSession(),
         foreground: @escaping @MainActor () -> Bool = { MacDictation.foreground }) {
        self.referenceVoice = referenceVoice
        self.voice = voice
        self.foreground = foreground
        voice.onSend = { [weak self] in self?.sendRecognition() }
        voice.onListen = { [weak self] in self?.listenAgain() }
        voice.onBargeIn = { [weak self] in self?.listenAfterBargeIn() }
    }

    func isActive(_ lane: DualChatLane) -> Bool { activeLane === lane }
    func capturing(in lane: DualChatLane) -> Bool { isActive(lane) && voice.capturing }
    func canUse(_ lane: DualChatLane) -> Bool {
        // Never start the other microphone while a voice turn is still active.
        activeLane == nil || isActive(lane) || (!voice.capturing && !voice.conversational && voice.phase != .speaking && !voiceRequested)
    }

    private var current: DualChatLane? {
        guard let lane = activeLane, let chat = activeChat, lane.dialogue === chat,
              chat.conversationID == activeConversationID else { return nil }
        return lane
    }

    private func adopt(_ lane: DualChatLane) -> Bool {
        guard foreground(), canUse(lane), !lane.busy else { return false }
        stop()
        // The parent also stops normal voice when entering the pair. Do not
        // open a pair mic if the primary voice is still being used.
        referenceVoice.stop()
        voice.waitForRelease(of: referenceVoice)
        voice.microphoneEnabled = referenceVoice.microphoneEnabled
        voice.muted = referenceVoice.muted
        voice.device = referenceVoice.device
        voice.voice = referenceVoice.voice
        voice.engine = referenceVoice.engine
        voice.speaker = referenceVoice.speaker
        voice.speed = referenceVoice.speed
        voice.playback = referenceVoice.playback
        voice.voiceInterruptionEnabled = referenceVoice.voiceInterruptionEnabled
        voice.clearPreview()
        activeLane = lane
        activeChat = lane.dialogue
        activeConversationID = lane.dialogue.conversationID
        originalReply = lane.dialogue.onReply
        lane.dialogue.onReply = { [weak self, weak lane] item in
            guard let self, let lane, current === lane else { return }
            // The lane's existing observer is not discarded or notified of
            // anything from another lane.
            originalReply?(item)
            voiceRequested = false
            guard foreground(), !referenceVoice.muted else { stop(); return }
            voice.received(item)
        }
        notice = nil
        return true
    }

    func toggleDictation(in lane: DualChatLane) {
        if isActive(lane) {
            switch voice.phase {
            case .recording: voice.finish(); return
            case .preparing, .processing: stop(); return
            case .speaking: voice.interruptSpeaking(); return
            case .idle:
                if current === lane, voice.conversational, voice.reviewRequired,
                   foreground(), referenceVoice.microphoneEnabled, !referenceVoice.muted, !lane.busy {
                    voice.begin(in: lane.dialogue, conversationMode: true, reviewBeforeSend: true)
                    return
                }
            }
        }
        guard referenceVoice.microphoneEnabled else { notice = "Микрофон отключён в настройках MAIN."; return }
        guard lane.dialogue.attachments.isEmpty, adopt(lane) else {
            notice = "Завершите текущую голосовую операцию или запрос."; return
        }
        voice.begin(in: lane.dialogue)
    }

    /// Only call from the lane-specific explicit conversation consent UI.
    /// A disconnected cloud lane cannot enter a sending loop.
    func startConversation(in lane: DualChatLane) {
        guard referenceVoice.microphoneEnabled, !referenceVoice.muted, !lane.dialogue.hasDraft,
              lane.dialogue.provider.capabilities.ready, (lane.selected != .openRouter || (lane.openRouterDispatchBound && lane.routerSelectionReady)),
              referenceVoice.engine != .piper || referenceVoice.speaker.installed,
              adopt(lane) else {
            notice = "Разговор недоступен. Проверьте голос, подключение модели и пустой черновик."; return
        }
        voice.begin(in: lane.dialogue, conversationMode: true)
    }

    func finishAndSend(in lane: DualChatLane) {
        guard current === lane, voice.phase == .recording, lane.dialogue.provider.capabilities.ready, (lane.selected != .openRouter || (lane.openRouterDispatchBound && lane.routerSelectionReady)),
              foreground(), referenceVoice.microphoneEnabled else { return }
        voice.finish(send: true)
    }

    /// Explicit Send from the pane. A dictated draft retains the usual
    /// automatic playback preference; typed sends behave as normal lane sends.
    @discardableResult func sendDraft(in lane: DualChatLane) throws -> Task<Void, Never>? {
        guard !capturing(in: lane) else { throw Failure.busy }
        if current === lane && (voice.preview || voice.reviewRequired) { return try submitActive(lane) }
        return try lane.send()
    }

    private func submitActive(_ lane: DualChatLane) throws -> Task<Void, Never>? {
        guard current === lane, foreground(), !lane.busy, lane.canDispatch,
              lane.dialogue.attachments.isEmpty else { throw Failure.denied }
        voice.willSubmit(lane.dialogue.draft.trimmingCharacters(in: .whitespacesAndNewlines))
        // Voice settings are local app operations, never provider prompts.
        if let rate = VoiceRateCommand.rate(lane.dialogue.draft, current: voice.speed) {
            let question = lane.dialogue.draft.trimmingCharacters(in: .whitespacesAndNewlines)
            voice.speed = rate
            referenceVoice.speed = rate
            lane.dialogue.localReply(question, "Скорость речи · " + String(Int((rate * 100).rounded())) + "%.")
            return nil
        }
        voiceRequested = true
        do { return try lane.send() }
        catch { voiceRequested = false; voice.cancelReview(); throw error }
    }

    private func sendRecognition() {
        guard let lane = current, referenceVoice.microphoneEnabled else { stop(); return }
        do { _ = try submitActive(lane) }
        catch {
            if !foreground() || !referenceVoice.microphoneEnabled { stop() }
            else { voice.pauseConversation("Реплика осталась в черновике. " + Failure.safe(error).message) }
        }
    }

    private func listenAgain() {
        guard let lane = current, foreground(), referenceVoice.microphoneEnabled, !referenceVoice.muted,
              !lane.busy, !lane.dialogue.hasDraft, lane.dialogue.provider.capabilities.ready, (lane.selected != .openRouter || (lane.openRouterDispatchBound && lane.routerSelectionReady)) else {
            if current == nil || !foreground() || !referenceVoice.microphoneEnabled || referenceVoice.muted { stop() }
            else { voice.pauseConversation("Разговор на паузе. Проверьте модель и черновик.") }
            return
        }
        voice.begin(in: lane.dialogue, conversationMode: true)
    }

    private func listenAfterBargeIn() {
        guard let lane = current, foreground(), referenceVoice.microphoneEnabled, !referenceVoice.muted,
              !lane.busy, !lane.dialogue.hasDraft else {
            if current == nil || !foreground() || !referenceVoice.microphoneEnabled || referenceVoice.muted { stop() }
            else { voice.pauseConversation("Разговор на паузе. Проверьте модель и черновик.") }
            return
        }
        // Audio onset is not proven speech identification. Always put the
        // interrupted utterance into a review draft, even in a voice loop.
        voice.begin(in: lane.dialogue, conversationMode: voice.conversational, reviewBeforeSend: true)
    }

    func read(_ item: Exchange, in lane: DualChatLane) {
        guard item.state == .complete, !item.withheld, !item.answer.isEmpty,
              lane.dialogue.exchanges.contains(where: { $0.id == item.id && $0 == item }),
              !referenceVoice.muted, adopt(lane) else {
            notice = "Озвучивание недоступно. Проверьте выбранный ответ и звук."; return
        }
        voice.speak(item.answer)
    }

    func providerUnavailable(in lane: DualChatLane) {
        guard current === lane else { return }
        if voice.conversational { voice.pauseConversation("Модель недоступна. Микрофон выключен; после подключения отправьте черновик.") }
        else { stop() }
    }

    func stop(lane: DualChatLane) { if isActive(lane) { stop() } }

    func stop() {
        voice.stop()
        referenceVoice.waitForRelease(of: voice)
        if voiceRequested { activeChat?.stop() }
        voiceRequested = false
        if let activeChat { activeChat.onReply = originalReply }
        activeChat = nil
        activeConversationID = nil
        originalReply = nil
        activeLane = nil
        voice.clearPreview()
        notice = nil
    }
}
