import Foundation
import MainCore
import Observation

@MainActor protocol DictationInput: AnyObject {
    var detectsPauses: Bool { get set }
    func recognize(device: String, started: @escaping @MainActor () -> Void) async throws -> String
    func finish()
    func cancel()
}

extension DictationInput {
    var detectsPauses: Bool { get { false } set {} }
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
    case language = "Русская диктовка недоступна на Mac. Проверьте язык диктовки в настройках клавиатуры."
    case recognition = "Не удалось распознать речь на Mac. Повторите запись."
    case silence = "Речь не распознана. Попробуйте ещё раз."
    case timeout = "Время обработки истекло. Попробуйте ещё раз."
    case voice = "Русский голос недоступен. Выберите другой голос в настройках."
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

    private(set) var conversational = false
    @ObservationIgnored var onSend: (@MainActor () -> Void)?
    @ObservationIgnored var onListen: (@MainActor () -> Void)?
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
    @ObservationIgnored private var expectedPrompt: String?
    @ObservationIgnored private var submittedDictation = false

    init(defaults: UserDefaults = .standard, makeInput: @escaping @MainActor () -> any DictationInput = { MacDictation() },
         output: any SpeechOutput = MacSpeech(), limit: Duration = .seconds(45), timeout: Duration = .seconds(10)) {
        self.defaults = defaults
        self.makeInput = makeInput
        self.output = output
        self.limit = limit
        self.timeout = timeout
        let stored = defaults.string(forKey: "voice.engine") ?? ""
        engine = stored == "Piper · Денис" ? .piper : Engine(rawValue: stored) ?? .system
        speaker = PiperRenderer.Speaker(rawValue: defaults.string(forKey: "voice.speaker") ?? "") ?? .denis
        playback = Playback(rawValue: defaults.string(forKey: "voice.playback") ?? "") ?? .dictated
        microphoneEnabled = defaults.object(forKey: "voice.input") as? Bool ?? true
        muted = defaults.bool(forKey: "voice.muted")
        voice = defaults.string(forKey: "voice.identifier") ?? ""
        device = defaults.string(forKey: "voice.device") ?? ""
        let rate = defaults.double(forKey: "voice.speed")
        speed = (0.6...1.4).contains(rate) ? rate : 1
    }

    func begin(in chat: Dialogue, conversationMode: Bool = false) {
        guard microphoneEnabled, !capturing else { return }
        stop()
        chat.stop()
        conversational = conversationMode
        let draft = chat.draft, attachments = chat.attachments
        notice = nil
        phase = .preparing
        let id = generation, conversation = chat.conversationID
        let source = makeInput()
        source.detectsPauses = conversationMode
        input = source
        schedule(timeout: timeout)
        recognition = Task { [weak self, device] in
            do {
                let text = try await source.recognize(device: device) { [weak self] in
                    guard let self, generation == id, phase == .preparing else { return }
                    phase = .recording
                    schedule(timeout: limit)
                }.trimmingCharacters(in: .whitespacesAndNewlines)
                guard text.contains(where: { $0.isLetter || $0.isNumber }) else { throw VoiceError.silence }
                guard let self, generation == id else { return }
                let send = sendAfterFinish || conversational
                endCapture()
                guard chat.conversationID == conversation, chat.draft == draft, chat.attachments == attachments else {
                    stop()
                    notice = "Черновик изменился. Запись отменена."
                    return
                }
                if let last = chat.draft.last, !last.isWhitespace { chat.draft += " " }
                chat.draft += text
                preview = true
                if send { onSend?() }
            } catch {
                guard let self, generation == id else { return }
                stop()
                notice = (error as? VoiceError ?? .recognition).rawValue
            }
        }
    }

    private func schedule(timeout duration: Duration) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard let self, !Task.isCancelled else { return }
            if phase == .recording && !conversational { finish() }
            else { stop(); notice = VoiceError.timeout.rawValue }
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
        stopSpeaking()
        endCapture()
    }

    private func endCapture() {
        sendAfterFinish = false
        generation = UUID()
        timer?.cancel()
        timer = nil
        recognition?.cancel()
        recognition = nil
        input?.cancel()
        input = nil
        phase = .idle
    }

    func stopSpeaking() {
        expectedPrompt = nil
        submittedDictation = false
        if phase == .speaking {
            generation = UUID()
            phase = .idle
            rendering = false
            piper.stop()
            output.stop()
        }
    }

    func clearPreview() {
        preview = false
        notice = nil
    }

    func willSubmit(_ prompt: String) {
        stopSpeaking()
        submittedDictation = preview
        if !muted && (conversational || playback == .always || (playback == .dictated && preview)) { expectedPrompt = prompt }
        clearPreview()
    }

    func cancelReview() {
        if submittedDictation { preview = true }
        submittedDictation = false
        expectedPrompt = nil
    }

    func received(_ item: Exchange) {
        defer { expectedPrompt = nil; submittedDictation = false }
        guard expectedPrompt == item.prompt, item.state == .complete, !item.withheld else {
            if conversational { stop() }
            return
        }
        speak(item.answer)
        if conversational && phase != .speaking { stop() }
    }

    func speak(_ text: String) {
        guard !muted, !capturing, !text.isEmpty else { return }
        stopSpeaking()
        let id = UUID()
        generation = id
        notice = nil
        let spoken = SpokenText.prepare(text)
        guard !spoken.isEmpty else { return }
        phase = .speaking
        if engine == .piper && speaker.installed {
            rendering = true
            piper.start(spoken, speed: speed, speaker: speaker) { [weak self] in
                guard let self, generation == id else { return }
                rendering = false
            } finished: { [weak self] in
                guard let self, generation == id else { return }
                playbackEnded()
            } failed: { [weak self] began in
                guard let self, generation == id else { return }
                rendering = false
                if began || conversational {
                    conversational = false
                    phase = .idle
                    notice = "Озвучивание Piper прервано. Ответ сохранён в чате."
                } else {
                    notice = "Piper недоступен. Использую системный голос."
                    speakSystem(spoken, id: id)
                }
            }
        } else {
            if engine == .piper && conversational {
                stop()
                notice = "Выбранный голос Piper недоступен. Разговор остановлен."
                return
            }
            if engine == .piper { notice = "Piper не установлен. Использую системный голос." }
            speakSystem(spoken, id: id)
        }
    }

    private func playbackEnded() {
        phase = .idle
        if conversational { onListen?() }
    }

    private func speakSystem(_ spoken: String, id: UUID) {
        do {
            try output.speak(spoken, voice: voice, speed: speed) { [weak self] in
                guard let self, generation == id else { return }
                playbackEnded()
            }
        } catch {
            phase = .idle
            notice = VoiceError.voice.rawValue
        }
    }
}
