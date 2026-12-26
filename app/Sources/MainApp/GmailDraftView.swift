import AppKit
import SwiftUI
import MainCore

struct GmailDraftInitial: Identifiable {
    let id = UUID()
    var reply: GmailReplyTarget? = nil
    var body = ""
}

/// Separate Gmail compose authorization. A plain-text draft is sent only to
/// the draft API after an exact on-screen preview and an explicit save. The
/// implementation intentionally has no send button or send endpoint.
struct GmailDraftView: View {
    let main: Client
    let initial: GmailDraftInitial
    @Environment(\.dismiss) private var dismiss
    private var session: GmailComposeSession { main.gmailSession.compose }
    private var writer: GmailDraftWriter { session.writer(namespace: main.profileNamespace) }
    private var credential: GmailComposeCredential? { session.credential }
    private var vault: GmailComposeKeychain { GmailComposeKeychain(namespace: main.profileNamespace) }
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var rememberConnection = false
    @State private var consent = false
    @State private var to = ""
    @State private var cc = ""
    @State private var bcc = ""
    @State private var subject = ""
    @State private var text = ""
    @State private var receipt: GmailDraftReceipt?
    @State private var lastSaved: GmailDraftContent?
    @State private var preview: GmailDraftPreview?
    @State private var message: String?
    @State private var task: Task<Void, Never>?
    @State private var closing = false
    @State private var eraseOpen = false
    @State private var checkOpen = false
    @State private var initialized = false
    @State private var mustReopen = false

    private var allowed: Bool { !main.confidential && !main.inLab && main.mode != .demo && main.workspace != nil }
    private var busy: Bool { task != nil }
    private var config: GmailDesktopConfig? {
        try? GmailDesktopConfig(clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines),
                                clientSecret: clientSecret.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    private var content: GmailDraftContent? {
        try? GmailDraftContent(to: to, cc: cc, bcc: bcc, subject: subject, body: text, reply: initial.reply)
    }
    private var unsaved: Bool {
        if [to,cc,bcc,subject,text].allSatisfy(\.isEmpty) { return false }
        return lastSaved == nil || content != lastSaved
    }
    private var mailboxMatches: Bool {
        guard let reply = initial.reply else { return true }
        return credential?.mailbox.caseInsensitiveCompare(reply.mailbox) == .orderedSame
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(initial.reply == nil ? "Gmail · Черновик" : "Gmail · Черновик ответа").font(.title2.bold())
                    Text("Отдельное подключение · отправка писем отключена").font(.caption).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button { close() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Закрыть черновик").disabled(busy)
            }.padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let credential, !session.needsReauth {
                        DashboardCard {
                            DashboardSection("Почтовый ящик для черновиков")
                            Text(verbatim: credential.mailbox).font(.headline).textSelection(.enabled)
                            Text("Этот доступ не заменяет подключение для чтения. Google scope gmail.compose включает управление черновиками и технически отправку, но MAIN разрешает только создание и правку черновиков.")
                                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Button("Отключить на Mac…") { eraseOpen = true }.disabled(busy || preview != nil)
                                Spacer()
                                Link("Черновики в Gmail…", destination: URL(string: "https://mail.google.com/mail/#drafts")!)
                            }.font(.caption)
                        }
                    } else { authorization }
                    if initial.reply != nil && credential != nil && !mailboxMatches {
                        Text("Ответ должен сохраняться в том же ящике, что и исходное письмо. Отключите доступ для черновиков и выберите нужный аккаунт исходного письма.")
                            .foregroundStyle(Theme.warning).font(.callout)
                    }
                    if writer.uncertainty { uncertainNotice }
                    if let receipt {
                        DashboardCard(tint: Theme.signal) {
                            DashboardSection("Gmail подтвердил сохранение")
                            Text(verbatim: "ID черновика: " + receipt.id).font(.caption.monospaced()).textSelection(.enabled)
                            Text("Письмо не отправлено. Правки в этом окне могут обновить только этот черновик; перед обновлением MAIN проверит идентификатор текущей версии. Не редактируйте его одновременно в другом приложении.")
                                .font(.callout).foregroundStyle(Theme.secondary)
                        }
                    }
                    if let preview { previewCard(preview) }
                    else { editor }
                    if let message { Text(verbatim: message).font(.callout).foregroundStyle(Theme.warning).textSelection(.enabled) }
                }.padding(18).textFieldStyle(.roundedBorder)
            }
            Divider()
            HStack {
                if busy {
                    ProgressView().controlSize(.small)
                    Button("Отмена операции") { task?.cancel() }
                } else { Button("Закрыть") { close() } }
                Spacer()
                if let preview {
                    Button("Назад к редактированию") { cancelPreview() }.disabled(busy)
                    Button(preview.updating ? "Обновить черновик Gmail" : "Создать черновик Gmail") { save(preview) }
                        .buttonStyle(.borderedProminent).tint(Theme.control).disabled(busy || !allowed || mustReopen || writer.uncertainty)
                } else {
                    Button(receipt == nil ? "Предпросмотр черновика…" : "Проверить изменения…") { prepare() }
                        .buttonStyle(.borderedProminent).tint(Theme.control)
                        .disabled(busy || !allowed || mustReopen || !mailboxMatches || credential == nil || session.needsReauth || writer.uncertainty || content == nil || !unsaved)
                }
            }.padding(18).background(Theme.rail)
        }.frame(minWidth: 520, idealWidth: 690, minHeight: 480, idealHeight: 690)
            .background(Theme.background)
            .interactiveDismissDisabled(busy || unsaved || preview != nil)
            .onAppear {
                guard !initialized else { return }
                initialized = true
                to = initial.reply?.recipient ?? ""; subject = initial.reply?.subject ?? ""; text = initial.body
            }
            .onChange(of: allowed) { _, allow in
                if !allow { task?.cancel(); session.clear(); clientSecret = ""; clientID = ""; clearEditor(); dismiss() }
            }
            .onDisappear { task?.cancel(); writer.cancelPreview(); clientSecret = ""; clientID = ""; clearEditor() }
            .confirmationDialog("Закрыть несохранённые правки?", isPresented: $closing, titleVisibility: .visible) {
                Button("Закрыть без сохранения в Gmail", role: .destructive) { dismiss() }
                Button("Продолжить", role: .cancel) {}
            } message: { Text("Сохранённый ранее черновик Gmail останется там. Новые правки в этом окне не будут записаны.") }
            .confirmationDialog("Отключить только создание черновиков?", isPresented: $eraseOpen, titleVisibility: .visible) {
                Button("Удалить отдельный доступ на Mac", role: .destructive) { erase() }
                Button("Отмена", role: .cancel) {}
            } message: { Text("Подключение для чтения писем не меняется. Ранее сохранённые черновики остаются в Gmail. Google OAuth grant можно отозвать отдельно в аккаунте Google.") }
            .confirmationDialog("Вы проверили черновики в Gmail?", isPresented: $checkOpen, titleVisibility: .visible) {
                Button("Да, проверил · снять блокировку") { acknowledge() }
                Button("Отмена", role: .cancel) {}
            } message: { Text("Предыдущая операция могла успеть завершиться. Закройте другие окна и экземпляры MAIN, убедитесь, что запись уже не выполняется, и проверьте ящик, чтобы не создать дубликат. После снятия блокировки текущее окно нельзя сохранить повторно. При необходимости скопируйте текст и откройте новый черновик осознанно.") }
    }

    private var authorization: some View {
        DashboardCard(tint: Theme.warning) {
            DashboardSection("Отдельное разрешение на черновики")
            Text("Создайте отдельный OAuth Desktop App client ID в Google Cloud с Gmail API. Используйте другой OAuth client ID, чем для чтения. gmail.compose позволяет Google управлять черновиками и отправлять письма; MAIN не реализует отправку. Google может ограничить restricted scope, тестовый аккаунт или доступ по региону/организации.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Link("Google Cloud", destination: URL(string: "https://console.cloud.google.com/apis/library/gmail.googleapis.com")!)
                Link("OAuth Desktop", destination: URL(string: "https://developers.google.com/identity/protocols/oauth2/native-app")!)
                Link("Разрешения", destination: URL(string: "https://developers.google.com/workspace/gmail/api/auth/scopes")!)
            }.font(.caption)
            if session.needsReauth, let credential {
                Text(verbatim: "Нужно заново подключить " + credential.mailbox)
                    .font(.callout).foregroundStyle(Theme.warning)
            }
            Toggle("Разрешаю запрос отдельного доступа gmail.compose в браузере", isOn: $consent)
            if !session.needsReauth {
                TextField("Отдельный Client ID", text: $clientID)
                SecureField("Client secret", text: $clientSecret)
                Toggle("Сохранить отдельный доступ в Связке ключей Mac", isOn: $rememberConnection)
            }
            HStack {
                if session.needsReauth, let credential {
                    Button("Переподключить") { connect(credential.config, persist: session.saved) }
                        .disabled(!consent || busy || !allowed)
                } else {
                    Button("Разрешить в браузере…") { if let config { connect(config, persist: rememberConnection) } }
                        .buttonStyle(.borderedProminent).tint(Theme.control)
                        .disabled(!consent || config == nil || busy || !allowed)
                    Button("Открыть сохранённый доступ") { restore() }.disabled(busy || !allowed)
                }
                if session.needsReauth { Button("Удалить локальный доступ…") { eraseOpen = true }.disabled(busy) }
            }
        }
    }

    private var editor: some View {
        DashboardCard {
            DashboardSection(initial.reply == nil ? "Обычный текст письма" : "Ответ в исходную переписку")
            TextField("Кому · адреса через запятую", text: $to).disabled(initial.reply != nil)
            if initial.reply == nil {
                TextField("Копия (Cc)", text: $cc)
                TextField("Скрытая копия (Bcc)", text: $bcc)
            }
            TextField("Тема", text: $subject).disabled(initial.reply != nil)
            if let reply = initial.reply {
                Text(verbatim: "Исходный ящик: " + reply.mailbox + ". Тема и получатель привязаны к проверенным заголовкам исходного письма. Оригинальный текст автоматически не вставляется.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
            TextEditor(text: $text).font(.body).scrollContentBackground(.hidden)
                .frame(minHeight: 150, idealHeight: 210)
                .padding(8).background(Theme.background, in: RoundedRectangle(cornerRadius: 8)).accessibilityLabel("Текст черновика")
            Text("Только обычный текст, до 64 КБ, без вложений и HTML. До нажатия кнопки сохранения Gmail не получает содержание черновика.")
                .font(.caption).foregroundStyle(Theme.secondary)
        }.disabled(busy || !allowed)
    }

    private func previewCard(_ prepared: GmailDraftPreview) -> some View {
        DashboardCard(tint: Theme.signal) {
            DashboardSection(prepared.updating ? "Проверка правок существующего черновика" : "Проверьте точное содержание нового черновика")
            Text(verbatim: "От: " + prepared.mailbox).font(.callout).textSelection(.enabled)
            Text(verbatim: "Кому: " + (prepared.content.to.isEmpty ? "Без получателя" : prepared.content.to.joined(separator: ", "))).textSelection(.enabled)
            Text(verbatim: "Cc: " + (prepared.content.cc.isEmpty ? "Нет" : prepared.content.cc.joined(separator: ", "))).textSelection(.enabled)
            Text(verbatim: "Bcc: " + (prepared.content.bcc.isEmpty ? "Нет" : prepared.content.bcc.joined(separator: ", "))).textSelection(.enabled)
            Text(verbatim: "Тема: " + prepared.content.subject).font(.headline).textSelection(.enabled)
            Divider()
            Text(verbatim: prepared.content.body.isEmpty ? "(Пустой текст)" : prepared.content.body)
                .font(.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            Text("Нажатие сохранит ровно этот черновик в выбранном ящике Google. Письмо не будет отправлено.")
                .font(.callout).foregroundStyle(Theme.secondary)
        }
    }

    private var uncertainNotice: some View {
        DashboardCard(tint: Theme.warning) {
            Text("Исход предыдущей операции неизвестен").font(.headline).foregroundStyle(Theme.warning)
            Text("Google мог уже сохранить черновик, в том числе до перезапуска MAIN. До ручной проверки запись заблокирована, чтобы не создать дубликат.")
                .font(.callout)
            HStack {
                Link("Проверить в Gmail…", destination: URL(string: "https://mail.google.com/mail/#drafts")!)
                Button("Я проверил…") { checkOpen = true }.disabled(busy)
            }
        }
    }

    private func connect(_ config: GmailDesktopConfig, persist: Bool) {
        guard consent, allowed, !busy else { return }
        // Cannot silently reuse the active read-only client and enlarge its
        // Google grant. A different OAuth Desktop client is intentional.
        if let read = main.gmailSession.credential, read.desktopClientID == config.clientID {
            message = "Создайте другой OAuth Desktop Client ID для черновиков, чтобы сохранить разрешение только чтения отдельным."
            return
        }
        clientID = ""; clientSecret = ""; consent = false
        message = "Ожидаю отдельное разрешение Google в системном браузере."
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let connected = try await writer.connect(config: config) { NSWorkspace.shared.open($0) }
                try Task.checkCancellation()
                guard allowed else { session.clear(); return }
                if persist { try vault.save(connected) }
                session.credential = connected; session.saved = persist; session.needsReauth = false
                receipt = nil; lastSaved = nil; message = nil
            } catch { message = GmailDraftIssue.safe(error) }
        }
    }
    private func restore() {
        guard allowed, !busy else { return }
        do {
            guard let saved = try vault.load() else { message = "Отдельный доступ для черновиков не сохранён."; return }
            writer.reset(); session.credential = saved; session.saved = true; session.needsReauth = false
            receipt = nil; lastSaved = nil; message = "Сохранённый ящик будет проверен перед первой записью."
        } catch { message = GmailDraftIssue.safe(error) }
    }
    private func update(_ current: GmailComposeCredential) throws {
        try Task.checkCancellation()
        guard allowed else { throw GmailDraftIssue.denied }
        if session.saved { try vault.save(current) }
        session.credential = current
    }
    private func prepare() {
        guard allowed, !busy, !mustReopen, mailboxMatches, !session.needsReauth, let credential, let content else { return }
        do { preview = try writer.prepare(content, credential: credential, updating: receipt); message = nil }
        catch { message = GmailDraftIssue.safe(error) }
    }
    private func save(_ prepared: GmailDraftPreview) {
        guard preview == prepared, allowed, !mustReopen, !busy, let credential else { return }
        task = Task { @MainActor in
            defer { task = nil; preview = nil }
            do {
                let saved = try await writer.save(prepared, credential: credential, update: update)
                guard allowed else { return }
                receipt = saved; lastSaved = prepared.content
                message = nil
            } catch {
                if error as? GmailDraftIssue == .expired { session.needsReauth = true; receipt = nil; lastSaved = nil }
                message = GmailDraftIssue.safe(error)
            }
        }
    }
    private func acknowledge() {
        do {
            try writer.acknowledgeManualCheck()
            preview = nil; mustReopen = true
            message = "Блокировка снята. Закройте это окно: повторное сохранение отключено. При необходимости сначала скопируйте несохранённый текст и проверьте Gmail."
        } catch { message = GmailDraftIssue.safe(error) }
    }
    private func cancelPreview() { writer.cancelPreview(); preview = nil }
    private func close() {
        guard !busy else { return }
        if unsaved || preview != nil { closing = true }
        else { dismiss() }
    }
    private func clearEditor() { to = ""; cc = ""; bcc = ""; subject = ""; text = ""; preview = nil; receipt = nil; lastSaved = nil }
    private func erase() {
        guard allowed, !busy else { return }
        do { try vault.erase(); session.clear(); receipt = nil; lastSaved = nil; message = "Локальный доступ для черновиков удалён; Gmail не менялся." }
        catch { message = GmailDraftIssue.safe(error) }
    }
}
