import Foundation
import MainCore
import Observation

@MainActor protocol DictationInput: AnyObject {
    var detectsPauses: Bool { get set }
    func recognize(device: String, started: @escaping @MainActor () -> Void) async throws -> String
    func finish()
    func cancel()
    /// Wait for the capture device to be released, not for speech recognition
    /// result delivery. Late results remain generation-guarded separately.
    func drain() async
}

extension DictationInput {
    var detectsPauses: Bool { get { false } set {} }
    func drain() async {}
}

@MainActor protocol SpeechOutput: AnyObject {
    func speak(_ text: String, voice: String, speed: Double, finished: @escaping @MainActor () -> Void) throws
    func stop()
}

enum VoiceError: String, Error {
    case bundle = "Для диктовки запустите собранное приложение MAIN.app."
    case permission = "Разрешите MAIN доступ к микрофону в настройках конфиденциальности macOS."
    case retry = "Доступ разрешён. Нажмите микрофон ещё раз для записи."
    case input = "Микрофон недоступен. Проверьте устройство в настройках голоса."
    case language = "Локальное распознавание русского языка не поддерживается системой. Используйте текстовый ввод."
    case languageAssets = "Русский язык распознавания поддерживается, но локальная модель не установлена. Проверьте языковые ресурсы macOS; MAIN сам ничего не скачивает."
    case languageFormat = "Не найден совместимый формат для локальной русской диктовки. Возможно, системе нужны дополнительные языковые ресурсы. Используйте текстовый ввод."
    case recognition = "Не удалось распознать речь на Mac. Повторите запись."
    case silence = "Речь не распознана. Попробуйте ещё раз."
    case timeout = "Время обработки истекло. Попробуйте ещё раз."
    case voice = "Русский голос недоступен. Выберите другой голос в настройках."
    case speechDetection = "Детектор речи недоступен. Используйте кнопку «Перебить»."

    var isRecognitionResourceIssue: Bool {
        self == .language || self == .languageAssets || self == .languageFormat
    }

    var interruptionUnavailableNotice: String? {
        if self == .speechDetection { return rawValue }
        guard isRecognitionResourceIssue else { return nil }
        return rawValue + " Автоперебивание выключено; используйте кнопку «Перебить»."
    }
}

@MainActor @Observable final class VoiceSession {
    enum Engine: String, CaseIterable {
        case system = "macOS", piper = "Piper"
    }
    enum Playback: String, CaseIterable {
        case dictated = "После диктовки", always = "Все ответы", manual = "Вручную"
    }
    var speaker: PiperRenderer.Speaker { didSet {
        stopSpeaking()
        notice = nil
        defaults.set(speaker.rawValue, forKey: "voice.speaker")
    } }
    var engine: Engine { didSet {
        stopSpeaking()
        notice = nil
        defaults.set(engine.rawValue, forKey: "voice.engine")
    } }
    var playback: Playback { didSet { defaults.set(playback.rawValue, forKey: "voice.playback") } }
    private(set) var rendering = false
    private let piper = PiperSpeech()
    enum Phase { case idle, preparing, recording, processing, speaking }
    private(set) var phase = Phase.idle
    private(set) var preview = false
    var notice: String?
    var capturing: Bool { phase == .preparing || phase == .recording || phase == .processing }
    var microphoneEnabled: Bool { didSet {
        defaults.set(microphoneEnabled, forKey: "voice.input")
        if !microphoneEnabled && (capturing || conversational) { stop() }
    } }
    var muted: Bool { didSet {
        defaults.set(muted, forKey: "voice.muted")
        if muted { if conversational { stop() } else { stopSpeaking() } }
    } }
    var device: String { didSet { defaults.set(device, forKey: "voice.device") } }
    var voice: String { didSet { defaults.set(voice, forKey: "voice.identifier") } }
    var speed: Double { didSet { defaults.set(speed, forKey: "voice.speed") } }
    // Separate opt-in because it opens the microphone while audio plays.
    var voiceInterruptionEnabled: Bool { didSet {
        defaults.set(voiceInterruptionEnabled, forKey: "voice.interruption")
        if !voiceInterruptionEnabled { stopInterruption() }
        else if phase == .speaking && !rendering { startInterruption(id: generation) }
    } }
    private(set) var monitoringInterruption = false
    private(set) var preparingInterruption = false

    private(set) var conversational = false
    // Per-turn review does not revoke the explicitly started conversation.
    // While true no automatic send or listening loop can consume this draft.
    private(set) var reviewRequired = false
    @ObservationIgnored var onSend: (@MainActor () -> Void)?
    @ObservationIgnored var onListen: (@MainActor () -> Void)?
    @ObservationIgnored var onBargeIn: (@MainActor () -> Void)?
    @ObservationIgnored private var meter: (any InterruptionInput)?
    @ObservationIgnored private var playbackText = ""
    @ObservationIgnored private var interruptionPrefix: String?
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var meterDrain: Task<Void, Never>?
    @ObservationIgnored private var inputDrain: Task<Void, Never>?
    private let makeMeter: @MainActor () -> any InterruptionInput
    @ObservationIgnored private var sendAfterFinish = false
    private let defaults: UserDefaults
    private let makeInput: @MainActor () -> any DictationInput
    private let output: any SpeechOutput
    private let limit: Duration
    private let timeout: Duration
    @ObservationIgnored private var input: (any DictationInput)?
    @ObservationIgnored private var recognition: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    var stateToken: UUID { generation }
    @ObservationIgnored private var expectedPrompt: String?
    @ObservationIgnored private var submittedDictation = false
    @ObservationIgnored private var submittedReview = false

    init(defaults: UserDefaults = .standard, makeInput: @escaping @MainActor () -> any DictationInput = { MacDictation() },
         output: any SpeechOutput = MacSpeech(), limit: Duration = .seconds(45), timeout: Duration = .seconds(10),
         makeMeter: @escaping @MainActor () -> any InterruptionInput = { BargeInCapture() }) {
        self.defaults = defaults
        self.makeInput = makeInput
        self.makeMeter = makeMeter
        self.output = output
        self.limit = limit
        self.timeout = timeout
        let stored = defaults.string(forKey: "voice.engine") ?? ""
        engine = stored == "Piper · Денис" ? .piper : Engine(rawValue: stored) ?? .system
        speaker = PiperRenderer.Speaker(rawValue: defaults.string(forKey: "voice.speaker") ?? "") ?? .denis
        playback = Playback(rawValue: defaults.string(forKey: "voice.playback") ?? "") ?? .dictated
        microphoneEnabled = defaults.object(forKey: "voice.input") as? Bool ?? true
        muted = defaults.bool(forKey: "voice.muted")
        voiceInterruptionEnabled = defaults.bool(forKey: "voice.interruption")
        voice = defaults.string(forKey: "voice.identifier") ?? ""
        device = defaults.string(forKey: "voice.device") ?? ""
        let rate = defaults.double(forKey: "voice.speed")
        speed = (0.6...1.4).contains(rate) ? rate : 1
    }

    func begin(in chat: Dialogue, conversationMode: Bool = false, reviewBeforeSend: Bool = false) {
        guard chat.reviewedContextDraft == nil, microphoneEnabled, !capturing else { return }
        let prefix = reviewBeforeSend ? interruptionPrefix : nil
        stop()
        chat.stop()
        conversational = conversationMode
        reviewRequired = reviewBeforeSend
        // The local progressive transcript can include the first words spoken
        // before playback ceased. Preserve them in the review draft only.
        if let prefix, chat.draft.isEmpty, chat.attachments.isEmpty {
            chat.draft = prefix
            preview = true
        }
        let draft = chat.draft, attachments = chat.attachments
        notice = nil
        phase = .preparing
        let id = generation, conversation = chat.conversationID
        let source = makeInput()
        source.detectsPauses = conversationMode || reviewBeforeSend
        input = source
        schedule(timeout: timeout)
        let drain = meterDrain, previousInput = inputDrain
        recognition = Task { [weak self, device] in
            do {
                await drain?.value
                await previousInput?.value
                try Task.checkCancellation()
                guard self?.generation == id else { return }
                let text = try await source.recognize(device: device) { [weak self] in
                    guard let self, generation == id, phase == .preparing else { return }
                    phase = .recording
                    schedule(timeout: limit)
                }.trimmingCharacters(in: .whitespacesAndNewlines)
                guard text.contains(where: { $0.isLetter || $0.isNumber }) else { throw VoiceError.silence }
                guard let self, generation == id else { return }
                let send = sendAfterFinish || (conversational && !reviewRequired)
                endCapture()
                guard chat.conversationID == conversation, chat.draft == draft, chat.attachments == attachments else {
                    pauseConversation("Черновик изменился. Запись отменена. Проверьте текст.")
                    return
                }
                if let last = chat.draft.last, !last.isWhitespace { chat.draft += " " }
                chat.draft += text
                preview = true
                if reviewBeforeSend && !send {
                    notice = conversational ? "Проверьте реплику и отправьте. Разговор продолжится автоматически." : "Перебивание: проверьте новую реплику перед отправкой."
                }
                if send { onSend?() }
            } catch {
                guard let self, generation == id else { return }
                if conversational && error as? VoiceError != .permission && error as? VoiceError != .retry && !(error is CancellationError) {
                    // A speech-classification false positive is not a request.
                    // Leave the active conversation paused with the mic off;
                    // another explicit mic gesture can retry this review turn.
                    pauseConversation((error as? VoiceError ?? .recognition).rawValue + " Микрофон выключен; нажмите его для повторной реплики.")
                } else {
                    stop()
                    notice = (error as? VoiceError ?? .recognition).rawValue
                }
            }
        }
    }

    private func schedule(timeout duration: Duration) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard let self, !Task.isCancelled else { return }
            if phase == .recording && (!conversational || reviewRequired) { finish() }
            else { pauseConversation(VoiceError.timeout.rawValue) }
        }
    }

    func finish(send: Bool = false) {
        guard phase == .recording else { return }
        sendAfterFinish = send
        phase = .processing
        input?.finish()
        schedule(timeout: timeout)
    }

    func stop() {
        conversational = false
        reviewRequired = false
        interruptionPrefix = nil
        stopSpeaking()
        endCapture()
    }

    /// Recoverable errors pause the explicitly opened conversation without
    /// recording or silently retrying an external provider request. A manual
    /// send or microphone gesture resumes the same conversation.
    func pauseConversation(_ message: String) {
        stopSpeaking()
        endCapture()
        if conversational { reviewRequired = true }
        notice = message
    }

    private func endCapture() {
        sendAfterFinish = false
        generation = UUID()
        timer?.cancel()
        timer = nil
        recognition?.cancel()
        recognition = nil
        if let source = input {
            source.cancel()
            let previous = inputDrain
            inputDrain = Task { await previous?.value; await source.drain() }
        }
        input = nil
        phase = .idle
    }

    /// Serialize separate logical voice sessions over the one physical mic.
    /// Snapshot the peer's drain tasks rather than awaiting future tasks:
    /// handing the device back cannot produce a circular dependency.
    func waitForRelease(of peer: VoiceSession) {
        guard peer !== self else { return }
        let earlier = inputDrain, peerInput = peer.inputDrain, peerMeter = peer.meterDrain
        guard peerInput != nil || peerMeter != nil else { return }
        inputDrain = Task {
            await earlier?.value
            await peerInput?.value
            await peerMeter?.value
        }
    }

    func stopSpeaking() {
        stopInterruption()
        playbackText = ""
        expectedPrompt = nil
        submittedDictation = false
        submittedReview = false
        if phase == .speaking {
            generation = UUID()
            phase = .idle
            rendering = false
            piper.stop()
            output.stop()
        }
    }

    /// A physical button is an immediate fallback even if the automatic
    /// detector was not enabled, warming up, or unable to detect quiet speech.
    /// Never wait for recognition or device shutdown before stopping audio.
    func interruptSpeaking(recognizedPrefix: String? = nil) {
        guard phase == .speaking else { return }
        let keepConversation = conversational
        stop()
        if microphoneEnabled, !muted, let onBargeIn {
            conversational = keepConversation
            interruptionPrefix = recognizedPrefix
            onBargeIn()
            interruptionPrefix = nil
        }
    }

    func clearPreview() {
        preview = false
        notice = nil
    }

    func willSubmit(_ prompt: String) {
        stopSpeaking()
        generation = UUID()
        submittedDictation = preview
        submittedReview = reviewRequired
        reviewRequired = false
        if !muted && (conversational || playback == .always || (playback == .dictated && preview)) { expectedPrompt = prompt }
        clearPreview()
    }

    func cancelReview() {
        if submittedDictation { preview = true }
        if submittedReview { reviewRequired = true }
        submittedDictation = false
        submittedReview = false
        expectedPrompt = nil
    }

    func received(_ item: Exchange) {
        defer { expectedPrompt = nil; submittedDictation = false; submittedReview = false }
        guard expectedPrompt == item.prompt else { return }
        guard item.state == .complete, !item.withheld else {
            if conversational {
                let wasDictated = submittedDictation
                pauseConversation("Ответ не завершён или скрыт. Проверьте черновик; отправка возобновит разговор.")
                // Dialogue restores failed provider requests to the draft.
                preview = wasDictated || reviewRequired
            }
            return
        }
        speak(item.answer)
    }

    func speak(_ text: String) {
        guard !muted, !capturing else { return }
        guard !text.isEmpty else {
            if conversational { pauseConversation("Ответ пустой. Нажмите микрофон для продолжения.") }
            return
        }
        stopSpeaking()
        let id = UUID()
        generation = id
        notice = nil
        let spoken = SpokenText.prepare(text)
        guard spoken.contains(where: { $0.isLetter || $0.isNumber }) else {
            if conversational { playbackEnded() }
            return
        }
        playbackText = spoken
        phase = .speaking
        if engine == .piper && speaker.installed {
            rendering = true
            piper.start(spoken, speed: speed, speaker: speaker) { [weak self] in
                guard let self, generation == id else { return }
                rendering = false
                startInterruption(id: id)
            } finished: { [weak self] in
                guard let self, generation == id else { return }
                playbackEnded()
            } failed: { [weak self] began in
                guard let self, generation == id else { return }
                rendering = false
                stopInterruption()
                if began || conversational {
                    pauseConversation("Озвучивание Piper прервано. Ответ сохранён в чате. Нажмите микрофон для продолжения.")
                } else {
                    notice = "Piper недоступен. Использую системный голос."
                    speakSystem(spoken, id: id)
                }
            }
        } else {
            if engine == .piper && conversational {
                pauseConversation("Выбранный голос Piper недоступен. Ответ сохранён в чате; выберите голос или продолжите вручную.")
                return
            }
            if engine == .piper { notice = "Piper не установлен. Использую системный голос." }
            speakSystem(spoken, id: id)
        }
    }

    private func playbackEnded() {
        stopInterruption()
        playbackText = ""
        phase = .idle
        if conversational && !reviewRequired { onListen?() }
    }

    private func startInterruption(id: UUID) {
        guard voiceInterruptionEnabled, conversational, microphoneEnabled, !muted,
              phase == .speaking, meter == nil, onBargeIn != nil else { return }
        let source = makeMeter()
        source.setPlaybackText(playbackText)
        meter = source
        preparingInterruption = true
        let previous = meterDrain, previousInput = inputDrain
        meterTask = Task { [weak self, device] in
            do {
                await previous?.value
                await previousInput?.value
                try Task.checkCancellation()
                guard let self, generation == id, phase == .speaking,
                      conversational, voiceInterruptionEnabled, meter === source else { return }
                try await source.start(device: device, triggered: { [weak self] in
                    guard let self, generation == id, phase == .speaking,
                          conversational, voiceInterruptionEnabled, meter === source else { return }
                    interruptSpeaking(recognizedPrefix: source.takeDetectedPhrase())
                }, failed: { [weak self] in
                    guard let self, generation == id, meter === source else { return }
                    if source.failureWasClassifier {
                        stopInterruption()
                        notice = VoiceError.speechDetection.rawValue
                    } else {
                        stop()
                        notice = "Микрофон перебивания отключился. Разговор остановлен."
                    }
                })
                // The device is really running only after start returns.
                guard generation == id, meter === source, phase == .speaking else { return }
                preparingInterruption = false
                monitoringInterruption = true
            } catch {
                guard let self, generation == id, meter === source else { return }
                if let message = (error as? VoiceError)?.interruptionUnavailableNotice {
                    // Classifier unavailable before capture; leave normal audio
                    // running and the explicit manual interrupt button usable.
                    stopInterruption()
                    notice = message
                } else {
                    stop()
                    notice = "Перебивание недоступно: " + (error as? VoiceError ?? .input).rawValue
                }
            }
        }
    }

    private func stopInterruption() {
        meterTask?.cancel()
        meterTask = nil
        monitoringInterruption = false
        preparingInterruption = false
        if let source = meter {
            meter = nil
            source.cancel()
            let previous = meterDrain
            meterDrain = Task {
                await previous?.value
                await source.stop()
            }
        }
    }

    private func speakSystem(_ spoken: String, id: UUID) {
        do {
            try output.speak(spoken, voice: voice, speed: speed) { [weak self] in
                guard let self, generation == id else { return }
                playbackEnded()
            }
            startInterruption(id: id)
        } catch {
            pauseConversation(VoiceError.voice.rawValue)
        }
    }
}
