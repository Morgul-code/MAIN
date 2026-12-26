import AppKit
import SwiftUI
import MainCore

/// Two real, isolated conversations in a transient workbench. The parent
/// keeps DualChatPair in @State so closing/reopening does not destroy drafts.
struct DualChatView: View {
    let pair: DualChatPair
    let namespace: ProfileNamespace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "rectangle.split.2x1").font(.title2).foregroundStyle(Theme.accent)
                    .padding(9).background(Theme.control.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Рабочая пара").font(.title2.bold())
                    Text("Две независимые панели · обменивайтесь ответами через черновики")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button { pair.stopAll(); dismiss() } label: { Label("Скрыть", systemImage: "chevron.down") }
                    .keyboardShortcut(.cancelAction)
                    .help("Остановить запросы и вернуться в MAIN; переписка останется до выхода из приложения")
            }.padding(16)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: "info.circle").foregroundStyle(Theme.signal)
                Text("Без доступа к основной памяти и задачам. Переписка остаётся в оперативной памяти до закрытия приложения; скопируйте важное перед выходом.")
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.caption).foregroundStyle(Theme.secondary)
                Spacer(minLength: 0)
            }.padding(.horizontal, 18).padding(.bottom, 12)
            Divider()
            HStack(spacing: 0) {
                DualChatLaneView(pair: pair, lane: pair.left, target: pair.right, namespace: namespace)
                Divider()
                DualChatLaneView(pair: pair, lane: pair.right, target: pair.left, namespace: namespace)
            }.frame(maxHeight: .infinity)
        }
        .background(Theme.background)
        .frame(minWidth: 660, idealWidth: 1040, minHeight: 540, idealHeight: 690)
        .onDisappear { pair.stopAll() }
    }
}

private struct DualChatLaneView: View {
    let pair: DualChatPair
    @Bindable var lane: DualChatLane
    let target: DualChatLane
    let namespace: ProfileNamespace
    @State private var typedKey = ""
    @State private var message: String?
    @State private var refreshing: Task<Void, Never>?
    @State private var resetPrompt = false

    private var chat: Dialogue { lane.dialogue }
    private var colour: Color { lane.label == "A" ? Theme.accent : Theme.signal }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            connection
            Divider()
            history
            composer
        }
        .padding(14)
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(lane.label == "A" ? Theme.rail.opacity(0.36) : Theme.panel.opacity(0.22))
        .onChange(of: lane.selected) { typedKey = ""; message = nil }
        .onDisappear { refreshing?.cancel(); refreshing = nil; typedKey = "" }
        .alert("Очистить этот чат?", isPresented: $resetPrompt) {
            Button("Отмена", role: .cancel) {}
            Button("Очистить", role: .destructive) { lane.resetSelected(); message = nil }
        } message: {
            Text("Удалятся только реплики и черновик выбранной модели в панели \(lane.label). Другие панели и модели не изменятся.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(lane.label)
                    .font(.caption.weight(.heavy)).foregroundStyle(Theme.background)
                    .frame(width: 26, height: 26).background(colour, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Панель \(lane.label)")
                Text("Разработчик \(lane.label)").font(.headline)
                Spacer(minLength: 3)
                Menu {
                    Button { copyTranscript() } label: { Label("Копировать этот чат", systemImage: "doc.on.doc") }
                        .disabled(chat.exchanges.isEmpty && !chat.hasDraft)
                    Button(role: .destructive) { resetPrompt = true } label: { Label("Очистить этот чат", systemImage: "trash") }
                        .disabled(lane.busy || (chat.exchanges.isEmpty && !chat.hasDraft))
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Действия панели \(lane.label)")
            }
            Picker("Модель панели \(lane.label)", selection: Binding(
                get: { lane.selected }, set: { _ = lane.choose($0) }
            )) {
                ForEach(DualChatModel.allCases) { model in Text(model.rawValue).tag(model) }
            }.labelsHidden().pickerStyle(.menu).disabled(lane.busy)
                .accessibilityLabel("Модель панели \(lane.label)")
            HStack(spacing: 6) {
                Circle().fill(chat.provider.capabilities.ready ? Color.green : Theme.warning).frame(width: 7, height: 7)
                Text(lane.selected.isCloud ? "Gemini · внешний сервис" : "Ollama · только Mac")
                    .font(.caption).foregroundStyle(Theme.secondary)
                Spacer(minLength: 0)
                Text("\(chat.exchanges.filter { $0.state == .complete }.count) ответов")
                    .font(.caption2).foregroundStyle(Theme.secondary)
            }
        }
    }

    @ViewBuilder private var connection: some View {
        if let local = lane.local {
            HStack(spacing: 6) {
                if lane.checking { ProgressView().controlSize(.small) }
                if !local.capabilities.ready {
                    Text("Проверьте установку выбранной модели.")
                        .font(.caption2).foregroundStyle(Theme.warning)
                } else {
                    Text("Модель подключена").font(.caption2).foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
                Button("Проверить") {
                    refreshing?.cancel()
                    refreshing = Task { @MainActor in
                        do {
                            try await lane.checkLocal { try await Runtime.shared.start() }
                            message = nil
                        } catch is CancellationError {
                            return
                        } catch {
                            message = Failure.safe(error).message
                        }
                    }
                }
                .controlSize(.small)
                .disabled(lane.busy || pair.left.checking || pair.right.checking)
            }
        } else if let gemini = lane.gemini {
            VStack(alignment: .leading, spacing: 6) {
                if !gemini.hasKey {
                    SecureField("API-ключ на этот сеанс", text: $typedKey)
                        .textFieldStyle(.roundedBorder)
                    HStack(spacing: 6) {
                        Button("Применить") { setKey(typedKey) }
                            .disabled(!GeminiProbe.isValidKey(typedKey) || lane.busy)
                        Button("Из Связки ключей") {
                            do {
                                guard let key = try GeminiKeychain(namespace: namespace).load() else {
                                    message = "В этом профиле нет сохранённого ключа Gemini."
                                    return
                                }
                                setKey(key)
                            } catch { message = GeminiProbe.Issue.keychain.message }
                        }.disabled(lane.busy)
                    }.controlSize(.small)
                } else {
                    Toggle("Подтверждаю Free tier без биллинга", isOn: Binding(
                        get: { gemini.confirmed }, set: lane.allowFree
                    )).font(.caption).disabled(lane.busy)
                }
                Text("Google может использовать данные. Только неперсональные материалы; приложение не проверяет биллинг. Ключ и согласие отдельны для каждой модели панели.")
                    .font(.caption2).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Link("Проверить тариф и ключ", destination: URL(string: "https://aistudio.google.com/api-keys")!)
                    .font(.caption2)
            }.padding(8).background(Theme.background.opacity(0.66), in: RoundedRectangle(cornerRadius: 9))
        }
    }

    private var history: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 13) {
                    if chat.exchanges.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(systemName: "bubble.left.and.bubble.right")
                                .font(.title2).foregroundStyle(colour.opacity(0.75))
                            Text("Независимый чат").font(.headline)
                            Text("Задайте этой модели вопрос или передайте ответ соседней модели. Можно переключаться между моделями и возвращаться к своим репликам.")
                                .font(.callout).foregroundStyle(Theme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }.padding(.vertical, 16)
                    }
                    ForEach(chat.exchanges) { item in
                        messageCard(item)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: chat.exchanges.last) { reader.scrollTo("end", anchor: .bottom) }
            .onChange(of: chat.conversationID) { reader.scrollTo("end", anchor: .bottom) }
        }.frame(maxHeight: .infinity)
    }

    private func messageCard(_ item: Exchange) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("ВЫ").font(.caption2.bold()).foregroundStyle(Theme.secondary)
                    Spacer()
                    Button { copy(item.prompt) } label: { Image(systemName: "doc.on.doc").font(.caption) }
                        .buttonStyle(.plain).help("Копировать вопрос")
                        .accessibilityLabel("Копировать вопрос панели \(lane.label)")
                }
                Text(verbatim: item.prompt).textSelection(.enabled).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(9)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 11))
            HStack(spacing: 5) {
                Text(item.localOperation ? "НА MAC" : lane.selected.rawValue)
                    .font(.caption2.bold()).foregroundStyle(colour)
                Spacer()
                if !item.answer.isEmpty {
                    Button { copy(item.answer) } label: { Image(systemName: "doc.on.doc").font(.caption) }
                        .buttonStyle(.plain).help("Копировать ответ")
                        .accessibilityLabel("Копировать ответ панели \(lane.label)")
                }
            }
            if !item.answer.isEmpty {
                // Model-controlled text is inert, not clickable Markdown/HTML.
                Text(verbatim: item.answer)
                    .textSelection(.enabled).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch item.state {
            case .streaming:
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text("Ожидаю ответ…").font(.caption).foregroundStyle(Theme.secondary)
                }
            case .complete:
                if !item.localOperation && !item.withheld && item.contextCount == 0 && !item.answer.isEmpty {
                    Button {
                        do {
                            try pair.transfer(from: lane, answerID: item.id)
                            message = "Ответ добавлен в черновик \(target.label). Проверьте его и отправьте вручную."
                        } catch { message = (error as? DualChatPair.TransferIssue)?.errorDescription ?? "Не удалось передать ответ." }
                    } label: {
                        Label("В черновик \(target.label)", systemImage: lane.label == "A" ? "arrow.right" : "arrow.left")
                            .font(.caption.weight(.medium))
                    }.buttonStyle(.bordered).controlSize(.small).tint(colour)
                        .disabled(target.busy)
                        .help("Передать только этот завершённый ответ. Запрос модели не отправляется.")
                }
            case .failed(let issue):
                Text(issue.message).font(.caption).foregroundStyle(Theme.warning)
                Button("Вернуть вопрос") { chat.draft = item.prompt }
                    .buttonStyle(.link).font(.caption)
                    .disabled(chat.hasDraft || lane.busy)
            }
        }
        .padding(.bottom, 7)
    }

    private var composer: some View {
        @Bindable var session = lane.dialogue
        return VStack(alignment: .leading, spacing: 7) {
            if let message {
                HStack(alignment: .top) {
                    Text(verbatim: message).font(.caption).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { self.message = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Закрыть сообщение")
                }
            }
            if lane.selected.isCloud {
                Label("После отправки: Google · проверьте черновик", systemImage: "exclamationmark.shield")
                    .font(.caption2).foregroundStyle(Theme.warning)
            }
            TextEditor(text: $session.draft)
                .font(.callout)
                .scrollContentBackground(.hidden)
                .padding(5)
                .frame(minHeight: 62, idealHeight: 85, maxHeight: 112)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.stroke))
                .accessibilityLabel("Черновик панели \(lane.label)")
            HStack {
                Text("\(chat.draft.count) / 4 000")
                    .font(.caption2).foregroundStyle(chat.draft.count > 4000 ? Theme.warning : Theme.secondary)
                Spacer()
                if chat.streaming {
                    Button { lane.stop() } label: { Label("Стоп", systemImage: "stop.circle") }
                        .buttonStyle(.bordered)
                } else {
                    Button {
                        do { message = nil; try lane.send() }
                        catch { message = Failure.safe(error).message }
                    } label: { Label("Отправить", systemImage: "arrow.up") }
                        .buttonStyle(.borderedProminent).tint(Theme.control)
                        .disabled(!chat.canSend || lane.busy)
                        .accessibilityLabel("Отправить в панель \(lane.label)")
                }
            }.controlSize(.small)
        }
    }

    private func setKey(_ key: String) {
        do { try lane.configureGemini(key); typedKey = ""; message = nil }
        catch { message = GeminiProbe.Issue.invalidKey.message }
    }

    private func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        message = "Скопировано."
    }

    private func copyTranscript() {
        let body = chat.transcript
        let current = chat.hasDraft ? "\n\nЧерновик:\n" + chat.draft : ""
        copy("Панель \(lane.label) · \(lane.selected.rawValue)\n\n" + body + current)
    }
}
