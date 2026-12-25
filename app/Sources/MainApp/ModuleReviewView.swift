import SwiftUI
import MainCore
import MainDomain

struct ModuleReviewView: View {
    @Bindable var main: Client
    @Bindable var panel: LibraryModel
    let space: Workspace

    var body: some View {
        let scope = space.moduleReview(confidential: main.confidential)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !scope.availableCategories.contains(panel.section == .jobs ? .career : .sport) {
                    Text("Сводка недоступна").font(.title2.bold())
                    Text("Нет доступного подтверждённого снимка.").foregroundStyle(Theme.secondary)
                } else if panel.section == .jobs {
                    career(CareerReview.make(scope))
                } else {
                    training(TrainingReview.make(scope))
                }
                Button("Добавить запись") { panel.start(nil, confidential: main.confidential) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }
    }

    private func open(_ item: Record) {
        guard let current = space.moduleReview(confidential: main.confidential).records.first(where: {
            $0.id == item.id && $0.revision == item.revision
        }) else { panel.message = "Запись изменилась или недоступна."; return }
        panel.select(current)
    }

    private func career(_ review: CareerReview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Карьера · этапы и сроки").font(.title2.bold())
            HStack {
                metric("Активных", review.active)
                metric("Просрочено", review.overdue)
                metric("Ближайшие 7 дней", review.dueWithin7)
            }
            ForEach(Stage.allCases, id: \.self) { stage in
                HStack { Text(stage.rawValue); Spacer(); Text(String(review.counts[stage] ?? 0)).monospacedDigit() }
            }
            Text("Без срока: \(review.noDeadline) · без свежей отметки проверки (14 дней): \(review.notRecentlyChecked)")
                .foregroundStyle(Theme.secondary).font(.caption)
            Divider()
            Text("На контроле").font(.headline)
            ForEach(review.positions.prefix(12)) { position in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(verbatim: position.record.current?.text ?? "").font(.headline)
                        Spacer()
                        Button("Открыть") { open(position.record) }
                    }
                    Text(position.stage.rawValue + " · " + (position.deadline.map(Intent.dateText) ?? "без срока"))
                    Text("Подтверждённые: " + (position.matched.isEmpty ? "нет совпадений" : position.matched.joined(separator: ", ")))
                        .foregroundStyle(Theme.accent)
                    Text("Проверить: " + (position.toCheck.isEmpty ? "нет непроверенных указанных навыков" : position.toCheck.joined(separator: ", ")))
                        .foregroundStyle(Theme.secondary)
                }.font(.callout).padding(10).background(Theme.panel, in: RoundedRectangle(cornerRadius: 9))
            }
            if review.positions.count > 12 { Text("Ещё \(review.positions.count - 12) активных записей в списке.") }
            Text("Только локальные записи и этапы со слов владельца. Точные совпадения с подтверждёнными навыками; отсутствие записи не доказывает отсутствие навыка.")
                .font(.caption).foregroundStyle(Theme.secondary)
        }
    }

    private func metric(_ title: String, _ amount: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(amount)).font(.title2.monospacedDigit().bold()).foregroundStyle(Theme.accent)
            Text(title).font(.caption).foregroundStyle(Theme.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
    }

    private func training(_ review: TrainingReview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Борьба · журнал тренировок").font(.title2.bold())
            HStack {
                metric("7 дней", review.week.sessions)
                metric("Предыдущие 7", review.previousWeek.sessions)
                metric("30 дней", review.month.sessions)
            }
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(review.days) { day in
                    VStack(spacing: 4) {
                        Text(String(day.sessions)).font(.caption).monospacedDigit()
                        RoundedRectangle(cornerRadius: 3).fill(Theme.accent.opacity(0.8))
                            .frame(height: day.sessions == 0 ? 2 : 56 * CGFloat(day.sessions) / CGFloat(max(1, review.days.map(\.sessions).max() ?? 1)))
                        Text(String(Planner.dateLabel(day.date).prefix(5))).font(.caption2)
                    }.frame(maxWidth: .infinity)
                    .accessibilityLabel(Text(Planner.dateLabel(day.date) + ": \(day.sessions) тренировок"))
                }
            }
            period("За 7 дней", review.week)
            period("За предыдущие 7 дней", review.previousWeek)
            period("За 30 дней", review.month)
            Divider()
            Text("Недавние записи").font(.headline)
            ForEach(review.recent) { item in
                if let d = item.current {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: d.text).font(.headline)
                            Text(Intent.dateText(d.observed)).font(.caption).foregroundStyle(Theme.secondary)
                        }
                        Spacer()
                        Button("Открыть") { open(item) }
                    }
                }
            }
            Text("Только записанные тренировки и субъективные оценки. Пропущенные значения не считаются нулями; это не медицинская оценка.")
                .font(.caption).foregroundStyle(Theme.secondary)
        }
    }

    private func period(_ title: String, _ p: TrainingReview.Period) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text("Записано минут: \(p.minutes.total) · длительность известна для \(p.minutes.recorded)/\(p.sessions)")
            Text("Средняя нагрузка: " + (p.load.average.map { String(describing:$0) } ?? "нет данных") + " · \(p.load.recorded)/\(p.sessions)")
            Text("Среднее восстановление: " + (p.recovery.average.map { String(describing:$0) } ?? "нет данных") + " · \(p.recovery.recorded)/\(p.sessions)")
        }.font(.callout).padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 9))
    }
}
