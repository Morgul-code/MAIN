import SwiftUI
import MainCore
import MainDomain

struct SyncView: View {
    @Bindable var main: Client
    let space: Workspace
    @Bindable var panel: LibraryModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Text("Хранилище").font(.title2.bold())
                    Spacer()
                    Text(space.networked ? "Устройство \(main.labDevice ?? "") · HTTPS" : "На этом Mac")
                        .foregroundStyle(Theme.secondary)
                }
                Text(space.connected ? "Последняя синхронизация прошла на этом Mac. Хостинг не подключён." :
                        "Показан кэш. Сведения сервера могут быть устаревшими.")
                if let issue = space.issue { Text(issue.title).foregroundStyle(Theme.warning) }
                if space.connected {
                    Text("Версия базы \(space.cursor) · Получено записей при последнем обновлении — \(space.receivedRows)")
                        .font(.callout).foregroundStyle(Theme.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), alignment: .leading)], spacing: 10) {
                    Button(space.connected ? "Обновить данные" : "Подключить") { Task { await main.sync(submit: false) } }
                    if space.connected {
                        Button("Перейти в офлайн") {
                            Task {
                                panel.imported = []
                                await space.offline()
                                main.chat.invalidatePersonalContext()
                                panel.message = "Сервер отсоединён."
                            }
                        }
                    }
                    if space.queue.contains(where: { $0.issue == nil }) {
                        Button("Отправить из очереди") { Task { await main.sync(submit: true) } }
                    }
                }
                Divider()
                Text("Права на изменение").font(.headline)
                HStack {
                    Toggle("Память", isOn: permission(\.memory))
                    Toggle("Личные задачи", isOn: permission(\.tasks))
                }
                DisclosureGroup("Права по категориям") {
                    Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 8) {
                        GridRow {
                            Text("Категория")
                            Text("Запись и правка")
                            Text("Контекст моделей")
                        }.font(.caption).foregroundStyle(Theme.secondary)
                        ForEach(MemoryCategory.allCases, id: \.self) { category in
                            GridRow {
                                Text(category.rawValue)
                                Toggle("Правка · " + category.rawValue, isOn: categoryPermission(category, \.blockedWrites))
                                Toggle("Контекст · " + category.rawValue, isOn: categoryPermission(category, \.blockedContext))
                            }.labelsHidden()
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                    Text("Запрет имеет приоритет над настройками записи. Для ChatGPT нужно также разрешить конкретную версию. Удаление остаётся доступным при включённых правах раздела.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
                Text("Очередь · \(space.queue.count)").font(.headline)
                ForEach(space.queue) { pending in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(pending.operation.verb.rawValue + " · " + String(pending.id.uuidString.prefix(8)))
                        if let draft = pending.operation.data { Text(verbatim: draft.text) }
                        if let issue = pending.issue {
                            Text(issue.title).foregroundStyle(Theme.warning)
                            if let current = space.record(pending.operation.target)?.current {
                                Text("На сервере · " + current.text)
                            }
                        }
                        if pending.issue == .expired || pending.issue == .forbidden {
                            Button("Проверить и подтвердить заново…") {
                                run { try space.reconsider(pending.id) }
                            }.disabled(!space.connected)
                        }
                        Button("Отбросить локальное изменение…") { panel.promptDiscard = pending.id }.disabled(!space.connected)
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
                }
                Text("При истечении срока подтвердите действие заново. При конфликте сравните версии, отбросьте локальное изменение и внесите новую правку.")
                    .foregroundStyle(Theme.secondary)
                Divider()
                Text("Защищённые копии").font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 178), alignment: .leading)], spacing: 10) {
                    Button("Копия базы…") { panel.confirmBackup = true }.disabled(main.labDevice == "B")
                    Button("Экспорт памяти…") { panel.confirmExport = true }
                    Button("Сверить копию…") {
                        Task {
                            do {
                                panel.imported = []
                                let count = try await space.verifiedBackupCount()
                                panel.message = "Копия проверена. Действующих записей с той же версией — \(count). Удалённые записи не возвращаются."
                            } catch { panel.imported = []; panel.message = Client.describe(error) }
                        }
                    }.disabled(main.confidential || main.labDevice == "B")
                    Button("Просмотреть импорт") {
                        Task {
                            do {
                                panel.imported = try await space.readProfile()
                                panel.message = "Проверено актуальных версий — \(panel.imported.count). Удалённые и старые версии недоступны."
                            } catch { panel.imported = []; panel.message = Client.describe(error) }
                        }
                    }
                }
                Text(space.networked ? "Две последние версии базы защищены ключом стенда. Копии доступны устройству A. Экспорт хранится у клиента." : "Копии зашифрованы ключами этой установки. Экспорт включает только исходные воспоминания. Используйте синтетические данные.")
                    .foregroundStyle(Theme.secondary)
                ForEach(panel.imported) { item in
                    Button {
                        let draft = item.draft
                        var current = space.record(item.id)?.current
                        current?.audience = nil
                        guard let row = space.record(item.id), row.revision == item.revision,
                              !space.isQueued(item.id), current == draft else {
                            panel.imported = []
                            panel.message = "Текущая версия не подтверждена. Выполните синхронизацию."
                            return
                        }
                        panel.switchTo(draft.isTask ? .tasks : .memories)
                        panel.select(row)
                        panel.draft = draft
                        panel.draft.audience = nil
                        panel.draft.localContext = false
                        panel.importing = true
                        panel.editing = true
                    } label: { Text(verbatim: item.draft.kind.rawValue + " · " + item.draft.text).lineLimit(2) }
                    .disabled(!space.connected || main.confidential && item.draft.sensitivity != .device)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }
        .alert(space.networked ? "Создать копию базы стенда?" : "Заменить копию локальной базы?", isPresented: $panel.confirmBackup) {
            Button("Отмена", role: .cancel) {}
            Button("Сохранить") {
                Task {
                    do { try await space.backup(); panel.message = "Копия базы сохранена на Mac." }
                    catch { panel.message = Client.describe(error) }
                }
            }
        } message: { Text("Включены версии, задачи и журнал сервера. Записи «Только на Mac» остаются у клиента.") }
        .alert("Заменить экспорт памяти?", isPresented: $panel.confirmExport) {
            Button("Отмена", role: .cancel) {}
            Button("Экспортировать") {
                run { try space.exportProfile(); panel.message = "Экспорт сохранён в профиле на Mac." }
            }
        } message: { Text("Будет создан зашифрованный файл profile.mainprofile, включая записи «Только на Mac».") }
        .alert("Отбросить локальное изменение?", isPresented: Binding(
            get: { panel.promptDiscard != nil }, set: { if !$0 { panel.promptDiscard = nil } }
        ), presenting: panel.promptDiscard) { id in
            Button("Отмена", role: .cancel) {}
            Button("Отбросить", role: .destructive) {
                Task {
                    do {
                        try await space.discard(id)
                        await main.sync(submit: false)
                    } catch { panel.message = Client.describe(error) }
                }
            }
        } message: { _ in Text("Останется версия из локальной базы.") }
    }

    private func run(_ action: () throws -> Void) {
        do { try action() } catch { panel.message = Client.describe(error) }
    }
    private func categoryPermission(_ category: MemoryCategory, _ path: WritableKeyPath<Grants, Set<MemoryCategory>>) -> Binding<Bool> {
        Binding(get: { !space.grants[keyPath: path].contains(category) }, set: { enabled in
            var grants = space.grants
            if enabled { grants[keyPath: path].remove(category) }
            else { grants[keyPath: path].insert(category) }
            run { try space.allow(grants); main.chat.invalidatePersonalContext() }
        })
    }

    private func permission(_ path: WritableKeyPath<Grants, Bool>) -> Binding<Bool> {
        Binding(get: { space.grants[keyPath: path] }, set: { enabled in
            var grants = space.grants
            grants[keyPath: path] = enabled
            run { try space.allow(grants) }
        })
    }
}
