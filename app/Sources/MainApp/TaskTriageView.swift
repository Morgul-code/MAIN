import SwiftUI
import MainCore

struct TaskTriageView: View {
    @Bindable var main: Client
    @Bindable var panel: LibraryModel
    let space: Workspace
    @State private var filter: TaskTriage.Filter = .all

    var body: some View {
        let review = space.taskTriage(confidential: main.confidential)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Разбор задач").font(.title2.bold())
                if review.available {
                    ForEach(TaskTriage.Filter.allCases, id: \.self) { option in
                        Button {
                            filter = option
                        } label: {
                            HStack {
                                Text(option.rawValue)
                                Spacer()
                                Text(String(review.rows(option).count)).monospacedDigit().bold()
                                if filter == option { Image(systemName: "checkmark") }
                            }.foregroundStyle(filter == option ? Theme.accent : .primary)
                        }.buttonStyle(.plain)
                    }
                    Divider()
                    Text(filter.rawValue).font(.headline)
                    let rows = review.rows(filter)
                    if rows.isEmpty { Text("Нет доступных записей в этой категории.").foregroundStyle(Theme.secondary) }
                    ForEach(rows.prefix(50)) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(verbatim: item.record.current?.text ?? "").font(.headline)
                                Spacer()
                                Button("Открыть") {
                                    guard let current = space.taskTriage(confidential: main.confidential).items
                                        .first(where: { $0.id == item.id && $0.record.revision == item.record.revision }) else {
                                        panel.message = "Запись изменилась или недоступна."; return
                                    }
                                    panel.select(current.record)
                                }
                            }
                            if let due = item.due { Text(Intent.dateText(due)).font(.caption) }
                            Text(item.labels.joined(separator: " · "))
                                .font(.caption).foregroundStyle(item.overdue || item.blocked ? Theme.warning : Theme.secondary)
                        }.padding(9).background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
                    }
                    if rows.count > 50 { Text("Ещё \(rows.count - 50) записей в общем списке задач.") }
                    Text("Категории пересекаются; учтены только доступные записи. Ничего не изменено.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                } else {
                    Text("Нет доступного подтверждённого снимка.").foregroundStyle(Theme.secondary)
                }
                Button("Создать задачу") { panel.start(nil, confidential: main.confidential) }
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
