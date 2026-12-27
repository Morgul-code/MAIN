import Foundation
import MainDomain
@testable import MainCore
import Testing
@testable import MainApp

@MainActor private final class Input: DictationInput {
    var detectsPauses = false
    var text = "Как начать?"
    var failure: VoiceError?
    var device: String?
    var finishCount = 0
    var cancelled = false
    var completeOnFinish = true
    private var result: CheckedContinuation<String, Error>?

    func recognize(device: String, started: @escaping @MainActor () -> Void) async throws -> String {
        self.device = device
        if let failure { throw failure }
        return try await withCheckedThrowingContinuation {
            result = $0
            started()
        }
    }

    func finish() {
        finishCount += 1
        if completeOnFinish { deliver() }
    }

    // Deliberately allow an obsolete result to arrive after cancellation.
    func cancel() { cancelled = true }
    func deliver() { result?.resume(returning: text); result = nil }
}

@MainActor private final class Output: SpeechOutput {
    var words: [String] = []
    var choice: String?
    var rate: Double?
    var stops = 0
    var completions: [@MainActor () -> Void] = []
    var unavailable = false

    func speak(_ text: String, voice: String, speed: Double, finished: @escaping @MainActor () -> Void) throws {
        if unavailable { throw VoiceError.voice }
        words.append(text)
        choice = voice
        rate = speed
        completions.append(finished)
    }

    func stop() { stops += 1 }
}

@MainActor private final class LocalSpeechTestProvider: AIProvider {
    let capabilities = Capabilities(mode: .local, model: "synthetic local", problem: nil)
    private(set) var requests = 0
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
        requests += 1
        emit("Понял твоё предпочтение.")
    }
}

private actor OfflineVoiceTestServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor struct VoiceTests {
    private let output = Output()
    private let input = Input()
    private let suite = "voice.synthetic." + UUID().uuidString

    private func client(limit: Duration = .seconds(45), timeout: Duration = .seconds(10),
                        next: Input? = nil) -> Client {
        var queue = [input] + [next].compactMap { $0 }
        let voice = VoiceSession(defaults: UserDefaults(suiteName: suite)!, makeInput: { queue.removeFirst() },
                                 output: output, limit: limit, timeout: timeout)
        let client = Client(voice: voice)
        client.chat.reset(to: MockProvider(delay: .zero))
        return client
    }

    private func wait(for condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }

    private func dictate(_ client: Client) async throws {
        client.toggleDictation()
        #expect(!client.canSubmit)
        try await wait { client.voice.phase == .recording }
        client.toggleDictation()
        #expect(client.voice.phase == .processing)
        try await wait { client.voice.phase == .idle }
    }

    @Test func previewEditsOrdinarySendAndPlayback() async throws {
        let main = client()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        #expect(input.device == nil && output.words.isEmpty)
        main.voice.voice = "test-voice"
        main.voice.device = "test-mic"
        main.voice.speed = 0.8
        main.chat.draft = "Привет!"
        try await dictate(main)
        #expect(input.device == "test-mic" && input.finishCount == 1)
        #expect(main.chat.draft == "Привет! Как начать?")
        #expect(main.voice.preview && main.chat.exchanges.isEmpty && output.words.isEmpty)
        main.chat.draft = "Я устал"
        main.submit()
        #expect(main.chat.streaming && output.words.isEmpty)
        try await wait { !main.chat.streaming }
        let answer = try #require(main.chat.exchanges.last)
        #expect(answer.prompt == "Я устал" && answer.answer.contains("пауза"))
        #expect(output.words == [answer.answer] && output.choice == "test-voice" && output.rate == 0.8)
        #expect(main.voice.phase == .speaking)
        main.interrupt()
        #expect(output.stops == 1 && main.voice.phase == .idle)
        main.chat.draft = "Как начать?"
        main.submit()
        try await wait { !main.chat.streaming }
        #expect(output.words.count == 1)
    }

    @Test func interruptStreamAndIgnoreLateResults() async throws {
        let next = Input()
        next.text = "Новая реплика"
        let main = client(next: next)
        main.chat.reset(to: MockProvider(delay: .milliseconds(20)))
        try await dictate(main)
        main.submit()
        try await wait { main.chat.exchanges.first?.firstDeltaMS != nil }
        main.toggleDictation()
        #expect(main.chat.exchanges.first?.state == .failed(.cancelled))
        try await wait { main.voice.phase == .recording }
        main.toggleDictation()
        try await wait { main.voice.preview }
        #expect(main.chat.draft == next.text && output.words.isEmpty)
        #expect(main.chat.exchanges.count == 1)
    }

    @Test func interruptAudioThenCancelCaptureAndRestart() async throws {
        let next = Input()
        next.text = "Вторая запись"
        let main = client(next: next)
        main.foreground = { true } // injected, no AppKit or physical microphone
        main.voice.speak("Первая фраза")
        main.toggleDictation()
        try await wait { main.voice.phase == .recording }
        #expect(output.stops == 1)
        main.interrupt()
        #expect(input.cancelled && main.voice.phase == .idle)
        main.toggleDictation()
        try await wait { main.voice.phase == .recording }
        input.deliver()
        output.completions.first?()
        await Task.yield()
        #expect(main.voice.phase == .recording && main.chat.draft.isEmpty)
        main.toggleDictation()
        try await wait { main.voice.preview }
        #expect(main.chat.draft == next.text)
    }

    @Test func manualInterruptionInBackgroundStopsWithoutOpeningInput() async throws {
        let main = client()
        main.foreground = { false }
        main.voice.speak("Первая фраза")
        main.toggleDictation()
        await Task.yield()
        #expect(output.stops == 1 && main.voice.phase == .idle)
        #expect(input.device == nil && !main.voice.conversational)
    }

    @Test func cancelPendingWorkAndRespectGuards() async throws {
        let main = client()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        main.voice.microphoneEnabled = false
        main.toggleDictation()
        #expect(main.voice.phase == .idle)
        main.voice.microphoneEnabled = true
        main.settings = true
        main.toggleDictation()
        #expect(main.voice.phase == .idle)
        main.settings = false
        main.busy = true
        main.extraction = Task { try? await Task.sleep(for: .seconds(10)) }
        main.toggleDictation()
        #expect(main.extraction?.isCancelled == true)
        try await wait { main.voice.phase == .recording }
        main.voice.microphoneEnabled = false
        input.deliver()
        await Task.yield()
        #expect(input.cancelled && main.chat.draft.isEmpty && main.voice.phase == .idle)
        #expect(!client().voice.microphoneEnabled)
    }

    @Test(arguments: [VoiceError.permission, .input, .language, .languageAssets, .languageFormat, .recognition, .retry])
    func deniedOrUnavailable(_ error: VoiceError) async throws {
        input.failure = error
        let main = client()
        main.chat.draft = "Черновик"
        main.toggleDictation()
        try await wait { main.voice.phase == .idle }
        #expect(main.voice.notice == error.rawValue && main.chat.draft == "Черновик")
        #expect(main.chat.exchanges.isEmpty && output.words.isEmpty)
    }

    @Test func localRussianResourcesDistinguishUnsupportedAndMissingAssets() throws {
        let russian = Locale(identifier: "ru-RU")
        let english = Locale(identifier: "en-US")
        #expect(throws: VoiceError.language) {
            _ = try RussianDictation.checkedLocale(supported: nil, installed: [english])
        }
        #expect(throws: VoiceError.languageAssets) {
            _ = try RussianDictation.checkedLocale(supported: russian, installed: [english])
        }
        #expect(try RussianDictation.checkedLocale(supported: russian, installed: [english, russian]) == russian)
        #expect(VoiceError.permission.interruptionUnavailableNotice == nil)
        #expect(VoiceError.input.interruptionUnavailableNotice == nil)
    }

    @Test func timeLimitSilenceAndProcessingTimeout() async throws {
        let next = Input()
        next.completeOnFinish = false
        input.text = "  "
        let main = client(limit: .milliseconds(20), timeout: .milliseconds(150), next: next)
        main.toggleDictation()
        try await wait { main.voice.phase == .idle }
        #expect(input.finishCount == 1 && main.voice.notice == VoiceError.silence.rawValue)
        main.toggleDictation()
        try await wait { main.voice.phase == .idle }
        next.deliver()
        await Task.yield()
        #expect(next.cancelled && main.voice.notice == VoiceError.timeout.rawValue)
        #expect(main.chat.draft.isEmpty && !main.voice.preview)
    }

    @Test func muteAndSpeechFailure() async throws {
        let main = client()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        main.voice.speak("Проверка")
        main.voice.muted = true
        main.voice.speak("Пропустить")
        #expect(main.voice.phase == .idle && output.stops == 1 && output.words == ["Проверка"])
        #expect(client().voice.muted)
        main.voice.muted = false
        output.unavailable = true
        main.voice.speak("Ещё раз")
        #expect(main.voice.notice == VoiceError.voice.rawValue && main.voice.phase == .idle)
    }

    @Test func editedGeminiPreviewStaysLocalUntilApproval() async throws {
        let main = client()
        try main.gemini.configure(key: "fixture-" + UUID().uuidString)
        main.gemini.allowFree(true)
        main.chat.reset(to: main.gemini)
        try await dictate(main)
        #expect(main.geminiApproval == nil && main.chat.exchanges.isEmpty)
        main.chat.draft = "Как начать рисовать?"
        main.previewGeminiDraft()
        let preview = try #require(main.geminiApproval)
        #expect(preview.prompt.contains(main.chat.draft))
        #expect(!main.canDictate)
        main.cancelGeminiApproval()
        #expect(main.voice.preview && main.chat.exchanges.isEmpty && output.words.isEmpty)
    }

    @Test func deactivationSuppressesPendingSpeechAndLateDictation() async throws {
        let next = Input()
        let main = client(next: next)
        try await dictate(main)
        main.submit()
        main.voice.stop()
        try await wait { !main.chat.streaming }
        #expect(main.chat.exchanges.last?.state == .complete && output.words.isEmpty)
        main.chat.draft = "Сохранить текст"
        main.toggleDictation()
        try await wait { main.voice.phase == .recording }
        main.voice.stop()
        next.deliver()
        await Task.yield()
        #expect(main.chat.draft == "Сохранить текст" && !main.voice.preview)
    }

    @Test func failedAnswerNeverSpoken() async throws {
        input.text = "/ошибка"
        let main = client()
        try await dictate(main)
        main.submit()
        try await wait { !main.chat.streaming }
        #expect(main.chat.exchanges.last?.state == .failed(.offline))
        #expect(output.words.isEmpty)
    }

    @Test func dictatedOrdinaryReplyStillArchivesAndCapturesDeviceOnlyMemory() async throws {
        input.text = "Я предпочитаю короткие встречи утром"
        let main = client()
        let provider = LocalSpeechTestProvider()
        main.chat.reset(to: provider)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-voice-integration-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: OfflineVoiceTestServer())
        main.workspace = space
        try space.setAutoArchiveChat(true)
        try space.setAutoRememberOrdinary(true)
        try await dictate(main)
        #expect(main.chat.draft == input.text && provider.requests == 0 && space.records.isEmpty)
        main.submit()
        try await wait {
            !main.locked && space.records.count == 1 && space.history(for: main.chat, confidential: false).count == 1
        }
        let row = try #require(space.records.first)
        #expect(row.current?.text == input.text && row.current?.sensitivity == .device &&
                row.history.first?.origin == .automaticMemory)
        #expect(space.queue.isEmpty && space.approval == nil && provider.requests == 1)
        #expect(space.history(for: main.chat, confidential: false).first?.messages.first?.question == input.text)
        #expect(output.words == ["Понял твоё предпочтение."])
        main.interrupt()
    }

    @Test func spokenNumbersAndMixedLanguageLeaveDraftAlone() {
        let phrase = SpokenText.prepare(SpokenText.sample)
        #expect(phrase.contains("Мэйн") && phrase.contains("десять часов"))
        #expect(phrase.contains("пятнадцать минут") && phrase.contains("Джемини?"))
        let mixed = SpokenText.prepare("API · GitHub · 21 мин · 2 ч · 15% · 11:05")
        #expect(mixed.contains("эй пи ай") && mixed.contains("Гитхаб"))
        #expect(mixed.contains("двадцать одна минута") && mixed.contains("два часа"))
        #expect(mixed.contains("пятнадцать процентов") && mixed.contains("одиннадцать ноль пять"))
    }

    @Test func stopRestoresAttachmentsUnlessAlreadyTyping() throws {
        let main = client()
        let provider = LocalSpeechTestProvider()
        main.chat.reset(to: provider)
        let doc = try MainCore.Attachment.decode(Data("Тестовый пример".utf8), name: "test.md")
        main.chat.draft = "Сравни материалы"
        main.chat.attachments = [doc]
        main.submit()
        #expect(main.chat.streaming)
        main.interrupt()
        #expect(main.chat.draft == "Сравни материалы" && main.chat.attachments == [doc])
        main.submit()
        main.chat.draft = "Новый текст"
        main.interrupt()
        #expect(main.chat.draft == "Новый текст" && main.chat.attachments.isEmpty)
        #expect(main.chat.exchanges.last?.attachments == [doc] && provider.requests == 0)
    }

    @Test func manualOrAutomaticPlayback() async throws {
        let main = client()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        main.voice.playback = .manual
        try await dictate(main)
        main.submit()
        try await wait { !main.chat.streaming }
        #expect(output.words.isEmpty)
        main.voice.playback = .always
        main.chat.draft = "Как начать?"
        main.submit()
        try await wait { !main.chat.streaming }
        #expect(output.words.count == 1 && main.voice.phase == .speaking)
        main.interrupt()
        #expect(output.stops == 1 && client().voice.playback == .always)
    }

    @Test func rejectOverflowAndCancelImportWithoutReplacingDraft() async throws {
        let main = client()
        main.chat.draft = "Текст"
        main.importFiles(count: 5) { _ in Issue.record("Unexpected read"); throw Failure.input }
        #expect(main.importing == nil && main.actionMessage == AttachmentIssue.limit.rawValue)
        main.importFiles(count: 1) { _ in
            try await Task.sleep(for: .seconds(3))
            return .image(Data())
        }
        let pending = main.importing
        #expect(main.locked && !main.canSubmit)
        main.interrupt()
        await pending?.value
        #expect(main.chat.attachments.isEmpty && main.chat.draft == "Текст" && !main.locked)
    }


    @Test func sendWhileRecordingFinishesExactlyOnce() async throws {
        let main = client()
        main.foreground = { true }
        main.chat.draft = "Привет!"
        main.toggleDictation()
        try await wait { main.voice.phase == .recording }
        main.sendOrFinish()
        main.sendOrFinish()
        try await wait { main.voice.phase == .speaking }
        #expect(input.finishCount == 1 && !input.detectsPauses)
        #expect(main.chat.exchanges.map(\.prompt) == ["Привет! Как начать?"])
        output.completions.first?()
        #expect(!main.voice.conversational && main.voice.phase == .idle)
    }

    @Test(arguments: ["", "  \n", "...", "поздний результат"])
    func silenceOrCancelledSendKeepsDraft(text: String) async throws {
        let main = client()
        main.foreground = { true }
        input.text = text
        input.completeOnFinish = false
        main.chat.draft = "Не отправлять"
        main.toggleDictation()
        try await wait { main.voice.phase == .recording }
        main.sendOrFinish()
        if text.hasPrefix("поздний") { main.interrupt() }
        input.deliver()
        try await wait { main.voice.phase == .idle }
        await Task.yield()
        #expect(main.chat.draft == "Не отправлять" && main.chat.exchanges.isEmpty && output.words.isEmpty)
    }

    @Test func turnTakingPausesWithoutEndingOnSilence() async throws {
        let second = Input()
        second.text = " "
        let main = client(next: second)
        let provider = LocalSpeechTestProvider()
        main.chat.reset(to: provider)
        main.foreground = { true }
        main.voice.playback = .manual
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        main.listenAgain()
        try await wait { main.voice.phase == .recording }
        #expect(input.detectsPauses)
        input.deliver()
        try await wait { main.voice.phase == .speaking }
        #expect(input.cancelled && second.device == nil && provider.requests == 1)
        output.completions.first?()
        try await wait { main.voice.phase == .recording }
        second.deliver()
        try await wait { main.voice.phase == .idle && main.voice.reviewRequired }
        #expect(second.cancelled && provider.requests == 1 && main.voice.conversational)
        #expect(main.voice.notice?.contains(VoiceError.silence.rawValue) == true)
        main.interrupt()
    }

    @Test(arguments: [true, false])
    func interruptionAndBackgroundNeverReopenFromLatePlayback(interrupt: Bool) async throws {
        let second = Input()
        let main = client(next: second)
        main.chat.reset(to: LocalSpeechTestProvider())
        main.foreground = { true }
        main.listenAgain()
        try await wait { main.voice.phase == .recording }
        input.deliver()
        try await wait { main.voice.phase == .speaking }
        if interrupt {
            main.toggleDictation()
            try await wait { main.voice.phase == .recording }
            #expect(output.stops == 1)
            main.interrupt()
            second.deliver()
        } else { main.foreground = { false } }
        output.completions.first?()
        await Task.yield()
        #expect(!main.voice.conversational && main.voice.phase == .idle)
        #expect(main.chat.exchanges.count == 1)
        if !interrupt { #expect(second.device == nil) }
    }

    @Test func pauseDetectionAndJournalGrouping() {
        var detector = PhraseEnd()
        let start = detector.process(rms: 0.02, seconds: 0.25)
        let short = detector.process(rms: 0.001, seconds: 0.7)
        let long = detector.process(rms: 0.001, seconds: 0.5)
        #expect(!start && !short && long)
        let operation = Mutation(.remember, data: Draft("Синтетика"), origin: .editor)
        let log = [Audit(operation, .pending), Audit(operation, .committed)]
        let rows = JournalGroup.rows(log, queue: [])
        #expect(rows.count == 1 && rows.first?.events.count == 2 && rows.first?.outcome == .committed)
        #expect(JournalGroup.rows(log, queue: [operation.id]).first?.outcome == .pending)
        #expect(JournalGroup.rows(log + [Audit(operation, .denied)], queue: []).first?.outcome == nil)
    }

    @Test func archiveIsLocalAndSwitchRequiresValidTarget() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let main = client()
        let provider = LocalSpeechTestProvider()
        main.chat.reset(to: provider)
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: OfflineVoiceTestServer())
        main.workspace = space
        main.chat.draft = "Сколько планет?"
        await main.chat.send()?.value
        main.chat.localReply("Секрет", "Личные сведения")
        try space.setAutoArchiveChat(true)
        try space.autoArchive(main.chat, confidential: false)
        let id = main.chat.conversationID
        try space.renameDialogue(id, name: "Астрономия", chat: main.chat, confidential: false)
        #expect(main.archive.first?.matches("астро") == true && main.archive.first?.matches("Секрет") == false)
        main.switchChat()
        main.chat.draft = "Черновик"
        main.switchChat(to: UUID())
        #expect(main.chat.draft == "Черновик")
        main.switchChat(to: id)
        #expect(main.chat.exchanges.count == 1 && provider.requests == 1)
        main.confidential = true
        #expect(main.archive.isEmpty)
    }
}
