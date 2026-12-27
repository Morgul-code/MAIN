import SwiftUI
import MainCore

/// Persistent per-profile agent permissions; no authority by default.
struct AgentChatPermissions: View {
    let space: Workspace
    let main: Client
    @State private var note: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Агент в чате · локальная Qwen", systemImage: "bolt.horizontal.circle").font(.headline)
            Text("«Спланируй мой день» или «Автопилот: посмотри задачи и составь план». Агент выбирает до шести инструментальных шагов. Даже если выбран Gemini или GPT, личные данные обрабатываются на Mac, без облачного запроса.").font(.caption).foregroundStyle(Theme.secondary)
            Text("«Спланируй мой день с календарём и Todoist» объединит разрешённые источники в один план. Внешние подключения настраиваются в «Сервисы агента».").font(.caption).foregroundStyle(Theme.secondary)
            Text("«Заверши шаг Эскиз в проекте Керамика» предложит точное изменение шага. Проверь выбранный проект в чате.").font(.caption).foregroundStyle(Theme.secondary)
            Text("«Облачный агент: заверши задачу Проверить макет» — отдельное предложение с выбранной моделью. Используй обычное название без личных данных; MAIN подтвердит результат локально.").font(.caption).foregroundStyle(Theme.secondary)
            Text("Облачный агент также предложит переименование задачи и добавление/завершение шага проекта. Введи точные названия в кавычках; подтвердить изменение нужно в MAIN.").font(.caption).foregroundStyle(Theme.secondary)
            Toggle("Читать разрешённые локальные задачи", isOn: Binding(get: { space.agentUseLocalContext }, set: { value in
                change { try space.setAgentPreferences(autoCreate: space.agentAutoLocalCreation, localContext: value) }
            }))
            Text("«Установи приоритет задачи «Название»: высокий» — точная локальная команда без модели. После выбора конкретной задачи MAIN изменит только приоритет. «Установи срок задачи «Название»: 21.01.2030 18:30 МСК» изменяет только срок, не календарь.").font(.caption).foregroundStyle(Theme.secondary)
            Toggle("Читать проекты: названия, счётчики, выбранные шаги и копии файлов", isOn: Binding(get: { space.agentLoopProjectRead }, set: { value in
                change { try space.setAgentLoopProjectRead(value) }
            }))
            Text("«Покажи проект «Название»» — локальная карточка выбранного проекта и до шести шагов. «Автопилот: разбери проект «Название»» передаёт эту ограниченную выборку только локальной модели. «Покажи файл «README.md» проекта «Название» страница 1» читает до шести фрагментов ранее импортированной копии, не сам диск.").font(.caption).foregroundStyle(Theme.secondary)
            Toggle("По явной просьбе искать целые карточки памяти", isOn: Binding(get: { space.agentMemoryStanding }, set: { value in
                change { try space.setAgentMemoryStanding(value) }
            }))
            Toggle("Автоматически создавать точно указанные задачи и проекты", isOn: Binding(get: { space.agentAutoLocalCreation }, set: { value in
                change { try space.setAgentPreferences(autoCreate: value, localContext: space.agentUseLocalContext) }
            }))
            Text("Скрытые карточки не включаются в запрос. Новые предложения модели после чтения данных требуют проверки в чате. Существующие задачи и шаги проекта изменяются только после точного выбора записи. Внешние записи и файлы не входят в этот цикл.").font(.caption2).foregroundStyle(Theme.secondary)
            if let note { Text(note).font(.caption).foregroundStyle(Theme.warning) }
        }.padding(10).background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
            .disabled(main.locked)
    }

    private func change(_ operation: () throws -> Void) {
        do { try operation(); note = nil }
        catch { note = "Не удалось изменить разрешение." }
    }
}
