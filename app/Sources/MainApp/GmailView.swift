import AppKit
import SwiftUI
import MainCore

/// Real, read-only Gmail. Connection is explicit; message content is only
/// transient UI state, never MAIN workspace, chat history or the model context.
struct GmailView: View {
    let main: Client
    @Environment(\.dismiss) private var dismiss
    @State private var reader = GmailReader()
    @State private var credential: GmailCredential?
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var saveConnection = false
    @State private var savedSession = false
    @State private var setupOpen = true
    @State private var inbox: GmailInbox?
    @State private var preview: GmailPreview?
    @State private var task: Task<Void, Never>?
    @State private var message: String?
    @State private var draft = ""
    @State private var closing = false
    @State private var eraseOpen = false

    private var allowed: Bool { !main.inLab && !main.confidential }
    private var busy: Bool { task != nil }
    private var vault: GmailKeychain { GmailKeychain(namespace: main.profileNamespace) }
    private var config: GmailDesktopConfig? {
        try? GmailDesktopConfig(clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines),
                                clientSecret: clientSecret.trimmingCharacters(in: .whitespacesAndNewlines))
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
            Text("MAIN запрашивает только gmail.readonly. Письма не загружаются в память MAIN или ИИ, не синхронизируются и не меняют статус прочтения. Данные и черновик исчезают при закрытии окна.")
                .font(.caption).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if credential == nil { setup }
            HStack {
                Button("Обновить входящие") { refresh() }.buttonStyle(.borderedProminent)
                    .disabled(credential == nil || !allowed || busy || !draft.isEmpty)
                Button("Отключить на Mac…") { eraseOpen = true }
                    .buttonStyle(.bordered).disabled(busy || !draft.isEmpty)
                Spacer()
                Link("Управление доступом Google", destination: URL(string: "https://myaccount.google.com/connections")!).font(.caption)
                if busy {
                    ProgressView().controlSize(.small)
                    Button("Отмена") { task?.cancel() }.buttonStyle(.plain)
                }
            }
            if let message {
                Text(verbatim: message).font(.caption).foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let inbox {
                HStack {
                    Text("Писем: \(inbox.messages.count)" + (inbox.hasMore ? " · есть ещё, не загружены" : ""))
                    Spacer()
                    Text(inbox.fetched, style: .time)
                }.foregroundStyle(Theme.secondary).font(.caption)
                HStack(spacing: 10) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(inbox.messages) { item in
                                Button { select(item.id) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            if item.unread { Circle().fill(Theme.signal).frame(width: 7, height: 7) }
                                            Text(verbatim: item.subject).font(.callout.weight(.semibold)).lineLimit(2)
                                            Spacer(minLength: 0)
                                        }
                                        Text(verbatim: item.sender).font(.caption).lineLimit(1).foregroundStyle(Theme.secondary)
                                        Text(verbatim: item.date).font(.caption2).lineLimit(1).foregroundStyle(Theme.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(9).background(preview?.header.id == item.id ? Theme.control.opacity(0.45) : Theme.panel,
                                                               in: RoundedRectangle(cornerRadius: 8))
                                }.buttonStyle(.plain).disabled(busy || !draft.isEmpty || !allowed)
                            }
                            if inbox.messages.isEmpty { Text("Входящие пусты.").font(.caption) }
                        }
                    }.frame(minWidth: 200, idealWidth: 280, maxWidth: 310)
                    Divider()
                    selectedMessage
                }.frame(maxHeight: .infinity)
            } else {
                Spacer()
                Text("Список появится после явного подключения и команды обновления.")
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
        .onDisappear {
            task?.cancel(); task = nil; reader.reset(); credential = nil
            clientSecret = ""; clientID = ""; inbox = nil; preview = nil; draft = ""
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
        VStack(alignment: .leading, spacing: 8) {
            if let preview {
                Text(verbatim: preview.header.subject).font(.headline).textSelection(.enabled)
                Text(verbatim: preview.header.sender + " · " + preview.header.date)
                    .font(.caption).foregroundStyle(Theme.secondary).textSelection(.enabled)
                Text(preview.isExcerpt ? "Краткий фрагмент Gmail · HTML или неподдерживаемый текст" : "Текст письма · вложения и HTML не отображаются")
                    .font(.caption2).foregroundStyle(Theme.secondary)
                if preview.truncated { Text("Предпросмотр ограничен 12 000 символов.").font(.caption).foregroundStyle(Theme.warning) }
                ScrollView {
                    Text(verbatim: preview.text.isEmpty ? "Текст недоступен." : preview.text)
                        .font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: .infinity)
                Divider()
                Text("Локальная заметка для ответа · не отправляется").font(.caption.weight(.semibold))
                TextEditor(text: $draft).scrollContentBackground(.hidden).font(.callout)
                    .frame(minHeight: 70, idealHeight: 100, maxHeight: 130)
                    .padding(4).background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Ручной локальный черновик ответа")
                HStack {
                    Button("Копировать текст") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(draft, forType: .string)
                    }.disabled(draft.isEmpty)
                    Button("Очистить черновик") { draft = "" }.disabled(draft.isEmpty)
                }.font(.caption)
            } else {
                Spacer()
                Text("Выберите письмо для просмотра.").font(.callout).foregroundStyle(Theme.secondary)
                Spacer()
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func connect() {
        guard allowed, !busy, let config else { return }
        let persist = saveConnection
        message = "Ожидаю разрешение Google в системном браузере."
        clientID = ""; clientSecret = ""
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let current = try await reader.connect(config: config) { NSWorkspace.shared.open($0) }
                try Task.checkCancellation()
                guard allowed else { reader.reset(); return }
                if persist { try vault.save(current) }
                credential = current; savedSession = persist
                setupOpen = false
                message = "Подключено. Нажмите «Обновить входящие»."
            } catch {
                reader.reset()
                if !Task.isCancelled { message = GmailIssue.safe(error) }
            }
        }
    }

    private func restore() {
        guard allowed, !busy else { return }
        do {
            guard let current = try vault.load() else { message = "Нет сохранённого подключения Gmail."; return }
            credential = current; savedSession = true; reader.reset()
            setupOpen = false; clientID = ""; clientSecret = ""
            message = "Локальное подключение загружено. Срок доступа проверится при обновлении входящих."
        } catch { message = GmailIssue.safe(error) }
    }

    private func update(_ current: GmailCredential) throws {
        if savedSession { try vault.save(current) }
        credential = current
    }

    private func refresh() {
        guard allowed, !busy, draft.isEmpty, let credential else { return }
        preview = nil; inbox = nil; message = nil
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let page = try await reader.inbox(credential, update: update)
                try Task.checkCancellation()
                guard allowed else { reader.reset(); return }
                inbox = page
            } catch {
                if !Task.isCancelled { message = GmailIssue.safe(error) }
            }
        }
    }

    private func select(_ id: String) {
        guard allowed, !busy, draft.isEmpty, let credential else { return }
        preview = nil; message = nil
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let item = try await reader.preview(id, credential: credential, update: update)
                try Task.checkCancellation()
                guard allowed else { reader.reset(); return }
                preview = item
            } catch {
                if !Task.isCancelled { message = GmailIssue.safe(error) }
            }
        }
    }

    private func erase() {
        guard !busy, draft.isEmpty else { return }
        do {
            try vault.erase()
            reader.reset(); credential = nil; inbox = nil; preview = nil
            savedSession = false; setupOpen = true; clientID = ""; clientSecret = ""
            message = "Локальное подключение удалено. Почта и аккаунт Google не изменены."
        } catch { message = GmailIssue.safe(error) }
    }
}
