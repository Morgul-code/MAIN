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
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                if !review.available {
                    DashboardEmpty(title: "Сводка недоступна", subtitle: "Нет доступного подтверждённого снимка.", icon: "lock")
                } else if review.goals.isEmpty {
                    DashboardEmpty(title: "Нет целей", subtitle: "Добавьте цель в памяти, затем выделите время для шага.", icon: "target")
                }
                ForEach(review.goals.prefix(15)) { goal in goalCard(goal) }
                if review.goals.count > 15 {
                    Text("Ещё \(review.goals.count - 15) целей в памяти.").font(.caption).foregroundStyle(Theme.secondary)
                }
                Text("Только учтённые задачи; это не процент достижения цели.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }.padding(.top, 8)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "target").foregroundStyle(Theme.accent)
                Text("Цели").font(.headline)
                Spacer(minLength: 0)
                Text(String(review.goals.count)).foregroundStyle(Theme.secondary).font(.caption.monospacedDigit())
            }
        }.disclosureGroupStyle(FullWidthDisclosureStyle(cardColor: Theme.panel, cardPadding: 12, cornerRadius: 14))
    }

    private func goalCard(_ goal: GoalReview.Goal) -> some View {
        DashboardCard(tint: goal.reviewDue || goal.overdue > 0 ? Theme.warning : Theme.accent, emphasized: goal.reviewDue) {
            Text(verbatim: goal.record.current?.text ?? "").font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            if goal.reviewDue {
                DashboardTag(title: "Требуется пересмотр", icon: "arrow.clockwise", tint: Theme.warning)
            } else if goal.stepsAvailable {
                HStack {
                    Text("Связанные шаги").font(.caption).foregroundStyle(Theme.secondary)
                    Spacer(minLength: 4)
                    Text("\(goal.completed)/\(goal.steps.count)").font(.headline.monospacedDigit())
                }
                DashboardBar(fraction: goal.steps.isEmpty ? 0 : Double(goal.completed)/Double(goal.steps.count))
                if goal.overdue > 0 {
                    DashboardTag(title: "Просрочено: \(goal.overdue)", icon: "exclamationmark.triangle", tint: Theme.warning)
                }
                if goal.unplanned > 0 {
                    DashboardTag(title: "Без времени: \(goal.unplanned)", icon: "clock", tint: Theme.secondary)
                }
                if goal.staleLinks > 0 {
                    Text("Прежняя версия цели: \(goal.staleLinks) связей не учтено.")
                        .font(.caption).foregroundStyle(Theme.warning)
                }
                ForEach(goal.steps.prefix(5)) { step in
                    Button { open(step.record, isTask: true) } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: step.done ? "checkmark.circle.fill" : step.blocked ? "lock.circle" : "circle")
                                .foregroundStyle(step.done ? Theme.accent : step.blocked ? Theme.warning : Theme.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: step.record.current?.text ?? "").font(.callout).multilineTextAlignment(.leading)
                                Text(step.done ? "Выполнено" : step.blocked ? "Зависимость не подтверждена" :
                                     step.due.map(Intent.dateText) ?? (step.scheduled ? "Запланировано" : "Без времени"))
                                    .font(.caption).foregroundStyle(Theme.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.secondary)
                        }.padding(8).background(Theme.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(WorkspaceRowButtonStyle())
                }
                if goal.steps.count > 5 {
                    Text("Ещё \(goal.steps.count - 5) учтённых шагов.").font(.caption).foregroundStyle(Theme.secondary)
                }
            } else {
                Text("Связанные шаги недоступны.").font(.caption).foregroundStyle(Theme.secondary)
            }
            Button { open(goal.record, isTask: false) } label: { Label("Открыть цель", systemImage: "arrow.up.right") }
                .buttonStyle(PlanActionStyle())
        }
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
