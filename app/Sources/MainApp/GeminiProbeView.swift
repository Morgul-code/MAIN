import SwiftUI
import MainCore

/// Independent sheet: no free-text or profile input, no access to the
/// conversation, task actions or provider consent from another service.
@MainActor struct GeminiProbeView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var main: Client
    @State private var probe = GeminiProbe()
    @State private var key = ""
    @State private var confirmed = false
    @State private var model: GeminiProbe.Model = .lite
    @State private var example: GeminiProbe.Example = .connection
    @State private var answer: GeminiProbe.Result?
    @State private var notice: String?
    @State private var request: Task<Void, Never>?
    @State private var generation = UUID()
    private var available: Bool { !main.inLab && !main.confidential && !main.locked }
    private var running: Bool { request != nil }
    private let vault = GeminiKeychain()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Gemini · эксперимент", systemImage: "testtube.2").font(.title2.bold())
                Spacer()
                if running { ProgressView().controlSize(.small) }
                Button("Закрыть") { stop(clear: true); dismiss() }
            }
            Text("Только встроенные вымышленные примеры. История ChatGPT, память MAIN, задачи и другие личные данные сюда не передаются. Ответы не сохраняются.")
                .foregroundStyle(Theme.secondary)
            SecureField("Ключ Gemini API", text: $key)
                .disabled(running).textFieldStyle(.roundedBorder)
            HStack {
                Button("Сохранить на этом Mac") { manage { try vault.save(key); notice = "Ключ сохранён локально." } }
                    .disabled(!available || running || !GeminiProbe.isValidKey(key))
                Button("Загрузить сохранённый") { manage { key = try vault.load() ?? ""; notice = key.isEmpty ? "Нет сохранённого ключа." : "Ключ загружен." } }
                    .disabled(!available || running)
                Button("Удалить ключ на Mac", role: .destructive) { manage { try vault.erase(); key = ""; confirmed = false; notice = "Локальная копия удалена. Для отзыва ключа используйте AI Studio." } }
                    .disabled(running)
            }.font(.caption)
            Link("Ключи и тариф в Google AI Studio ↗", destination: URL(string: "https://aistudio.google.com/api-keys")!)
            Text("MAIN не может проверить биллинг проекта. На бесплатном тарифе Google может использовать тестовый текст для улучшения продуктов. Не включайте оплату.")
                .font(.caption).foregroundStyle(Theme.secondary)
            Toggle("Я проверил Free tier без биллинга и разрешаю один тестовый запрос", isOn: $confirmed)
                .disabled(running || !available)
            Picker("Модель", selection: $model) {
                ForEach(GeminiProbe.Model.allCases) { Text($0.title).tag($0) }
            }.disabled(running)
            Picker("Сценарий", selection: $example) {
                ForEach(GeminiProbe.Example.allCases) { Text($0.rawValue).tag($0) }
            }.disabled(running)
            Text(verbatim: example.prompt).font(.callout).foregroundStyle(Theme.secondary)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Theme.panel)
            HStack {
                Button("Отправить один тест") { send() }
                    .disabled(!available || running || !confirmed || !GeminiProbe.isValidKey(key))
                if running { Button("Остановить") { stop(clear: false) } }
            }
            if let notice { Text(notice).font(.callout).foregroundStyle(Theme.secondary) }
            if let answer {
                Text(answer.model.title + (answer.tokens.map { " · \($0) токенов" } ?? ""))
                    .font(.caption).foregroundStyle(Theme.accent)
                ScrollView { Text(verbatim: answer.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 160)
            }
        }
        .padding(26).frame(width: 640).background(Theme.background)
        .onDisappear { stop(clear: true) }
        .onChange(of: main.confidential) { _, value in if value { stop(clear: true); dismiss() } }
        .interactiveDismissDisabled(running)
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
        generation = UUID(); request?.cancel(); request = nil; confirmed = false; answer = nil
        if clear { key = ""; notice = nil }
    }
}
