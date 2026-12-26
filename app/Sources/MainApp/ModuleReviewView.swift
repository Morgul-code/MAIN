import SwiftUI
import MainCore
import MainDomain

struct ModuleReviewView: View {
    @Bindable var main: Client
    @Bindable var panel: LibraryModel
    let space: Workspace
    @State private var period: TrainingPeriod = .week

    private enum TrainingPeriod: String, CaseIterable {
        case week = "7 дней"
        case previous = "Пред. 7"
        case month = "30 дней"
    }

    var body: some View {
        let scope = space.moduleReview(confidential: main.confidential)
        let isCareer = panel.section == .jobs
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                DashboardTitle(title: isCareer ? "Карьера" : "Тренировки",
                               subtitle: isCareer ? "От вакансии к следующему шагу." : "Регулярность, нагрузка и восстановление.",
                               icon: isCareer ? "briefcase" : "figure.wrestling",
                               tint: isCareer ? Theme.signal : Theme.accent)
                Button {
                    panel.start(nil, confidential: main.confidential)
                } label: {
                    Label(isCareer ? "Добавить вакансию" : "Записать тренировку", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).tint(Theme.control)
                if !scope.availableCategories.contains(isCareer ? .career : .sport) {
                    DashboardEmpty(title: "Сводка недоступна", subtitle: "Нет доступного подтверждённого снимка.", icon: "lock")
                } else if isCareer {
                    career(CareerReview.make(scope))
                } else {
                    training(TrainingReview.make(scope))
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
    }

    private func live(_ item: Record) -> Record? {
        guard let current = space.moduleReview(confidential: main.confidential).records.first(where: {
            $0.id == item.id && $0.revision == item.revision
        }) else { panel.message = "Запись изменилась или недоступна."; return nil }
        return current
    }

    private func open(_ item: Record) {
        guard let current = live(item) else { return }
        panel.select(current)
    }

    private func prepare(_ item: Record) {
        guard let current = live(item), !space.isQueued(current.id),
              !main.confidential || current.current?.sensitivity == .device else { return }
        do { panel.startTask(try Modules.preparation(current, minutes: panel.minutes, records: space.records)) }
        catch { panel.message = Client.describe(error) }
    }

    private func career(_ review: CareerReview) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 8, alignment: .top)], spacing: 8) {
                DashboardMetric(title: "Активных", value: String(review.active), icon: "briefcase")
                DashboardMetric(title: "Просрочено", value: String(review.overdue), icon: "exclamationmark.triangle", tint: Theme.warning)
                DashboardMetric(title: "Сроки · 7 дней", value: String(review.dueWithin7), icon: "calendar", tint: Theme.signal)
            }

            DashboardCard {
                DashboardSection("Воронка откликов")
                let stageMax = max(1, review.counts.values.max() ?? 1)
                ForEach(Stage.allCases, id: \.self) { stage in
                    VStack(alignment: .leading, spacing: 4) {
                        let amount = review.counts[stage] ?? 0
                        HStack(alignment: .firstTextBaseline) {
                            Text(stage.rawValue).font(.caption).foregroundStyle(Theme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Text(String(amount)).font(.caption.monospacedDigit().bold())
                        }
                        DashboardBar(fraction: Double(amount) / Double(stageMax),
                                     tint: stage == .interview ? Theme.signal : Theme.accent.opacity(amount == 0 ? 0.3 : 0.9))
                    }.accessibilityElement(children: .combine)
                }
                Divider()
                Label("Без срока: \(review.noDeadline)", systemImage: "calendar.badge.questionmark")
                    .font(.caption).foregroundStyle(Theme.secondary)
                Label("Проверка старше 14 дней или отсутствует: \(review.notRecentlyChecked)", systemImage: "clock")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }

            DashboardSection("На контроле", count: review.positions.count)
            if review.positions.isEmpty {
                DashboardEmpty(title: "Нет активных вакансий", subtitle: "Добавьте вакансию или откройте закрытые записи в общем списке.",
                               icon: "briefcase")
            }
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(review.positions.prefix(12)) { position in careerCard(position) }
            }
            if review.positions.count > 12 {
                Text("Ещё \(review.positions.count - 12) активных записей в списке.").font(.caption).foregroundStyle(Theme.secondary)
            }
            Text("Только локальные записи и этапы со слов владельца. Отсутствие подтверждённого навыка не доказывает его отсутствие.")
                .font(.caption).foregroundStyle(Theme.secondary)
        }
    }

    private func careerCard(_ position: CareerReview.Position) -> some View {
        let overdue = position.deadline.map { $0 < Date() } ?? false
        let tint = overdue ? Theme.warning : position.stage == .interview ? Theme.signal : Theme.accent
        return DashboardCard(tint: tint, emphasized: overdue || position.stage == .interview) {
            Text(verbatim: position.record.current?.text ?? "").font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            DashboardTag(title: position.stage.rawValue, icon: "flag", tint: tint)
            Label(position.deadline.map(Intent.dateText) ?? "Без срока", systemImage: "calendar")
                .font(.caption).foregroundStyle(overdue ? Theme.warning : Theme.secondary)
            VStack(alignment: .leading, spacing: 7) {
                skillLine("Подтверждённые", icon: "checkmark.shield", terms: position.matched,
                          empty: "Нет совпадений", tint: Theme.accent)
                skillLine("Проверить", icon: "magnifyingglass", terms: position.toCheck,
                          empty: "Нет непроверенных указанных навыков", tint: Theme.secondary)
            }.padding(.top, 2)
            HStack(spacing: 8) {
                Button { open(position.record) } label: { Label("Открыть", systemImage: "arrow.up.right") }
                Spacer(minLength: 0)
                Button { prepare(position.record) } label: { Text("Подготовиться…") }
                    .buttonStyle(.borderedProminent).tint(Theme.control)
                    .disabled(space.isQueued(position.id) || (main.confidential && position.record.current?.sensitivity != .device))
            }.controlSize(.small)
        }
    }

    private func skillLine(_ title: String, icon: String, terms: [String], empty: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: icon).foregroundStyle(tint).font(.caption.weight(.medium))
            Text(verbatim: terms.isEmpty ? empty : terms.joined(separator: ", "))
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func training(_ review: TrainingReview) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 8, alignment: .top)], spacing: 8) {
                DashboardMetric(title: "Тренировок · 7 дней", value: String(review.week.sessions), icon: "bolt")
                DashboardMetric(title: "Предыдущие 7 дней", value: String(review.previousWeek.sessions), icon: "clock.arrow.circlepath", tint: Theme.secondary)
                DashboardMetric(title: "Тренировок · 30 дней", value: String(review.month.sessions), icon: "calendar", tint: Theme.signal)
            }
            DashboardCard {
                DashboardSection("Последние 7 дней")
                let peak = max(1, review.days.map(\.sessions).max() ?? 1)
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(review.days) { day in
                        VStack(spacing: 5) {
                            Text(String(day.sessions)).font(.caption.monospacedDigit().bold())
                                .foregroundStyle(day.sessions > 0 ? Theme.accent : Theme.secondary)
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 4).fill(Theme.background.opacity(0.65))
                                RoundedRectangle(cornerRadius: 4).fill(Theme.accent.opacity(0.85))
                                    .frame(height: day.sessions == 0 ? 2 : 72 * CGFloat(day.sessions) / CGFloat(peak))
                            }.frame(height: 72)
                            Text(String(Planner.dateLabel(day.date).prefix(5)))
                                .font(.caption2).foregroundStyle(Theme.secondary).lineLimit(1).minimumScaleFactor(0.7)
                        }.frame(maxWidth: .infinity)
                        .accessibilityLabel(Text(Planner.dateLabel(day.date) + ": \(day.sessions) тренировок"))
                    }
                }
            }

            DashboardCard {
                DashboardSection("Показатели")
                Picker("Период", selection: $period) {
                    ForEach(TrainingPeriod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                let p: TrainingReview.Period = period == .week ? review.week : period == .previous ? review.previousWeek : review.month
                periodDetails(p)
            }
            DashboardSection("Недавние записи", count: review.recent.count)
            if review.recent.isEmpty {
                DashboardEmpty(title: "Нет тренировок за 30 дней", subtitle: "Запишите длительность, приёмы и ощущения после тренировки.",
                               icon: "figure.wrestling")
            }
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(review.recent) { item in
                    if let d = item.current {
                        DashboardCard {
                            Text(verbatim: d.text).font(.headline)
                            Text(Intent.dateText(d.observed)).font(.caption).foregroundStyle(Theme.secondary)
                            if let t = d.training {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 5, alignment: .leading)], spacing: 5) {
                                    if let n = t.minutes { DashboardTag(title: "\(n) мин", icon: "clock") }
                                    if let n = t.load { DashboardTag(title: "Нагрузка \(n)/10", icon: "bolt", tint: Theme.signal) }
                                    if let n = t.recovery { DashboardTag(title: "Восст. \(n)/10", icon: "heart", tint: Theme.secondary) }
                                }
                                Text(verbatim: t.focus).font(.caption).foregroundStyle(Theme.secondary).lineLimit(2)
                            }
                            Button { open(item) } label: { Label("Открыть тренировку", systemImage: "arrow.up.right") }
                                .buttonStyle(.bordered)
                        }
                    }
                }
            }
            Text("Только записанные тренировки и субъективные оценки. Пропущенные значения не считаются нулями; это не медицинская оценка.")
                .font(.caption).foregroundStyle(Theme.secondary)
        }
    }

    private func periodDetails(_ p: TrainingReview.Period) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            periodRow("Время", value: p.minutes.recorded > 0 ? "\(p.minutes.total) мин" : "Нет данных",
                      recorded: p.minutes.recorded, sessions: p.sessions, tint: Theme.accent)
            periodRow("Нагрузка", value: p.load.average.map { String(describing: $0) + "/10" } ?? "Нет данных",
                      recorded: p.load.recorded, sessions: p.sessions, tint: Theme.signal)
            periodRow("Восстановление", value: p.recovery.average.map { String(describing: $0) + "/10" } ?? "Нет данных",
                      recorded: p.recovery.recorded, sessions: p.sessions, tint: Theme.secondary)
        }
    }

    private func periodRow(_ title: String, value: String, recorded: Int, sessions: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.callout.weight(.medium))
                Spacer(minLength: 4)
                Text(value).font(.callout.monospacedDigit().bold()).foregroundStyle(tint)
            }
            DashboardBar(fraction: sessions == 0 ? 0 : Double(recorded) / Double(sessions), tint: tint)
            Text("Заполнено: \(recorded) из \(sessions) тренировок").font(.caption2).foregroundStyle(Theme.secondary)
        }.accessibilityElement(children: .combine)
    }
}
