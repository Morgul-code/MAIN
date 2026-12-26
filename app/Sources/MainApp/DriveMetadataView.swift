import SwiftUI
import AppKit
import MainCore

/// Google Drive metadata only. No local persistence of files, model context,
/// custom query expression, file download/export or file mutations.
@MainActor struct DriveMetadataView: View {
    let main: Client
    @Environment(\.dismiss) private var dismiss
    @State private var reader = DriveReader()
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var credential: DriveCredential?
    @State private var pending: DriveCredential?
    @State private var saveConnection = true
    @State private var dedicatedProject = false
    @State private var persisted = false
    @State private var search = ""
    @State private var page: DriveMetadataPage?
    @State private var displayedSearch = ""
    @State private var message: String?
    @State private var job: Task<Void, Never>?
    @State private var stamp = UUID()
    @State private var eraseOpen = false
    @State private var revokeOpen = false
    private var allowed: Bool { !main.inLab && !main.confidential && !main.locked && main.mode != .demo }
    private var busy: Bool { job != nil }
    private var vault: DriveKeychain { .init(namespace: main.profileNamespace) }
    private var config: DriveDesktopConfig? {
        try? .init(clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines),
                   clientSecret: clientSecret.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "folder.badge.person.crop").font(.title2).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Google Drive").font(.title2.bold())
                    Text("Метаданные · только просмотр").font(.caption).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button { clear(); dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Закрыть Drive")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Названия, типы, даты и размер файлов. Содержимое, права, владельцы и корзина не загружаются; ничего не записывается в Drive и не передаётся модели MAIN. Список хранится только до закрытия.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    Link("Политика данных Google · Limited Use", destination: URL(string: "https://developers.google.com/workspace/workspace-api-user-data-developer-policy")!)
                        .font(.caption2)
                    Text("Этот адаптер использует полученные сведения только для выбранного вами просмотра в соответствии с требованиями Google Limited Use.")
                        .font(.caption2).foregroundStyle(Theme.secondary)
                    if let pending {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Проверьте выбранный аккаунт").font(.headline)
                            Text(verbatim: pending.email).textSelection(.enabled).foregroundStyle(Theme.accent)
                            Toggle("Сохранить это подключение локально (замена прежней записи Drive)", isOn: $saveConnection)
                            HStack {
                                Button("Подтвердить аккаунт") { accept(pending) }.buttonStyle(.borderedProminent).disabled(!allowed || busy)
                                Button("Не использовать") { self.pending = nil; reader.reset(); message = "Подключение не сохранено. Вы можете отозвать его в аккаунте Google." }.disabled(busy)
                            }
                        }.padding(10).background(Theme.panel)
                    } else if credential == nil {
                        setup
                    } else if let credential {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: credential.email).font(.callout.bold()).textSelection(.enabled)
                                Text(persisted ? "Подключение сохранено на Mac" : "Подключение до закрытия").font(.caption).foregroundStyle(Theme.secondary)
                            }
                            Spacer(minLength: 0)
                            Menu {
                                Button("Удалить только на Mac…") { eraseOpen = true }.disabled(busy)
                                Button("Отозвать разрешение Google…") { revokeOpen = true }.disabled(busy || !allowed)
                                Link("Подключения в Google ↗", destination: URL(string: "https://myaccount.google.com/connections")!)
                            } label: { Label("Подключение", systemImage: "ellipsis.circle") }
                        }
                        HStack {
                            TextField("Начало имени файла или папки", text: $search).textFieldStyle(.roundedBorder)
                                .disabled(busy).onSubmit { list() }
                            Button(search.isEmpty ? "Показать недавние" : "Найти") { list() }.buttonStyle(.borderedProminent)
                                .disabled(!allowed || busy || !DriveReader.validQuery(search))
                        }
                        if let page {
                            Text("Показано \(page.files.count) · страниц: \(page.pages)" + (page.hasMore ? " · есть ещё, уточните поиск" : "") + (page.incompleteSearch ? " · Google отметил поиск неполным" : ""))
                                .font(.caption).foregroundStyle(Theme.secondary)
                            Text(displayedSearch.isEmpty ? "Недавние файлы" : "Результат по имени: " + displayedSearch).font(.caption)
                            if page.files.isEmpty { Text("В загруженных страницах ничего не найдено.").foregroundStyle(Theme.secondary) }
                            ForEach(page.files) { file in
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: file.isFolder ? "folder.fill" : "doc")
                                        .foregroundStyle(Theme.accent).frame(width: 20)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(verbatim: file.name).font(.callout.weight(.medium)).lineLimit(3).textSelection(.enabled)
                                        Text(verbatim: file.isFolder ? "Папка" : file.mimeType).font(.caption2).foregroundStyle(Theme.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    VStack(alignment: .trailing, spacing: 4) {
                                        if let date = file.modified { Text(date, format: .dateTime.day().month().year()).font(.caption) }
                                        if let bytes = file.size { Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).font(.caption2) }
                                    }.foregroundStyle(Theme.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                    if busy { HStack { ProgressView().controlSize(.small); Text("Запрос Drive…").font(.caption); Button("Отменить") { job?.cancel() } } }
                    if let message { Text(verbatim: message).font(.callout).foregroundStyle(Theme.warning) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(20).frame(minWidth: 610, idealWidth: 780, minHeight: 470, idealHeight: 650).background(Theme.background)
            .onChange(of: allowed) { _, value in if !value { clear(); dismiss() } }
            .onDisappear { clear() }
            .confirmationDialog("Удалить подключение только на этом Mac?", isPresented: $eraseOpen, titleVisibility: .visible) {
                Button("Удалить", role: .destructive) { erase() }; Button("Отмена", role: .cancel) {}
            } message: { Text("Разрешение Google остаётся действовать, пока вы его не отзовёте. Файлы не изменятся.") }
            .confirmationDialog("Отозвать разрешение Google Drive?", isPresented: $revokeOpen, titleVisibility: .visible) {
                Button("Отозвать", role: .destructive) { revoke() }; Button("Отмена", role: .cancel) {}
            } message: {
                Text("Google может отозвать все разрешения для этого проекта OAuth. Используйте отдельный проект Drive, не общий с Gmail или другими приложениями. После подтверждения MAIN удалит запись подключения; файлы не меняются.")
            }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("Использовать сохранённое подключение") { restore() }.buttonStyle(.bordered).disabled(!allowed || busy)
            Divider()
            Text("Новый доступ через Google").font(.headline)
            Text("Создайте отдельный проект Google Cloud исключительно для этой интеграции, включите Drive API. В Testing добавьте свой аккаунт в Test users, создайте OAuth Client ID типа Desktop app. Нужен только drive.metadata.readonly. Google может ограничить доступ по политике и требовать проверку приложения; тестовые refresh tokens могут истекать через 7 дней.")
                .font(.caption).foregroundStyle(Theme.secondary)
            HStack {
                Link("Drive API ↗", destination: URL(string: "https://console.cloud.google.com/apis/library/drive.googleapis.com")!)
                Link("OAuth Desktop ↗", destination: URL(string: "https://developers.google.com/identity/protocols/oauth2/native-app")!)
            }.font(.caption)
            TextField("OAuth Client ID (Desktop app)", text: $clientID).textFieldStyle(.roundedBorder).disabled(busy)
            SecureField("OAuth Client secret", text: $clientSecret).textFieldStyle(.roundedBorder).disabled(busy)
            Toggle("Это отдельный проект OAuth только для Drive; он не используется Gmail и другими приложениями", isOn: $dedicatedProject)
                .font(.caption).disabled(busy)
            Button("Войти в Google…") { connect() }.buttonStyle(.borderedProminent).disabled(!allowed || busy || config == nil || !dedicatedProject)
        }
    }

    private func start(_ operation: @escaping @MainActor (UUID) async throws -> Void) {
        guard allowed, !busy else { return }
        let generation = UUID(); stamp = generation; message = nil
        job = Task { @MainActor in
            defer { if stamp == generation { job = nil } }
            do { try await operation(generation) }
            catch { if stamp == generation { message = DriveIssue.safe(error) } }
        }
    }
    private func current(_ generation: UUID) throws {
        try Task.checkCancellation()
        guard stamp == generation, allowed else { throw CancellationError() }
    }
    private func connect() {
        guard dedicatedProject, let config else { return }
        start { generation in
            // A previous saved connection must be explicitly used or removed,
            // not silently overwritten by a newly authorized account.
            guard try vault.load() == nil else { message = "Сначала используйте или удалите сохранённое подключение."; return }
            let value = try await reader.connect(config: config) { NSWorkspace.shared.open($0) }
            try current(generation)
            pending = value; clientID = ""; clientSecret = ""
        }
    }
    private func accept(_ value: DriveCredential) {
        guard allowed, !busy, pending == value else { return }
        do {
            if saveConnection { try vault.save(value) }
            persisted = saveConnection; credential = value; pending = nil; message = "Аккаунт выбран. Нажмите «Показать недавние» или «Найти»."
        } catch { message = DriveIssue.safe(error) }
    }
    private func restore() {
        guard allowed, !busy else { return }
        do {
            guard let value = try vault.load() else { message = "Нет сохранённого подключения."; return }
            reader.reset(); credential = value; persisted = true; message = "Подключение загружено. Аккаунт будет проверен перед запросом."
        } catch { message = DriveIssue.safe(error) }
    }
    private func list() {
        guard let credential, DriveReader.validQuery(search) else { return }
        let query = search
        page = nil
        start { generation in
            let result = try await reader.list(credential, search: query) { rotated in
                try current(generation)
                if persisted { try vault.save(rotated) }
                self.credential = rotated
            }
            try current(generation)
            page = result; displayedSearch = query
        }
    }
    private func erase() {
        guard allowed, !busy else { return }
        do { if persisted { try vault.erase() }; clear(); message = "Подключение удалено с Mac." }
        catch { message = DriveIssue.safe(error) }
    }
    private func revoke() {
        guard let credential else { return }
        page = nil
        start { generation in
            try await reader.revoke(credential); try current(generation)
            if persisted { try vault.erase() }
            clear(); message = "Google подтвердил отзыв разрешения."
        }
    }
    private func clear() {
        stamp = UUID(); job?.cancel(); job = nil; reader.reset(); reader = DriveReader()
        credential = nil; pending = nil; persisted = false; dedicatedProject = false; clientID = ""; clientSecret = ""; search = ""; displayedSearch = ""; page = nil; message = nil
    }
}
