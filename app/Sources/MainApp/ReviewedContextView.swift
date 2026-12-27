import SwiftUI
import MainCore
import MainDomain

/// Owner explicitly previews one complete outbound message. The sheet does
/// not send, write to the clipboard, modify memory or start a provider.
@MainActor struct ReviewedContextView: View {
    @Bindable var main: Client
    let space: Workspace
    let scope: ReviewedContextScope
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var visible: [ReviewedContextCandidate] = []
    @State private var selected = Set<UUID>()
    @State private var summary = ""
    @State private var question = ""
    @State private var preview: ReviewedContextPreview?
    @State private var message: String?
    private var current: Bool {
        main.workspace === space && !main.confidential && !main.inLab && !main.locked &&
            !main.chat.hasDraft && main.chat.exchanges.isEmpty &&
            main.chat.reviewedContextScope(profile: space.navigationIdentity) == scope
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Контекст нового чата").font(.title2.bold())
                    Text(scope.mode.rawValue + " · " + scope.model)
                        .font(.callout).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).accessibilityLabel("Закрыть")
            }
            if let preview, current {
                Text("Проверьте точный текст сообщения. На этом шаге он никуда не отправляется.").font(.callout)
                ScrollView {
                    Text(verbatim: preview.payload)
                        .font(.callout.monospaced()).textSelection(.disabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.padding(12).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
                if !preview.facts.isEmpty {
                    Text("Выбрано фактов: \(preview.facts.count). Ответ и контекст памяти не попадут в историю или следующий запрос автоматически.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
                Text("Проверка действует 2 минуты и только для этой модели, регистрации и нового чата.").font(.caption)
                HStack {
                    Button("Назад") { self.preview = nil }
                    Spacer()
                    Button("Вставить проверенный черновик") { stage(preview) }
                        .buttonStyle(.borderedProminent)
                }
            } else if current {
                if scope.mode == .cloud {
                    Text("Поиск только по точным коротким фактам, которым уже разрешён доступ этой регистрации ChatGPT. До трёх.")
                        .font(.callout).foregroundStyle(Theme.secondary)
                    HStack {
                        TextField("Часть текста факта", text: $query).textFieldStyle(.roundedBorder)
                            .onSubmit { search() }
                        Button("Найти") { search() }.disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(visible) { fact in
                                Toggle(isOn: Binding(get: { selected.contains(fact.id) }, set: {
                                    if $0 && selected.count < ReviewedContextHandoff.maxFacts { selected.insert(fact.id) }
                                    else if !$0 { selected.remove(fact.id) }
                                })) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: fact.text).fixedSize(horizontal: false, vertical: true)
                                        Text(fact.category.rawValue).font(.caption).foregroundStyle(Theme.secondary)
                                    }
                                }.toggleStyle(.checkbox)
                                    .disabled(!selected.contains(fact.id) && selected.count >= ReviewedContextHandoff.maxFacts)
                            }
                        }
                    }.frame(minHeight: 55, maxHeight: 130)
                    if !visible.isEmpty { Text("Выбрано \(selected.count) из 3").font(.caption) }
                } else {
                    Text("Для Gemini и OpenRouter нет разрешения на экспорт записей памяти. MAIN не показывает их здесь и не отправляет. Введите только собственное краткое описание, которое хотите дать этой модели.")
                        .font(.callout).foregroundStyle(Theme.secondary)
                }
                Text("Собственный контекст (до 1 000 байт)").font(.caption.weight(.medium))
                TextEditor(text: $summary).font(.body).frame(height: 75)
                    .padding(4).background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
                Text("Вопрос модели").font(.caption.weight(.medium))
                TextField("Например, помоги выбрать следующий шаг", text: $question, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...4)
                Spacer(minLength: 0)
                HStack {
                    Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Проверить текст") { prepare() }
                        .buttonStyle(.borderedProminent)
                        .disabled((selected.isEmpty && summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ||
                                  question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } else {
                Text("Профиль, модель или состояние чата изменились. Откройте окно заново.").foregroundStyle(Theme.warning)
                Spacer()
            }
            if let message { Text(verbatim: message).font(.caption).foregroundStyle(Theme.warning) }
        }.padding(24).frame(width: 650, height: 525)
            .background(Theme.background)
            .onChange(of: query) { visible = []; selected = [] }
            .onChange(of: space.generation) { visible = []; selected = []; preview = nil; message = "Данные изменились. Проверьте контекст заново." }
            .onChange(of: current) { if !current { visible = []; selected = []; preview = nil; summary = ""; question = "" } }
    }

    private func search() {
        guard current else { return }
        visible = space.reviewedContextCandidates(scope: scope, query: query, confidential: main.confidential)
        selected = []; message = visible.isEmpty ? "Не найдено разрешённых коротких фактов. Можно ввести собственный контекст." : nil
    }

    private func prepare() {
        guard current else { return }
        do {
            preview = try space.prepareReviewedContext(scope: scope, query: query,
                selected: visible.filter { selected.contains($0.id) }, summary: summary, question: question,
                confidential: main.confidential)
            message = nil
        } catch { message = "Контекст недоступен, изменился, содержит закрытые данные либо превышает лимит. Сократите текст или выберите факты заново." }
    }

    private func stage(_ approved: ReviewedContextPreview) {
        guard current, preview == approved else { return }
        let main = main, space = space
        func stillValid() -> Bool {
            main.workspace === space && !main.confidential && !main.inLab &&
                main.chat.reviewedContextScope(profile: space.navigationIdentity) == scope &&
                space.validatesReviewedContext(approved, scope: scope, confidential: main.confidential)
        }
        guard stillValid() else { preview = nil; message = "Контекст устарел. Повторите проверку."; return }
        do {
            // Capture only the current workspace and client, not the View.
            // Weak references prevent a Dialogue -> Client retention cycle.
            try main.chat.stageReviewedContext(approved, ownerConfirmed: true) { [weak main, weak space] in
                guard let main, let space, main.workspace === space, !main.confidential, !main.inLab,
                      let destination = main.chat.reviewedContextScope(profile: space.navigationIdentity)
                else { return false }
                return space.validatesReviewedContext(approved, scope: destination, confidential: main.confidential)
            }
            main.voice.stop(); main.voice.clearPreview(); main.voiceConsent = false; main.agentChatArmed = false
            dismiss()
        } catch { preview = nil; message = "Черновик не создан: разрешение, модель или текст изменились." }
    }
}
