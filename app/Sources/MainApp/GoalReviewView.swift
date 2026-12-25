import SwiftUI
import MainCore
import MainDomain

struct GoalReviewView: View {
    @Bindable var main: Client
    @Bindable var panel: LibraryModel
    let space: Workspace
    @State private var expanded = false

    var body: some View {
        let review = space.goalReview(confidential: main.confidential)
        DisclosureGroup("Цели · \(review.goals.count)", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                if !review.available {
                    Text("Нет доступного подтверждённого снимка.")
                } else if review.goals.isEmpty {
                    Text("Нет доступных записей о целях. Добавьте цель в памяти, затем выделите время для шага.")
                }
                ForEach(review.goals.prefix(15)) { goal in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top) {
                            Text(verbatim: goal.record.current?.text ?? "").font(.headline)
                                .lineLimit(3)
                            Spacer()
                            Button("Открыть") { open(goal.record, isTask: false) }
                        }
                        if goal.reviewDue {
                            Text("Требуется пересмотр цели.").foregroundStyle(Theme.warning)
                        } else if goal.stepsAvailable {
                            Text("Выполнено шагов: \(goal.completed)/\(goal.steps.count) · просрочено: \(goal.overdue) · без времени: \(goal.unplanned)")
                            if goal.staleLinks > 0 {
                                Text("Прежняя версия цели: \(goal.staleLinks) связей не учтено.").foregroundStyle(Theme.warning)
                            }
                            ForEach(goal.steps.prefix(5)) { step in
                                HStack {
                                    Image(systemName: step.done ? "checkmark.circle.fill" : step.blocked ? "lock.circle" : "circle")
                                        .foregroundStyle(step.done ? Theme.accent : Theme.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: step.record.current?.text ?? "")
                                        Text(step.done ? "Выполнено" : step.blocked ? "Зависимость не подтверждена" :
                                             step.due.map(Intent.dateText) ?? (step.scheduled ? "Запланировано" : "Без времени"))
                                            .font(.caption).foregroundStyle(Theme.secondary)
                                    }
                                    Spacer()
                                    Button("Открыть") { open(step.record, isTask: true) }
                                }
                            }
                            if goal.steps.count > 5 { Text("Ещё \(goal.steps.count - 5) учтённых шагов.") }
                        } else {
                            Text("Связанные шаги недоступны.")
                        }
                    }.padding(9).background(Theme.background, in: RoundedRectangle(cornerRadius: 8))
                }
                if review.goals.count > 15 { Text("Ещё \(review.goals.count - 15) целей в памяти.") }
                Text("Только учтённые задачи; это не процент достижения цели.").font(.caption).foregroundStyle(Theme.secondary)
            }.padding(.top, 8)
        }.padding(12).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private func open(_ item: Record, isTask: Bool) {
        let review = space.goalReview(confidential: main.confidential)
        let visible = isTask ? review.goals.flatMap(\.steps).map(\.record) : review.goals.map(\.record)
        guard let current = visible.first(where: { $0.id == item.id && $0.revision == item.revision }) else {
            panel.message = "Запись изменилась или недоступна."; return
        }
        panel.switchTo(isTask ? .tasks : .memories)
        panel.select(current)
    }
}
