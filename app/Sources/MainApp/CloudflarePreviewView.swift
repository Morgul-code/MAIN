import SwiftUI
import MainCore

/// Scope isolated from MAIN chat. No account data, memory, attachment,
/// action or external model context is copied in or saved in history.
@MainActor struct CloudflarePreviewView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var main: Client
    @State private var flow = CloudflareDialogue()
    @State private var model: CloudflarePreview.Model = .small
    @State private var account = ""
    @State private var token = ""
    @State private var optedIn = false
    @State private var question = ""
    @State private var turns: [CloudflarePreview.Turn] = []
    @State private var attempts = 0
    @State private var message: String?
    @State private var usage: Int?
    @State private var job: Task<Void, Never>?
    @State private var stamp = UUID()
    private var available: Bool { !main.inLab && !main.confidential && !main.locked && main.mode != .demo }
    private var credential: CloudflarePreview.Credential? { try? .init(account: account, token: token) }
    private var vault: CloudflareKeychain { .init(namespace: main.profileNamespace) }
    private var running: Bool { job != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Cloudflare Workers AI").font(.title2.bold())
                    Text("Изолированный диалог · GPT-OSS").foregroundStyle(Theme.accent)
                }
                Spacer()
                Button { close() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Закрыть")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Free: 10 000 Neurons в сутки на аккаунт. MAIN не может проверить тариф или остаток. Workers Paid может списывать деньги: подключайте только аккаунт Workers Free без платных методов и AI Gateway credits. При исчерпании лимита запрос не повторяется.")
                        .font(.callout).foregroundStyle(Theme.secondary)
                    HStack {
                        Link("Панель Cloudflare ↗", destination: URL(string: "https://dash.cloudflare.com/")!)
                        Link("Тариф ↗", destination: URL(string: "https://developers.cloudflare.com/workers-ai/platform/pricing/")!)
                        Link("API Token ↗", destination: URL(string: "https://developers.cloudflare.com/workers-ai/get-started/rest-api/")!)
                    }.font(.caption)
                    TextField("Account ID", text: $account).textFieldStyle(.roundedBorder).disabled(running || optedIn)
                    SecureField("API Token · Workers AI", text: $token).textFieldStyle(.roundedBorder).disabled(running || optedIn)
                    HStack {
                        Button("Сохранить локально") { manage { if let credential { try vault.save(credential); message = "Ключ сохранён только на этом Mac." } } }.disabled(credential == nil || !available || running)
                        Button("Загрузить ключ") { manage { if let value = try vault.load() { account = value.account; token = value.token; message = "Ключ загружен." } else { message = "Нет сохранённого ключа." } } }.disabled(!available || running || optedIn)
                        Button("Удалить", role: .destructive) { manage { try vault.erase(); reset(); account = ""; token = ""; message = "Локальная копия удалена. Токен можно отозвать в Cloudflare." } }.disabled(!available || running)
                    }.font(.caption)
                    Picker("Модель", selection: $model) { ForEach(CloudflarePreview.Model.allCases) { Text($0.title).tag($0) } }.disabled(running || optedIn)
                    Text("Неперсональный текст, только этот диалог. Память, задачи, файлы и история MAIN не отправляются. Ранее введённые в этом окне реплики и ответы будут переданы следующему запросу.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    Toggle("Я проверил Workers Free без платных методов; разрешаю отправлять только вымышленные / неперсональные данные в этом диалоге", isOn: $optedIn)
                        .disabled(!available || credential == nil || running)
                    if !optedIn {
                        Text("Для изменения модели или аккаунта отключите согласие и начните новый диалог.").font(.caption).foregroundStyle(Theme.secondary)
                    }
                    ForEach(turns) { turn in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Вы").font(.caption.bold()).foregroundStyle(Theme.secondary)
                            Text(verbatim: turn.question).textSelection(.enabled)
                            Text(model.title).font(.caption.bold()).foregroundStyle(Theme.accent)
                            Text(verbatim: turn.answer).textSelection(.enabled)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(10).background(Theme.panel)
                    }
                    TextEditor(text: $question).frame(minHeight: 65).disabled(!optedIn || running)
                        .padding(4).background(Theme.rail)
                    Text("\(question.utf8.count)/2048 байт · \(attempts)/6 запросов на сеанс").font(.caption).foregroundStyle(Theme.secondary)
                    HStack {
                        Button("Пример проверки") { question = CloudflarePreview.fixedTest }.disabled(!optedIn || running)
                        Button("Отправить") { send() }.buttonStyle(.borderedProminent)
                            .disabled(!available || !optedIn || credential == nil || running || attempts >= CloudflarePreview.maxTurns || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || question.utf8.count > 2048)
                        if running { ProgressView().controlSize(.small); Button("Отменить") { job?.cancel() } }
                        Spacer(minLength: 0)
                        Button("Новый диалог") { reset(); message = nil }.disabled(running)
                    }
                    if let usage { Text("Последний ответ · \(usage) токенов по отчёту сервиса").font(.caption).foregroundStyle(Theme.secondary) }
                    if let message { Text(verbatim: message).font(.callout).foregroundStyle(Theme.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(20).frame(minWidth: 610, idealWidth: 720, minHeight: 470, idealHeight: 670).background(Theme.background)
            .onChange(of: optedIn) { _, value in
                if value, let credential { flow.authorize(credential, model: model, confirmedSyntheticFree: true) }
                else { reset() }
            }
            .onChange(of: available) { _, value in if !value { close() } }
            .onDisappear { clear() }
    }

    private func send() {
        guard available, optedIn, !running, let credential else { return }
        let text = question; let generation = UUID(); stamp = generation; usage = nil; message = nil
        job = Task { @MainActor in
            defer { if stamp == generation { attempts = flow.attempts; job = nil } }
            do {
                let answer = try await flow.send(text, credential: credential, model: model)
                guard stamp == generation && available else { return }
                turns = flow.turns; question = ""; usage = answer.totalTokens
            } catch {
                guard stamp == generation else { return }
                message = (error as? CloudflarePreview.Issue ?? .unavailable).errorDescription
            }
        }
    }
    private func reset() {
        stamp = UUID(); job?.cancel(); job = nil; flow.reset()
        optedIn = false; turns = []; attempts = 0; usage = nil; question = ""
    }
    private func clear() { reset(); account = ""; token = ""; message = nil }
    private func close() { clear(); dismiss() }
    private func manage(_ f: () throws -> Void) { do { try f() } catch { message = CloudflarePreview.Issue.keychain.errorDescription } }
}
