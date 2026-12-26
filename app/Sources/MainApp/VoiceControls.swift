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
            .buttonStyle(.plain)
            .help(voice.muted ? "Включить озвучивание" : "Отключить озвучивание")
            .accessibilityLabel(voice.muted ? "Включить озвучивание" : "Отключить озвучивание")
            Button { main.toggleDictation() } label: {
                Image(systemName: icon)
                    .foregroundStyle(voice.phase == .recording ? Color.red : Theme.accent)
            }
            .buttonStyle(RoundButton())
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!main.canDictate)
            .accessibilityLabel(action)
            .help(action + " (⇧⌘R)")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in voice.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if voice.phase != .idle { voice.stop() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in voice.stop() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in voice.stop() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in voice.stop() }
        .onDisappear { voice.stop() }
    }

    private var icon: String {
        if !voice.microphoneEnabled { return "mic.slash" }
        return voice.phase == .recording ? "stop.circle.fill" : "mic.fill"
    }

    private var action: String {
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
                Label("Идёт запись · до 45 с", systemImage: "record.circle.fill").foregroundStyle(.red)
                Button("Готово  ⇧⌘R") { voice.finish() }.buttonStyle(.link)
            case .speaking:
                Label(voice.rendering ? "Синтез речи на Mac…" : "MAIN говорит · Esc для остановки", systemImage: "waveform")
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
                    if main.mode == .cloud || main.mode == .gemini {
                        Text("· в облако " + main.mode.rawValue).foregroundStyle(Theme.warning)
                    }
                } else if main.extraction != nil || main.chat.streaming {
                    Text(main.searching ? "Ищу в памяти…" : "Готовлю ответ…")
                } else {
                    Text(main.confidential ? "Конфиденциальный диалог · только Mac" : "M4.2 · синтетические данные")
                }
            }
        }
        .foregroundStyle(voice.phase != .idle || voice.preview || main.confidential ? Theme.accent : Theme.secondary)
    }
}

struct VoiceSettings: View {
    @Bindable var voice: VoiceSession
    @Environment(\.dismiss) private var dismiss
    private let devices = MacDictation.devices
    private let voices = MacSpeech.voices

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Голос").font(.title2.bold())
                Spacer()
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Toggle("Разрешить запись по нажатию", isOn: $voice.microphoneEnabled)
            Picker("Микрофон", selection: $voice.device) {
                Text("Системный").tag("")
                ForEach(devices, id: \.uniqueID) { device in
                    Text(device.localizedName).tag(device.uniqueID)
                }
                if !voice.device.isEmpty && !devices.contains(where: { $0.uniqueID == voice.device }) {
                    Text("Устройство отключено").tag(voice.device)
                }
            }.disabled(!voice.microphoneEnabled)
            Text("Нажмите микрофон или ⇧⌘R, чтобы начать и завершить запись в окне MAIN. Esc отменяет запись. Русская речь распознаётся на Mac. После проверки текст отправляется как обычное сообщение выбранной модели.")
                .font(.callout).foregroundStyle(Theme.secondary)
            Divider()
            Picker("Движок", selection: $voice.engine) {
                ForEach(VoiceSession.Engine.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if voice.engine == .piper {
                Text(PiperRenderer.installed ? "Денис · 22 кГц · локально. Резервный голос macOS ниже." :
                     "Piper не установлен. Пока используется голос macOS. Установка описана в M4.2.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
            Picker("Автоозвучивание", selection: $voice.playback) {
                ForEach(VoiceSession.Playback.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Toggle("Без звука", isOn: $voice.muted)
            Picker("Русский голос", selection: $voice.voice) {
                Text("Авто · лучшее доступное качество").tag("")
                ForEach(voices, id: \.identifier) { item in
                    Text(item.name + quality(item)).tag(item.identifier)
                }
                if !voice.voice.isEmpty && !voices.contains(where: { $0.identifier == voice.voice }) {
                    Text("Голос недоступен").tag(voice.voice)
                }
            }
            HStack {
                Slider(value: $voice.speed, in: 0.6...1.4, step: 0.1) { Text("Скорость") }
                Text(voice.speed, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
            HStack {
                Button(voice.phase == .speaking ? "Остановить" : "Прослушать образец") {
                    if voice.phase == .speaking { voice.stopSpeaking() }
                    else { voice.speak(SpokenText.sample) }
                }.disabled(voice.muted)
                if voice.rendering { ProgressView().controlSize(.small) }
                if let message = voice.notice { Text(message).font(.caption).foregroundStyle(Theme.warning) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { voice.stopSpeaking() }
        .padding(22).frame(width: 510).background(Theme.background)
    }

    private func quality(_ item: AVSpeechSynthesisVoice) -> String {
        switch item.quality {
        case .premium: " · премиум"
        case .enhanced: " · улучшенный"
        default: item.identifier.contains("super-compact") ? " · компактный" : " · стандартный"
        }
    }
}
