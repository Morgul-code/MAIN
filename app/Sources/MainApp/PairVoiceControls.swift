import AppKit
import SwiftUI
import MainCore

struct PairVoiceControls: View {
    let controller: PairVoiceController
    let lane: DualChatLane
    private var voice: VoiceSession { controller.voice }
    private var active: Bool { controller.isActive(lane) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Button { controller.toggleDictation(in: lane) } label: {
                    Image(systemName: active && voice.phase == .recording ? "stop.circle.fill" : "mic.fill")
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help(active && voice.phase == .recording ? "Закончить запись в черновик" : "Записать реплику панели \(lane.label)")
                .accessibilityLabel("Диктовка панели \(lane.label)")
                .disabled(!controller.canUse(lane) || (!active && !controller.referenceVoice.microphoneEnabled) || (lane.busy && !active))

                if active && voice.phase == .recording {
                    Button { controller.finishAndSend(in: lane) } label: {
                        Image(systemName: "paperplane.fill")
                    }.buttonStyle(.bordered).controlSize(.small)
                        .disabled(!lane.dialogue.provider.capabilities.ready)
                        .help("Закончить запись и отправить выбранной модели")
                        .accessibilityLabel("Отправить голосовую реплику панели \(lane.label)")
                }
                Button {
                    if active && voice.conversational { controller.stop() }
                    else { controller.startConversation(in: lane) }
                } label: {
                    Label(active && voice.conversational ? "Завершить" : "Разговор", systemImage: active && voice.conversational ? "phone.down.fill" : "waveform")
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help(active && voice.conversational ? "Завершить разговор" : "Начать разговор: распознанный текст отправляется выбранной модели после паузы. Esc — остановить.")
                .accessibilityLabel("Голосовой разговор панели \(lane.label)")
                .disabled(!(active && voice.conversational) && (!controller.canUse(lane) || lane.busy || lane.dialogue.hasDraft || !lane.dialogue.provider.capabilities.ready || !controller.referenceVoice.microphoneEnabled || controller.referenceVoice.muted || (active && voice.capturing)))
                if active {
                    Button { controller.stop() } label: {
                        Image(systemName: "xmark.circle")
                    }.buttonStyle(.bordered).controlSize(.small).help("Остановить голос и микрофон")
                        .accessibilityLabel("Остановить голос панели \(lane.label)")
                }
                Spacer(minLength: 0)
            }
            if active {
                switch voice.phase {
                case .preparing: Label("Включаю микрофон…", systemImage: "mic")
                case .recording: Label(voice.reviewRequired ? "Слушаю · черновик" : (voice.conversational ? "Слушаю · отправлю после паузы" : "Запись · черновик"), systemImage: "record.circle.fill")
                case .processing: Label("Распознаю на Mac…", systemImage: "waveform")
                case .speaking:
                    HStack {
                        Label(voice.rendering ? "Готовлю голос…" : (voice.monitoringInterruption ? "Говорю · распознаю слова для перебивания" : "Озвучиваю ответ"), systemImage: "speaker.wave.2")
                        Button("Перебить") { voice.interruptSpeaking() }.buttonStyle(.link)
                    }
                case .idle:
                    if voice.preview { Label(voice.conversational && voice.reviewRequired ? "Проверьте черновик · после отправки разговор продолжится" : "Проверьте черновик", systemImage: "pencil") }
                    else if voice.conversational { Label(voice.reviewRequired ? "Разговор на паузе · микрофон выключен" : "Готовлю ответ · микрофон выключен", systemImage: "mic.slash") }
                }
                if let notice = voice.notice { Text(notice).foregroundStyle(Theme.warning) }
            }
            if let notice = controller.notice, active || controller.activeLane == nil {
                Text(notice).foregroundStyle(Theme.warning)
            }
        }.font(.caption2).foregroundStyle(Theme.secondary)
            .onChange(of: lane.selected) { controller.stop(lane: lane) }
            .onChange(of: lane.dialogue.conversationID) { controller.stop(lane: lane) }
            .onChange(of: lane.dialogue.provider.capabilities.ready) { if !lane.dialogue.provider.capabilities.ready { controller.providerUnavailable(in: lane) } }
    }
}

/// Shared lifecycle for the entire workbench, not one microphone per lane.
struct PairVoiceLifecycle: ViewModifier {
    let controller: PairVoiceController
    func body(content: Self.Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in controller.stop() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in controller.stop() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in controller.stop() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in controller.stop() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in controller.stop() }
            .onChange(of: controller.referenceVoice.microphoneEnabled) { if !controller.referenceVoice.microphoneEnabled { controller.stop() } }
            .onChange(of: controller.referenceVoice.muted) { if controller.referenceVoice.muted { controller.stop() } }
            .onDisappear { controller.stop() }
    }
}
