import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MainCore

/// Separate image preview. No implicit access to MAIN conversation,
/// attachment library, memory, or model-generated prompts.
@MainActor struct CloudflareImagePreviewView: View {
    let main: Client
    @Environment(\.dismiss) private var dismiss
    @State private var flow = CloudflareImageGenerator()
    @State private var account = ""
    @State private var token = ""
    @State private var prompt = ""
    @State private var confirmed = false
    @State private var message: String?
    @State private var image: Data?
    @State private var export = false
    @State private var job: Task<Void, Never>?
    @State private var stamp = UUID()
    private var allowed: Bool { !main.inLab && !main.confidential && !main.locked && main.mode != .demo }
    private var running: Bool { job != nil }
    private var credential: CloudflarePreview.Credential? { try? .init(account: account, token: token) }
    private var vault: CloudflareKeychain { .init(namespace: main.profileNamespace) }

    init(main: Client, prompt: String = "") { self.main = main; _prompt = State(initialValue: prompt) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Создать изображение в облаке").font(.title2.bold())
                    Text("FLUX.2 Klein 4B · Cloudflare Workers AI").foregroundStyle(Theme.accent).font(.callout)
                }
                Spacer()
                Button { clear(); dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Закрыть")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("1024×1024 · одно изображение · 104,20 Neurons (примерно 95 таких изображений в сутки при полном свободном лимите). Общая квота Cloudflare — 10 000 Neurons в сутки на аккаунт. MAIN не может проверить ваш тариф или остаток. Workers Paid может списывать деньги: используйте только Workers Free без AI Gateway credits и оплаты.")
                        .font(.callout).foregroundStyle(Theme.secondary)
                    HStack {
                        Button("Загрузить сохранённый ключ Cloudflare") { load() }.disabled(!allowed || running)
                        Spacer(minLength: 0)
                        Link("Тариф ↗", destination: URL(string: "https://developers.cloudflare.com/workers-ai/platform/pricing/")!)
                        Link("Панель ↗", destination: URL(string: "https://dash.cloudflare.com/")!)
                    }.font(.caption)
                    TextField("Account ID", text: $account).textFieldStyle(.roundedBorder).disabled(running)
                    SecureField("API Token · Workers AI", text: $token).textFieldStyle(.roundedBorder).disabled(running)
                    Text("При необходимости сохраните ключ в сервисе Cloudflare GPT-OSS. Это окно только загружает его по вашему нажатию; отдельно введённый здесь ключ остаётся до закрытия.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    Text("Описание изображения").font(.headline)
                    Text("Только описание, которое вы сами ввели. Не вставляйте секреты или личные сведения. История, память и вложения MAIN не отправляются. Результат хранится в памяти до сохранения PNG или закрытия.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    TextEditor(text: $prompt).frame(minHeight: 75, idealHeight: 105).disabled(running)
                        .padding(4).background(Theme.rail)
                    HStack {
                        Button("Пример") { prompt = CloudflareImagePreview.testPrompt }.disabled(running)
                        Spacer()
                        Text("\(prompt.utf8.count)/2048 байт").font(.caption).foregroundStyle(Theme.secondary)
                    }
                    Toggle("Я проверил Workers Free без платных методов и разрешаю один запрос с этим неперсональным описанием", isOn: $confirmed)
                        .disabled(!allowed || running || credential == nil || !CloudflareImagePreview.valid(prompt))
                    HStack {
                        Button("Создать одно изображение") { generate() }.buttonStyle(.borderedProminent)
                            .disabled(!allowed || !confirmed || credential == nil || running || !CloudflareImagePreview.valid(prompt))
                        if running {
                            ProgressView().controlSize(.small)
                            Button("Отменить") { job?.cancel() }
                        }
                        Spacer(minLength: 0)
                        Button("Сохранить PNG…") { export = true }.disabled(image == nil || running || !allowed)
                    }
                    if let message { Text(verbatim: message).font(.callout).foregroundStyle(Theme.secondary) }
                    if let image, let display = NSImage(data: image) {
                        Image(nsImage: display).resizable().interpolation(.medium).aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 512, maxHeight: 512).frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityLabel("Изображение Cloudflare")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(20).frame(minWidth: 610, idealWidth: 740, minHeight: 470, idealHeight: 680).background(Theme.background)
            .onChange(of: prompt) { _, _ in confirmed = false }
            .onChange(of: account) { _, _ in confirmed = false }
            .onChange(of: token) { _, _ in confirmed = false }
            .onChange(of: allowed) { _, value in if !value { clear(); dismiss() } }
            .onDisappear { clear() }
            .fileExporter(isPresented: $export, document: image.map { CloudflarePNGDocument(data: $0) }, contentType: .png, defaultFilename: "MAIN-cloud-image") { outcome in
                switch outcome {
                case .success: message = "PNG сохранён в выбранное место."
                case .failure: message = "Сохранение не подтверждено."
                }
            }
    }
    private func load() {
        guard allowed, !running else { return }
        do {
            if let value = try vault.load() {
                confirmed = false; account = value.account; token = value.token; message = "Ключ Cloudflare загружен для этого профиля."
            } else { message = "Сохранённый ключ не найден." }
        } catch { message = "Не удалось загрузить ключ из Связки ключей." }
    }
    private func generate() {
        guard allowed, !running, confirmed, let credential else { return }
        let text = prompt, generation = UUID(); stamp = generation
        confirmed = false; image = nil
        flow.authorize(prompt: text, credential: credential, confirmedFree: true)
        message = "Отправляю один запрос в Cloudflare; повтора не будет."
        job = Task { @MainActor in
            defer { if stamp == generation { job = nil } }
            do {
                let png = try await flow.generate(prompt: text, credential: credential)
                guard stamp == generation, allowed else { return }
                image = png; message = "Изображение проверено. Сохраните PNG, если хотите оставить файл."
            } catch {
                guard stamp == generation else { return }
                message = (error as? CloudflareImagePreview.Issue ?? .unavailable).errorDescription
            }
        }
    }
    private func clear() {
        stamp = UUID(); job?.cancel(); job = nil; flow.reset(); flow = CloudflareImageGenerator()
        account = ""; token = ""; prompt = ""; image = nil; confirmed = false; export = false; message = nil
    }
}
private struct CloudflarePNGDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.png] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
