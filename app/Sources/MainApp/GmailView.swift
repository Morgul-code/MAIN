import AppKit
import SwiftUI
import MainCore

/// Real, read-only Gmail. Connection is explicit; message content is only
/// transient UI state, never MAIN workspace, chat history or the model context.
struct GmailView: View {
    let main: Client
    @Environment(\.dismiss) private var dismiss
    private var session: GmailSession { main.gmailSession }
    private var reader: GmailReader { session.reader }
    private var credential: GmailCredential? { session.credential }
    private var inbox: GmailInbox? { session.inbox }
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var saveConnection = true
    @State private var setupOpen = true
    @State private var preview: GmailPreview?
    @State private var task: Task<Void, Never>?
    @State private var message: String?
    @State private var draft = ""
    @State private var closing = false
    @State private var eraseOpen = false
    @State private var detailsOpen = false
    @State private var draftOpen = false
    @State private var formattedPreview = false
    @State private var composeRequest: GmailDraftInitial?

    private var allowed: Bool { !main.inLab && !main.confidential }
    private var composeAllowed: Bool { allowed && main.mode != .demo && main.workspace != nil }
    private var busy: Bool { task != nil }
    private var vault: GmailKeychain { GmailKeychain(namespace: main.profileNamespace) }
    private var config: GmailDesktopConfig? {
        try? GmailDesktopConfig(clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines),
                                clientSecret: clientSecret.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @ViewBuilder private var observationPanel: some View {
        if let space = main.workspace, allowed, main.mode != .demo, !space.networked {
            let binding = !session.needsReauth ? credential.flatMap {
                AgentServiceBinding.gmail($0, profile: main.profileNamespace.scope)
            } : nil
            ObservationCachePanel(source: .gmail, space: space, binding: binding,
                cache: session.hasFreshInbox() ? inbox.map(ObservationCache.gmail) : nil,
                confidential: main.confidential, manualLoadInProgress: busy).disabled(busy || main.locked)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "envelope.badge.shield.half.filled").font(.title2).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Gmail · Входящие").font(.title2.bold())
                    Text("Реальные письма · только чтение").font(.caption).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button { if draft.isEmpty { dismiss() } else { closing = true } } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2)
                }.buttonStyle(.plain).accessibilityLabel("Закрыть Gmail").keyboardShortcut(.cancelAction)
            }
            DisclosureGroup("Только чтение · как хранятся данные", isExpanded: $detailsOpen) {
                Text("Письма не передаются модели или памяти MAIN и не меняют статус прочтения. Список входящих временно остаётся в текущем сеансе Mac; текст письма и черновик исчезают при закрытии окна.")
                    .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }.font(.caption).foregroundStyle(Theme.secondary)
            if credential == nil { setup }
            HStack {
                Button { refresh() } label: { Label("Обновить", systemImage: "arrow.clockwise") }.buttonStyle(PlanActionStyle())
                    .disabled(credential == nil || session.needsReauth || !allowed || busy || !draft.isEmpty)
                Button { if composeAllowed { composeRequest = .init() } } label: { Label("Новый черновик", systemImage: "square.and.pencil") }
                    .buttonStyle(PlanActionStyle(primary: true)).disabled(!composeAllowed || busy)
                if session.needsReauth {
                    Button("Войти заново") { reconnect() }.buttonStyle(PlanActionStyle(primary: true))
                        .disabled(credential == nil || !allowed || busy || !draft.isEmpty)
                }
                Spacer()
                Menu {
                    Button("Отключить на Mac…") { eraseOpen = true }.disabled(busy || !draft.isEmpty)
                    Link("Управление доступом Google", destination: URL(string: "https://myaccount.google.com/connections")!)
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                    .menuStyle(.borderlessButton).frame(width: 34).accessibilityLabel("Подключение Gmail")
                if busy {
                    ProgressView().controlSize(.small)
                    Button("Отмена") { task?.cancel() }.buttonStyle(.plain)
                }
            }
            if let message {
                Text(verbatim: message).font(.caption).foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let space = main.workspace, allowed, main.mode != .demo, !space.networked {
                DisclosureGroup("Наблюдение за входящими") { observationPanel }
                    .disclosureGroupStyle(FullWidthDisclosureStyle(cardColor: Theme.panel, cardPadding: 8))
            }
            if let inbox {
                HStack {
                    Text("Писем: \(inbox.messages.count)" + (inbox.hasMore ? " · есть ещё, не загружены" : ""))
                    Spacer()
                    Text(inbox.fetched, style: .time)
                }.foregroundStyle(Theme.secondary).font(.caption)
                HStack(spacing: 10) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(inbox.messages) { item in
                                Button { select(item.id) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Circle().fill(item.unread ? Theme.signal : .clear).frame(width: 6, height: 6)
                                            Text(verbatim: GmailDisplay.senderName(item.sender)).font(.caption.weight(item.unread ? .semibold : .regular)).lineLimit(1)
                                            Spacer(minLength: 4)
                                            if item.important {
                                                Image(systemName: "star.fill").font(.caption2).foregroundStyle(Theme.signal)
                                                    .accessibilityLabel("Важное или отмеченное")
                                            }
                                            Text(verbatim: GmailDisplay.shortDate(item.date)).font(.caption2).lineLimit(1).foregroundStyle(Theme.secondary)
                                        }
                                        Text(verbatim: item.subject).font(.callout.weight(item.unread ? .semibold : .regular))
                                            .lineLimit(2).multilineTextAlignment(.leading).padding(.leading, 12)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(10).contentShape(Rectangle())
                                }.buttonStyle(WorkspaceRowButtonStyle(selected: preview?.header.id == item.id))
                                    .accessibilityAddTraits(preview?.header.id == item.id ? .isSelected : [])
                                    .disabled(busy || !draft.isEmpty || !allowed)
                                Divider().opacity(0.55)
                            }
                            if inbox.messages.isEmpty { Text("Входящие пусты.").font(.caption) }
                        }
                    }.frame(minWidth: 185, idealWidth: 230, maxWidth: 260)
                    Divider()
                    selectedMessage
                }.frame(maxHeight: .infinity)
            } else {
                Spacer()
                Text(busy ? "Загружаю входящие…" : "Подключите Gmail, чтобы увидеть входящие.")
                    .font(.callout).foregroundStyle(Theme.secondary)
            }
            if !draft.isEmpty {
                Text("Пока есть локальный черновик, загрузка другого письма и обновление заблокированы; скопируйте или очистите его.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
        }
        .padding(20).frame(minWidth: 700, idealWidth: 930, minHeight: 540, idealHeight: 700)
        .background(Theme.background)
        .interactiveDismissDisabled(!draft.isEmpty)
        .sheet(item: $composeRequest) { request in GmailDraftView(main: main, initial: request) }
        .onAppear { openMailbox() }
        .onChange(of: allowed) { _, value in
            if !value { task?.cancel(); session.clear(); preview = nil; draft = "" }
        }
        .onDisappear {
            if task != nil { task?.cancel(); session.clearInbox() }
            task = nil
            clientSecret = ""; clientID = ""; preview = nil; draft = ""
        }
        .confirmationDialog("Удалить местное подключение Gmail?", isPresented: $eraseOpen, titleVisibility: .visible) {
            Button("Удалить только на Mac", role: .destructive) { erase() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Удаление убирает ключ и локальный доступ MAIN. Разрешение в аккаунте Google можно отозвать отдельно через «Управление доступом Google». Почта не меняется.")
        }
        .confirmationDialog("Закрыть и потерять локальный черновик?", isPresented: $closing, titleVisibility: .visible) {
            Button("Закрыть", role: .destructive) { dismiss() }
            Button("Остаться", role: .cancel) {}
        }
    }

    private var setup: some View {
        DisclosureGroup("Подключить Google Gmail", isExpanded: $setupOpen) {
            VStack(alignment: .leading, spacing: 8) {
                Text("1. Создайте свой проект Google Cloud и включите Gmail API. 2. В Google Auth Platform укажите аудиторию, в Testing добавьте свой аккаунт в Test users. 3. Создайте OAuth Client ID (Desktop app). Скопируйте Client ID и Client secret сюда, не в чаты или GitHub. Браузер покажет настоящий запрос доступа.")
                    .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                Text("gmail.readonly относится к restricted scopes. Google может потребовать проверку приложения, ограничить вход политикой организации/региона или выдать временный refresh token (у внешних Testing-приложений обычно 7 дней). Не обещаем, что любой аккаунт пропустит проверку.")
                    .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Link("Google Cloud", destination: URL(string: "https://console.cloud.google.com/apis/library/gmail.googleapis.com")!)
                    Link("OAuth Desktop", destination: URL(string: "https://developers.google.com/identity/protocols/oauth2/native-app")!)
                    Link("Разрешения Gmail", destination: URL(string: "https://developers.google.com/workspace/gmail/api/auth/scopes")!)
                }.font(.caption)
                TextField("OAuth Client ID (Desktop app)", text: $clientID).textFieldStyle(.roundedBorder).disabled(busy)
                SecureField("OAuth Client secret", text: $clientSecret).textFieldStyle(.roundedBorder).disabled(busy)
                Toggle("Сохранить локально в Связке ключей (заменить прежнее подключение)", isOn: $saveConnection)
                    .font(.callout).disabled(busy)
                HStack {
                    Button("Войти в Google…") { connect() }.buttonStyle(.borderedProminent)
                        .disabled(config == nil || !allowed || busy)
                    Button("Использовать сохранённое") { restore() }.buttonStyle(.bordered)
                        .disabled(busy || !allowed)
                }
            }.padding(.top, 8)
        }.disclosureGroupStyle(FullWidthDisclosureStyle(cardColor: Theme.panel, cardPadding: 9, cornerRadius: 9))
    }

    private var selectedMessage: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let preview {
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: preview.header.subject).font(.title3.weight(.semibold))
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "person.crop.circle.fill").font(.title2).foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: GmailDisplay.senderName(preview.header.sender)).font(.callout.weight(.medium))
                            if GmailDisplay.senderName(preview.header.sender) != preview.header.sender {
                                Text(verbatim: preview.header.sender).font(.caption).foregroundStyle(Theme.secondary).textSelection(.enabled)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Text(verbatim: GmailDisplay.shortDate(preview.header.date)).font(.caption).foregroundStyle(Theme.secondary)
                            .help(preview.header.date)
                    }
                    Divider()
                    HStack(spacing: 8) {
                        Text(preview.isExcerpt ? "Фрагмент письма" : "Текст письма").font(.caption2).foregroundStyle(Theme.secondary)
                        Spacer(minLength: 0)
                        Toggle("Разметка", isOn: $formattedPreview).toggleStyle(.switch).controlSize(.small)
                            .font(.caption2).help("Только локальное отображение очищенного текста. HTML и ссылки не открываются.")
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(preview.text, forType: .string)
                        } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless).disabled(preview.text.isEmpty)
                            .help("Копировать неизменённый текст предпросмотра")
                            .accessibilityLabel("Копировать текст письма")
                    }
                    if preview.truncated { Text("Предпросмотр ограничен 12 000 символами.").font(.caption).foregroundStyle(Theme.warning) }
                    ScrollView {
                        if formattedPreview, !preview.text.isEmpty {
                            // This is the sanitizer's already bounded plain
                            // text. Presentation is local and inert.
                            ReadableAnswer(source: preview.text).font(.system(size: 14))
                        } else {
                            Text(verbatim: preview.text.isEmpty ? "Текст недоступен." : preview.text)
                                .font(.system(size: 14)).lineSpacing(6).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.frame(maxHeight: .infinity)
                }.padding(.horizontal, 18).padding(.vertical, 10)
                    .background(Theme.panel.opacity(0.52), in: RoundedRectangle(cornerRadius: 10))
                Button { prepareReplyDraft(preview.header.id) } label: {
                    Label("Создать черновик ответа в Gmail…", systemImage: "arrowshape.turn.up.left")
                }.buttonStyle(PlanActionStyle(primary: true)).disabled(busy || !composeAllowed || credential == nil || session.needsReauth)
                DisclosureGroup("Локальная заметка для ответа", isExpanded: $draftOpen) {
                    TextEditor(text: $draft).scrollContentBackground(.hidden).font(.callout)
                        .frame(minHeight: 65, idealHeight: 85, maxHeight: 110)
                        .padding(4).background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel("Ручной локальный черновик ответа")
                    HStack {
                        Button("Копировать текст") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(draft, forType: .string)
                        }.disabled(draft.isEmpty)
                        Button("Очистить черновик") { draft = "" }.disabled(draft.isEmpty)
                    }.font(.caption)
                }.font(.callout)
            } else {
                Spacer()
                DashboardEmpty(title: "Выберите письмо", subtitle: "Текст выбранного письма появится справа.", icon: "envelope.open")
                Spacer()
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func openMailbox() {
        guard allowed, !busy else { return }
        if credential != nil {
            setupOpen = false
            if session.needsReauth { message = "Доступ Google истёк. Нажмите «Войти заново»." }
            else if !session.hasFreshInbox() { refresh() }
        } else { restore(quiet: true) }
    }

    private func connect() {
        guard allowed, !busy, let config else { return }
        let persist = saveConnection
        let activeReader = reader
        authorize(persist: persist, reader: activeReader) {
            try await activeReader.connect(config: config) { NSWorkspace.shared.open($0) }
        }
    }

    private func reconnect() {
        guard allowed, !busy, draft.isEmpty, let credential else { return }
        let activeReader = reader
        authorize(persist: session.saved, reader: activeReader) {
            try await activeReader.reconnect(credential) { NSWorkspace.shared.open($0) }
        }
    }

    private func authorize(persist: Bool, reader activeReader: GmailReader,
                           login: @escaping @MainActor () async throws -> GmailCredential) {
        message = "Ожидаю разрешение Google в системном браузере."
        clientID = ""; clientSecret = ""
        session.inbox = nil; preview = nil
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let current = try await login()
                try Task.checkCancellation()
                guard allowed, reader === activeReader else { return }
                if persist { try vault.save(current) }
                session.credential = current; session.saved = persist; session.needsReauth = false
                setupOpen = false
                message = nil
                let page = try await activeReader.inbox(current, update: update)
                try Task.checkCancellation()
                guard allowed, reader === activeReader else { return }
                session.inbox = page
            } catch {
                if reader === activeReader, !Task.isCancelled {
                    session.clearInbox()
                    showError(error)
                }
            }
        }
    }

    private func restore(quiet: Bool = false) {
        guard allowed, !busy else { return }
        do {
            guard let current = try vault.load(mode: quiet ? .silent : .interactive) else {
                if !quiet { message = "Нет сохранённого подключения Gmail." }
                return
            }
            session.clearInbox()
            session.credential = current; session.saved = true; session.needsReauth = false
            setupOpen = false; clientID = ""; clientSecret = ""
            refresh()
        } catch { message = quiet ? "Для сохранённого Gmail требуется доступ к Связке ключей. Нажмите «Использовать сохранённое»." : GmailIssue.safe(error) }
    }

    private func update(_ current: GmailCredential) throws {
        try Task.checkCancellation()
        guard allowed else { throw GmailIssue.denied }
        if session.saved { try vault.save(current) }
        session.credential = current
    }

    private func refresh() {
        guard allowed, !busy, !session.needsReauth, draft.isEmpty, let credential else { return }
        preview = nil; session.inbox = nil; message = nil
        let activeReader = reader
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let page = try await activeReader.inbox(credential, update: update)
                try Task.checkCancellation()
                guard allowed, reader === activeReader else { return }
                session.inbox = page
            } catch {
                if !Task.isCancelled, reader === activeReader { showError(error) }
            }
        }
    }

    private func select(_ id: String) {
        guard allowed, !busy, draft.isEmpty, let credential else { return }
        preview = nil; message = nil
        let activeReader = reader
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let item = try await activeReader.preview(id, credential: credential, update: update)
                try Task.checkCancellation()
                guard allowed, reader === activeReader else { return }
                preview = item
            } catch {
                if !Task.isCancelled, reader === activeReader { showError(error) }
            }
        }
    }

    private func prepareReplyDraft(_ id: String) {
        guard composeAllowed, !busy, preview?.header.id == id, let credential else { return }
        let activeReader = reader, note = draft
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let target = try await activeReader.replyTarget(id, credential: credential, update: update)
                try Task.checkCancellation()
                guard composeAllowed, reader === activeReader, preview?.header.id == id else { return }
                composeRequest = .init(reply: target, body: note)
            } catch {
                if !Task.isCancelled { message = GmailDraftIssue.safe(error) }
            }
        }
    }

    private func showError(_ error: Error) {
        if error as? GmailIssue == .expired, credential != nil {
            session.needsReauth = true
            session.clearInbox(); preview = nil
            message = "Доступ Google истёк. Нажмите «Войти заново»; ID и секрет вводить повторно не нужно."
        } else if error as? GmailIssue == .denied {
            session.clearInbox(); preview = nil
            message = GmailIssue.safe(error)
        } else { message = GmailIssue.safe(error) }
    }

    private func erase() {
        guard !busy, draft.isEmpty else { return }
        do {
            try vault.erase()
            session.clearReadOnly(); preview = nil
            setupOpen = true; clientID = ""; clientSecret = ""
            message = "Локальное подключение удалено. Почта и аккаунт Google не изменены."
        } catch { message = GmailIssue.safe(error) }
    }
}
