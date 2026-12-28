import SwiftUI
import MainCore

/// Independent sheet: synthetic input only, no access to the production
/// conversation, task actions or provider consent from another service.
@MainActor struct GeminiProbeView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var main: Client
    @State private var probe = GeminiProbe()
    @State private var key = ""
    @State private var confirmed = false
    @State private var model: GeminiProbe.Model = .lite
    @State private var example: GeminiProbe.Example = .connection
    @State private var lab = GeminiLab()
    @State private var useLab = false
    @State private var mode: GeminiLab.Mode = .chat
    @State private var question = ""
    @State private var draft: GeminiLab.Draft?
    @State private var turns: [GeminiLab.Turn] = []
    @State private var showFixture = false
    @State private var answer: GeminiProbe.Result?
    @State private var notice: String?
    @State private var request: Task<Void, Never>?
    @State private var generation = UUID()
    private var available: Bool { !main.inLab && !main.confidential && !main.locked }
    private var running: Bool { request != nil }
    private var vault: GeminiKeychain { main.geminiVault }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Gemini · эксперимент", systemImage: "testtube.2").font(.title2.bold())
                Spacer()
                if running { ProgressView().controlSize(.small) }
                Button("Закрыть") { stop(clear: true); dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
            VStack(alignment: .leading, spacing: 12) {
            Text("Только вымышленные данные. История ChatGPT, память MAIN и личные задачи недоступны этому окну. Диалог хранится лишь до закрытия.")
                .foregroundStyle(Theme.secondary)
            SecureField("Ключ Gemini API", text: $key)
                .disabled(running).textFieldStyle(.roundedBorder)
            HStack {
                Button("Сохранить на этом Mac") { manage { try vault.save(key); main.geminiVaultChanged(); notice = "Ключ сохранён локально." } }
                    .disabled(!available || running || !GeminiProbe.isValidKey(key))
                Button("Загрузить сохранённый") { manage { key = try vault.load() ?? ""; notice = key.isEmpty ? "Нет сохранённого ключа." : "Ключ загружен." } }
                    .disabled(!available || running)
                Button("Удалить ключ на Mac", role: .destructive) { manage { try vault.erase(); main.geminiVaultChanged(); key = ""; confirmed = false; notice = "Локальная копия удалена. Для отзыва ключа используйте AI Studio." } }
                    .disabled(running)
            }.font(.caption)
            Link("Ключи и тариф в Google AI Studio ↗", destination: URL(string: "https://aistudio.google.com/api-keys")!)
            Text("MAIN не может проверить биллинг проекта. На бесплатном тарифе Google может использовать тестовый текст для улучшения продуктов. Не включайте оплату.")
                .font(.caption).foregroundStyle(Theme.secondary)
            Picker("Модель", selection: $model) {
                ForEach(GeminiProbe.Model.allCases) { Text($0.title).tag($0) }
            }.disabled(running)
            Picker("Режим", selection: $useLab) {
                Text("Проверка API").tag(false)
                Text("Диалог и память").tag(true)
            }.pickerStyle(.segmented).disabled(running)
            if useLab { labPanel } else {
            Picker("Сценарий", selection: $example) {
                ForEach(GeminiProbe.Example.allCases) { Text($0.rawValue).tag($0) }
            }.disabled(running)
            Text(verbatim: example.prompt).font(.callout).foregroundStyle(Theme.secondary)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Theme.panel)
            consentToggle
            HStack {
                Button("Отправить один тест") { send() }
                    .disabled(!available || running || !confirmed || !GeminiProbe.isValidKey(key))
                if running { Button("Остановить") { stop(clear: false) } }
            }
            }
            if let notice { Text(notice).font(.callout).foregroundStyle(Theme.secondary) }
            if let answer {
                Text(answer.model.title + (answer.tokens.map { " · \($0) токенов" } ?? ""))
                    .font(.caption).foregroundStyle(Theme.accent)
                ScrollView { Text(verbatim: answer.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 160)
            }
        }
            }
        }.padding(18).frame(width: 610, height: 470).background(Theme.background)
        .onDisappear { stop(clear: true) }
        .onChange(of: available) { _, value in if !value { stop(clear: true); dismiss() } }
        .onChange(of: model) { _, _ in resetLab(); confirmed = false; answer = nil }
        .onChange(of: key) { _, _ in resetLab(); confirmed = false; answer = nil }
        .onChange(of: example) { _, _ in confirmed = false; answer = nil }
        .onChange(of: useLab) { _, _ in confirmed = false; draft = nil; answer = nil }
        .onChange(of: mode) { _, _ in draft = nil; confirmed = false }
        .onChange(of: question) { _, _ in draft = nil; confirmed = false }
        .interactiveDismissDisabled(running)
    }

    private var consentToggle: some View {
        Toggle("Free tier без биллинга; просмотрел запрос и разрешаю отправить только вымышленные данные", isOn: $confirmed)
            .disabled(running || !available || (useLab && draft == nil))
    }

    @ViewBuilder private var labPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Экспериментальный сеанс · \(turns.count)/8 запросов").font(.caption.bold())
                Spacer()
                Button("Новый диалог") { resetLab(); notice = nil }.disabled(running)
            }
            DisclosureGroup("Вымышленная память и расписание", isExpanded: $showFixture) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(GeminiLab.sources) { source in
                            Text(verbatim: source.id + " = " + source.value).font(.caption)
                        }
                        Text(GeminiLab.calendar).font(.caption)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 105)
            }
            if !turns.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(turns) { turn in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Вы · " + turn.mode.rawValue).font(.caption).foregroundStyle(Theme.secondary)
                                Text(verbatim: turn.question).font(.callout.bold())
                                Text(verbatim: turn.response).font(.callout).textSelection(.enabled)
                                ForEach(turn.sources) { source in
                                    Text(verbatim: "Источник: " + source.id + " · " + source.value).font(.caption).foregroundStyle(Theme.accent)
                                }
                                if let tokens = turn.tokens { Text("\(tokens) токенов").font(.caption2).foregroundStyle(Theme.secondary) }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(8).background(Theme.panel)
                        }
                    }
                }.frame(maxHeight: 180)
            }
            Picker("Тип запроса", selection: $mode) {
                ForEach(GeminiLab.Mode.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).disabled(running)
            Text("Пишите только про вымышленных персонажей Люмен и Веспер. Никаких реальных имён, ключей, событий или переписки.")
                .font(.caption).foregroundStyle(Theme.secondary)
            TextEditor(text: $question).font(.callout).frame(height: 55).disabled(running || turns.count >= 8)
            HStack {
                Button("Пример") {
                    switch mode {
                    case .chat: question = turns.isEmpty ? "Люмен хочет научиться рисовать. Предложи первый шаг." : "А что делать потом?"
                    case .memory: question = turns.isEmpty ? "Когда и где встреча Люмена?" : "А у Веспера?"
                    case .plan: question = turns.isEmpty ? "Найди окно на 45 минут." : "А если нужно 2 часа?"
                    }
                }.disabled(running || turns.count >= 8)
                Button("Подготовить запрос") {
                    confirmed = false; draft = nil; notice = nil
                    do { draft = try lab.prepare(model: model, mode: mode, question: question) }
                    catch { notice = (error as? GeminiProbe.Issue ?? .invalidResponse).message }
                }.disabled(running || !available || turns.count >= 8 || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
                Text("\(question.utf8.count)/1024 байт").font(.caption)
            }
            if let draft {
                Text("Точный текст, передаваемый Gemini (включает предыдущие реплики)").font(.caption.bold())
                ScrollView { Text(verbatim: draft.prompt).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 112).padding(6).background(Theme.panel)
                consentToggle
                Button("Отправить подготовленный запрос") { sendLab(draft) }
                    .disabled(running || !available || !confirmed || !GeminiProbe.isValidKey(key))
            }
            if running { Button("Остановить") { stop(clear: false) } }
        }
    }

    private func resetLab() {
        lab.reset(); turns = []; draft = nil; question = ""; confirmed = false
    }

    private func sendLab(_ prepared: GeminiLab.Draft) {
        guard available, !running, confirmed, GeminiProbe.isValidKey(key), prepared == draft else { return }
        confirmed = false; notice = nil
        let token = UUID(); generation = token
        let secret = key
        request = Task { @MainActor in
            defer { if generation == token { request = nil } }
            do {
                _ = try await lab.submit(prepared, key: secret, confirmedSyntheticFree: true)
                guard generation == token, !Task.isCancelled, available else { return }
                turns = lab.turns
                draft = nil; question = ""
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                notice = (error as? GeminiProbe.Issue ?? .invalidResponse).message
            }
        }
    }

    private func manage(_ action: () throws -> Void) {
        answer = nil; notice = nil; confirmed = false
        do { try action() } catch { notice = GeminiProbe.Issue.keychain.message }
    }

    private func send() {
        guard available, !running, confirmed, GeminiProbe.isValidKey(key) else { return }
        // Consent is per request, never carried to another model/session.
        confirmed = false; answer = nil; notice = nil
        let token = UUID(); generation = token
        let chosen = model, test = example, secret = key
        request = Task { @MainActor in
            defer { if generation == token { request = nil } }
            do {
                let result = try await probe.send(model: chosen, example: test, key: secret, confirmedFree: true)
                guard generation == token, !Task.isCancelled, available else { return }
                answer = result
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                notice = (error as? GeminiProbe.Issue ?? .invalidResponse).message
            }
        }
    }

    private func stop(clear: Bool) {
        if running { notice = GeminiProbe.Issue.cancelled.message }
        generation = UUID(); request?.cancel(); request = nil; confirmed = false; answer = nil; draft = nil
        if clear { resetLab(); key = ""; notice = nil }
    }
}
