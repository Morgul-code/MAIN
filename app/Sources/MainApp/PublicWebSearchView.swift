import SwiftUI
import AppKit
import MainCore
import MainDomain
import Observation

/// Trusted UI host: no search or Keychain read on init, no automatic model
/// calls. The selected chat and its provider must still be identical when
/// the owner explicitly hands public evidence into the normal composer.
@Observable @MainActor final class PublicWebSearchController {
    private let main: Client
    private let space: Workspace
    private let conversation: UUID
    private let provider: ObjectIdentifier
    private let session: UUID?
    private let model: String
    private let transport: any PublicWebSearchTransport
    @ObservationIgnored private var credential: PublicWebSearchCredential?
    @ObservationIgnored private var credentialFromVault = false
    @ObservationIgnored private var selectionEpoch = UUID()
    private var closed = false
    var query = ""
    var mode: PublicWebSearchMode = .keyless {
        didSet {
            if oldValue != mode {
                cancelPreview()
                confirmedFree = false; result = nil; selected = []; message = nil
            }
        }
    }
    var confirmedFree = false
    private(set) var preview: Workspace.PublicWebSearchApproval?
    private(set) var result: PublicWebSearchResult?
    private(set) var usage: PublicWebSearchUsage?
    private(set) var running = false
    var selected = Set<URL>()
    var message: String?

    init(main: Client, space: Workspace, transport: any PublicWebSearchTransport = PublicWebSearchHTTP()) {
        self.main = main; self.space = space; self.transport = transport
        conversation = main.chat.conversationID
        provider = ObjectIdentifier(main.chat.provider)
        session = main.chat.session
        model = main.chat.provider.capabilities.model
        mode = main.cloudWebSearch.mode(main)
    }
    var current: Bool {
        !closed && main.workspace === space && !main.confidential && !main.inLab && !space.networked &&
            !main.locked && !main.panel.editing && !main.integrations.busy && !main.workPairOpen &&
            main.chat.conversationID == conversation && ObjectIdentifier(main.chat.provider) == provider &&
            main.chat.session == session && main.chat.provider.capabilities.model == model
    }
    var canStage: Bool {
        current && !running && preview == nil && result != nil && !selected.isEmpty &&
            !main.chat.hasDraft && main.chat.reviewedContextDraft == nil
    }
    var canCopy: Bool { current && !running && preview == nil && result != nil && !selected.isEmpty }
    var destinationLabel: String { model }

    private func describe(_ error: Error) {
        message = (error as? PublicWebSearchIssue)?.errorDescription ?? "Не удалось безопасно сохранить или проверить поиск."
    }
    func refresh() {
        guard current else { usage = nil; return }
        do { usage = try space.publicWebSearchUsage(confidential: false) }
        catch { usage = nil; describe(error) }
    }
    func saveKey(_ key: String) {
        guard current, !running, preview == nil, mode.requiresKey, confirmedFree else { return }
        do {
            try PublicWebSearchKeychain(namespace: main.profileNamespace, mode: mode).save(key, confirmedFreeNoPayment: true)
            message = "Ключ сохранён в Связке ключей. Тариф не проверялся автоматически."
        } catch { describe(error) }
    }
    var chatMode: PublicWebSearchMode { main.cloudWebSearch.mode(main) }
    func useInChat() {
        guard current, !running, preview == nil else { return }
        do {
            if mode.requiresKey {
                guard confirmedFree, try PublicWebSearchKeychain(namespace: main.profileNamespace, mode: mode).load() != nil else {
                    throw PublicWebSearchIssue.credential
                }
            }
            main.cloudWebSearch.setMode(mode, main: main)
            message = "В обычном чате выбран " + mode.title + "."
        } catch { describe(error) }
    }

    func eraseKey() {
        guard current, !running, preview == nil, mode.requiresKey else { return }
        do {
            try PublicWebSearchKeychain(namespace: main.profileNamespace, mode: mode).erase()
            confirmedFree = false; message = "Ключ удалён. Лимит MAIN не сброшен."
        } catch { describe(error) }
    }

    /// The optional credential argument is an already authorized host input
    /// (synthetic tests/agent adapter), never derived from query or model output.
    func prepare(authorizedCredential: PublicWebSearchCredential? = nil) {
        guard current, !running, preview == nil else { return }
        result = nil; selected = []; message = nil; credential = nil; credentialFromVault = false
        do {
            let q = try PublicWebSearchQuery(query)
            if mode.requiresKey {
                guard confirmedFree else { throw PublicWebSearchIssue.credential }
                if let authorizedCredential {
                    guard authorizedCredential.mode == mode else { throw PublicWebSearchIssue.credential }
                    credential = authorizedCredential
                }
                else {
                    guard let key = try PublicWebSearchKeychain(namespace: main.profileNamespace, mode: mode).load() else {
                        throw PublicWebSearchIssue.credential
                    }
                    credential = try .init(key: key, mode: mode, confirmedFreeNoPayment: true)
                    credentialFromVault = true
                }
            } else if authorizedCredential != nil { throw PublicWebSearchIssue.credential }
            preview = try space.preparePublicWebSearch(q, mode: mode, destination: conversation,
                                                        credential: credential, confidential: false)
        } catch { credential = nil; describe(error); refresh() }
    }

    func cancelPreview() {
        if let preview { space.cancelPublicWebSearch(preview) }
        preview = nil; credential = nil; credentialFromVault = false; selectionEpoch = UUID()
    }

    func perform(ownerConfirmedExactQuery: Bool) async {
        guard current, !running, let review = preview, query.trimmingCharacters(in: .whitespacesAndNewlines) == review.query.text,
              mode == review.mode, !mode.requiresKey || confirmedFree else { cancelPreview(); return }
        let key = credential
        if credentialFromVault {
            do {
                guard let saved = try PublicWebSearchKeychain(namespace: main.profileNamespace, mode: mode).load(mode: .silent),
                      key?.matchesSavedKey(saved) == true else { throw PublicWebSearchIssue.credential }
            } catch { cancelPreview(); describe(error); return }
        }
        preview = nil; credential = nil; credentialFromVault = false; running = true; message = nil
        let epoch = selectionEpoch
        defer { running = false; refresh() }
        do {
            let fetched = try await space.executePublicWebSearch(review, destination: conversation,
                ownerConfirmedExactQuery: ownerConfirmedExactQuery, credential: key,
                confidential: false, transport: transport,
                isCurrent: { self.current && self.selectionEpoch == epoch && self.mode == review.mode &&
                    (!review.mode.requiresKey || self.confirmedFree) })
            guard current, selectionEpoch == epoch, !Task.isCancelled else { return }
            result = fetched; selected = []
            message = fetched.sources.isEmpty ? "По этому запросу нет доступных источников." : nil
        } catch {
            if current, selectionEpoch == epoch { describe(error) }
        }
    }

    func selectAll() { if let result, current, !running { selected = Set(result.sources.map(\.url)) } }
    func evidence() throws -> String {
        guard canCopy, let result else { throw PublicWebSearchIssue.stale }
        return try result.evidenceText(selected: selected)
    }
    @discardableResult func stageInComposer() throws -> Bool {
        guard canStage else { throw PublicWebSearchIssue.stale }
        let text = try evidence()
        main.chat.draft = text
        // Explicit owner action only. No submit/send, no memory write.
        main.libraryOpen = false
        return main.chat.draft == text
    }
    func close() {
        closed = true; cancelPreview(); result = nil; selected = []; credential = nil
    }
}

@MainActor struct PublicWebSearchView: View {
    @State var controller: PublicWebSearchController
    @State private var keyInput = ""
    @State private var searchTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Веб-поиск", systemImage: "magnifyingglass").font(.title2.bold())
                    Text("Tavily и Exa · только публичные запросы · без платного переключения")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button("Закрыть") { searchTask?.cancel(); controller.close(); dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !controller.current {
                        Text("Профиль или чат изменился. Откройте веб-поиск заново.").foregroundStyle(Theme.warning)
                    } else {
                        DashboardCard {
                            Picker("Доступ", selection: $controller.mode) {
                                ForEach(PublicWebSearchMode.allCases, id: \.self) { Text($0.title).tag($0) }
                            }.pickerStyle(.menu).disabled(controller.running || controller.preview != nil)
                                .onChange(of: controller.mode) { _, _ in keyInput = "" }
                            Text(controller.mode == .exaStarterKey
                                ? "Exa Starter: $10 бесплатного баланса в месяц по текущему тарифу; Lite использует кэш, а не заново загруженные страницы."
                                : "Keyless может ограничиваться по IP. Researcher: 1 000 кредитов в месяц по текущему тарифу; остаток смотрите в кабинете.")
                                .font(.caption).foregroundStyle(Theme.secondary)
                            if controller.mode.requiresKey { keySettings }
                            HStack {
                                Text("В чате: " + controller.chatMode.title).font(.caption).foregroundStyle(Theme.secondary)
                                Spacer()
                                Button("Использовать в чате") { controller.useInChat() }
                                    .disabled(controller.running || controller.preview != nil ||
                                              (controller.mode.requiresKey && !controller.confirmedFree))
                            }
                            Text("GPT, Gemini Flash-Lite и бесплатные OpenRouter-модели с инструментами могут предложить поиск из обычного чата. Запрос проверяется перед отправкой.")
                                .font(.caption).foregroundStyle(Theme.secondary)

                            if let u = controller.usage {
                                Text("Лимит MAIN · \(u.attempts24h)/\(PublicWebSearchUsage.dailyLimit) за 24 ч · \(u.attempts30d)/\(PublicWebSearchUsage.monthlyLimit) за 30 д")
                                    .font(.caption.monospacedDigit())
                                Text("Tavily · \(u.tavilyAttempts30d) запросов · \(u.reportedCredits30d) сообщённых кредитов")
                                    .font(.caption).foregroundStyle(Theme.secondary)
                                Text("Exa · \(u.exaAttempts30d) запросов · \((Double(u.reportedExaMicroDollars30d) / 1_000_000).formatted(.currency(code: "USD").precision(.fractionLength(4)))) оценки по ответам")
                                    .font(.caption).foregroundStyle(Theme.secondary)
                                Text("Неизвестный расход: \(u.unknown30d) запросов. Это не сумма списания с карты.")
                                    .font(.caption).foregroundStyle(Theme.secondary)
                                if u.billingBlocked { Text("Поиск остановлен защитой тарифа.").foregroundStyle(Theme.warning) }
                                if let next = u.nextAllowed { Text("Следующее возможное обращение: \(next.formatted())").font(.caption).foregroundStyle(Theme.warning) }
                            }
                            Button("Обновить локальный счётчик") { controller.refresh() }.buttonStyle(.link)
                        }
                        DashboardCard {
                            Text("Публичный запрос").font(.headline)
                            TextField("Например, NASA James Webb", text: $controller.query, axis: .vertical)
                                .textFieldStyle(.roundedBorder).lineLimit(1...3)
                                .disabled(controller.running || controller.preview != nil)
                            Text("\(controller.mode.service.title) получит только этот запрос. Не включайте имена частных лиц, переписку, пароли, данные задач или памяти.")
                                .font(.caption).foregroundStyle(Theme.secondary)
                            if let preview = controller.preview {
                                Text("Будет отправлено:").font(.caption.weight(.medium))
                                Text(verbatim: preview.query.text).textSelection(.enabled)
                                Text(preview.mode.title).font(.caption).foregroundStyle(Theme.secondary)
                                HStack {
                                    Button("Отмена") { controller.cancelPreview() }
                                    Spacer()
                                    Button("Искать · 1 запрос") {
                                        searchTask = Task { await controller.perform(ownerConfirmedExactQuery: true) }
                                    }.buttonStyle(.borderedProminent).tint(Theme.control)
                                }
                            } else if controller.running {
                                HStack {
                                    ProgressView().controlSize(.small)
                                    Text("Один запрос выполняется…")
                                    Spacer()
                                    Button("Остановить") { searchTask?.cancel() }
                                }
                            } else {
                                Button("Проверить запрос") { controller.prepare() }.buttonStyle(.borderedProminent).tint(Theme.control)
                                    .disabled(controller.mode.requiresKey && !controller.confirmedFree)
                            }
                        }
                        if let result = controller.result { results(result) }
                    }
                    if let message = controller.message {
                        Text(verbatim: message).font(.callout).foregroundStyle(Theme.secondary).textSelection(.enabled)
                    }
                }.padding(.vertical, 2)
            }
        }.padding(20).frame(minWidth: 450, idealWidth: 660, minHeight: 470, idealHeight: 620)
            .background(Theme.background)
            .onAppear { controller.refresh() }
            .onDisappear { searchTask?.cancel(); controller.close(); keyInput = "" }
    }

    private var keySettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Link("Проверить тариф и бюджет ключа", destination: URL(string:
                controller.mode == .exaStarterKey ? "https://dashboard.exa.ai/" : "https://app.tavily.com/")!)
                .font(.callout)
            Toggle(controller.mode == .exaStarterKey
                ? "Я проверил: бесплатный Starter, без карты, автопополнение выключено, бюджет ключа задан."
                : "Я проверил: бесплатный Researcher, без карты, Pay As You Go выключен, лимит ключа задан.",
                   isOn: $controller.confirmedFree).toggleStyle(.checkbox)
            Text("MAIN не может автоматически проверить тариф произвольного ключа. Не используйте платный ключ.")
                .font(.caption).foregroundStyle(Theme.warning)
            SecureField("API-ключ \(controller.mode.service.title)", text: $keyInput).textFieldStyle(.roundedBorder)
            HStack {
                Button("Сохранить ключ") { controller.saveKey(keyInput); keyInput = "" }
                    .disabled(!controller.confirmedFree || !PublicWebSearchCredential.valid(keyInput, mode: controller.mode))
                Button("Удалить сохранённый ключ") { controller.eraseKey(); keyInput = "" }
            }.font(.caption)
            Text("Для поиска будет использован ранее сохранённый ключ только в выбранном режиме.")
                .font(.caption).foregroundStyle(Theme.secondary)
        }.disabled(controller.running || controller.preview != nil)
    }

    private func results(_ result: PublicWebSearchResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(result.service.title) · Источники · \(result.sources.count)").font(.headline)
                Spacer()
                Button("Выбрать все") { controller.selectAll() }.buttonStyle(.link)
                    .disabled(result.sources.isEmpty)
            }
            Text("Получено \(result.fetchedAt.formatted()) · выдержки не проверены и могут содержать ошибки.")
                .font(.caption).foregroundStyle(Theme.secondary)
            if result.service.usesCachedContent {
                Text("Exa Lite: выдержки из кэша. Дата получения не гарантирует свежесть страницы.")
                    .font(.caption).foregroundStyle(Theme.warning)
            }
            ForEach(result.sources) { source in
                DashboardCard {
                    Toggle(isOn: Binding(get: { controller.selected.contains(source.url) }, set: {
                        if $0 { controller.selected.insert(source.url) } else { controller.selected.remove(source.url) }
                    })) {
                        Text(verbatim: source.title).font(.callout.weight(.semibold))
                    }.toggleStyle(.checkbox)
                    Text(verbatim: source.snippet).font(.callout).textSelection(.enabled)
                    Text(verbatim: source.url.absoluteString).font(.caption).textSelection(.enabled)
                    Link("Открыть источник ↗", destination: source.url).font(.caption)
                }
            }
            HStack {
                Button("Копировать выбранное") {
                    do {
                        let text = try controller.evidence()
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    } catch { controller.message = "Не удалось скопировать источники." }
                }.disabled(!controller.canCopy)
                Spacer()
                Button("Вставить в черновик") {
                    do { if try controller.stageInComposer() { dismiss() } }
                    catch { controller.message = "Чат изменился, черновик занят или выбраны недоступные источники." }
                }.buttonStyle(.borderedProminent).tint(Theme.control).disabled(!controller.canStage)
            }
            Text("Черновик выбранного чата («\(controller.destinationLabel)») не отправляется автоматически. Если в нём уже есть текст, используйте копирование.")
                .font(.caption).foregroundStyle(Theme.secondary)
        }
    }
}
