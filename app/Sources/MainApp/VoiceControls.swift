import SwiftUI
import AVFoundation
import MainCore

struct VoiceControls: View {
    let main: Client
    private var voice: VoiceSession { main.voice }

    var body: some View {
        HStack(spacing: 10) {
            Button { voice.muted.toggle() } label: {
                Image(systemName: voice.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            }
            .buttonStyle(RoundButton())
            .help(voice.muted ? "Включить озвучивание" : "Отключить озвучивание")
            .accessibilityLabel(voice.muted ? "Включить озвучивание" : "Отключить озвучивание")
            Button {
                if voice.conversational { main.interrupt() }
                else if voice.engine != .piper || !voice.speaker.installed || voice.muted || !voice.microphoneEnabled {
                    voice.stop()
                    voice.notice = "Для разговора включите микрофон, звук и установленный голос Piper."
                    main.voiceSettings = true
                } else if main.chat.hasDraft {
                    voice.notice = "Сначала отправьте или уберите черновик и вложения."
                } else if !main.chat.provider.capabilities.ready || main.mode == .demo {
                    voice.notice = "Для разговора подключите модель."
                } else { main.voiceConsent = false; main.listenAgain() }
            } label: {
                Image(systemName: voice.conversational ? "phone.down.fill" : "waveform")
            }
            .buttonStyle(RoundButton(highlighted: voice.conversational))
            .disabled(!voice.conversational && main.locked)
            .help(voice.conversational ? "Завершить разговор (Esc)" : "Начать разговор · текст отправляется выбранной модели (⇧⌘V)")
            .keyboardShortcut("v", modifiers: [.command, .shift])
            .accessibilityLabel(voice.conversational ? "Завершить разговор" : "Начать разговор")
            Button {
                if voice.phase == .speaking { voice.interruptSpeaking() }
                else { main.toggleDictation() }
            } label: {
                Image(systemName: icon)
                    .foregroundStyle(voice.phase == .recording ? Color.red : Theme.accent)
            }
            .buttonStyle(RoundButton())
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(voice.phase != .speaking && !main.canDictate)
            .accessibilityLabel(action)
            .help(action + " (⇧⌘R)")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in deactivate() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            deactivate()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in deactivate() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in deactivate() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in deactivate() }
        .onDisappear { deactivate() }
    }

    private func deactivate() {
        main.voiceConsent = false
        if voice.conversational { main.interrupt() }
        else { voice.stop() }
    }

    private var icon: String {
        if voice.phase == .speaking { return "stop.circle.fill" }
        if !voice.microphoneEnabled { return "mic.slash" }
        return voice.phase == .recording ? "stop.circle.fill" : "mic.fill"
    }

    private var action: String {
        if voice.phase == .speaking { return voice.microphoneEnabled ? "Остановить ответ и записать реплику" : "Остановить ответ" }
        if !voice.microphoneEnabled { return "Микрофон отключён в настройках голоса" }
        if voice.phase == .recording { return "Завершить запись" }
        if main.chat.streaming || main.extraction != nil || voice.phase == .speaking { return "Перебить и записать" }
        return "Записать на этом Mac"
    }
}

struct VoiceStatus: View {
    let main: Client
    private var voice: VoiceSession { main.voice }

    var body: some View {
        HStack(spacing: 8) {
            switch voice.phase {
            case .preparing, .processing:
                ProgressView().controlSize(.small)
                Text(voice.phase == .preparing ? "Включаю микрофон…" : "Распознаю на Mac…")
            case .recording:
                Label(voice.reviewRequired ? "Слушаю · запись в черновик" : (voice.conversational ? "Слушаю · отправлю после паузы" : "Идёт запись · до 45 с"), systemImage: "record.circle.fill").foregroundStyle(Theme.warning)
                if !voice.conversational || voice.reviewRequired { Button("В черновик  ⇧⌘R") { voice.finish() }.buttonStyle(.link) }
            case .speaking:
                if voice.monitoringInterruption {
                    Label("Распознаю слова для перебивания", systemImage: "mic.fill").foregroundStyle(Theme.warning)
                } else if voice.preparingInterruption {
                    Label("Включаю микрофон перебивания…", systemImage: "mic").foregroundStyle(Theme.secondary)
                } else if voice.conversational && !voice.voiceInterruptionEnabled {
                    Text("Перебивание голосом выключено").foregroundStyle(Theme.secondary)
                }
                Label(voice.rendering ? "Синтез речи на Mac…" : "MAIN говорит", systemImage: "waveform")
                Button("Перебить") { voice.interruptSpeaking() }.buttonStyle(.link)
                    .help("Немедленно остановить ответ. При доступном микрофоне — записать реплику в черновик.")
                if let notice = voice.notice { Text(notice).foregroundStyle(Theme.warning) }
            case .idle:
                if main.importing != nil {
                    ProgressView().controlSize(.small)
                    Text("Читаю вложения на Mac…")
                } else if let notice = voice.notice {
                    Text(notice).foregroundStyle(Theme.warning)
                    Button { voice.notice = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Скрыть сообщение")
                } else if voice.preview {
                    Label("Проверьте текст · отправка вручную", systemImage: "pencil")
                    if main.mode.isCloud {
                        Text("· в облако " + main.mode.rawValue).foregroundStyle(Theme.warning)
                    }
                } else if main.extraction != nil || main.chat.streaming {
                    Text(main.searching ? "Ищу в памяти…" : "Готовлю ответ…")
                } else {
                    if main.confidential { Text("Приватный чат · только Mac") }
                    else if voice.conversational { Text(voice.reviewRequired ? "Разговор на паузе · микрофон выключен" : "Разговор · микрофон выключен") }
                }
            }
        }
        .foregroundStyle(voice.phase != .idle || voice.preview || main.confidential ? Theme.accent : Theme.secondary)
    }
}

struct VoiceSettings: View {
    @Bindable var voice: VoiceSession
    @Environment(\.dismiss) private var dismiss
    @State private var instructionsOpen = false
    private let devices = MacDictation.devices
    private let voices = MacSpeech.voices

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ModalHeading(title: "Голос и микрофон", subtitle: "Настройки сохраняются сразу · обработка речи на Mac",
                         icon: "waveform", close: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    inputCard
                    outputCard
                    helpCard
                }.padding(.trailing, 5)
            }
        }
        .onDisappear { voice.stopSpeaking() }
        .padding(22).frame(width: 580, height: 480).background(Theme.background)
        .dismissOnOutsideSheetClick { dismiss() }
    }

    private var inputCard: some View {
        DashboardCard {
            Label("Распознавание речи", systemImage: "mic.fill")
                .font(.headline).foregroundStyle(Theme.accent)
            Toggle(isOn: $voice.microphoneEnabled) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Диктовка и разговор")
                    Text("Микрофон работает только после явного запуска.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
            }.toggleStyle(.switch).tint(Theme.control)
            Picker("Микрофон", selection: $voice.device) {
                Text("Системный").tag("")
                ForEach(devices, id: \.uniqueID) { device in
                    Text(device.localizedName).tag(device.uniqueID)
                }
                if !voice.device.isEmpty && !devices.contains(where: { $0.uniqueID == voice.device }) {
                    Text("Устройство отключено").tag(voice.device)
                }
            }.disabled(!voice.microphoneEnabled)
            Divider()
            Toggle(isOn: $voice.voiceInterruptionEnabled) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Перебивать голосом")
                    Text("Распознанные слова, а не любой звук · эксперимент")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
            }.toggleStyle(.switch).tint(Theme.control)
             .disabled(!voice.microphoneEnabled)
            if voice.voiceInterruptionEnabled && voice.microphoneEnabled {
                Label("Для точного перебивания рекомендуются наушники.", systemImage: "headphones")
                    .font(.caption).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var outputCard: some View {
        DashboardCard {
            HStack {
                Label("Озвучивание", systemImage: "speaker.wave.2.fill")
                    .font(.headline).foregroundStyle(Theme.accent)
                Spacer(minLength: 0)
                Toggle("Без звука", isOn: $voice.muted).toggleStyle(.switch).tint(Theme.control)
            }
            Text("Движок").font(.caption.weight(.medium)).foregroundStyle(Theme.secondary)
            HStack(spacing: 8) {
                ForEach(VoiceSession.Engine.allCases, id: \.self) { engine in
                    Button(engine.rawValue) { if voice.engine != engine { voice.engine = engine } }
                        .buttonStyle(PlanActionStyle(selected: voice.engine == engine))
                        .accessibilityAddTraits(voice.engine == engine ? .isSelected : [])
                }
            }
            if voice.engine == .piper {
                Text("Голос Piper").font(.caption.weight(.medium)).foregroundStyle(Theme.secondary)
                HStack(spacing: 8) {
                    ForEach(PiperRenderer.Speaker.allCases, id: \.self) { speaker in
                        Button {
                            if voice.speaker != speaker { voice.speaker = speaker }
                        } label: {
                            Label(speaker.rawValue, systemImage: speaker.installed ? "waveform" : "arrow.down.circle")
                        }.buttonStyle(PlanActionStyle(selected: voice.speaker == speaker))
                         .accessibilityAddTraits(voice.speaker == speaker ? .isSelected : [])
                         .accessibilityHint(speaker.installed ? "Голос установлен" : "Голос не установлен")
                    }
                }
                if voice.speaker == .ruslan {
                    Text("Руслан · корпус CC BY-NC-SA 4.0 · только некоммерческое использование.")
                        .foregroundStyle(Theme.warning).font(.caption)
                }
                if !voice.speaker.installed {
                    Text("Голос не установлен. Для установки запустите scripts/install_piper.sh" +
                         (voice.speaker == .ruslan ? " --ruslan-noncommercial" : "") +
                         ". Для обычных ответов доступен резервный голос macOS.")
                        .font(.caption).textSelection(.enabled).foregroundStyle(Theme.warning)
                }
            }
            Divider()
            Picker("Автоозвучивание", selection: $voice.playback) {
                ForEach(VoiceSession.Playback.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker(voice.engine == .piper ? "Резервный голос" : "Русский голос", selection: $voice.voice) {
                Text("Авто · лучшее доступное качество").tag("")
                ForEach(voices, id: \.identifier) { item in
                    Text(item.name + quality(item)).tag(item.identifier)
                }
                if !voice.voice.isEmpty && !voices.contains(where: { $0.identifier == voice.voice }) {
                    Text("Голос недоступен").tag(voice.voice)
                }
            }
            HStack(spacing: 12) {
                Slider(value: $voice.speed, in: 0.6...1.4, step: 0.1) { Text("Скорость") }
                Text(voice.speed, format: .percent.precision(.fractionLength(0)))
                    .font(.callout.monospacedDigit()).foregroundStyle(Theme.accent).frame(minWidth: 42, alignment: .trailing)
            }
            HStack {
                Button {
                    if voice.phase == .speaking { voice.stopSpeaking() }
                    else { voice.speak(SpokenText.sample) }
                } label: {
                    Label(voice.phase == .speaking ? "Остановить" : "Прослушать образец",
                          systemImage: voice.phase == .speaking ? "stop.fill" : "play.fill")
                }.buttonStyle(PlanActionStyle(primary: true))
                    .disabled(voice.muted || (voice.engine == .piper && !voice.speaker.installed))
                if voice.rendering { ProgressView().controlSize(.small) }
                if let message = voice.notice { Text(message).font(.caption).foregroundStyle(Theme.warning) }
            }
        }
    }

    private var helpCard: some View {
        DisclosureGroup("Как управлять голосом", isExpanded: $instructionsOpen) {
            VStack(alignment: .leading, spacing: 8) {
                Label("⇧⌘R — начать диктовку; ещё раз — в черновик. Стрелка отправки завершает запись и отправляет текст.", systemImage: "mic")
                Label("Выберите Piper и нажмите волну, чтобы начать разговор. Текст отправляется выбранной модели после паузы; Esc выключает микрофон.", systemImage: "waveform")
                Label("Перебивание ждёт распознанных на Mac слов и исключает совпадение с озвучиваемым ответом. Эхо и точность ещё требуют проверки. После перебивания проверьте черновик и отправьте его; разговор продолжится сам.", systemImage: "ear")
                Label("Скажите «говори чуть быстрее» или «говори помедленнее» для настройки скорости.", systemImage: "speedometer")
            }.font(.caption).foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
        }.disclosureGroupStyle(FullWidthDisclosureStyle(cardColor: Theme.panel))
    }

    private func quality(_ item: AVSpeechSynthesisVoice) -> String {
        switch item.quality {
        case .premium: " · премиум"
        case .enhanced: " · улучшенный"
        default: item.identifier.contains("super-compact") ? " · компактный" : " · стандартный"
        }
    }
}
